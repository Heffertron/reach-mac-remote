import AVFoundation

/// Opus in 20 ms packets, both ways. Sound from the Mac is stereo and the phone's microphone is mono.
enum OpusFormat {
    static let frames: AVAudioFrameCount = 960

    static func pcm(channels: AVAudioChannelCount) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: false)!
    }

    static func opus(channels: AVAudioChannelCount) -> AVAudioFormat {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: frames, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &description)!
    }
}

/// Takes sound in whatever sizes it arrives and hands back whole packets. Not thread-safe; keep it on one queue.
final class OpusEncoder {
    private let channels: AVAudioChannelCount
    private let pcm: AVAudioFormat
    private let converter: AVAudioConverter
    private var resampler: AVAudioConverter?
    private var pending: [[Float]]

    init?(channels: AVAudioChannelCount, bitRate: Int) {
        self.channels = channels
        pcm = OpusFormat.pcm(channels: channels)
        guard let converter = AVAudioConverter(from: pcm, to: OpusFormat.opus(channels: channels)) else { return nil }
        converter.bitRate = bitRate
        self.converter = converter
        pending = Array(repeating: [], count: Int(channels))
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> [Data] {
        guard let buffer = matching(buffer), let samples = buffer.floatChannelData else { return [] }
        for channel in 0..<Int(channels) {
            pending[channel].append(contentsOf: UnsafeBufferPointer(start: samples[channel], count: Int(buffer.frameLength)))
        }
        var packets: [Data] = []
        let size = Int(OpusFormat.frames)
        while pending[0].count >= size {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: OpusFormat.frames) else { break }
            chunk.frameLength = OpusFormat.frames
            for channel in 0..<Int(channels) {
                pending[channel].withUnsafeBufferPointer {
                    chunk.floatChannelData![channel].update(from: $0.baseAddress!, count: size)
                }
                pending[channel].removeFirst(size)
            }
            if let packet = compress(chunk) { packets.append(packet) }
        }
        return packets
    }

    private func compress(_ chunk: AVAudioPCMBuffer) -> Data? {
        let output = AVAudioCompressedBuffer(format: converter.outputFormat, packetCapacity: 1,
                                             maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return chunk
        }
        guard error == nil, output.packetCount == 1, let packet = output.packetDescriptions?.pointee else { return nil }
        return Data(bytes: output.data.advanced(by: Int(packet.mStartOffset)), count: Int(packet.mDataByteSize))
    }

    private func matching(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == pcm { return buffer }
        if resampler?.inputFormat != buffer.format { resampler = AVAudioConverter(from: buffer.format, to: pcm) }
        guard let resampler else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 48_000 / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        resampler.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}

final class OpusDecoder {
    let pcm: AVAudioFormat
    private let opus: AVAudioFormat
    private let converter: AVAudioConverter

    init?(channels: AVAudioChannelCount) {
        pcm = OpusFormat.pcm(channels: channels)
        opus = OpusFormat.opus(channels: channels)
        guard let converter = AVAudioConverter(from: opus, to: pcm) else { return nil }
        self.converter = converter
    }

    func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        guard !packet.isEmpty, packet.count < 8192,
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: OpusFormat.frames * 2) else { return nil }
        let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
