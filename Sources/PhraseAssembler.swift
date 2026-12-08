import Foundation

#if os(iOS) || os(macOS) || os(Linux)

struct PhraseJob {
    let id: Int
    let samples: [Float]
    let final: Bool
}

struct PhraseAssembler {
    static let maxSegmentSamples = 88_000 // 5.5 seconds at 16 kHz, even with no pause.
    private var id = 0
    private var rolling = [Float]()
    private var lead = [Float]()
    private var quietCount = 0
    private var voicedCount = 0
    private var lastDraft = 0
    private var voiceDetector = SpeechActivityDetector()

    mutating func ingest(_ incoming: [Float]) -> [PhraseJob] {
        guard !incoming.isEmpty else { return [] }
        var output = [PhraseJob]()
        // Inspect shorter slices than transport packets to detect normal conversation pauses.
        for start in stride(from: 0, to: incoming.count, by: 800) {
            let block = incoming[start..<min(start + 800, incoming.count)]
            let power = block.reduce(Float(0)) { $0 + $1 * $1 } / Float(block.count)
            let voice = voiceDetector.observe(power: power)
            if rolling.isEmpty && !voice {
                lead = Array((lead + block).suffix(4800))
                continue
            }
            if rolling.isEmpty {
                rolling = lead
                lead.removeAll(keepingCapacity: true)
            }
            rolling.append(contentsOf: block)
            if voice { voicedCount += block.count; quietCount = 0 }
            else { quietCount += block.count }

            // During a long stream, accept a short breath as a cut; don't cut
            // short phrases at that threshold, or require a long pause to keep up.
            let longPhraseBreath = rolling.count >= 40_000 && quietCount >= 4_800
            if quietCount >= 12_800 || longPhraseBreath || rolling.count >= Self.maxSegmentSamples {
                if let job = finish() { output.append(job) }
            } else if voicedCount >= 12_800, rolling.count - lastDraft >= (lastDraft == 0 ? 14_400 : 19_200) {
                lastDraft = rolling.count
                output.append(.init(id: id, samples: rolling, final: false))
            }
        }
        return output
    }

    mutating func finish() -> PhraseJob? {
        let job = voicedCount >= 3_200 ? PhraseJob(id: id, samples: rolling, final: true) : nil
        rolling.removeAll(keepingCapacity: true)
        lead.removeAll(keepingCapacity: true)
        quietCount = 0
        voicedCount = 0
        lastDraft = 0
        id += 1
        return job
    }
}

struct PhraseWorkQueue {
    private var finals: [PhraseJob] = []
    private var liveDraft: PhraseJob?
    private var latestFinalID = -1
    private var servedFinal = false
    private let finalLimit = 16

    mutating func enqueue(_ job: PhraseJob) -> Bool {
        if job.final {
            if let draft = liveDraft, draft.id <= job.id { liveDraft = nil }
            latestFinalID = max(latestFinalID, job.id)
            guard finals.count < finalLimit else { return false }
            finals.append(job)
        } else if job.id > latestFinalID {
            liveDraft = job
        }
        return true
    }

    func hasFinal(for id: Int) -> Bool { finals.contains { $0.id == id } }

    mutating func popNext() -> PhraseJob? {
        if !finals.isEmpty, !servedFinal || liveDraft == nil {
            servedFinal = true
            return finals.removeFirst()
        }
        let draft = liveDraft
        liveDraft = nil
        servedFinal = false
        return draft
    }

    mutating func removeAll() {
        finals.removeAll(keepingCapacity: true)
        liveDraft = nil
        latestFinalID = -1
        servedFinal = false
    }
}

struct CaptionTranslationJob {
    let id: Int
    let source: String
    let original: String
    let final: Bool
}

struct CaptionTranslationQueue {
    private var finals = [CaptionTranslationJob]()
    private var liveDraft: CaptionTranslationJob?
    private var servedFinal = false

    mutating func enqueue(_ job: CaptionTranslationJob) -> Bool {
        if job.final {
            guard finals.count < 16 else { return false }
            if let draft = liveDraft, draft.id <= job.id { liveDraft = nil }
            finals.append(job)
        } else {
            liveDraft = job
        }
        return true
    }

    mutating func next() -> CaptionTranslationJob? {
        // Finish older lines, but do not starve the draft currently on the watch.
        if !finals.isEmpty, !servedFinal || liveDraft == nil {
            servedFinal = true
            return finals.removeFirst()
        }
        defer { liveDraft = nil; servedFinal = false }
        return liveDraft
    }
}
#endif


// Requires fresh, consecutive microphone reports; missing packets cannot count as a pause.
struct SpeechPauseWindow {
    static let pause: TimeInterval = 1.15
    static let playbackTailGuard: TimeInterval = 0.45
    static let maxGap: TimeInterval = 0.65
    private var lastSample: TimeInterval?
    private var quietSince: TimeInterval?

    mutating func observe(voiced: Bool, now: TimeInterval) {
        if voiced { quietSince = nil }
        else if lastSample.map({ now - $0 > Self.maxGap }) != false || quietSince == nil {
            quietSince = now
        }
        lastSample = now
    }

    func isQuiet(now: TimeInterval) -> Bool {
        guard let quietSince, let lastSample else { return false }
        let age = now - lastSample
        return age >= 0 && age <= Self.maxGap && lastSample - quietSince >= Self.pause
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
    static func hasRepetitionLoop(_ text: String) -> Bool {
        let lower = text.lowercased().precomposedStringWithCanonicalMapping
        let words = lower.split { character in
            !character.isLetter && !character.isNumber
        }
        if hasRun(words, limits: [8, 5, 4, 4]) { return true }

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

enum SpeechRecognitionChoice: String, CaseIterable {
    case apple, whisper

    var label: String {
        switch self {
        case .apple: return "苹果本机优先（试验）"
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
