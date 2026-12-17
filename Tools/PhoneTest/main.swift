// Checks the phone's gesture, zoom, layout, keyboard and pointer logic on this Mac. No simulator needed.
import Foundation
import CoreGraphics

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    print(passed ? "  ok  " : " FAIL ", name, detail)
    if !passed { failures += 1 }
}

final class Hand {
    let reader = TouchReader()
    var events: [TouchReader.Event] = []
    var time = 100.0
    var holdAt: Double?
    var places: [Int: CGPoint] = [:]
    init(_ style: TouchReader.Style) {
        reader.style = style
        reader.onEvent = { [unowned self] in events.append($0) }
        reader.scheduleHold = { [unowned self] delay in holdAt = delay.map { time + $0 } }
    }
    func wait(_ seconds: Double) {
        let end = time + seconds
        if let hold = holdAt, hold <= end { time = hold; holdAt = nil; reader.holdElapsed() }
        time = end
    }
    func down(_ id: Int, _ x: CGFloat, _ y: CGFloat) { places[id] = CGPoint(x: x, y: y); reader.down([.init(id: id, place: places[id]!)], at: time) }
    func move(_ ids: [Int], _ dx: CGFloat, _ dy: CGFloat, steps: Int = 10, pace: Double = 0.016) {
        for _ in 0..<steps {
            wait(pace)
            for id in ids { places[id]!.x += dx / CGFloat(steps); places[id]!.y += dy / CGFloat(steps) }
            reader.moved(ids.map { .init(id: $0, place: places[$0]!) }, at: time)
        }
    }
    func up(_ ids: Int...) { reader.up(ids, at: time); for id in ids { places[id] = nil } }
    var taps: [Int] { events.compactMap { if case .tap(let fingers, _) = $0 { fingers } else { nil } } }
    func count(_ match: (TouchReader.Event) -> Bool) -> Int { events.filter(match).count }
    var scrolled: CGVector { events.reduce(.zero) { if case .scroll(let d, let p) = $1, p != .ended { CGVector(dx: $0.dx + d.dx, dy: $0.dy + d.dy) } else { $0 } } }
    var movement: CGVector { events.reduce(.zero) { if case .move(let d, _) = $1 { CGVector(dx: $0.dx + d.dx, dy: $0.dy + d.dy) } else { $0 } } }
    var dragged: CGVector { events.reduce(.zero) { if case .dragMoved(let d, _, _) = $1 { CGVector(dx: $0.dx + d.dx, dy: $0.dy + d.dy) } else { $0 } } }
}
func near(_ a: CGFloat, _ b: CGFloat, _ slack: CGFloat = 0.01) -> Bool { abs(a - b) <= slack }

