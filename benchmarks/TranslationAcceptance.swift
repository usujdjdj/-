import Foundation
import MLKitCommon
import MLKitTranslate
import Translation
import XCTest

final class TranslationAcceptance: XCTestCase {
    private struct Sample {
        let id: Int
        let zh: String
        let vi: String
    }

    private struct Result: Encodable {
        let id: Int
        let direction: String
        let engine: String
        let output: String?
        let error: String?
        let milliseconds: Int?
    }

    @MainActor
    func testRecordRealTranslations() async throws {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: "zh-vi-test-corpus", withExtension: "tsv"))
        let samples = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst().map { row in
            let cells = row.split(separator: "\t").map(String.init)
            return Sample(id: try XCTUnwrap(Int(cells[0])), zh: cells[2], vi: cells[3])
        }
        XCTAssertEqual(samples.count, 20)
        var results: [Result] = []
        for reverse in [false, true] {
            let direction = reverse ? "vi-zh" : "zh-vi"
            let source = Locale.Language(identifier: reverse ? "vi" : "zh-Hans")
            let target = Locale.Language(identifier: reverse ? "zh-Hans" : "vi")
            if #available(iOS 26.4, *) {
                let availability = LanguageAvailability(preferredStrategy: .highFidelity)
                let readiness = await availability.status(from: source, to: target)
                if readiness == .installed {
                    let session = TranslationSession(installedSource: source, target: target, preferredStrategy: .highFidelity)
                    for sample in samples {
                        let start = ContinuousClock.now
                        do {
                            let response = try await session.translate(reverse ? sample.vi : sample.zh)
                            results.append(Result(id: sample.id, direction: direction, engine: "Apple", output: response.targetText,
                                                  error: nil, milliseconds: elapsed(since: start)))
                        } catch {
                            results.append(failure(sample, direction, "Apple", String(describing: error)))
                        }
                    }
                } else {
                    results += samples.map { failure($0, direction, "Apple", "On-device model availability: \(readiness)") }
                }
            } else {
                results += samples.map { failure($0, direction, "Apple", "High-fidelity translation requires iOS 26.4") }
            }

            let translator = Translator.translator(options: TranslatorOptions(
                sourceLanguage: reverse ? .vietnamese : .chinese,
                targetLanguage: reverse ? .chinese : .vietnamese))
            do {
                try await download(translator)
            } catch {
                results += samples.map { failure($0, direction, "MLKit", String(describing: error)) }
                continue
            }
            for sample in samples {
                let start = ContinuousClock.now
                do {
                    let output = try await translate(reverse ? sample.vi : sample.zh, using: translator)
                    results.append(Result(id: sample.id, direction: direction, engine: "MLKit", output: output,
                                          error: nil, milliseconds: elapsed(since: start)))
                } catch {
                    results.append(failure(sample, direction, "MLKit", String(describing: error)))
                }
            }
        }
        let writer = JSONEncoder()
        writer.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = XCTAttachment(data: try writer.encode(results), uniformTypeIdentifier: "public.json")
        file.name = "UniVoice-Apple-MLKit-actual-results.json"
        file.lifetime = .keepAlways
        add(file)
        for engine in ["Apple", "MLKit"] {
            let rows = results.filter { $0.engine == engine }
            print("\(engine): \(rows.filter { $0.output != nil }.count) actual results, \(rows.filter { $0.error != nil }.count) errors")
            if let firstError = rows.compactMap(\.error).first { print("\(engine) first error: \(firstError)") }
        }
        XCTAssertEqual(results.count, 80)
    }

    private func failure(_ sample: Sample, _ direction: String, _ engine: String, _ error: String) -> Result {
        Result(id: sample.id, direction: direction, engine: engine, output: nil, error: error, milliseconds: nil)
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Int {
        let parts = (ContinuousClock.now - start).components
        return Int(parts.seconds) * 1_000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    @MainActor
    private func download(_ translator: Translator) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            translator.downloadModelIfNeeded(with: ModelDownloadConditions(allowsCellularAccess: false, allowsBackgroundDownloading: false)) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    @MainActor
    private func translate(_ input: String, using translator: Translator) async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            translator.translate(input) { output, error in
                if let output { continuation.resume(returning: output) }
                else { continuation.resume(throwing: error ?? URLError(.cannotDecodeContentData)) }
            }
        }
    }
}
