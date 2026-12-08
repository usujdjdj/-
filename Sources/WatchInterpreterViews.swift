#if os(watchOS)
import SwiftUI

struct WatchInterpreterView: View {
    @ObservedObject var model: Interpreter
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsHidden = false
    @State private var voiceSettingsPresented = false
    @State private var following = true

    var body: some View {
        Group {
            if luminanceReduced && model.running {
                glance
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if !model.running { standby }
                            if model.running && model.captions.isEmpty {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label("正在听", systemImage: "waveform")
                                        .font(.headline)
                                        .foregroundStyle(InterpreterPalette.watchBlue)
                                    Text("请说中文或越南语。")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 8)
                            }
                            ForEach(model.captions) { caption in
                                WatchTranscriptRow(caption: caption, theme: model.watchCaptionTheme,
                                                   latest: caption.id == model.captions.last?.id)
                                    .id(caption.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                    }
                    .accessibilityIdentifier("watch-transcript")
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        if model.running && controlsHidden { revealControls() }
                    })
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { gesture in
                        if model.running && !model.captions.isEmpty &&
                            gesture.translation.height > 12 &&
                            gesture.translation.height > abs(gesture.translation.width) {
                            following = false
                        }
                    })
                    .accessibilityAction(named: Text("显示同传控件")) { revealControls() }
                    .safeAreaInset(edge: .top, spacing: 1) {
                        if model.running && !controlsHidden { runningHeader }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 1) {
                        if model.running {
                            runningDock {
                                following = true
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                    if let id = model.captions.last?.id { proxy.scrollTo(id, anchor: .top) }
                                }
                            }
                        } else {
                            standbyDock
                        }
                    }
                    .task(id: model.captions.last?.id) {
                        // Keep the start of the same sentence still as its
                        // original and translation are revised in place.
                        guard model.running, following, let id = model.captions.last?.id else { return }
                        do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                        guard following, model.captions.last?.id == id else { return }
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
        }
        .onChange(of: model.running, initial: true) { _, running in
            controlsHidden = running
            following = true
        }
        .sheet(isPresented: $voiceSettingsPresented) { WatchVoiceSettings(model: model) }
    }

    private var glance: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(interfaceText(model.reachable ? "同传中" : "正在重连"), systemImage: "waveform")
                .font(.caption2.weight(.medium))
            if !redactionReasons.contains(.privacy), let caption = model.liveWatchCaption ?? model.lastFinalCaption {
                Text(caption.translated.isEmpty ? caption.original : caption.translated)
                    .font(.headline.weight(.semibold))
                    .lineSpacing(3)
                    .lineLimit(5)
                    .privacySensitive()
            } else {
                Text("抬腕查看字幕").font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
    }

    private var standby: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                InterpreterBrandMark(size: 28)
                Text("UniVoice")
                    .font(.headline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 4) {
                if model.starting || model.checkingPhoneConnection {
                    ProgressView().accessibilityLabel("正在连接")
                }
                Text(interfaceText(model.microphonePermissionDenied && !model.starting ? "需要麦克风权限" : model.status))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(InterpreterPalette.ink)
                if model.microphonePermissionDenied && !model.starting {
                    Text("在手表的「设置 → 隐私与安全性 → 麦克风」中允许访问。")
                        .font(.caption2).foregroundStyle(InterpreterPalette.muted)
                } else if !model.reachable && !model.starting {
                    Text("请让 iPhone 靠近手表，并打开手机端。")
                        .font(.caption2).foregroundStyle(InterpreterPalette.muted)
                } else if model.phoneModelsReady == false && !model.starting {
                    Text(phoneModelNotice)
                        .font(.caption2).foregroundStyle(InterpreterPalette.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .foregroundStyle(InterpreterPalette.ink)
        .background(InterpreterPalette.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(InterpreterPalette.outline, lineWidth: 1 / max(1, displayScale)).allowsHitTesting(false) }
    }

    private var standbyDock: some View {
        HStack(spacing: 4) {
            Button {
                model.refreshInstalledSpeechVoices()
                voiceSettingsPresented = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.body.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(InterpreterPalette.watchBlue)
            .disabled(model.starting)
            .accessibilityLabel("手表设置")
            .accessibilityIdentifier("watch-voice-settings")

            if !model.reachable && !model.starting {
                watchAction("重新连接", icon: "arrow.clockwise") { model.refreshPhoneConnection() }
                    .disabled(model.checkingPhoneConnection)
            } else {
                watchAction(model.starting ? "取消连接" : "开始同传",
                            icon: model.starting ? "xmark" : "mic.fill") { Task { await model.toggle() } }
                    .accessibilityIdentifier(model.starting ? "watch-cancel" : "watch-start")
                    .disabled(model.phoneModelsReady == false && !model.starting)
            }
        }
    }

    private var phoneModelNotice: String {
        if model.phoneModelsPreparing { return interfaceText("iPhone 正在准备离线模型") }
        let missing = model.missingPhoneModels.map { interfaceText($0) }.formatted(.list(type: .and))
        if !missing.isEmpty { return interfaceFormat("缺少%@，请在 iPhone 上用 Wi-Fi 下载", missing) }
        return interfaceText("请先在 iPhone 准备离线模型")
    }

    private var runningHeader: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { controlsHidden = true }
        } label: {
            Label(interfaceText(model.reachable ? model.status : "正在重连 iPhone"), systemImage: "waveform")
                .font(.caption2.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(InterpreterPalette.watchBlue)
        .accessibilityHint("隐藏会话状态")
    }

    private func runningDock(jump: @escaping () -> Void) -> some View {
        HStack(spacing: 3) {
            if !following {
                Button(action: jump) {
                    Image(systemName: "arrow.down")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回到最新字幕")
            }

            Button(role: .destructive) {
                Task { await model.toggle() }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("结束同传", systemImage: "stop.fill").fixedSize()
                    Image(systemName: "stop.fill")
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("结束同传")
            .accessibilityIdentifier("watch-stop")

            if controlsHidden {
                Button(action: revealControls) {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("显示同传控件")
                .accessibilityIdentifier("watch-reveal")
            }
        }
    }

    private func revealControls() {
        guard model.running else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { controlsHidden = false }
    }

    private func watchAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(interfaceText(title), systemImage: icon)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 8)
                .foregroundStyle(.white)
                .background(InterpreterPalette.brand, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

private struct WatchTranscriptRow: View {
    let caption: Caption
    let theme: WatchCaptionTheme
    let latest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if caption.translated.isEmpty {
                Text("正在生成译文").font(.caption2.weight(.medium)).foregroundStyle(sourceColor)
            }
            Text(caption.translated.isEmpty ? caption.original : caption.translated)
                .font(latest ? .title3.weight(.semibold) : .footnote.weight(.semibold))
                .foregroundStyle(latest ? theme.mainText : Color.primary)
                .lineSpacing(3)
            if !caption.translated.isEmpty {
                Text(caption.original)
                    .font(.caption2)
                    .foregroundStyle(sourceColor)
                    .lineSpacing(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(latest ? theme.card : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }

    private var sourceColor: Color { latest ? theme.sourceText : .secondary }
}

struct WatchVoiceSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("播报声音") {
                    ForEach(WatchSpeechLanguage.allCases) { language in
                        NavigationLink {
                            WatchLanguageVoiceSettings(model: model, language: language)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(language.title)
                                Text(interfaceText(model.watchVoiceName(language)))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink {
                        WatchVoiceTuning(model: model)
                    } label: {
                        Label("语速与音高", systemImage: "slider.horizontal.3")
                    }
                } footer: {
                    Text("可在手表「播放中」调节媒体音量。")
                }
                Section {
                    NavigationLink {
                        List {
                            Section("常亮显示") {
                                Text("在手表「设置 → 显示与亮度 → 常亮」开启此功能。支持常亮的手表放下手腕后也可看低亮字幕。")
                            }
                            Section("抬腕返回") {
                                Text("在手表「设置 → 通用 → 返回时钟」选择较长时间。没有常亮功能的手表仍会按系统设定熄屏。")
                            }
                        }
                        .navigationTitle("抬腕与常亮")
                    } label: {
                        Label("抬腕与常亮", systemImage: "applewatch")
                    }
                }
            }
            .navigationTitle("手表设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .tint(InterpreterPalette.watchBlue)
        .onDisappear { model.stopWatchVoicePreview() }
    }
}

private struct WatchLanguageVoiceSettings: View {
    @ObservedObject var model: Interpreter
    let language: WatchSpeechLanguage

    var body: some View {
        let voices = model.watchVoiceOptions(language)
        let saved = model.watchVoiceChoices[language.rawValue] ?? ""
        let selected = voices.contains { $0.identifier == saved } ? saved : ""
        List {
            Section {
                Button {
                    model.previewWatchVoice(language)
                } label: {
                    Label(interfaceFormat("试听%@", language.title), systemImage: "play.fill")
                }
                if let status = model.speechPreviewStatus {
                    Text(interfaceText(status)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Section {
                WatchVoiceChoice(title: "自动选择", selected: selected.isEmpty) { choose("") }
                ForEach(voices, id: \.identifier) { voice in
                    WatchVoiceChoice(title: voice.quality.rawValue > 1 ? interfaceFormat("%@ · 高音质", voice.name) : voice.name,
                                     selected: selected == voice.identifier) {
                        choose(voice.identifier)
                    }
                }
            } header: {
                Text("可用音色")
            } footer: {
                if voices.count < 2 {
                    Text("手表上的可选音色较少。可在「语速与音高」调整声音。")
                }
            }
        }
        .navigationTitle(language.title)
        .sensoryFeedback(.selection, trigger: selected)
        .onDisappear { model.stopWatchVoicePreview() }
    }

    private func choose(_ id: String) {
        model.chooseWatchVoice(id, language: language)
        model.previewWatchVoice(language)
    }
}

private struct WatchVoiceTuning: View {
    @ObservedObject var model: Interpreter

    var body: some View {
        List {
            Section("语速") {
                ForEach(WatchSpeechRate.allCases) { rate in
                    WatchVoiceChoice(title: rate.label, selected: model.watchVoiceRate == rate) {
                        model.chooseWatchSpeechRate(rate)
                    }
                }
            }
            Section("音高") {
                ForEach(WatchSpeechPitch.allCases) { pitch in
                    WatchVoiceChoice(title: pitch.label, selected: model.watchVoicePitch == pitch) {
                        model.chooseWatchSpeechPitch(pitch)
                    }
                }
            }
        }
        .navigationTitle("语速与音高")
        .sensoryFeedback(.selection, trigger: model.watchVoiceRate)
        .sensoryFeedback(.selection, trigger: model.watchVoicePitch)
    }
}

private struct WatchVoiceChoice: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(interfaceText(title))
                Spacer(minLength: 1)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(InterpreterPalette.watchBlue)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
