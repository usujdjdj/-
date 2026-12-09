import SwiftUI
#if os(iOS)
import UIKit
#endif

enum InterpreterPalette {
    static let ink = Color.primary
    static let muted = Color.secondary
    #if os(iOS)
    static let brand = adaptive(light: 0x234B91, dark: 0xABC8FF)
    static let onBrand = adaptive(light: 0xFFFFFF, dark: 0x10213A)
    static let paper = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let outline = Color(uiColor: .separator)
    static let warning = adaptive(light: 0x854407, dark: 0xFFD18D)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    #else
    static let brand = Color(red: 0.18, green: 0.32, blue: 0.57)
    static let onBrand = Color.white
    static let paper = Color(white: 0.11)
    static let surface = Color(white: 0.14)
    static let outline = Color.white.opacity(0.24)
    static let warning = Color(red: 1, green: 0.82, blue: 0.55)
    #endif
    static let bluePaper = brand.opacity(0.12)
    static let positive = brand
    static let positivePaper = bluePaper
    static let warningPaper = warning.opacity(0.12)
    static let watchBlue = Color(red: 0.67, green: 0.78, blue: 1)
}

enum AquaParley {
    static let ocean = rgb(0x071927)
    static let deep = rgb(0x040D15)
    static let surface = rgb(0x0D2638)
    static let bubble = rgb(0x16384A)
    static let active = rgb(0x1C4759)
    static let cyan = rgb(0x72E6E0)
    static let subdued = rgb(0xBECFDA)
    static let line = rgb(0x30576A)
    static let black = rgb(0x050B10)
    static let alwaysOnText = rgb(0xDBE5E9)
    static let alwaysOnSecondary = rgb(0xADC0C9)
    static let alwaysOnAccent = rgb(0x5B9E9C)

    static func rgb(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }
}

struct InterpreterBrandMark: View {
    var size: CGFloat = 52

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.18)
            .fill(InterpreterPalette.brand)
            .overlay {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(InterpreterPalette.onBrand)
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
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
    }
}

extension Caption {
    var directionTitle: String { interfaceText(source == "zh" ? "中文 → 越南语" : "越南语 → 中文") }

    var shareText: String {
        [directionTitle, original, translated].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
