import SwiftUI
import AVFoundation
import WatchConnectivity
import OSLog
#if os(iOS)
import UIKit
import Combine
import WhisperKit
import MLKitTranslate
import MLKitCommon
#endif

enum WatchCaptionTheme: String, CaseIterable, Identifiable {
    case navy, charcoal, paper
    var id: String { rawValue }

    var label: String {
        switch self {
        case .navy: return "深蓝底白字"
        case .charcoal: return "黑底白字"
        case .paper: return "米白底黑字"
        }
    }

    var card: Color {
        switch self {
        case .navy: return Color(red: 0.06, green: 0.14, blue: 0.24)
        case .charcoal: return Color(white: 0.10)
        case .paper: return Color(red: 0.96, green: 0.94, blue: 0.88)
        }
    }

    var mainText: Color { self == .paper ? Color(white: 0.10) : .white }
    var sourceText: Color { self == .paper ? Color(white: 0.31) : Color(white: 0.80) }
}

private let latencyLog = Logger(subsystem: "com.prototype.zhvi", category: "Latency")
private func milliseconds(_ interval: TimeInterval) -> Int {
    Int((interval * 1000).rounded())
}

struct Caption: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let source: String
    let original: String
    let translated: String
    let final: Bool
    var engine: TranslationBackend? = nil
    var version: Int? = nil

    var revision: CaptionRevision { CaptionRevision(number: version ?? 0, final: final) }

    func withSimplifiedChinese() -> Caption {
        Caption(id: id, source: source,
                original: CaptionScript.normalize(original, language: source),
                translated: CaptionScript.normalize(translated, language: source == "vi" ? "zh" : "vi"),
                final: final, engine: engine, version: version)
    }
}

@MainActor
final class Interpreter: NSObject, ObservableObject, WCSessionDelegate {
    @Published var status = "正在连接…"
    @Published var captions: [Caption] = []
    @Published var running = false
    @Published var ready = false
    @Published var reachable = false
    @Published private(set) var watchCaptionTheme = WatchCaptionTheme(
        rawValue: UserDefaults.standard.string(forKey: "watchCaptionTheme") ?? ""
    ) ?? .navy
    let link = WCSession.default
    var runID = ""

