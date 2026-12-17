import CoreGraphics
import Foundation

/// Turns raw fingers into what they mean. It has no UIKit in it, so the same code can be tested from
/// the command line, finger by finger.
final class TouchReader {
    enum Style {
        /// Fingers move the pointer from wherever it is, like a Mac trackpad.
        case trackpad
        /// Taps land where they touch and one finger scrolls, like a web page.
        case picture(zoomed: Bool)
        /// One finger holds the mouse button down from the start, like touching a Mac app directly.
        case direct
    }

    enum Swipe { case up, down, left, right }

    enum Event: Equatable {
        case move(CGVector, speed: Double)
        case tap(fingers: Int, at: CGPoint)
        /// The button went down. `at` is nil when it's wherever the pointer already is.
        case dragBegan(at: CGPoint?)
        case dragMoved(CGVector, to: CGPoint, speed: Double)
        case dragEnded
        /// The drag stays held after the fingers lift. A tap lets go.
        case dragLocked
        case scroll(CGVector, ScrollPhase)
        case pinch(CGFloat, at: CGPoint)
        case pan(CGVector)
        case swipe(Swipe)
        case touchDown
        case allUp
    }

    struct Finger { var id: Int; var place: CGPoint }

    var style: Style = .trackpad
    var onEvent: ((Event) -> Void)?
    /// Asks for a call to `holdElapsed` after this many seconds. Passing nil cancels it.
    var scheduleHold: ((Double?) -> Void)?
    private(set) var isDragging = false

    private enum Gesture { case idle, undecided, moving, scrolling, pinching, panning, swiped, dragging, ignored }
    private var gesture = Gesture.idle
    private var fingers: [Int: CGPoint] = [:]
    private var starts: [Int: CGPoint] = [:]
    private var began = 0.0
    private var most = 0
    private var travel: CGFloat = 0
    private var lastTime = 0.0
    private var center = CGPoint.zero
    private var spread: CGFloat = 0
    private var startCenter = CGPoint.zero
    private var startSpread: CGFloat = 0
    private var velocity = CGVector.zero
    /// True until the touch that started a locked drag has lifted, so lifting it doesn't also drop it.
    private var startedThisDrag = false

    private let slop: CGFloat = 4
    private let holdSlop: CGFloat = 7
    private let tapTime = 0.28

    // MARK: Fingers

    func down(_ new: [Finger], at time: Double) {
        let fresh = fingers.isEmpty
        for finger in new { fingers[finger.id] = finger.place; starts[finger.id] = finger.place }
        if fresh {
            began = time
            most = 0
            travel = 0
            velocity = .zero
            onEvent?(.touchDown)
            gesture = isDragging ? .dragging : .undecided
            startedThisDrag = false
            if !isDragging { scheduleHold?(isDirect ? 0.5 : 0.42) }
        }
        most = max(most, fingers.count)
        remeasure(starting: true)
        lastTime = time
        guard fingers.count > 1, !isDragging else { return }
        scheduleHold?(nil)
        // A second finger after the first has already moved means scrolling from here on.
        if case .moving = gesture { gesture = .undecided }
        if case .panning = gesture { gesture = .undecided }
    }

    func moved(_ changed: [Finger], at time: Double) {
        guard !fingers.isEmpty else { return }
        let elapsed = max(time - lastTime, 0.001)
        lastTime = time
        var sum = CGVector.zero
        for finger in changed {
            guard let old = fingers[finger.id] else { continue }
            sum.dx += finger.place.x - old.x
            sum.dy += finger.place.y - old.y
            fingers[finger.id] = finger.place
        }
        let distance = hypot(sum.dx, sum.dy)
        travel += distance
        let oldCenter = center, oldSpread = spread
        remeasure(starting: false)
        let shift = CGVector(dx: center.x - oldCenter.x, dy: center.y - oldCenter.y)
        let speed = Double(distance) / elapsed

        switch gesture {
        case .idle, .ignored, .swiped:
            break
        case .dragging:
            // Any finger can push while the others rest.
            if travel > 2 || distance > 0 { onEvent?(.dragMoved(sum, to: center, speed: speed)) }
        case .undecided:
            decide(sum: sum, speed: speed)
        case .moving:
            onEvent?(.move(sum, speed: speed))
        case .panning:
            onEvent?(.pan(shift))
        case .scrolling:
            let blend = min(1, elapsed * 18)
            velocity.dx += (shift.dx / elapsed - velocity.dx) * blend
            velocity.dy += (shift.dy / elapsed - velocity.dy) * blend
            onEvent?(.scroll(shift, .changed))
        case .pinching:
            if oldSpread > 1, spread > 1 { onEvent?(.pinch(spread / oldSpread, at: center)) }
            if shift != .zero { onEvent?(.pan(shift)) }
        }
    }

