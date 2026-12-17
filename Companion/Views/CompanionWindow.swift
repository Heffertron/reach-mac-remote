import CoreImage.CIFilterBuiltins
import SwiftUI

struct CompanionWindow: View {
    enum Pane: String, CaseIterable, Identifiable {
        case connection = "Connection", display = "Display & Sound", security = "Security", general = "General"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .connection: "qrcode"
            case .display: "display"
            case .security: "lock.shield"
            case .general: "gearshape"
            }
        }
    }

    @Environment(CompanionModel.self) private var model
    @State private var pane: Pane = .connection

    var body: some View {
        @Bindable var model = model
        TabView(selection: $pane) {
            ForEach(Pane.allCases) { pane in
                Tab(pane.rawValue, systemImage: pane.symbol, value: pane) {
                    Group {
                        switch pane {
                        case .connection: ConnectionPane()
                        case .display: DisplaySoundPane()
                        case .security: SecurityPane()
                        case .general: GeneralPane()
                        }
                    }
                    .formStyle(.grouped)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .frame(width: 720, height: 560)
        // An app without a Dock icon opens behind everything otherwise.
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
        .alert("Something Went Wrong", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.problem ?? "")
        }
    }
}

// MARK: - Connection

private struct ConnectionPane: View {
    @Environment(CompanionModel.self) private var model
    @Environment(HostServer.self) private var server
    @Environment(HostSettings.self) private var settings
    @State private var away = false
    @State private var showDetails = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            if !model.hasScreenRecording || !model.hasAccessibility { PermissionRows(title: "Allow These First") }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline).font(.headline)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if server.connectedDevice != nil { Button("Disconnect") { server.disconnect() } }
                    Button(server.isSharing ? "Stop Sharing" : "Start Sharing") { model.toggleSharing() }
                        .buttonStyle(.borderedProminent)
                }
                Toggle("Allow remote keyboard and pointer input", isOn: $settings.allowInput)
                    .onChange(of: settings.allowInput) { server.injector.setAllowed(settings.allowInput) }
            }

            if server.isSharing {
                Section("Pair Your iPhone or iPad") {
                    Picker("Where", selection: $away) {
                        Text("Same Wi-Fi").tag(false)
                        Text("Anywhere with Tailscale").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if away, server.networks.tailscale.isEmpty {
                        TailscaleSteps()
                    } else {
                        HStack(spacing: 20) {
                            QRCode(text: model.pairingCode.url.absoluteString)
                                .frame(width: 190, height: 190)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Open Reach on your phone, tap **Scan Code**, and point the camera at this code.")
                                Text(server.networks.tailscale.isEmpty
                                     ? "This code works on this Wi-Fi network. Turn on Tailscale on this Mac to use Reach away from home too."
                                     : "Tailscale is on, so this one code works both here and away from home.")
                                    .foregroundStyle(.secondary)
                                Text("Anyone who scans it can control this Mac, so keep it private.")
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        DisclosureGroup("Can’t scan? Show pairing details", isExpanded: $showDetails) {
                            LabeledContent("Host") {
                                Text((away ? server.networks.tailscale : server.networks.lan).joined(separator: "\n")).textSelection(.enabled)
                            }
                            LabeledContent("Port") { Text(String(server.port)).textSelection(.enabled) }
                            LabeledContent("Pairing Key") {
                                Text(model.readableKey).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }

    private var headline: String {
        if let device = server.connectedDevice { return "\(device) is connected" }
        switch server.state {
        case .off: return "Not Sharing"
        case .starting: return "Starting…"
        case .ready: return "Ready to Connect"
        case .failed: return "Couldn’t Start Sharing"
        }
    }

    private var detail: String {
        if case .failed(let reason) = server.state { return reason }
        if server.connectedDevice != nil { return "It can see this Mac’s screen\(settings.allowInput ? " and control it" : "")." }
        return server.isSharing ? "Your paired devices can connect to this Mac." : "Nobody can see or control this Mac."
    }
}

private struct TailscaleSteps: View {
    @Environment(HostServer.self) private var server

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tailscale Isn’t On").font(.headline)
            Text("1. Open Tailscale on this Mac and connect it.")
            Text("2. Install Tailscale on your iPhone and sign in to the same account.")
            Text("3. Come back here and scan the code.")
            HStack {
                Button("Open Tailscale") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macsys")
                        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.tailscale.ipn.macos") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    } else if let url = URL(string: "https://tailscale.com/download/mac") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Check Again") { server.refreshNetworks() }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .padding(10)
                .background(.white, in: .rect(cornerRadius: 12))
                .accessibilityLabel("Pairing code")
        }
    }

    private static func make(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: .init(width: output.extent.width, height: output.extent.height))
    }
}

private struct PermissionRows: View {
    @Environment(CompanionModel.self) private var model
    let title: String

    var body: some View {
        Section(title) {
            row("Screen Recording", "So your phone can see this Mac’s screen and hear its sound.",
                allowed: model.hasScreenRecording, ask: model.askForScreenRecording)
            row("Accessibility", "So your phone can move the pointer, click and type.",
                allowed: model.hasAccessibility, ask: model.askForAccessibility)
        }
    }

    private func row(_ name: String, _ reason: String, allowed: Bool, ask: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(reason).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Allow…", action: ask)
            }
        }
    }
}

// MARK: - Display & Sound

private struct DisplaySoundPane: View {
    @Environment(CompanionModel.self) private var model
    @Environment(HostServer.self) private var server
    @Environment(HostSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Reach Display") {
                Toggle(isOn: $settings.keepVirtualDisplay) {
                    Text("Keep it while sharing")
                    Text("Leaves the extra display on when no phone is connected, so a plugged-in MacBook keeps working with its lid closed.")
                }
                Toggle(isOn: $settings.darkenOthers) {
                    Text("Darken the other displays")
                    Text("When your phone uses only the Reach Display, this Mac’s own screens go black. They come back when you use the Mac.")
                }
                .onChange(of: settings.darkenOthers) { server.displays.darkenOthers = settings.darkenOthers }
            }
            Section("Sound") {
                Toggle(isOn: $settings.muteSpeakers) {
                    Text("Mute this Mac while its sound plays on your phone")
                }
            }
            Section("Microphone") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reach Microphone")
                        Text(model.microphoneInstalled ? "Installed. Mac apps can choose it as their microphone."
                             : "Lets Mac apps hear you through your phone. macOS asks for an administrator password, and sound stops for a moment.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.microphoneBusy {
                        ProgressView().controlSize(.small)
                    } else if model.microphoneInstalled {
                        Button("Remove…") { model.removeMicrophone() }
                    } else {
                        Button("Install…") { model.installMicrophone() }
                    }
                }
                Toggle(isOn: $settings.switchInput) {
                    Text("Switch this Mac’s input automatically")
                    Text("Uses Reach Microphone as the Mac’s input only while your phone is the mic, then puts the old one back.")
                }
            }
        }
    }
}

