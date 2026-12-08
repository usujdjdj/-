#if os(iOS)
import AVFoundation
import Speech

/// A single bounded request against Apple's on-device recognizer. No audio is
/// written to disk or sent to a recognition server.
@MainActor
final class AppleOfflineSpeech {
    private var recognizers: [String: SFSpeechRecognizer] = [:]

    static var authorization: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static func requestAuthorization() async {
        guard authorization == .notDetermined else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in c.resume() }
        }
    }

    func canRecognize(_ source: String) -> Bool {
        guard Self.authorization == .authorized,
              let recognizer = recognizer(for: source) else { return false }
        return recognizer.supportsOnDeviceRecognition && recognizer.isAvailable
    }

    func recognize(_ samples: [Float], source: String, draft: Bool) async -> String? {
        guard canRecognize(source), let recognizer = recognizer(for: source),
              !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let target = buffer.floatChannelData?.pointee else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let address = source.baseAddress { target.update(from: address, count: source.count) }
        }
        return await BoundedRequest().run(recognizer: recognizer, buffer: buffer, draft: draft)
    }

    private func recognizer(for source: String) -> SFSpeechRecognizer? {
        if let cached = recognizers[source] { return cached }
        guard let identifier = SpeechRecognitionChoice.localeIdentifier(for: source),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
              recognizer.locale.language.languageCode?.identifier == source else { return nil }
        recognizers[source] = recognizer
        return recognizer
    }

    @MainActor
    private final class BoundedRequest {
        private var completion: CheckedContinuation<String?, Never>?
        private var task: SFSpeechRecognitionTask?
        private var timer: Task<Void, Never>?
        private var partial: String?

        func run(recognizer: SFSpeechRecognizer, buffer: AVAudioPCMBuffer, draft: Bool) async -> String? {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = draft
            request.taskHint = .dictation
            return await withCheckedContinuation { continuation in
                completion = continuation
                task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let text = result?.bestTranscription.formattedString
                    let final = result?.isFinal == true
                    let failed = error != nil
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let text, !text.isEmpty { self.partial = text }
                        if final { self.finish(text) }
                        else if failed { self.finish(draft ? self.partial : nil) }
                    }
                }
                request.append(buffer)
                request.endAudio()
                // Keep the request alive until the callback or its deadline.
                timer = Task {
                    do { try await Task.sleep(for: .milliseconds(draft ? 900 : 1_400)) } catch { return }
                    self.finish(draft ? self.partial : nil)
                }
            }
        }

        private func finish(_ text: String?) {
            guard let completion else { return }
            self.completion = nil
            timer?.cancel()
            timer = nil
            task?.cancel()
            task = nil
            completion.resume(returning: text)
        }
    }
}
#endif
