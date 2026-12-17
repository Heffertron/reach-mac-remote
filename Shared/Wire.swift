import Foundation
import CoreGraphics

/// Everything the phone and the Mac say to each other.
///
/// A link carries length-prefixed frames. Control traffic is JSON (`ClientMessage` from the phone,
/// `HostMessage` from the Mac); video, sound and file chunks are raw bytes with a small header.
enum ReachWire {
    static let version = 1
    static let defaultPort: UInt16 = 47623
    static let bonjourType = "_reach-mac._tcp"
    static let pskIdentity = "reach-v1"
    /// Nothing legitimate is bigger than this; a larger length means a broken or hostile peer.
    static let maxFrame = 24 * 1024 * 1024
    static let fileChunk = 256 * 1024
}

enum FrameKind: UInt8, Sendable {
    case message = 0
    case video = 1
    case sound = 2
    case mic = 3
    case fileChunk = 4
}

// MARK: - Handshake

enum LinkRole: String, Codable, Sendable {
    /// The live session. One at a time; a new one replaces the old.
    case control
    /// Extra links that belong to a live session, so a big video frame never delays a click.
    case video, sound
    /// Files can also arrive without a live session, from the share sheet.
    case files
    /// One question or action, then goodbye. Used by widgets, Siri and Shortcuts.
    case command
}

struct Hello: Codable, Sendable {
    var version = ReachWire.version
    var role: LinkRole
    var session: UUID
    var device: String
}

struct HostInfo: Codable, Sendable {
    var id: String
    var name: String
    var model: String
    var companionVersion: String
    var port: UInt16
    var lanHosts: [String]
    var tailscaleHosts: [String]
    var hardwareAddresses: [String]
    var isPortable: Bool
}

struct HostStatus: Codable, Sendable, Equatable {
    var locked = false
    var battery: Int?
    var charging = false
    var inputAllowed = true
    var accessibility = true
    var screenRecording = true
    var micInstalled = false
    /// A Mac app is listening through Reach Microphone right now.
    var micInUse = false
    var micLive = false
    var soundOn = false
    var virtualDisplayOn = false
    var onlyVirtual = false
    var shownDisplay: UInt32 = 0
}

// MARK: - Input

enum MouseButton: Int, Codable, Sendable { case left = 0, right = 1, middle = 2 }

enum ScrollPhase: Int, Codable, Sendable { case began, changed, ended, cancelled }

struct Modifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int
    static let shift = Modifiers(rawValue: 1)
    static let control = Modifiers(rawValue: 2)
    static let option = Modifiers(rawValue: 4)
    static let command = Modifiers(rawValue: 8)
    static let function = Modifiers(rawValue: 16)
    static let capsLock = Modifiers(rawValue: 32)
}

/// A key with its modifiers, by physical position, the way the Mac itself thinks about keys.
struct KeyStroke: Codable, Hashable, Sendable {
    var code: UInt16
    var modifiers: Modifiers
    /// How the key reads on the Mac's layout, such as "R" or "⏎".
    var label: String
}

enum MacAction: String, Codable, CaseIterable, Sendable {
    case missionControl, appWindows, showDesktop, spaceLeft, spaceRight, spotlight
    case lock, sleep, sleepDisplay, wakeDisplay
    case bringWindowHere, windowToNextDisplay
    case volumeUp, volumeDown, mute, playPause
}

// MARK: - Picture

enum VirtualSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case largerText, largeText, balanced, moreSpace
    var id: String { rawValue }
    var title: String {
        switch self {
        case .largerText: "Larger Text"
        case .largeText: "Large Text"
        case .balanced: "Balanced"
        case .moreSpace: "More Space"
        }
    }
    var size: CGSize {
        switch self {
        case .largerText: CGSize(width: 960, height: 600)
        case .largeText: CGSize(width: 1120, height: 700)
        case .balanced: CGSize(width: 1280, height: 800)
        case .moreSpace: CGSize(width: 1440, height: 900)
        }
    }
    /// The same amount of room as `size`, reshaped to fill a view with this width-to-height ratio.
    func shaped(toAspect aspect: CGFloat?) -> CGSize {
        guard let aspect, aspect.isFinite, aspect > 0 else { return size }
        let shape = min(max(aspect, 0.4), 2.6)
        // Squarer shapes get a little less room, so text on a phone held upright stays readable.
        let room = size.width * size.height * min(1, 0.72 + 0.1 * max(shape, 1 / shape))
        func snap(_ value: CGFloat) -> CGFloat { max(480, (value / 8).rounded() * 8) }
        return CGSize(width: snap((room * shape).squareRoot()), height: snap((room / shape).squareRoot()))
    }
}

