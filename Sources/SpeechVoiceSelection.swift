import Foundation

enum WatchSpeechLanguage: String, CaseIterable, Identifiable {
    case mandarin = "zh-CN"
    case vietnamese = "vi-VN"
    case english = "en-US"
    case russian = "ru-RU"
    case korean = "ko-KR"

    var id: String { rawValue }
    var code: String { String(rawValue.prefix(2)) }
    var title: String { title(in: .selected) }

    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .mandarin: return interfaceText("中文", language: language)
        case .vietnamese: return interfaceText("越南语", language: language)
        case .english: return interfaceText("英语", language: language)
        case .russian: return interfaceText("俄语", language: language)
        case .korean: return interfaceText("韩语", language: language)
        }
    }

    static let vietnamesePartners: [Self] = [.mandarin, .english, .russian, .korean]

    init?(code: String) {
        guard let language = Self.allCases.first(where: { $0.code == code }) else { return nil }
        self = language
    }

    static func vietnamesePartner(code: String?) -> Self? {
        guard let code else { return nil }
        return vietnamesePartners.first { $0.code == code }
    }

    func target(for source: String) -> Self? {
        guard self != .vietnamese else { return nil }
        if source == code { return .vietnamese }
        if source == Self.vietnamese.code { return self }
        return nil
    }

    var pairTitle: String { "\(title) ↔ \(Self.vietnamese.title)" }

    var previewText: String {
        switch self {
        case .mandarin: return "你好，很高兴认识你。"
        case .vietnamese: return "Xin chào. Rất vui được gặp bạn."
        case .english: return "Hello. It's nice to meet you."
        case .russian: return "Здравствуйте. Очень приятно познакомиться."
        case .korean: return "안녕하세요. 만나서 반갑습니다."
        }
    }

    func matches(_ tag: String) -> Bool {
        let code = tag.lowercased().replacingOccurrences(of: "_", with: "-")
        switch self {
        case .mandarin:
            return code == "cmn" || code.hasPrefix("cmn-") ||
                ((code == "zh" || code.hasPrefix("zh-")) &&
                 !code.split(separator: "-").contains(where: { $0 == "hk" || $0 == "mo" }))
        default:
            return code == self.code || code.hasPrefix("\(self.code)-")
        }
    }
}

enum WatchSpeechRate: String, CaseIterable, Identifiable {
    case relaxed, natural, standard
    var id: String { rawValue }
    var label: String {
        switch self {
        case .relaxed: return "舒缓"
        case .natural: return "自然"
        case .standard: return "系统默认"
        }
    }
    var multiplier: Float {
        switch self {
        case .relaxed: return 0.85
        case .natural: return 0.94
        case .standard: return 1
        }
    }
}

enum WatchSpeechPitch: String, CaseIterable, Identifiable {
    case lower, original, higher
    var id: String { rawValue }
    var label: String {
        switch self {
        case .lower: return "偏低"
        case .original: return "原声"
        case .higher: return "偏高"
        }
    }
    var multiplier: Float {
        switch self {
        case .lower: return 0.88
        case .original: return 1
        case .higher: return 1.12
        }
    }
}
