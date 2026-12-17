import Network
import SwiftUI
import VisionKit

/// What people see before they've paired anything.
struct WelcomeView: View {
    @State private var pairing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "macbook.and.iphone").font(.system(size: 54, weight: .light)).foregroundStyle(.reach)
                    Text("Your Mac, from here").font(.largeTitle.bold())
                    Text("See its screen, use its pointer and keyboard, and talk to it, at home or away.").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 18) {
                    step(1, "Open Reach Companion on your Mac", "Turn on the two permissions it asks for.")
                    step(2, "Scan the code it shows", "Both need to be on the same Wi-Fi this first time.")
                    step(3, "For away from home, turn on Tailscale", "On this device and on your Mac, signed in to the same account.")
                }
                Button { pairing = true } label: { Label("Scan Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.extraLarge)
            }
            .frame(maxWidth: 480)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .sheet(isPresented: $pairing) {
            NavigationStack {
                PairingView { pairing = false }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { pairing = false } } }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)").font(.headline.monospacedDigit()).foregroundStyle(.reach).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PairingView: View {
    @Environment(MacSession.self) private var session
    @Environment(MacLid.self) private var lid
    var done: () -> Void
    @State private var byHand = false
    @State private var cameraDenied = false
    @State private var unknownCode = false

    var body: some View {
        Group {
            if byHand || !DataScannerViewController.isSupported {
                ManualPairing { pair($0) }
            } else if cameraDenied {
                ContentUnavailableView {
                    Label("Reach Can’t Use the Camera", systemImage: "camera")
                } description: { Text("Allow it in Settings, or enter the details yourself.") } actions: {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(.glassProminent)
                }
            } else {
                CodeScanner { text in
                    if let code = PairingCode(scanned: text) { pair(code) } else { unknownCode = true }
                }
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) {
                    Text(unknownCode ? "That isn’t a Reach code. It’s in Reach Companion on your Mac." : "Point at the code in Reach Companion on your Mac.")
                        .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 12).glassEffect(.regular, in: .capsule).padding(24)
                }
            }
        }
        .navigationTitle("Pair a Mac")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if DataScannerViewController.isSupported {
                ToolbarItem(placement: .primaryAction) {
                    Button(byHand ? "Scan Code" : "Enter by Hand", systemImage: byHand ? "qrcode.viewfinder" : "keyboard") { byHand.toggle() }
                }
            }
        }
        .onAppear { lid.isScanning = true }
        .onDisappear { lid.isScanning = false }
        .task { cameraDenied = !(await AVCaptureDeviceAccess.request()) }
    }

    private func pair(_ code: PairingCode) {
        done()
        session.pair(code)
    }
}

import AVFoundation
private enum AVCaptureDeviceAccess {
    static func request() async -> Bool { await AVCaptureDevice.requestAccess(for: .video) }
}

private struct CodeScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                                isHighFrameRateTrackingEnabled: false, isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        private var last = ""
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in added {
                guard let text = code.payloadStringValue, text != last else { continue }
                last = text
                onCode(text)
                return
            }
        }
    }
}

/// For when the camera can't see the Mac: the address and key, as shown in Reach Companion.
private struct ManualPairing: View {
    var onPair: (PairingCode) -> Void
    @State private var address = ""
    @State private var key = ""
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address).keyboardType(.numbersAndPunctuation)
                TextField("Key", text: $key, axis: .vertical).lineLimit(2...5).font(.body.monospaced())
            } footer: { Text(problem ?? "In Reach Companion on your Mac, open “Can’t scan? Show pairing details” to see both. The address is called Host there.") }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(working ? "Connecting…" : "Pair") { pair() }.disabled(address.isEmpty || key.isEmpty || working)
        }
    }

    private func pair() {
        guard let bytes = PairingKey.parse(key) else {
            problem = "That key isn’t complete. It has 64 letters and numbers."
            return
        }
        let parts = address.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard let host = parts.first.map(String.init) else { return }
        let port = parts.count == 2 ? UInt16(parts[1]) ?? ReachWire.defaultPort : ReachWire.defaultPort
        working = true
        Task {
            defer { working = false }
            let temporary = PairedMac(PairingCode(id: "new", name: "", model: "", key: bytes, port: port, hosts: [host], tailscale: [], hardwareAddresses: []))
            guard let info = await introduce(temporary) else {
                problem = "No answer from \(host). Check the address and key, and that both devices are on the same Wi-Fi."
                return
            }
            onPair(PairingCode(id: info.id, name: info.name, model: info.model, key: bytes, port: info.port,
                               hosts: info.lanHosts.isEmpty ? [host] : info.lanHosts, tailscale: info.tailscaleHosts, hardwareAddresses: info.hardwareAddresses))
        }
    }

    /// Asks the Mac who it is, since its name and other addresses aren't typed by hand.
    private func introduce(_ mac: PairedMac) async -> HostInfo? {
        guard let (link, _) = try? await MacConnector.connect(to: mac, label: "introduce", timeout: 8) else { return nil }
        defer { link.close() }
        let answers = AsyncStream<HostInfo> { continuation in
            link.queue.async {
                link.onFrame = { kind, data in
                    if kind == .message, case .welcome(let info, _)? = try? JSONDecoder().decode(HostMessage.self, from: data) { continuation.yield(info) }
                }
                link.onClose = { _ in continuation.finish() }
                link.queue.asyncAfter(deadline: .now() + 5) { continuation.finish() }
            }
        }
        link.send(ClientMessage.hello(Hello(role: .command, session: UUID(), device: QuickCommand.deviceName)))
        for await info in answers { return info }
        return nil
    }
}