    override init() {
        super.init()
        guard WCSession.isSupported() else { status = "此设备不支持手表连接"; return }
        link.delegate = self
        link.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in self.connectionChanged(reachable) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.connectionChanged(reachable) }
    }

    private func connectionChanged(_ value: Bool) {
        reachable = value
        #if os(watchOS)
        if !value {
            clearPhoneProbe()
            if running { stop(send: false) }
            if !starting { status = "手机已断开" }
        } else if !running {
            refreshPhoneConnection()
        }
        #else
        if !value && running { endSession(); status = "手表连接已断开" }
        if value { publishWatchSpeechSetting() }
        #endif
    }

    #if os(watchOS)
    private var engine: AVAudioEngine?
    private let speech = AVSpeechSynthesizer()
    private let playbackGate = WatchPlaybackGate()
    private var spokenSegments = Set<Int>()
    private var queuedSpeech = Set<ObjectIdentifier>()
    private var waitingSpeech: [(id: Int, queuedAt: TimeInterval, finalAt: TimeInterval?, utterance: AVSpeechUtterance)] = []
    private var playbackTask: Task<Void, Never>?
    private var watchSpeechEnabled = true
    @Published private(set) var watchVoiceChoices = UserDefaults.standard.dictionary(forKey: "watchVoiceChoices") as? [String: String] ?? [:]
    @Published private(set) var watchVoiceRate = WatchSpeechRate(rawValue: UserDefaults.standard.string(forKey: "watchVoiceRate") ?? "") ?? .natural
    @Published private(set) var watchVoicePitch = WatchSpeechPitch(rawValue: UserDefaults.standard.string(forKey: "watchVoicePitch") ?? "") ?? .original
    @Published private(set) var installedSpeechVoices: [AVSpeechSynthesisVoice] = []
    @Published private(set) var speechPreviewStatus: String?
    private var previewUtteranceID: ObjectIdentifier?
    private var didReadInstalledSpeechVoices = false
    private var watchSpeechRevision = -Double.infinity
    private var startAttemptID: String?
    private var phoneProbeID: String?
    private var phoneProbeTimeout: Task<Void, Never>?
    private var phoneClockOffset: TimeInterval?
    private var clockUncertainty: TimeInterval?
    private struct PhoneStartupReply {
        let ready: Bool
        let loading: Bool
        let reason: String
        let enabled: Bool?
        let revision: Double?
        let theme: String?
        let phoneUptime: TimeInterval?
        let receivedAt: TimeInterval
    }
    private var activeSpeechTiming: (utterance: ObjectIdentifier, segment: Int, finalAt: TimeInterval?, receivedAt: TimeInterval)?

    @Published var starting = false
    @Published private(set) var lastFinalCaption: Caption?
    @Published private(set) var liveWatchCaption: Caption?

    func refreshPhoneConnection() {
        guard !running, !starting else { return }
        guard link.activationState == .activated, link.isReachable else {
            clearPhoneProbe()
            status = "手机已断开"
            return
        }
        guard phoneProbeID == nil else { return }
        let nonce = UUID().uuidString
        phoneProbeID = nonce
        status = "正在检测手机…"
        phoneProbeTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.finishPhoneProbe(nonce, success: false)
        }
        link.sendMessage(["kind": "ping", "nonce": nonce], replyHandler: { [weak self] reply in
            let matches = reply["kind"] as? String == "pong" && reply["nonce"] as? String == nonce
            Task { @MainActor in self?.finishPhoneProbe(nonce, success: matches) }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.finishPhoneProbe(nonce, success: false) }
        })
    }

    private func clearPhoneProbe() {
        phoneProbeID = nil
        phoneProbeTimeout?.cancel()
        phoneProbeTimeout = nil
    }

    private func finishPhoneProbe(_ nonce: String, success: Bool) {
        guard phoneProbeID == nonce else { return }
        clearPhoneProbe()
        guard !running, !starting else { return }
        status = success && link.isReachable ? "手机已连接" : "手机已断开"
    }

    func toggle() async {
        if running {
            stop()
            refreshPhoneConnection()
            return
        }
        if let id = startAttemptID {
            startAttemptID = nil
            starting = false
            stop(send: false)
            cancelPhoneStart(id)
            status = "已取消"
            return
        }
        guard link.isReachable else { status = "手机已断开"; return }
        clearPhoneProbe()
        stopWatchVoicePreview()
        let id = UUID().uuidString
        startAttemptID = id
        starting = true
        status = "正在打开麦克风…"
        defer {
            if startAttemptID == id {
                startAttemptID = nil
                starting = false
            }
        }
        let hasPermission = await AVAudioApplication.requestRecordPermission()
        guard startAttemptID == id else { return }
        guard hasPermission else {
            status = "请在设置中允许麦克风"; return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default)
            speech.delegate = self
            try audio.setActive(true)
            let sender: PacketSender
            do {
                sender = try startMicrophone(id: id, voiceProcessing: true)
            } catch {
                sender = try startMicrophone(id: id, voiceProcessing: false)
            }
            status = "已收音，正在连接手机…"
            try await beginOnPhone(id)
            guard startAttemptID == id else { throw CancellationError() }
            runID = id
            spokenSegments.removeAll()
            captions.removeAll()
            lastFinalCaption = nil
            liveWatchCaption = nil
            running = true
            sender.enableForwarding()
            status = "同传中"
        } catch {
            cancelPhoneStart(id)
            guard startAttemptID == id else { return }
            if engine != nil { stop(send: false) }
            try? AVAudioSession.sharedInstance().setActive(false)
            status = error.localizedDescription
        }
    }

    private func startMicrophone(id: String, voiceProcessing: Bool) throws -> PacketSender {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceProcessing { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw LocalError.message("手表麦克风不可用")
        }
        let sender = PacketSender(session: link, id: id, converter: converter, target: target,
                                  voiceProcessing: input.isVoiceProcessingEnabled)
        let gate = playbackGate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sender.accept(buffer, gate: gate)
        }
        do {
            try engine.start()
            self.engine = engine
            latencyLog.notice("run=\(id, privacy: .public) watch_voice_processing=\(input.isVoiceProcessingEnabled)")
            return sender
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }

    private func cancelPhoneStart(_ id: String) {
        guard link.isReachable else { return }
        link.sendMessage(["kind": "stop", "session": id], replyHandler: nil, errorHandler: nil)
    }

    private func beginOnPhone(_ id: String) async throws {
        phoneClockOffset = nil
        clockUncertainty = nil
        for _ in 0..<16 {
            guard startAttemptID == id else { throw CancellationError() }
            let sentAt = ProcessInfo.processInfo.systemUptime
            let result = try await withCheckedThrowingContinuation { (c: CheckedContinuation<PhoneStartupReply, Error>) in
                link.sendMessage(["kind":"start", "session":id], replyHandler: { reply in
                    c.resume(returning: PhoneStartupReply(
                        ready: reply["ready"] as? Bool == true,
                        loading: reply["loading"] as? Bool == true,
                        reason: reply["reason"] as? String ?? "请先在 iPhone 准备离线模型",
                        enabled: reply["speechEnabled"] as? Bool,
                        revision: reply["speechRevision"] as? Double,
                        theme: reply["captionTheme"] as? String,
                        phoneUptime: reply["phoneUptime"] as? Double,
                        receivedAt: ProcessInfo.processInfo.systemUptime))
                }, errorHandler: { _ in
                    c.resume(throwing: LocalError.message("没能唤醒 iPhone，请确认手机在附近"))
                })
            }
            guard startAttemptID == id else { throw CancellationError() }
            if result.ready {
                if let phoneTime = result.phoneUptime, phoneTime.isFinite {
                    let halfRoundTrip = (result.receivedAt - sentAt) / 2
                    phoneClockOffset = sentAt + halfRoundTrip - phoneTime
                    clockUncertainty = halfRoundTrip
                }
                if let enabled = result.enabled, let revision = result.revision {
                    applyWatchSettings(enabled, theme: result.theme, revision: revision)
                }
                return
            }
            guard result.loading else { throw LocalError.message(result.reason) }
            status = "已收音，手机加载模型…"
            try await Task.sleep(for: .seconds(1))
        }
        throw LocalError.message("手机加载模型超时，请打开手机 App 后重试")
    }

    func stop(send: Bool = true) {
        playbackTask?.cancel()
        playbackTask = nil
        waitingSpeech.removeAll()
        queuedSpeech.removeAll()
        activeSpeechTiming = nil
        speech.stopSpeaking(at: .immediate)
        playbackGate.reset()
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        running = false
        status = "已停止"
        if send && link.isReachable && !runID.isEmpty {
            link.sendMessage(["kind":"stop", "session":runID], replyHandler: nil, errorHandler: nil)
        }
    }

    private func applyWatchSettings(_ enabled: Bool, theme: String?, revision: Double) {
        guard revision.isFinite, revision >= watchSpeechRevision else { return }
        watchSpeechRevision = revision
        if let theme, let choice = WatchCaptionTheme(rawValue: theme), choice != watchCaptionTheme {
            watchCaptionTheme = choice
            UserDefaults.standard.set(choice.rawValue, forKey: "watchCaptionTheme")
        }
        guard watchSpeechEnabled != enabled else { return }
        watchSpeechEnabled = enabled
        if !enabled {
            let wasSpeaking = !queuedSpeech.isEmpty
            playbackTask?.cancel()
            playbackTask = nil
            waitingSpeech.removeAll()
            queuedSpeech.removeAll()
            activeSpeechTiming = nil
            if wasSpeaking {
                speech.stopSpeaking(at: .immediate)
                playbackGate.finishPlayback()
                if running { status = "同传中" }
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String : Any]) {
        guard let enabled = applicationContext["speechEnabled"] as? Bool,
              let revision = applicationContext["speechRevision"] as? Double else { return }
        let theme = applicationContext["captionTheme"] as? String
        Task { @MainActor in self.applyWatchSettings(enabled, theme: theme, revision: revision) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String : Any]) {
        if message["kind"] as? String == "speechPreference",
           let enabled = message["speechEnabled"] as? Bool,
           let revision = message["speechRevision"] as? Double {
            let theme = message["captionTheme"] as? String
            Task { @MainActor in self.applyWatchSettings(enabled, theme: theme, revision: revision) }
            return
        }
        guard let run = message["session"] as? String else { return }
        if let error = message["error"] as? String {
            Task { @MainActor in
                guard run == self.runID else { return }
                self.stop(send: false)
                self.status = error
            }
            return
        }
        guard let id = message["segment"] as? Int, let source = message["source"] as? String,
              let original = message["original"] as? String,
              let translated = message["translated"] as? String else { return }
        let engine = (message["engine"] as? String).flatMap(TranslationBackend.init(rawValue:))
        let caption = Caption(id: id, source: source, original: original, translated: translated,
                              final: message["final"] as? Bool ?? false, engine: engine,
                              version: message["version"] as? Int)
        let phoneFinalAt = message["finalAt"] as? Double
        let receivedAt = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            guard run == self.runID, self.running else { return }
            if let existing = self.captions.firstIndex(where: { $0.id == id }) {
                guard self.captions[existing].revision < caption.revision else { return }
                self.captions[existing] = caption
            } else if self.captions.count < 12 || id > (self.captions.first?.id ?? -1) {
                self.captions.append(caption)
                self.captions.sort { $0.id < $1.id }
                if self.captions.count > 12 { self.captions.removeFirst(self.captions.count - 12) }
            }
            if id >= (self.liveWatchCaption?.id ?? -1) {
                self.liveWatchCaption = caption
            }
            if caption.final && id >= (self.lastFinalCaption?.id ?? -1) {
                self.lastFinalCaption = caption
            }
            self.speakFinal(caption, finalAt: phoneFinalAt, receivedAt: receivedAt)
        }
    }

    private func speakFinal(_ caption: Caption, finalAt: TimeInterval?, receivedAt: TimeInterval) {
        guard caption.final, !caption.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              spokenSegments.insert(caption.id).inserted, watchSpeechEnabled else { return }
        let target: WatchSpeechLanguage = caption.source == "zh" ? .vietnamese : .mandarin
        guard let voice = voiceForWatch(target) else {
            status = caption.source == "zh" ? "越南语语音不可用" : "中文语音不可用"
            return
        }
        let utterance = makeWatchUtterance(caption.translated, voice: voice)
        let localFinal = finalAt.flatMap { final in phoneClockOffset.map { final + $0 } }
        waitingSpeech.append((caption.id, receivedAt, localFinal, utterance))
        scheduleSpeech()
    }

    private func makeWatchUtterance(_ text: String, voice: AVSpeechSynthesisVoice) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * watchVoiceRate.multiplier
        utterance.pitchMultiplier = watchVoicePitch.multiplier
        utterance.postUtteranceDelay = 0.12
        return utterance
    }

    func previewWatchVoice(_ language: WatchSpeechLanguage) {
        guard !running && !starting else { return }
        stopWatchVoicePreview()
        guard let voice = voiceForWatch(language) else {
            speechPreviewStatus = "手表没有可用的\(language.title)语音"
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .default)
            try audio.setActive(true)
            speech.delegate = self
            let sample = language == .mandarin ? "你好，欢迎使用中越同传。" : "Xin chào. Rất vui được gặp bạn."
            let utterance = makeWatchUtterance(sample, voice: voice)
            previewUtteranceID = ObjectIdentifier(utterance)
            speechPreviewStatus = "试听：\(voice.name)"
            speech.speak(utterance)
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false)
            speechPreviewStatus = "无法试听，请检查手表音量和音频连接"
        }
    }

    func stopWatchVoicePreview() {
        guard previewUtteranceID != nil else { return }
        previewUtteranceID = nil
        speech.stopSpeaking(at: .immediate)
        if !running { try? AVAudioSession.sharedInstance().setActive(false) }
        speechPreviewStatus = nil
    }

    func refreshInstalledSpeechVoices() {
        installedSpeechVoices = AVSpeechSynthesisVoice.speechVoices()
        didReadInstalledSpeechVoices = true
    }

    func watchVoiceOptions(_ language: WatchSpeechLanguage) -> [AVSpeechSynthesisVoice] {
        installedSpeechVoices.filter { language.matches($0.language) }.sorted { left, right in
            if left.quality != right.quality { return left.quality.rawValue > right.quality.rawValue }
            let leftExact = left.language.caseInsensitiveCompare(language.rawValue) == .orderedSame
            let rightExact = right.language.caseInsensitiveCompare(language.rawValue) == .orderedSame
            if leftExact != rightExact { return leftExact }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    func chooseWatchVoice(_ id: String, language: WatchSpeechLanguage) {
        if id.isEmpty { watchVoiceChoices.removeValue(forKey: language.rawValue) }
        else if watchVoiceOptions(language).contains(where: { $0.identifier == id }) {
            watchVoiceChoices[language.rawValue] = id
        }
        UserDefaults.standard.set(watchVoiceChoices, forKey: "watchVoiceChoices")
    }

    func chooseWatchSpeechRate(_ rate: WatchSpeechRate) {
        watchVoiceRate = rate
        UserDefaults.standard.set(rate.rawValue, forKey: "watchVoiceRate")
    }

    func chooseWatchSpeechPitch(_ pitch: WatchSpeechPitch) {
        watchVoicePitch = pitch
        UserDefaults.standard.set(pitch.rawValue, forKey: "watchVoicePitch")
    }

    func watchVoiceName(_ language: WatchSpeechLanguage) -> String {
        voiceForWatch(language)?.name ?? "不可用"
    }

    private func voiceForWatch(_ language: WatchSpeechLanguage) -> AVSpeechSynthesisVoice? {
        if !didReadInstalledSpeechVoices { refreshInstalledSpeechVoices() }
        if let id = watchVoiceChoices[language.rawValue],
           let voice = AVSpeechSynthesisVoice(identifier: id), language.matches(voice.language) {
            return voice
        }
        if let best = watchVoiceOptions(language).first, best.quality.rawValue > 1 {
            return best
        }
        if let fallback = AVSpeechSynthesisVoice(language: language.rawValue), language.matches(fallback.language) {
            return fallback
        }
        return watchVoiceOptions(language).first
    }

    private func scheduleSpeech() {
        guard running, watchSpeechEnabled, playbackTask == nil, queuedSpeech.isEmpty, !waitingSpeech.isEmpty else { return }
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.running else { return }
                let now = ProcessInfo.processInfo.systemUptime
                // Keep old text in the captions, but don't read stale audio over the current conversation.
                self.waitingSpeech.removeAll { now - $0.queuedAt > 10 }
                if self.waitingSpeech.isEmpty {
                    self.playbackTask = nil
                    return
                }
                if self.playbackGate.tryBeginPlayback() {
                    self.playbackTask = nil
                    self.waitingSpeech.sort { $0.id < $1.id }
                    let next = self.waitingSpeech.removeFirst()
                    self.queuedSpeech = [ObjectIdentifier(next.utterance)]
                    self.status = "正在播报"
                    self.speech.speak(next.utterance)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(25)) }
                catch { return }
            }
        }
    }

    private func speechStarted(_ id: ObjectIdentifier, at startedAt: TimeInterval) {
        guard let timing = activeSpeechTiming, timing.utterance == id else { return }
        let local = milliseconds(startedAt - timing.receivedAt)
        let full = timing.finalAt.map { milliseconds(startedAt - $0) } ?? -1
        let uncertainty = clockUncertainty.map(milliseconds) ?? -1
        latencyLog.notice("run=\(self.runID, privacy: .public) segment=\(timing.segment) final_to_watch_start_ms=\(full) watch_receive_to_start_ms=\(local) clock_uncertainty_ms=\(uncertainty)")
    }

    private func speechEnded(_ id: ObjectIdentifier) {
        if previewUtteranceID == id {
            previewUtteranceID = nil
            if !running && !starting { try? AVAudioSession.sharedInstance().setActive(false) }
            speechPreviewStatus = "试听结束"
            return
        }
        guard queuedSpeech.remove(id) != nil, queuedSpeech.isEmpty else { return }
        activeSpeechTiming = nil
        playbackGate.finishPlayback()
        if running {
            status = "同传中"
            scheduleSpeech()
        }
    }
    #else
    @Published var preparing = false
    @Published private(set) var modelProgress: Double?
    @Published var foreground = false
    @Published private(set) var watchPlaybackEnabled = UserDefaults.standard.object(forKey: "watchPlaybackEnabled") as? Bool ?? true
    private var watchPlaybackRevision = UserDefaults.standard.double(forKey: "watchPlaybackRevision")
    @Published private(set) var speechBackend = SpeechRecognitionChoice(
        rawValue: UserDefaults.standard.string(forKey: "speechBackend") ?? ""
    ) ?? .apple
    @Published private(set) var speechBackendStatus = "苹果识别待检查"
    @Published private(set) var appleSpeechNeedsPermission = false
    private let recognition = LiveSpeechPipeline()
    @Published private(set) var translationBackend = TranslationBackend(
        rawValue: UserDefaults.standard.string(forKey: "translationBackend") ?? ""
    ) ?? .google
    @Published private(set) var appleTranslationReady = false
    @Published private(set) var translationBackendStatus = "Google 离线"
    private var appleTranslator: Any?
    private var appleCheck: Task<Void, Never>?
    private var didCheckOnOpen = false
    private var modelIssue = "请先在 iPhone 准备离线模型"
    private var model: WhisperKit?
    private var zhToVi: Translator?
    private var viToZh: Translator?
    private var assembler = PhraseAssembler()
    private struct LiveLine {
        var text: String
        var source: String
        var revision = 0
        var final = false
        var translationTicket = 0
        var translatingText: String?
        var translation: Task<Void, Never>?
        var translatedText: String?
        var startedAt: TimeInterval
        var endpointAt: TimeInterval?
        var didLogDraft = false
        var didLogDraftTranslation = false
        var speechEngine: String = ""
    }

    private var liveLines: [Int: LiveLine] = [:]
    private var audioAt = Date.distantPast
    private var watchdog: Task<Void, Never>?
    private var previousIdleTimerSetting: Bool?
    @Published private(set) var history: [SavedConversation] = []
    private var historyLoaded = false
    private var historyPending = false
    private var historyWriteInFlight = false
    private var historyRevision = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var cachedModelFailed = false
    @Published private(set) var historyError = false
    private var sessionStartedAt = Date()
    private var deletedSessionIDs = Set<String>()

    func deleteHistory(_ offsets: IndexSet) {
        guard historyLoaded, UIApplication.shared.isProtectedDataAvailable else { historyError = true; return }
        let ids = offsets.map { history[$0].id }
        var remaining = history
        remaining.remove(atOffsets: offsets)
        do {
            try ConversationStore.save(remaining)
            history = remaining
            deletedSessionIDs.formUnion(ids)
            historyRevision += 1
            historyPending = false
            historyError = false
        } catch { historyError = true }
    }

    private func remember(_ caption: Caption, session id: String) {
        guard caption.final, !deletedSessionIDs.contains(id) else { return }
        if let index = history.firstIndex(where: { $0.id == id }) {
            if let line = history[index].lines.firstIndex(where: { $0.id == caption.id }) {
                history[index].lines[line] = caption
            } else {
                history[index].lines.append(caption)
                history[index].lines.sort { $0.id < $1.id }
            }
        } else {
            history.insert(SavedConversation(id: id, startedAt: sessionStartedAt, lines: [caption]), at: 0)
        }
        historyRevision += 1
        historyPending = true
        saveHistoryIfUnlocked()
    }

    func saveHistoryIfUnlocked() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        do {
            if !historyLoaded {
                let local = try ConversationStore.load()
                let pendingIDs = Set(history.map(\.id))
                history = (history + local.filter { !pendingIDs.contains($0.id) })
                    .sorted { $0.startedAt > $1.startedAt }
                historyLoaded = true
            }
            guard historyPending, !historyWriteInFlight else { return }
            historyWriteInFlight = true
            let revision = historyRevision
            ConversationStore.saveAsync(history) { [weak self] success in
                Task { @MainActor in
                    guard let self else { return }
                    self.historyWriteInFlight = false
                    if revision == self.historyRevision {
                        if success { self.historyPending = false }
                        self.historyError = !success
                    } else if success {
                        self.saveHistoryIfUnlocked()
                    } else if self.historyPending {
                        self.historyError = true
                    }
                    self.releaseBackgroundTimeIfIdle()
                }
            }
        } catch { historyError = true }
    }

    func setForeground(_ value: Bool) {
        foreground = value
        if value {
            saveHistoryIfUnlocked()
            refreshSpeechBackendStatus()
            if translationBackend == .apple { refreshAppleTranslation() }
            if !didCheckOnOpen {
                didCheckOnOpen = true
                Task { await prepare(allowDownload: false) }
            }
        }
    }

    func enableAppleSpeech() async {
        guard foreground, speechBackend == .apple else { return }
        await AppleOfflineSpeech.requestAuthorization()
        refreshSpeechBackendStatus()
    }

    func chooseSpeechBackend(_ choice: SpeechRecognitionChoice) {
        speechBackend = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "speechBackend")
        recognition.choice = choice
        refreshSpeechBackendStatus()
        if choice == .apple && appleSpeechNeedsPermission {
            Task { await self.enableAppleSpeech() }
        }
    }

    private func refreshSpeechBackendStatus() {
        appleSpeechNeedsPermission = speechBackend == .apple && AppleOfflineSpeech.authorization == .notDetermined
        guard speechBackend == .apple else { speechBackendStatus = "识别：WhisperKit 离线"; return }
        guard AppleOfflineSpeech.authorization == .authorized else {
            speechBackendStatus = appleSpeechNeedsPermission
                ? "识别：苹果待授权，当前用 WhisperKit"
                : "识别：苹果未授权，当前用 WhisperKit"
            return
        }
        let supported = ["zh", "vi"].filter { recognition.canRecognize($0) }
        switch supported {
        case ["zh", "vi"]: speechBackendStatus = "识别：苹果本机优先 · 中越"
        case ["zh"]: speechBackendStatus = "识别：中文用苹果，越南语用 WhisperKit"
        case ["vi"]: speechBackendStatus = "识别：越南语用苹果，中文用 WhisperKit"
        default: speechBackendStatus = "识别：苹果本机不可用，当前用 WhisperKit"
        }
    }

    func chooseTranslationBackend(_ choice: TranslationBackend) {
        translationBackend = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "translationBackend")
        appleCheck?.cancel()
        appleCheck = nil
        appleTranslationReady = false
        if choice == .apple { refreshAppleTranslation() }
        else { translationBackendStatus = "Google 离线" }
    }

    private func refreshAppleTranslation() {
        guard translationBackend == .apple, appleCheck == nil else { return }
        #if canImport(Translation) && canImport(FoundationModels) && compiler(>=6.2)
        if #available(iOS 26.4, *) {
            translationBackendStatus = "正在检查苹果中越模型…"
            let translator = (appleTranslator as? AppleLocalTranslation) ?? AppleLocalTranslation()
            appleTranslator = translator
            appleCheck = Task { [weak self] in
                let readiness = await translator.checkAvailability()
                guard !Task.isCancelled, let self, self.translationBackend == .apple else { return }
                self.appleCheck = nil
                self.appleTranslationReady = readiness.ready
                self.translationBackendStatus = readiness.status
            }
            return
        }
        #endif
        appleTranslationReady = false
        translationBackendStatus = "苹果高保真需 iOS 26.4 或更新，当前用 Google 离线"
    }

    private func translateUsingSelectedBackend(_ text: String, source: String, google: Translator) async throws -> (String, TranslationBackend) {
        #if canImport(Translation) && canImport(FoundationModels) && compiler(>=6.2)
        if #available(iOS 26.4, *),
           translationBackend.effective(appleReady: appleTranslationReady) == .apple,
           let apple = appleTranslator as? AppleLocalTranslation {
            do {
                let translated = try await apple.translate(text, source: source)
                if translationBackend == .apple { translationBackendStatus = "苹果翻译 · 请求高保真" }
                return (translated, .apple)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if translationBackend == .apple {
                    appleTranslationReady = false
                    translationBackendStatus = "苹果本机翻译未能完成，已回退 Google 离线"
                }
            }
        }
        #endif
        let result: String = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            google.translate(text) { output, error in
                if let output { c.resume(returning: output) }
                else { c.resume(throwing: error ?? LocalError.message("未生成译文")) }
            }
        }
        return (result, .google)
    }

    private func holdBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Watch interpretation") { [weak self] in
            MainActor.assumeIsolated { self?.backgroundTimeExpired() }
        }
    }

    private func releaseBackgroundTime() {
        let current = backgroundTask
        backgroundTask = .invalid
        if current != .invalid { UIApplication.shared.endBackgroundTask(current) }
    }

    private func releaseBackgroundTimeIfIdle() {
        if !running && !preparing && !recognition.isBusy &&
            !liveLines.values.contains(where: { $0.translation != nil }) && !historyWriteInFlight {
            releaseBackgroundTime()
        }
    }

    private func backgroundTimeExpired() {
        defer { releaseBackgroundTime() }
        guard !foreground else { return }
        if running {
            let reason = "iPhone 后台时间已到，请打开手机 App 后重试"
            notifyWatch(reason)
            stopPhone(flush: false)
            status = reason
        }
    }

    private func speechCache(in base: URL) -> URL? {
        let previous = UserDefaults.standard.string(forKey: "offlineSpeechFolder")
            .map { base.appendingPathComponent($0, isDirectory: true) }
        let standard = base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-small", isDirectory: true)
        return [previous, standard].compactMap { $0 }.first { folder in
            ["MelSpectrogram", "AudioEncoder", "TextDecoder"].allSatisfy { name in
                let url = ModelUtilities.detectModelURL(inFolder: folder, named: name)
                return FileManager.default.fileExists(atPath: url.path)
            }
        }
    }

    private static func hasLanguage(_ language: TranslateLanguage) -> Bool {
        let remote = TranslateRemoteModel.translateRemoteModel(language: language)
        return ModelManager.modelManager().isModelDownloaded(remote)
    }

    func prepare(allowDownload: Bool = true) async {
        guard !preparing && !ready else { return }
        preparing = true
        modelProgress = nil
        cachedModelFailed = false
        if !allowDownload && !foreground { holdBackgroundTime() }
        status = "正在检查本机离线模型…"
        defer {
            preparing = false
            modelProgress = nil
            if !running { releaseBackgroundTime() }
        }
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                                   in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("OfflineSpeech", isDirectory: true)
            let cached = speechCache(in: base)
            let hasChinese = Self.hasLanguage(.chinese)
            let hasVietnamese = Self.hasLanguage(.vietnamese)
            if !allowDownload && (cached == nil || !hasChinese || !hasVietnamese) {
                let missing = [(cached == nil, "语音模型"), (!hasChinese, "中文包"), (!hasVietnamese, "越南语包")]
                    .filter { $0.0 }.map { $0.1 }.joined(separator: "、")
                cachedModelFailed = true
                status = "缺少\(missing)，请在 iPhone 上用 Wi-Fi 下载"
                modelIssue = status
                return
            }
            let folder: URL
            if let cached {
                folder = cached
            } else {
                status = "正在下载语音模型"
                folder = try await WhisperKit.download(variant: "openai_whisper-small", downloadBase: base) { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in
                        guard self.preparing, self.status == "正在下载语音模型",
                              fraction.isFinite, fraction >= 0, fraction <= 1 else { return }
                        self.modelProgress = max(self.modelProgress ?? 0, fraction)
                    }
                }
                modelProgress = nil
            }
            status = cached == nil ? "正在加载语音模型…" : "正在加载本机语音模型…"
            let speech = try await WhisperKit(WhisperKitConfig(
                model: "openai_whisper-small", downloadBase: base, modelFolder: folder.path,
                verbose: false, load: true, download: false
            ))
            if folder.path.hasPrefix(base.path + "/") {
                UserDefaults.standard.set(String(folder.path.dropFirst(base.path.count + 1)), forKey: "offlineSpeechFolder")
            }
            let zh = Translator.translator(options: TranslatorOptions(sourceLanguage: .chinese, targetLanguage: .vietnamese))
            let vi = Translator.translator(options: TranslatorOptions(sourceLanguage: .vietnamese, targetLanguage: .chinese))
            if !hasChinese || !hasVietnamese {
                status = "正在下载缺少的中越翻译包…"
                try await Self.download(zh)
                if !Self.hasLanguage(.chinese) || !Self.hasLanguage(.vietnamese) { try await Self.download(vi) }
            }
            model = speech; zhToVi = zh; viToZh = vi
            ready = true
            status = "离线模型已就绪"
        } catch {
            cachedModelFailed = true
            status = allowDownload ? "模型准备失败，请检查网络和存储空间后重试" : "本机模型未能加载，请在 iPhone 上点重试"
            modelIssue = status
        }
    }

    private static func download(_ translator: Translator) async throws {
        let conditions = ModelDownloadConditions(allowsCellularAccess: false, allowsBackgroundDownloading: false)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            translator.downloadModelIfNeeded(with: conditions) { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }

    func toggleWatchPlayback() {
        watchPlaybackEnabled.toggle()
        UserDefaults.standard.set(watchPlaybackEnabled, forKey: "watchPlaybackEnabled")
        publishUpdatedWatchSettings()
    }

    func selectWatchCaptionTheme(_ choice: WatchCaptionTheme) {
        guard choice != watchCaptionTheme else { return }
        watchCaptionTheme = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "watchCaptionTheme")
        publishUpdatedWatchSettings()
    }

    private func publishUpdatedWatchSettings() {
        watchPlaybackRevision = max(Date().timeIntervalSince1970, watchPlaybackRevision + 0.001)
        UserDefaults.standard.set(watchPlaybackRevision, forKey: "watchPlaybackRevision")
        publishWatchSpeechPreferenceAndNotify()
    }

    private var watchSpeechPreference: [String: Any] {
        ["speechEnabled": watchPlaybackEnabled, "speechRevision": watchPlaybackRevision,
         "captionTheme": watchCaptionTheme.rawValue]
    }

    private func publishWatchSpeechSetting() {
        guard link.activationState == .activated else { return }
        try? link.updateApplicationContext(watchSpeechPreference)
    }

    private func publishWatchSpeechPreferenceAndNotify() {
        publishWatchSpeechSetting()
        guard link.isReachable else { return }
        var message = watchSpeechPreference
        message["kind"] = "speechPreference"
        link.sendMessage(message, replyHandler: nil, errorHandler: nil)
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String : Any],
                             replyHandler: @escaping ([String : Any]) -> Void) {
        if message["kind"] as? String == "ping", let nonce = message["nonce"] as? String {
            replyHandler(["kind": "pong", "nonce": nonce])
            return
        }
        guard message["kind"] as? String == "start", let id = message["session"] as? String else {
            replyHandler(["ready":false]); return
        }
        Task { @MainActor in
            if self.ready {
                if !self.running || self.runID != id { self.beginSession(id) }
                var response = self.watchSpeechPreference
                response["ready"] = true
                response["phoneUptime"] = ProcessInfo.processInfo.systemUptime
                replyHandler(response)
            } else if self.preparing {
                replyHandler(["ready":false, "loading":true])
            } else if !self.cachedModelFailed {
                self.holdBackgroundTime()
                replyHandler(["ready":false, "loading":true])
                Task { await self.prepare(allowDownload: false) }
            } else {
                replyHandler(["ready":false, "reason":self.modelIssue])
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String : Any]) {
        guard message["kind"] as? String == "stop", let id = message["session"] as? String else { return }
        Task { @MainActor in if self.runID == id { self.endSession() } }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        guard messageData.count >= 38, messageData.count <= 40_000,
              let id = String(data: messageData.prefix(36), encoding: .utf8) else { return }
        let data = messageData.dropFirst(36)
        guard data.count % 2 == 0 else { return }
        let samples: [Float] = data.withUnsafeBytes { raw in
            (0..<(raw.count / 2)).map { i in
                let word = UInt16(raw[2*i]) | (UInt16(raw[2*i+1]) << 8)
                return Float(Int16(bitPattern: word)) / 32768
            }
        }
        let receivedAt = ProcessInfo.processInfo.systemUptime
        // WatchConnectivity calls its delegate serially. Preserve that order
        // when replayed and live PCM arrive back-to-back.
        DispatchQueue.main.async {
            guard self.running, self.runID == id, let model = self.model else { return }
            self.audioAt = Date()
            for update in self.assembler.ingestStreaming(samples, receivedAt: receivedAt) {
                self.recognition.feed(update, model: model)
            }
        }
    }

    private func beginSession(_ id: String) {
        watchdog?.cancel()
        holdBackgroundTime()
        runID = id
        sessionStartedAt = Date()
        deletedSessionIDs.removeAll()
        assembler = PhraseAssembler()
        recognition.reset()
        recognition.choice = speechBackend
        for line in liveLines.values { line.translation?.cancel() }
        liveLines.removeAll()
        recognition.transcript = { [weak self] segment, transcript, startedAt, endpoint in
            self?.receiveTranscript(transcript, id: segment, startedAt: startedAt, endpoint: endpoint)
        }
        recognition.discarded = { [weak self] segment in
            self?.finishUnrecognized(segment)
        }
        captions.removeAll()
        audioAt = Date()
        running = true
        status = "正在听"
        if foreground && previousIdleTimerSetting == nil {
            previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.runID == id, self.running else { return }
                if Date().timeIntervalSince(self.audioAt) > 8 {
                    self.endSession()
                    self.notifyWatch("没有收到手表声音，请重新开始")
                    return
                }
            }
        }
    }

    private func endSession() { stopPhone(flush: true) }

    private func stopPhone(flush: Bool) {
        if let previousIdleTimerSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
            self.previousIdleTimerSetting = nil
        }
        running = false
        watchdog?.cancel()
        watchdog = nil
        if flush {
            let segment = assembler.id
            if let model {
                if let final = assembler.finish() { recognition.feed(.job(final), model: model) }
                else { recognition.feed(.discard(id: segment), model: model) }
            }
        } else {
            recognition.reset()
            for line in liveLines.values { line.translation?.cancel() }
            liveLines.removeAll()
            assembler = PhraseAssembler()
            runID = ""
        }
        if flush {
            saveHistoryIfUnlocked()
            releaseBackgroundTimeIfIdle()
        } else {
            releaseBackgroundTime()
        }
        status = "已停止"
    }

    private func notifyWatch(_ error: String) {
        guard link.isReachable, !runID.isEmpty else { return }
        link.sendMessage(["session": runID, "error": error], replyHandler: nil, errorHandler: nil)
    }

    private func receiveTranscript(_ transcript: LiveSpeechPipeline.Transcript, id: Int,
                                   startedAt: TimeInterval, endpoint: TimeInterval?) {
        let text = CaptionScript.normalize(transcript.text, language: transcript.source)
        var line = liveLines[id] ?? LiveLine(text: "", source: transcript.source, startedAt: startedAt)
        guard !line.final else { return }
        let previous = line.text
        let sourceChanged = line.source != transcript.source
        let existing = captions.first(where: { $0.id == id })
        if sourceChanged || !text.hasPrefix(line.translatingText ?? previous) {
            line.translation?.cancel()
            line.translation = nil
            line.translationTicket += 1
        }
        if sourceChanged || line.translatedText.map({ !text.hasPrefix($0) }) == true {
            line.translatedText = nil
        }
        line.source = transcript.source
        line.text = text
        line.final = transcript.final
        line.endpointAt = endpoint
        line.speechEngine = transcript.engine

        if !transcript.final && !line.didLogDraft {
            let delay = milliseconds(ProcessInfo.processInfo.systemUptime - startedAt)
            latencyLog.notice("run=\(self.runID, privacy: .public) segment=\(id) draft_ms=\(delay) speech=\(transcript.engine, privacy: .public)")
            line.didLogDraft = true
        }
        if transcript.final {
            line.translation?.cancel()
            line.translation = nil
            line.translationTicket += 1
        }
        liveLines[id] = line

        let translated = line.translatedText == nil ? "" : existing?.translated ?? ""
        let engine = translated.isEmpty ? nil : existing?.engine
        let canReuseFinal = transcript.final && line.translatedText == text && !translated.isEmpty
            && engine == translationBackend.effective(appleReady: appleTranslationReady)
        if canReuseFinal {
            render(id: id, translation: translated, engine: engine, final: true)
        } else {
            render(id: id, translation: translated, engine: engine, final: false)
            if transcript.final {
                startTranslation(text, for: id, final: true)
            } else if line.translation == nil && line.translatedText != text {
                // An unchanged revision for 250 ms, or a prefix confirmed by
                // two partials, can translate while recognition carries on.
                let stablePrefix = !previous.isEmpty && !sourceChanged && text.hasPrefix(previous) ? previous : nil
                startTranslation(stablePrefix ?? text, for: id, final: false, debounce: stablePrefix == nil)
            }
        }
    }

    private func startTranslation(_ text: String, for id: Int, final: Bool, debounce: Bool = false) {
        guard var line = liveLines[id],
              let translator = line.source == "zh" ? zhToVi : viToZh else { return }
        if !final && liveLines.values.filter({ !$0.final && $0.translation != nil }).count >= 2 { return }
        line.translationTicket += 1
        let ticket = line.translationTicket
        let session = runID
        let source = line.source
        line.translatingText = text
        line.translation = Task { [weak self] in
            if debounce {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard let self, self.runID == session,
                  let current = self.liveLines[id], current.translationTicket == ticket,
                  current.final == final, !Task.isCancelled,
                  final || (debounce ? current.text == text : current.text.hasPrefix(text)) else {
                self?.translationFinished(id: id, ticket: ticket, session: session)
                return
            }
            do {
                let (result, engine) = try await self.translateUsingSelectedBackend(text, source: source, google: translator)
                guard self.runID == session, !Task.isCancelled,
                      self.liveLines[id]?.translationTicket == ticket,
                      self.liveLines[id]?.text.hasPrefix(text) == true else { return }
                self.liveLines[id]?.translatedText = text
                self.render(id: id, translation: result, engine: engine, final: final)
            } catch {
                if final && self.runID == session && !Task.isCancelled && self.running {
                    self.status = "这句未能翻译，仍在收音…"
                }
            }
            self.translationFinished(id: id, ticket: ticket, session: session)
        }
        liveLines[id] = line
    }

    private func translationFinished(id: Int, ticket: Int, session: String) {
        guard runID == session, liveLines[id]?.translationTicket == ticket else { return }
        if liveLines[id]?.final == true { liveLines[id] = nil }
        else {
            liveLines[id]?.translation = nil
            liveLines[id]?.translatingText = nil
        }
        releaseBackgroundTimeIfIdle()
    }

    private func finishUnrecognized(_ id: Int) {
        liveLines.removeValue(forKey: id)?.translation?.cancel()
        releaseBackgroundTimeIfIdle()
    }

    private func render(id: Int, translation: String, engine: TranslationBackend?, final: Bool) {
        guard var line = liveLines[id] else { return }
        line.revision += 1
        let now = ProcessInfo.processInfo.systemUptime
        if !final && !translation.isEmpty && !line.didLogDraftTranslation {
            line.didLogDraftTranslation = true
            let delay = milliseconds(now - line.startedAt)
            latencyLog.notice("run=\(self.runID, privacy: .public) segment=\(id) draft_translation_ms=\(delay)")
        }
        liveLines[id] = line
        let caption = Caption(id: id, source: line.source, original: line.text, translated: translation,
                              final: final, engine: engine, version: line.revision).withSimplifiedChinese()
        if final {
            let delay = milliseconds(now - (line.endpointAt ?? line.startedAt))
            latencyLog.notice("run=\(self.runID, privacy: .public) segment=\(id) final_ms=\(delay) speech=\(line.speechEngine, privacy: .public)")
        }
        if let existing = captions.firstIndex(where: { $0.id == id }) {
            guard captions[existing].revision < caption.revision else { return }
            captions[existing] = caption
        } else {
            captions.append(caption)
            captions.sort { $0.id < $1.id }
        }
        if captions.count > 80 { captions.removeFirst(captions.count - 80) }
        if link.isReachable {
            var message: [String: Any] = ["session": runID, "segment": id, "source": caption.source,
                                          "original": caption.original, "translated": caption.translated,
                                          "final": final, "version": line.revision]
            if let engine { message["engine"] = engine.rawValue }
            if final { message["finalAt"] = now }
            link.sendMessage(message, replyHandler: nil, errorHandler: nil)
        }
        if final {
            remember(caption, session: runID)
            liveLines[id] = nil
            releaseBackgroundTimeIfIdle()
        }
    }
    #endif
}

