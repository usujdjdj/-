#if os(iOS)
import SwiftUI
import UIKit

struct PhoneInterpreterSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Destination] = []

    private enum Destination: Hashable {
        case watchDisplay, typography, advanced
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Toggle(isOn: Binding(get: { model.watchPlaybackEnabled }, set: { enabled in
                        if model.watchPlaybackEnabled != enabled { model.toggleWatchPlayback() }
                    })) {
                        Label("手表播报", systemImage: "speaker.wave.2")
                    }
                    .accessibilityIdentifier("settings-playback")
                } header: {
                    Text("目前仅支持中文 ↔ 越南语")
                } footer: {
                    Text("关闭播报后，手表仍会显示译文。")
                }

                Section {
                    settingsRow("字幕排版", icon: "textformat", destination: .typography)
                        .accessibilityIdentifier("typography-settings")
                }

                Section("手表字幕配色") {
                    ForEach(WatchCaptionTheme.allCases) { theme in
                        Button {
                            model.selectWatchCaptionTheme(theme)
                        } label: {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(theme.card)
                                    .overlay {
                                        Text("字")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(theme.mainText)
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(InterpreterPalette.outline, lineWidth: 1)
                                    }
                                    .frame(width: 36, height: 30)
                                    .accessibilityHidden(true)
                                Text(interfaceText(theme.label)).foregroundStyle(InterpreterPalette.ink)
                                Spacer(minLength: 8)
                                if model.watchCaptionTheme == theme {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.watchCaptionTheme == theme ? .isSelected : [])
                    }
                }
                .sensoryFeedback(.selection, trigger: model.watchCaptionTheme)

                Section {
                    settingsRow("手表屏幕", icon: "applewatch", destination: .watchDisplay)
                    settingsRow("高级设置", icon: "slider.horizontal.3", detail: "语音识别、翻译引擎",
                                destination: .advanced)
                        .accessibilityIdentifier("advanced-settings")
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .watchDisplay:
                    watchDisplay
                case .typography:
                    PhoneTypographySettings(captions: model.captions.isEmpty ? (model.history.first?.lines ?? []) : model.captions)
                case .advanced:
                    PhoneInterpreterAdvancedSettings(model: model)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .tint(InterpreterPalette.brand)
    }

    private func settingsRow(_ title: String, icon: String, detail: String? = nil,
                             destination: Destination) -> some View {
        Button {
            path.append(destination)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(InterpreterPalette.brand)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(interfaceText(title)).foregroundStyle(InterpreterPalette.ink)
                    if let detail { Text(interfaceText(detail)).font(.footnote).foregroundStyle(InterpreterPalette.muted) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(InterpreterPalette.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(interfaceText(title))
        .accessibilityHint(interfaceText(detail ?? ""))
    }

    private var watchDisplay: some View {
        List {
            Section("常亮显示") {
                Text("在手表「设置 → 显示与亮度 → 常亮」开启此功能，并允许「UniVoice」显示。支持常亮的手表放下手腕后仍可看低亮字幕。")
            }
            Section("抬腕返回") {
                Text("在手表「设置 → 通用 → 返回时钟」选择较长时间。没有常亮功能的手表仍会按系统设定熄屏。")
            }
        }
        .navigationTitle("手表屏幕")
        .navigationBarTitleDisplayMode(.inline)
    }

}

private struct PhoneInterpreterAdvancedSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                ForEach(SpeechRecognitionChoice.allCases, id: \.rawValue) { choice in
                    optionRow(interfaceText(choice.label), selected: model.speechBackend == choice) {
                        model.chooseSpeechBackend(choice)
                    }
                    .accessibilityIdentifier("speech-option-\(choice.rawValue)")
                }
                if model.appleSpeechNeedsPermission {
                    Button("启用苹果离线语音识别") { Task { await model.enableAppleSpeech() } }
                } else if model.appleSpeechPermissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("在系统设置中开启语音识别") { openURL(url) }
                }
            } header: {
                Text("语音识别")
            } footer: {
                Text(interfaceText(model.speechBackendStatus))
            }

            Section {
                ForEach(TranslationBackend.allCases) { backend in
                    optionRow(interfaceText(backend.menuLabel), selected: model.translationBackend == backend) {
                        model.chooseTranslationBackend(backend)
                    }
                    .accessibilityIdentifier("translation-option-\(backend.rawValue)")
                }
            } header: {
                Text("文字翻译")
            } footer: {
                if model.translationBackend == .apple { Text(interfaceText(model.translationBackendStatus)) }
            }
        }
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func optionRow(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label).foregroundStyle(InterpreterPalette.ink)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(InterpreterPalette.brand)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}
#endif