print("Trackpad")
var h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.08); h.up(1)
check("one-finger tap", h.taps == [1])
h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.01); h.down(2, 100, 50); h.wait(0.08); h.up(1); h.wait(0.01); h.up(2)
check("two-finger tap", h.taps == [2])
h = Hand(.trackpad)
h.down(1, 50, 50); h.move([1], 120, 30); h.up(1)
check("one finger moves, all of it counts", h.taps.isEmpty && near(h.movement.dx, 120) && near(h.movement.dy, 30))
h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.01); h.down(2, 100, 50); h.move([1, 2], 0, 90); h.up(1, 2)
var ends = h.events.compactMap { event -> CGVector? in if case .scroll(let v, .ended) = event { v } else { nil } }
check("two fingers scroll", near(h.scrolled.dy, 90) && h.movement == .zero && ends.count == 1, "leaving at \(Int(ends.first?.dy ?? 0)) pt/s")
h = Hand(.trackpad)
h.down(1, 50, 50); h.down(2, 100, 50); h.move([1, 2], 0, 90); h.wait(0.2); h.up(1, 2)
ends = h.events.compactMap { event -> CGVector? in if case .scroll(let v, .ended) = event { v } else { nil } }
check("stopping first means no coasting", ends == [.zero])
h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.6)
check("hold presses the button", h.reader.isDragging && h.events.contains(.dragBegan(at: nil)))
h.up(1); h.wait(0.3)
check("lifting keeps it held", h.reader.isDragging && h.events.contains(.dragLocked))
h.down(1, 80, 80); h.move([1], 60, 0); h.up(1); h.wait(0.2)
check("moving again drags", near(h.dragged.dx, 60) && h.reader.isDragging)
h.down(1, 80, 80); h.wait(0.08); h.up(1)
check("a tap lets go, without clicking", !h.reader.isDragging && h.events.contains(.dragEnded) && h.taps.isEmpty)
h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.6); h.down(2, 120, 50); h.move([2], 70, 20)
check("second finger drags while the first rests", near(h.dragged.dx, 70) && h.scrolled == .zero)
h.up(2); h.up(1)
check("still held after both lift", h.reader.isDragging)
h = Hand(.trackpad)
for id in 1...3 { h.down(id, CGFloat(id) * 40, 100) }
h.move([1, 2, 3], 0, -80); h.up(1, 2, 3)
check("three fingers up", h.count { $0 == .swipe(.up) } == 1 && h.scrolled == .zero && h.taps.isEmpty)
h = Hand(.trackpad)
h.down(1, 50, 50); h.wait(0.35); h.up(1)
check("a slow press that isn’t a hold does nothing", h.taps.isEmpty && !h.reader.isDragging)

print("Picture")
h = Hand(.picture(zoomed: false))
h.down(1, 30, 40); h.wait(0.05); h.up(1)
check("tap lands where it touches", h.events.contains(.tap(fingers: 1, at: CGPoint(x: 30, y: 40))))
h = Hand(.picture(zoomed: false))
h.down(1, 30, 40); h.move([1], 0, 60); h.up(1)
check("one finger scrolls", near(h.scrolled.dy, 60))
h = Hand(.picture(zoomed: true))
h.down(1, 30, 40); h.move([1], 0, 60); h.up(1)
check("zoomed in, one finger moves the picture", h.scrolled == .zero && h.count { if case .pan = $0 { true } else { false } } > 5)
h = Hand(.picture(zoomed: false))
h.down(1, 100, 100); h.down(2, 140, 100)
for _ in 0..<10 { h.wait(0.016); h.places[1]!.x -= 6; h.places[2]!.x += 6; h.reader.moved([1, 2].map { .init(id: $0, place: h.places[$0]!) }, at: h.time) }
h.up(1, 2)
let pinched = h.events.reduce(1.0) { if case .pinch(let f, _) = $1 { $0 * f } else { $0 } }
check("pinch", pinched > 2 && h.scrolled == .zero, String(format: "%.1f×", pinched))
h = Hand(.picture(zoomed: false))
h.down(1, 30, 40); h.wait(0.6); h.move([1], 50, 0); h.up(1)
check("hold, drag, lift drops", h.events.contains(.dragBegan(at: CGPoint(x: 30, y: 40))) && !h.reader.isDragging && h.events.contains(.dragEnded))
h = Hand(.direct)
h.down(1, 30, 40); h.move([1], 50, 0); h.up(1)
check("touch mode drags at once, from where it began", h.events.contains(.dragBegan(at: CGPoint(x: 30, y: 40))) && h.events.contains(.dragEnded))

print("Zoom")
var g = ScreenGeometry(); g.bounds = CGSize(width: 400, height: 400); g.content = CGSize(width: 1600, height: 1000)
check("fits", g.frame == CGRect(x: 0, y: 75, width: 400, height: 250))
let under = g.place(at: CGPoint(x: 300, y: 250))
g.pinch(4, at: CGPoint(x: 300, y: 250))
let after = g.point(at: under)
check("pinch keeps its place", near(after.x, 300, 0.5) && near(after.y, 250, 0.5), "\(after)")
g.pan(CGVector(dx: 9999, dy: 9999))
check("can’t pan past the edge", near(g.frame.minX, 0) && near(g.frame.minY, 0))
g.follow(CGPoint(x: 0.9, y: 0.9))
let seen = g.point(at: CGPoint(x: 0.9, y: 0.9))
check("follows the pointer", seen.x > 0 && seen.x < 400 && seen.y > 0 && seen.y < 400, "\(seen)")

