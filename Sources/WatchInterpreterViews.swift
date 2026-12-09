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
    private var currentCaption: Caption? {
        model.lastFinalCaption
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.running {
                        standby
                    } else if let caption = currentCaption, !redactionReasons.contains(.privacy) {
                        WatchCaptionPair(caption: caption, theme: model.watchCaptionTheme, dimmed: luminanceReduced)
                            .id(caption.id)
                    } else if luminanceReduced {
                        Text("抬腕查看字幕")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(AquaParley.alwaysOnSecondary)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("正在听", systemImage: "waveform")
                                .font(.headline)
                                .foregroundStyle(AquaParley.cyan)
                            Text("请说中文或越南语。")
                                .font(.footnote)
                                .foregroundStyle(AquaParley.subdued)
                        }
                        .padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
            }
            .accessibilityIdentifier("watch-transcript")
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                if model.running && controlsHidden && !luminanceReduced { revealControls() }
            })
            .accessibilityAction(named: Text("显示同传控件")) { revealControls() }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.running && !controlsHidden {
                    runningHeader
                        .opacity(luminanceReduced ? 0 : 1)
                        .accessibilityHidden(luminanceReduced)
                        .allowsHitTesting(!luminanceReduced)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.running {
                    runningDock
                        .opacity(luminanceReduced ? 0 : 1)
                        .accessibilityHidden(luminanceReduced)
                        .allowsHitTesting(!luminanceReduced)
                } else { standbyDock }
            }
            .task(id: currentCaption?.id) {
                // Wrist transitions keep this scroll view and caption ID alive.
                guard model.running, let id = currentCaption?.id else { return }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard currentCaption?.id == id else { return }
                proxy.scrollTo(id, anchor: .top)
            }
        }
        .background((luminanceReduced && model.running ? Color.black : AquaParley.black).ignoresSafeArea())
        .tint(AquaParley.cyan)
        .onChange(of: model.running, initial: true) { _, running in
            controlsHidden = running
        }
        .sheet(isPresented: $voiceSettingsPresented) { WatchVoiceSettings(model: model) }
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
                    .foregroundStyle(.white)
                if model.microphonePermissionDenied && !model.starting {
                    Text("在手表的「设置 → 隐私与安全性 → 麦克风」中允许访问。")
                        .font(.caption2).foregroundStyle(AquaParley.subdued)
                } else if !model.reachable && !model.starting {
                    Text("请让 iPhone 靠近手表，并打开手机端。")
                        .font(.caption2).foregroundStyle(AquaParley.subdued)
                } else if model.phoneModelsReady == false && !model.starting {
                    Text(phoneModelNotice)
                        .font(.caption2).foregroundStyle(AquaParley.subdued)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .foregroundStyle(.white)
        .background(AquaParley.deep, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(AquaParley.line, lineWidth: 1 / max(1, displayScale)).allowsHitTesting(false) }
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
            .foregroundStyle(AquaParley.cyan)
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
        .foregroundStyle(AquaParley.cyan)
        .accessibilityHint("隐藏会话状态")
    }

    private var runningDock: some View {
        HStack(spacing: 3) {
            Button {
                Task { await model.toggle() }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("结束同传", systemImage: "stop.fill").fixedSize()
                    Image(systemName: "stop.fill")
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .foregroundStyle(AquaParley.cyan)
            .accessibilityLabel("结束同传")
            .accessibilityIdentifier("watch-stop")

            if controlsHidden {
                Button(action: revealControls) {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AquaParley.cyan)
                .accessibilityLabel("显示同传控件")
                .accessibilityIdentifier("watch-reveal")
            }
        }
    }

    private func revealControls() {
        guard model.running, !luminanceReduced else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { controlsHidden = false }
    }

    private func watchAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(interfaceText(title), systemImage: icon)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 8)
                .foregroundStyle(AquaParley.black)
                .background(AquaParley.cyan, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct WatchCaptionPair: View {
    let caption: Caption
    let theme: WatchCaptionTheme
    let dimmed: Bool
    @ScaledMetric(relativeTo: .title3) private var translationSize: CGFloat = 25
    @ScaledMetric(relativeTo: .headline) private var sourceSize: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(caption.translated)
                .font(.system(size: translationSize, weight: .bold))
                .foregroundStyle(dimmed ? AquaParley.alwaysOnText : .white)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(dimmed ? AquaParley.alwaysOnAccent : AquaParley.cyan.opacity(0.38)).frame(height: 1)
                .accessibilityHidden(true)
            Text(caption.original)
                .font(.system(size: sourceSize, weight: .bold))
                .foregroundStyle(dimmed ? AquaParley.alwaysOnSecondary : AquaParley.subdued)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(dimmed ? Color.black : theme.card, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }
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
