import Foundation
import os

/// A short cushion between the network and the sound hardware. It waits for 60 ms before playing, and
/// skips ahead when more than a quarter of a second has built up, so sound never lags behind.
final class SampleRing: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let channels: Int
    private let capacity = 48_000
    private var samples: [Float]
    private var start = 0
    private var count = 0
    private var primed = false
    private let cushion = 48 * 60
    private let most = 48 * 250

    init(channels: Int) {
        self.channels = channels
        samples = Array(repeating: 0, count: capacity * channels)
    }

    func reset() { lock.withLock { start = 0; count = 0; primed = false } }

    func write(_ input: [UnsafePointer<Float>], frames: Int) {
        lock.withLockUnchecked {
            for frame in 0..<frames {
                let place = (start + count) % capacity
                for channel in 0..<channels { samples[place * channels + channel] = input[min(channel, input.count - 1)][frame] }
                if count < capacity { count += 1 } else { start = (start + 1) % capacity }
            }
            if count > most {
                start = (start + count - cushion) % capacity
                count = cushion
            }
            if count >= cushion { primed = true }
        }
    }

    /// Interleaved, for a device with any number of channels.
    func read(into output: UnsafeMutablePointer<Float>, frames: Int, channels wanted: Int) {
        read(frames: frames) { frame, channel, value in
            output[frame * wanted + channel] = value
        } channels: { wanted }
    }

    /// One buffer per channel, as AVAudioEngine likes it.
    func read(into outputs: [UnsafeMutablePointer<Float>], frames: Int) {
        read(frames: frames) { frame, channel, value in outputs[channel][frame] = value } channels: { outputs.count }
    }

    private func read(frames: Int, _ put: (Int, Int, Float) -> Void, channels wanted: () -> Int) {
        let wanted = wanted()
        lock.withLockUnchecked {
            for frame in 0..<frames {
                let playing = primed && count > 0
                if !playing { primed = false }
                for channel in 0..<wanted {
                    put(frame, channel, playing ? samples[start * channels + min(channel, channels - 1)] : 0)
                }
                if playing {
                    start = (start + 1) % capacity
                    count -= 1
                }
            }
        }
    }
}