// MARK: - Security

private struct SecurityPane: View {
    @Environment(CompanionModel.self) private var model
    @State private var confirming = false

    var body: some View {
        Form {
            PermissionRows(title: "Permissions")
            Section("Pairing") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Pairing")
                        Text("Makes a new code. Every phone and iPad paired with this Mac has to scan it again.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset…", role: .destructive) { confirming = true }
                }
            }
            Section("How It’s Protected") {
                Text("Your phone and this Mac talk directly over an encrypted connection that only a paired device can open. Reach has no server and no account, and refuses connections from the public internet.")
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Reset pairing for this Mac?", isPresented: $confirming) {
            Button("Reset Pairing", role: .destructive) { model.resetPairing() }
        } message: {
            Text("Paired devices can’t connect until they scan the new code.")
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @Environment(CompanionModel.self) private var model
    @Environment(HostServer.self) private var server
    @Environment(HostSettings.self) private var settings
    @State private var opensAtLogin = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Open Reach Companion at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { if model.opensAtLogin != opensAtLogin { model.opensAtLogin = opensAtLogin } }
                Toggle("Start sharing when it opens", isOn: $settings.startSharingOnOpen)
                Toggle(isOn: $settings.keepAwake) {
                    Text("Keep this Mac awake while sharing")
                    Text("The screen can still turn off. Without this, the Mac may sleep while you’re away and stop answering.")
                }
                .onChange(of: settings.keepAwake) { server.updateAwake() }
            }
            Section {
                LabeledContent("This Mac", value: MacInfo.name)
                LabeledContent("Version", value: MacInfo.version)
            }
            Section {
                HStack {
                    Text(TipJar.thanks).foregroundStyle(.secondary)
                    Spacer()
                    SwiftUI.Link("Leave a Tip…", destination: TipJar.url).buttonStyle(.bordered)
                }
            }
        }
        .onAppear { opensAtLogin = model.opensAtLogin }
    }
}
