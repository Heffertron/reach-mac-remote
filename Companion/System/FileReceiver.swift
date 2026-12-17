import AppKit

/// Takes files from one link and puts them in Downloads › Reach.
final class FileReceiver: @unchecked Sendable {
    /// Set by the command-line test so it never touches the real Downloads folder.
    nonisolated(unsafe) static var testFolder: URL?

    static var folder: URL {
        testFolder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Reach", isDirectory: true)
    }

    /// Making the folder early brings up the Downloads permission while someone is at the Mac to allow it.
    @discardableResult
    static func prepareFolder() -> Bool {
        (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
    }

    private var handle: FileHandle?
    private var current: (url: URL, expected: Int64, written: Int64)?
    private(set) var finished: [URL] = []

    func begin(_ header: FileHeader) throws {
        abandon()
        Self.prepareFolder()
        let url = Self.free(for: header.name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteNoPermission) }
        handle = try FileHandle(forWritingTo: url)
        current = (url, header.size, 0)
    }

    func append(_ data: Data) throws {
        guard let handle, let file = current else { throw CocoaError(.fileWriteUnknown) }
        guard file.written + Int64(data.count) <= file.expected else { throw CocoaError(.fileWriteUnknown) }
        try handle.write(contentsOf: data)
        current?.written += Int64(data.count)
    }

    func end() throws {
        guard let file = current else { return }
        try handle?.close()
        handle = nil
        current = nil
        guard file.written == file.expected else {
            try? FileManager.default.removeItem(at: file.url)
            throw CocoaError(.fileReadCorruptFile)
        }
        finished.append(file.url)
    }

    /// Drops a half-received file.
    func abandon() {
        try? handle?.close()
        handle = nil
        if let current { try? FileManager.default.removeItem(at: current.url) }
        current = nil
    }

    private static func free(for name: String) -> URL {
        // Only a plain file name: nothing the phone sends can climb out of the folder.
        var safe = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
        // Names can end up typed into a terminal, where a control character would mean something.
        safe.unicodeScalars.removeAll { $0.properties.generalCategory == .control }
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.isEmpty { safe = "File" }
        let base = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        var url = folder.appendingPathComponent(safe)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return url
    }

    /// Terminals take a path as text, which is how Claude Code and Codex pick up an image.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
    ]

    static func shellPaths(_ urls: [URL]) -> String {
        urls.map { url in
            url.path.map { character in
                character.isLetter || character.isNumber || "/._-~+@%,".contains(character) ? String(character) : "\\\(character)"
            }.joined()
        }.joined(separator: " ") + " "
    }
}
