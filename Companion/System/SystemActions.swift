import AppKit
import IOKit.pwr_mgt

/// Lock, sleep, Mission Control and friends.
@MainActor
enum SystemActions {
    static func lock() {
        typealias Lock = @convention(c) () -> Int32
        if let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let symbol = dlsym(library, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: Lock.self)()
        }
    }

    static func sleep() {
        lock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
            guard port != 0 else { return }
            IOPMSleepSystem(port)
            IOServiceClose(port)
        }
    }

    static func sleepDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }

    /// These go straight to the Dock, so they work whatever shortcuts the Mac has set.
    static func dock(_ name: String) -> Bool {
        typealias Send = @convention(c) (CFString, Int32) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else { return false }
        unsafeBitCast(symbol, to: Send.self)(name as CFString, 0)
        return true
    }

    /// The shortcut set in System Settings › Keyboard › Keyboard Shortcuts, or Apple's default.
    static func systemShortcut(_ id: Int, fallback: KeyStroke) -> KeyStroke {
        CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
        guard let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
                as? [String: Any],
              let entry = all[String(id)] as? [String: Any], (entry["enabled"] as? Bool) ?? true,
              let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [Int], parameters.count == 3,
              parameters[1] != 65535 else { return fallback }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(parameters[2]))
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return KeyStroke(code: UInt16(parameters[1]), modifiers: modifiers, label: fallback.label)
    }

    static func mediaKey(_ key: Int32) {
        for down in [true, false] {
            let data = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
            NSEvent.otherEvent(with: .systemDefined, location: .zero,
                               modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }

    static func perform(_ action: MacAction, injector: InputInjector) {
        switch action {
        case .missionControl:
            if !dock("com.apple.expose.awake") {
                injector.stroke(systemShortcut(32, fallback: KeyStroke(MacKey.up, .control, "↑")))
            }
        case .appWindows:
            if !dock("com.apple.expose.front.awake") {
                injector.stroke(systemShortcut(33, fallback: KeyStroke(MacKey.down, .control, "↓")))
            }
        case .showDesktop:
            if !dock("com.apple.showdesktop.awake") {
                injector.stroke(systemShortcut(36, fallback: KeyStroke(0x67, [], "F11")))
            }
        case .spaceLeft: injector.stroke(systemShortcut(79, fallback: KeyStroke(MacKey.left, .control, "←")))
        case .spaceRight: injector.stroke(systemShortcut(81, fallback: KeyStroke(MacKey.right, .control, "→")))
        case .spotlight: injector.stroke(systemShortcut(64, fallback: KeyStroke(MacKey.space, .command, "space")))
        case .lock: lock()
        case .sleep: sleep()
        case .sleepDisplay: sleepDisplay()
        case .wakeDisplay: KeepAwake.wakeDisplay()
        case .volumeUp: mediaKey(0)
        case .volumeDown: mediaKey(1)
        case .mute: mediaKey(7)
        case .playPause: mediaKey(16)
        case .bringWindowHere, .windowToNextDisplay: break
        }
    }
}
