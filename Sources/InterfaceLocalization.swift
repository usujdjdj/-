import Foundation

func interfaceText(_ key: String, bundle: Bundle = .main) -> String {
    bundle.localizedString(forKey: key, value: key, table: nil)
}

func interfaceFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: interfaceText(key), locale: .current, arguments: arguments)
}