enum LocalError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return text } }
}

@main
struct InterpreterApp: App {
    @StateObject private var model = Interpreter()
    @Environment(\.scenePhase) private var phase
    #if os(watchOS)
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @Environment(\.redactionReasons) private var redactionReasons
    @State private var watchControlsHidden = false
    @AppStorage("watchControlsRevealHintSeen") private var watchControlsRevealHintSeen = false
    @State private var watchVoiceSettingsPresented = false
    #else
    @State private var followLiveCaptions = true
    #endif
    var body: some Scene {
        WindowGroup {
            #if os(watchOS)
            Group {
            if luminanceReduced && model.running {
                VStack(alignment: .leading, spacing: 6) {
                    Label("同传中", systemImage: "waveform")
                        .font(.caption2.weight(.medium))
                    if !redactionReasons.contains(.privacy),
                       let caption = model.liveWatchCaption ?? model.lastFinalCaption {
                        Text(caption.translated.isEmpty ? caption.original : caption.translated)
                            .font(.headline.weight(.semibold))
                            .lineLimit(5)
                            .privacySensitive()
                    } else {
                        Text("抬腕查看字幕").font(.footnote)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(.horizontal, 10)
            } else {
                VStack(spacing: 0) {
                    if model.running && !watchControlsHidden { watchSessionHeader }
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                if !model.running { watchStatus }
                                if model.captions.isEmpty {
                                    Text(model.running ? "正在听…" : "中越同传").font(.headline)
                                }
                                if !model.running {
                                    Button {
                                        model.refreshInstalledSpeechVoices()
                                        watchVoiceSettingsPresented = true
                                    } label: {
                                        Label("播报声音", systemImage: "waveform").font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                    .disabled(model.starting)
                                }
                                ForEach(model.captions) { caption in
                                    watchCaption(caption, latest: caption.id == model.captions.last?.id)
                                }
                                Color.clear.frame(height: 1)
                                    .accessibilityHidden(true)
                                    .id("watch-live-bottom")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded {
                            if watchControlsHidden { revealWatchControls() }
                        })
                        .accessibilityAction(named: Text("显示同传控件")) { revealWatchControls() }
                        // Follow content changes, including when one draft grows
                        // under the same ID, rather than following only new rows.
                        .task(id: model.captions.last) {
                            guard model.running, model.captions.last != nil else { return }
                            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                            guard model.running, !Task.isCancelled else { return }
                            proxy.scrollTo("watch-live-bottom", anchor: .bottom)
                        }
                    }

                    if !model.running {
                        watchControl(running: false).frame(maxWidth: .infinity)
                    } else if watchControlsHidden && !watchControlsRevealHintSeen {
                        Button("轻点字幕显示控制") { revealWatchControls() }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            }
            .onChange(of: model.running, initial: true) { _, running in
                watchControlsHidden = running
            }
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { model.refreshPhoneConnection() }
            }
            .sheet(isPresented: $watchVoiceSettingsPresented) {
                WatchVoiceSettings(model: model)
            }
            #else
            NavigationStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            Label(model.reachable ? "手表已连接" : "等待手表连接", systemImage: "applewatch")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if !model.ready {
                                Text(model.status).font(.body)
                                if model.preparing {
                                    if let progress = model.modelProgress {
                                        ProgressView(value: progress) {
                                            Text("\(Int(progress * 100))%")
                                        }
                                    } else { ProgressView() }
                                } else {
                                    Button("准备或重试") { Task { await model.prepare() } }
                                        .buttonStyle(.borderedProminent)
                                    Text("已有模型会自动加载。缺少的模型才需要 Wi‑Fi 下载。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } else if model.captions.isEmpty {
                                Text(model.running ? "正在听…" : "在手表上点「开始同传」")
                                    .font(.title3.weight(.medium))
                                Text("试用时请保持手机 App 打开。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if model.ready {
                                HStack {
                                    Label(model.status, systemImage: model.running ? "circle.fill" : "circle")
                                        .font(.caption).foregroundStyle(model.running ? Color.blue : Color.secondary)
                                    Spacer()
                                    Text(model.translationBackendStatus)
                                        .font(.caption2).foregroundStyle(.secondary)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                            Text(model.speechBackendStatus).font(.caption2).foregroundStyle(.secondary)
                            if model.appleSpeechNeedsPermission {
                                Button("启用苹果离线语音识别") { Task { await model.enableAppleSpeech() } }
                                    .buttonStyle(.bordered)
                            }
                            ForEach(model.captions) { caption in
                                iphoneCaption(caption, latest: caption.id == model.captions.last?.id)
                            }
                            Color.clear
                                .frame(height: 1)
                                .accessibilityHidden(true)
                                .id("iphone-live-bottom")
                        }
                        .frame(maxWidth: 620, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { gesture in
                        if !model.captions.isEmpty && gesture.translation.height > 12 &&
                            gesture.translation.height > abs(gesture.translation.width) {
                            followLiveCaptions = false
                        }
                    })
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !followLiveCaptions && !model.captions.isEmpty {
                            Button {
                                followLiveCaptions = true
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo("iphone-live-bottom", anchor: .bottom)
                                }
                            } label: {
                                Label("回到最新", systemImage: "arrow.down")
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .onChange(of: model.running) { _, running in
                        if running { followLiveCaptions = true }
                    }
                    .task(id: model.captions.last) {
                        guard model.captions.last != nil, followLiveCaptions else { return }
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        guard followLiveCaptions, !Task.isCancelled else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo("iphone-live-bottom", anchor: .bottom)
                        }
                    }
                    .navigationTitle("实时字幕")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                Section("语音识别") {
                                    ForEach(SpeechRecognitionChoice.allCases, id: \.rawValue) { choice in
                                        Button {
                                            model.chooseSpeechBackend(choice)
                                        } label: {
                                            if choice == model.speechBackend {
                                                Label(choice.label, systemImage: "checkmark")
                                            } else {
                                                Text(choice.label)
                                            }
                                        }
                                    }
                                }
                                Section("翻译引擎") {
                                    ForEach(TranslationBackend.allCases) { engine in
                                        Button {
                                            model.chooseTranslationBackend(engine)
                                        } label: {
                                            if engine == model.translationBackend {
                                                Label(engine.menuLabel, systemImage: "checkmark")
                                            } else {
                                                Text(engine.menuLabel)
                                            }
                                        }
                                    }
                                }
                                Section("手表字幕配色") {
                                    ForEach(WatchCaptionTheme.allCases) { choice in
                                        Button {
                                            model.selectWatchCaptionTheme(choice)
                                        } label: {
                                            if choice == model.watchCaptionTheme {
                                                Label(choice.label, systemImage: "checkmark")
                                            } else {
                                                Text(choice.label)
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                            }
                            .accessibilityLabel("翻译与字幕设置")
                            .accessibilityValue(model.translationBackend.menuLabel)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                model.toggleWatchPlayback()
                            } label: {
                                Image(systemName: model.watchPlaybackEnabled ? "speaker.wave.2" : "speaker.slash")
                            }
                            .accessibilityLabel("手表播报")
                            .accessibilityValue(model.watchPlaybackEnabled ? "已开启" : "已关闭")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink("历史记录") { ConversationHistory(model: model) }
                        }
                    }
                }
            }
            .onChange(of: phase, initial: true) { _, value in model.setForeground(value == .active) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                model.saveHistoryIfUnlocked()
            }
            #endif
        }
    }

    #if os(iOS)
    private func iphoneCaption(_ caption: Caption, latest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(caption.source == "zh" ? "中文 → 越南语" : "越南语 → 中文")
                    .font(.caption).foregroundStyle(.secondary)
                if !caption.final {
                    Text("更新中").font(.caption2).foregroundStyle(Color.blue)
                }
                Spacer(minLength: 4)
                if let engine = caption.engine {
                    Text(engine.attribution).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(caption.original).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
            Text(caption.translated).font(.title3.weight(.semibold)).lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(latest ? Color.blue.opacity(0.08) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .combine)
    }
    #endif

    #if os(watchOS)
    private var watchStatus: some View {
        Label(model.status, systemImage: model.running ? "circle.fill" : "waveform")
            .font(.caption2)
            .foregroundStyle(model.running ? Color.blue : Color.secondary)
    }

    private func revealWatchControls() {
        watchControlsHidden = false
        watchControlsRevealHintSeen = true
    }

    private var watchSessionHeader: some View {
        HStack(alignment: .top, spacing: 4) {
            Button {
                watchControlsHidden = true
            } label: {
                watchStatus.lineLimit(2).padding(.top, 6)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("隐藏控制，不会停止同传；再轻点字幕恢复")
            watchControl(running: true)
        }
        .padding(.horizontal, 6)
    }

    private func watchCaption(_ caption: Caption, latest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(caption.original)
                .font(.caption2)
                .foregroundStyle(latest ? model.watchCaptionTheme.sourceText : Color.secondary)
                .lineLimit(latest ? nil : 2)
            Text(caption.translated)
                .font(latest ? .title3.weight(.semibold) : .footnote.weight(.medium))
                .foregroundStyle(latest ? model.watchCaptionTheme.mainText : Color.secondary)
                .lineLimit(latest ? nil : 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .background(latest ? model.watchCaptionTheme.card : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .privacySensitive()
    }

    private func watchControl(running: Bool) -> some View {
        Button {
            Task { await model.toggle() }
        } label: {
            Label(running ? "停止" : model.starting ? "取消" : "开始同传",
                  systemImage: running || model.starting ? "stop.fill" : "mic.fill")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .foregroundStyle(running ? Color.primary : Color.blue)
                .background((running ? Color.gray : Color.blue).opacity(0.22), in: Capsule())
                .padding(.top, running ? 2 : 0)
                .frame(minWidth: 44, minHeight: 44, alignment: running ? .top : .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    #endif
}

#if os(watchOS)
struct WatchVoiceSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let status = model.speechPreviewStatus {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }

                Section("语速") {
                    ForEach(WatchSpeechRate.allCases) { rate in
                        choiceRow(rate.label, selected: model.watchVoiceRate == rate) {
                            model.chooseWatchSpeechRate(rate)
                        }
                    }
                }

                Section("音高") {
                    ForEach(WatchSpeechPitch.allCases) { pitch in
                        choiceRow(pitch.label, selected: model.watchVoicePitch == pitch) {
                            model.chooseWatchSpeechPitch(pitch)
                        }
                    }
                }

                ForEach(WatchSpeechLanguage.allCases) { language in
                    Section(language.title) {
                        let voices = model.watchVoiceOptions(language)
                        let saved = model.watchVoiceChoices[language.rawValue] ?? ""
                        let selected = voices.contains { $0.identifier == saved } ? saved : ""
                        Text("当前：" + model.watchVoiceName(language))
                            .font(.caption2).foregroundStyle(.secondary)
                        Button {
                            model.previewWatchVoice(language)
                        } label: {
                            Label("试听" + language.title, systemImage: "play.fill")
                        }
                        choiceRow("自动选择", selected: selected.isEmpty) {
                            model.chooseWatchVoice("", language: language)
                            model.previewWatchVoice(language)
                        }
                        if voices.count < 2 {
                            Text("可选音色少，可在上面调音高和语速。").font(.caption2)
                        }
                        ForEach(voices, id: \.identifier) { voice in
                            choiceRow(voice.name + (voice.quality.rawValue > 1 ? " · 高音质" : ""), selected: selected == voice.identifier) {
                                model.chooseWatchVoice(voice.identifier, language: language)
                                model.previewWatchVoice(language)
                            }
                        }
                    }
                }
            }
            .navigationTitle("播报声音")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onDisappear { model.stopWatchVoicePreview() }
        }
    }

    private func choiceRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.blue) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension Interpreter: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let startedAt = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in self.speechStarted(id, at: startedAt) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.speechEnded(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.speechEnded(id) }
    }
}
#endif

#if os(iOS)
struct SavedConversation: Identifiable, Codable, Sendable {
    let id: String
    let startedAt: Date
    var lines: [Caption]
}

enum ConversationStore {
    private static let writer = DispatchQueue(label: "zhvi.local-history", qos: .utility)

    private static func location() throws -> URL {
        var directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("PrivateConversations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try directory.setResourceValues(settings)
        return directory.appendingPathComponent("history.json", isDirectory: false)
    }

    static func load() throws -> [SavedConversation] {
        try writer.sync {
            let url = try location()
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            return try JSONDecoder().decode([SavedConversation].self, from: Data(contentsOf: url)).map {
                SavedConversation(id: $0.id, startedAt: $0.startedAt, lines: $0.lines.map { $0.withSimplifiedChinese() })
            }
        }
    }

    static func save(_ history: [SavedConversation]) throws {
        // A delete follows all already queued writes, so an older snapshot cannot recreate deleted records.
        try writer.sync { try writeSnapshot(history) }
    }

    static func saveAsync(_ history: [SavedConversation], completion: @escaping @Sendable (Bool) -> Void) {
        writer.async {
            do { try writeSnapshot(history); completion(true) }
            catch { completion(false) }
        }
    }

    private static func writeSnapshot(_ history: [SavedConversation]) throws {
        let data = try JSONEncoder().encode(history)
        try data.write(to: location(), options: [.atomic, .completeFileProtection])
    }
}

struct ConversationHistory: View {
    @ObservedObject var model: Interpreter

    var body: some View {
        List {
            Section {
                if model.history.isEmpty {
                    Text("还没有同传记录").foregroundStyle(.secondary)
                }
                ForEach(model.history) { conversation in
                    NavigationLink {
                        ConversationDetail(model: model, id: conversation.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(conversation.startedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(conversation.lines.first?.original ?? "中越同传").lineLimit(1)
                        }
                    }
                }
                .onDelete(perform: model.deleteHistory)
            } footer: {
                Text("每场自动保存定稿的双语字幕。仅存在这台 iPhone，可左滑删除。不保存录音。")
            }
            if model.historyError {
                Text("历史记录未能写入，请检查可用空间。").foregroundStyle(.orange)
            }
        }
        .navigationTitle("历史记录")
    }
}

struct ConversationDetail: View {
    @ObservedObject var model: Interpreter
    let id: String

    var body: some View {
        List {
            if let conversation = model.history.first(where: { $0.id == id }) {
                ForEach(conversation.lines) { line in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(line.source == "zh" ? "中文 → 越南语" : "越南语 → 中文")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(line.original).foregroundStyle(.secondary)
                        Text(line.translated).fontWeight(.semibold)
                    }
                    .padding(.vertical, 3)
                    .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("同传记录")
    }
}
#endif
