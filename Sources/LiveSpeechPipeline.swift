#if os(iOS)
import Foundation
import NaturalLanguage
import WhisperKit

@MainActor
final class LiveSpeechPipeline {
    struct Transcript {
        let text: String
        let source: String
        let engine: String
        let final: Bool
    }

    @MainActor
    private final class Segment {
        let id: Int
        let startedAt: TimeInterval
        let appleLocale: String?
        var apple: AppleOfflineSpeech.Stream?
        var appleFailed = false
        var lastAppleUpdate: UInt64 = 0
        var languageUncertain = false
        var race = RecognitionRace()
        var finalJob: PhraseJob?
        var whisper: Task<Void, Never>?
        var ticket: StopDecoding?
        var generation = 0
        var tokenCount = 0
        var previous: Transcript?

        init(id: Int, startedAt: TimeInterval, appleLocale: String?) {
            self.id = id
            self.startedAt = startedAt
            self.appleLocale = appleLocale
        }

        func cancelWhisper() {
            ticket?.stop()
            ticket = nil
            whisper?.cancel()
            whisper = nil
            generation += 1
        }

        func cancelApple() {
            apple?.cancel()
            apple = nil
        }
    }

    // WhisperKit calls progress from a detached task. The flag also lets its
    // token loop stop when a Core ML prediction is already in flight.
    private final class StopDecoding: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false

