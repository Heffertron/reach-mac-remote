import AppKit
import ApplicationServices

/// Asks other apps about their menus, windows and text fields. These calls wait on the other app,
/// so they all run on one background queue with a short timeout.
final class AccessibilityBridge: @unchecked Sendable {
    let queue = DispatchQueue(label: "reach.accessibility", qos: .userInitiated)

    // MARK: Reading

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let found = value(element, name), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        return app
    }

    // MARK: Text fields

    func isTyping(in pid: pid_t, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let focused = element(application(pid), kAXFocusedUIElementAttribute) else { return reply(false) }
            AXUIElementSetMessagingTimeout(focused, 0.4)
            let role = value(focused, kAXRoleAttribute) as? String ?? ""
            reply([kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role))
        }
    }

    // MARK: Menus

    func commands(of pid: pid_t, layout: KeyboardLayout, reply: @escaping @Sendable ([MenuCommand]) -> Void) {
        queue.async { [self] in
            guard let bar = element(application(pid), kAXMenuBarAttribute) else { return reply([]) }
            var found: [MenuCommand] = []
            // The first menu is the Apple menu, which is the same everywhere and has its own keys.
            for menu in children(bar).dropFirst() {
                let title = value(menu, kAXTitleAttribute) as? String ?? ""
                guard !title.isEmpty else { continue }
                for submenu in children(menu) { walk(submenu, path: [title], layout: layout, into: &found) }
            }
            reply(found)
        }
    }

    private func walk(_ menu: AXUIElement, path: [String], layout: KeyboardLayout, into found: inout [MenuCommand]) {
        guard path.count < 5 else { return }
        let names = [kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
                     kAXMenuItemCmdVirtualKeyAttribute, kAXChildrenAttribute] as CFArray
        for item in children(menu) {
            guard found.count < 1200 else { return }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(item, names, [], &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 6 else { continue }
            let title = values[0] as? String ?? ""
            guard !title.isEmpty, title != "Services" else { continue }
            let nested = values[5] as? [AXUIElement] ?? []
            if let submenu = nested.first {
                walk(submenu, path: path + [title], layout: layout, into: &found)
                continue
            }
            let stroke = stroke(character: values[2] as? String, modifiers: (values[3] as? NSNumber)?.intValue,
                                virtualKey: (values[4] as? NSNumber)?.intValue, layout: layout)
            found.append(MenuCommand(path: path + [title], stroke: stroke, enabled: values[1] as? Bool ?? true))
        }
    }

    private func stroke(character: String?, modifiers raw: Int?, virtualKey: Int?, layout: KeyboardLayout) -> KeyStroke? {
        var modifiers: Modifiers = []
        let raw = raw ?? 0
        if raw & 1 != 0 { modifiers.insert(.shift) }
        if raw & 2 != 0 { modifiers.insert(.option) }
        if raw & 4 != 0 { modifiers.insert(.control) }
        if raw & 8 == 0 { modifiers.insert(.command) }
        if let character, !character.isEmpty, character.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0xF700 }),
           let code = layout.code(typing: character) {
            return KeyStroke(code: code, modifiers: modifiers, label: character.uppercased())
        }
        if let virtualKey, virtualKey > 0, let name = MacKey.names[UInt16(truncatingIfNeeded: virtualKey)] {
            return KeyStroke(code: UInt16(virtualKey), modifiers: modifiers, label: name)
        }
        return nil
    }

    func run(_ path: [String], in pid: pid_t, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let bar = element(application(pid), kAXMenuBarAttribute) else { return reply(false) }
            var level = children(bar)
            for (index, title) in path.enumerated() {
                guard let item = level.first(where: { value($0, kAXTitleAttribute) as? String == title }) else {
                    return reply(false)
                }
                if index == path.count - 1 {
                    return reply(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success)
                }
                level = children(item).first.map(children) ?? []
            }
            reply(false)
        }
    }

    // MARK: Windows

    /// Moves the front window to another screen, keeping its place on it and shrinking it if it won't fit.
    func moveWindow(of pid: pid_t, to area: CGRect, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            let app = application(pid)
            guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else {
                return reply(false)
            }
            var size = CGSize.zero
            if let raw = value(window, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() {
                AXValueGetValue(raw as! AXValue, .cgSize, &size)
            }
            guard size.width > 0 else { return reply(false) }
            var fitted = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
            var origin = CGPoint(x: area.midX - fitted.width / 2, y: area.minY + (area.height - fitted.height) / 3)
            // Size, place, then size again: apps clamp the size to the screen the window is on at the time.
            func set(_ name: String, _ type: AXValueType, _ pointer: UnsafeRawPointer) -> Bool {
                guard let wrapped = AXValueCreate(type, pointer) else { return false }
                return AXUIElementSetAttributeValue(window, name as CFString, wrapped) == .success
            }
            _ = set(kAXSizeAttribute, .cgSize, &fitted)
            let moved = set(kAXPositionAttribute, .cgPoint, &origin)
            _ = set(kAXSizeAttribute, .cgSize, &fitted)
            reply(moved)
        }
    }
}