    func up(_ ids: [Int], at time: Double, cancelled: Bool = false) {
        let ids = ids.filter { fingers[$0] != nil }
        guard !ids.isEmpty else { return }
        let last = center
        for id in ids { fingers[id] = nil; starts[id] = nil }
        guard fingers.isEmpty else {
            // Fewer fingers means a new middle point, which isn't movement.
            remeasure(starting: false)
            if case .moving = gesture { gesture = .ignored }
            if case .pinching = gesture { gesture = .ignored }
            return
        }
        scheduleHold?(nil)
        let quick = time - began < tapTime + (most > 1 ? 0.12 : 0)
        switch gesture {
        case .undecided where quick && !cancelled && travel < 14 * CGFloat(max(1, most)):
            onEvent?(.tap(fingers: most, at: last))
        case .scrolling:
            // Fingers that stopped before lifting leave no speed behind.
            let still = time - lastTime > 0.07
            onEvent?(.scroll(still || cancelled ? .zero : velocity, cancelled ? .cancelled : .ended))
        case .dragging:
            finishDrag(quick: quick, cancelled: cancelled)
        default:
            break
        }
        gesture = .idle
        onEvent?(.allUp)
    }

    private func finishDrag(quick: Bool, cancelled: Bool) {
        guard isDragging else { return }
        if case .trackpad = style, !cancelled {
            if startedThisDrag {
                // Lifting a finger that was only resting leaves the drag held. One that moved it too.
                onEvent?(.dragLocked)
            } else if quick, travel < 8 {
                letGo()
            }
        } else {
            letGo()
        }
    }

    /// Drops whatever is held. Called on a tap, when the view goes away, and when the app does.
    func letGo() {
        guard isDragging else { return }
        isDragging = false
        onEvent?(.dragEnded)
    }

    func holdElapsed() {
        guard case .undecided = gesture, fingers.count == 1, travel < holdSlop, let place = fingers.values.first else { return }
        startDrag(at: isTrackpad ? nil : place)
    }

    // MARK: Deciding

    private var isTrackpad: Bool { if case .trackpad = style { true } else { false } }
    private var isDirect: Bool { if case .direct = style { true } else { false } }

    private func startDrag(at place: CGPoint?) {
        isDragging = true
        startedThisDrag = true
        gesture = .dragging
        scheduleHold?(nil)
        onEvent?(.dragBegan(at: place))
    }

    private func decide(sum: CGVector, speed: Double) {
        let gone = CGVector(dx: center.x - startCenter.x, dy: center.y - startCenter.y)
        let far = hypot(gone.dx, gone.dy)
        switch fingers.count {
        case 1 where most == 1:
            guard far > slop, let start = starts.values.first, let place = fingers.values.first else { return }
            scheduleHold?(nil)
            switch style {
            case .trackpad:
                gesture = .moving
                // What moved while deciding still counts, or slow careful moves would lose their start.
                onEvent?(.move(gone, speed: speed))
            case .picture(let zoomed):
                gesture = zoomed ? .panning : .scrolling
                onEvent?(zoomed ? .pan(gone) : .scroll(gone, .began))
            case .direct:
                startDrag(at: start)
                onEvent?(.dragMoved(gone, to: place, speed: speed))
            }
        case 2:
            let opened = abs(spread - startSpread)
            if opened > 16, opened > far * 1.3 {
                gesture = .pinching
            } else if far > 5 {
                gesture = .scrolling
                onEvent?(.scroll(gone, .began))
            }
        case 3...:
            guard far > 42 else { return }
            gesture = .swiped
            let sideways = abs(gone.dx) > abs(gone.dy)
            onEvent?(.swipe(sideways ? (gone.dx > 0 ? .right : .left) : (gone.dy > 0 ? .down : .up)))
        default:
            break
        }
    }

    private func remeasure(starting: Bool) {
        guard !fingers.isEmpty else { return }
        let count = CGFloat(fingers.count)
        let total = fingers.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        center = CGPoint(x: total.x / count, y: total.y / count)
        spread = fingers.values.reduce(0) { $0 + hypot($1.x - center.x, $1.y - center.y) } / count * 2
        if starting { startCenter = center; startSpread = spread }
    }
}

/// How far the Mac's pointer goes for how far a finger went. Slow fingers get precision, quick ones distance.
enum PointerSpeed {
    static func apply(_ delta: CGVector, speed: Double, setting: Double) -> CGVector {
        let eased = min(max(speed - 60, 0) / 700, 1)
        let gain = setting * (0.85 + 2.5 * eased * eased * (3 - 2 * eased))
        return CGVector(dx: delta.dx * gain, dy: delta.dy * gain)
    }
}
