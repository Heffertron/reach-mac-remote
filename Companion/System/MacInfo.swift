import AppKit
import IOKit.ps
import SystemConfiguration

/// Facts about this Mac and its networks.
enum MacInfo {
    static var name: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }

    static var model: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    struct Networks: Equatable {
        var lan: [String] = []
        var tailscale: [String] = []
        var hardware: [String] = []
    }

    static func networks() -> Networks {
        var found = Networks()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return found }
        defer { freeifaddrs(list) }
        var item = list
        while let current = item {
            defer { item = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = current.pointee.ifa_addr else { continue }
            let name = String(cString: current.pointee.ifa_name)
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                let bytes = withUnsafeBytes(of: value) { Array($0) }
                let text = bytes.map(String.init).joined(separator: ".")
                switch AddressKind(ipv4: bytes) {
                case .tailscale: found.tailscale.append(text)
                case .local where name.hasPrefix("en") && bytes[0] != 169: found.lan.append(text)
                default: break
                }
            case AF_LINK where name.hasPrefix("en"):
                let mac = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link -> String? in
                    guard link.pointee.sdl_alen == 6 else { return nil }
                    let start = Int(link.pointee.sdl_nlen)
                    return withUnsafePointer(to: &link.pointee.sdl_data) {
                        $0.withMemoryRebound(to: UInt8.self, capacity: start + 6) { bytes in
                            (0..<6).map { String(format: "%02x", bytes[start + $0]) }.joined(separator: ":")
                        }
                    }
                }
                if let mac, mac != "00:00:00:00:00:00", name == "en0" || name == "en1" { found.hardware.append(mac) }
            default:
                break
            }
        }
        return found
    }

    static func battery() -> (level: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let level = details[kIOPSCurrentCapacityKey] as? Int else { continue }
            return (level, details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

/// Keeps the Mac reachable while it shares.
@MainActor
final class KeepAwake {
    private var system: IOPMAssertionID = 0
    private var display: IOPMAssertionID = 0

    func set(system wantSystem: Bool, display wantDisplay: Bool) {
        update(&system, wantSystem, kIOPMAssertPreventUserIdleSystemSleep, "Reach is sharing this Mac")
        update(&display, wantDisplay, kIOPMAssertPreventUserIdleDisplaySleep, "Reach is showing this Mac’s screen")
    }

    private func update(_ id: inout IOPMAssertionID, _ wanted: Bool, _ type: String, _ reason: String) {
        if wanted, id == 0 {
            IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        } else if !wanted, id != 0 {
            IOPMAssertionRelease(id)
            id = 0
        }
    }

    /// Turns the screen on, as if someone had touched the trackpad.
    static func wakeDisplay() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Reach woke this Mac" as CFString, kIOPMUserActiveLocal, &id)
    }
}
