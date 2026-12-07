#if os(iOS)
import Foundation
import NaturalLanguage

struct AzureClient {
    let speechKey: String
    let speechRegion: String
    let translatorKey: String
    let translatorRegion: String

    struct Result {
        let original: String
        let translation: String
        let target: String
    }

    private struct Recognition: Decodable {
        struct Candidate: Decodable {
            let Confidence: Double
            let Display: String
        }

        let RecognitionStatus: String
        let NBest: [Candidate]?
    }

    private struct Translation: Decodable {
        struct Entry: Decodable { let text: String }
        let translations: [Entry]
    }

    private struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func translate(_ audio: Data) async throws -> Result {
        let region = speechRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard region.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil,
              !speechKey.isEmpty, !translatorKey.isEmpty else {
            throw Problem(message: "请先在 iPhone 上填写 Azure 区域和密钥")
        }

        async let chinese = recognize(audio, region: region, locale: "zh-CN")
        async let vietnamese = recognize(audio, region: region, locale: "vi-VN")
        let (zh, vi) = try await (chinese, vietnamese)
        // Cross-locale confidence is heuristic. Language evidence from the transcript
        // breaks close ties when the two recognizers both returned plausible text.
        let ranked = [(zh, "zh-Hans", "vi", NLLanguage.simplifiedChinese),
                      (vi, "vi", "zh-Hans", NLLanguage.vietnamese)]
            .compactMap { entry -> (Recognition.Candidate, String, String, Double)? in
                guard let candidate = entry.0 else { return nil }
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(candidate.Display)
                let languageScore = recognizer.languageHypotheses(withMaximum: 4)[entry.3] ?? 0
                return (candidate, entry.1, entry.2, candidate.Confidence + 0.15 * languageScore)
            }
            .sorted { $0.3 > $1.3 }

        guard let best = ranked.first else { throw Problem(message: "没听清，请重说一句") }
        if let next = ranked.dropFirst().first, best.3 - next.3 < 0.03 {
            throw Problem(message: "无法判断语言，请说一整句再试")
        }
        let translated = try await translateText(best.0.Display, from: best.1, to: best.2)
        return Result(original: best.0.Display, translation: translated, target: best.2)
    }

    private func recognize(_ audio: Data, region: String, locale: String) async throws -> Recognition.Candidate? {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "\(region).stt.speech.microsoft.com"
        endpoint.path = "/speech/recognition/conversation/cognitiveservices/v1"
        endpoint.queryItems = [.init(name: "language", value: locale), .init(name: "format", value: "detailed")]
        guard let url = endpoint.url else { throw Problem(message: "Speech 区域无效") }

        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(speechKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("audio/wav; codecs=audio/pcm; samplerate=16000", forHTTPHeaderField: "Content-Type")
        request.httpBody = audio
        let data = try await send(request, service: "Speech")
        let response = try JSONDecoder().decode(Recognition.self, from: data)
        return response.RecognitionStatus == "Success" ? response.NBest?.first : nil
    }

    private func translateText(_ text: String, from source: String, to target: String) async throws -> String {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "api.cognitive.microsofttranslator.com"
        endpoint.path = "/translate"
        endpoint.queryItems = [
            .init(name: "api-version", value: "3.0"),
            .init(name: "from", value: source),
            .init(name: "to", value: target)
        ]
        guard let url = endpoint.url else { throw Problem(message: "Translator 地址无效") }

        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue(translatorKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        let region = translatorRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        if !region.isEmpty {
            request.setValue(region, forHTTPHeaderField: "Ocp-Apim-Subscription-Region")
        }
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([["Text": text]])
        let data = try await send(request, service: "Translator")
        let result = try JSONDecoder().decode([Translation].self, from: data)
        guard let first = result.first?.translations.first else { throw Problem(message: "没有返回译文") }
        return first.text
    }

    private func send(_ request: URLRequest, service: String) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Problem(message: "\(service) 响应异常") }
        guard (200..<300).contains(http.statusCode) else {
            throw Problem(message: "\(service) 返回 HTTP \(http.statusCode)，请检查区域、密钥和配额")
        }
        return data
    }
}
#endif