struct VirtualDisplayRequest: Codable, Equatable, Sendable {
    var on: Bool
    var size: VirtualSize
    /// Width over height of the picture area on the phone, when the display should match it.
    var aspect: Double?
    /// Every window moves to the Reach Display and the Mac's own screens go dark.
    var only: Bool
    /// With `only`: the Mac's own screens stay lit and show the same picture. That's mirroring, at a size
    /// and shape that suit the phone.
    var mirrors: Bool?
}

enum PictureQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, sharp, dataSaver
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .sharp: "Sharpest"
        case .dataSaver: "Use Less Data"
        }
    }
}

struct VideoRequest: Codable, Equatable, Sendable {
    var paused: Bool
    var quality: PictureQuality
    /// The phone is on Tailscale or a VPN, so start gently.
    var remote: Bool
    /// Longest side the phone can show, in pixels.
    var maxPixels: Int
}

struct DisplayInfo: Codable, Identifiable, Hashable, Sendable {
    var id: UInt32
    var name: String
    var width: Double
    var height: Double
    var isVirtual: Bool
    var isMain: Bool
}

/// The Mac's pointer picture, drawn on the phone so it moves the moment a finger does.
struct CursorImage: Codable, Sendable {
    var png: Data
    var width: Double
    var height: Double
    var hotX: Double
    var hotY: Double
}

// MARK: - Keyboard, apps and menus

struct KeyLabels: Codable, Hashable, Sendable {
    var code: UInt16
    var plain: String
    var shift: String
    var option: String
}

struct KeyboardLayout: Codable, Equatable, Sendable {
    var name: String
    /// An extra key beside left Shift and a tall Return, as on British and European Macs.
    var isISO: Bool
    var keys: [KeyLabels]
}

struct AppKey: Codable, Hashable, Identifiable, Sendable {
    var title: String
    var stroke: KeyStroke?
    /// For commands without a shortcut: the menu titles that lead to them.
    var menuPath: [String]?
    var symbol: String?
    var id: String { title + (menuPath?.joined(separator: "›") ?? "") + "\(stroke?.code ?? 999)-\(stroke?.modifiers.rawValue ?? 0)" }
}

struct MacApp: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var icon: Data?
    var running: Bool
}

struct FrontApp: Codable, Sendable {
    var app: MacApp
    var keys: [AppKey]
}

struct MenuCommand: Codable, Identifiable, Hashable, Sendable {
    var path: [String]
    var stroke: KeyStroke?
    var enabled: Bool
    var id: String { path.joined(separator: "›") }
    var title: String { path.last ?? "" }
    var place: String { path.dropLast().joined(separator: " › ") }
}

enum ClipboardItem: Codable, Equatable, Sendable {
    case text(String)
    case image(Data)
}

struct FileHeader: Codable, Sendable {
    var name: String
    var size: Int64
}

// MARK: - Messages