print("Pointer")
var p = PointerModel(); p.display = CGSize(width: 1000, height: 1000)
let first = p.move(dx: 100, dy: 0); _ = p.move(dx: 100, dy: 0)
check("moves at once", near(p.position.x, 0.7))
p.report(sequence: first, place: CGPoint(x: 0.6, y: 0.5), inside: true)
check("a late report doesn’t pull it back", near(p.position.x, 0.7))
_ = p.jump(to: CGPoint(x: 0.1, y: 0.1))
p.report(sequence: first, place: CGPoint(x: 0.6, y: 0.5), inside: true)
check("nor after a tap", near(p.position.x, 0.1))
p.report(sequence: 3, place: CGPoint(x: 0.12, y: 0.1), inside: true)
check("the Mac has the last word", near(p.position.x, 0.12))

print("Layout")
for (name, size, insets, toEdges) in [
    ("iPhone", CGSize(width: 393, height: 852), Edges(top: 59, bottom: 34), false),
    ("iPhone on its side", CGSize(width: 852, height: 393), Edges(left: 59, bottom: 21, right: 59), false),
    ("closed Duo", CGSize(width: 466, height: 678), Edges(top: 40, bottom: 34), false),
    ("open Duo, landscape", CGSize(width: 951, height: 669), Edges(bottom: 21, right: 60), true),
    ("open Duo, portrait", CGSize(width: 669, height: 951), Edges(top: 50, bottom: 21), true),
    ("iPad", CGSize(width: 1210, height: 834), Edges(top: 32, bottom: 20), false),
    ("narrow split", CGSize(width: 320, height: 700), Edges(), false)] {
    for panel in [ControlPanel.trackpad, .macKeyboard] {
        for left in [false, true] {
            let l = WorkspaceLayout(size: size, insets: insets, panel: panel, leftHanded: left, toEdges: toEdges)
            let whole = CGRect(origin: .zero, size: size)
            let buttons = CGSize(width: l.controls.width - l.controlsInsets.left - l.controlsInsets.right, height: l.controls.height - l.controlsInsets.top - l.controlsInsets.bottom)
            let safe = CGRect(x: insets.left, y: insets.top, width: size.width - insets.left - insets.right, height: size.height - insets.top - insets.bottom)
            // No strip of background anywhere: the controls reach the bottom and at least one side.
            let reaches = l.controls.maxY == size.height && (l.isBeside ? (left ? l.controls.minX == 0 : l.controls.maxX == size.width) : l.controls.minX == 0 && l.controls.maxX == size.width)
            let clear = toEdges ? l.picture.minX == 0 && l.picture.minY == 0 && l.picture.maxX == size.width : safe.contains(l.picture)
            check("\(name), \(panel.rawValue)\(left ? ", left-handed" : "")", whole.contains(l.picture) && !l.picture.intersects(l.controls) && reaches && clear
                  && l.picture.width >= 240 && l.picture.height >= 150 && buttons.height >= 190 && buttons.width >= 240,
                  "picture \(Int(l.picture.width))×\(Int(l.picture.height)), buttons \(Int(buttons.width))×\(Int(buttons.height))")
        }
    }
}
let duo = CGSize(width: 669, height: 951), bend = CGRect(x: 0, y: 465, width: 669, height: 21)
let folded = WorkspaceLayout(size: duo, insets: Edges(top: 50, bottom: 21), fold: bend, panel: .macKeyboard, toEdges: true)
check("half-folded, picture to the top and nothing on the fold", folded.picture == CGRect(x: 0, y: 0, width: 669, height: 465) && folded.controls.minY == 486 && folded.isFolded)
check("full screen uses all of an open Duo", WorkspaceLayout(size: duo, insets: Edges(top: 50, bottom: 21), panel: .none, toEdges: true).picture == CGRect(origin: .zero, size: duo))
let typing = WorkspaceLayout(size: CGSize(width: 393, height: 852), insets: Edges(top: 59, bottom: 34), panel: .phoneKeyboard, phoneKeyboard: 336)
check("iOS's keyboard sits under the toolbar", typing.controls.minY == 852 - 336 - 52 && typing.picture.maxY == typing.controls.minY)
var top = ScreenGeometry(); top.bounds = CGSize(width: 669, height: 465); top.content = CGSize(width: 3360, height: 1890); top.alignsTop = true
check("a wide Mac sits at the top, not in the middle", top.frame.minY == 0 && near(top.frame.width, 669) && near(top.place(at: CGPoint(x: 334.5, y: 0)).y, 0))
print("Resolutions")
for (name, shape) in [("open landscape", CGSize(width: 951, height: 448)), ("full screen", CGSize(width: 951, height: 669)), ("half-folded", CGSize(width: 669, height: 465)), ("closed", CGSize(width: 466, height: 314))] {
    let sizes = VirtualSize.allCases.map { $0.shaped(toAspect: shape.width / shape.height) }
    check(name, sizes.allSatisfy { abs($0.width / $0.height - shape.width / shape.height) < 0.03 * shape.width / shape.height },
          sizes.map { "\(Int($0.width))×\(Int($0.height))" }.joined(separator: "  "))
}

