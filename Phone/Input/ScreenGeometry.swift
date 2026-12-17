import CoreGraphics

/// Where the Mac's picture sits in its view, at any zoom.
struct ScreenGeometry: Equatable {
    var bounds = CGSize.zero
    /// The shape of the display, in any unit.
    var content = CGSize(width: 16, height: 10)
    var alignsTop = false
    private(set) var zoom: CGFloat = 1
    /// The part of the picture in the middle of the view, 0…1.
    private(set) var focus = CGPoint(x: 0.5, y: 0.5)

    static let most: CGFloat = 8
    var isZoomed: Bool { zoom > 1.01 }

    private var fitted: CGSize {
        guard content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / content.width, bounds.height / content.height)
        return CGSize(width: content.width * scale, height: content.height * scale)
    }

    var frame: CGRect {
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        func place(_ size: CGFloat, _ room: CGFloat, _ focus: CGFloat, spare: CGFloat = 0.5) -> CGFloat {
            // Smaller than the view: centred, or at the top. Larger: moved by the focus, never past its own edge.
            size <= room ? (room - size) * spare : min(0, max(room - size, room / 2 - focus * size))
        }
        return CGRect(x: place(size.width, bounds.width, focus.x), y: place(size.height, bounds.height, focus.y, spare: alignsTop ? 0 : 0.5),
                      width: size.width, height: size.height)
    }

    /// A point in the view as a place on the display, 0…1.
    func place(at point: CGPoint) -> CGPoint {
        let frame = frame
        guard frame.width > 0, frame.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1), y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    func point(at place: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + place.x * frame.width, y: frame.minY + place.y * frame.height)
    }

    /// Zooms while keeping what's under the fingers under the fingers.
    mutating func pinch(_ factor: CGFloat, at point: CGPoint) {
        let held = place(at: point)
        zoom = min(max(zoom * factor, 1), Self.most)
        let size = frame.size
        guard size.width > 0, size.height > 0 else { return }
        focus = CGPoint(x: (bounds.width / 2 - point.x) / size.width + held.x, y: (bounds.height / 2 - point.y) / size.height + held.y)
        settle()
    }

    mutating func setZoom(_ value: CGFloat) {
        zoom = min(max(value, 1), Self.most)
        settle()
    }

    mutating func pan(_ delta: CGVector) {
        let size = frame.size
        guard size.width > 0, size.height > 0 else { return }
        focus = CGPoint(x: focus.x - delta.dx / size.width, y: focus.y - delta.dy / size.height)
        settle()
    }

    /// Moves just enough to keep the pointer comfortably in view.
    mutating func follow(_ place: CGPoint) {
        guard isZoomed else { return }
        let point = point(at: place)
        let margin = CGSize(width: bounds.width * 0.18, height: bounds.height * 0.18)
        var shift = CGVector.zero
        if point.x < margin.width { shift.dx = margin.width - point.x }
        if point.x > bounds.width - margin.width { shift.dx = bounds.width - margin.width - point.x }
        if point.y < margin.height { shift.dy = margin.height - point.y }
        if point.y > bounds.height - margin.height { shift.dy = bounds.height - margin.height - point.y }
        if shift != .zero { pan(shift) }
    }

    mutating func fit() {
        zoom = 1
        focus = CGPoint(x: 0.5, y: 0.5)
    }

    /// Pulls the focus back to where the picture's edges let it be, so panning back responds at once.
    private mutating func settle() {
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        func limit(_ focus: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat {
            guard size > room else { return 0.5 }
            let edge = room / 2 / size
            return min(max(focus, edge), 1 - edge)
        }
        focus = CGPoint(x: limit(focus.x, size.width, bounds.width), y: limit(focus.y, size.height, bounds.height))
    }
}
