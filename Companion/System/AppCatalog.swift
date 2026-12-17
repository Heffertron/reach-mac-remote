import AppKit

/// The Mac's apps, their icons, and the keys worth having for each.
@MainActor
enum AppCatalog {
    private static var iconCache: [String: Data] = [:]

    static func icon(for url: URL?, id: String) -> Data? {
        if let cached = iconCache[id] { return cached }
        guard let url else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        let side = 64
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let png = bitmap.representation(using: .png, properties: [:])
        iconCache[id] = png
        return png
    }

    static func app(_ running: NSRunningApplication) -> MacApp? {
        guard let id = running.bundleIdentifier else { return nil }
        return MacApp(id: id, name: running.localizedName ?? id, icon: icon(for: running.bundleURL, id: id), running: true)
    }

    static func all() -> [MacApp] {
        var found: [String: MacApp] = [:]
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let app = app(running) { found[app.id] = app }
        }
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for item in items where item.hasSuffix(".app") {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(item)
                guard let id = Bundle(url: url)?.bundleIdentifier, found[id] == nil else { continue }
                let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                found[id] = MacApp(id: id, name: name, icon: icon(for: url, id: id), running: false)
            }
        }
        if let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder"), found["com.apple.finder"] == nil {
            found["com.apple.finder"] = MacApp(id: "com.apple.finder", name: "Finder",
                                               icon: icon(for: finder, id: "com.apple.finder"), running: true)
        }
        return found.values.sorted {
            $0.running != $1.running ? $0.running : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func open(_ id: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        return true
    }

    // MARK: App keys

    private typealias Key = (title: String, key: String, modifiers: Modifiers, symbol: String)

    private static let browser: [Key] = [
        ("Reload", "r", .command, "arrow.clockwise"), ("Back", "[", .command, "chevron.left"),
        ("Address", "l", .command, "link"), ("New Tab", "t", .command, "plus.square.on.square"),
        ("Close Tab", "w", .command, "xmark.square"), ("Reopen Tab", "t", [.command, .shift], "arrow.uturn.backward"),
        ("Find", "f", .command, "magnifyingglass"),
    ]
    private static let terminal: [Key] = [
        ("Interrupt", "c", .control, "stop.circle"), ("Clear", "k", .command, "eraser"),
        ("New Tab", "t", .command, "plus.square.on.square"), ("History", "r", .control, "clock.arrow.circlepath"),
        ("Find", "f", .command, "magnifyingglass"),
    ]
    private static let known: [String: [Key]] = [
        "com.apple.Safari": browser, "com.google.Chrome": browser, "company.thebrowser.Browser": browser,
        "org.mozilla.firefox": browser, "com.microsoft.edgemac": browser,
        "com.apple.Terminal": terminal, "com.googlecode.iterm2": terminal, "com.mitchellh.ghostty": terminal,
        "com.apple.dt.Xcode": [
            ("Run", "r", .command, "play.fill"), ("Stop", ".", .command, "stop.fill"), ("Build", "b", .command, "hammer"),
            ("Test", "u", .command, "checkmark.diamond"), ("Open Quickly", "o", [.command, .shift], "doc.text.magnifyingglass"),
            ("Clean", "k", [.command, .shift], "sparkles"), ("Navigator", "0", .command, "sidebar.left"),
        ],
        "com.microsoft.VSCode": [
            ("Commands", "p", [.command, .shift], "command"), ("Go to File", "p", .command, "doc.text.magnifyingglass"),
            ("Save", "s", .command, "square.and.arrow.down"), ("Terminal", "`", .control, "terminal"),
            ("Sidebar", "b", .command, "sidebar.left"), ("Find in Files", "f", [.command, .shift], "magnifyingglass"),
        ],
        "com.apple.finder": [
            ("New Window", "n", .command, "macwindow.badge.plus"), ("Get Info", "i", .command, "info.circle"),
            ("New Folder", "n", [.command, .shift], "folder.badge.plus"), ("Go to Folder", "g", [.command, .shift], "folder"),
            ("Downloads", "l", [.command, .option], "arrow.down.circle"),
        ],
        "com.apple.mail": [
            ("New Message", "n", .command, "square.and.pencil"), ("Reply", "r", .command, "arrowshape.turn.up.left"),
            ("Send", "d", [.command, .shift], "paperplane"), ("Check Mail", "n", [.command, .shift], "tray.and.arrow.down"),
        ],
        "com.apple.FinalCut": [
            ("Blade", "b", .command, "scissors"), ("Undo", "z", .command, "arrow.uturn.backward"),
            ("Import", "i", .command, "square.and.arrow.down"), ("Zoom to Fit", "z", .shift, "arrow.left.and.right"),
        ],
        "com.tinyspeck.slackmacgap": [
            ("Jump To", "k", .command, "magnifyingglass"), ("Threads", "t", [.command, .shift], "text.bubble"),
            ("Unreads", "a", [.command, .shift], "tray"), ("Back", "[", .command, "chevron.left"),
        ],
        "com.apple.iWork.Keynote": [
            ("Play", "p", [.command, .option], "play.fill"), ("New Slide", "n", [.command, .shift], "plus.rectangle"),
            ("Undo", "z", .command, "arrow.uturn.backward"),
        ],
    ]

    static func knownKeys(for id: String, layout: KeyboardLayout) -> [AppKey]? {
        known[id]?.compactMap { entry in
            guard let code = layout.code(typing: entry.key) else { return nil }
            return AppKey(title: entry.title, stroke: KeyStroke(code: code, modifiers: entry.modifiers, label: entry.key.uppercased()),
                          menuPath: nil, symbol: entry.symbol)
        }
    }

    /// For every other app: commands from its own menus that have a shortcut, skipping the ones every Mac app has.
    static func suggestedKeys(from commands: [MenuCommand]) -> [AppKey] {
        let everywhere = ["Quit", "Hide", "Show All", "Minimi", "Enter Full Screen", "Exit Full Screen", "Settings", "Preferences",
                          "Cut", "Copy", "Paste", "Select All", "Close", "Print", "Page Setup", "Emoji", "Dictation", "Zoom",
                          "Undo", "Redo", "Help", "Fill", "Center", "Cycle Through"]
        let useful = commands.filter { command in
            guard let stroke = command.stroke, command.path.count == 2, command.title.count < 24 else { return false }
            return stroke.modifiers.contains(.command) && !everywhere.contains { command.title.hasPrefix($0) }
        }
        // One modifier beats two: those are the commands the app's makers expect people to use most.
        let ranked = useful.enumerated().sorted {
            let left = $0.element.stroke!.modifiers.rawValue.nonzeroBitCount, right = $1.element.stroke!.modifiers.rawValue.nonzeroBitCount
            return (left, $0.offset) < (right, $1.offset)
        }
        return ranked.prefix(7).map { AppKey(title: $0.element.title, stroke: $0.element.stroke, menuPath: nil, symbol: nil) }
    }
}
