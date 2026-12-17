import SwiftUI

/// What the screen is showing, apart from the Mac itself. It lives above the layout, so folding,
/// turning or resizing never loses any of it.
@MainActor
@Observable
final class WorkspaceModel {
    enum Sheet: String, Identifiable {
        case settings, display, controls, commands, apps, appKeys, toolbar, history, password, pair
        var id: String { rawValue }
    }

    enum Picking { case camera, photos, videos, screenshots, files }

    var sheet: Sheet?
    var picking: Picking?
    private(set) var panel = ControlPanel.trackpad
    var isFullScreen = false
    var zoom: CGFloat = 1
    private(set) var isDragging = false
    private(set) var isDragLocked = false
    var confirmsSleep = false
    var unlockWhenConnected = false
    @ObservationIgnored weak var screen: MacScreenUIView?
    /// The keyboard came up by itself, so it can go away by itself.
    @ObservationIgnored private var openedByMac = false

    var shownPanel: ControlPanel { isFullScreen ? .none : panel }
    var isKeyboardUp: Bool { panel != .trackpad }

    func setDrag(held: Bool, locked: Bool) {
        isDragging = held
        isDragLocked = locked
    }

    func showKeyboard(_ style: Preferences.KeyboardStyle) {
        openedByMac = false
        panel = style == .mac ? .macKeyboard : .phoneKeyboard
    }

    func showTrackpad() {
        openedByMac = false
        panel = .trackpad
    }

    func toggleKeyboard(_ style: Preferences.KeyboardStyle) { isKeyboardUp ? showTrackpad() : showKeyboard(style) }

    /// A text field was clicked on the Mac, or something that isn't one.
    func macIsTyping(_ typing: Bool, style: Preferences.KeyboardStyle) {
        if typing, panel == .trackpad, !isFullScreen {
            showKeyboard(style)
            openedByMac = true
        } else if !typing, openedByMac {
            showTrackpad()
        }
    }
}