enum ClientMessage: Codable, Sendable {
    case hello(Hello)
    case ping(Double)
    case move(seq: Int, dx: Double, dy: Double)
    /// 0…1 across the display being shown.
    case moveTo(seq: Int, x: Double, y: Double)
    case button(MouseButton, down: Bool)
    /// Apple Pencil force, 0…1, for the drag in progress.
    case pressure(Double)
    case click(MouseButton)
    /// Points, plus the speed in points a second when the fingers lift, so the Mac can coast.
    case scroll(dx: Double, dy: Double, phase: ScrollPhase)
    case key(code: UInt16, down: Bool, modifiers: Modifiers)
    case stroke(KeyStroke)
    case type(delete: Int, insert: String)
    case releaseAll
    case action(MacAction)
    case selectDisplay(UInt32)
    case virtualDisplay(VirtualDisplayRequest)
    case video(VideoRequest)
    case ack(UInt32)
    case keyframe
    case sound(Bool)
    case mic(Bool)
    case clipboard(ClipboardItem, paste: Bool)
    case menuRequest
    case runMenu([String])
    case appsRequest
    case openApp(String)
    case unlock(String)
    case fileBegin(FileHeader)
    case fileEnd
    case filesDone(paste: Bool)
    case goodbye
}

enum HostMessage: Codable, Sendable {
    case welcome(HostInfo, HostStatus)
    case denied(String)
    case status(HostStatus)
    case info(HostInfo)
    case displays([DisplayInfo])
    case layout(KeyboardLayout)
    /// Where the pointer is on the shown display (0…1) and the last move the Mac has applied.
    case pointer(seq: Int, x: Double, y: Double, inside: Bool)
    case cursor(CursorImage?)
    case frontApp(FrontApp)
    case menu([MenuCommand])
    case apps([MacApp])
    case textFocus(Bool)
    case clipboard(ClipboardItem)
    case pong(Double)
    case note(String)
    case unlocked(Bool)
    case filesReceived(Int)
    case done(Bool, String)
    case goodbye(String)
}

// MARK: - Binary frames

/// One compressed picture. The layout is fixed so both ends can read it without copying twice.
struct VideoFrame: Sendable {
    var sequence: UInt32
    var isKey: Bool
    var width: Int
    var height: Int
    /// HEVC parameter sets, present on key frames only.
    var parameterSets: [Data]
    var payload: Data

    func encoded() -> Data {
        var out = Data(capacity: payload.count + 64)
        out.appendInteger(sequence)
        out.append(isKey ? 1 : 0)
        out.appendInteger(UInt16(width))
        out.appendInteger(UInt16(height))
        out.append(UInt8(parameterSets.count))
        for set in parameterSets {
            out.appendInteger(UInt16(set.count))
            out.append(set)
        }
        out.append(payload)
        return out
    }

    init(sequence: UInt32, isKey: Bool, width: Int, height: Int, parameterSets: [Data], payload: Data) {
        self.sequence = sequence
        self.isKey = isKey
        self.width = width
        self.height = height
        self.parameterSets = parameterSets
        self.payload = payload
    }

    init?(_ data: Data) {
        var reader = ByteReader(data)
        guard let sequence: UInt32 = reader.integer(), let key = reader.byte(),
              let width: UInt16 = reader.integer(), let height: UInt16 = reader.integer(),
              let count = reader.byte() else { return nil }
        var sets: [Data] = []
        for _ in 0..<count {
            guard let length: UInt16 = reader.integer(), let set = reader.take(Int(length)) else { return nil }
            sets.append(set)
        }
        self.init(sequence: sequence, isKey: key == 1, width: Int(width), height: Int(height),
                  parameterSets: sets, payload: reader.rest())
    }
}

struct ByteReader {
    private let data: Data
    private var offset: Int
    init(_ data: Data) { self.data = data; offset = data.startIndex }

    mutating func byte() -> UInt8? {
        guard offset < data.endIndex else { return nil }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func integer<T: FixedWidthInteger>() -> T? {
        let size = MemoryLayout<T>.size
        guard data.endIndex - offset >= size else { return nil }
        var value: T = 0
        for index in 0..<size { value = value << 8 | T(truncatingIfNeeded: data[offset + index]) }
        offset += size
        return value
    }

    mutating func take(_ count: Int) -> Data? {
        guard count >= 0, data.endIndex - offset >= count else { return nil }
        defer { offset += count }
        return data.subdata(in: offset..<offset + count)
    }

    func rest() -> Data { data.subdata(in: offset..<data.endIndex) }
}

extension Data {
    mutating func appendInteger<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL text: String) {
        var text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        self.init(base64Encoded: text)
    }
}
