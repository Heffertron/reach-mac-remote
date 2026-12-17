import AVFoundation
import CoreAudio

/// Plays the Mac's sound.
final class SoundPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "reach.player", qos: .userInteractive)
    private let ring = SampleRing(channels: 2)
    private var decoder: OpusDecoder?
    private var engine: AVAudioEngine?

    func start() {
        queue.async { [self] in
            guard engine == nil else { return }
            decoder = OpusDecoder(channels: 2)
            ring.reset()
            let session = AVAudioSession.sharedInstance()
            // Leave the category alone if the microphone has already set one that can do both.
            if session.category != .playAndRecord { try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers]) }
            try? session.setActive(true)
            let engine = AVAudioEngine(), ring = ring, format = OpusFormat.pcm(channels: 2)
            let source = AVAudioSourceNode(format: format) { _, _, frames, output in
                let buffers = UnsafeMutableAudioBufferListPointer(output)
                ring.read(into: buffers.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }, frames: Int(frames))
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: format)
            try? engine.start()
            self.engine = engine
        }
    }

    func stop() {
        queue.async { [self] in
            engine?.stop()
            engine = nil
            decoder = nil
        }
    }

    func receive(_ packet: Data) {
        queue.async { [self] in
            guard let engine, let buffer = decoder?.decode(packet), let samples = buffer.floatChannelData else { return }
            // A call or a change of headphones stops the engine without telling anyone.
            if !engine.isRunning { try? engine.start() }
            ring.write([UnsafePointer(samples[0]), UnsafePointer(samples[1])], frames: Int(buffer.frameLength))
        }
    }
}
