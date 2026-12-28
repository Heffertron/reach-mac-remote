import AppKit
import Network
import Observation

/// Listens for the phone and looks after the one live session.
@MainActor
@Observable
final class HostServer {
    enum State: Equatable {
        case off, starting, ready(UInt16), failed(String)
    }

    private(set) var state: State = .off
    private(set) var connectedDevice: String?
    private(set) var networks = MacInfo.networks()

    let settings: HostSettings
    @ObservationIgnored let displays = DisplayManager()
    @ObservationIgnored let injector = InputInjector()
    @ObservationIgnored let accessibility = AccessibilityBridge()
    @ObservationIgnored let awake = KeepAwake()
    @ObservationIgnored let physical = PhysicalInputWatcher()
    @ObservationIgnored private(set) var session: HostSession?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var key = Data()
    @ObservationIgnored private var greeting: [ObjectIdentifier: Link] = [:]
    @ObservationIgnored private var afterDrop: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()

    init(settings: HostSettings) {
        self.settings = settings
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.refreshNetworks() }
        }
        monitor.start(queue: .global(qos: .utility))
        displays.onChange = { [weak self] in self?.session?.displaysChanged() }
        physical.onUse = { [weak self] in self?.session?.someoneIsHere() }
    }

    var isSharing: Bool { state != .off }
    var port: UInt16 { if case .ready(let port) = state { port } else { ReachWire.defaultPort } }

    func refreshNetworks() {
        let found = MacInfo.networks()
        guard found != networks else { return }
        networks = found
        session?.networksChanged()
    }

    var info: HostInfo {
        HostInfo(id: settings.id, name: MacInfo.name, model: MacInfo.model, companionVersion: MacInfo.version, port: port,
                 lanHosts: networks.lan, tailscaleHosts: networks.tailscale, hardwareAddresses: networks.hardware,
                 isPortable: MacInfo.battery() != nil)
    }

    func pairingCode(key: Data) -> PairingCode {
        PairingCode(id: settings.id, name: MacInfo.name, model: MacInfo.model, key: key, port: port,
                    hosts: networks.lan, tailscale: networks.tailscale, hardwareAddresses: networks.hardware)
    }

    // MARK: Sharing

    func start(key: Data, port: UInt16 = ReachWire.defaultPort) {
        stop()
        self.key = key
        state = .starting
        listen(on: NWEndpoint.Port(rawValue: port) ?? .any)
        updateAwake()
    }

    private func listen(on port: NWEndpoint.Port) {
        let parameters = Link.parameters(key: key)
        parameters.allowLocalEndpointReuse = true
        // IPv4 only. Network framework's default, IPv4 and IPv6 on one listener, never receives connections
        // that arrive through Tailscale. Every address Reach gives the phone is IPv4, and Bonjour falls back to it.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        guard let listener = try? NWListener(using: parameters, on: port) else {
            state = .failed("Reach couldn’t open a port on this Mac.")
            return
        }
        // The name is this Mac's random ID, so the network learns that a Mac is sharing but not whose.
        listener.service = NWListener.Service(name: settings.id, type: ReachWire.bonjourType)
        listener.stateUpdateHandler = { [weak self] update in
            Task { @MainActor in
                guard let self, self.listener === listener else { return }
                switch update {
                case .ready:
                    self.state = .ready(listener.port?.rawValue ?? port.rawValue)
                case .failed(let error):
                    listener.cancel()
                    if case .posix(.EADDRINUSE) = error, port != .any { return self.listen(on: .any) }
                    self.state = .failed(error.localizedDescription)
                    self.retryListening()
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.greet(connection) }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    private func retryListening() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, case .failed = state else { return }
            start(key: key)
        }
    }

    func stop() {
        afterDrop?.cancel()
        session?.end(telling: "Your Mac stopped sharing.")
        sessionEnded(dropped: false)
        for link in greeting.values { link.close() }
        greeting.removeAll()
        listener?.cancel()
        listener = nil
        state = .off
        displays.removeVirtual()
        updateAwake()
    }

    func disconnect() { session?.end(telling: "Disconnected on your Mac.") }

    func updateAwake() {
        awake.set(system: isSharing && settings.keepAwake, display: session != nil)
    }

    // MARK: New connections

    /// The handshake already proved the phone has the key. Its first message says what the link is for.
    private func greet(_ connection: NWConnection) {
        // A phone needs a handful at most, so a stranger on the network can't pile them up.
        guard greeting.count < 32 else { return connection.cancel() }
        let link = Link(connection, label: "host")
        let id = ObjectIdentifier(link)
        greeting[id] = link
        link.onReady = { [weak link] in
            guard let link, let host = link.remoteHost else { return }
            if case .publicInternet = AddressKind(host) { link.close() }
        }
        link.onFrame = { [weak self, weak link] kind, data in
            guard kind == .message, case .hello(let hello)? = try? JSONDecoder().decode(ClientMessage.self, from: data) else {
                link?.close()
                return
            }
            // Keep anything that arrives before the main thread has set the link up.
            let early = EarlyFrames()
            link?.onFrame = { early.add($0, $1) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let link else { return }
                    self.greeting[id] = nil
                    self.route(link, hello, early)
                }
            }
        }
        link.onClose = { [weak self] _ in
            Task { @MainActor in self?.greeting[id] = nil }
        }
        link.start()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            self?.greeting[id]?.close()
        }
    }

    private func route(_ link: Link, _ hello: Hello, _ early: EarlyFrames) {
        guard hello.version == ReachWire.version else {
            link.send(HostMessage.denied("Reach and Reach Companion are different versions. Update both."))
            link.closeAfterSending()
            return
        }
        switch hello.role {
        case .control:
            afterDrop?.cancel()
            if let session { session.end(telling: "Another device connected to this Mac.", keepDisplays: true) }
            let session = HostSession(server: self, link: link, hello: hello)
            self.session = session
            connectedDevice = hello.device
            settings.hasPaired = true
            if wakesScreen { KeepAwake.wakeDisplay() }
            session.begin(early)
            updateAwake()
        case .video, .sound:
            guard let session, session.id == hello.session else { return link.close() }
            session.attach(link, role: hello.role, early)
        case .files:
            FileLink(server: self, link: link).begin(early)
        case .command:
            CommandLink(server: self, link: link).begin(early)
        }
    }

    /// When the connection drops by itself the phone usually comes straight back, so the screens wait for it.
    func sessionEnded(dropped: Bool) {
        session = nil
        connectedDevice = nil
        injector.handle(.releaseAll)
        afterDrop?.cancel()
        afterDrop = Task { [weak self] in
            if dropped { try? await Task.sleep(for: .seconds(10)) }
            guard !Task.isCancelled, let self, session == nil else { return }
            physical.stop()
            if settings.keepVirtualDisplay, isSharing, displays.virtualID != nil {
                _ = await displays.apply(VirtualDisplayRequest(on: true, size: .balanced, aspect: nil, only: false))
            } else {
                displays.removeVirtual()
            }
            updateAwake()
        }
    }

    /// Off in tests, which run at all hours.
    var wakesScreen = true

    // MARK: Shared by every kind of link

    func status(for session: HostSession? = nil) -> HostStatus {
        let battery = MacInfo.battery()
        let microphone = MicrophoneFeed.microphone
        return HostStatus(
            locked: MacInfo.isLocked, battery: battery?.level, charging: battery?.charging ?? false,
            inputAllowed: settings.allowInput, accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess(), micInstalled: microphone != nil,
            micInUse: microphone.map(AudioDevices.isRunning) ?? false, micLive: session?.micLive ?? false,
            soundOn: session?.soundOn ?? false, virtualDisplayOn: displays.virtualID != nil,
            onlyVirtual: displays.only, shownDisplay: session?.shownDisplay ?? 0)
    }

    var frontPID: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// Puts received files on the clipboard and pastes them where the person is working.
    func paste(files: [URL], using clipboard: ClipboardWatcher?) {
        guard !files.isEmpty else { return }
        let watcher = clipboard ?? ClipboardWatcher()
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, FileReceiver.terminals.contains(front) {
            watcher.put(.text(FileReceiver.shellPaths(files)))
        } else {
            watcher.put(files: files)
        }
        guard settings.allowInput, !MacInfo.isLocked else { return }
        let layout = LayoutReader.current()
        injector.stroke(KeyStroke(layout.code(typing: "v") ?? MacKey.v, .command, "V"))
    }
}

