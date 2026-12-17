import Foundation

/// Mac virtual key codes, which name positions on the keyboard rather than letters.
enum MacKey {
    static let a: UInt16 = 0x00, c: UInt16 = 0x08, v: UInt16 = 0x09, x: UInt16 = 0x07, z: UInt16 = 0x06
    static let q: UInt16 = 0x0C, w: UInt16 = 0x0D, tab: UInt16 = 0x30, space: UInt16 = 0x31
    static let returnKey: UInt16 = 0x24, delete: UInt16 = 0x33, escape: UInt16 = 0x35, forwardDelete: UInt16 = 0x75
    static let command: UInt16 = 0x37, shift: UInt16 = 0x38, capsLock: UInt16 = 0x39, option: UInt16 = 0x3A
    static let control: UInt16 = 0x3B, rightShift: UInt16 = 0x3C, function: UInt16 = 0x3F
    static let left: UInt16 = 0x7B, right: UInt16 = 0x7C, down: UInt16 = 0x7D, up: UInt16 = 0x7E
    static let home: UInt16 = 0x73, end: UInt16 = 0x77, pageUp: UInt16 = 0x74, pageDown: UInt16 = 0x79
    static let section: UInt16 = 0x0A, grave: UInt16 = 0x32
    static let functionRow: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]

    /// Names for keys that don't type a character.
    static let names: [UInt16: String] = {
        var names: [UInt16: String] = [
            returnKey: "⏎", delete: "⌫", escape: "esc", tab: "⇥", space: "space", forwardDelete: "⌦",
            left: "←", right: "→", up: "↑", down: "↓", home: "↖", end: "↘", pageUp: "⇞", pageDown: "⇟",
            0x4C: "⌤",
        ]
        for (index, code) in functionRow.enumerated() { names[code] = "F\(index + 1)" }
        return names
    }()

    static func modifier(for code: UInt16) -> Modifiers? {
        switch code {
        case 0x37, 0x36: .command
        case 0x38, 0x3C: .shift
        case 0x3A, 0x3D: .option
        case 0x3B, 0x3E: .control
        case 0x3F: .function
        case 0x39: .capsLock
        default: nil
        }
    }

    /// USB keyboard usages, which is how a keyboard attached to the phone reports its keys.
    static let fromUSB: [Int: UInt16] = {
        var map: [Int: UInt16] = [:]
        let letters: [UInt16] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                                 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        for (index, code) in letters.enumerated() { map[0x04 + index] = code }
        let digits: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]
        for (index, code) in digits.enumerated() { map[0x1E + index] = code }
        let middle: [UInt16] = [0x24, 0x35, 0x33, 0x30, 0x31, 0x1B, 0x18, 0x21, 0x1E, 0x2A, 0x2A,
                                0x29, 0x27, 0x32, 0x2B, 0x2F, 0x2C, 0x39]
        for (index, code) in middle.enumerated() { map[0x28 + index] = code }
        for (index, code) in functionRow.enumerated() { map[0x3A + index] = code }
        let navigation: [UInt16] = [0x72, 0x73, 0x74, 0x75, 0x77, 0x79, 0x7C, 0x7B, 0x7D, 0x7E, 0x47,
                                    0x4B, 0x43, 0x4E, 0x45, 0x4C]
        for (index, code) in navigation.enumerated() { map[0x49 + index] = code }
        let keypad: [UInt16] = [0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C, 0x52, 0x41, 0x0A]
        for (index, code) in keypad.enumerated() { map[0x59 + index] = code }
        map[0x67] = 0x51
        map[0x68] = 0x69
        map[0x69] = 0x6B
        map[0x6A] = 0x71
        let modifiers: [UInt16] = [0x3B, 0x38, 0x3A, 0x37, 0x3E, 0x3C, 0x3D, 0x36]
        for (index, code) in modifiers.enumerated() { map[0xE0 + index] = code }
        return map
    }()
}

extension Modifiers {
    /// In the order macOS writes them.
    var symbols: String {
        var text = ""
        if contains(.control) { text += "⌃" }
        if contains(.option) { text += "⌥" }
        if contains(.shift) { text += "⇧" }
        if contains(.command) { text += "⌘" }
        return text
    }
}

extension KeyStroke {
    var display: String { modifiers.symbols + label }

    init(_ code: UInt16, _ modifiers: Modifiers = [], _ label: String) {
        self.init(code: code, modifiers: modifiers, label: label)
    }
}

extension KeyboardLayout {
    func label(for code: UInt16) -> String {
        if let name = MacKey.names[code] { return name }
        return keys.first { $0.code == code }?.plain.uppercased() ?? "?"
    }

    /// The key that types this character on its own, for turning "⌘R" into a position.
    func code(typing character: String) -> UInt16? {
        let wanted = character.lowercased()
        return keys.first { $0.plain.lowercased() == wanted }?.code ?? keys.first { $0.shift == character }?.code
    }

    /// Used until the Mac has sent its own.
    static let american: KeyboardLayout = {
        let rows: [(UInt16, String, String)] = [
            (0x32, "`", "~"), (0x12, "1", "!"), (0x13, "2", "@"), (0x14, "3", "#"), (0x15, "4", "$"), (0x17, "5", "%"),
            (0x16, "6", "^"), (0x1A, "7", "&"), (0x1C, "8", "*"), (0x19, "9", "("), (0x1D, "0", ")"), (0x1B, "-", "_"),
            (0x18, "=", "+"), (0x0C, "q", "Q"), (0x0D, "w", "W"), (0x0E, "e", "E"), (0x0F, "r", "R"), (0x11, "t", "T"),
            (0x10, "y", "Y"), (0x20, "u", "U"), (0x22, "i", "I"), (0x1F, "o", "O"), (0x23, "p", "P"), (0x21, "[", "{"),
            (0x1E, "]", "}"), (0x2A, "\\", "|"), (0x00, "a", "A"), (0x01, "s", "S"), (0x02, "d", "D"), (0x03, "f", "F"),
            (0x05, "g", "G"), (0x04, "h", "H"), (0x26, "j", "J"), (0x28, "k", "K"), (0x25, "l", "L"), (0x29, ";", ":"),
            (0x27, "'", "\""), (0x06, "z", "Z"), (0x07, "x", "X"), (0x08, "c", "C"), (0x09, "v", "V"), (0x0B, "b", "B"),
            (0x2D, "n", "N"), (0x2E, "m", "M"), (0x2B, ",", "<"), (0x2F, ".", ">"), (0x2C, "/", "?"),
        ]
        return KeyboardLayout(name: "U.S.", isISO: false,
                              keys: rows.map { KeyLabels(code: $0.0, plain: $0.1, shift: $0.2, option: "") })
    }()
}
