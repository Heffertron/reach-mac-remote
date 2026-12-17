import Network
import SwiftUI

struct MacsView: View {
    @Environment(MacSession.self) private var session
    @State private var pairing = false
    @State private var forgetting: PairedMac?

    var body: some View {
        List {
            Section {
                ForEach(session.macs) { mac in
                    NavigationLink { MacDetail(mac: mac) } label: {
                        Label {
                            Text(mac.name)
                            Text(mac.id == session.mac?.id && session.isConnected ? "Connected by \(session.route.rawValue)" : mac.routes).foregroundStyle(.secondary)
                        } icon: { Image(systemName: mac.symbol) }
                    }
                    .swipeActions { Button("Forget", systemImage: "trash", role: .destructive) { forgetting = mac } }
                }
            }
            Section { Button("Pair Another Mac", systemImage: "qrcode.viewfinder") { pairing = true } }
        }
        .navigationTitle("Your Macs")
        .sheet(isPresented: $pairing) {
            NavigationStack {
                PairingView { pairing = false }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { pairing = false } } }
            }
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "")?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) { if let forgetting { session.forget(forgetting) } }
        } message: { Text("You’ll need its code to connect again. Its saved password is erased too.") }
    }
}

private struct MacDetail: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    var mac: PairedMac
    @State private var address = ""
    @State private var result: String?
    @State private var testing = false

    private var current: PairedMac { session.macs.first { $0.id == mac.id } ?? mac }

    var body: some View {
        Form {
            Section {
                if session.mac?.id == mac.id, session.isConnected {
                    Button("Disconnect") { session.disconnect() }
                } else {
                    Button("Connect") { session.connect(to: current) }
                }
                NavigationLink("Check Connection") { ConnectionCheck(mac: current) }
                NavigationLink("Unlock with \(UnlockStore.biometryName)") { UnlockPasswordView(mac: current) }
            }
            Section {
                LabeledContent("On Your Network", value: current.hosts.first ?? "Unknown")
                LabeledContent("Tailscale", value: current.tailscaleHosts.first ?? "Not set up")
            } footer: {
                if current.tailscaleHosts.isEmpty { Text("To connect away from home, turn on Tailscale on this device and on your Mac, then connect once at home.") }
            }
            Section {
                TextField("Address, such as 192.168.1.20", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
                Button(testing ? "Testing…" : "Test") { test() }.disabled(address.isEmpty || testing)
                Button("Save") {
                    session.setVPN(address.isEmpty ? nil : address, for: mac)
                    result = address.isEmpty ? "Removed." : "Saved."
                }
                .disabled(address == current.vpnHost ?? "")
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Your Own VPN") } footer: {
                Text("If you connect home with your own VPN, put your Mac’s address on your home network here.")
            }
        }
        .navigationTitle(current.name)
        .onAppear { address = current.vpnHost ?? "" }
    }

    private func test() {
        testing = true
        result = nil
        Task {
            let outcome = await RoadTest.run(.hostPort(host: .init(address), port: .init(rawValue: mac.port) ?? 47623), key: mac.key)
            result = outcome.message
            testing = false
        }
    }
}

/// Tries one way to the Mac and says how it went.
enum RoadTest {
    enum Outcome: Equatable, Sendable {
        case answered(Double)
        case wrongKey
        case silent

        var message: String {
            switch self {
            case .answered(let time): "Answered in \(Int((time * 1000).rounded())) ms."
            case .wrongKey: "A Mac answered, but this pairing doesn’t match it."
            case .silent: "No answer."
            }
        }
        var worked: Bool { if case .answered = self { true } else { false } }
    }

    static func run(_ endpoint: NWEndpoint, key: Data, seconds: Double = 5) async -> Outcome {
        let link = Link(to: endpoint, key: key, label: "check")
        let start = CACurrentMediaTime()
        let stream = AsyncStream<Outcome> { continuation in
            var refused = false
            link.onReady = { continuation.yield(.answered(CACurrentMediaTime() - start)); continuation.finish() }
            link.onWaiting = { if case .tls = $0 { refused = true } }
            link.onClose = { error in
                if case .tls? = error { refused = true }
                continuation.yield(refused ? .wrongKey : .silent)
                continuation.finish()
            }
            link.queue.asyncAfter(deadline: .now() + seconds) { continuation.yield(refused ? .wrongKey : .silent); continuation.finish() }
            link.start()
        }
        var result = Outcome.silent
        for await outcome in stream { result = outcome; break }
        link.close()
        return result
    }
}

struct ConnectionCheck: View {
    var mac: PairedMac
    private struct Road: Identifiable { var id: String; var detail: String; var endpoint: NWEndpoint; var help: String }
    @State private var results: [String: RoadTest.Outcome] = [:]
    @State private var run = 0

    private var roads: [Road] {
        let port = NWEndpoint.Port(rawValue: mac.port) ?? 47623
        var roads = [Road(id: "Finding it on this network", detail: "Bonjour", endpoint: .service(name: mac.id, type: ReachWire.bonjourType, domain: "local.", interface: nil),
                          help: "Both need to be on the same Wi-Fi. Check Local Network for Reach in Settings › Privacy & Security, and that Reach Companion is open on your Mac.")]
        roads += mac.hosts.map { Road(id: "Same Wi-Fi \($0)", detail: $0, endpoint: .hostPort(host: .init($0), port: port), help: "Normal when you’re somewhere else.") }
        roads += mac.tailscaleHosts.map { Road(id: "Tailscale \($0)", detail: $0, endpoint: .hostPort(host: .init($0), port: port), help: "Open Tailscale here and on your Mac and check both are connected.") }
        if let vpn = mac.vpnHost { roads.append(Road(id: "Your VPN", detail: vpn, endpoint: .hostPort(host: .init(vpn), port: port), help: "Turn your VPN on, and check the address.")) }
        return roads
    }

    var body: some View {
        List {
            Section {
                ForEach(roads) { road in
                    Label {
                        Text(road.id.replacingOccurrences(of: " " + road.detail, with: ""))
                        Text(results[road.id].map { $0.worked ? "\(road.detail). \($0.message)" : "\(road.detail). \($0.message) \(road.help)" } ?? "Checking…").foregroundStyle(.secondary)
                    } icon: {
                        switch results[road.id] {
                        case nil: ProgressView()
                        case .answered?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.reach)
                        default: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: { Text("Reach only needs one of these. It tries them all at once and takes the quickest.") }
            if mac.tailscaleHosts.isEmpty {
                Section("Away from Home") { Text("This Mac has no Tailscale address yet. Turn on Tailscale on your Mac, then connect once on the same Wi-Fi so Reach can learn it.").font(.footnote) }
            }
            Button("Check Again", systemImage: "arrow.clockwise") { run += 1 }
        }
        .navigationTitle("Check Connection")
        .task(id: run) {
            results = [:]
            await withTaskGroup(of: (String, RoadTest.Outcome).self) { group in
                for road in roads { group.addTask { (road.id, await RoadTest.run(road.endpoint, key: mac.key)) } }
                for await (id, outcome) in group { results[id] = outcome }
            }
        }
    }
}
