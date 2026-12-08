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
expect(long.allSatisfy { $0.samples.count <= PhraseAssembler.maxSegmentSamples }, "Bound the decoded audio window")
expect(long.filter { $0.final }.count >= 2, "Continuous speaking must yield several finalized rows")
expect(long.contains { $0.id == 1 && !$0.final }, "The next line must start updating before its final")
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

let whispered = Array(repeating: Float(0.005), count: 1600)
var soft = PhraseAssembler()
for _ in 0..<8 { expect(soft.ingest(quiet).isEmpty, "Quiet background must not make drafts") }
var softJobs = [PhraseJob]()
for _ in 0..<10 { softJobs += soft.ingest(whispered) }
expect(softJobs.contains { !$0.final }, "Quiet speech should produce an early draft")
for _ in 0..<8 { softJobs += soft.ingest(quiet) }
expect(softJobs.contains { $0.final }, "Quiet speech must not be dropped")
var warm = StartupAudioBuffer()
for index in 0..<40 { warm.keepWhileStarting(Data([UInt8(index)])) }
expect(warm.count == StartupAudioBuffer.limit, "Startup audio must remain bounded in RAM")
expect(warm.drain(with: Data([100])) == (0..<4).map { Data([UInt8($0)]) }, "First words must be sent in order")
warm.discard()
expect(warm.count == 0, "Discard removes startup audio")
print("Quiet speech and startup buffering checks passed")

var speechWork = PhraseWorkQueue()
expect(speechWork.enqueue(PhraseJob(id: 0, samples: [0.1], final: false)), "Accept initial draft")
expect(speechWork.enqueue(PhraseJob(id: 0, samples: [0.2], final: true)), "Accept final")
expect(speechWork.enqueue(PhraseJob(id: 1, samples: [0.3], final: false)), "Accept next draft")
expect(speechWork.enqueue(PhraseJob(id: 1, samples: [0.4], final: false)), "Coalesce same phrase draft")
expect(speechWork.popNext()?.final == true, "Final work must run before drafts")
expect(speechWork.popNext()?.samples == [0.4], "Only the latest draft may be transcribed")
expect(speechWork.popNext() == nil, "No stale drafts can pile up")
expect(WatchSpeechPitch.lower.multiplier < 1 && WatchSpeechPitch.higher.multiplier > 1, "Pitch options must differ audibly")

expect(TranslationBackend.apple.effective(appleReady: false) == .google, "Requested Apple must fall back when device cannot translate")
expect(TranslationBackend.apple.effective(appleReady: true) == .apple, "Use Apple only after availability is checked")
expect(TranslationBackend.google.effective(appleReady: true) == .google, "Do not override the user's Google setting")
print("Translation engine routing checks passed")

let vietnameseLoop = "Cái này là một cái " + String(repeating: "mạng ", count: 34) + "mạ"
expect(TranscriptQuality.hasRepetitionLoop(vietnameseLoop), "Treat the reported Vietnamese loop as invalid before translation")
expect(TranscriptQuality.hasRepetitionLoop("Cái này " + String(repeating: "RẤT, đẹp! ", count: 5)), "Match phrase loops despite punctuation")
expect(TranscriptQuality.hasRepetitionLoop("这个是一个" + String(repeating: "网络", count: 20)), "Detect unspaced Chinese loops")
expect(!TranscriptQuality.hasRepetitionLoop("Không, không, không. Cái này rất đẹp, giá cũng rẻ."), "Keep normal speech repetitions")
expect(!TranscriptQuality.hasRepetitionLoop("Bạn muốn thử cái này không? Mạng ở đây hơi chậm."), "Keep ordinary Vietnamese")
expect(!TranscriptQuality.hasRepetitionLoop("好好好，这个真的很好用。"), "Keep natural Mandarin repeats")
expect(!TranscriptQuality.hasRepetitionLoop("今天星期几？今天星期几？"), "Keep a repeated real question")
print("Transcript loop regression checks passed")
expect(SpeechRecognitionChoice.localeIdentifier(for: "zh") == "zh-CN", "Route Mandarin to its Apple locale")
expect(SpeechRecognitionChoice.localeIdentifier(for: "vi") == "vi-VN", "Route Vietnamese to its Apple locale")
expect(SpeechRecognitionChoice.localeIdentifier(for: "en") == nil, "Don't dispatch other languages to Apple's Mandarin or Vietnamese recognizer")
print("Apple speech locale routing checks passed")
var fastSpeech = PhraseAssembler()
var fastJobs = [PhraseJob]()
for _ in 0..<25 { fastJobs += fastSpeech.ingest(speech) }
for _ in 0..<3 { fastJobs += fastSpeech.ingest(quiet) }
expect(fastJobs.contains { $0.final }, "Take a short breath as a cut in sustained speech")
var backloggedSpeech = PhraseWorkQueue()
expect(backloggedSpeech.enqueue(.init(id: 0, samples: [0], final: true)), "Queue first final audio")
expect(backloggedSpeech.enqueue(.init(id: 1, samples: [1], final: true)), "Queue second final audio")
expect(backloggedSpeech.enqueue(.init(id: 2, samples: [2], final: false)), "Queue newest live speech")
expect(backloggedSpeech.popNext()?.id == 0 && backloggedSpeech.popNext()?.id == 2 && backloggedSpeech.popNext()?.id == 1,
       "Don't starve live speech behind several pending finals")
var translationQueue = CaptionTranslationQueue()
expect(translationQueue.enqueue(.init(id: 0, source: "zh", original: "第一句", final: true)), "Keep finalized original")
expect(translationQueue.enqueue(.init(id: 1, source: "vi", original: "Xin chào", final: true)), "Keep second final")
expect(translationQueue.enqueue(.init(id: 2, source: "zh", original: "刚", final: false)), "Accept live text")
expect(translationQueue.enqueue(.init(id: 2, source: "zh", original: "刚才那句", final: false)), "Replace old draft")
expect(translationQueue.next()?.id == 0 && translationQueue.next()?.original == "刚才那句" &&
       translationQueue.next()?.id == 1 && translationQueue.next() == nil, "Translate only the newest draft without losing pending finals")
print("Fast speech and translation backlog checks passed")
