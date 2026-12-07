import Foundation

#if os(iOS) || os(macOS) || os(Linux)

struct PhraseJob {
    let id: Int
    let samples: [Float]
    let final: Bool
}

struct PhraseAssembler {
    private var id = 0
    private var rolling = [Float]()
    private var lead = [Float]()
    private var quietCount = 0
    private var voicedCount = 0
    private var lastDraft = 0

    mutating func ingest(_ incoming: [Float]) -> [PhraseJob] {
        guard !incoming.isEmpty else { return [] }
        var output = [PhraseJob]()
        // Inspect shorter slices than transport packets to detect normal conversation pauses.
        for start in stride(from: 0, to: incoming.count, by: 800) {
            let block = incoming[start..<min(start + 800, incoming.count)]
            let power = block.reduce(Float(0)) { $0 + $1 * $1 } / Float(block.count)
            let voice = power > 0.000065
            if rolling.isEmpty && !voice {
                lead = Array((lead + block).suffix(3200))
                continue
            }
            if rolling.isEmpty {
                rolling = lead
                lead.removeAll(keepingCapacity: true)
            }
            rolling.append(contentsOf: block)
            if voice { voicedCount += block.count; quietCount = 0 }
            else { quietCount += block.count }

            if quietCount >= 12_800 || rolling.count >= 120_000 {
                if let job = finish() { output.append(job) }
            } else if voicedCount >= 16_000, rolling.count - lastDraft >= 19_200 {
                lastDraft = rolling.count
                output.append(.init(id: id, samples: rolling, final: false))
            }
        }
        return output
    }

    mutating func finish() -> PhraseJob? {
        let job = voicedCount >= 4_000 ? PhraseJob(id: id, samples: rolling, final: true) : nil
        rolling.removeAll(keepingCapacity: true)
        lead.removeAll(keepingCapacity: true)
        quietCount = 0
        voicedCount = 0
        lastDraft = 0
        id += 1
        return job
    }
}
#endif


// Requires fresh, consecutive microphone reports; missing packets cannot count as a pause.
struct SpeechPauseWindow {
    static let pause: TimeInterval = 1.15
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
