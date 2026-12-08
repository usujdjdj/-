#if os(iOS)
import SwiftUI
import UIKit

struct PhoneInterpreterSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: Binding(get: { model.watchPlaybackEnabled }, set: { enabled in
                        if model.watchPlaybackEnabled != enabled { model.toggleWatchPlayback() }
                    })) {
                        Label("手表播报", systemImage: "speaker.wave.2")
                    }
                    .accessibilityIdentifier("settings-playback")
                } footer: {
                    Text("关闭播报后，手表仍会显示译文。")
                }

                Section("手表字幕配色") {
                    ForEach(WatchCaptionTheme.allCases) { theme in
                        Button {
                            model.selectWatchCaptionTheme(theme)
                        } label: {
                            HStack(spacing: 12) {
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
                                Text(theme.label).foregroundStyle(InterpreterPalette.ink)
                                Spacer(minLength: 6)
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
                    NavigationLink {
                        List {
                            Section("常亮显示") {
                                Text("在手表「设置 → 显示与亮度 → 常亮」开启此功能，并允许「中越同传」显示。支持常亮的手表放下手腕后仍可看低亮字幕。")
                            }
                            Section("抬腕返回") {
                                Text("在手表「设置 → 通用 → 返回时钟」选择较长时间。没有常亮功能的手表仍会按系统设定熄屏。")
                            }
                        }
                        .navigationTitle("手表屏幕")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("手表屏幕", systemImage: "applewatch")
                    }
                    NavigationLink {
                        PhoneInterpreterAdvancedSettings(model: model)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("高级设置")
                                Text("语音识别、翻译引擎")
                                    .font(.footnote)
                                    .foregroundStyle(InterpreterPalette.muted)
                            }
                            .padding(.vertical, 4)
                        } icon: {
                            Image(systemName: "slider.horizontal.3")
                        }
                    }
                    .accessibilityIdentifier("advanced-settings")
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
}

private struct PhoneInterpreterAdvancedSettings: View {
    @ObservedObject var model: Interpreter
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                Picker("语音识别", selection: Binding(get: { model.speechBackend }, set: model.chooseSpeechBackend)) {
                    ForEach(SpeechRecognitionChoice.allCases, id: \.rawValue) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("speech-picker")
                if model.appleSpeechNeedsPermission {
                    Button("启用苹果离线语音识别") { Task { await model.enableAppleSpeech() } }
                } else if model.appleSpeechPermissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("在系统设置中开启语音识别") { openURL(url) }
                }
            } header: {
                Text("语音识别")
            } footer: {
                Text(model.speechBackendStatus)
            }

            Section {
                Picker("翻译引擎", selection: Binding(get: { model.translationBackend }, set: model.chooseTranslationBackend)) {
                    ForEach(TranslationBackend.allCases) { backend in
                        Text(backend.menuLabel).tag(backend)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("translation-picker")
            } header: {
                Text("文字翻译")
            } footer: {
                Text(model.translationBackendStatus)
            }
        }
        .navigationTitle("高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