        var shouldStop: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func stop() {
            lock.lock()
            stopped = true
            lock.unlock()
        }
    }

    private let apple = AppleOfflineSpeech()
    private var segments: [Int: Segment] = [:]
    private var language = SessionSpeechLanguage()
    private var languageProbe: (id: Int, generation: Int)?
    var choice: SpeechRecognitionChoice = .apple {
        didSet {
            guard choice != oldValue, choice == .whisper else { return }
            for segment in Array(segments.values) {
                segment.cancelApple()
                segment.race.dropAppleDraft()
                if segment.finalJob != nil && segment.whisper == nil { close(segment, success: false) }
            }
        }
    }
    var isBusy: Bool { !segments.isEmpty }

    var transcript: ((Int, Transcript, TimeInterval, TimeInterval?) -> Void)?
    var discarded: ((Int) -> Void)?
    var rejectsPlaybackEcho: ((Int, String, String, TimeInterval, Bool) -> Bool)?

    func canRecognize(_ source: String) -> Bool { apple.canRecognize(source) }

    func reset() {
        for segment in segments.values {
            segment.cancelWhisper()
            segment.cancelApple()
        }
        segments.removeAll()
        language = SessionSpeechLanguage()
        languageProbe = nil
    }

    func feed(_ update: PhraseUpdate, model: WhisperKit) {
        switch update {
        case let .audio(id, samples, startedAt):
            let segment: Segment
            if let current = segments[id] {
                segment = current
            } else {
                let oldest = id - 6
                for stale in Array(segments.values) where stale.id < oldest && stale.whisper == nil {
                    close(stale, success: false)
                }
                let candidates = language.source.map { [$0] } ?? ["zh", "vi"]
                let locale = choice == .apple ? candidates.first { apple.canRecognize($0) } : nil
                segment = Segment(id: id, startedAt: startedAt, appleLocale: locale)
                segments[id] = segment
                startApple(segment)
            }
            segment.apple?.append(samples)
        case let .job(job):
            guard let segment = segments[job.id] else { return }
            if job.final {
                segment.finalJob = job
                cancelWhisper(segment)
                if segment.apple == nil && !segment.appleFailed {
                    startApple(segment)
                    segment.apple?.append(job.samples)
                }
                segment.apple?.end()
                startWhisper(job, segment: segment, model: model)
            } else if segment.race.draftWinner != .apple && segment.whisper == nil {
                startWhisper(job, segment: segment, model: model)
            }
        case let .discard(id):
            if let segment = segments[id] { close(segment, success: false) }
        }
    }

    private func startApple(_ segment: Segment) {
        guard choice == .apple, let locale = segment.appleLocale else { return }
        segment.apple = apple.start(source: locale) { [weak self, weak segment] update in
            guard let self, let segment, self.segments[segment.id] === segment else { return }
            self.handleApple(update, source: locale, segment: segment)
        }
    }

    private func handleApple(_ update: AppleOfflineSpeech.Update, source: String, segment: Segment) {
        guard update.observedAt > segment.lastAppleUpdate else { return }
        segment.lastAppleUpdate = update.observedAt
        let text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidence = Self.languageEvidence(text, presumed: language.source)
        let echo = rejectsPlaybackEcho?(segment.id, source, text, segment.startedAt, update.final) == true
        let plausible = TranscriptQuality.isUsable(text) && !echo
            && (evidence == source || (evidence == nil && language.source == source))
            && (update.confidence.map { $0 >= 0.45 } ?? true)
        if !text.isEmpty && !plausible && !echo && (evidence != nil || update.confidence != nil) {
            segment.languageUncertain = true
        }
        if plausible {
            if segment.finalJob != nil && update.final {
                if segment.race.accept(.apple, final: true) {
                    accept(.init(text: text, source: source, engine: "Apple", final: true), segment: segment)
                }
                return
            }
            let firstDraft = segment.race.draftWinner == nil
            if segment.race.accept(.apple, final: false) {
                if firstDraft && segment.finalJob == nil {
                    if evidence == source && text.count >= 3 {
                        language.observe(source, segment: segment.id)
                    }
                    cancelWhisper(segment)
                }
                accept(.init(text: text, source: source, engine: "Apple", final: false), segment: segment)
            }
        }
        if update.final || update.failed {
            if update.failed && segment.previous == nil { segment.languageUncertain = true }
            segment.appleFailed = true
            segment.cancelApple()
            if segment.finalJob != nil && segment.whisper == nil { close(segment, success: false) }
        }
    }

    private func startWhisper(_ job: PhraseJob, segment: Segment, model: WhisperKit) {
        segment.generation += 1
        segment.tokenCount = 0
        let generation = segment.generation
        let ticket = StopDecoding()
        segment.ticket = ticket

        let shouldProbe = (language.source == nil || segment.languageUncertain) && languageProbe == nil
        if shouldProbe { languageProbe = (job.id, generation) }
        let locale = shouldProbe ? nil : language.source ?? segment.appleLocale ?? "zh"
        let options = DecodingOptions(language: locale, temperatureFallbackCount: 0, sampleLength: 128,
                                      detectLanguage: shouldProbe, skipSpecialTokens: true, withoutTimestamps: true,
                                      windowClipTime: 0)
        guard let tokenizer = model.tokenizer else {
            whisperEnded(nil, segment: segment, generation: generation)
            return
        }
        let chinese = tokenizer.convertTokenToId("<|zh|>")
        let vietnamese = tokenizer.convertTokenToId("<|vi|>")
        // Use separate progress and decoder inputs per phrase. The loaded
        // Core ML models stay shared, just as with WhisperKit's batch workers.
        let decoder = model.setupTranscribeTask(currentTimings: .init(), progress: Progress(totalUnitCount: 1),
                                                audioProcessor: model.audioProcessor, audioEncoder: model.audioEncoder,
                                                featureExtractor: model.featureExtractor, segmentSeeker: model.segmentSeeker,
                                                textDecoder: model.textDecoder, tokenizer: tokenizer)
        segment.whisper = Task { [weak self, weak segment] in
            let result = try? await decoder.run(audioArray: job.samples, decodeOptions: options) { progress in
                guard !ticket.shouldStop else { return false }
                let tokens = progress.tokens
                let source = chinese.map(tokens.contains) == true ? "zh"
                    : vietnamese.map(tokens.contains) == true ? "vi" : locale
                if let source, (progress.avgLogprob ?? 0) >= -1.0 {
                    Task { @MainActor [weak self, weak segment] in
                        guard let self, let segment else { return }
                        self.whisperPartial(progress.text, source: source, tokenCount: tokens.count,
                                            segment: segment, generation: generation)
                    }
                }
                return nil
            }
            guard let self, let segment, !Task.isCancelled, !ticket.shouldStop else { return }
            self.whisperEnded(result, segment: segment, generation: generation)
        }
    }

    private func whisperPartial(_ text: String, source: String, tokenCount: Int, segment: Segment, generation: Int) {
        guard segments[segment.id] === segment, segment.generation == generation,
              segment.race.draftWinner != .apple, tokenCount > segment.tokenCount else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TranscriptQuality.isUsable(text),
              rejectsPlaybackEcho?(segment.id, source, text, segment.startedAt, false) != true else { return }
        if let evidence = Self.languageEvidence(text, presumed: source), evidence != source {
            segment.languageUncertain = true
            return
        }
        segment.tokenCount = tokenCount
        let firstDraft = segment.race.draftWinner == nil
        if segment.race.accept(.whisper, final: false) {
            if firstDraft && segment.finalJob == nil { segment.cancelApple() }
            accept(.init(text: text, source: source, engine: "WhisperKit", final: false), segment: segment)
        }
    }

    private func whisperEnded(_ result: TranscriptionResult?, segment: Segment, generation: Int) {
        guard segments[segment.id] === segment, segment.generation == generation else { return }
        let wasProbe = languageProbe?.id == segment.id && languageProbe?.generation == generation
        if wasProbe { languageProbe = nil }
        segment.whisper = nil
        segment.ticket = nil

        let text = result?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let evidence = Self.languageEvidence(text, presumed: result?.language)
        let source = evidence ?? result?.language
        let echo = source.map { rejectsPlaybackEcho?(segment.id, $0, text, segment.startedAt, true) == true } ?? false
        let plausible = TranscriptQuality.isUsable(text) && !echo
            && (source == "zh" || source == "vi")
            && result?.segments.contains(where: { $0.avgLogprob >= -1.0 && $0.noSpeechProb < 0.6 }) == true
        if !plausible && !echo {
            segment.languageUncertain = true
            language.observe(nil, segment: segment.id)
        }
        if plausible, let source, wasProbe || source != language.source {
            language.observe(source, segment: segment.id)
            segment.languageUncertain = false
        }
        if segment.finalJob != nil {
            if plausible, let source, segment.race.accept(.whisper, final: true) {
                accept(.init(text: text, source: source, engine: "WhisperKit", final: true), segment: segment)
            } else if segment.apple == nil {
                close(segment, success: false)
            }
        }
    }

    private func accept(_ result: Transcript, segment: Segment) {
        if result.final {
            language.observe(result.source, segment: segment.id)
            let endpoint = segment.finalJob?.endpointAt
            close(segment, success: true)
            transcript?(segment.id, result, segment.startedAt, endpoint)
            return
        }
        if segment.previous?.text != result.text || segment.previous?.source != result.source {
            segment.previous = result
            transcript?(segment.id, result, segment.startedAt, nil)
        }
    }

    private func cancelWhisper(_ segment: Segment) {
        if languageProbe?.id == segment.id { languageProbe = nil }
        segment.cancelWhisper()
    }

    private func close(_ segment: Segment, success: Bool) {
        cancelWhisper(segment)
        segment.cancelApple()
        segments[segment.id] = nil
        if !success { discarded?(segment.id) }
    }

    private static func languageEvidence(_ text: String, presumed: String?) -> String? {
        if text.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) { return "zh" }
        // In an established Vietnamese turn, ASCII names or words without
        // diacritics do not warrant another language classifier invocation.
        guard presumed != "vi", text.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 3 else {
            return nil
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let vietnamese = recognizer.languageHypotheses(withMaximum: 2)[.vietnamese], vietnamese >= 0.8 {
            return "vi"
        }
        return nil
    }
}
#endif
