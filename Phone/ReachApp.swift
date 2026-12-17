import AppIntents
import LocalAuthentication
import SwiftUI

@main
struct ReachApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.session)
                .environment(model.preferences)
                .environment(model.workspace)
                .environment(model.dictation)
                .environment(model.lid)
                .tint(.reach)
                .preferredColorScheme(.dark)
        }
    }
}

extension Color {
    static let reach = Color(red: 0.10, green: 0.66, blue: 0.60)
    static let ink = Color(red: 0.035, green: 0.04, blue: 0.05)
    static let deck = Color(red: 0.075, green: 0.082, blue: 0.096)
}

@MainActor
@Observable
final class AppModel {
    let preferences: Preferences
    let session: MacSession
    let workspace = WorkspaceModel()
    let dictation = Dictation()
    let lid = MacLid()
    /// A code from a link, waiting for a yes.
    var offeredCode: PairingCode?
    private(set) var isLocked: Bool
    private(set) var isCovered = false
    @ObservationIgnored private var hasAsked = false

    init() {
        let preferences = Preferences()
        self.preferences = preferences
        session = MacSession(preferences: preferences)
        isLocked = preferences.values.appLock
        dictation.onEdit = { [session] delete, insert in session.send(.type(delete: delete, insert: insert)) }
        dictation.onProblem = { [session] text in session.show(text, symbol: "mic") }
    }

    func phaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            isCovered = false
            // Cancelling Face ID makes the app active again, which mustn't bring the question straight back.
            if !isLocked { begin() } else if !hasAsked { hasAsked = true; Task { await unlockApp() } }
        case .inactive:
            isCovered = preferences.values.appLock
        case .background:
            dictation.stop()
            session.suspend()
            hasAsked = false
            if preferences.values.appLock { isLocked = true }
        @unknown default: break
        }
    }

    private func begin() {
        if !openPending() {
            if session.phase == .idle { session.connectToLast() } else { session.resume() }
        }
    }

    func unlockApp() async {
        guard isLocked else { return }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            // No passcode on this device means nothing to check against.
            isLocked = false
            return begin()
        }
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open Reach")) == true {
            isLocked = false
            begin()
        }
    }

    /// Siri, Shortcuts and controls leave a note saying what they opened the app for.
    @discardableResult
    func openPending() -> Bool {
        guard !isLocked, let pending = SharedStore.string("pendingOpen") else { return false }
        SharedStore.set(String?.none, for: "pendingOpen")
        let parts = pending.split(separator: ":", maxSplits: 1).map(String.init)
        return parts.count == 2 && follow(parts[0], id: parts[1])
    }

    func open(_ url: URL) {
        guard url.scheme == "reach" else { return }
        if let code = PairingCode(scanned: url.absoluteString) {
            // Any web page can open a link like this, so ask before trusting the Mac in it.
            offeredCode = code
            return
        }
        guard let host = url.host(), let id = url.pathComponents.dropFirst().first else { return }
        if isLocked { SharedStore.set("\(host):\(id)", for: "pendingOpen") } else { _ = follow(host, id: id) }
    }

    private func follow(_ action: String, id: String) -> Bool {
        guard let mac = session.macs.first(where: { $0.id == id }) else { return false }
        if session.mac?.id != mac.id || !session.isConnected { session.connect(to: mac) }
        if action == "unlock" {
            if !session.isConnected { workspace.unlockWhenConnected = true } else if session.status.locked { session.unlock() }
        }
        return true
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        ZStack {
            Color.ink.ignoresSafeArea()
            if session.macs.isEmpty { WelcomeView() } else { WorkspaceView() }
            if model.isLocked || model.isCovered { cover }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in model.phaseChanged(to: phase) }
        .onOpenURL { model.open($0) }
        .onReceive(NotificationCenter.default.publisher(for: PendingOpen.arrived).receive(on: DispatchQueue.main)) { _ in model.openPending() }
        .alert("Pair with \(model.offeredCode?.name ?? "this Mac")?", isPresented: Binding { model.offeredCode != nil } set: { if !$0 { model.offeredCode = nil } }) {
            Button("Pair") {
                if let code = model.offeredCode { session.pair(code) }
                model.offeredCode = nil
            }
            Button("Cancel", role: .cancel) { model.offeredCode = nil }
        } message: {
            Text("Only pair with a Mac you own. The code should be on its screen, in Reach Companion.")
        }
    }

    private var cover: some View {
        ZStack {
            Color.ink.ignoresSafeArea()
            if model.isLocked {
                VStack(spacing: 20) {
                    Image(systemName: UnlockStore.biometrySymbol).font(.system(size: 52, weight: .light)).foregroundStyle(.reach)
                    Text("Reach is locked").font(.title3.weight(.semibold))
                    Button("Unlock") { Task { await model.unlockApp() } }.buttonStyle(.glassProminent).controlSize(.large)
                }
            }
        }
    }
}

extension ShapeStyle where Self == Color {
    static var reach: Color { Color.reach }
}

struct ReachShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectMacIntent(), phrases: ["Connect with \(.applicationName)", "Open my Mac in \(.applicationName)"],
                    shortTitle: "Connect", systemImageName: "macbook.and.iphone")
        AppShortcut(intent: LockMacIntent(), phrases: ["Lock my Mac with \(.applicationName)"], shortTitle: "Lock Mac", systemImageName: "lock")
        AppShortcut(intent: UnlockMacIntent(), phrases: ["Unlock my Mac with \(.applicationName)"], shortTitle: "Unlock Mac", systemImageName: "lock.open")
        AppShortcut(intent: WakeMacIntent(), phrases: ["Wake my Mac with \(.applicationName)"], shortTitle: "Wake Mac", systemImageName: "sun.max")
        AppShortcut(intent: SleepMacIntent(), phrases: ["Put my Mac to sleep with \(.applicationName)"], shortTitle: "Sleep Mac", systemImageName: "moon.zzz")
    }
}