/// Holds frames for the instant between a link's hello and its real handler being in place.
final class EarlyFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [(FrameKind, Data)] = []
    private var handler: ((FrameKind, Data) -> Void)?

    func add(_ kind: FrameKind, _ data: Data) {
        lock.withLock {
            if let handler { handler(kind, data) } else { frames.append((kind, data)) }
        }
    }

    /// Plays back what arrived early, then passes everything straight on, in order.
    func hand(to handler: @escaping (FrameKind, Data) -> Void) {
        lock.withLock {
            for (kind, data) in frames { handler(kind, data) }
            frames.removeAll()
            self.handler = handler
        }
    }
}

// MARK: - One-off links

/// Widgets, Siri and Shortcuts: one action, one answer.
@MainActor
private final class CommandLink {
    private let server: HostServer
    private let link: Link

    init(server: HostServer, link: Link) {
        self.server = server
        self.link = link
    }

    func begin(_ early: EarlyFrames) {
        link.onClose = { _ in }
        link.send(HostMessage.welcome(server.info, server.status(for: server.session)))
        // The closure keeps this object alive for as long as the link.
        early.hand { kind, data in
            guard kind == .message, let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(message) } }
        }
    }

    private func handle(_ message: ClientMessage) {
        switch message {
        case .action(let action):
            SystemActions.perform(action, injector: server.injector)
            finish(true, "")
        case .openApp(let id):
            guard server.settings.allowInput else { return finish(false, "Your Mac isn’t allowing remote control.") }
            let opened = AppCatalog.open(id)
            finish(opened, opened ? "" : "That app isn’t on this Mac.")
        case .clipboard(let item, _):
            (server.session?.clipboard ?? ClipboardWatcher()).put(item)
            finish(true, "")
        case .unlock(let password):
            Task {
                let unlocked = await server.unlock(password)
                finish(unlocked, unlocked ? "" : "Your Mac didn’t unlock.")
            }
        case .ping(let time):
            link.send(HostMessage.pong(time))
        default:
            link.close()
        }
    }

    private func finish(_ worked: Bool, _ reason: String) {
        Task {
            // Locking takes a moment to show up in the status.
            try? await Task.sleep(for: .milliseconds(350))
            link.send(HostMessage.status(server.status(for: server.session)))
            link.send(HostMessage.done(worked, reason))
            link.closeAfterSending()
        }
    }
}

