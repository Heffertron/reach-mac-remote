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

    var shownPanel: ControlPanel { isFullScreen ? .none : panel }
    var isKeyboardUp: Bool { panel != .trackpad }

    func setDrag(held: Bool, locked: Bool) {
        isDragging = held
        isDragLocked = locked
    }

    /// Only for a tap on a keyboard button. Nothing that happens on the Mac may put the trackpad away.
    func showKeyboard(_ style: Preferences.KeyboardStyle) {
        panel = style == .mac ? .macKeyboard : .phoneKeyboard
    }

    func showTrackpad() {
        panel = .trackpad
    }

    func toggleKeyboard(_ style: Preferences.KeyboardStyle) { isKeyboardUp ? showTrackpad() : showKeyboard(style) }
}
