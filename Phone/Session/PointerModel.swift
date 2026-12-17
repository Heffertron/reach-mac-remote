import CoreGraphics
import Foundation

/// Knows where the Mac's pointer will be before the Mac says so.
///
/// Moves are numbered. The Mac reports the pointer's place along with the last move it applied, so the
/// phone takes that place and adds the moves still on their way. The pointer drawn on the phone follows
/// the finger with no delay, and it's never wrong for longer than one trip to the Mac and back.
struct PointerModel {
    /// The display being shown, in the Mac's own points.
    var display = CGSize(width: 1440, height: 900)
    private(set) var position = CGPoint(x: 0.5, y: 0.5)
    private(set) var isInside = true
    private enum Step { case by(CGVector), to(CGPoint) }
    private var onTheWay: [(sequence: Int, step: Step)] = []
    private var nextSequence = 1

    mutating func move(dx: Double, dy: Double) -> Int { take(.by(CGVector(dx: dx, dy: dy))) }
    mutating func jump(to point: CGPoint) -> Int { take(.to(point)) }

    private mutating func take(_ step: Step) -> Int {
        let sequence = nextSequence
        nextSequence += 1
        onTheWay.append((sequence, step))
        position = apply(step, to: position)
        isInside = true
        return sequence
    }

    mutating func report(sequence: Int, place: CGPoint, inside: Bool) {
        onTheWay.removeAll { $0.sequence <= sequence }
        position = onTheWay.reduce(place) { apply($1.step, to: $0) }
        isInside = inside || !onTheWay.isEmpty
    }

    private func apply(_ step: Step, to point: CGPoint) -> CGPoint {
        switch step {
        case .by(let delta): Self.clamp(CGPoint(x: point.x + delta.dx / display.width, y: point.y + delta.dy / display.height))
        case .to(let place): Self.clamp(place)
        }
    }

    mutating func reset() {
        onTheWay.removeAll()
        nextSequence = 1
    }

    private static func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }
}
