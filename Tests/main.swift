import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

let quiet = Array(repeating: Float(0), count: 1600)
let speech = Array(repeating: Float(0.15), count: 1600)
var a = PhraseAssembler()
for _ in 0..<20 { expect(a.ingest(quiet).isEmpty, "Silence must not create captions") }
var jobs = [PhraseJob]()
for _ in 0..<18 { jobs += a.ingest(speech) }
expect(jobs.contains(where: { !$0.final && $0.id == 0 }), "Show a draft before the speaker stops")
for _ in 0..<6 { jobs += a.ingest(quiet) }
expect(!jobs.contains(where: { $0.final }), "A short mid-sentence pause must not finalize")
for _ in 0..<2 { jobs += a.ingest(quiet) }
expect(jobs.filter { $0.final }.count == 1, "One final update per phrase")
expect(jobs.last?.id == 0, "Final must replace its draft")
for _ in 0..<6 { _ = a.ingest(speech) }
let next = a.finish()
expect(next?.id == 1 && next?.final == true, "Stop flushes the next phrase independently")
expect(a.finish() == nil, "Stop cannot duplicate a caption")
var b = PhraseAssembler()
var long = [PhraseJob]()
for _ in 0..<150 { long += b.ingest(speech) }
expect(long.contains(where: { $0.final }), "Long speech must be split automatically")
expect(long.allSatisfy { $0.samples.count <= 120_000 }, "Bound the decoded audio window")
print("Phrase assembler checks passed")

var pause = SpeechPauseWindow()
expect(!pause.isQuiet(now: 10), "No mic samples must not trigger playback")
for tick in 0...7 { pause.observe(voiced: false, now: Double(tick) / 10) }
expect(!pause.isQuiet(now: 0.7), "A short pause cannot trigger playback")
pause.observe(voiced: true, now: 0.8)
for tick in 9...19 { pause.observe(voiced: false, now: Double(tick) / 10) }
expect(!pause.isQuiet(now: 1.9), "A syllable must reset the pause timer")
for tick in 20...22 { pause.observe(voiced: false, now: Double(tick) / 10) }
expect(pause.isQuiet(now: 2.2), "A full observed pause releases queued playback")
expect(!pause.isQuiet(now: 3), "Stale microphone activity must not trigger playback")
pause.observe(voiced: false, now: 3.0)
expect(!pause.isQuiet(now: 3), "An audio gap must reset the pause timer")
print("Playback pause checks passed")

expect(CaptionScript.normalize("繁體中文，翻譯語音", language: "zh") == "繁体中文，翻译语音", "Chinese captions must use simplified characters")
expect(CaptionScript.normalize("Hôm nay là thứ mấy?", language: "vi") == "Hôm nay là thứ mấy?", "Vietnamese accents must not change")
expect(CaptionScript.normalize("今天星期几？", language: "zh") == "今天星期几？", "Existing simplified text must remain readable")
print("Caption script checks passed")

expect(WatchSpeechLanguage.mandarin.matches("zh-CN"), "Recognize Mandarin voice locale")
expect(!WatchSpeechLanguage.mandarin.matches("zh-HK"), "Do not pick Cantonese for Mandarin")
expect(WatchSpeechLanguage.vietnamese.matches("vi_VN"), "Recognize Vietnamese voice locale")
expect(!WatchSpeechLanguage.vietnamese.matches("en-US"), "Never offer an English voice for Vietnamese")
expect(WatchSpeechRate.relaxed.multiplier < WatchSpeechRate.natural.multiplier, "Slower preset must reduce rate")
print("Watch voice selection checks passed")
