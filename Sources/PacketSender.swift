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

    func accept(_ buffer: AVAudioPCMBuffer, muted: Bool) {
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
        // Send silence during playback so the phone's audio session stays alive without hearing the Watch itself.
        let pcm = (0..<Int(out.frameLength)).map { i in
            let value = !muted && floats[i].isFinite ? max(-1, min(1, floats[i])) : 0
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

    var isMuted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return muted || ProcessInfo.processInfo.systemUptime < releaseAfter
    }

    func setMuted(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        muted = value
        releaseAfter = value ? 0 : ProcessInfo.processInfo.systemUptime + 0.25
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        muted = false
        releaseAfter = 0
    }
}
#endif
