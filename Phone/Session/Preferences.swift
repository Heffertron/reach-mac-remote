import Foundation
import Observation

/// Everything the person can choose, saved as they choose it.
@MainActor
@Observable
final class Preferences {
    enum KeyboardStyle: String, Codable, CaseIterable, Identifiable {
        case mac, phone
        var id: String { rawValue }
    }

    enum MicPolicy: String, Codable, CaseIterable, Identifiable {
        case ask, always, off
        var id: String { rawValue }
        var title: String { self == .ask ? "Ask" : self == .always ? "Always" : "Off" }
    }

    /// The lids a folded iPhone Duo can wear. What they look like is in LidArt.
    enum LidStyle: String, Codable, CaseIterable, Identifiable {
        // Sold in December 2026.
        case silver, spaceBlack, midnight, starlight, skyBlue, blush, citrus, indigo
        // A few years back.
        case spaceGrey, gold, roseGold
        // Retro.
        case powerBookDuo, powerBookG3, powerBookG4, macBookWhite, macBookBlack
        case iBookTangerine, iBookBlueberry, iBookGraphite, iBookIndigo, iBookKeyLime
        var id: String { rawValue }
    }

    struct Values: Codable, Equatable {
        // Trackpad
        var trackingSpeed = 1.0
        var naturalScrolling = true
        var leftHanded = false
        var haptics = true
        // Screen
        var screenAsTrackpad = true
        var touchMode = false
        /// Off mirrors the Mac's own screen. On adds the Reach Display, an extra one only for this device.
        var usesExtraDisplay = false
        /// Mirroring: how much fits on the Mac's desktop, reshaped to fill this screen. None leaves the Mac's own resolution.
        var mirrorSize: VirtualSize?
        var virtualSize = VirtualSize.balanced
        var matchShape = true
        var onlyReachDisplay = false
        var quality = PictureQuality.automatic
        /// iPhone Duo, folded like a laptop: the outer screen looks like a Mac's lid.
        var macLid = true
        var macLidColour = LidStyle.silver
        /// A closed laptop can't be used, so a closed iPhone Duo is only a lid, unless this says otherwise.
        var usesReachClosed = false
        // Keyboard
        var keyboardStyle = KeyboardStyle.mac
        var autoKeyboard = true
        var autocorrect = true
        var physicalKeyboard = true
        var useMouse = false
        var showInputCheck = false
        // Sound and speech
        var micPolicy = MicPolicy.ask
        var dictationLanguage = ""
        var secondDictationLanguage = ""
        var shareClipboard = true
        // Privacy
        var appLock = false
        // Toolbar
        var toolbar: [ToolItem] = ToolItem.standard
        var appKeys: [String: [AppKey]] = [:]
    }

    var values: Values { didSet { if values != oldValue { save() } } }

    init() {
        let saved = UserDefaults.standard.data(forKey: "preferences").flatMap { Self.decode($0) }
        values = saved ?? Values()
        // Mac Apps moved to the front. A toolbar saved before that gets it once, and can still be changed after.
        if !UserDefaults.standard.bool(forKey: "macAppsFirst") {
            UserDefaults.standard.set(true, forKey: "macAppsFirst")
            if saved != nil {
                values.toolbar.removeAll { $0 == .tool(.openApp) }
                values.toolbar.insert(.tool(.openApp), at: 0)
                save()
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: "preferences") }
    }

    /// Lays saved choices over the defaults, so adding a setting later never resets the others.
    private static func decode(_ data: Data) -> Values? {
        guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONEncoder().encode(Values()),
              var merged = try? JSONSerialization.jsonObject(with: base) as? [String: Any] else { return nil }
        merged.merge(saved) { _, new in new }
        return (try? JSONSerialization.data(withJSONObject: merged)).flatMap { try? JSONDecoder().decode(Values.self, from: $0) }
    }
}

// MARK: - Toolbar

enum Tool: String, Codable, CaseIterable, Hashable {
    case display, controls, fullScreen, touchMode, sound
    case sleep, lock
    case escape, tab, enter, delete, left, down, up, right
    case undo, redo, cut, copy, paste, selectAll, pasteFromPhone
    case spotlight, missionControl, appWindows, showDesktop, spaceLeft, spaceRight
    case bringWindow, nextDisplay
    case findCommand, openApp, sendToMac
    case volumeDown, volumeUp, mute, playPause

    enum Group: String, CaseIterable, Identifiable {
        case reach = "Reach", keys = "Keys", editing = "Editing", mac = "Around Your Mac", windows = "Arrange Windows", media = "Sound and Media"
        var id: String { rawValue }
        var tools: [Tool] {
            switch self {
            case .reach: [.display, .controls, .fullScreen, .touchMode, .sound, .sendToMac, .sleep, .lock]
            case .keys: [.escape, .tab, .enter, .delete, .left, .down, .up, .right]
            case .editing: [.undo, .redo, .cut, .copy, .paste, .selectAll, .pasteFromPhone]
            case .mac: [.spotlight, .missionControl, .appWindows, .showDesktop, .spaceLeft, .spaceRight, .findCommand, .openApp]
            case .windows: [.bringWindow, .nextDisplay]
            case .media: [.volumeDown, .volumeUp, .mute, .playPause]
            }
        }
    }

