#if os(iOS) && canImport(Translation) && canImport(FoundationModels) && compiler(>=6.2)
import Foundation
import FoundationModels
import Translation

@available(iOS 26.4, *)
@MainActor
final class AppleLocalTranslation {
    private var sessions: [String: TranslationSession] = [:]

    private func locale(_ language: WatchSpeechLanguage) -> Locale.Language {
        Locale.Language(identifier: language == .mandarin ? "zh-Hans" : language.code)
    }

    func checkAvailability(partner: WatchSpeechLanguage) async -> (ready: Bool, status: String) {
        guard SystemLanguageModel.default.isAvailable else {
            return (false, "Apple Intelligence 未就绪，当前用 Google 离线")
        }

        let availability = LanguageAvailability(preferredStrategy: .highFidelity)
        let other = locale(partner)
        let vietnamese = locale(.vietnamese)
        let toVietnamese = await availability.status(from: other, to: vietnamese)
        let fromVietnamese = await availability.status(from: vietnamese, to: other)
        guard toVietnamese == .installed, fromVietnamese == .installed else {
            sessions.removeAll()
            return (false, "苹果翻译模型未就绪，当前用 Google 离线")
        }
        return (true, "苹果翻译 · 请求高保真")
    }

    func translate(_ text: String, source: WatchSpeechLanguage, target: WatchSpeechLanguage) async throws -> String {
        guard SystemLanguageModel.default.isAvailable else {
            throw LocalError.message("Apple Intelligence 未就绪")
        }
        let session: TranslationSession
        let key = "\(source.code):\(target.code)"
        if let cached = sessions[key] {
            session = cached
        } else {
            session = TranslationSession(installedSource: locale(source),
                                         target: locale(target),
                                         preferredStrategy: .highFidelity)
            guard await session.isReady else { throw LocalError.message("苹果离线模型尚未安装") }
            sessions[key] = session
        }
        let response = try await session.translate(text)
        let translated = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translated.isEmpty else { throw LocalError.message("苹果翻译返回空内容") }
        return translated
    }
}
#endif
