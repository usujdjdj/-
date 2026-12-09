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
for tick in 0...20 { pause.observe(voiced: true, now: Double(tick) / 10) }
pause.observe(voiced: false, now: 2.10)
expect(!pause.isQuiet(now: 2.10), "Speech must not be interrupted immediately")
pause.observe(voiced: false, now: 2.26)
expect(pause.isQuiet(now: 2.26), "A sustained utterance can play within 300 ms of quiet")
expect(!pause.isQuiet(now: 3), "Stale microphone activity must not trigger playback")
pause.observe(voiced: false, now: 3.0)
expect(!pause.isQuiet(now: 3), "An audio gap must reset the pause timer")
var shortPause = SpeechPauseWindow(debounce: 0.15)
shortPause.observe(voiced: true, now: 10)
shortPause.observe(voiced: false, now: 10.10)
expect(shortPause.isQuiet(now: 10.10), "Short phrases use a shorter endpoint")
var replay = PlaybackAudioBuffer()
for value in 0..<250 { replay.append(Data([UInt8(value)])) }
// The build 29 playback buffer already retains 192 packets.
expect(replay.count == 192, "Retain over 2 seconds of recent playback audio in bounded memory")
expect(replay.drain() == (58..<250).map { Data([UInt8($0)]) }, "Replay retained PCM in its original order")
expect(replay.drain().isEmpty, "Never replay audio twice")
print("Adaptive playback and audio replay checks passed")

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
var reconnect = StartupAudioBuffer()
for index in 0..<40 { reconnect.keepWhileDisconnected(Data([UInt8(index)])) }
expect(reconnect.count == StartupAudioBuffer.limit, "Temporary disconnects must have bounded audio backlog")
expect(reconnect.drain(with: Data([100])) == (8..<12).map { Data([UInt8($0)]) },
       "On reconnect send saved PCM in order, retaining the newest audio if the buffer filled")
print("Quiet speech and startup buffering checks passed")

let older = CaptionRevision(number: 1, final: false)
let newer = CaptionRevision(number: 2, final: false)
let finalRevision = CaptionRevision(number: 3, final: true)
expect(older < newer, "Discard out-of-order draft revisions")
expect(CaptionRevision(number: 4, final: false) < finalRevision, "A late draft cannot replace a final")
expect(!(finalRevision < finalRevision), "Ignore a duplicate response")

var stream = PhraseAssembler()
let first = stream.ingestStreaming(speech, receivedAt: 20.10)
expect(first.contains { if case let .audio(id, samples, startedAt) = $0 {
    return id == 0 && samples == speech && abs(startedAt - 20) < 0.001
}; return false }, "Feed Apple from the first audio packet before it has a snapshot")
expect(!first.contains { if case .job = $0 { return true }; return false }, "A first packet is not a complete draft")
var streamEnd = [PhraseUpdate]()
for tick in 1...2 { streamEnd += stream.ingestStreaming(speech, receivedAt: 20.10 + Double(tick) / 10) }
for tick in 1...8 { streamEnd += stream.ingestStreaming(quiet, receivedAt: 20.30 + Double(tick) / 10) }
expect(streamEnd.contains { if case let .job(job) = $0 {
    return job.id == 0 && job.final && abs((job.endpointAt ?? 0) - 20.30) < 0.001
}; return false }, "Measure final latency from the last voiced sample")
print("Stream routing and caption revision checks passed")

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

var race = RecognitionRace()
expect(race.accept(.apple, final: false), "Apple can render the first draft immediately")
expect(!race.accept(.whisper, final: false), "A late competing draft cannot change the winner")
expect(race.accept(.whisper, final: true), "A final has an independent race and can beat Apple")
expect(!race.accept(.apple, final: true), "Only the first usable final can be published")
var fallback = RecognitionRace()
expect(fallback.accept(.whisper, final: false), "Whisper partials never wait for Apple's final")
expect(fallback.accept(.apple, final: true), "Apple can beat the concurrently running Whisper final")
var languages = SessionSpeechLanguage()
expect(languages.source == nil, "Probe at the start of a session")
languages.observe("zh", segment: 1)
expect(languages.source == "zh", "Reuse a known locale across phrases")
languages.observe(nil, segment: 2)
languages.observe("zh", segment: 0)
expect(languages.source == nil, "An older result cannot replace switch evidence")
languages.observe("vi", segment: 2)
expect(languages.source == "vi", "Reuse the new locale after a switch")
print("Recognition race and session language checks passed")

let photographedSymbols = String(repeating: "(", count: 29) + "\n" + String(repeating: "（", count: 30)
expect(!TranscriptQuality.isUsable(photographedSymbols), "Do not render or speak the reported symbol-only loops")
expect(TranscriptQuality.hasRepetitionLoop("你好" + String(repeating: "（(", count: 8)),
       "Reject mixed-width symbol loops attached to otherwise valid text")
expect(!TranscriptQuality.isUsable("？…… !"), "Punctuation alone is not speech")
expect(TranscriptQuality.isUsable("Xin chào (bạn)!"), "Keep Vietnamese punctuation and diacritics")
expect(TranscriptQuality.isUsable("100.000 ₫"), "Keep numbers, prices, and currency punctuation")
expect(TranscriptQuality.isUsable("你好，多少钱？"), "Keep normal Mandarin text")

