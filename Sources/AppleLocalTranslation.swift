#if os(iOS) && canImport(Translation) && canImport(FoundationModels) && compiler(>=6.2)
import Foundation
import FoundationModels
import Translation

@available(iOS 26.4, *)
@MainActor
final class AppleLocalTranslation {
    private let chinese = Locale.Language(identifier: "zh-Hans")
    private let vietnamese = Locale.Language(identifier: "vi")
    private var sessions: [String: TranslationSession] = [:]

    func checkAvailability() async -> (ready: Bool, status: String) {
        guard SystemLanguageModel.default.isAvailable else {
            return (false, "Apple Intelligence 未就绪，当前用 Google 离线")
        }

        let availability = LanguageAvailability(preferredStrategy: .highFidelity)
        let zhToVi = await availability.status(from: chinese, to: vietnamese)
        let viToZh = await availability.status(from: vietnamese, to: chinese)
        guard zhToVi == .installed, viToZh == .installed else {
            sessions.removeAll()
            return (false, "苹果中越模型未就绪，当前用 Google 离线")
        }
        return (true, "苹果翻译 · 请求高保真")
    }

    func translate(_ text: String, source: String) async throws -> String {
        guard SystemLanguageModel.default.isAvailable else {
            throw LocalError.message("Apple Intelligence 未就绪")
        }
        let session: TranslationSession
        if let cached = sessions[source] {
            session = cached
        } else {
            session = TranslationSession(installedSource: source == "zh" ? chinese : vietnamese,
                                         target: source == "zh" ? vietnamese : chinese,
                                         preferredStrategy: .highFidelity)
            guard await session.isReady else { throw LocalError.message("苹果离线模型尚未安装") }
            sessions[source] = session
        }
        let response = try await session.translate(text)
        let target = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw LocalError.message("苹果翻译返回空内容") }
        return target
    }
}
#endif
