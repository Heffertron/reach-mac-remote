import SwiftUI
import UIKit

/// A Mac keyboard for fingers. Keys go down when touched and up when let go, so shortcuts can be held
/// with two hands or tapped one key at a time.
final class MacKeyboardUIView: UIView {
    private let session: MacSession
    private var caps: [KeyCap] = []
    private var pressed: [ObjectIdentifier: KeyCap] = [:]
    private var sticky = StickyModifiers()
    private var page = KeyboardPlan.Page.letters
    private var layout = KeyboardLayout.american
    private var builtFor: (CGSize, KeyboardLayout, KeyboardPlan.Page)?
    private let click = UISelectionFeedbackGenerator()

    init(session: MacSession) {
        self.session = session
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setLayout(_ new: KeyboardLayout) {
        guard new != layout else { return }
        layout = new
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 100, bounds.height > 80 else { return }
        if let builtFor, builtFor == (bounds.size, layout, page) { return }
        builtFor = (bounds.size, layout, page)
        build()
    }

    private func build() {
        for (_, cap) in pressed { release(cap) }
        pressed.removeAll()
        caps.forEach { $0.removeFromSuperview() }
        let plan = KeyboardPlan(width: bounds.width, layout: layout, page: page)
        let spacing: CGFloat = bounds.width < 640 ? 5 : 6
        caps = plan.frames(in: bounds.size, spacing: spacing).map { entry in
            let cap = KeyCap(key: entry.key, frame: entry.frame)
            let face = face(of: entry.key)
            cap.show(main: face.main, small: face.small, symbol: face.symbol)
            addSubview(cap)
            return cap
        }
        refresh()
    }

    private func face(of key: KeyboardPlan.Key) -> (main: String, small: String, symbol: String?) {
        if key.isPageKey { return (page == .letters ? "#+=" : "ABC", "", nil) }
        switch key.code {
        case MacKey.tab: return ("", "", "arrow.right.to.line")
        case MacKey.capsLock: return ("", "", "capslock")
        case MacKey.shift, MacKey.rightShift: return ("", "", "shift")
        case MacKey.delete: return ("", "", "delete.left")
        case MacKey.forwardDelete: return ("", "", "delete.right")
        case MacKey.control: return ("", "", "control")
        case MacKey.option: return ("", "", "option")
        case MacKey.command: return ("", "", "command")
        case MacKey.function: return ("fn", "", nil)
        case MacKey.left: return ("", "", "arrow.left")
        case MacKey.right: return ("", "", "arrow.right")
        case MacKey.up: return ("", "", "arrow.up")
        case MacKey.down: return ("", "", "arrow.down")
        case MacKey.space: return (layout.name, "", nil)
        case MacKey.returnKey: return ("return", "", nil)
        default: break
        }
        if let name = MacKey.names[key.code] { return (name, "", nil) }
        guard let labels = layout.keys.first(where: { $0.code == key.code }) else { return ("", "", nil) }
        // Letters need one label. Everything else shows what Shift gives too.
        let isLetter = labels.plain.first?.isLetter == true && labels.shift.lowercased() == labels.plain.lowercased()
        return (labels.plain, isLetter ? "" : labels.shift, nil)
    }

    /// Lights held modifiers and shows capitals while Shift or Caps Lock is on.
    private func refresh() {
        let shifted = sticky.modifiers.contains(.shift) || sticky.modifiers.contains(.capsLock)
        for cap in caps {
            cap.isLit = sticky.active[cap.key.code] != nil && !cap.key.isPageKey
            cap.isLocked = sticky.isLocked(cap.key.code)
            cap.isUpper = shifted
        }
    }

    // MARK: Touches

    private func cap(at point: CGPoint) -> KeyCap? {
        // The gaps between keys belong to whichever key is nearest.
        caps.min { distance($0.frame, point) < distance($1.frame, point) }.flatMap { distance($0.frame, point) < 14 ? $0 : nil }
    }

    private func distance(_ frame: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let cap = cap(at: touch.location(in: self)) else { continue }
            pressed[ObjectIdentifier(touch)] = cap
            press(cap)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        for touch in touches {
            if let cap = pressed.removeValue(forKey: ObjectIdentifier(touch)) { release(cap) }
        }
    }

    private func press(_ cap: KeyCap) {
        cap.isPressed = true
        if session.preferences.values.haptics { click.selectionChanged() }
        if cap.key.isPageKey { return }
        let code = cap.key.code
        if MacKey.modifier(for: code) != nil {
            if sticky.down(code), code != MacKey.capsLock { session.send(.key(code: code, down: true, modifiers: [])) }
            refresh()
        } else {
            sticky.used()
            session.send(.key(code: code, down: true, modifiers: sticky.modifiers))
            session.noteInput(sticky.modifiers.symbols + layout.label(for: code))
        }
    }

    private func release(_ cap: KeyCap) {
        cap.isPressed = false
        if cap.key.isPageKey {
            page = page == .letters ? .symbols : .letters
            setNeedsLayout()
            return
        }
        let code = cap.key.code
        if MacKey.modifier(for: code) != nil {
            if sticky.up(code), code != MacKey.capsLock { session.send(.key(code: code, down: false, modifiers: [])) }
        } else {
            session.send(.key(code: code, down: false, modifiers: sticky.modifiers))
            for modifier in sticky.spent() { session.send(.key(code: modifier, down: false, modifiers: [])) }
        }
        refresh()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil, !pressed.isEmpty || !sticky.active.isEmpty else { return }
        pressed.removeAll()
        _ = sticky.clear()
        session.send(.releaseAll)
    }
}

private final class KeyCap: UIView {
    let key: KeyboardPlan.Key
    private let main = UILabel()
    private let small = UILabel()
    private let icon = UIImageView()
    private let dot = UIView()
    private var plain = ""