print("Keyboard")
var british = KeyboardLayout.american; british.isISO = true; british.keys.append(KeyLabels(code: 0x0A, plain: "§", shift: "±", option: ""))
for (name, layout) in [("U.S.", KeyboardLayout.american), ("British", british)] {
    for width in [CGFloat(360), 700] {
        let plans = width < 640 ? [KeyboardPlan(width: width, layout: layout, page: .letters), KeyboardPlan(width: width, layout: layout, page: .symbols)]
                                : [KeyboardPlan(width: width, layout: layout, page: .letters)]
        let codes = Set(plans.flatMap { $0.rows.flatMap { $0.map(\.code) } })
        let missing = layout.keys.map(\.code).filter { !codes.contains($0) }
        let frames = plans[0].frames(in: CGSize(width: width, height: 250), spacing: 5)
        let inside = frames.allSatisfy { $0.frame.maxX <= width + 0.5 && $0.frame.maxY <= 250.5 && $0.frame.width > 20 }
        check("\(name) at \(Int(width)) pt has every key", missing.isEmpty && inside, missing.isEmpty ? "narrowest \(Int(frames.map(\.frame.width).min()!)) pt" : "missing \(missing)")
    }
}
var s = StickyModifiers()
check("modifier goes down", s.down(MacKey.command)); s.used()
check("held: released with its key", s.up(MacKey.command) && s.modifiers.isEmpty)
_ = s.down(MacKey.command); check("tapped: waits for the next key", !s.up(MacKey.command) && s.modifiers == .command)
check("then goes", s.spent() == [MacKey.command] && s.modifiers.isEmpty)
_ = s.down(MacKey.shift); _ = s.up(MacKey.shift); _ = s.down(MacKey.shift); _ = s.up(MacKey.shift)
check("tapped twice: stays", s.isLocked(MacKey.shift) && s.spent().isEmpty && s.modifiers == .shift)
_ = s.down(MacKey.shift); check("tapped again: goes", s.up(MacKey.shift) && s.modifiers.isEmpty)
print(failures == 0 ? "\nAll good." : "\n\(failures) failed.")
exit(failures == 0 ? 0 : 1)
