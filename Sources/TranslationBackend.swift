enum TranslationBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case google, apple
    var id: String { rawValue }
    var menuLabel: String { self == .google ? "Google 离线" : "苹果高保真（试验）" }
    var attribution: String { self == .google ? "Translated by Google" : "苹果翻译" }

    func effective(appleReady: Bool) -> TranslationBackend {
        self == .apple && appleReady ? .apple : .google
    }
}
