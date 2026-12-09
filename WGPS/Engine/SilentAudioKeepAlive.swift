import AVFoundation
import Foundation

/// Plays looped silent PCM audio under `.playback` + `.mixWithOthers` so iOS keeps WGPS
/// runnable in the background during active spoofing, route simulation, and iOS 27 pairing
/// without interrupting music or podcasts.
@MainActor
final class SilentAudioKeepAlive {
    private var player: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?
    private(set) var isActive = false

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        player?.stop()
    }

    func start() {
        if isActive, let player, player.isPlaying {
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)

            let url = try Self.ensureSilentWAV()
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.numberOfLoops = -1
            audioPlayer.volume = 0.01
            audioPlayer.prepareToPlay()
            audioPlayer.play()

            player = audioPlayer
            isActive = true
            registerInterruptionObserverIfNeeded()
            NSLog("[WGPS] silent audio keep-alive started")
        } catch {
            NSLog("[WGPS] silent audio keep-alive failed: %@", error.localizedDescription)
        }
    }

    func stop() {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }

        let wasRunning = isActive || player != nil
        player?.stop()
        player = nil
        isActive = false

        if wasRunning {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func registerInterruptionObserverIfNeeded() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType),
                  type == .ended else {
                return
            }
            Task { @MainActor [weak self] in
                self?.resumeAfterInterruption()
            }
        }
    }

    private func resumeAfterInterruption() {
        guard isActive else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        player?.play()
    }

    private static func ensureSilentWAV() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wgps-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        let sampleRate: Int = 8000
        let durationSamples = sampleRate / 10 // 0.1s mono 16-bit PCM silence
        var data = Data()

        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        let dataSize = UInt32(durationSamples * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        appendUInt32(36 + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        data.append(contentsOf: Array("data".utf8))
        appendUInt32(dataSize)
        data.append(Data(count: Int(dataSize)))

        try data.write(to: url, options: .atomic)
        return url
    }
}
