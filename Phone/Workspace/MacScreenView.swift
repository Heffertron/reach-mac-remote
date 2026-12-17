import GameController
import SwiftUI
import UIKit

/// The Mac's live picture, with its pointer drawn on top, and everything a finger, pencil, mouse or
/// keyboard can do to it.
final class MacScreenUIView: TouchView {
    enum Mode: Equatable { case touchPicture, wholeScreenTrackpad, touchMode }

    private let session: MacSession
    private let actions: TrackpadActions
    private let pencil = TouchReader()
    private let picture = UIView()
    private let pointerView = UIImageView()
    private var geometry = ScreenGeometry()
    private var cursor: CursorImage?
    private var hardwareKeys: Set<UInt16> = []
    private var mouse: MouseReader?
    private let tick = UIImpactFeedbackGenerator(style: .light)

    var mode: Mode = .touchPicture { didSet { if mode != oldValue { reader.letGo(); applyMode() } } }
    var takesKeys = false { didSet { if takesKeys != oldValue { updateFocus() } } }
    var usesMouse = false { didSet { if usesMouse != oldValue { updateMouse() } } }
    /// Any room left over goes below the picture, rather than half above it.
    var alignsTop = false { didSet { if alignsTop != oldValue { geometry.alignsTop = alignsTop; place() } } }
    /// Reports the zoom, for the zoom bar.
    var onZoom: ((CGFloat) -> Void)?
    var onHold: ((Bool, Bool) -> Void)?

    init(session: MacSession) {
        self.session = session
        actions = TrackpadActions(session: session)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        picture.isUserInteractionEnabled = false
        picture.layer.addSublayer(session.renderer.layer)
        addSubview(picture)
        pointerView.isUserInteractionEnabled = false
        pointerView.layer.magnificationFilter = .trilinear
        addSubview(pointerView)
        pencil.style = .direct
        pencil.onEvent = { [weak self] in self?.handlePicture($0) }
        pencil.scheduleHold = { _ in }
        actions.onDrag = { [weak self] held, locked in self?.onHold?(held, locked) }
        session.onPointer = { [weak self] follow in self?.pointerMoved(follow) }
        session.onCursor = { [weak self] in self?.updateCursor() }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        addGestureRecognizer(hover)
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        addGestureRecognizer(wheel)
        addInteraction(UIPointerInteraction(delegate: self))
        updateCursor()
        applyMode()
        isAccessibilityElement = true
        accessibilityLabel = "Mac screen"
        accessibilityTraits = [.image, .allowsDirectInteraction]
    }

    private func applyMode() {
        reader.style = switch mode {
        case .touchPicture: .picture(zoomed: geometry.isZoomed)
        case .wholeScreenTrackpad: .trackpad
        case .touchMode: .direct
        }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        geometry.bounds = bounds.size
        place()
    }

    func setContent(_ size: CGSize) {
        guard size.width > 0, size.height > 0, geometry.content != size else { return }
        geometry.content = size
        geometry.fit()
        zoomChanged()
    }

    func setZoom(_ zoom: CGFloat) {
        guard abs(geometry.zoom - zoom) > 0.005 else { return }
        geometry.setZoom(zoom)
        zoomChanged()
    }

    private func zoomChanged() {
        place()
        if mode == .touchPicture { applyMode() }
        onZoom?(geometry.zoom)
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = geometry.frame
        session.renderer.layer.frame = picture.bounds
        CATransaction.commit()
        placePointer()
    }

    // MARK: Pointer

    private func pointerMoved(_ follow: Bool) {
        // Only trackpad moves pull the picture along. After a tap it has to stay still, or the second
        // half of a double-tap would land somewhere else.
        if follow, geometry.isZoomed {
            let before = geometry.frame
            geometry.follow(session.pointer.position)
            if geometry.frame != before { place(); return }
        }
        placePointer()
    }

    private func updateCursor() {
        cursor = session.cursor
        pointerView.image = cursor.flatMap { UIImage(data: $0.png) }
        placePointer()
    }

    private func placePointer() {
        guard let cursor, session.pointer.isInside else { pointerView.isHidden = true; return }
        pointerView.isHidden = false
        // At its real size next to the picture, but never too small to find on a phone.
        let scale = max(geometry.frame.width / max(session.pointer.display.width, 1), 0.62)
        let point = geometry.point(at: session.pointer.position)
        pointerView.frame = CGRect(x: point.x - cursor.hotX * scale, y: point.y - cursor.hotY * scale,
                                   width: cursor.width * scale, height: cursor.height * scale)
    }

    // MARK: Touches

