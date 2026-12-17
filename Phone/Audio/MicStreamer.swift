import AVFoundation

/// Sends this device's microphone to the Mac, for apps listening through Reach Microphone.
@MainActor
final class MicStreamer {
    /// Called on an audio queue.
    var onPacket: (@Sendable (Data) -> Void)?
    var onInterruption: ((String) -> Void)?
    private(set) var isRunning = false
    private var engine: AVAudioEngine?
    private var observers: [NSObjectProtocol] = []

    func start() async -> Bool {
        guard !isRunning else { return true }
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            try session.setActive(true)
        } catch {
            return false
        }
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let send = onPacket else { return false }
        let box = EncoderBox(send: send)
        engine.inputNode.installTap(onBus: 0, bufferSize: 960, format: format) { @Sendable buffer, _ in box.take(buffer) }
        do { try engine.start() } catch { return false }
        self.engine = engine
        isRunning = true
        watch()
        return true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    private func watch() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.onInterruption?("Another app needed the mic, so your Mac stopped using it.") }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.onInterruption?("Your headphones changed, so the mic turned off.") }
        })
    }

    private final class EncoderBox: @unchecked Sendable {
        private let encoder = OpusEncoder(channels: 1, bitRate: 40_000)
        private let send: @Sendable (Data) -> Void
        init(send: @escaping @Sendable (Data) -> Void) { self.send = send }
        func take(_ buffer: AVAudioPCMBuffer) { for packet in encoder?.encode(buffer) ?? [] { send(packet) } }
    }
}
