import SwiftUI
import AVFoundation
import WatchConnectivity
#if os(iOS)
import UIKit
import Combine
import WhisperKit
import MLKitTranslate
import MLKitCommon
import OSLog

private let phoneAudioLog = Logger(subsystem: "com.prototype.zhvi", category: "PhoneAudio")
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

struct Caption: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let source: String
    let original: String
    let translated: String
    let final: Bool
    var engine: TranslationBackend? = nil
    var version: Int? = nil

    var revision: CaptionRevision { CaptionRevision(number: version ?? 0, final: final) }
    var hasUsableText: Bool {
        TranscriptQuality.isUsable(original) &&
            ((!final && translated.isEmpty) || TranscriptQuality.isUsable(translated))
    }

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
        if value {
            connectionGrace?.cancel()
            connectionGrace = nil
            if !running { refreshPhoneConnection() }
        } else {
            clearPhoneProbe()
            if running {
                guard connectionGrace == nil else { return }
                let session = runID
                connectionGrace = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(InterpreterSessionConnection.audioGrace)) }
                    catch { return }
                    guard let self, self.running, self.runID == session else { return }
                    self.connectionGrace = nil
                    guard !self.link.isReachable else { return }
                    self.stop(send: false)
                    self.status = "与 iPhone 的连接已中断"
                }
            } else if !starting {
                status = "手机已断开"
            }
        }
        #else
        // A reachability transition can happen while the wrist is lowered.
        // Terminate only when the existing audio watchdog detects missing PCM.
        if value {
            publishWatchSpeechSetting()
            flushWatchCaptions()
            if running { activatePhoneAudioIfNeeded() }
            if running, let latest = captions.last { sendCaptionToWatch(latest, finalAt: nil) }
        }
        #endif
    }

    #if os(watchOS)
    private var engine: AVAudioEngine?
    private var connectionGrace: Task<Void, Never>?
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
    @Published private(set) var microphonePermissionDenied = false
    @Published private(set) var checkingPhoneConnection = false
    @Published private(set) var lastFinalCaption: Caption?
    @Published private(set) var liveWatchCaption: Caption?
    @Published private(set) var phoneModelsReady: Bool?
    @Published private(set) var phoneModelsPreparing = false
    @Published private(set) var missingPhoneModels: [String] = []
    private var phoneModelRevision = -Double.infinity

    func refreshPhoneConnection() {
        guard !running, !starting else { return }
        if link.activationState == .notActivated { link.activate() }
        guard link.activationState == .activated, link.isReachable else {
            clearPhoneProbe()
            status = "手机已断开"
            return
        }
        guard phoneProbeID == nil else { return }
        let nonce = UUID().uuidString
        phoneProbeID = nonce
        checkingPhoneConnection = true
        if !microphonePermissionDenied { status = "正在检测手机…" }
        phoneProbeTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.finishPhoneProbe(nonce, success: false)
        }
        link.sendMessage(["kind": "ping", "nonce": nonce], replyHandler: { [weak self] reply in
            let matches = reply["kind"] as? String == "pong" && reply["nonce"] as? String == nonce
            let preferences = PhoneModelReadiness(reply)
            Task { @MainActor in
                guard let self, self.phoneProbeID == nonce else { return }
                if matches { self.applyPhoneModelReadiness(preferences) }
                self.finishPhoneProbe(nonce, success: matches)
            }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.finishPhoneProbe(nonce, success: false) }
        })
    }

    private func clearPhoneProbe() {
        phoneProbeID = nil
        checkingPhoneConnection = false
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
        guard phoneModelsReady != false else { return }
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
        microphonePermissionDenied = !hasPermission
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
        connectionGrace?.cancel()
        connectionGrace = nil
        playbackTask?.cancel()
        playbackTask = nil
        waitingSpeech.removeAll()
        queuedSpeech.removeAll()
        if let segment = activeSpeechTiming?.segment { sendPlaybackEvent(segment: segment, began: false) }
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
            if let segment = activeSpeechTiming?.segment { sendPlaybackEvent(segment: segment, began: false) }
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
        let readiness = PhoneModelReadiness(applicationContext)
        Task { @MainActor in
            self.applyPhoneModelReadiness(readiness)
            self.applyWatchSettings(enabled, theme: theme, revision: revision)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String : Any]) {
        if message["kind"] as? String == "speechPreference",
           let enabled = message["speechEnabled"] as? Bool,
           let revision = message["speechRevision"] as? Double {
            let theme = message["captionTheme"] as? String
            let readiness = PhoneModelReadiness(message)
            Task { @MainActor in
                self.applyPhoneModelReadiness(readiness)
                self.applyWatchSettings(enabled, theme: theme, revision: revision)
            }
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
        guard caption.hasUsableText else { return }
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

    private struct PhoneModelReadiness: Sendable {
        let ready: Bool?
        let preparing: Bool
        let missing: [String]
        let revision: Double

        init(_ message: [String: Any]) {
            ready = message["modelsReady"] as? Bool
            preparing = message["modelsPreparing"] as? Bool == true
            missing = message["missingModels"] as? [String] ?? []
            revision = message["speechRevision"] as? Double ?? 0
        }
    }

    private func applyPhoneModelReadiness(_ readiness: PhoneModelReadiness) {
        guard readiness.revision.isFinite, readiness.revision >= phoneModelRevision, let ready = readiness.ready else { return }
        phoneModelRevision = readiness.revision
        phoneModelsReady = ready
        phoneModelsPreparing = readiness.preparing
        missingPhoneModels = readiness.missing
    }

    private func speakFinal(_ caption: Caption, finalAt: TimeInterval?, receivedAt: TimeInterval) {
        guard caption.final, !caption.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              watchSpeechEnabled else { return }
        let target: WatchSpeechLanguage = caption.source == "zh" ? .vietnamese : .mandarin
        guard let voice = voiceForWatch(target) else {
            status = caption.source == "zh" ? "越南语语音不可用" : "中文语音不可用"
            return
        }
        guard spokenSegments.insert(caption.id).inserted else { return }
        let utterance = makeWatchUtterance(caption.translated, voice: voice)
        let localFinal = finalAt.flatMap { final in phoneClockOffset.map { final + $0 } }
        waitingSpeech.append((caption.id, receivedAt, localFinal, utterance))
        scheduleSpeech()
    }

    private func makeWatchUtterance(_ text: String, voice: AVSpeechSynthesisVoice) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.volume = 1
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * watchVoiceRate.multiplier
        utterance.pitchMultiplier = watchVoicePitch.multiplier
        utterance.postUtteranceDelay = 0.12
        return utterance
    }

    func previewWatchVoice(_ language: WatchSpeechLanguage) {
        guard !running && !starting else { return }
        stopWatchVoicePreview()
        guard let voice = voiceForWatch(language) else {
            speechPreviewStatus = interfaceFormat("手表没有可用的%@语音", language.title)
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .default)
            try audio.setActive(true)
            speech.delegate = self
            let sample = language == .mandarin ? "你好，很高兴认识你。" : "Xin chào. Rất vui được gặp bạn."
            let utterance = makeWatchUtterance(sample, voice: voice)
            previewUtteranceID = ObjectIdentifier(utterance)
            speechPreviewStatus = interfaceFormat("试听：%@", voice.name)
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
                    let utterance = ObjectIdentifier(next.utterance)
                    self.queuedSpeech = [utterance]
                    self.activeSpeechTiming = (utterance, next.id, next.finalAt, next.queuedAt)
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
        sendPlaybackEvent(segment: timing.segment, began: true)
    }

    private func speechEnded(_ id: ObjectIdentifier) {
        if previewUtteranceID == id {
            previewUtteranceID = nil
            if !running && !starting { try? AVAudioSession.sharedInstance().setActive(false) }
            speechPreviewStatus = "试听结束"
            return
        }
        guard queuedSpeech.remove(id) != nil, queuedSpeech.isEmpty else { return }
        if let segment = activeSpeechTiming?.segment { sendPlaybackEvent(segment: segment, began: false) }
        activeSpeechTiming = nil
        playbackGate.finishPlayback()
        if running {
            status = "同传中"
            scheduleSpeech()
        }
    }

    private func sendPlaybackEvent(segment: Int, began: Bool) {
        guard link.isReachable, !runID.isEmpty else { return }
        link.sendMessage(["kind": "speechPlayback", "session": runID, "segment": segment, "began": began],
                         replyHandler: nil, errorHandler: nil)
    }
    #else
    @Published var preparing = false
    @Published private(set) var preparationIssue: OfflinePreparationIssue?
    @Published private(set) var modelProgress: Double?
    @Published private(set) var speechDownloadProgress: OfflineSpeechDownload.Progress?
    @Published var foreground = false
    @Published private(set) var watchPlaybackEnabled = UserDefaults.standard.object(forKey: "watchPlaybackEnabled") as? Bool ?? true
    private var watchPlaybackRevision = UserDefaults.standard.double(forKey: "watchPlaybackRevision")
    @Published private(set) var speechBackend = SpeechRecognitionChoice(
        rawValue: UserDefaults.standard.string(forKey: "speechBackend") ?? ""
    ) ?? .apple
    @Published private(set) var speechBackendStatus = "苹果识别待检查"
    @Published private(set) var appleSpeechNeedsPermission = false
    @Published private(set) var appleSpeechPermissionDenied = false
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
    private var missingModels: [String] = []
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
        var speechEngine: String = ""
    }

    private var liveLines: [Int: LiveLine] = [:]
    private var playbackEcho = SpeechPlaybackEchoFilter()
    private var audioAt: TimeInterval = 0
    private var watchdog: Task<Void, Never>?
    private var previousIdleTimerSetting: Bool?
    @Published private(set) var history: [SavedConversation] = []
    @Published private(set) var historyLoaded = false
    private var historyPending = false
    private var historyWriteInFlight = false
    private var historyRevision = 0
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var phoneAudioActive = false
    private var phoneAudioInterrupted = false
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

    func retryHistoryAccess() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        historyError = false
        saveHistoryIfUnlocked()
    }

    func setForeground(_ value: Bool) {
        foreground = value
        syncPhoneIdleTimer()
        if value {
            if running {
                holdBackgroundTime()
                // iOS may omit the end notification when it suspended the app.
                phoneAudioInterrupted = false
                activatePhoneAudioIfNeeded()
            }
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
        appleSpeechPermissionDenied = speechBackend == .apple && AppleOfflineSpeech.authorization == .denied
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
        #if canImport(Translation) && compiler(>=6.2)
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
        #if canImport(Translation) && compiler(>=6.2)
        if #available(iOS 26.4, *),
           translationBackend.effective(appleReady: appleTranslationReady) == .apple,
           let apple = appleTranslator as? AppleLocalTranslation {
            do {
                let translated = try await apple.translate(text, source: source)
                guard TranscriptQuality.isUsable(translated) else {
                    throw LocalError.message("苹果翻译返回了无效字幕")
                }
                if translationBackend == .apple { translationBackendStatus = "苹果翻译 · 请求高保真" }
                return (translated, .apple)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if translationBackend == .apple {
                    translationBackendStatus = "苹果本机翻译本句未完成，已用 Google 离线"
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
        guard TranscriptQuality.isUsable(result) else { throw LocalError.message("翻译未生成可读字幕") }
        return (result, .google)
    }

    private func holdBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Watch interpretation") { [weak self] in
            MainActor.assumeIsolated { self?.backgroundTimeExpired() }
        }
    }

    private func activatePhoneAudioIfNeeded() {
        guard running, !phoneAudioActive, !phoneAudioInterrupted else { return }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .default, options: .mixWithOthers)
            try audio.setActive(true)
            phoneAudioActive = true
        } catch {
            // The Watch stream can still reach recognition if iOS refuses an
            // audio route. The existing connection watchdog handles loss.
            let failure = error as NSError
            phoneAudioLog.error("Phone audio activation failed: \(failure.domain, privacy: .public) \(failure.code)")
        }
    }

    private func deactivatePhoneAudio() {
        phoneAudioInterrupted = false
        guard phoneAudioActive else { return }
        phoneAudioActive = false
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            let failure = error as NSError
            phoneAudioLog.error("Phone audio deactivation failed: \(failure.domain, privacy: .public) \(failure.code)")
        }
    }

    func handlePhoneAudioInterruption(_ notification: Notification) {
        guard running, let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        switch type {
        case .began:
            phoneAudioInterrupted = true
            phoneAudioActive = false
        case .ended:
            phoneAudioInterrupted = false
            activatePhoneAudioIfNeeded()
        @unknown default: break
        }
    }

    func handlePhoneAudioRouteChange(_ notification: Notification) {
        guard running, let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: value),
              reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
        activatePhoneAudioIfNeeded()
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
            // UIKit's finite assertion is separate from the audio session.
            // Don't tear down live recognition when only the assertion expires.
            if phoneAudioActive {
                phoneAudioLog.notice("UIKit background assertion expired during an active audio session")
                return
            }
            let reason = "iPhone 后台时间已到，请打开手机 App 后重试"
            notifyWatch(reason)
            stopPhone(flush: false)
            status = reason
        }
    }

    private func speechCache(in base: URL) -> URL? {
        let previous = UserDefaults.standard.string(forKey: "offlineSpeechFolder")
            .map { base.appendingPathComponent($0, isDirectory: true) }
        let standard = OfflineSpeechDownload.modelFolder(in: base)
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
        preparationIssue = nil
        modelProgress = 0
        speechDownloadProgress = nil
        cachedModelFailed = false
        if !allowDownload && !foreground { holdBackgroundTime() }
        status = "正在检查苹果中越模型…"
        publishUpdatedWatchSettings()
        defer {
            preparing = false
            modelProgress = nil
            speechDownloadProgress = nil
            publishUpdatedWatchSettings()
            if !running { releaseBackgroundTime() }
        }
        do {
            refreshAppleTranslation()
            await appleCheck?.value
            modelProgress = 0.05
            let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                                   in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("OfflineSpeech", isDirectory: true)
            let cached = speechCache(in: base)
            let cachedTokenizer = OfflineSpeechDownload.tokenizerFolder(in: base, model: cached)
            let hasChinese = Self.hasLanguage(.chinese)
            let hasVietnamese = Self.hasLanguage(.vietnamese)
            missingModels = [(cached == nil || cachedTokenizer == nil, "语音模型"),
                             (!hasChinese, "中文包"), (!hasVietnamese, "越南语包")]
                .filter { $0.0 }.map(\.1)
            if !allowDownload && !missingModels.isEmpty {
                let missing = missingModels.map { interfaceText($0) }.formatted(.list(type: .and))
                cachedModelFailed = true
                preparationIssue = .missing
                status = interfaceFormat("缺少%@，请在 iPhone 上用 Wi-Fi 下载", missing)
                modelIssue = "请先在 iPhone 准备离线模型"
                return
            }
            if cached == nil || cachedTokenizer == nil { status = "正在下载语音模型" }
            let (folder, tokenizerFolder) = try await OfflineSpeechDownload.prepare(in: base, cachedModel: cached) { progress in
                Task { @MainActor in
                    guard self.preparing, self.status == "正在下载语音模型",
                          progress.fraction >= (self.speechDownloadProgress?.fraction ?? 0) else { return }
                    self.speechDownloadProgress = progress
                    self.modelProgress = 0.05 + 0.7 * progress.fraction
                }
            }
            speechDownloadProgress = nil
            modelProgress = 0.75
            status = cached == nil ? "正在加载语音模型…" : "正在加载本机语音模型…"
            if model == nil {
                model = try await WhisperKit(WhisperKitConfig(
                    model: OfflineSpeechDownload.variant, downloadBase: base, modelFolder: folder.path,
                    tokenizerFolder: tokenizerFolder,
                    verbose: false, load: true, download: false
                ))
            }
            missingModels.removeAll { $0 == "语音模型" }
            if folder.path.hasPrefix(base.path + "/") {
                UserDefaults.standard.set(String(folder.path.dropFirst(base.path.count + 1)), forKey: "offlineSpeechFolder")
            }
            let zh = Translator.translator(options: TranslatorOptions(sourceLanguage: .chinese, targetLanguage: .vietnamese))
            let vi = Translator.translator(options: TranslatorOptions(sourceLanguage: .vietnamese, targetLanguage: .chinese))
            if !hasChinese || !hasVietnamese {
                try await OfflineSpeechDownload.requireWiFi()
                status = "正在下载缺少的中越翻译包…"
                modelProgress = 0.8
                try await Self.download(zh)
                modelProgress = 0.9
                if !Self.hasLanguage(.chinese) || !Self.hasLanguage(.vietnamese) { try await Self.download(vi) }
            }
            zhToVi = zh; viToZh = vi
            missingModels = []
            modelProgress = 1
            ready = true
            status = "离线模型已就绪"
        } catch {
            cachedModelFailed = true
            let failure = error as NSError
            let nested = failure.userInfo[NSUnderlyingErrorKey] as? NSError
            phoneAudioLog.error("Offline preparation failed: \(failure.domain, privacy: .public) \(failure.code)")
            let networkErrors = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                                 NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost,
                                 NSURLErrorTimedOut, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed]
            let isNetworkFailure = [failure, nested].compactMap { $0 }.contains {
                $0.domain == NSURLErrorDomain && networkErrors.contains($0.code)
            }
            preparationIssue = isNetworkFailure ? .network : .unavailable
            if isNetworkFailure {
                status = "检查 iPhone 的 Wi‑Fi 连接，再继续下载。"
            } else if [failure, nested].compactMap({ $0 }).contains(where: {
                $0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileWriteOutOfSpace.rawValue
            }) {
                status = "存储空间不足，释放空间后重试。"
            } else {
                status = "离线模型未能准备，请在 iPhone 上点重试。"
            }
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
         "captionTheme": watchCaptionTheme.rawValue, "modelsReady": ready, "modelsPreparing": preparing,
         "missingModels": missingModels]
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
            Task { @MainActor in
                if !self.ready && !self.preparing && !self.cachedModelFailed {
                    Task { await self.prepare(allowDownload: false) }
                }
                var response = self.watchSpeechPreference
                response["kind"] = "pong"
                response["nonce"] = nonce
                replyHandler(response)
            }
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
        guard let kind = message["kind"] as? String, let id = message["session"] as? String else { return }
        if kind == "stop" {
            Task { @MainActor in if self.runID == id { self.endSession() } }
        } else if kind == "speechPlayback", let segment = message["segment"] as? Int,
                  let began = message["began"] as? Bool {
            let time = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                guard self.running, self.runID == id else { return }
                if began, let caption = self.captions.first(where: { $0.id == segment && $0.final }) {
                    self.playbackEcho.began(segment: segment, language: caption.source == "zh" ? "vi" : "zh",
                                            text: caption.translated, at: time)
                } else if !began {
                    self.playbackEcho.ended(segment: segment, at: time)
                }
            }
        }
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
            self.audioAt = receivedAt
            for update in self.assembler.ingestStreaming(samples, receivedAt: receivedAt) {
                self.recognition.feed(update, model: model)
            }
        }
    }

    private func beginSession(_ id: String) {
        watchdog?.cancel()
        holdBackgroundTime()
        runID = id
        playbackEcho = SpeechPlaybackEchoFilter()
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
        recognition.rejectsPlaybackEcho = { [weak self] id, source, text, start, final in
            self?.playbackEcho.matches(CaptionScript.normalize(text, language: source), segment: id,
                                       language: source, startedAt: start, final: final) == true
        }
        recognition.discarded = { [weak self] segment in
            self?.finishUnrecognized(segment)
        }
        captions.removeAll()
        audioAt = ProcessInfo.processInfo.systemUptime
        running = true
        activatePhoneAudioIfNeeded()
        status = "正在听"
        syncPhoneIdleTimer()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.runID == id, self.running else { return }
                if ProcessInfo.processInfo.systemUptime - self.audioAt > InterpreterSessionConnection.audioGrace {
                    self.endSession()
                    self.status = "手表音频已中断，请在手表重新开始"
                    self.notifyWatch("没有收到手表声音，请重新开始")
                    return
                }
            }
        }
    }

    private func endSession() { stopPhone(flush: true) }

    private func syncPhoneIdleTimer() {
        if foreground && running {
            if previousIdleTimerSetting == nil {
                previousIdleTimerSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            }
        } else if let previousIdleTimerSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerSetting
            self.previousIdleTimerSetting = nil
        }
    }

    private func stopPhone(flush: Bool) {
        running = false
        deactivatePhoneAudio()
        syncPhoneIdleTimer()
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
        guard TranscriptQuality.isUsable(text),
              !playbackEcho.matches(text, segment: id, language: transcript.source,
                                    startedAt: startedAt, final: transcript.final) else {
            if transcript.final {
                liveLines.removeValue(forKey: id)?.translation?.cancel()
                captions.removeAll { $0.id == id && !$0.final }
                releaseBackgroundTimeIfIdle()
            }
            return
        }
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
        liveLines[id] = line
        let caption = Caption(id: id, source: line.source, original: line.text, translated: translation,
                              final: final, engine: engine, version: line.revision).withSimplifiedChinese()
        guard caption.hasUsableText else { return }
        if let existing = captions.firstIndex(where: { $0.id == id }) {
            guard captions[existing].revision < caption.revision else { return }
            captions[existing] = caption
        } else {
            captions.append(caption)
            captions.sort { $0.id < $1.id }
        }
        if captions.count > 80 { captions.removeFirst(captions.count - 80) }
        sendCaptionToWatch(caption, finalAt: final ? now : nil)
        if final {
            remember(caption, session: runID)
            liveLines[id] = nil
            releaseBackgroundTimeIfIdle()
        }
    }

    private var pendingWatchCaptions: [[String: Any]] = []

    private func sendCaptionToWatch(_ caption: Caption, finalAt: TimeInterval?) {
        var message: [String: Any] = ["session": runID, "segment": caption.id, "source": caption.source,
                                      "original": caption.original, "translated": caption.translated,
                                      "final": caption.final, "version": caption.version ?? 0]
        if let engine = caption.engine { message["engine"] = engine.rawValue }
        if let finalAt { message["finalAt"] = finalAt }
        guard link.isReachable else {
            if caption.final { queueWatchCaption(message) }
            return
        }
        link.sendMessage(message, replyHandler: nil) { [weak self] _ in
            guard caption.final else { return }
            Task { @MainActor in self?.queueWatchCaption(message) }
        }
    }

    // Final captions drive the Watch's speech; never drop one silently.
    private func queueWatchCaption(_ message: [String: Any]) {
        let segment = message["segment"] as? Int
        pendingWatchCaptions.removeAll { ($0["segment"] as? Int) == segment }
        pendingWatchCaptions.append(message)
        if pendingWatchCaptions.count > 20 { pendingWatchCaptions.removeFirst(pendingWatchCaptions.count - 20) }
    }

    private func flushWatchCaptions() {
        guard link.isReachable, !pendingWatchCaptions.isEmpty else { return }
        let queued = pendingWatchCaptions
        pendingWatchCaptions.removeAll()
        for message in queued {
            link.sendMessage(message, replyHandler: nil) { [weak self] _ in
                Task { @MainActor in self?.queueWatchCaption(message) }
            }
        }
    }
    #endif
}

enum LocalError: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let text): return interfaceText(text) } }
}

@main
struct InterpreterApp: App {
    @StateObject private var model = Interpreter()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            #if os(watchOS)
            WatchInterpreterView(model: model)
                .environment(\.locale, interfaceLocale)
                .onChange(of: phase, initial: true) { _, value in
                    if value == .active { model.refreshPhoneConnection() }
                }
            #else
            PhoneInterpreterView(model: model)
                .environment(\.locale, interfaceLocale)
                .onChange(of: phase, initial: true) { _, value in
                    model.setForeground(value == .active)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                    model.saveHistoryIfUnlocked()
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                    model.handlePhoneAudioInterruption($0)
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) {
                    model.handlePhoneAudioRouteChange($0)
                }
            #endif
        }
    }
}

#if os(watchOS)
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

#endif