    override func accepts(_ touch: UITouch) -> Bool {
        if touch.type == .pencil || touch.type == .indirectPointer { return false }
        // AssistiveTouch turns mouse clicks into touches. The mouse has already sent them itself.
        return !(mouse?.isBusy ?? false)
    }

    private func direct(_ touches: Set<UITouch>, _ event: UIEvent?, _ phase: UITouch.Phase) {
        for touch in touches where touch.type == .pencil || touch.type == .indirectPointer {
            if touch.type == .indirectPointer {
                guard mouse == nil else { continue }
                let button: MouseButton = event?.buttonMask.contains(.secondary) == true || rightDown ? .right : .left
                switch phase {
                case .began:
                    rightDown = button == .right
                    session.movePointer(to: geometry.place(at: touch.location(in: self)))
                    session.hold(button, down: true)
                case .moved:
                    session.movePointer(to: geometry.place(at: touch.location(in: self)))
                default:
                    session.hold(button, down: false)
                    rightDown = false
                }
                continue
            }
            let finger = TouchReader.Finger(id: ObjectIdentifier(touch).hashValue, place: touch.preciseLocation(in: self))
            switch phase {
            case .began: pencil.down([finger], at: touch.timestamp)
            case .moved:
                if touch.maximumPossibleForce > 0 { session.send(.pressure(Double(touch.force / touch.maximumPossibleForce))) }
                pencil.moved([finger], at: touch.timestamp)
            default: pencil.up([finger.id], at: touch.timestamp, cancelled: phase == .cancelled)
            }
        }
    }
    private var rightDown = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesBegan(touches, with: event); direct(touches, event, .began) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesMoved(touches, with: event); direct(touches, event, .moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesEnded(touches, with: event); direct(touches, event, .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); direct(touches, event, .cancelled) }

    override func handle(_ event: TouchReader.Event) {
        switch event {
        case .pinch(let factor, let point):
            geometry.pinch(factor, at: point)
            if geometry.zoom < 1.03, factor < 1 { geometry.fit() }
            zoomChanged()
        case .pan(let delta):
            geometry.pan(delta)
            place()
        default:
            mode == .wholeScreenTrackpad ? actions.handle(event) : handlePicture(event)
        }
    }

