import AppKit
import CoreGraphics

/// Turns what the phone sends into real Mac events. Everything runs on its own queue, so a busy
/// main thread never makes the pointer stutter.
final class InputInjector: @unchecked Sendable {
    /// Stamped on every event Reach makes, to tell them from someone using the Mac itself.
    static let marker: Int64 = 0x5245_4143

    let queue = DispatchQueue(label: "reach.input", qos: .userInteractive)

    /// Called on `queue` after the pointer moves: the last move applied, and where that left the pointer,
    /// 0…1 across the display being shown.
    var onPointer: ((_ sequence: Int, _ place: CGPoint, _ inside: Bool) -> Void)?
    var onClick: (() -> Void)?

    private let source = CGEventSource(stateID: .hidSystemState)
    private var allowed = true
    private var area = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private var position = CGPoint.zero
    private var lastMove: CFTimeInterval = 0
    private var sequence = 0
    private var held: Set<MouseButton> = []
    private var pressure = 1.0
    private var clickCount = 0
    private var lastClick: (time: CFTimeInterval, place: CGPoint, button: MouseButton) = (0, .zero, .left)
    private let doubleClick = NSEvent.doubleClickInterval
    private var modifiers: Modifiers = []
    private var keysDown: Set<UInt16> = []
    private var repeatTimer: DispatchSourceTimer?
    private var repeating: UInt16?
    private var coast: DispatchSourceTimer?
    private var scrollRemainder = CGVector.zero
    private var lastHeard = CACurrentMediaTime()

    init() { source?.localEventsSuppressionInterval = 0 }

    func setAllowed(_ value: Bool) {
        queue.async { [self] in
            if !value { releaseEverything() }
            allowed = value
        }
    }

    /// The display the phone is looking at. The pointer stays on it.
    func setArea(_ rect: CGRect) {
        queue.async { [self] in
            guard rect.width > 0, rect.height > 0 else { return }
            area = rect
            if let location = CGEvent(source: nil)?.location { position = location }
            report()
        }
    }

    /// Any sign of life from the phone. Held keys stop repeating without one.
    func heard() { queue.async { [self] in lastHeard = CACurrentMediaTime() } }

    func handle(_ message: ClientMessage) {
        queue.async { [self] in
            lastHeard = CACurrentMediaTime()
            if case .releaseAll = message { return releaseEverything() }
            guard allowed else { return }
            switch message {
            case .move(let number, let dx, let dy):
                sequence = number
                syncPosition()
                movePointer(to: CGPoint(x: position.x + dx, y: position.y + dy))
            case .moveTo(let number, let x, let y):
                sequence = number
                movePointer(to: CGPoint(x: area.minX + x * area.width, y: area.minY + y * area.height))
            case .button(let button, let down):
                down ? press(button) : release(button)
            case .pressure(let value):
                pressure = min(max(value, 0), 1)
            case .click(let button):
                press(button)
                release(button)
            case .scroll(let dx, let dy, let phase):
                scroll(dx, dy, phase)
            case .key(let code, let down, let modifiers):
                key(code, down: down, extra: modifiers)
            case .stroke(let stroke):
                self.stroke(stroke.code, stroke.modifiers)
            case .type(let delete, let insert):
                for _ in 0..<min(delete, 4000) { tap(MacKey.delete) }
                type(insert)
            default:
                break
            }
        }
    }

    func stroke(_ stroke: KeyStroke) { handle(.stroke(stroke)) }

    // MARK: Pointer

    /// Someone may have moved the pointer on the Mac since the phone last did.
    private func syncPosition() {
        let now = CACurrentMediaTime()
        if now - lastMove > 0.25, let location = CGEvent(source: nil)?.location { position = location }
        if !area.contains(position) { position = CGPoint(x: area.midX, y: area.midY) }
    }