    var isPressed = false { didSet { paint() } }
    var isLit = false { didSet { if isLit != oldValue { paint() } } }
    var isLocked = false { didSet { dot.isHidden = !isLocked } }
    var isUpper = false { didSet { if isUpper != oldValue, small.text?.isEmpty ?? true, plain.count == 1 { main.text = isUpper ? plain.uppercased() : plain } } }

    init(key: KeyboardPlan.Key, frame: CGRect) {
        self.key = key
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = min(9, frame.height * 0.22)
        layer.cornerCurve = .continuous
        main.textAlignment = .center
        main.adjustsFontSizeToFitWidth = true
        main.minimumScaleFactor = 0.5
        small.textAlignment = .center
        icon.contentMode = .center
        dot.backgroundColor = .white
        dot.layer.cornerRadius = 2
        dot.isHidden = true
        for view in [main, small, icon, dot] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        paint()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(main text: String, small smallText: String, symbol: String?) {
        plain = text
        let side = min(bounds.height, 54)
        main.text = text
        main.font = .systemFont(ofSize: text.count > 1 ? side * 0.27 : side * 0.42, weight: text.count > 1 ? .medium : .regular)
        small.text = smallText
        small.font = .systemFont(ofSize: side * 0.24)
        if let symbol {
            icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.32, weight: .medium))
        }
        if smallText.isEmpty {
            main.frame = bounds.insetBy(dx: 2, dy: 0)
        } else {
            main.frame = CGRect(x: 2, y: bounds.height * 0.1, width: bounds.width - 4, height: bounds.height * 0.5)
            small.frame = CGRect(x: 2, y: bounds.height * 0.58, width: bounds.width - 4, height: bounds.height * 0.32)
        }
        icon.frame = bounds
        dot.frame = CGRect(x: bounds.width - 9, y: 5, width: 4, height: 4)
        accessibilityLabel = symbol.map { $0.replacingOccurrences(of: ".", with: " ") } ?? text
    }

    private func paint() {
        let quiet = key.isPageKey || MacKey.modifier(for: key.code) != nil || MacKey.names[key.code] != nil
        backgroundColor = isLit || isPressed ? .tintColor : UIColor(white: quiet && key.code != MacKey.space ? 0.17 : 0.24, alpha: 1)
        let ink: UIColor = key.code == MacKey.space && !isPressed ? UIColor(white: 1, alpha: 0.45) : .white
        main.textColor = ink
        small.textColor = UIColor(white: 1, alpha: isPressed ? 0.9 : 0.55)
        icon.tintColor = .white
    }
}

struct MacKeyboard: UIViewRepresentable {
    let session: MacSession
    func makeUIView(context: Context) -> MacKeyboardUIView { MacKeyboardUIView(session: session) }
    func updateUIView(_ view: MacKeyboardUIView, context: Context) { view.setLayout(session.layout) }
}

// MARK: - The phone's own keyboard

/// An invisible text field that turns what iOS types, corrects and predicts into edits on the Mac.
final class PhoneKeyboardField: UITextView, UITextViewDelegate {
    private var sent = ""
    var onEdit: ((_ delete: Int, _ insert: String) -> Void)?
    var onDismiss: (() -> Void)?
    var isWanted = false

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        alpha = 0.02
        keyboardAppearance = .dark
        autocapitalizationType = .sentences
        isScrollEnabled = false
        isAccessibilityElement = false
        // iPad's shortcut bar would cover part of the Mac for nothing.
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setCorrection(_ on: Bool) {
        let wanted: UITextAutocorrectionType = on ? .default : .no
        guard autocorrectionType != wanted else { return }
        autocorrectionType = wanted
        spellCheckingType = on ? .default : .no
        smartQuotesType = .no
        smartDashesType = .no
        reloadInputViews()
    }

    override func deleteBackward() {
        // Nothing left here, but there may be plenty on the Mac.
        if text.isEmpty { onEdit?(1, "") } else { super.deleteBackward() }
    }

    func textViewDidChange(_ textView: UITextView) {
        // Japanese, Chinese and others compose first. Wait until they've chosen.
        guard markedTextRange == nil else { return }
        let now = text ?? ""
        let shared = zip(sent, now).prefix { $0 == $1 }.count
        onEdit?(sent.count - shared, String(now.dropFirst(shared)))
        sent = now
        // A new line is a fresh start, and keeps what's remembered here short.
        if now.hasSuffix("\n") || now.count > 1500 { clear() }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if isWanted, window?.isKeyWindow == true { onDismiss?() }
    }

    func clear() {
        sent = ""
        text = ""
    }
}

struct PhoneKeyboard: UIViewRepresentable {
    let session: MacSession
    var isUp: Bool
    var correction: Bool
    var onDismiss: () -> Void

    func makeUIView(context: Context) -> PhoneKeyboardField {
        let field = PhoneKeyboardField()
        field.onEdit = { [session] delete, insert in
            session.send(.type(delete: delete, insert: insert))
            session.noteInput(insert.isEmpty ? "Delete" : "“\(insert)”")
        }
        return field
    }

    func updateUIView(_ field: PhoneKeyboardField, context: Context) {
        field.setCorrection(correction)
        field.isWanted = isUp
        field.onDismiss = onDismiss
        DispatchQueue.main.async {
            if isUp, !field.isFirstResponder { field.clear(); field.becomeFirstResponder() }
            if !isUp, field.isFirstResponder { field.resignFirstResponder() }
        }
    }
}
