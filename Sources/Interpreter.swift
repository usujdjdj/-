import SwiftUI
import AVFoundation
import WatchConnectivity

private struct Caption {
    let original: String
    let translation: String
    let target: String
}

@MainActor
private final class Interpreter: NSObject, ObservableObject, WCSessionDelegate {
    @Published var status = "准备就绪"
    @Published var caption: Caption?
    @Published var busy = false
    @Published var demo = false
    #if os(iOS)
    @Published var watchInstalled = false
    #endif
    private let session = WCSession.default
    private let speaker = AVSpeechSynthesizer()

    override init() {
        super.init()
        session.delegate = self
        session.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        #if os(iOS)
        let installed = session.isWatchAppInstalled
        Task { @MainActor in self.watchInstalled = installed }
        #endif
    }

    func showDemo() {
        let reverse = demo && caption?.target == "vi"
        caption = reverse
            ? Caption(original: "Một trăm nghìn đồng.", translation: "十万越南盾。", target: "zh-Hans")
            : Caption(original: "这个多少钱？", translation: "Cái này bao nhiêu tiền?", target: "vi")
        demo = true
    }

    func clearDemo() {
        if demo {
            demo = false
            caption = nil
        }
    }

    func speak() {
        guard let caption else { return }
        let utterance = AVSpeechUtterance(string: caption.translation)
        utterance.voice = AVSpeechSynthesisVoice(language: caption.target == "vi" ? "vi-VN" : "zh-CN")
        speaker.stopSpeaking(at: .immediate)
        speaker.speak(utterance)
    }

    #if os(watchOS)
    @Published var recording = false
    private var recorder: AVAudioRecorder?
    private var pendingID: String?
    private var pendingURL: URL?
    private var recordingLimit: Task<Void, Never>?
    private var replyLimit: Task<Void, Never>?

    func toggle() async {
        if recording { finish(); return }
        guard !busy else { return }
        busy = true
        defer { busy = false }
        guard session.activationState == .activated, session.isCompanionAppInstalled else {
            status = "请在配对的 iPhone 上安装并打开中越同传"
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            status = "请在设置中允许麦克风访问"
            return
        }

        clearDemo()
        let id = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".wav")
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let audio = try AVAudioRecorder(url: url, settings: settings)
            guard audio.record() else { throw PrototypeError.message("无法开始录音") }
            recorder = audio
            pendingID = id
            pendingURL = url
            recording = true
            status = "收音中"
            recordingLimit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false)
            try? FileManager.default.removeItem(at: url)
            status = error.localizedDescription
        }
    }

    private func finish() {
        guard recording, let pendingID, let pendingURL else { return }
        recordingLimit?.cancel()
        recordingLimit = nil
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        recording = false
        status = "等待 iPhone 翻译…"
        busy = true
        let transfer = session.transferFile(pendingURL, metadata: ["id": pendingID])
        replyLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(65))
            guard !Task.isCancelled, let self, self.pendingID == pendingID else { return }
            transfer.cancel()
            try? FileManager.default.removeItem(at: pendingURL)
            self.clearPending()
            self.status = "未收到回复，请打开 iPhone App 后重试"
        }
    }

    nonisolated func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        let url = transfer.file.fileURL
        let id = transfer.file.metadata?["id"] as? String
        let message = error?.localizedDescription
        try? FileManager.default.removeItem(at: url)
        Task { @MainActor in
            guard id == self.pendingID, let message else { return }
            self.clearPending()
            self.status = message
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let id = context["id"] as? String
        let original = context["original"] as? String
        let translation = context["translation"] as? String
        let target = context["target"] as? String
        let error = context["error"] as? String
        Task { @MainActor in
            guard id != nil, id == self.pendingID else { return }
            self.clearPending()
            if let original, let translation, let target {
                self.caption = Caption(original: original, translation: translation, target: target)
                self.status = target == "vi" ? "中文 → Tiếng Việt" : "Tiếng Việt → 中文"
            } else {
                self.status = error ?? "翻译失败"
            }
        }
    }

    private func clearPending() {
        replyLimit?.cancel()
        replyLimit = nil
        busy = false
        pendingID = nil
        pendingURL = nil
    }

    #else
    @AppStorage("speechRegion") var speechRegion = ""
    @AppStorage("translatorRegion") var translatorRegion = ""
    @Published var speechKey = ""
    @Published var translatorKey = ""

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor in self.watchInstalled = installed }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let id = file.metadata?["id"] as? String else { return }
        let audio = try? Data(contentsOf: file.fileURL)
        Task { @MainActor in await self.process(audio, id: id) }
    }

    private func process(_ audio: Data?, id: String) async {
        guard !busy else {
            try? session.updateApplicationContext(["id": id, "error": "iPhone 正在处理上一句，请重试"])
            return
        }
        busy = true
        defer { busy = false }
        clearDemo()
        status = "识别并翻译中…"
        do {
            guard let audio else { throw PrototypeError.message("无法读取录音") }
            let client = AzureClient(speechKey: speechKey, speechRegion: speechRegion,
                                     translatorKey: translatorKey, translatorRegion: translatorRegion)
            let result = try await client.translate(audio)
            caption = Caption(original: result.original, translation: result.translation, target: result.target)
            status = "翻译完成"
            try session.updateApplicationContext([
                "id": id, "original": result.original,
                "translation": result.translation, "target": result.target
            ])
        } catch {
            status = error.localizedDescription
            try? session.updateApplicationContext(["id": id, "error": status])
        }
    }
    #endif
}