var echo = SpeechPlaybackEchoFilter()
echo.began(segment: 0, language: "vi", text: "Xin chào, bạn khỏe không?", at: 10)
expect(echo.matches("Xin chào, bạn khỏe không!", segment: 1, language: "vi", startedAt: 10.2, final: true),
       "A recorded copy of the Watch output must not become a second spoken caption")
expect(echo.matches("Xin chào", segment: 1, language: "vi", startedAt: 10.2, final: false),
       "Do not flash drafts that are still just a prefix of playback")
expect(!echo.matches("Xin chào, tôi khỏe", segment: 1, language: "vi", startedAt: 10.2, final: true),
       "Preserve an actual reply during playback")
echo.ended(segment: 0, at: 11)
expect(!echo.matches("Xin chào, bạn khỏe không?", segment: 2, language: "vi", startedAt: 12, final: true),
       "A user can repeat the phrase once playback is over")
print("Caption quality and playback echo checks passed")
let domain = "UniVoice.Layout." + UUID().uuidString
let layoutDefaults = UserDefaults(suiteName: domain)!
var layoutBook = TranscriptTypographyBook()
let large = TranscriptTypography(fontSize: 21, lineHeight: 1.7, paragraphSpacing: 16,
                                 alignment: .justified, margin: 24, tracking: 0.75)
layoutBook.edit(large)
let firstLayout = try layoutBook.saveTemplate(named: " 中文排版 ")
layoutBook.useDefault()
let secondLayout = try layoutBook.saveTemplate(named: "默认备份")
layoutBook.select(firstLayout)
try layoutBook.write(to: layoutDefaults)
let reopenedDefaults = UserDefaults(suiteName: domain)!
var reopened = try TranscriptTypographyBook.load(from: reopenedDefaults)
expect(reopened.selectedID == firstLayout && reopened.current == large, "Restore all six layout settings and selected template")
expect(reopened.templates.first?.name == "中文排版", "Trim the saved name")
reopened.select(secondLayout)
expect(reopened.current == TranscriptPreset.commute.typography, "Saving the default preserves the displayed preset")
reopened.remove(secondLayout)
try reopened.write(to: reopenedDefaults)
let afterRemoval = try TranscriptTypographyBook.load(from: layoutDefaults)
expect(afterRemoval.selectedID == nil && afterRemoval.templates.count == 1, "Deletion survives reopening preferences")
do {
    try reopened.saveTemplate(named: " 中文排版 ")
    fatalError("Duplicate preset names must be rejected")
} catch TranscriptTypographyBook.NameIssue.duplicate { }
expect(TranscriptTypography(lineHeight: 2).bounded.lineHeight == 1.7, "Protect the specified line-height range")
let legacy = Data("""
{"current":{"fontSize":22,"lineHeight":1.6,"paragraphSpacing":8,"alignment":"leading","margin":12,"tracking":0.5},
"templates":[{"id":"1446383F-3E64-416D-946C-17ECE4D6ED67","name":"旧模板",
"typography":{"fontSize":22,"lineHeight":1.6,"paragraphSpacing":8,"alignment":"leading","margin":12,"tracking":0.5}}],
"selectedID":"1446383F-3E64-416D-946C-17ECE4D6ED67"}
""".utf8)
layoutDefaults.set(legacy, forKey: TranscriptTypographyBook.key)
var updatedLayout = try TranscriptTypographyBook.load(from: layoutDefaults)
expect(updatedLayout.displayTypography.fontSize == 22 && updatedLayout.displayTypography.tracking == 0.5,
       "Read the selected build 30 template without changing its typography")
updatedLayout.select(.night)
try updatedLayout.write(to: layoutDefaults)
let savedPreset = try TranscriptTypographyBook.load(from: layoutDefaults)
expect(savedPreset.displayPreset == .night && savedPreset.displayTypography.lineHeight == 1.12,
       "Persist the enlarged high-contrast preset without stretching its line height")
expect(savedPreset.templates.first?.name == "旧模板" && savedPreset.templates.first?.typography.fontSize == 22,
       "Switching presets keeps existing named templates")
expect(!AquaCaptionLayout.shouldStack(original: "多少钱？", translated: "Bao nhiêu tiền?", fontSize: 28),
       "Short bilingual captions use paired bubbles")
expect(AquaCaptionLayout.shouldStack(original: "请问，从这里去火车站怎么走？走路需要多长时间？",
                                    translated: "Đi đến ga như thế nào?", fontSize: 28),
       "Both scripts can trigger a full-width layout")
expect(AquaCaptionLayout.shouldStack(original: "你好", translated: "Xin chào. Hôm nay tôi cần đến sân bay.", fontSize: 28),
       "A long Vietnamese translation also forces full-width bubbles")
let broken = Data("invalid".utf8)
layoutDefaults.set(broken, forKey: TranscriptTypographyBook.key)
do {
    _ = try TranscriptTypographyBook.load(from: layoutDefaults)
    fatalError("A damaged template must report a read failure")
} catch is DecodingError { }
expect(layoutDefaults.data(forKey: TranscriptTypographyBook.key) == broken, "A failed read leaves stored data intact")
layoutDefaults.removePersistentDomain(forName: domain)
print("Typography persistence, selection, validation and deletion checks passed")