    var title: String {
        switch self {
        case .display: "Display"
        case .controls: "Controls"
        case .fullScreen: "Full Screen"
        case .touchMode: "Touch Mode"
        case .sound: "Mac Sound"
        case .sleep: "Sleep"
        case .lock: "Lock"
        case .escape: "Escape"
        case .tab: "Tab"
        case .enter: "Return"
        case .delete: "Delete"
        case .left: "Left Arrow"
        case .down: "Down Arrow"
        case .up: "Up Arrow"
        case .right: "Right Arrow"
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .selectAll: "Select All"
        case .pasteFromPhone: "Paste from iPhone"
        case .spotlight: "Spotlight"
        case .missionControl: "All Mac Windows"
        case .appWindows: "App Windows"
        case .showDesktop: "Show Desktop"
        case .spaceLeft: "Desktop to the Left"
        case .spaceRight: "Desktop to the Right"
        case .bringWindow: "Bring Window Here"
        case .nextDisplay: "Window to Next Display"
        case .findCommand: "Find a Command"
        case .openApp: "Mac Apps"
        case .sendToMac: "Send to Mac"
        case .volumeDown: "Volume Down"
        case .volumeUp: "Volume Up"
        case .mute: "Mute"
        case .playPause: "Play or Pause"
        }
    }

    var symbol: String {
        switch self {
        case .display: "display"
        case .controls: "slider.horizontal.3"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .touchMode: "hand.point.up.left"
        case .sound: "speaker.wave.2"
        case .sleep: "moon.zzz"
        case .lock: "lock"
        case .escape: "escape"
        case .tab: "arrow.right.to.line"
        case .enter: "return"
        case .delete: "delete.left"
        case .left: "arrow.left"
        case .down: "arrow.down"
        case .up: "arrow.up"
        case .right: "arrow.right"
        case .undo: "arrow.uturn.backward"
        case .redo: "arrow.uturn.forward"
        case .cut: "scissors"
        case .copy: "doc.on.doc"
        case .paste: "doc.on.clipboard"
        case .selectAll: "selection.pin.in.out"
        case .pasteFromPhone: "iphone.and.arrow.forward"
        case .spotlight: "magnifyingglass"
        case .missionControl: "rectangle.3.group"
        case .appWindows: "macwindow.on.rectangle"
        case .showDesktop: "menubar.dock.rectangle"
        case .spaceLeft: "arrow.left.square"
        case .spaceRight: "arrow.right.square"
        case .bringWindow: "macwindow.badge.plus"
        case .nextDisplay: "rectangle.on.rectangle.angled"
        case .findCommand: "filemenu.and.selection"
        case .openApp: "square.grid.2x2"
        case .sendToMac: "paperclip"
        case .volumeDown: "speaker.minus"
        case .volumeUp: "speaker.plus"
        case .mute: "speaker.slash"
        case .playPause: "playpause"
        }
    }

    /// Letters by what they type, so ⌘Z is right on every layout.
    var shortcut: (key: String, modifiers: Modifiers)? {
        switch self {
        case .undo: ("z", .command)
        case .redo: ("z", [.command, .shift])
        case .cut: ("x", .command)
        case .copy: ("c", .command)
        case .paste: ("v", .command)
        case .selectAll: ("a", .command)
        default: nil
        }
    }

    /// Keys that repeat while held, sent as a press and a release.
    var key: UInt16? {
        switch self {
        case .escape: MacKey.escape
        case .tab: MacKey.tab
        case .enter: MacKey.returnKey
        case .delete: MacKey.delete
        case .left: MacKey.left
        case .down: MacKey.down
        case .up: MacKey.up
        case .right: MacKey.right
        default: nil
        }
    }

    var action: MacAction? {
        switch self {
        case .lock: .lock
        case .spotlight: .spotlight
        case .missionControl: .missionControl
        case .appWindows: .appWindows
        case .showDesktop: .showDesktop
        case .spaceLeft: .spaceLeft
        case .spaceRight: .spaceRight
        case .bringWindow: .bringWindowHere
        case .nextDisplay: .windowToNextDisplay
        case .volumeDown: .volumeDown
        case .volumeUp: .volumeUp
        case .mute: .mute
        case .playPause: .playPause
        default: nil
        }
    }
}

enum ToolItem: Codable, Hashable, Identifiable {
    case tool(Tool)
    case app(MacApp)
    case key(AppKey)

    var id: String {
        switch self {
        case .tool(let tool): "tool.\(tool.rawValue)"
        case .app(let app): "app.\(app.id)"
        case .key(let key): "key.\(key.id)"
        }
    }

    var title: String {
        switch self {
        case .tool(let tool): tool.title
        case .app(let app): app.name
        case .key(let key): key.title
        }
    }

    static let standard: [ToolItem] = [
        .openApp, .display, .controls, .sleep, .escape, .tab, .left, .down, .up, .right, .spotlight, .missionControl,
        .sendToMac, .pasteFromPhone, .copy, .undo, .findCommand, .sound, .bringWindow, .fullScreen,
    ].map { (tool: Tool) in .tool(tool) }
}
