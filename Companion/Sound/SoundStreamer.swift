import AVFoundation
@preconcurrency import ScreenCaptureKit

/// Captures everything the Mac plays and hands it over as Opus packets.
final class SoundStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onPacket: ((Data) -> Void)?
    private let queue = DispatchQueue(label: "reach.sound", qos: .userInteractive)
    private var stream: SCStream?
    private var encoder: OpusEncoder?
    private var wanted = false

    func start(remote: Bool) {
        queue.async { [self] in
            guard !wanted else { return }
            wanted = true
            encoder = OpusEncoder(channels: 2, bitRate: remote ? 96_000 : 160_000)
            begin()
        }
    }

    func stop() {
        queue.async { [self] in
            wanted = false
            stream?.stopCapture { _ in }
            stream = nil
            encoder = nil
        }
    }

    private func begin() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else { throw CocoaError(.featureUnsupported) }
                let configuration = SCStreamConfiguration()
                configuration.capturesAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                configuration.excludesCurrentProcessAudio = true
                // A stream always has a picture. This one is as small and slow as it can be.
                configuration.width = 2
                configuration.height = 2
                configuration.minimumFrameInterval = CMTime(value: 5, timescale: 1)
                let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                                      configuration: configuration, delegate: self)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                try await stream.startCapture()
                queue.async {
                    if self.wanted { self.stream = stream } else { stream.stopCapture { _ in } }
                }
            } catch {
                restartSoon()
            }
        }
    }

    private func restartSoon() {
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, wanted, stream == nil else { return }
            begin()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            self.stream = nil
            restartSoon()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sample.isValid, let description = sample.formatDescription,
              let format = AVAudioFormat(cmAudioFormatDescription: description) as AVAudioFormat? else { return }
        try? sample.withAudioBufferList { list, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            for packet in encoder?.encode(buffer) ?? [] { onPacket?(packet) }
        }
    }
}
