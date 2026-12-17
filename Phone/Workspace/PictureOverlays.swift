import SwiftUI

/// Everything that can float over the Mac's picture.
struct PictureOverlays: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        ZStack {
            if session.phase != .connected {
                ConnectionCard()
            } else if session.status.locked {
                LockCard()
            } else if session.displays.isEmpty {
                Card(symbol: "", title: "Waking the Screen", text: "", busy: true) { EmptyView() }
            } else if !session.status.screenRecording {
                FixCard(symbol: "rectangle.dashed.badge.record", title: "Your Mac Won’t Share Its Screen Yet",
                        text: "On your Mac, open Reach Companion and turn on Screen Recording.")
            } else if !session.status.accessibility {
                FixCard(symbol: "cursorarrow.slash", title: "You Can Look but Not Touch",
                        text: "On your Mac, open Reach Companion and turn on Accessibility to use its pointer and keyboard.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { top }
        .overlay(alignment: .bottom) { bottom }
        .overlay(alignment: .topTrailing) {
            if workspace.isFullScreen {
                HStack(spacing: 10) {
                    Button("Keyboard", systemImage: "keyboard") {
                        workspace.isFullScreen = false
                        workspace.showKeyboard(preferences.values.keyboardStyle)
                    }
                    Button("Leave Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") { workspace.isFullScreen = false }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .padding(10)
            }
        }
        .animation(.snappy(duration: 0.25), value: session.note)
        .animation(.snappy(duration: 0.25), value: session.micOffered)
    }

    private var top: some View {
        VStack(spacing: 8) {
            if session.micOffered { MicOffer() }
            if let note = session.note {
                Label(note.text, systemImage: note.symbol)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18))
                    .task(id: note.id) {
                        AccessibilityNotification.Announcement(note.text).post()
                        try? await Task.sleep(for: .seconds(note.text.count > 45 ? 4.5 : 2.4))
                        if !Task.isCancelled, session.note == note { session.note = nil }
                    }
                    .onTapGesture { session.note = nil }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let sent = session.sending {
                ProgressView(value: sent) { Text("Sending to your Mac").font(.footnote) }
                    .frame(maxWidth: 220).padding(12).glassEffect(.regular, in: .rect(cornerRadius: 18))
            }
        }
        .padding(10)
    }

    private var bottom: some View {
        VStack(spacing: 8) {
            if preferences.values.showInputCheck, !session.inputCheck.isEmpty {
                Text(session.inputCheck.joined(separator: "   ")).font(.caption.monospaced())
                    .padding(.horizontal, 12).padding(.vertical, 7).glassEffect(.regular, in: .capsule)
                    .allowsHitTesting(false)
            }
            if workspace.zoom > 1.01 { ZoomBar() }
        }
        .padding(8)
    }
}

private struct ZoomBar: View {
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        HStack(spacing: 12) {
            Slider(value: Binding { log2(workspace.zoom) } set: { workspace.screen?.setZoom(pow(2, $0)) }, in: 0...3) { Text("Zoom") }
                .frame(maxWidth: 170)
            Text(Double(workspace.zoom).formatted(.number.precision(.fractionLength(1))) + "×").font(.caption.monospacedDigit()).frame(width: 34)
            Button("Fit") { workspace.screen?.setZoom(1) }.font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 16).frame(height: 42)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct Card<Content: View>: View {
    var symbol: String
    var title: String
    var text: String
    var busy = false
    @ViewBuilder var actions: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 12) {
                if busy { ProgressView().controlSize(.large) } else { Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.reach) }
                words(.center)
                actions
            }
            .padding(22)
            // A short picture, as on a phone on its side.
            HStack(spacing: 16) {
                if busy { ProgressView() } else { Image(systemName: symbol).font(.title2).foregroundStyle(.reach) }
                words(.leading)
                VStack { actions }
            }
            .padding(14)
        }
        .frame(maxWidth: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(12)
    }

    private func words(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(title).font(.headline)
            if !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }
}

private struct FixCard: View {
    var symbol: String
    var title: String
    var text: String
    var body: some View { Card(symbol: symbol, title: title, text: text) { EmptyView() } }
}

private struct ConnectionCard: View {
    @Environment(MacSession.self) private var session
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        let name = session.mac?.name ?? "your Mac"
        switch session.phase {
        case .connected: EmptyView()
        case .idle:
            Card(symbol: session.mac?.symbol ?? "desktopcomputer", title: name, text: "Not connected.") { connect("Connect") }
        case .connecting:
            Card(symbol: "", title: "Connecting to \(name)", text: "", busy: true) { EmptyView() }
        case .waking:
            Card(symbol: "", title: "Waking \(name)", text: "This can take half a minute.", busy: true) { EmptyView() }
        case .ended(let reason):
            Card(symbol: "xmark.circle", title: "Disconnected", text: reason) { connect("Connect Again") }
        case .retrying(let problem):
            Card(symbol: "wifi.exclamationmark", title: problem.title, text: problem.advice) {
                HStack {
                    if problem == .pairingChanged {
                        Button("Scan Code") { workspace.sheet = .pair }.buttonStyle(.glassProminent)
                    } else if problem == .localNetworkDenied {
                        Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(.glassProminent)
                    } else {
                        Button("Wake Mac", systemImage: "sun.max") { session.wake() }.buttonStyle(.glass)
                        connect("Try Now")
                    }
                }
            }
        }
    }

    private func connect(_ title: String) -> some View {
        Button(title) { session.reconnect() }.buttonStyle(.glassProminent)
    }
}

private struct LockCard: View {
    @Environment(MacSession.self) private var session
    @Environment(WorkspaceModel.self) private var workspace
    @State private var hasPassword = false
    @State private var isHidden = false

    var body: some View {
        let name = session.mac?.name ?? "Your Mac"
        Group {
            if isHidden {
                // They're typing the password themselves, so stay out of the way.
                Button("Unlock", systemImage: UnlockStore.biometrySymbol) { session.unlock() }
                    .buttonStyle(.glass).frame(maxHeight: .infinity, alignment: .bottom).padding(12)
            } else if hasPassword {
                Card(symbol: "lock.fill", title: "\(name) Is Locked",
                     text: session.unlockFailed ? "That password didn’t work. If it changed, save the new one in Settings." : "",
                     busy: session.unlocking) {
                    HStack {
                        Button("Type It") { isHidden = true }.buttonStyle(.glass)
                        Button("Unlock", systemImage: UnlockStore.biometrySymbol) { session.unlock() }.buttonStyle(.glassProminent).disabled(session.unlocking)
                    }
                }
            } else {
                Card(symbol: "lock.fill", title: "\(name) Is Locked", text: "Save its password on this device to unlock it with \(UnlockStore.biometryName).") {
                    HStack {
                        Button("Type It") { isHidden = true }.buttonStyle(.glass)
                        Button("Save Password…") { workspace.sheet = .password }.buttonStyle(.glassProminent)
                    }
                }
            }
        }
        .task(id: workspace.sheet) { hasPassword = session.mac.map { UnlockStore.has($0.id) } ?? false }
    }
}

private struct MicOffer: View {
    @Environment(MacSession.self) private var session
    @Environment(Dictation.self) private var dictation
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform").foregroundStyle(.orange)
            Text("Your Mac is listening. Use this mic?").font(.footnote.weight(.medium))
            Button("No") { session.declineMicrophone() }.buttonStyle(.glass)
            Button("Use Mic") { dictation.stop(); session.setMicrophone(true, startedByMac: true) }.buttonStyle(.glassProminent).tint(.orange)
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
