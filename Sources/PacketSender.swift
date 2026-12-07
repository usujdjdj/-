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
    private var packet = Data()

    init(session: WCSession, id: String, converter: AVAudioConverter, target: AVAudioFormat) {
        self.session = session
        self.header = Data(id.utf8)
        self.converter = converter
        self.target = target
    }

    func accept(_ buffer: AVAudioPCMBuffer, gate: WatchPlaybackGate) {
        guard session.isReachable else { packet.removeAll(keepingCapacity: true); return }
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
        let voiced = stride(from: 0, to: length, by: 800).contains { start in
            let end = min(start + 800, length)
            var power: Float = 0
            for i in start..<end {
                if floats[i].isFinite { power += floats[i] * floats[i] }
            }
            return power / Float(end - start) > 0.000065
        }
        let forwardMic = gate.observeAndShouldForward(voiced: voiced)
        // Send silence while the Watch is speaking so it never retranscribes its own translation.
        let pcm = (0..<length).map { i in
            let value = forwardMic && floats[i].isFinite ? max(-1, min(1, floats[i])) : 0
            return Int16(value * 32767).littleEndian
        }
        packet.append(pcm.withUnsafeBytes { Data($0) })
        // ~250 ms at 16 kHz mono Int16. No cloud, no temporary audio files.
        if packet.count >= 8000 {
            var message = header
            message.append(packet)
            session.sendMessageData(message, replyHandler: nil, errorHandler: nil)
            packet.removeAll(keepingCapacity: true)
        }
    }
}

final class WatchPlaybackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var muted = false
    private var releaseAfter: TimeInterval = 0

    private var pauseWindow = SpeechPauseWindow()

    func observeAndShouldForward(voiced: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard !muted, now >= releaseAfter else { return false }
        pauseWindow.observe(voiced: voiced, now: now)
        return true
    }

    func tryBeginPlayback() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard !muted, now >= releaseAfter, pauseWindow.isQuiet(now: now) else { return false }
        muted = true
        return true
    }

    func finishPlayback() {
        lock.lock()
        defer { lock.unlock() }
        muted = false
        pauseWindow = SpeechPauseWindow()
        releaseAfter = ProcessInfo.processInfo.systemUptime + 0.25
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        muted = false
        releaseAfter = 0
        pauseWindow = SpeechPauseWindow()
    }
}
#endif
