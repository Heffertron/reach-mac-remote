import CoreGraphics

/// What sits under the Mac's picture.
enum ControlPanel: String, Equatable {
    case trackpad, macKeyboard, phoneKeyboard, none
}

/// Room taken at each edge by the status bar, a camera or the Home indicator.
struct Edges: Equatable {
    var top: CGFloat = 0
    var left: CGFloat = 0
    var bottom: CGFloat = 0
    var right: CGFloat = 0
}

/// Where the picture and the controls go in the whole window, from the space there is. It never asks what
/// device this is: a narrow phone, a wide iPad, an unfolded iPhone Duo and one folded like a laptop are all
/// just sizes, plus a fold if there's one to avoid.
struct WorkspaceLayout: Equatable {
    var picture: CGRect
    /// Toolbar and panel together, out to the window's edges. Empty in full screen.
    var controls = CGRect.zero
    /// How far in from the edges of `controls` its buttons start.
    var controlsInsets = Edges()
    /// The controls fill a side column rather than the bottom.
    var isBeside = false
    /// The picture is on one half of a folded screen and the controls on the other.
    var isFolded = false

    static let toolbarHeight: CGFloat = 52

    /// - Parameters:
    ///   - size: the whole window.
    ///   - fold: in the window's coordinates.
    ///   - phoneKeyboard: how much of the window iOS's keyboard covers, from the bottom.
    ///   - toEdges: the display has no camera cut into it, so the picture can use all of it.
    init(size: CGSize, insets: Edges = Edges(), fold: CGRect? = nil, panel: ControlPanel, phoneKeyboard: CGFloat = 0,
         leftHanded: Bool = false, toEdges: Bool = false) {
        let safe = CGRect(x: insets.left, y: insets.top, width: max(0, size.width - insets.left - insets.right),
                          height: max(0, size.height - insets.top - insets.bottom))
        let area = toEdges ? CGRect(origin: .zero, size: size) : safe
        picture = area
        guard panel != .none, safe.width > 0, safe.height > 0 else { return }

        /// Controls along the bottom from `top` down, and the picture above `pictureBottom`.
        func stack(_ top: CGFloat, pictureBottom: CGFloat? = nil) {
            controls = CGRect(x: 0, y: top, width: size.width, height: size.height - top)
            controlsInsets = Edges(left: insets.left, bottom: insets.bottom, right: insets.right)
            picture = CGRect(x: area.minX, y: area.minY, width: area.width, height: (pictureBottom ?? top) - area.minY)
        }

        if panel == .phoneKeyboard {
            stack(max(size.height - max(phoneKeyboard, insets.bottom) - Self.toolbarHeight, safe.minY + safe.height * 0.2))
            return
        }

        // Half-folded like a laptop: the Mac on the upright half, the controls on the flat half.
        if let fold, fold.width > fold.height, fold.minY > size.height * 0.25, fold.maxY < size.height * 0.75 {
            stack(fold.maxY, pictureBottom: fold.minY)
            isFolded = true
            return
        }

        if safe.width > safe.height, safe.height < 520, panel == .trackpad {
            // Short and wide: a trackpad under the thumb, and the picture keeps its full height.
            let width = min(max(safe.width * 0.34, 250), 360)
            if leftHanded {
                controls = CGRect(x: 0, y: 0, width: safe.minX + width, height: size.height)
                picture = CGRect(x: controls.maxX, y: area.minY, width: area.maxX - controls.maxX, height: area.height)
                controlsInsets = Edges(top: insets.top, left: insets.left, bottom: insets.bottom)
            } else {
                controls = CGRect(x: safe.maxX - width, y: 0, width: size.width - safe.maxX + width, height: size.height)
                picture = CGRect(x: area.minX, y: area.minY, width: controls.minX - area.minX, height: area.height)
                controlsInsets = Edges(top: insets.top, bottom: insets.bottom, right: insets.right)
            }
            isBeside = true
            return
        }

        let height: CGFloat = if safe.height < 520 {
            max(safe.height * 0.58, 190)
        } else if safe.width > safe.height {
            // A wide trackpad works at half the height a keyboard needs, and the picture can use the rest.
            panel == .trackpad ? min(max(safe.height * 0.31, 200), 320) : min(max(safe.height * 0.38, 290), 400)
        } else {
            min(max(safe.height * 0.43, 290), 430)
        }
        stack(safe.maxY - height)
    }
}
