import Foundation

#if os(iOS) || os(macOS) || os(Linux)

struct PhraseJob {
    let id: Int
    let samples: [Float]
    let final: Bool
    var endpointAt: TimeInterval? = nil
}

enum PhraseUpdate {
    case audio(id: Int, samples: [Float], startedAt: TimeInterval)
    case job(PhraseJob)
    case discard(id: Int)
}

struct PhraseAssembler {
    static let maxSegmentSamples = 88_000 // 5.5 seconds at 16 kHz, even with no pause.
    private(set) var id = 0
    private(set) var startedAt: TimeInterval?
    private(set) var lastVoiceAt: TimeInterval?
    private var rolling = [Float]()
    private var lead = [Float]()
    private var quietCount = 0
    private var voicedCount = 0
    private var lastDraft = 0
    private var voiceDetector = SpeechActivityDetector()

    mutating func ingest(_ incoming: [Float]) -> [PhraseJob] {
        ingestStreaming(incoming, receivedAt: ProcessInfo.processInfo.systemUptime).compactMap {
            if case let .job(job) = $0 { return job }
            return nil
        }
    }

    mutating func ingestStreaming(_ incoming: [Float], receivedAt: TimeInterval) -> [PhraseUpdate] {
        guard !incoming.isEmpty else { return [] }
        var output = [PhraseUpdate]()
        var audio = [Float]()
        for start in stride(from: 0, to: incoming.count, by: 800) {
            let end = min(start + 800, incoming.count)
            let block = incoming[start..<end]
            let power = block.reduce(Float(0)) { $0 + $1 * $1 } / Float(block.count)
            let voice = voiceDetector.observe(power: power)
            if rolling.isEmpty && !voice {
                lead = Array((lead + block).suffix(4800))
                continue
            }
            let blockTime = receivedAt - Double(incoming.count - end) / 16_000
            if rolling.isEmpty {
                startedAt = blockTime - Double(block.count) / 16_000
                rolling = lead
                audio.append(contentsOf: lead)
                lead.removeAll(keepingCapacity: true)
            }
            rolling.append(contentsOf: block)
            audio.append(contentsOf: block)
            if voice {
                voicedCount += block.count
                quietCount = 0
                lastVoiceAt = blockTime
            } else {
                quietCount += block.count
            }

            if quietCount >= 12_800 || rolling.count >= Self.maxSegmentSamples {
                let segment = id
                output.append(.audio(id: segment, samples: audio, startedAt: startedAt ?? blockTime))
                audio.removeAll(keepingCapacity: true)
                if let job = finish() { output.append(.job(job)) }
                else { output.append(.discard(id: segment)) }
            } else if voicedCount >= 12_800, rolling.count - lastDraft >= (lastDraft == 0 ? 14_400 : 19_200) {
                output.append(.audio(id: id, samples: audio, startedAt: startedAt ?? blockTime))
                audio.removeAll(keepingCapacity: true)
                lastDraft = rolling.count
                output.append(.job(.init(id: id, samples: rolling, final: false)))
            }
        }
        if !audio.isEmpty, let startedAt {
            output.append(.audio(id: id, samples: audio, startedAt: startedAt))
        }
        return output
    }

    mutating func finish() -> PhraseJob? {
        let job = voicedCount >= 3_200 ? PhraseJob(id: id, samples: rolling, final: true, endpointAt: lastVoiceAt) : nil
        rolling.removeAll(keepingCapacity: true)
        lead.removeAll(keepingCapacity: true)
        quietCount = 0
        voicedCount = 0
        lastDraft = 0
        startedAt = nil
        lastVoiceAt = nil
        id += 1
        return job
    }
}

enum RecognitionEngine {
    case apple, whisper
}

struct RecognitionRace {
    private(set) var draftWinner: RecognitionEngine?
    private(set) var finalWinner: RecognitionEngine?

    mutating func accept(_ engine: RecognitionEngine, final: Bool) -> Bool {
        guard finalWinner == nil else { return false }
        if final { finalWinner = engine }
        else {
            guard draftWinner == nil || draftWinner == engine else { return false }
            draftWinner = engine
        }
        return true
    }

    mutating func dropAppleDraft() {
        if draftWinner == .apple { draftWinner = nil }
    }
}

