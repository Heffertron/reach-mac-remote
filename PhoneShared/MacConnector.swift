import Foundation
import Network

enum Route: String, Codable, Sendable {
    case wifi = "Same Wi-Fi"
    case tailscale = "Tailscale"
    case vpn = "Your VPN"
    var isRemote: Bool { self != .wifi }
}

enum ConnectProblem: Error, Equatable, Sendable {
    case unreachable
    case pairingChanged
    case localNetworkDenied
    case refused(String)

    var title: String {
        switch self {
        case .unreachable: "Your Mac Isn’t Answering"
        case .pairingChanged: "Pair This Mac Again"
        case .localNetworkDenied: "Reach Can’t See Your Network"
        case .refused: "Your Mac Said No"
        }
    }

    var advice: String {
        switch self {
        case .unreachable: "It may be asleep, or not sharing. Away from home, check that Tailscale is on here and on your Mac."
        case .pairingChanged: "The pairing on your Mac was reset. Scan its new code to connect."
        case .localNetworkDenied: "Turn on Local Network for Reach in Settings › Privacy & Security."
        case .refused(let reason): reason
        }
    }
}

/// Finds the quickest way to a Mac by trying every address it's known by at once. The first that
/// completes the encrypted handshake wins, which also proves it's the right Mac.
enum MacConnector {
    static func endpoints(for mac: PairedMac) -> [(endpoint: NWEndpoint, delay: Double)] {
        let port = NWEndpoint.Port(rawValue: mac.port) ?? NWEndpoint.Port(rawValue: ReachWire.defaultPort)!
        var list: [(NWEndpoint, Double)] = [
            (.service(name: mac.id, type: ReachWire.bonjourType, domain: "local.", interface: nil), 0),
        ]
        list += mac.hosts.map { (.hostPort(host: .init($0), port: port), 0) }
        if let vpn = mac.vpnHost, !mac.hosts.contains(vpn) { list.append((.hostPort(host: .init(vpn), port: port), 0)) }
        // A small head start for the local network, since Tailscale answers at home too and is a little slower.
        list += mac.tailscaleHosts.map { (.hostPort(host: .init($0), port: port), 0.3) }
        return list
    }

    static func connect(to mac: PairedMac, label: String, timeout: Double = 10) async throws -> (link: Link, route: Route) {
        let race = Race(endpoints(for: mac), key: mac.key, label: label)
        let link = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.run(timeout: timeout, $0) }
        } onCancel: {
            race.cancel()
        }
        return (link, route(of: link, mac: mac))
    }

    private static func route(of link: Link, mac: PairedMac) -> Route {
        guard let host = link.remoteHost else { return .wifi }
        if case .tailscale = AddressKind(host) { return .tailscale }
        let path = link.connection.currentPath
        if path?.usesInterfaceType(.other) == true || path?.usesInterfaceType(.cellular) == true { return .vpn }
        return .wifi
    }

    private final class Race: @unchecked Sendable {
        private let queue = DispatchQueue(label: "reach.race")
        private let entries: [(link: Link, delay: Double)]
        private var continuation: CheckedContinuation<Link, Error>?
        private var finished = false
        private var running = 0
        private var problem: ConnectProblem = .unreachable

        init(_ endpoints: [(endpoint: NWEndpoint, delay: Double)], key: Data, label: String) {
            entries = endpoints.map { (Link(to: $0.endpoint, key: key, label: label), $0.delay) }
        }

        func run(timeout: Double, _ continuation: CheckedContinuation<Link, Error>) {
            queue.async { [self] in
                guard !finished else { return continuation.resume(throwing: CancellationError()) }
                self.continuation = continuation
                running = entries.count
                for (link, delay) in entries {
                    link.onReady = { [weak self, weak link] in
                        guard let self, let link else { return }
                        queue.async { self.finish(.success(link)) }
                    }
                    link.onWaiting = { [weak self] error in self?.queue.async { self?.learn(error) } }
                    link.onClose = { [weak self] error in
                        self?.queue.async {
                            guard let self else { return }
                            if let error { self.learn(error) }
                            self.running -= 1
                            if self.running == 0 { self.finish(.failure(self.problem)) }
                        }
                    }
                    queue.asyncAfter(deadline: .now() + delay) { if !self.finished { link.start() } }
                }
                queue.asyncAfter(deadline: .now() + timeout) { self.finish(.failure(self.problem)) }
            }
        }

        func cancel() { queue.async { self.finish(.failure(CancellationError())) } }

        private func learn(_ error: NWError) {
            switch error {
            case .tls: problem = .pairingChanged
            case .dns(let code) where code == -65570: if problem == .unreachable { problem = .localNetworkDenied }
            default: break
            }
        }

        private func finish(_ result: Result<Link, Error>) {
            guard !finished else { return }
            finished = true
            let winner = try? result.get()
            for (link, _) in entries where link !== winner {
                link.onClose = nil
                link.close()
            }
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    /// A MacBook or desktop that's asleep still listens for this, if it's allowed to wake for the network.
    static func sendWakePacket(to mac: PairedMac) {
        for address in mac.hardwareAddresses {
            let bytes = address.split(separator: ":").compactMap { UInt8($0, radix: 16) }
            guard bytes.count == 6 else { continue }
            var packet = Data(repeating: 0xFF, count: 6)
            for _ in 0..<16 { packet.append(contentsOf: bytes) }
            for host in mac.hosts + [mac.vpnHost].compactMap(\.self) {
                let connection = NWConnection(host: .init(host), port: 9, using: .udp)
                connection.start(queue: .global())
                connection.send(content: packet, completion: .contentProcessed { _ in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { connection.cancel() }
                })
            }
        }
    }
}
