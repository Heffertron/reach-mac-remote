import Carbon.HIToolbox
import Foundation

/// Reads the Mac's current keyboard layout, so the phone's keys show what they'll really type.
@MainActor
enum LayoutReader {
    private static let codes: [UInt16] = Array(0x00...0x09) + [0x0A] + Array(0x0B...0x23).map { UInt16($0) }
        + [0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x32]

    static func current() -> KeyboardLayout {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return .american }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var name = "Mac"
        if let raw = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
            name = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        let type = UInt32(LMGetKbdType())
        let keys = codes.filter { $0 != 0x24 }.compactMap { code -> KeyLabels? in
            let plain = character(code, 0, type, data)
            guard !plain.isEmpty else { return nil }
            return KeyLabels(code: code, plain: plain, shift: character(code, UInt32(shiftKey >> 8) & 0xFF, type, data),
                             option: character(code, UInt32(optionKey >> 8) & 0xFF, type, data))
        }
        let isISO = KBGetLayoutType(Int16(LMGetKbdType())) == PhysicalKeyboardLayoutType(kKeyboardISO)
        return KeyboardLayout(name: name, isISO: isISO, keys: keys)
    }

    private static func character(_ code: UInt16, _ modifiers: UInt32, _ type: UInt32, _ data: Data) -> String {
        data.withUnsafeBytes { raw -> String in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "" }
            var dead: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            func translate(_ code: UInt16) -> OSStatus {
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers, type, 0, &dead, 4, &length, &characters)
            }
            guard translate(code) == noErr else { return "" }
            // An accent that waits for the next letter: ask for it on its own with a space.
            if length == 0, dead != 0 { _ = translate(0x31) }
            let text = String(utf16CodeUnits: characters, count: length)
            return text.unicodeScalars.contains { $0.value < 0x20 } ? "" : text
        }
    }
}
