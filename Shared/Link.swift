import Foundation
import Network
import Security

/// One encrypted connection between the phone and the Mac.
///
/// The security is TLS 1.2 with a 256-bit key that only ever travels inside the pairing code.
/// A peer without that key can't finish the handshake, so `ready` already means "this is the right Mac".
/// The ECDHE suite adds forward secrecy: an old recording stays unreadable even if the key leaks later.
final class Link: @unchecked Sendable {
    let connection: NWConnection
    let queue: DispatchQueue

    /// Called on `queue`.
    var onFrame: ((FrameKind, Data) -> Void)?
    var onReady: (() -> Void)?
    var onWaiting: ((NWError) -> Void)?
    var onClose: ((NWError?) -> Void)?

    private var closed = false
    private let encoder = JSONEncoder()

    init(_ connection: NWConnection, label: String) {
        self.connection = connection
        queue = DispatchQueue(label: "reach.link.\(label)", qos: .userInteractive)
    }

    convenience init(to endpoint: NWEndpoint, key: Data, label: String) {
        self.init(NWConnection(to: endpoint, using: Link.parameters(key: key)), label: label)
    }

    static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(ReachWire.pskIdentity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(security, secret as __DispatchData, identity as __DispatchData)
        // TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256. There's no named constant, but the stack supports it.
        if let suite = tls_ciphersuite_t(rawValue: 0xCCAC) {
            sec_protocol_options_append_tls_ciphersuite(security, suite)
        }
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12)
        // A resumed session skips the key check, so a device could carry on after its pairing was reset.
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_tls_tickets_enabled(security, false)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 12
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.serviceClass = .responsiveData
        parameters.includePeerToPeer = false
        return parameters
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                onReady?()
                receiveHeader()
            case .waiting(let error):
                onWaiting?(error)
            case .failed(let error):
                finish(error)
            case .cancelled:
                finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func close() {
        connection.cancel()
    }

    /// Sends anything already queued, then closes.
    func closeAfterSending() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 0.4) { self?.connection.cancel() }
        })
    }

    private func finish(_ error: NWError?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        let handler = onClose
        onFrame = nil
        onReady = nil
        onWaiting = nil
        onClose = nil
        handler?(error)
    }

    // MARK: Sending

    func send(_ kind: FrameKind, _ payload: Data, completion: ((NWError?) -> Void)? = nil) {
        var frame = Data(capacity: payload.count + 5)
        frame.appendInteger(UInt32(payload.count))
        frame.append(kind.rawValue)
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { completion?($0) })
    }

    func send(_ message: ClientMessage) { sendJSON(message) }
    func send(_ message: HostMessage) { sendJSON(message) }

    private func sendJSON(_ value: some Encodable) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        send(.message, data)
    }

    /// Waits until the bytes have left for the network stack, so a big file never piles up in memory.
    func sendAndWait(_ kind: FrameKind, _ payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(kind, payload) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    // MARK: Receiving

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, _, error in
            guard let self else { return }
            guard error == nil, let data, data.count == 5 else { return finish(error) }
            var reader = ByteReader(data)
            let length: UInt32 = reader.integer() ?? 0
            let kind = FrameKind(rawValue: reader.byte() ?? 255)
            guard length <= ReachWire.maxFrame else { return finish(nil) }
            if length == 0 {
                if let kind { onFrame?(kind, Data()) }
                return receiveHeader()
            }
            receiveBody(kind: kind, length: Int(length))
        }
    }

    private func receiveBody(kind: FrameKind?, length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard error == nil, let data, data.count == length else { return finish(error) }
            if let kind { onFrame?(kind, data) }
            receiveHeader()
        }
    }

    /// The address at the far end, once connected.
    var remoteHost: NWEndpoint.Host? {
        if case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint { return host }
        if case .hostPort(let host, _) = connection.endpoint { return host }
        return nil
    }
}

// MARK: - Addresses

enum AddressKind: Sendable {
    case local, tailscale, publicInternet

    /// Reach only ever talks over private networks, so a forwarded port can't expose the Mac.
    init(_ host: NWEndpoint.Host) {
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            self = AddressKind(ipv4: bytes)
        case .ipv6(let address):
            let bytes = [UInt8](address.rawValue)
            if let mapped = address.asIPv4 { self = AddressKind(ipv4: [UInt8](mapped.rawValue)) }
            else if bytes.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]) { self = .tailscale }
            else if address.isLinkLocal || address.isLoopback || bytes[0] & 0xFE == 0xFC { self = .local }
            else { self = .publicInternet }
        case .name(let name, _):
            self = name.hasSuffix(".ts.net") ? .tailscale : name.hasSuffix(".local") ? .local : .publicInternet
        @unknown default:
            self = .publicInternet
        }
    }

    init(ipv4 bytes: [UInt8]) {
        switch (bytes[0], bytes[1]) {
        case (100, 64...127): self = .tailscale
        case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): self = .local
        default: self = .publicInternet
        }
    }
}
