import Foundation

enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese = "zh-Hans"
    case vietnamese = "vi"
    case english = "en"
    case korean = "ko"
    case russian = "ru"

    static let preferenceKey = "interfaceLanguage"
    static var selected: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    var id: String { rawValue }
    var locale: Locale? { self == .system ? nil : Locale(identifier: rawValue) }
    var title: String {
        switch self {
        case .system: return interfaceText("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .vietnamese: return "Tiếng Việt"
        case .english: return "English"
        case .korean: return "한국어"
        case .russian: return "Русский"
        }
    }
}

func interfaceText(_ key: String, bundle: Bundle = .main, language: InterfaceLanguage = .selected) -> String {
    let localizedBundle = language == .system ? nil :
        bundle.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    return (localizedBundle ?? bundle).localizedString(forKey: key, value: key, table: nil)
}

func interfaceFormat(_ key: String, _ arguments: CVarArg..., language: InterfaceLanguage = .selected) -> String {
    String(format: interfaceText(key, language: language), locale: language.locale ?? .current, arguments: arguments)
}
