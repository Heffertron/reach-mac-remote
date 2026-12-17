import SwiftUI
import UIKit

/// A view that feeds its touches to a `TouchReader`.
class TouchView: UIView {
    let reader = TouchReader()
    private var hold: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        reader.onEvent = { [weak self] in self?.handle($0) }
        reader.scheduleHold = { [weak self] delay in
            self?.hold?.cancel()
            self?.hold = nil
            guard let self, let delay else { return }
            let work = DispatchWorkItem { [weak self] in self?.reader.holdElapsed() }
            hold = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func handle(_ event: TouchReader.Event) {}
    /// Return false to keep a touch away from the reader.
    func accepts(_ touch: UITouch) -> Bool { true }

    private func fingers(_ touches: Set<UITouch>) -> [TouchReader.Finger] {
        touches.filter(accepts).map { .init(id: ObjectIdentifier($0).hashValue, place: $0.location(in: self)) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let fingers = fingers(touches)
        if !fingers.isEmpty { reader.down(fingers, at: touches.first!.timestamp) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let fingers = fingers(touches)
        if !fingers.isEmpty { reader.moved(fingers, at: touches.first!.timestamp) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        reader.up(touches.map { ObjectIdentifier($0).hashValue }, at: touches.first!.timestamp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        reader.up(touches.map { ObjectIdentifier($0).hashValue }, at: touches.first!.timestamp, cancelled: true)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { reader.letGo() }
    }
}

/// Sends trackpad gestures to the Mac. The pad uses it, and so does the whole screen when it's the trackpad.
@MainActor
final class TrackpadActions {
    let session: MacSession
    private let press = UIImpactFeedbackGenerator(style: .medium)
    private let tick = UIImpactFeedbackGenerator(style: .light)
    var onDrag: ((_ held: Bool, _ locked: Bool) -> Void)?

    init(session: MacSession) { self.session = session }

    private var preferences: Preferences.Values { session.preferences.values }
    private func feel(_ generator: UIImpactFeedbackGenerator) { if preferences.haptics { generator.impactOccurred() } }

    func handle(_ event: TouchReader.Event) {
        switch event {
        case .move(let delta, let speed):
            let moved = PointerSpeed.apply(delta, speed: speed, setting: preferences.trackingSpeed)
            session.movePointer(dx: moved.dx, dy: moved.dy)
        case .dragMoved(let delta, _, let speed):
            let moved = PointerSpeed.apply(delta, speed: speed, setting: preferences.trackingSpeed)
            session.movePointer(dx: moved.dx, dy: moved.dy)
        case .tap(let fingers, _):
            switch fingers {
            case 1: session.click()
            case 2: session.click(.right)
            default: session.perform(.spotlight)
            }
            feel(tick)
        case .dragBegan:
            session.hold(.left, down: true)
            feel(press)
            onDrag?(true, false)
        case .dragLocked:
            onDrag?(true, true)
        case .dragEnded:
            session.hold(.left, down: false)
            feel(tick)
            onDrag?(false, false)
        case .scroll(let delta, let phase):
            scroll(delta, phase)
        case .swipe(let direction):
            // Pushing the desktops left shows the one on the right, like on a Mac.
            let action: MacAction = switch direction {
            case .up: .missionControl
            case .down: .appWindows
            case .left: .spaceRight
            case .right: .spaceLeft
            }
            session.perform(action)
            feel(press)
        case .touchDown:
            session.send(.scroll(dx: 0, dy: 0, phase: .cancelled))
        case .pinch, .pan, .allUp:
            break
        }
    }

    func scroll(_ delta: CGVector, _ phase: ScrollPhase) {
        let way: CGFloat = preferences.naturalScrolling ? 1 : -1
        // A little more than finger distance, since the Mac's screen is bigger than the phone's.
        let gain = way * (phase == .ended ? 1.35 : 1.5)
        session.send(.scroll(dx: delta.dx * gain, dy: delta.dy * gain, phase: phase))
    }
}

// MARK: - Trackpad

final class TrackpadUIView: TouchView {
    private let actions: TrackpadActions
    private let outline = CAShapeLayer()
    private var dots: [ObjectIdentifier: CALayer] = [:]
    private(set) var isHeld = false
    var onHold: ((Bool, Bool) -> Void)?

    init(session: MacSession) {
        actions = TrackpadActions(session: session)
        super.init(frame: .zero)
        layer.addSublayer(outline)
        outline.fillColor = nil
        outline.strokeColor = UIColor.tintColor.cgColor
        outline.lineWidth = 2
        outline.opacity = 0
        isAccessibilityElement = true
        accessibilityLabel = "Trackpad"
        accessibilityHint = "Slide one finger to move the Mac’s pointer. Tap to click. Use two fingers to scroll or right-click."
        accessibilityTraits = .allowsDirectInteraction
        actions.onDrag = { [weak self] held, locked in
            guard let self else { return }
            isHeld = held
            outline.strokeColor = tintColor.cgColor
            outline.opacity = held ? 1 : 0
            onHold?(held, locked)
        }
    }

    override func handle(_ event: TouchReader.Event) { actions.handle(event) }

    override func layoutSubviews() {
        super.layoutSubviews()
        outline.frame = bounds
        outline.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 22).cgPath
    }

    // A soft circle under each finger, so it's clear the pad noticed it.
    private func draw(_ touches: Set<UITouch>, gone: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if gone { dots.removeValue(forKey: id)?.removeFromSuperlayer(); continue }
            let dot = dots[id] ?? {
                let dot = CALayer()
                dot.bounds = CGRect(x: 0, y: 0, width: 46, height: 46)
                dot.cornerRadius = 23
                layer.addSublayer(dot)
                dots[id] = dot
                return dot
            }()
            dot.backgroundColor = (isHeld ? tintColor : UIColor.white).withAlphaComponent(isHeld ? 0.35 : 0.1).cgColor
            dot.position = touch.location(in: self)
        }
        CATransaction.commit()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesBegan(touches, with: event); draw(touches) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesMoved(touches, with: event); draw(touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesEnded(touches, with: event); draw(touches, gone: true) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); draw(touches, gone: true) }
}

struct TrackpadSurface: UIViewRepresentable {
    let session: MacSession
    var onHold: (Bool, Bool) -> Void

    func makeUIView(context: Context) -> TrackpadUIView {
        let view = TrackpadUIView(session: session)
        view.onHold = onHold
        return view
    }
    func updateUIView(_ view: TrackpadUIView, context: Context) { view.onHold = onHold }
}
