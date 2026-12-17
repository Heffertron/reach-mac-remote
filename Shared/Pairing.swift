import Foundation

/// What the Mac's QR code holds.
struct PairingCode: Codable, Sendable {
    var id: String
    var name: String
    var model: String
    var key: Data
    var port: UInt16
    var hosts: [String]
    var tailscale: [String]
    var hardwareAddresses: [String]

    var url: URL {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return URL(string: "reach://pair?c=\(data.base64URL)")!
    }

    init(id: String, name: String, model: String, key: Data, port: UInt16,
         hosts: [String], tailscale: [String], hardwareAddresses: [String]) {
        self.id = id
        self.name = name
        self.model = model
        self.key = key
        self.port = port
        self.hosts = hosts
        self.tailscale = tailscale
        self.hardwareAddresses = hardwareAddresses
    }

    init?(scanned text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "reach", parts.host == "pair",
              let value = parts.queryItems?.first(where: { $0.name == "c" })?.value,
              let data = Data(base64URL: value),
              let code = try? JSONDecoder().decode(PairingCode.self, from: data),
              code.key.count == 32 else { return nil }
        self = code
    }
}

enum PairingKey {
    static func make() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return Data(bytes)
    }

    /// The key as typed by hand: groups of four, without characters that look alike.
    static func readable(_ key: Data) -> String {
        let text = key.map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: text.count, by: 4).map { start in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<text.index(from, offsetBy: 4)])
        }.joined(separator: "-")
    }

    static func parse(_ text: String) -> Data? {
        let digits = text.uppercased().filter(\.isHexDigit)
        guard digits.count == 64 else { return nil }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
