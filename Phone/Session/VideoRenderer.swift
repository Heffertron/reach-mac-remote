import AVFoundation
import UIKit

/// Puts arriving pictures on screen. Frames go from the network queue straight to the video hardware.
final class VideoRenderer: @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    /// Called on the network queue.
    var onSize: ((CGSize) -> Void)?
    var needsKeyFrame: (() -> Void)?

    private let lock = NSLock()
    private var format: CMVideoFormatDescription?
    private var size = CGSize.zero
    private var waitingForKey = true
    private var arrivals: [CFTimeInterval] = []
    private var bytes: [(CFTimeInterval, Int)] = []

    init() {
        layer.videoGravity = .resize
        layer.backgroundColor = UIColor.black.cgColor
        layer.preventsDisplaySleepDuringVideoPlayback = true
    }

    func show(_ frame: VideoFrame) {
        let renderer = layer.sampleBufferRenderer
        lock.lock()
        defer { lock.unlock() }
        let now = CACurrentMediaTime()
        arrivals.append(now)
        bytes.append((now, frame.payload.count))
        arrivals.removeAll { now - $0 > 2 }
        bytes.removeAll { now - $0.0 > 2 }

        if frame.isKey {
            guard let format = HEVC.format(from: frame.parameterSets) else { return }
            self.format = format
            waitingForKey = false
        }
        // Leaving the app takes the video hardware away. Coming back needs a whole picture to start from.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            if !frame.isKey { waitingForKey = true }
        }
        guard !waitingForKey, let format, let sample = HEVC.sample(frame, format: format) else {
            needsKeyFrame?()
            return
        }
        renderer.enqueue(sample)
        let newSize = CGSize(width: frame.width, height: frame.height)
        if newSize != size {
            size = newSize
            onSize?(newSize)
        }
    }

    func reset() {
        lock.withLock {
            format = nil
            waitingForKey = true
            size = .zero
            arrivals.removeAll()
            bytes.removeAll()
        }
        layer.sampleBufferRenderer.flush(removingDisplayedImage: false)
    }

    /// Pictures and megabits a second, over the last two seconds.
    var rate: (frames: Double, megabits: Double) {
        lock.withLock {
            let now = CACurrentMediaTime()
            let frames = arrivals.filter { now - $0 <= 2 }.count
            let total = bytes.filter { now - $0.0 <= 2 }.reduce(0) { $0 + $1.1 }
            return (Double(frames) / 2, Double(total) * 8 / 2 / 1_000_000)
        }
    }
}
