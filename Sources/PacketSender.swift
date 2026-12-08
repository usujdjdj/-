#if os(watchOS)
import Foundation
import AVFoundation
import WatchConnectivity

// Used only by the serial microphone tap. All audio stays on this paired device link.
final class PacketSender: @unchecked Sendable {
    private let session: WCSession
    private let header: Data
    private let converter: AVAudioConverter
    private let target: AVAudioFormat
    private let voiceProcessing: Bool
    private var packet = Data()
    private var buffering = false
    private var playbackAudio = PlaybackAudioBuffer()
    private var startupAudio = StartupAudioBuffer()
    private var voiceDetector = SpeechActivityDetector()
    private let forwardLock = NSLock()
    private var forwarding = false

    func enableForwarding() {
        forwardLock.lock()
        forwarding = true
        forwardLock.unlock()
    }

    private var canForward: Bool {
        forwardLock.lock()
        defer { forwardLock.unlock() }
        return forwarding
    }

    init(session: WCSession, id: String, converter: AVAudioConverter, target: AVAudioFormat, voiceProcessing: Bool) {
        self.session = session
        self.header = Data(id.utf8)
        self.converter = converter
        self.target = target
        self.voiceProcessing = voiceProcessing
    }

    func accept(_ buffer: AVAudioPCMBuffer, gate: WatchPlaybackGate) {
        let count = AVAudioFrameCount(ceil(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate)) + 128
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: count) else { return }
        var consumed = false
        var error: NSError?
        let result = converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, result != .error, let floats = out.floatChannelData?[0] else { return }
        let length = Int(out.frameLength)
        guard length > 0 else { return }
        // Use 50-ms peaks so a trailing syllable is not averaged out across the tap.
        var voiced = false
        for start in stride(from: 0, to: length, by: 800) {
            let end = min(start + 800, length)
            var power: Float = 0
            for i in start..<end {
                if floats[i].isFinite { power += floats[i] * floats[i] }
            }
            voiced = voiceDetector.observe(power: power / Float(end - start)) || voiced
        }
        let playing = gate.observe(voiced: voiced)
        let keepForReplay = playing && !voiceProcessing
        if keepForReplay != buffering {
            flushPacket()
            if !keepForReplay {
                replayBufferedAudio()
            }
            buffering = keepForReplay
        }
        let pcm = (0..<length).map { i in
            let value = floats[i].isFinite ? max(-1, min(1, floats[i])) : 0
            return Int16(value * 32767).littleEndian
        }
        packet.append(pcm.withUnsafeBytes { Data($0) })
        if packet.count >= 3200 { flushPacket() }
    }

    private func flushPacket() {
        guard !packet.isEmpty else { return }
        if buffering {
            playbackAudio.append(packet)
            // Keep the phone connection and endpoint detector alive during
            // playback. The captured PCM comes next, before any new live PCM.
            forward(Data(count: packet.count))
        } else {
            forward(packet)
        }
        packet.removeAll(keepingCapacity: true)
    }

    private func replayBufferedAudio() {
        // Keep replay messages below the phone's 40 KB limit and avoid a
        // burst of one WatchConnectivity message per tap callback.
        var batch = Data()
        for recorded in playbackAudio.drain() {
            if batch.count + recorded.count > 16_000 {
                forward(batch)
                batch.removeAll(keepingCapacity: true)
            }
            batch.append(recorded)
        }
        if !batch.isEmpty { forward(batch) }
    }

    private func forward(_ audio: Data) {
        var message = header
        message.append(audio)
        if !canForward {
            startupAudio.keepWhileStarting(message)
        } else if session.isReachable {
            for outgoing in startupAudio.drain(with: message) {
                session.sendMessageData(outgoing, replyHandler: nil, errorHandler: nil)
            }
        } else {
            startupAudio.keepWhileDisconnected(message)
        }
    }
}

final class WatchPlaybackGate: @unchecked Sendable {
    private let lock = NSLock()
    private let debounce: TimeInterval
    private var playing = false
    private var pauseWindow: SpeechPauseWindow

    init(debounce: TimeInterval = UserDefaults.standard.object(forKey: "watchSpeechEndpointDebounce") as? Double
         ?? SpeechPauseWindow.defaultDebounce) {
        self.debounce = debounce
        pauseWindow = SpeechPauseWindow(debounce: debounce)
    }

    func observe(voiced: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !playing { pauseWindow.observe(voiced: voiced, now: ProcessInfo.processInfo.systemUptime) }
        return playing
    }

    func tryBeginPlayback() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !playing, pauseWindow.isQuiet(now: ProcessInfo.processInfo.systemUptime) else { return false }
        playing = true
        return true
    }

    func finishPlayback() {
        lock.lock()
        defer { lock.unlock() }
        playing = false
        pauseWindow = SpeechPauseWindow(debounce: debounce)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        playing = false
        pauseWindow = SpeechPauseWindow(debounce: debounce)
    }
}
#endif
