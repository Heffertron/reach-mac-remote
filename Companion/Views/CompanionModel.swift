import AppKit
import Observation
import ServiceManagement

@MainActor
@Observable
final class CompanionModel {
    let settings: HostSettings
    let server: HostServer

    private(set) var hasScreenRecording = CGPreflightScreenCaptureAccess()
    private(set) var hasAccessibility = AXIsProcessTrusted()
    private(set) var microphoneInstalled = MicrophoneFeed.isInstalled
    private(set) var microphoneBusy = false
    var problem: String?

    private var key: Data
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var timer: Timer?

    init() {
        let settings = HostSettings()
        self.settings = settings
        server = HostServer(settings: settings)
        key = HostKey.load()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        startIfReady()
    }

    /// Starts by itself when it can, including the moment the second permission is given, unless
    /// the person has stopped it.
    private func startIfReady() {
        guard settings.startSharingOnOpen, !stopped, !server.isSharing, hasScreenRecording, hasAccessibility else { return }
        startSharing()
    }

    var needsSetup: Bool { !hasScreenRecording || !hasAccessibility || !settings.hasPaired }
    var pairingCode: PairingCode { server.pairingCode(key: key) }
    var readableKey: String { PairingKey.readable(key) }

    private func refresh() {
        let screen = CGPreflightScreenCaptureAccess(), accessibility = AXIsProcessTrusted(), mic = MicrophoneFeed.isInstalled
        if screen != hasScreenRecording { hasScreenRecording = screen }
        if accessibility != hasAccessibility { hasAccessibility = accessibility }
        startIfReady()
        if mic != microphoneInstalled { microphoneInstalled = mic }
        server.refreshNetworks()
    }

    // MARK: Sharing

    func toggleSharing() {
        stopped = server.isSharing
        server.isSharing ? server.stop() : startSharing()
    }

    func startSharing() {
        FileReceiver.prepareFolder()
        server.start(key: key)
    }

    func resetPairing() {
        let wasSharing = server.isSharing
        server.stop()
        key = HostKey.reset()
        settings.hasPaired = false
        if wasSharing { startSharing() }
    }

    // MARK: Permissions

    func askForScreenRecording() {
        // The first request adds Reach to the list and shows macOS's own prompt. After that only Settings can change it.
        if !CGRequestScreenCaptureAccess() { openPrivacy("Privacy_ScreenCapture") }
    }

    func askForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacy("Privacy_Accessibility") }
    }

    private func openPrivacy(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Microphone

    func installMicrophone() { changeMicrophone(MicrophoneInstaller.install) }
    func removeMicrophone() { changeMicrophone(MicrophoneInstaller.remove) }

    private func changeMicrophone(_ work: @escaping @MainActor () -> String?) {
        microphoneBusy = true
        Task {
            // Let the button change before macOS's password window takes over.
            try? await Task.sleep(for: .milliseconds(100))
            if let failure = work(), !failure.isEmpty { problem = failure }
            try? await Task.sleep(for: .seconds(2))
            microphoneBusy = false
            refresh()
        }
    }

    // MARK: Login

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                problem = "macOS couldn’t change this: \(error.localizedDescription)"
            }
        }
    }
}
