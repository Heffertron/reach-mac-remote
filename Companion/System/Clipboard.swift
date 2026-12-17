import AppKit

/// Watches for copies on the Mac and sends them over; puts what the phone sends on the Mac's clipboard.
@MainActor
final class ClipboardWatcher {
    var onCopy: ((ClipboardItem) -> Void)?
    private var timer: Timer?
    private var count = 0

    func start() {
        stop()
        // Only what's copied from now on. What was already there is nobody's business.
        count = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func put(_ item: ClipboardItem) {
        let board = NSPasteboard.general
        board.clearContents()
        switch item {
        case .text(let text): board.setString(text, forType: .string)
        case .image(let data): if let image = NSImage(data: data) { board.writeObjects([image]) }
        }
        count = board.changeCount
    }

    func put(files: [URL]) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(files as [NSURL])
        count = board.changeCount
    }

    private func check() {
        let board = NSPasteboard.general
        guard board.changeCount != count else { return }
        count = board.changeCount
        // Password managers mark what they copy. Those never leave the Mac.
        let hidden = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"]
        guard let types = board.types, !types.contains(where: { hidden.contains($0.rawValue) }) else { return }
        if let text = board.string(forType: .string), !text.isEmpty {
            if text.utf8.count < 1_000_000 { onCopy?(.text(text)) }
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff),
                  let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]), png.count < 8_000_000 {
            onCopy?(.image(png))
        }
    }
}