private enum PrototypeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

@main
struct InterpreterApp: App {
    @StateObject private var model = Interpreter()

    var body: some Scene {
        WindowGroup {
            #if os(watchOS)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.demo ? "示例字幕" : model.status).font(.caption).foregroundStyle(.mint)
                    if let caption = model.caption {
                        Text(caption.original).font(.caption).foregroundStyle(.secondary)
                        Text(caption.translation).font(.title3.bold())
                        Button("播报", systemImage: "speaker.wave.2") { model.speak() }
                    }
                    Button(model.recording ? "结束这句" : "开始说话",
                           systemImage: model.recording ? "stop.fill" : "mic.fill") {
                        Task { await model.toggle() }
                    }
                    .tint(.mint)
                    .disabled(model.busy)
                    if !model.recording && !model.busy {
                        Button(model.demo ? "下一句示例" : "看字幕示例") { model.showDemo() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("中越同传")
            #else
            NavigationStack {
                Form {
                    Section("手表翻译") {
                        Label(model.watchInstalled ? "已检测到 Watch App" : "尚未检测到 Watch App",
                              systemImage: "applewatch")
                        Text(model.watchInstalled
                             ? "填好 Azure 配置后，在手表打开「中越同传」，点「开始说话」。试用时让 iPhone 保持此页打开。"
                             : "打开 iPhone 的 Watch App，在「我的手表」里查看「中越同传」是否已安装。")
                        Text(model.demo ? "示例字幕" : model.status)
                        if let caption = model.caption {
                            Text(caption.original).foregroundStyle(.secondary)
                            Text(caption.translation).font(.title2.bold())
                            Button("播报", systemImage: "speaker.wave.2") { model.speak() }
                        }
                        Button(model.demo ? "下一句示例" : "看字幕示例") { model.showDemo() }
                            .disabled(model.busy)
                    }
                    Section("语音服务") {
                        NavigationLink("配置 Azure 语音和翻译") {
                            Form {
                                TextField("Speech 区域（如 southeastasia）", text: $model.speechRegion)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                SecureField("Speech 密钥", text: $model.speechKey)
                                TextField("Translator 区域（全局资源可留空）", text: $model.translatorRegion)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                SecureField("Translator 密钥", text: $model.translatorKey)
                            }
                            .navigationTitle("Azure 配置")
                        }
                    }
                }
                .navigationTitle("中越同传")
            }
            #endif
        }
    }
}