extension HostServer {
    /// Types the password at the lock screen. It's used once and never stored on the Mac.
    func unlock(_ password: String) async -> Bool {
        guard MacInfo.isLocked else { return true }
        guard settings.allowInput, AXIsProcessTrusted() else { return false }
        KeepAwake.wakeDisplay()
        try? await Task.sleep(for: .milliseconds(700))
        // Clears anything half-typed before.
        injector.stroke(KeyStroke(MacKey.a, .command, "A"))
        injector.handle(.type(delete: 1, insert: ""))
        injector.typePassword(password)
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(200))
            if !MacInfo.isLocked { return true }
        }
        return false
    }
}

/// Files from the phone, with or without a live session.
@MainActor
private final class FileLink {
    private let server: HostServer
    private let link: Link
    private let receiver = FileReceiver()

    init(server: HostServer, link: Link) {
        self.server = server
        self.link = link
    }

    func begin(_ early: EarlyFrames) {
        let receiver = receiver, link = link
        link.onClose = { _ in receiver.abandon() }
        link.send(HostMessage.welcome(server.info, server.status(for: server.session)))
        early.hand { kind, data in
            do {
                if kind == .fileChunk { return try receiver.append(data) }
                guard kind == .message, let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else { return }
                switch message {
                case .fileBegin(let header): try receiver.begin(header)
                case .fileEnd: try receiver.end()
                case .filesDone(let paste):
                    let files = receiver.finished
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if paste { self.server.paste(files: files, using: self.server.session?.clipboard) }
                            link.send(HostMessage.filesReceived(files.count))
                            link.closeAfterSending()
                        }
                    }
                default: break
                }
            } catch {
                link.send(HostMessage.done(false, "Your Mac couldn’t save the file. Check that Reach Companion may use the Downloads folder."))
                link.closeAfterSending()
            }
        }
    }
}
