import Foundation

enum CaptionScript {
    static func normalize(_ text: String, language: String) -> String {
        guard language == "zh" else { return text }
        return text.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? text
    }
}
