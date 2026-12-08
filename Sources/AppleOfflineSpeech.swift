#if os(iOS)
import AVFoundation
import Speech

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
        guard Self.authorization == .authorized, let recognizer = recognizer(for: source) else { return false }
        return recognizer.supportsOnDeviceRecognition && recognizer.isAvailable
    }

    func start(source: String, receive: @escaping (Update) -> Void) -> Stream? {
        guard canRecognize(source), let recognizer = recognizer(for: source) else { return nil }
        return Stream(recognizer: recognizer, receive: receive)
    }

    private func recognizer(for source: String) -> SFSpeechRecognizer? {
        if let cached = recognizers[source] { return cached }
        guard let identifier = SpeechRecognitionChoice.localeIdentifier(for: source),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
              recognizer.locale.language.languageCode?.identifier == source else { return nil }
        recognizers[source] = recognizer
        return recognizer
    }

    struct Update: Sendable {
        let text: String
        let confidence: Float?
        let observedAt: UInt64
        let final: Bool
        let failed: Bool
    }

    @MainActor
    final class Stream {
        private let request = SFSpeechAudioBufferRecognitionRequest()
        private let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
        private var task: SFSpeechRecognitionTask?
        private var ended = false

        init(recognizer: SFSpeechRecognizer, receive: @escaping (Update) -> Void) {
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let observedAt = DispatchTime.now().uptimeNanoseconds
                let segments = result?.bestTranscription.segments ?? []
                let confidence = segments.map(\.confidence).filter { $0 > 0 }
                let update = Update(text: result?.bestTranscription.formattedString ?? "",
                                    confidence: confidence.isEmpty ? nil : confidence.reduce(0, +) / Float(confidence.count),
                                    observedAt: observedAt, final: result?.isFinal == true, failed: error != nil)
                Task { @MainActor [weak self] in
                    guard self?.task != nil else { return }
                    receive(update)
                }
            }
        }

        func append(_ samples: [Float]) {
            guard task != nil, !ended, !samples.isEmpty, let format,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let target = buffer.floatChannelData?.pointee else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { input in
                if let address = input.baseAddress { target.update(from: address, count: input.count) }
            }
            request.append(buffer)
        }

        func end() {
            guard task != nil, !ended else { return }
            ended = true
            request.endAudio()
        }

        func cancel() {
            let running = task
            task = nil
            running?.cancel()
        }
    }
}
#endif
