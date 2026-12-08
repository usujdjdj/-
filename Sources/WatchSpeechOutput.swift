#if os(watchOS)
import AVFoundation

/// Routes synthesized speech through the microphone engine's output so that
/// voice processing can use the played audio as its echo reference.
@MainActor
final class WatchSpeechOutput {
    private let synth = AVSpeechSynthesizer()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private weak var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var token: UUID?
    private var pendingBuffers = 0
    private var finishedWriting = false
    private var played = false
    private var startup: Task<Void, Never>?
    private var drainWatchdog: Task<Void, Never>?
    private var audioDuration: TimeInterval = 0
    private var onStart: (() -> Void)?
    private var onFinish: ((Bool) -> Void)?

    init?(engine: AVAudioEngine) {
        let route = engine.outputNode.inputFormat(forBus: 0)
        guard route.sampleRate > 0, route.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else { return nil }
        self.format = format
        self.engine = engine
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func play(_ utterance: AVSpeechUtterance, onStart: @escaping () -> Void, onFinish: @escaping (Bool) -> Void) {
        stop()
        let token = UUID()
        self.token = token
        self.onStart = onStart
        self.onFinish = onFinish
        startup = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard let self, self.token == token, !self.played else { return }
            self.finish(played: false)
        }
        synth.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            // Copy before returning. The synthesizer owns the callback buffer.
            let finished = pcm.frameLength == 0
            let copy = finished ? nil : Self.copy(pcm)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == token else { return }
                if finished {
                    self.finishedWriting = true
                    if self.pendingBuffers == 0 { self.finish(played: self.played) }
                } else if let copy {
                    self.enqueue(copy, token: token)
                }
            }
        }
    }

    func stop() {
        token = nil
        startup?.cancel()
        startup = nil
        drainWatchdog?.cancel()
        drainWatchdog = nil
        audioDuration = 0
        onStart = nil
        onFinish = nil
        synth.stopSpeaking(at: .immediate)
        player.stop()
        converter = nil
        pendingBuffers = 0
        finishedWriting = false
        played = false
    }

    private func enqueue(_ pcm: AVAudioPCMBuffer, token: UUID) {
        guard engine?.isRunning == true else { return }
        if converter?.inputFormat != pcm.format { converter = AVAudioConverter(from: pcm.format, to: format) }
        let capacity = AVAudioFrameCount(ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate)) + 128
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return pcm
        }
        guard result != .error, error == nil, output.frameLength > 0,
              let samples = output.floatChannelData?.pointee else { return }
        for index in 0..<Int(output.frameLength) { samples[index] = WatchSpeechGain.amplify(samples[index]) }
        pendingBuffers += 1
        audioDuration += Double(output.frameLength) / format.sampleRate
        player.scheduleBuffer(output, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in self?.bufferPlayed(token) }
        }
        if !played {
            startup?.cancel()
            startup = nil
            played = true
            onStart?()
            player.play()
            let started = ProcessInfo.processInfo.systemUptime
            drainWatchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    guard let self, self.token == token else { return }
                    if self.engine?.isRunning != true ||
                        ProcessInfo.processInfo.systemUptime - started > self.audioDuration + 2.5 {
                        self.finish(played: true)
                        return
                    }
                }
            }
        }
    }

    private func bufferPlayed(_ token: UUID) {
        guard self.token == token else { return }
        pendingBuffers -= 1
        if finishedWriting && pendingBuffers == 0 { finish(played: true) }
    }

    private func finish(played: Bool) {
        let callback = onFinish
        stop()
        callback?(played)
    }

    nonisolated private static func copy(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: pcm.format, frameCapacity: pcm.frameLength) else { return nil }
        copy.frameLength = pcm.frameLength
        let source = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (input, output) in zip(source, destination) {
            if let from = input.mData, let to = output.mData {
                memcpy(to, from, Int(min(input.mDataByteSize, output.mDataByteSize)))
            }
        }
        return copy
    }
}
#endif
