import Foundation

func interfaceLanguage(in bundle: Bundle = .main) -> String {
    bundle.preferredLocalizations.first { $0 != "Base" } ?? bundle.developmentLocalization ?? "zh-Hans"
}

var interfaceLocale: Locale { Locale(identifier: interfaceLanguage()) }

func interfaceText(_ key: String, bundle: Bundle = .main) -> String {
    bundle.localizedString(forKey: key, value: key, table: nil)
}

func interfaceFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: interfaceText(key), locale: interfaceLocale, arguments: arguments)
}
