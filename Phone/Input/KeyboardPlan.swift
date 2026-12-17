import CoreGraphics

/// Which keys the on-screen Mac keyboard shows for the width it has.
struct KeyboardPlan: Equatable {
    struct Key: Equatable {
        var code: UInt16
        /// In units of one letter key.
        var width: CGFloat = 1
        /// Switches between letters and symbols instead of typing.
        var isPageKey = false
    }

    enum Page { case letters, symbols }

    var rows: [[Key]]

    init(width: CGFloat, layout: KeyboardLayout, page: Page) {
        rows = width >= 640 ? Self.full(layout) : Self.compact(layout, page: page)
    }

    private static func keys(_ codes: [UInt16]) -> [Key] { codes.map { Key(code: $0) } }

    private static func full(_ layout: KeyboardLayout) -> [[Key]] {
        let iso = layout.isISO
        return [
            [Key(code: MacKey.escape, width: 1.4)] + MacKey.functionRow.map { Key(code: $0, width: 1.05) } + [Key(code: MacKey.forwardDelete)],
            keys([iso ? MacKey.section : MacKey.grave, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D, 0x1B, 0x18])
                + [Key(code: MacKey.delete, width: 1.7)],
            [Key(code: MacKey.tab, width: 1.5)] + keys([0x0C, 0x0D, 0x0E, 0x0F, 0x11, 0x10, 0x20, 0x22, 0x1F, 0x23, 0x21, 0x1E])
                + [Key(code: iso ? MacKey.returnKey : 0x2A, width: 1.2)],
            [Key(code: MacKey.capsLock, width: 1.75)] + keys([0x00, 0x01, 0x02, 0x03, 0x05, 0x04, 0x26, 0x28, 0x25, 0x29, 0x27])
                + (iso ? [Key(code: 0x2A)] : []) + [Key(code: MacKey.returnKey, width: iso ? 0.95 : 1.95)],
            [Key(code: MacKey.shift, width: iso ? 1.25 : 2.2)] + (iso ? [Key(code: MacKey.grave)] : [])
                + keys([0x06, 0x07, 0x08, 0x09, 0x0B, 0x2D, 0x2E, 0x2B, 0x2F, 0x2C]) + [Key(code: MacKey.rightShift, width: iso ? 2.45 : 2.5)],
            [Key(code: MacKey.function), Key(code: MacKey.control, width: 1.15), Key(code: MacKey.option, width: 1.15),
             Key(code: MacKey.command, width: 1.35), Key(code: MacKey.space, width: 5.05), Key(code: MacKey.left), Key(code: MacKey.up),
             Key(code: MacKey.down), Key(code: MacKey.right)],
        ]
    }

    private static func compact(_ layout: KeyboardLayout, page: Page) -> [[Key]] {
        let numbers = keys([layout.isISO ? MacKey.section : MacKey.grave, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D])
        let bottom = [Key(code: MacKey.control, width: 1.15), Key(code: MacKey.option, width: 1.15), Key(code: MacKey.command, width: 1.35),
                      Key(code: MacKey.space, width: 3.9), Key(code: MacKey.returnKey, width: 2)]
        switch page {
        case .letters:
            // A French or German Mac keeps letters where an American one has punctuation, so look rather than assume.
            func letters(_ codes: [UInt16]) -> [Key] {
                keys(codes.filter { code in layout.keys.first { $0.code == code }?.plain.first?.isLetter == true })
            }
            return [
                numbers,
                [Key(code: MacKey.tab)] + letters([0x0C, 0x0D, 0x0E, 0x0F, 0x11, 0x10, 0x20, 0x22, 0x1F, 0x23, 0x21, 0x1E]),
                [Key(code: MacKey.capsLock, width: 1.4)] + letters([0x00, 0x01, 0x02, 0x03, 0x05, 0x04, 0x26, 0x28, 0x25, 0x29, 0x27]),
                [Key(code: MacKey.shift, width: 1.5)] + letters([0x06, 0x07, 0x08, 0x09, 0x0B, 0x2D, 0x2E, 0x2B]) + [Key(code: MacKey.delete, width: 1.5)],
                [Key(code: 0, width: 1.25, isPageKey: true)] + bottom,
            ]
        case .symbols:
            let marks: [UInt16] = [0x1B, 0x18, 0x21, 0x1E, 0x2A, 0x29, 0x27, 0x2B, 0x2F, 0x2C] + (layout.isISO ? [MacKey.grave] : [])
            return [
                numbers,
                keys(marks),
                MacKey.functionRow.map { Key(code: $0) },
                [Key(code: MacKey.shift, width: 1.5), Key(code: MacKey.escape, width: 1.2), Key(code: MacKey.left), Key(code: MacKey.down),
                 Key(code: MacKey.up), Key(code: MacKey.right), Key(code: MacKey.home), Key(code: MacKey.end), Key(code: MacKey.delete, width: 1.5)],
                [Key(code: 0, width: 1.25, isPageKey: true)] + bottom,
            ]
        }
    }

    func frames(in size: CGSize, spacing: CGFloat) -> [(key: Key, frame: CGRect)] {
        let rowHeight = (size.height - spacing * CGFloat(rows.count - 1)) / CGFloat(rows.count)
        return rows.enumerated().flatMap { index, row -> [(key: Key, frame: CGRect)] in
            let units = row.reduce(0) { $0 + $1.width }
            let unit = (size.width - spacing * CGFloat(row.count - 1)) / units
            var x: CGFloat = 0
            return row.map { key in
                defer { x += key.width * unit + spacing }
                return (key, CGRect(x: x, y: CGFloat(index) * (rowHeight + spacing), width: key.width * unit, height: rowHeight))
            }
        }
    }
}

/// Modifiers on a touch keyboard: hold them like real keys, or tap one to use it with the next key.
/// Tapping twice keeps it on until it's tapped again.
struct StickyModifiers: Equatable {
    enum Hold: Equatable { case pressed(used: Bool), next, locked }
    private(set) var active: [UInt16: Hold] = [:]

    var modifiers: Modifiers { active.keys.reduce(into: []) { $0.formUnion(MacKey.modifier(for: $1) ?? []) } }
    func isLocked(_ code: UInt16) -> Bool { active[code] == .locked }

    /// Returns true if the key has to go down on the Mac.
    mutating func down(_ code: UInt16) -> Bool {
        switch active[code] {
        case nil:
            active[code] = .pressed(used: false)
            return true
        case .next?:
            active[code] = .locked
            return false
        case .locked?, .pressed?:
            // `used` makes the coming release let go of it.
            active[code] = .pressed(used: true)
            return false
        }
    }

    /// Returns true if the key has to come up on the Mac.
    mutating func up(_ code: UInt16) -> Bool {
        switch active[code] {
        case .pressed(used: false)?:
            // Caps Lock is a switch, not something for the next key only.
            active[code] = code == MacKey.capsLock ? .locked : .next
            return false
        case .pressed(used: true)?:
            active[code] = nil
            return true
        case .next?, .locked?, nil:
            return false
        }
    }

    /// Another key was pressed. Held modifiers count as used.
    mutating func used() {
        for (code, hold) in active where hold == .pressed(used: false) { active[code] = .pressed(used: true) }
    }

    /// Another key was released. Returns the modifiers that were only meant for it.
    mutating func spent() -> [UInt16] {
        let done = active.filter { $0.value == .next }.map(\.key)
        for code in done { active[code] = nil }
        return done
    }

    mutating func clear() -> [UInt16] {
        defer { active = [:] }
        return Array(active.keys)
    }
}
