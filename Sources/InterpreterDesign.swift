import SwiftUI

enum InterpreterPalette {
    static let ink = Color(red: 20 / 255, green: 32 / 255, blue: 57 / 255)
    static let muted = Color(red: 74 / 255, green: 88 / 255, blue: 115 / 255)
    static let brand = Color(red: 37 / 255, green: 70 / 255, blue: 151 / 255)
    static let paper = Color(red: 244 / 255, green: 246 / 255, blue: 250 / 255)
    static let bluePaper = Color(red: 232 / 255, green: 239 / 255, blue: 253 / 255)
    static let outline = Color(red: 219 / 255, green: 226 / 255, blue: 237 / 255)
    static let positive = Color(red: 27 / 255, green: 108 / 255, blue: 83 / 255)
    static let positivePaper = Color(red: 229 / 255, green: 244 / 255, blue: 236 / 255)
    static let warning = Color(red: 128 / 255, green: 69 / 255, blue: 21 / 255)
    static let warningPaper = Color(red: 253 / 255, green: 241 / 255, blue: 226 / 255)
    static let watchBlue = Color(red: 173 / 255, green: 196 / 255, blue: 250 / 255)
}

struct InterpreterBrandMark: View {
    var size: CGFloat = 52

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27)
            .fill(InterpreterPalette.brand)
            .overlay {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, InterpreterPalette.watchBlue)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct InterpreterStatusPill: View {
    let title: String
    let icon: String
    var foreground = InterpreterPalette.muted
    var background = InterpreterPalette.paper

    var body: some View {
        Label(interfaceText(title), systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(background, in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

extension Caption {
    var directionTitle: String {
        let from = WatchSpeechLanguage(code: source)?.title ?? source
        let to = WatchSpeechLanguage(code: targetCode)?.title ?? targetCode
        return "\(from) → \(to)"
    }

    var shareText: String {
        [directionTitle, original, translated].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct InterfaceLanguagePicker: View {
    @AppStorage(InterfaceLanguage.preferenceKey) private var language = InterfaceLanguage.system

    var body: some View {
        Picker("界面语言", selection: $language) {
            ForEach(InterfaceLanguage.allCases) { option in
                Text(option.title)
                    .tag(option)
                    .accessibilityIdentifier("interface-option-\(option.id)")
            }
        }
        .accessibilityIdentifier("interface-language")
        #if os(iOS)
        .pickerStyle(.navigationLink)
        #endif
    }
}
