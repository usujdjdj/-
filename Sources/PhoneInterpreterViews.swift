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
    @StateObject private var typography = TranscriptTypographyStore()
    @State private var settingsPresented = false
    @State private var following = true

    private var completedCaptions: [Caption] {
        model.captions.filter { $0.final && !$0.translated.isEmpty }
    }

    var body: some View {
        let captions = completedCaptions
        let pending = model.running && model.captions.last?.final == false ? model.captions.last?.id : nil
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if typeSize.isAccessibilitySize {
                            statuses.padding(.bottom, 16)
                        }
                        if captions.isEmpty && pending == nil {
                            entryState
                        } else {
                            if !model.running && model.status != "已停止" {
                                InterpreterStatusPill(title: model.status, icon: "info.circle",
                                                      foreground: InterpreterPalette.warning,
                                                      background: InterpreterPalette.warningPaper)
                                    .padding(.bottom, 16)
                            }
                            ForEach(captions) { caption in
                                AquaPhoneCaptionRow(caption: caption, typography: typography.book.displayTypography,
                                                    preset: typography.book.displayPreset,
                                                    current: pending == nil && caption.id == captions.last?.id)
                                    .id(caption.id)
                            }
                            if let pending { pendingCaption.id(pending) }
                        }
                        Color.clear.frame(height: 1)
                            .accessibilityHidden(true)
                            .id("latest-caption")
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("transcript-scroll")
                .simultaneousGesture(DragGesture(minimumDistance: 14).onChanged { gesture in
                    if !captions.isEmpty && gesture.translation.height > 14 &&
                        gesture.translation.height > abs(gesture.translation.width) {
                        following = false
                    }
                })
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !following && !captions.isEmpty {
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
                        .foregroundStyle(AquaParley.deep)
                        .background(AquaParley.cyan, in: Capsule())
                        .padding(8)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onChange(of: model.running) { _, running in
                    if running { following = true }
                }
                .onChange(of: captions.first?.id) { _, id in
                    if id == nil { following = true }
                }
                .task(id: [captions.last?.id, pending]) {
                    guard following, !captions.isEmpty || pending != nil else { return }
                    do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                    guard following else { return }
                    proxy.scrollTo("latest-caption", anchor: .bottom)
                }
            }
            .background((typography.book.displayPreset == .night ? AquaParley.deep : AquaParley.ocean).ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(AquaParley.cyan)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $settingsPresented) {
            PhoneInterpreterSettings(model: model)
                .presentationDragIndicator(.visible)
        }
        .environmentObject(typography)
    }

    private var pendingCaption: some View {
        Label("正在生成译文", systemImage: "ellipsis.bubble")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AquaParley.cyan)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AquaParley.surface, in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(AquaParley.cyan.opacity(0.55)) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                tools
            }
            heading
            if !typeSize.isAccessibilitySize { statuses }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 720, alignment: .leading)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(AquaParley.ocean)
    }

    private var statuses: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                connectionStatus
                sessionStatus
            }
            VStack(alignment: .leading, spacing: 8) {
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
            Text("目前仅支持中文 ↔ 越南语")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AquaParley.subdued)
                .multilineTextAlignment(.center)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(AquaParley.surface, in: RoundedRectangle(cornerRadius: 12))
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
            .foregroundStyle(active ? AquaParley.cyan : .white)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private var connectionStatus: some View {
        InterpreterStatusPill(
            title: model.reachable ? "手表已连接" : model.running ? "正在重连手表" : "手表未连接",
            icon: "applewatch",
            foreground: model.reachable ? AquaParley.cyan : AquaParley.subdued,
            background: AquaParley.surface
        )
    }

    private var sessionStatus: some View {
        InterpreterStatusPill(
            title: model.running ? "正在听" : model.ready ? "离线就绪" : model.preparing ? "正在准备" : "待准备",
            icon: model.running ? "circle.fill" : model.ready ? "checkmark" : "arrow.down.circle",
            foreground: model.running || model.ready ? AquaParley.cyan : AquaParley.subdued,
            background: AquaParley.surface
        )
    }

    @ViewBuilder
    private var entryState: some View {
        if model.preparing {
            PhoneStateCard(icon: "arrow.down.circle", title: "正在准备离线模型", message: model.status, aqua: true) {
                VStack(alignment: .leading, spacing: 12) {
                    if let progress = model.modelProgress {
                        ProgressView(value: progress) {
                            Text(progress, format: .percent.precision(.fractionLength(0)))
                                .font(.subheadline.monospacedDigit())
                        }
                        .accessibilityLabel("离线模型准备总进度")
                    } else {
                        ProgressView().accessibilityLabel("正在准备")
                    }
                    if let download = model.speechDownloadProgress {
                        let bytes = ByteCountFormatter.string(fromByteCount: download.remainingBytes, countStyle: .file)
                        let time = download.remainingSeconds.flatMap {
                            let formatter = DateComponentsFormatter()
                            formatter.allowedUnits = [.hour, .minute, .second]
                            formatter.unitsStyle = .abbreviated
                            formatter.maximumUnitCount = 2
                            return formatter.string(from: $0)
                        } ?? interfaceText("正在估算")
                        Text(interfaceFormat("剩余 %@ · 预计 %@", bytes, time))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if model.status == "正在下载缺少的中越翻译包…" {
                        Text("暂无法估算翻译包的剩余大小和时间。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else if !model.ready {
            preparationState
        } else if model.running {
            PhoneStateCard(icon: "waveform", title: "正在听", message: "对着手表说中文或越南语。字幕会显示在这里。", aqua: true)
        } else if !model.reachable {
            PhoneStateCard(icon: "applewatch", title: "连接你的 Apple Watch",
                           message: "请将手表靠近 iPhone，并在配对的手表上打开「UniVoice」。", aqua: true)
        } else {
            PhoneStateCard(icon: "mic", title: "在手表上开始同传",
                           message: "在手表点「开始同传」。说话时保持这个页面打开，就能在这里看双语字幕。", aqua: true) {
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
            issue != nil ? model.status : "用 Wi‑Fi 下载语音和中越翻译模型。准备完成后可离线使用。"
        return PhoneStateCard(icon: issue == .network ? "wifi.slash" : "arrow.down.circle",
                              title: title, message: message, aqua: true) {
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

struct PhoneStateCard<Action: View>: View {
    @Environment(\.displayScale) private var displayScale
    let icon: String
    let title: String
    let message: String
    var aqua = false
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(aqua ? AquaParley.cyan : InterpreterPalette.brand)
                .frame(width: 48, height: 48)
                .background(aqua ? AquaParley.bubble : InterpreterPalette.bluePaper, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(interfaceText(title))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(InterpreterPalette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(interfaceText(message))
                    .font(.subheadline)
                    .lineSpacing(4)
                    .foregroundStyle(aqua ? AquaParley.subdued : InterpreterPalette.muted)
            }
            action()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(aqua ? AquaParley.surface : InterpreterPalette.surface, in: RoundedRectangle(cornerRadius: aqua ? 16 : 8))
        .overlay {
            RoundedRectangle(cornerRadius: aqua ? 16 : 8)
                .strokeBorder(aqua ? AquaParley.line : InterpreterPalette.outline, lineWidth: 1 / max(1, displayScale))
                .allowsHitTesting(false)
        }
    }
}

extension PhoneStateCard where Action == EmptyView {
    init(icon: String, title: String, message: String, aqua: Bool = false) {
        self.init(icon: icon, title: title, message: message, aqua: aqua) { EmptyView() }
    }
}

struct AquaPhoneCaptionRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let caption: Caption
    let typography: TranscriptTypography
    let preset: TranscriptPreset
    var current = true
    var selectable = true

    private var stacked: Bool {
        typeSize > .xxLarge ||
            AquaCaptionLayout.shouldStack(original: caption.original, translated: caption.translated, fontSize: typography.fontSize)
    }

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: CGFloat(typography.paragraphSpacing)))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        VStack(alignment: .leading, spacing: 8) {
            Text(caption.directionTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(current ? AquaParley.cyan : AquaParley.subdued)
            layout {
                bubble(caption.original, translation: false)
                bubble(caption.translated, translation: true)
            }
            .accessibilityIdentifier(stacked ? "aqua-caption-stacked" : "aqua-caption-paired")
            if let engine = caption.engine {
                Text(interfaceText(engine.attribution))
                    .font(.caption2)
                    .foregroundStyle(AquaParley.subdued)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(current ? AquaParley.surface : AquaParley.deep, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(current ? AquaParley.cyan.opacity(0.55) : AquaParley.line.opacity(0.4))
                .allowsHitTesting(false)
        }
        .contextMenu {
            if selectable {
                ShareLink(item: caption.shareText) { Label("分享这句", systemImage: "square.and.arrow.up") }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func bubble(_ text: String, translation: Bool) -> some View {
        TranscriptParagraph(text: text, typography: typography,
                            color: current ? .white : UIColor(white: 0.86, alpha: 1),
                            weight: .bold, selectable: selectable)
            .padding(.horizontal, CGFloat(typography.margin))
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(bubbleColor(translation), in: RoundedRectangle(cornerRadius: 14))
    }

    private func bubbleColor(_ translation: Bool) -> Color {
        guard current else { return AquaParley.ocean }
        if !translation { return AquaParley.bubble }
        return preset == .night ? AquaParley.black : AquaParley.active
    }
}

struct PhoneTranscriptRow: View {
    @EnvironmentObject private var typography: TranscriptTypographyStore
    @Environment(\.displayScale) private var displayScale
    let caption: Caption

    var body: some View {
        let format = typography.book.displayTypography
        VStack(alignment: .leading, spacing: CGFloat(format.paragraphSpacing)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { direction; detail }
                VStack(alignment: .leading, spacing: 5) { direction; detail }
            }
            if !caption.translated.isEmpty {
                TranscriptParagraph(text: caption.translated, typography: format, weight: .semibold)
                TranscriptParagraph(text: caption.original, typography: format,
                                    sizeScale: 0.88, color: .secondaryLabel)
            } else {
                TranscriptParagraph(text: caption.original, typography: format)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 16)
        .padding(.horizontal, CGFloat(format.margin))
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(InterpreterPalette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(InterpreterPalette.outline, lineWidth: 1 / max(1, displayScale))
                }
        }
        .contextMenu {
            if caption.final {
                ShareLink(item: caption.shareText) { Label("分享这句", systemImage: "square.and.arrow.up") }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var direction: some View {
        Text(caption.directionTitle)
            .font(.caption.weight(.semibold))
            .foregroundStyle(InterpreterPalette.muted)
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
