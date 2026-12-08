#if os(iOS)
import Foundation
import Network

enum OfflineSpeechDownload {
    // Multilingual Small is the existing default for Chinese and Vietnamese.
    static let variant = "openai_whisper-small"
    private static let modelRepo = "argmaxinc/whisperkit-coreml"
    private static let modelRevision = "0f63a7800b00dd0226abd051b906c246e1907482"
    private static let tokenizerRepo = "openai/whisper-small"
    private static let tokenizerRevision = "973afd24965f72e36ca33b3055d56a652f456b4d"
    private static let tokenizerFiles = ["config.json", "tokenizer.json", "tokenizer_config.json"]
    private static let hub = URL(string: "https://huggingface.co")!

    struct Progress {
        let fraction: Double
        let remainingBytes: Int64
        let remainingSeconds: TimeInterval?
    }

    private struct TreeItem: Decodable {
        let type: String
        let path: String
        let size: Int64
    }

    private struct Transfer {
        let source: URL
        let destination: URL
        let size: Int64
    }

    static func modelFolder(in base: URL) -> URL {
        base.appendingPathComponent("models/\(modelRepo)/\(variant)", isDirectory: true)
    }

    static func tokenizerFolder(in base: URL, model: URL?) -> URL? {
        let standard = base.appendingPathComponent("models/\(tokenizerRepo)", isDirectory: true)
        return ([standard] + (model.map { [$0] } ?? [])).first { folder in
            tokenizerFiles.allSatisfy { fileSize(folder.appendingPathComponent($0)) > 0 }
        }
    }

    static func requireWiFi() async throws {
        let onWiFi = await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: DispatchQueue(label: "com.prototype.zhvi.download-path"))
        }
        guard onWiFi else { throw URLError(.notConnectedToInternet) }
    }

    static func prepare(in base: URL, cachedModel: URL?, progress: @escaping (Progress) -> Void) async throws -> (URL, URL) {
        let cachedTokenizer = tokenizerFolder(in: base, model: cachedModel)
        if let cachedModel, let cachedTokenizer { return (cachedModel, cachedTokenizer) }

        try await requireWiFi()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let modelDestination = modelFolder(in: base)
        let tokenizerDestination = base.appendingPathComponent("models/\(tokenizerRepo)", isDirectory: true)
        let modelStaging = base.appendingPathComponent(".download-\(variant)", isDirectory: true)
        let tokenizerStaging = base.appendingPathComponent(".download-tokenizer-small", isDirectory: true)
        var transfers: [Transfer] = []
        if cachedModel == nil {
            transfers += try await files(in: modelRepo, revision: modelRevision, folder: variant,
                                         names: nil, destination: modelStaging, session: session)
        }
        if cachedTokenizer == nil {
            transfers += try await files(in: tokenizerRepo, revision: tokenizerRevision, folder: nil,
                                         names: tokenizerFiles, destination: tokenizerStaging, session: session)
        }

        let total = transfers.reduce(0) { $0 + $1.size }
        var completed = transfers.reduce(Int64(0)) { count, file in
            count + (fileSize(file.destination) == file.size ? file.size : 0)
        }
        progress(.init(fraction: Double(completed) / Double(total), remainingBytes: total - completed, remainingSeconds: nil))
        for file in transfers where fileSize(file.destination) != file.size {
            let alreadyCompleted = completed
            let started = ProcessInfo.processInfo.systemUptime
            try await download(file, session: session) { bytesWritten, resumedAt in
                let done = alreadyCompleted + min(file.size, bytesWritten)
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                let newBytes = bytesWritten - resumedAt
                let remaining = total - done
                let eta = elapsed >= 2 && newBytes > 0 ? Double(remaining) * elapsed / Double(newBytes) : nil
                progress(.init(fraction: Double(done) / Double(total), remainingBytes: remaining, remainingSeconds: eta))
            }
            completed += file.size
        }

        if cachedModel == nil { try install(modelStaging, at: modelDestination) }
        if cachedTokenizer == nil { try install(tokenizerStaging, at: tokenizerDestination) }
        return (cachedModel ?? modelDestination, cachedTokenizer ?? tokenizerDestination)
    }

    private static func files(in repo: String, revision: String, folder: String?, names: [String]?,
                              destination: URL, session: URLSession) async throws -> [Transfer] {
        let prefix = folder.map { "\($0)/" } ?? ""
        let tree = hub.appendingPathComponent("api/models/\(repo)/tree/\(revision)/\(folder ?? "")")
        var request = URLRequest(url: URL(string: "?recursive=true", relativeTo: tree)!.absoluteURL)
        request.allowsCellularAccess = false
        let (data, response) = try await session.data(for: request)
        try validate(response)
        let entries = try JSONDecoder().decode([TreeItem].self, from: data)
        let files = entries.compactMap { entry -> Transfer? in
            guard entry.type == "file", entry.size > 0, entry.path.hasPrefix(prefix),
                  names?.contains(entry.path) != false else { return nil }
            let relative = String(entry.path.dropFirst(prefix.count))
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
            return Transfer(source: hub.appendingPathComponent("\(repo)/resolve/\(revision)/\(entry.path)"),
                            destination: destination.appendingPathComponent(relative), size: entry.size)
        }
        guard !files.isEmpty, names.map({ $0.count == files.count }) ?? true else { throw URLError(.cannotParseResponse) }
        return files
    }

    private static func download(_ file: Transfer, session: URLSession,
                                 progress: @escaping (Int64, Int64) -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let resumeURL = file.destination.appendingPathExtension("resume")
        let resume = try? Data(contentsOf: resumeURL)
        let reporter = DownloadProgress(report: progress)
        let response: (URL, URLResponse)
        do {
            if let resume {
                response = try await session.download(resumeFrom: resume, delegate: reporter)
            } else {
                var request = URLRequest(url: file.source)
                request.allowsCellularAccess = false
                response = try await session.download(for: request, delegate: reporter)
            }
        } catch {
            if let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                try resumeData.write(to: resumeURL, options: .atomic)
            } else if resume != nil {
                try manager.removeItem(at: resumeURL)
            }
            throw error
        }
        let (temporary, headers) = response
        defer { try? manager.removeItem(at: temporary) }
        if resume != nil { try manager.removeItem(at: resumeURL) }
        try validate(headers)
        guard fileSize(temporary) == file.size else { throw URLError(.cannotDecodeContentData) }
        if manager.fileExists(atPath: file.destination.path) { try manager.removeItem(at: file.destination) }
        try manager.moveItem(at: temporary, to: file.destination)
    }

    private static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    private static func fileSize(_ file: URL) -> Int64 {
        let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return Int64(size ?? -1)
    }

    private static func install(_ staging: URL, at destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
    }

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let report: (Int64, Int64) -> Void
        private var resumedAt: Int64 = 0

        init(report: @escaping (Int64, Int64) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
            resumedAt = fileOffset
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            report(totalBytesWritten, resumedAt)
        }
    }
}
#endif
