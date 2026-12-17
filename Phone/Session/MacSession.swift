import Observation
import UIKit
import WidgetKit

/// The live connection to a Mac, and everything the phone knows about it.
@MainActor
@Observable
final class MacSession {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        /// Not connected, but still trying.
        case retrying(ConnectProblem)
        case waking
        case ended(String)
    }

    struct Note: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var symbol = "info.circle"
    }

    private(set) var phase: Phase = .idle
    private(set) var mac: PairedMac?
    private(set) var macs: [PairedMac] = MacStore.load()
    private(set) var route: Route = .wifi
    private(set) var info: HostInfo?
    private(set) var status = HostStatus()
    private(set) var displays: [DisplayInfo] = []
    private(set) var layout = KeyboardLayout.american
    private(set) var frontApp: FrontApp?
    private(set) var apps: [MacApp] = []
    private(set) var menu: [MenuCommand]?
    private(set) var isTypingOnMac = false
    private(set) var typingChecks = 0
    private(set) var roundTrip: Double?
    private(set) var videoSize: CGSize?
    private(set) var unlocking = false
    private(set) var unlockFailed = false
    private(set) var sending: Double?
    private(set) var inputCheck: [String] = []
    var note: Note?

    let preferences: Preferences
    @ObservationIgnored let renderer = VideoRenderer()
    @ObservationIgnored let player = SoundPlayer()
    @ObservationIgnored let microphone = MicStreamer()
    @ObservationIgnored private(set) var pointer = PointerModel()
    @ObservationIgnored private(set) var cursor: CursorImage?
    /// The screen view redraws the pointer from these, without SwiftUI in between.
    @ObservationIgnored var onPointer: ((_ follow: Bool) -> Void)?
    @ObservationIgnored var onCursor: (() -> Void)?

    /// Replaced in tests, which have no app to keep awake.
    @ObservationIgnored var keepScreenOn: (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 }

    @ObservationIgnored private var control: Link?
    @ObservationIgnored private var video: Link?
    @ObservationIgnored private var sound: Link?
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Timer?
    @ObservationIgnored private var lastHeard = CACurrentMediaTime()
    @ObservationIgnored private var wantsConnection = false
    /// The picture's shape as the Mac knows it, and as the layout has it now.
    @ObservationIgnored private var pictureShape: CGSize?
    @ObservationIgnored private var latestShape: CGSize?
    @ObservationIgnored private var shapeTask: Task<Void, Never>?
    @ObservationIgnored private var lastDisplayRequest: VirtualDisplayRequest?
    @ObservationIgnored private var pendingMove = CGVector.zero
    @ObservationIgnored private var moveScheduled = false
    @ObservationIgnored private var micDeclined = false
    @ObservationIgnored private var recorded = false
    @ObservationIgnored private var micStartedByMac = false
    @ObservationIgnored private var lastClipboard = UIPasteboard.general.changeCount
    private(set) var micOffered = false

    init(preferences: Preferences) {
        self.preferences = preferences
        SharedStore.set(UIDevice.current.name, for: "deviceName")
        renderer.onSize = { [weak self] size in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.videoSize = size } }
        }
        microphone.onPacket = { [weak self] packet in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sound?.send(.mic, packet) } }
        }
        microphone.onInterruption = { [weak self] reason in
            guard let self else { return }
            setMicrophone(false)
            show(reason, symbol: "mic.slash")
        }
    }

    var isConnected: Bool { phase == .connected }
    var shownDisplay: DisplayInfo? { displays.first { $0.id == status.shownDisplay } }
    var micLive: Bool { status.micLive }

    func show(_ text: String, symbol: String = "info.circle") { note = Note(text: text, symbol: symbol) }

    // MARK: Macs

    func pair(_ code: PairingCode) {
        var mac = PairedMac(code)
        mac.vpnHost = macs.first { $0.id == code.id }?.vpnHost
        macs.removeAll { $0.id == mac.id }
        macs.append(mac)
        if !MacStore.save(macs) { show("This pairing couldn’t be saved to the keychain.", symbol: "exclamationmark.triangle") }
        connect(to: mac)
    }

    func forget(_ mac: PairedMac) {
        if self.mac?.id == mac.id { disconnect() }
        macs.removeAll { $0.id == mac.id }
        MacStore.save(macs)
        UnlockStore.remove(for: mac.id)
        if self.mac?.id == mac.id { self.mac = nil }
    }

    func setVPN(_ host: String?, for mac: PairedMac) {
        guard let index = macs.firstIndex(where: { $0.id == mac.id }) else { return }
        macs[index].vpnHost = host
        MacStore.save(macs)
        if self.mac?.id == mac.id { self.mac = macs[index] }
    }

    // MARK: Connecting

    func connectToLast() {
        guard !wantsConnection, let mac = macs.first(where: { $0.id == MacStore.selectedID }) ?? macs.first else { return }
        connect(to: mac)
    }

    func connect(to mac: PairedMac) {
        teardown()
        self.mac = mac
        MacStore.selectedID = mac.id
        wantsConnection = true
        phase = .connecting
        apps = cachedApps(for: mac.id)
        work?.cancel()
        work = Task { [weak self] in await self?.keepTrying() }
    }

    func reconnect() {
        guard let mac else { return connectToLast() }
        connect(to: mac)
    }

    func disconnect() {
        wantsConnection = false
        work?.cancel()
        control?.send(ClientMessage.goodbye)
        control?.closeAfterSending()
        control = nil
        teardown()
        phase = .idle
    }

    /// The app left the screen. iOS freezes it within seconds, so let go cleanly and come back later.
    func suspend() {
        guard wantsConnection else { return }
        work?.cancel()
        setMicrophone(false)
        teardown()
        phase = .connecting
    }

    func resume() {
        guard wantsConnection, control == nil, let mac = macs.first(where: { $0.id == mac?.id }) else { return }
        connect(to: mac)
    }

    private func keepTrying() async {
        var wait = 0.4
        while !Task.isCancelled, wantsConnection, let mac {
            do {
                let (link, route) = try await MacConnector.connect(to: mac, label: "control", timeout: 8)
                guard !Task.isCancelled, wantsConnection else { return link.close() }
                begin(link, route)
                return
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let problem = error as? ConnectProblem ?? .unreachable
                if phase != .waking { phase = .retrying(problem) }
                if problem == .pairingChanged { return }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 1.7, 5)
            }
        }
    }

    func wake() {
        guard let mac else { return }
        phase = .waking
        work?.cancel()
        wantsConnection = true
        work = Task { [weak self] in
            _ = try? await QuickCommand.wake(mac)
            guard !Task.isCancelled, let self else { return }
            if phase == .waking { phase = .connecting }
            await keepTrying()
        }
    }

    private func begin(_ link: Link, _ route: Route) {
        control = link
        self.route = route
        sessionID = UUID()
        lastHeard = CACurrentMediaTime()
        lastDisplayRequest = nil
        micDeclined = false
        recorded = false
        pointer.reset()
        renderer.reset()
        link.queue.async { [weak self] in
            link.onFrame = { kind, data in
                guard kind == .message, let message = try? JSONDecoder().decode(HostMessage.self, from: data) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(message, from: link) } }
            }
            link.onClose = { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.dropped(link) } }
            }
        }
        link.send(ClientMessage.hello(Hello(role: .control, session: sessionID, device: QuickCommand.deviceName)))
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.beat() }
        }
    }

    private func beat() {
        guard let control else { return }
        control.send(ClientMessage.ping(CACurrentMediaTime()))
        // Walking out of Wi-Fi range leaves a connection that looks open and says nothing.
        if CACurrentMediaTime() - lastHeard > 5 { dropped(control) }
    }

    private func dropped(_ link: Link) {
        guard link === control else { return }
        teardown()
        guard wantsConnection else { return }
        phase = .connecting
        work?.cancel()
        work = Task { [weak self] in await self?.keepTrying() }
    }

    private func teardown() {
        heartbeat?.invalidate()
        heartbeat = nil
        for link in [control, video, sound].compactMap(\.self) { link.close() }
        control = nil
        video = nil
        sound = nil
        player.stop()
        microphone.stop()
        micOffered = false
        micStartedByMac = false
        unlocking = false
        menu = nil
        roundTrip = nil
        shapeTask?.cancel()
        keepScreenOn(false)
    }

    /// Pictures and sound take the same road the first link found.
    private func openSideLinks() {
        guard let mac, let endpoint = control?.connection.currentPath?.remoteEndpoint ?? control?.connection.endpoint else { return }
        let id = sessionID, device = QuickCommand.deviceName

        let video = Link(to: endpoint, key: mac.key, label: "video")
        let renderer = renderer
        video.onReady = { video.send(ClientMessage.hello(Hello(role: .video, session: id, device: device))) }
        video.onFrame = { kind, data in
            guard kind == .video, let frame = VideoFrame(data) else { return }
            video.send(ClientMessage.ack(frame.sequence))
            renderer.show(frame)
        }
        video.onClose = { [weak self] _ in
            // When the Mac ends a session it closes this link too, sometimes before its goodbye gets here.
            // Only a picture link that dies on its own means the road changed and it's time to start over.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    guard let self, self.video === video, let control = self.control else { return }
                    self.dropped(control)
                }
            }
        }
        renderer.needsKeyFrame = { [weak video] in video?.send(ClientMessage.keyframe) }
        self.video = video
        video.start()

        let sound = Link(to: endpoint, key: mac.key, label: "sound")
        let player = player
        sound.onReady = { sound.send(ClientMessage.hello(Hello(role: .sound, session: id, device: device))) }
        sound.onFrame = { kind, data in if kind == .sound { player.receive(data) } }
        self.sound = sound
        sound.start()
    }

    // MARK: From the Mac

    private func handle(_ message: HostMessage, from link: Link) {
        guard link === control else { return }
        lastHeard = CACurrentMediaTime()
        switch message {
        case .welcome(let info, let status):
            self.info = info
            remember(info)
            phase = .connected
            keepScreenOn(!isPictureHidden)
            if !isPictureHidden, let latestShape { pictureShape = latestShape }
            update(status)
            sendPictureRequest()
            if wantedDisplay.on { applyDisplayChoice() }
            openSideLinks()
            if apps.isEmpty { send(.appsRequest) }
        case .info(let info):
            self.info = info
            remember(info)
        case .denied(let reason):
            wantsConnection = false
            teardown()
            phase = .ended(reason)
        case .goodbye(let reason):
            wantsConnection = false
            teardown()
            phase = .ended(reason)
        case .status(let status):
            update(status)
        case .displays(let displays):
            self.displays = displays
            updatePointerDisplay()
            removeLeftoverDisplay()
        case .layout(let layout):
            self.layout = layout
        case .pointer(let sequence, let x, let y, let inside):
            pointer.report(sequence: sequence, place: CGPoint(x: x, y: y), inside: inside)
            onPointer?(false)
        case .cursor(let image):
            cursor = image
            onCursor?()
        case .frontApp(let app):
            frontApp = app
            menu = nil
        case .menu(let commands):
            menu = commands
        case .apps(let apps):
            self.apps = apps
            cache(apps)
        case .textFocus(let typing):
            isTypingOnMac = typing
            typingChecks += 1
        case .clipboard(let item):
            receive(item)
        case .pong(let sent):
            let trip = CACurrentMediaTime() - sent
            roundTrip = roundTrip.map { $0 * 0.7 + trip * 0.3 } ?? trip
        case .note(let text):
            show(text)
        case .unlocked(let worked):
            unlocking = false
            unlockFailed = !worked
        case .filesReceived, .done:
            break
        }
    }

    private func update(_ new: HostStatus) {
        let old = status
        status = new
        if old.shownDisplay != new.shownDisplay { updatePointerDisplay() }
        if old.locked, !new.locked { unlockFailed = false; unlocking = false }
        if let mac {
            // Only what a widget shows is worth saving.
            if old.locked != new.locked || old.battery != new.battery || old.charging != new.charging || !recorded {
                recorded = true
                MacStore.record(MacSnapshot(status: new, date: .now, reachable: true, asleep: false), for: mac.id)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        if preferences.values.onlyReachDisplay, lastDisplayRequest?.only == true, lastDisplayRequest?.mirrors != true, !new.onlyVirtual, old.onlyVirtual {
            // Someone at the Mac took its screens back. Leave the choice on, so the next session uses it again.
            lastDisplayRequest?.only = false
        }
        microphoneStatusChanged(from: old, to: new)
    }

    private func updatePointerDisplay() {
        guard let display = shownDisplay else { return }
        pointer.display = CGSize(width: display.width, height: display.height)
        onPointer?(false)
    }

    private func remember(_ info: HostInfo) {
        guard let index = macs.firstIndex(where: { $0.id == info.id }) else { return }
        var mac = macs[index]
        mac.update(from: info)
        self.mac = mac
        guard mac != macs[index] else { return }
        macs[index] = mac
        MacStore.save(macs)
    }

    // MARK: To the Mac

    func send(_ message: ClientMessage) { control?.send(message) }

    func noteInput(_ text: @autoclosure () -> String) {
        guard preferences.values.showInputCheck else { return }
        inputCheck = (inputCheck + [text()]).suffix(4)
    }

    /// Adds up moves and sends them 120 times a second at most. The pointer on screen doesn't wait.
    func movePointer(dx: Double, dy: Double) {
        pendingMove.dx += dx
        pendingMove.dy += dy
        guard !moveScheduled else { return }
        flushMove()
        moveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in
            MainActor.assumeIsolated {
                self?.moveScheduled = false
                self?.flushMove()
            }
        }
    }

    private func flushMove() {
        guard pendingMove != .zero else { return }
        let (dx, dy) = (pendingMove.dx, pendingMove.dy)
        pendingMove = .zero
        send(.move(seq: pointer.move(dx: dx, dy: dy), dx: dx, dy: dy))
        onPointer?(true)
    }

    /// 0…1 across the display.
    func movePointer(to point: CGPoint) {
        flushMove()
        send(.moveTo(seq: pointer.jump(to: point), x: point.x, y: point.y))
        onPointer?(false)
    }

    func click(_ button: MouseButton = .left) {
        flushMove()
        send(.click(button))
        noteInput(button == .left ? "Click" : "Right-click")
    }

    func hold(_ button: MouseButton, down: Bool) {
        flushMove()
        send(.button(button, down: down))
        noteInput(down ? "Button down" : "Button up")
    }

    func press(_ stroke: KeyStroke) {
        send(.stroke(stroke))
        noteInput(stroke.display)
    }

    func press(_ key: String, _ modifiers: Modifiers) {
        guard let code = layout.code(typing: key) ?? KeyboardLayout.american.code(typing: key) else { return }
        press(KeyStroke(code: code, modifiers: modifiers, label: key.uppercased()))
    }

    func run(_ key: AppKey) {
        if let stroke = key.stroke { press(stroke) } else if let path = key.menuPath { send(.runMenu(path)) }
    }

    func perform(_ action: MacAction) { send(.action(action)) }

    func requestMenu() {
        menu = nil
        send(.menuRequest)
    }

    // MARK: Picture

    /// Something covers the picture, such as the lid of a closed iPhone Duo. There's no point sending it then,
    /// reshaping the Mac to fit a screen no one's using, or keeping this device awake.
    var isPictureHidden = false {
        didSet {
            guard isPictureHidden != oldValue else { return }
            if isConnected {
                keepScreenOn(!isPictureHidden)
                sendPictureRequest()
            }
            // Opening the phone shows the picture a moment before it has its new shape.
            if !isPictureHidden { settleShape(after: .milliseconds(900)) }
        }
    }

    func pictureAreaChanged(_ size: CGSize) {
        guard size.width > 50, size.height > 50, size != latestShape else { return }
        latestShape = size
        if pictureShape == nil { pictureShape = size }
        // macOS rearranges windows when the display changes shape, so wait for the phone to settle.
        settleShape(after: .milliseconds(350))
    }

    private func settleShape(after wait: Duration) {
        shapeTask?.cancel()
        shapeTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, !isPictureHidden, let latestShape, latestShape != pictureShape else { return }
            let before = longestSide
            pictureShape = latestShape
            // Opened up after connecting closed, the picture needs more detail than was asked for.
            if isConnected, longestSide > before { sendPictureRequest() }
            if wantedDisplay.on, wantedDisplay.aspect != nil { applyDisplayChoice() }
        }
    }

    private var longestSide: CGFloat { max(pictureShape?.width ?? 900, pictureShape?.height ?? 900) }

    func sendPictureRequest() {
        let pixels = longestSide * max(UITraitCollection.current.displayScale, 2)
        send(.video(VideoRequest(paused: isPictureHidden, quality: preferences.values.quality, remote: route.isRemote,
                                 maxPixels: Int(pixels * 1.4))))
    }

    /// What this device wants the Mac's screens to do, from its settings and the shape of the picture.
    private var wantedDisplay: VirtualDisplayRequest {
        let choices = preferences.values
        let aspect = pictureShape.map { Double($0.width / $0.height) }
        if choices.usesExtraDisplay {
            return VirtualDisplayRequest(on: true, size: choices.virtualSize, aspect: choices.matchShape ? aspect : nil, only: choices.onlyReachDisplay)
        }
        if let size = choices.mirrorSize {
            return VirtualDisplayRequest(on: true, size: size, aspect: aspect, only: true, mirrors: true)
        }
        return VirtualDisplayRequest(on: false, size: .balanced, aspect: nil, only: false)
    }

    /// Sends the display settings, if the Mac isn't already doing what they say.
    func applyDisplayChoice() {
        guard isConnected else { return }
        let wanted = wantedDisplay
        // The same shape again would only shuffle windows for nothing.
        let isDone = wanted.on ? wanted == lastDisplayRequest && status.virtualDisplayOn
            : !status.virtualDisplayOn && lastDisplayRequest?.on != true
        guard !isDone else { return }
        lastDisplayRequest = wanted
        send(.virtualDisplay(wanted))
    }

    /// The Mac keeps a Reach Display for a few seconds after a session drops. Plain mirroring doesn't want it,
    /// unless it's the only screen there is, as with a closed MacBook.
    private func removeLeftoverDisplay() {
        guard isConnected, !wantedDisplay.on, lastDisplayRequest == nil, displays.contains(where: \.isVirtual),
              status.onlyVirtual || displays.contains(where: { !$0.isVirtual }) else { return }
        applyDisplayChoice()
    }

    func showDisplay(_ display: DisplayInfo) { send(.selectDisplay(display.id)) }

    // MARK: Sound and microphone

    func setSound(_ on: Bool) {
        on ? player.start() : player.stop()
        send(.sound(on))
    }

    func setMicrophone(_ on: Bool, startedByMac: Bool = false) {
        guard on != microphone.isRunning else { return }
        micOffered = false
        micStartedByMac = on && startedByMac
        guard on else {
            microphone.stop()
            send(.mic(false))
            return
        }
        Task {
            guard await microphone.start() else {
                show("Allow the microphone for Reach in Settings › Privacy & Security › Microphone.", symbol: "mic.slash")
                return
            }
            send(.mic(true))
        }
    }

    func declineMicrophone() {
        micOffered = false
        micDeclined = true
    }

    private func microphoneStatusChanged(from old: HostStatus, to new: HostStatus) {
        guard new.micInstalled else { return }
        if new.micInUse, !old.micInUse, !microphone.isRunning {
            switch preferences.values.micPolicy {
            case .ask: micOffered = !micDeclined
            case .always: setMicrophone(true, startedByMac: true)
            case .off: break
            }
        }
        if !new.micInUse {
            micOffered = false
            if micStartedByMac, old.micInUse { setMicrophone(false) }
        }
    }

    // MARK: Clipboard and files

    private func receive(_ item: ClipboardItem) {
        guard preferences.values.shareClipboard else { return }
        switch item {
        case .text(let text): UIPasteboard.general.string = text
        case .image(let data): UIPasteboard.general.image = UIImage(data: data)
        }
        lastClipboard = UIPasteboard.general.changeCount
    }

    func pasteFromPhone() {
        let board = UIPasteboard.general
        if board.hasStrings, let text = board.string {
            send(.clipboard(.text(text), paste: true))
        } else if board.hasImages, let data = board.image?.pngData(), data.count < 12_000_000 {
            send(.clipboard(.image(data), paste: true))
        } else {
            show("There’s nothing on this device’s clipboard to paste.", symbol: "doc.on.clipboard")
        }
    }

    func sendFiles(_ items: [FileSender.Item]) {
        guard let mac, !items.isEmpty, sending == nil else { return }
        sending = 0
        Task {
            do {
                try await FileSender.send(items, to: mac, paste: true) { done in
                    DispatchQueue.main.async { MainActor.assumeIsolated { if self.sending != nil { self.sending = done } } }
                }
                show(items.count == 1 ? "Sent to your Mac" : "Sent \(items.count) files to your Mac", symbol: "checkmark.circle")
            } catch {
                show((error as? ConnectProblem)?.advice ?? "That couldn’t be sent.", symbol: "exclamationmark.triangle")
            }
            sending = nil
            for item in items { try? FileManager.default.removeItem(at: item.url) }
        }
    }

    // MARK: Unlocking

    func unlock() {
        guard let mac, !unlocking else { return }
        unlockFailed = false
        Task {
            do {
                let password = try await UnlockStore.password(for: mac.id, name: mac.name)
                unlocking = true
                send(.unlock(password))
                try? await Task.sleep(for: .seconds(12))
                if unlocking { unlocking = false; unlockFailed = true }
            } catch UnlockStore.Problem.missing {
                show("Save your Mac’s password first, in Settings › Unlock Your Mac.", symbol: "key")
            } catch {
                // They cancelled Face ID, so there's nothing to say.
            }
        }
    }

    // MARK: App icons

    private var appsFile: URL { URL.cachesDirectory.appending(path: "apps") }

    private func cache(_ apps: [MacApp]) {
        guard let id = mac?.id, let data = try? JSONEncoder().encode(apps) else { return }
        try? FileManager.default.createDirectory(at: appsFile, withIntermediateDirectories: true)
        try? data.write(to: appsFile.appending(path: id), options: .completeFileProtection)
    }

    private func cachedApps(for id: String) -> [MacApp] {
        (try? Data(contentsOf: appsFile.appending(path: id))).flatMap { try? JSONDecoder().decode([MacApp].self, from: $0) } ?? []
    }
}