struct SessionSpeechLanguage {
    private(set) var source: String?
    private var latestSegment = -1

    mutating func observe(_ source: String?, segment: Int) {
        guard segment >= latestSegment else { return }
        self.source = source
        latestSegment = segment
    }
}
#endif

struct CaptionRevision: Comparable {
    let number: Int
    let final: Bool

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.final != rhs.final { return !lhs.final }
        return lhs.number < rhs.number
    }
}

// Very short pauses are enough after a brief utterance. Longer voiced runs
// use the configured ceiling. Missing microphone data never signals a pause.
struct SpeechPauseWindow {
    static let defaultDebounce: TimeInterval = 0.25
    static let maxGap: TimeInterval = 0.65
    private let debounce: TimeInterval
    private var lastSample: TimeInterval?
    private var lastVoice: TimeInterval?
    private var voicedSince: TimeInterval?
    private var quietSince: TimeInterval?
    private var requiredQuiet: TimeInterval = 0

    init(debounce: TimeInterval = Self.defaultDebounce) {
        self.debounce = debounce.isFinite ? min(0.3, max(0, debounce)) : Self.defaultDebounce
    }

    mutating func observe(voiced: Bool, now: TimeInterval) {
        let continuous = lastSample.map { now >= $0 && now - $0 <= Self.maxGap } ?? false
        if !continuous {
            lastVoice = nil
            voicedSince = nil
            quietSince = nil
        }
        if voiced {
            voicedSince = voicedSince ?? now
            lastVoice = now
            quietSince = nil
        } else if quietSince == nil {
            let voicedDuration = (lastVoice ?? now) - (voicedSince ?? now)
            requiredQuiet = min(debounce, max(0.08, voicedDuration * 0.15))
            quietSince = lastVoice ?? now
            voicedSince = nil
        }
        lastSample = now
    }

    func isQuiet(now: TimeInterval) -> Bool {
        guard let quietSince, let lastSample else { return false }
        let age = now - lastSample
        return age >= 0 && age <= Self.maxGap && lastSample - quietSince >= requiredQuiet
    }
}

struct PlaybackAudioBuffer {
    // ~19 s of 100 ms packets: a long utterance must not overwrite the opening of a reply.
    private var storage = [Data?](repeating: nil, count: 192)
    private var head = 0
    private(set) var count = 0

    mutating func append(_ packet: Data) {
        storage[(head + count) % storage.count] = packet
        if count == storage.count { head = (head + 1) % storage.count }
        else { count += 1 }
    }

    mutating func drain() -> [Data] {
        let packets = (0..<count).compactMap { storage[(head + $0) % storage.count] }
        for index in 0..<count { storage[(head + index) % storage.count] = nil }
        head = 0
        count = 0
        return packets
    }
}

// Calibrate only on observed quiet background; digital silence must not shift the floor.
struct SpeechActivityDetector {
    private var noiseFloor: Float = 0.0000025
    private var previouslyVoiced = false

    mutating func observe(power: Float) -> Bool {
        guard power.isFinite, power >= 0 else { return false }
        let onset = max(Float(0.000013), min(Float(0.0006), noiseFloor * 4 + 0.000003))
        let threshold = previouslyVoiced ? onset * 0.65 : onset
        let voiced = power >= threshold
        if !voiced && power > 0.00000025 {
            let rate: Float = power > noiseFloor ? 0.12 : 0.04
            noiseFloor += (power - noiseFloor) * rate
        }
        previouslyVoiced = voiced
        return voiced
    }
}

enum InterpreterSessionConnection {
    static let audioGrace: Double = 8
}

// Keep the opening words in RAM until the phone can accept small ordered batches.
struct StartupAudioBuffer {
    static let limit = 32
    static let maxBurst = 4
    private var packets: [Data] = []

    var count: Int { packets.count }

    mutating func keepWhileStarting(_ packet: Data) {
        guard packets.count < Self.limit else { return }
        packets.append(packet)
    }

    mutating func keepWhileDisconnected(_ packet: Data) {
        if packets.count == Self.limit { packets.removeFirst() }
        packets.append(packet)
    }

    mutating func drain(with live: Data) -> [Data] {
        packets.append(live)
        let outgoing = Array(packets.prefix(Self.maxBurst))
        packets.removeFirst(outgoing.count)
        return outgoing
    }