    private func handlePicture(_ event: TouchReader.Event) {
        switch event {
        case .tap(let fingers, let point):
            guard fingers < 3 else { return session.perform(.spotlight) }
            session.movePointer(to: geometry.place(at: point))
            session.click(fingers == 2 ? .right : .left)
            if session.preferences.values.haptics { tick.impactOccurred() }
        case .dragBegan(let point):
            if let point { session.movePointer(to: geometry.place(at: point)) }
            session.hold(.left, down: true)
            if session.preferences.values.haptics { tick.impactOccurred() }
            onHold?(true, false)
        case .dragMoved(_, let point, _):
            session.movePointer(to: geometry.place(at: point))
        case .dragEnded:
            session.hold(.left, down: false)
            onHold?(false, false)
        case .scroll(let delta, let phase):
            if phase == .began { scrollStarted = false }
            if !scrollStarted {
                // The Mac scrolls whatever is under its pointer, so put the pointer where the finger is.
                scrollStarted = true
                if let touch = lastTouch { session.movePointer(to: geometry.place(at: touch)) }
            }
            actions.scroll(delta, phase)
        case .swipe, .touchDown:
            actions.handle(event)
        case .move, .dragLocked, .pinch, .pan, .allUp:
            break
        }
    }
    private var scrollStarted = false
    private var lastTouch: CGPoint?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        lastTouch = point
        return super.hitTest(point, with: event)
    }

    // MARK: Mouse

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        guard mouse == nil, hover.state == .changed || hover.state == .began else { return }
        session.movePointer(to: geometry.place(at: hover.location(in: self)))
    }

    @objc private func scrolled(_ pan: UIPanGestureRecognizer) {
        guard mouse == nil else { return }
        let delta = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        switch pan.state {
        case .began: session.send(.scroll(dx: delta.x, dy: delta.y, phase: .began))
        case .changed: session.send(.scroll(dx: delta.x, dy: delta.y, phase: .changed))
        case .ended: session.send(.scroll(dx: pan.velocity(in: self).x, dy: pan.velocity(in: self).y, phase: .ended))
        default: break
        }
    }

    private func updateMouse() {
        mouse = usesMouse ? MouseReader(session: session) : nil
    }

    // MARK: Keyboard attached to this device

    override var canBecomeFirstResponder: Bool { true }

    func updateFocus() {
        guard window != nil else { return }
        if takesKeys { becomeFirstResponder() } else { releaseKeys(); _ = resignFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateFocus()
    }

    override func resignFirstResponder() -> Bool {
        releaseKeys()
        return super.resignFirstResponder()
    }

    private func releaseKeys() {
        guard !hardwareKeys.isEmpty else { return }
        hardwareKeys.removeAll()
        session.send(.releaseAll)
    }

    private func keys(_ presses: Set<UIPress>, down: Bool) -> Bool {
        guard takesKeys else { return false }
        var used = false
        for press in presses {
            guard let key = press.key, let code = MacKey.fromUSB[key.keyCode.rawValue] else { continue }
            used = true
            if code == MacKey.capsLock { continue }
            if down { hardwareKeys.insert(code) } else { hardwareKeys.remove(code) }
            let caps: Modifiers = key.modifierFlags.contains(.alphaShift) ? .capsLock : []
            session.send(.key(code: code, down: down, modifiers: caps))
            session.noteInput("\(session.layout.label(for: code)) \(down ? "down" : "up")")
        }
        return used
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !keys(presses, down: true) { super.pressesBegan(presses, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !keys(presses, down: false) { super.pressesEnded(presses, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !keys(presses, down: false) { super.pressesCancelled(presses, with: event) }
    }
}

extension MacScreenUIView: UIPointerInteractionDelegate {
    /// The Mac's own pointer is on screen already.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        session.isConnected ? .hidden() : nil
    }
}

/// Raw movement from a connected mouse. On an iPhone, iOS only offers one with AssistiveTouch on.
@MainActor
final class MouseReader {
    private let session: MacSession
    private var observers: [NSObjectProtocol] = []
    private var pressed = 0
    private var lastPress = 0.0

    /// Around the time of a click, when AssistiveTouch sends the same click as a touch.
    var isBusy: Bool { GCMouse.current != nil && (pressed > 0 || CACurrentMediaTime() - lastPress < 0.25) }

    init(session: MacSession) {
        self.session = session
        GCMouse.mice().forEach(attach)
        observers.append(NotificationCenter.default.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { (note.object as? GCMouse).map { self?.attach($0) } }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        for mouse in GCMouse.mice() {
            mouse.mouseInput?.mouseMovedHandler = nil
            mouse.mouseInput?.leftButton.pressedChangedHandler = nil
            mouse.mouseInput?.rightButton?.pressedChangedHandler = nil
            mouse.mouseInput?.middleButton?.pressedChangedHandler = nil
            mouse.mouseInput?.scroll.valueChangedHandler = nil
        }
    }

    private func attach(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        mouse.handlerQueue = .main
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.session.isConnected else { return }
                let session = self.session
                let speed = session.preferences.values.trackingSpeed
                session.movePointer(dx: Double(dx) * speed, dy: -Double(dy) * speed)
            }
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, down in MainActor.assumeIsolated { self?.press(.left, down) } }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, down in MainActor.assumeIsolated { self?.press(.right, down) } }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, down in MainActor.assumeIsolated { self?.press(.middle, down) } }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.session.isConnected else { return }
                let session = self.session
                let way: Double = session.preferences.values.naturalScrolling ? 1 : -1
                session.send(.scroll(dx: Double(x) * 10 * way, dy: Double(y) * 10 * way, phase: .changed))
            }
        }
    }

    private func press(_ button: MouseButton, _ down: Bool) {
        pressed = max(0, pressed + (down ? 1 : -1))
        lastPress = CACurrentMediaTime()
        guard session.isConnected else { return }
        session.hold(button, down: down)
    }
}

struct MacScreen: UIViewRepresentable {
    let session: MacSession
    let workspace: WorkspaceModel
    var mode: MacScreenUIView.Mode
    var takesKeys: Bool
    var usesMouse: Bool
    var alignsTop: Bool

    func makeUIView(context: Context) -> MacScreenUIView {
        let view = MacScreenUIView(session: session)
        view.onZoom = { [weak workspace] value in
            // Pinches arrive in the middle of layout sometimes, which SwiftUI doesn't allow changes in.
            DispatchQueue.main.async { workspace?.zoom = value }
        }
        view.onHold = { [weak workspace] held, locked in workspace?.setDrag(held: held, locked: locked) }
        workspace.screen = view
        return view
    }

    func updateUIView(_ view: MacScreenUIView, context: Context) {
        view.mode = mode
        view.takesKeys = takesKeys
        view.usesMouse = usesMouse
        view.alignsTop = alignsTop
        if let size = session.videoSize { view.setContent(size) }
    }
}
