import AppKit

/// Sends the pointer's picture when it changes, so the phone can draw it without waiting for video.
@MainActor
final class CursorWatcher {
    var onChange: ((CursorImage?) -> Void)?
    private var timer: Timer?
    private var lastSeed: Int32 = -1
    private var lastImage: Data?

    /// Goes up every time any app changes the pointer. Reading it costs nothing.
    private static let seed: (@convention(c) () -> Int32)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCurrentCursorSeed") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    /// Whether macOS still lets apps read the pointer. If it stops, the pointer goes back into the video.
    static var isAvailable: Bool { image() != nil }

    func start() {
        stop()
        lastSeed = -1
        lastImage = nil
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        check()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        if let seed = Self.seed?() {
            guard seed != lastSeed else { return }
            lastSeed = seed
        }
        guard let image = Self.image(), image.png != lastImage else { return }
        lastImage = image.png
        onChange?(image)
    }

    private static func image() -> CursorImage? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let size = cursor.image.size
        guard size.width > 0, size.height > 0, size.width < 200 else { return nil }
        let scale = 3.0
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                            pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        cursor.image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return CursorImage(png: png, width: size.width, height: size.height,
                           hotX: cursor.hotSpot.x, hotY: cursor.hotSpot.y)
    }
}