    mutating func discard() { packets.removeAll(keepingCapacity: true) }
}

// Whisper can loop over the same token or short phrase after short/noisy audio.
// Reject only long, consecutive runs: ordinary hesitations and scattered repeats are valid.
enum TranscriptQuality {
    static func isUsable(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } &&
            !hasRepetitionLoop(text)
    }

    static func hasRepetitionLoop(_ text: String) -> Bool {
        let lower = text.lowercased().precomposedStringWithCanonicalMapping
        let words = lower.split { character in
            !character.isLetter && !character.isNumber
        }
        if hasRun(words, limits: [8, 5, 4, 4]) { return true }

        var symbols = [Unicode.Scalar]()
        let folded = lower.folding(options: .widthInsensitive, locale: nil)
        for scalar in folded.unicodeScalars {
            if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
                symbols.append(scalar)
            } else if !CharacterSet.whitespacesAndNewlines.contains(scalar), !symbols.isEmpty {
                if hasRun(symbols, limits: [8, 5, 4]) { return true }
                symbols.removeAll(keepingCapacity: true)
            }
        }
        if hasRun(symbols, limits: [8, 5, 4]) { return true }

        // Chinese typically has no spaces. Check each contiguous Han span separately
        // so Vietnamese words and natural repetitions across punctuation aren't joined.
        var han: [Unicode.Scalar] = []
        for scalar in lower.unicodeScalars {
            if (0x3400...0x9fff).contains(scalar.value) {
                han.append(scalar)
            } else if !han.isEmpty {
                if hasRun(han, limits: [10, 6, 5, 4]) { return true }
                han.removeAll(keepingCapacity: true)
            }
        }
        return hasRun(han, limits: [10, 6, 5, 4])
    }

    private static func hasRun<Token: Equatable>(_ tokens: [Token], limits: [Int]) -> Bool {
        for (index, count) in limits.enumerated() {
            let period = index + 1
            let span = count * period
            guard tokens.count >= span else { continue }
            for start in 0...(tokens.count - span) {
                var offset = period
                while offset < span && tokens[start + offset] == tokens[start + offset % period] {
                    offset += 1
                }
                if offset == span { return true }
            }
        }
        return false
    }
}

// Only compare speech from the playback window with the specific utterance spoken there.
struct SpeechPlaybackEchoFilter {
    private struct Playback {
        let segment: Int
        let language: String
        let text: String
        let start: TimeInterval
        var end: TimeInterval?
    }

    private var references: [Playback] = []

    mutating func began(segment: Int, language: String, text: String, at time: TimeInterval) {
        let spoken = Self.comparisonText(text)
        guard spoken.count >= 2 else { return }
        references.removeAll { $0.segment == segment }
        if references.count >= 4 { references.removeFirst() }
        references.append(Playback(segment: segment, language: language, text: spoken, start: time))
    }

    mutating func ended(segment: Int, at time: TimeInterval) {
        if let index = references.lastIndex(where: { $0.segment == segment }) {
            references[index].end = time
        }
    }

    func matches(_ text: String, segment: Int, language: String, startedAt: TimeInterval, final: Bool) -> Bool {
        let incoming = Self.comparisonText(text)
        guard incoming.count >= 2 else { return false }
        return references.contains { spoken in
            guard segment > spoken.segment, language == spoken.language,
                  startedAt >= spoken.start - 0.2,
                  startedAt <= (spoken.end ?? spoken.start + 15) + 0.45 else { return false }
            if incoming == spoken.text { return true }
            return !final && incoming.count >= 3 && spoken.text.hasPrefix(incoming)
        }
    }

    private static func comparisonText(_ text: String) -> String {
        String(text.lowercased().precomposedStringWithCanonicalMapping.filter {
            $0.isLetter || $0.isNumber
        })
    }
}

enum SpeechRecognitionChoice: String, CaseIterable {
    case apple, whisper

    var label: String {
        switch self {
        case .apple: return "苹果本机优先"
        case .whisper: return "WhisperKit 离线"
        }
    }

    static func localeIdentifier(for source: String) -> String? {
        switch source {
        case "zh": return "zh-CN"
        case "vi": return "vi-VN"
        default: return nil
        }
    }
}