    private func movePointer(to point: CGPoint) {
        let old = position
        position = CGPoint(x: min(max(point.x, area.minX), area.maxX - 1), y: min(max(point.y, area.minY), area.maxY - 1))
        lastMove = CACurrentMediaTime()
        let type: CGEventType = held.contains(.left) ? .leftMouseDragged : held.contains(.right) ? .rightMouseDragged
            : held.contains(.middle) ? .otherMouseDragged : .mouseMoved
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position,
                                  mouseButton: held.contains(.right) ? .right : .left) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64((position.x - old.x).rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64((position.y - old.y).rounded()))
        if !held.isEmpty {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
            event.setDoubleValueField(.mouseEventPressure, value: pressure)
        }
        post(event)
        report()
    }

    private func report() {
        let place = CGPoint(x: (position.x - area.minX) / area.width, y: (position.y - area.minY) / area.height)
        onPointer?(sequence, place, area.contains(position))
    }

    /// Picks up moves made by someone at the Mac, or by another app.
    func checkPointer() {
        queue.async { [self] in
            guard CACurrentMediaTime() - lastMove > 0.2, let location = CGEvent(source: nil)?.location,
                  hypot(location.x - position.x, location.y - position.y) > 0.5 else { return }
            position = location
            report()
        }
    }

    private func press(_ button: MouseButton) {
        guard !held.contains(button) else { return }
        syncPosition()
        let now = CACurrentMediaTime()
        let near = hypot(position.x - lastClick.place.x, position.y - lastClick.place.y) < 6
        clickCount = button == lastClick.button && near && now - lastClick.time < doubleClick ? clickCount + 1 : 1
        lastClick = (now, position, button)
        held.insert(button)
        mouse(button, down: true)
        onClick?()
    }

    private func release(_ button: MouseButton) {
        guard held.remove(button) != nil else { return }
        mouse(button, down: false)
        pressure = 1
    }

    private func mouse(_ button: MouseButton, down: Bool) {
        let type: CGEventType = switch button {
        case .left: down ? .leftMouseDown : .leftMouseUp
        case .right: down ? .rightMouseDown : .rightMouseUp
        case .middle: down ? .otherMouseDown : .otherMouseUp
        }
        let cgButton: CGMouseButton = button == .left ? .left : button == .right ? .right : .center
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position,
                                  mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        post(event)
    }

    // MARK: Scrolling

    private func scroll(_ dx: Double, _ dy: Double, _ phase: ScrollPhase) {
        coast?.cancel()
        coast = nil
        switch phase {
        case .began:
            scrollRemainder = .zero
            wheel(dx, dy, phase: 1, momentum: 0)
        case .changed:
            wheel(dx, dy, phase: 2, momentum: 0)
        case .cancelled:
            wheel(0, 0, phase: 4, momentum: 0)
        case .ended:
            // Here dx and dy are the speed the fingers left at, so the page can coast like on a trackpad.
            wheel(0, 0, phase: 4, momentum: 0)
            if hypot(dx, dy) > 120 { startCoasting(dx, dy) }
        }
    }

    private func startCoasting(_ vx: Double, _ vy: Double) {
        var speed = CGVector(dx: vx, dy: vy)
        var first = true
        let step = 1.0 / 60
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: step, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if hypot(speed.dx, speed.dy) < 18 {
                wheel(0, 0, phase: 0, momentum: 3)
                coast?.cancel()
                coast = nil
                return
            }
            wheel(speed.dx * step, speed.dy * step, phase: 0, momentum: first ? 1 : 2)
            first = false
            let drag = exp(-step / 0.36)
            speed = CGVector(dx: speed.dx * drag, dy: speed.dy * drag)
        }
        coast = timer
        timer.resume()
    }

    private func wheel(_ dx: Double, _ dy: Double, phase: Int64, momentum: Int64) {
        let x = dx + scrollRemainder.dx, y = dy + scrollRemainder.dy
        let wholeX = x.rounded(.towardZero), wholeY = y.rounded(.towardZero)
        scrollRemainder = CGVector(dx: x - wholeX, dy: y - wholeY)
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(clamping: Int(wholeY)), wheel2: Int32(clamping: Int(wholeX)), wheel3: 0)
        else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.flags = flags(for: modifiers)
        post(event)
    }

    // MARK: Keys

    private func key(_ code: UInt16, down: Bool, extra: Modifiers) {
        if let modifier = MacKey.modifier(for: code), modifier != .capsLock {
            if down { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
            postModifier(code, down: down)
            return
        }
        if down {
            keysDown.insert(code)
            postKey(code, down: true, modifiers: modifiers.union(extra))
            startRepeating(code, modifiers: modifiers.union(extra))
        } else {
            guard keysDown.remove(code) != nil else { return }
            if repeating == code { stopRepeating() }
            postKey(code, down: false, modifiers: modifiers.union(extra))
        }
    }

    private func startRepeating(_ code: UInt16, modifiers: Modifiers) {
        stopRepeating()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + max(0.2, NSEvent.keyRepeatDelay), repeating: max(0.02, NSEvent.keyRepeatInterval))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            // The phone pings every second. Silence means the connection went, and nobody is holding the key.
            guard CACurrentMediaTime() - lastHeard < 1.6 else { return releaseEverything() }
            postKey(code, down: true, modifiers: modifiers, isRepeat: true)
        }
        repeatTimer = timer
        repeating = code
        timer.resume()
    }

    private func stopRepeating() {
        repeatTimer?.cancel()
        repeatTimer = nil
        repeating = nil
    }

    /// Presses the modifiers as keys too, since the app switcher and some apps watch for them.
    private func stroke(_ code: UInt16, _ wanted: Modifiers) {
        let order: [(Modifiers, UInt16)] = [(.control, MacKey.control), (.option, MacKey.option),
                                            (.shift, MacKey.shift), (.command, MacKey.command)]
        let needed = order.filter { wanted.contains($0.0) && !modifiers.contains($0.0) }
        for (modifier, key) in needed {
            modifiers.insert(modifier)
            postModifier(key, down: true)
        }
        tap(code, modifiers.union(wanted))
        for (modifier, key) in needed.reversed() {
            modifiers.remove(modifier)
            postModifier(key, down: false)
        }
    }

    private func tap(_ code: UInt16, _ modifiers: Modifiers = []) {
        postKey(code, down: true, modifiers: modifiers)
        postKey(code, down: false, modifiers: modifiers)
    }

    private func postKey(_ code: UInt16, down: Bool, modifiers: Modifiers, isRepeat: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        // Arrows and function keys carry their own flags, which apps expect to see.
        let own = event.flags.intersection([.maskSecondaryFn, .maskNumericPad])
        event.flags = flags(for: modifiers).union(own)
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        post(event)
    }

    private func postModifier(_ code: UInt16, down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = flags(for: modifiers)
        post(event)
    }

    private func type(_ text: String) {
        var run: [UniChar] = []
        func flush() {
            guard !run.isEmpty else { return }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: run.count, unicodeString: run)
                post(event)
            }
            run.removeAll()
            // Some apps drop characters when they all land in one turn of their run loop.
            usleep(2_000)
        }
        for character in text {
            if character.isNewline { flush(); tap(MacKey.returnKey); continue }
            if character == "\t" { flush(); tap(MacKey.tab); continue }
            let units = Array(String(character).utf16)
            if run.count + units.count > 18 { flush() }
            run.append(contentsOf: units)
        }
        flush()
    }

    /// Types the Mac's password at the lock screen, one character at a time, then presses Return.
    func typePassword(_ password: String) {
        queue.async { [self] in
            guard allowed else { return }
            for character in password {
                let units = Array(String(character).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0x31, keyDown: down) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    post(event)
                }
                usleep(12_000)
            }
            tap(MacKey.returnKey)
        }
    }

    private func flags(for modifiers: Modifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        if modifiers.contains(.capsLock) { flags.insert(.maskAlphaShift) }
        return flags
    }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        if event.type != .keyDown, event.type != .keyUp, event.type != .flagsChanged, event.type != .scrollWheel {
            event.flags = flags(for: modifiers)
        }
        event.post(tap: .cghidEventTap)
    }

    private func releaseEverything() {
        stopRepeating()
        coast?.cancel()
        coast = nil
        for button in held { release(button) }
        for code in keysDown { postKey(code, down: false, modifiers: []) }
        keysDown.removeAll()
        let codes: [(Modifiers, UInt16)] = [(.command, MacKey.command), (.shift, MacKey.shift), (.option, MacKey.option),
                                            (.control, MacKey.control), (.function, MacKey.function)]
        for (modifier, code) in codes where modifiers.contains(modifier) {
            modifiers.remove(modifier)
            postModifier(code, down: false)
        }
    }
}

/// Notices someone using the Mac's own mouse or keyboard, so its screens can come back for them.
@MainActor
final class PhysicalInputWatcher {
    var onUse: (() -> Void)?
    private var monitor: Any?
    private var recent: [CFTimeInterval] = []

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .keyDown, .scrollWheel]) {
            [weak self] event in
            // Real hardware has no process behind it. Reach's events and those of other automation do.
            guard let cgEvent = event.cgEvent, cgEvent.getIntegerValueField(.eventSourceUnixProcessID) == 0,
                  cgEvent.getIntegerValueField(.eventSourceUserData) != InputInjector.marker else { return }
            MainActor.assumeIsolated { self?.noticed() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recent.removeAll()
    }

    /// A knocked desk moves the pointer once or twice; someone sitting down moves it a lot.
    private func noticed() {
        let now = CACurrentMediaTime()
        recent = recent.filter { now - $0 < 1.5 } + [now]
        if recent.count >= 12 {
            recent.removeAll()
            onUse?()
        }
    }
}
