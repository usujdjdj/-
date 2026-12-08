#if os(iOS)
import SwiftUI
import UIKit

enum OfflinePreparationIssue: Equatable {
    case missing, network, unavailable
}

struct PhoneInterpreterView: View {
    @ObservedObject var model: Interpreter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var settingsPresented = false
    @State private var following = true

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if typeSize.isAccessibilitySize {
                            statuses.padding(.bottom, 12)
                        }
                        if !model.ready || model.captions.isEmpty {
                            entryState
                        } else {
                            if !model.running && model.status != "已停止" {
                                InterpreterStatusPill(title: model.status, icon: "info.circle",
                                                      foreground: InterpreterPalette.warning,
                                                      background: InterpreterPalette.warningPaper)
                                    .padding(.bottom, 12)
                            }
                            ForEach(model.captions) { caption in
                                if caption.id != model.captions.first?.id { Divider() }
                                PhoneTranscriptRow(caption: caption, emphasized: caption.id == model.captions.last?.id,
                                                   usesFlatLayout: true)
                                    .id(caption.id)
                            }
                        }
                        Color.clear.frame(height: 1)
                            .accessibilityHidden(true)
                            .id("latest-caption")
                    }
                    .frame(maxWidth: 608, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("transcript-scroll")
                .simultaneousGesture(DragGesture(minimumDistance: 14).onChanged { gesture in
                    if !model.captions.isEmpty && gesture.translation.height > 14 &&
                        gesture.translation.height > abs(gesture.translation.width) {
                        following = false
                    }
                })
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !following && !model.captions.isEmpty {
                        Button {
                            following = true
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                proxy.scrollTo("latest-caption", anchor: .bottom)
                            }
                        } label: {
                            Label("回到最新", systemImage: "arrow.down")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .background(InterpreterPalette.brand, in: Capsule())
                        .padding(8)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onChange(of: model.running) { _, running in
                    if running { following = true }
                }
                .onChange(of: model.captions.first?.id) { _, id in
                    if id == nil { following = true }
                }
                .task(id: model.captions.last) {
                    guard following, model.captions.last != nil else { return }
                    // One layout pass lets a growing caption keep its bottom in view.
                    do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                    guard following else { return }
                    proxy.scrollTo("latest-caption", anchor: .bottom)
                }
            }
            .background(InterpreterPalette.paper.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(InterpreterPalette.brand)
        .sheet(isPresented: $settingsPresented) {
            PhoneInterpreterSettings(model: model)
                .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Spacer()
                tools
            }
            heading
            if !typeSize.isAccessibilitySize { statuses }
        }
        .frame(maxWidth: 608, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private var statuses: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                connectionStatus
                sessionStatus
            }
            VStack(alignment: .leading, spacing: 6) {
                connectionStatus
                sessionStatus
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("同传")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("phone-title")
            Menu {
                ForEach(WatchSpeechLanguage.vietnamesePartners) { partner in
                    Button {
                        model.selectConversationPartner(partner)
                    } label: {
                        if model.conversationPartner == partner {
                            Label(partner.pairTitle, systemImage: "checkmark")
                        } else {
                            Text(partner.pairTitle)
                        }
                    }
                    .accessibilityIdentifier("conversation-language-\(partner.code)")
                }
            } label: {
                HStack(spacing: 8) {
                    Text(model.conversationPartner.pairTitle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("同传语言")
            .accessibilityValue(model.conversationPartner.pairTitle)
            .accessibilityIdentifier("conversation-language")
            .disabled(model.running || model.preparing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var tools: some View {
        HStack(spacing: 4) {
            Button {
                model.toggleWatchPlayback()
            } label: {
                toolIcon(model.watchPlaybackEnabled ? "speaker.wave.2" : "speaker.slash",
                         active: model.watchPlaybackEnabled)
            }
            .accessibilityLabel("手表播报")
            .accessibilityValue(interfaceText(model.watchPlaybackEnabled ? "已开启" : "已关闭"))
            .accessibilityIdentifier("watch-playback")
            .sensoryFeedback(.selection, trigger: model.watchPlaybackEnabled)

            NavigationLink {
                ConversationHistory(model: model)
            } label: {
                toolIcon("clock")
            }
            .accessibilityLabel("历史记录")
            .accessibilityIdentifier("history")

            Button {
                settingsPresented = true
            } label: {
                toolIcon("gearshape")
            }
            .accessibilityLabel("设置")
            .accessibilityIdentifier("settings")
        }
        .buttonStyle(.plain)
    }

    private func toolIcon(_ symbol: String, active: Bool = false) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var connectionStatus: some View {
        InterpreterStatusPill(
            title: model.reachable ? "手表已连接" : model.running ? "正在重连手表" : "手表未连接",
            icon: "applewatch",
            foreground: model.reachable ? InterpreterPalette.positive : InterpreterPalette.muted,
            background: model.reachable ? InterpreterPalette.positivePaper : InterpreterPalette.paper
        )
    }

    private var sessionStatus: some View {
        InterpreterStatusPill(
            title: model.running ? "同传中" : model.ready ? "离线就绪" : model.preparing ? "正在准备" : "待准备",
            icon: model.running ? "waveform" : model.ready ? "checkmark" : "arrow.down.circle",
            foreground: model.running || model.ready ? InterpreterPalette.brand : InterpreterPalette.muted,
            background: model.running || model.ready ? InterpreterPalette.bluePaper : InterpreterPalette.paper
        )
    }

    @ViewBuilder
    private var entryState: some View {
        if model.preparing {
            PhoneStateCard(icon: "arrow.down.circle", title: "正在准备离线模型", message: model.status) {
                VStack(alignment: .leading, spacing: 12) {
                    if let progress = model.modelProgress {
                        ProgressView(value: progress) {
                            Text(progress, format: .percent.precision(.fractionLength(0)))
                                .font(.subheadline.monospacedDigit())
                        }
                        .accessibilityLabel("语音模型下载进度")
                    } else {
                        ProgressView().accessibilityLabel("正在准备")
                    }
                    PhoneLoadingLines()
                }
            }
        } else if !model.ready {
            preparationState
        } else if model.running {
            PhoneStateCard(icon: "waveform", title: "正在听", message: "用选定的任一语言对着手表说话。字幕会显示在这里。")
        } else if !model.reachable {
            PhoneStateCard(icon: "applewatch", title: "连接你的 Apple Watch",
                           message: "请将手表靠近 iPhone，并在配对的手表上打开「UniVoice」。")
        } else {
            PhoneStateCard(icon: "mic", title: "在手表上开始同传",
                           message: "在手表点「开始同传」。说话时保持这个页面打开，就能在这里看双语字幕。") {
                if model.appleSpeechNeedsPermission {
                    Button("启用苹果离线语音识别") { Task { await model.enableAppleSpeech() } }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
            }
        }
    }

    private var preparationState: some View {
        let issue = model.preparationIssue
        let title = issue == .network ? "连接网络后重试" :
            issue == .unavailable ? "离线模型未能准备" : "准备离线模型"
        let message = issue == .network ? "检查 iPhone 的 Wi‑Fi 连接，再继续下载。" :
            issue == .unavailable ? model.status : "用 Wi‑Fi 下载所选语言的离线模型。准备完成后可离线使用。"
        return PhoneStateCard(icon: issue == .network ? "wifi.slash" : "arrow.down.circle",
                              title: title, message: message) {
            Button {
                Task { await model.prepare() }
            } label: {
                Label(interfaceText(issue == .network || issue == .unavailable ? "重试准备" : "开始准备"),
                      systemImage: "arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.vertical, 2)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("prepare-model")
        }
    }
}

private struct PhoneLoadingLines: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 4).fill(InterpreterPalette.bluePaper).frame(height: 8)
            RoundedRectangle(cornerRadius: 4).fill(InterpreterPalette.paper).frame(width: 96, height: 8)
        }
        .accessibilityHidden(true)
    }
}

struct PhoneStateCard<Action: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(InterpreterPalette.brand)
                .frame(width: 51, height: 51)
                .background(InterpreterPalette.bluePaper, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(interfaceText(title))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(InterpreterPalette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(interfaceText(message))
                    .font(.subheadline)
                    .lineSpacing(4)
                    .foregroundStyle(InterpreterPalette.muted)
            }
            action()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(.white, in: RoundedRectangle(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24).strokeBorder(InterpreterPalette.outline, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

extension PhoneStateCard where Action == EmptyView {
    init(icon: String, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}

struct PhoneTranscriptRow: View {
    let caption: Caption
    var emphasized = false
    var usesFlatLayout = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { direction; detail }
                VStack(alignment: .leading, spacing: 5) { direction; detail }
            }
            if !caption.translated.isEmpty {
                Text(caption.translated)
                    .font(translationFont)
                    .foregroundStyle(.primary)
                    .lineSpacing(5)
                Text(caption.original)
                    .font(.subheadline)
                    .foregroundStyle(InterpreterPalette.muted)
                    .lineSpacing(4)
            } else {
                Text(caption.original)
                    .font(.body)
                    .foregroundStyle(InterpreterPalette.ink)
                    .lineSpacing(5)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background {
            if usesFlatLayout {
                Rectangle().fill(.background)
            } else {
                RoundedRectangle(cornerRadius: 18)
                    .fill(.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18)
                            .strokeBorder(InterpreterPalette.outline, lineWidth: 1)
                    }
            }
        }
        .contextMenu {
            if caption.final {
                ShareLink(item: caption.shareText) { Label("分享这句", systemImage: "square.and.arrow.up") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var translationFont: Font {
        if emphasized { return .title2.weight(.semibold) }
        return usesFlatLayout ? .body.weight(.medium) : .title3.weight(.semibold)
    }

    private var direction: some View {
        Text(caption.directionTitle)
            .font(.caption.weight(.semibold))
            .foregroundStyle(emphasized ? InterpreterPalette.brand : InterpreterPalette.muted)
    }

    @ViewBuilder
    private var detail: some View {
        if !caption.final {
            Text(interfaceText(caption.translated.isEmpty ? "正在生成译文" : "字幕更新中"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(InterpreterPalette.muted)
        } else if let engine = caption.engine {
            Text(interfaceText(engine.attribution))
                .font(.caption2)
                .foregroundStyle(InterpreterPalette.muted)
        }
    }
}
#endif
