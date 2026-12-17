import AppKit

/// One phone, connected and looking at this Mac.
@MainActor
final class HostSession {
    let id: UUID
    let device: String
    let streamer = ScreenStreamer()
    let clipboard = ClipboardWatcher()

    private(set) var shownDisplay: UInt32 = 0
    private(set) var soundOn = false
    private(set) var micLive = false

    private unowned let server: HostServer
    private let control: Link
    /// Pictures and sound go from their own queues straight to the network, never through main.
    private let video = LinkSlot()
    private let sound = LinkSlot()
    private let cursor = CursorWatcher()
    private let drawsCursorOnPhone = CursorWatcher.isAvailable
    private let soundStreamer = SoundStreamer()
    private let feed = MicrophoneFeed()
    private let speakers = SpeakerMute()
    private let input = InputSwitcher()
    private let pointer: PointerReporter
    private var request = VideoRequest(paused: false, quality: .automatic, remote: false, maxPixels: 2560)
    private var displayRequest = VirtualDisplayRequest(on: false, size: .balanced, aspect: nil, only: false)
    private var shownBounds = CGRect.zero
    private var layout = KeyboardLayout.american
    private var lastStatus: HostStatus?
    private var lastHeard = CACurrentMediaTime()
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var displayTask: Task<Void, Never>?
    private var ended = false

    init(server: HostServer, link: Link, hello: Hello) {
        self.server = server
        control = link
        id = hello.session
        device = hello.device
        pointer = PointerReporter(link: link)
    }

    // MARK: Beginning and ending

    func begin(_ early: EarlyFrames) {
        control.onClose = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(dropped: true) } }
        }
        let injector = server.injector
        injector.setAllowed(server.settings.allowInput)
        injector.onPointer = { [pointer] sequence, place, inside in pointer.update(sequence, place, inside) }
        injector.onClick = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.checkTextFocus() } }
        }

        layout = LayoutReader.current()
        control.send(HostMessage.welcome(server.info, server.status(for: self)))
        control.send(HostMessage.displays(server.displays.displays()))
        control.send(HostMessage.layout(layout))
        if !drawsCursorOnPhone { control.send(HostMessage.cursor(nil)) }

        // Input goes straight from the network queue to the input queue. Everything else goes through main.
        early.hand { [weak self] kind, data in
            guard kind == .message, let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else { return }
            switch message {
            case .move, .moveTo, .button, .pressure, .click, .scroll, .key, .stroke, .type, .releaseAll:
                injector.handle(message)
            case .ping(let time):
                injector.heard()
                self?.control.send(HostMessage.pong(time))
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.lastHeard = CACurrentMediaTime() } }
            default:
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(message) } }
            }
        }

        streamer.onFrame = { [video] frame in video.link?.send(.video, frame.encoded()) }
        streamer.onProblem = { [weak self] reason in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.note(reason) } }
        }
        soundStreamer.onPacket = { [sound] packet in sound.link?.send(.sound, packet) }
        cursor.onChange = { [weak self] image in self?.control.send(HostMessage.cursor(image)) }
        clipboard.onCopy = { [weak self] item in self?.control.send(HostMessage.clipboard(item)) }
        if drawsCursorOnPhone { cursor.start() }
        clipboard.start()
        observe()
        sendFrontApp()
        if let main = server.displays.displays().first(where: { !$0.isVirtual }) ?? server.displays.displays().first {
            shownDisplay = main.id
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func attach(_ link: Link, role: LinkRole, _ early: EarlyFrames) {
        let slot = role == .video ? video : sound
        link.onClose = { [weak link] _ in slot.clear(link) }
        slot.replace(with: link)
        if role == .video {
            let streamer = streamer
            early.hand { kind, data in
                guard kind == .message, let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else { return }
                switch message {
                case .ack(let sequence): streamer.acknowledge(sequence)
                case .keyframe: streamer.requestKeyFrame()
                default: break
                }
            }
            show(shownDisplay)
        } else {
            let feed = feed
            early.hand { kind, data in if kind == .mic { feed.receive(data) } }
        }
    }

    func end(telling reason: String, keepDisplays: Bool = false) {
        control.send(HostMessage.goodbye(reason))
        // Closing at once could lose the message, and a phone that doesn't hear it comes straight back.
        finish(dropped: keepDisplays, politely: true)
    }

    private func finish(dropped: Bool, politely: Bool = false) {
        guard !ended else { return }
        ended = true
        timer?.invalidate()
        displayTask?.cancel()
        streamer.stop()
        cursor.stop()
        clipboard.stop()
        soundStreamer.stop()
        speakers.restore()
        setMic(false)
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        server.injector.onPointer = nil
        server.injector.onClick = nil
        video.replace(with: nil)
        sound.replace(with: nil)
        politely ? control.closeAfterSending() : control.close()
        if server.session === self { server.sessionEnded(dropped: dropped) }
    }

    // MARK: Messages

    private func handle(_ message: ClientMessage) {
        guard !ended else { return }
        lastHeard = CACurrentMediaTime()
        switch message {
        case .action(let action): perform(action)
        case .selectDisplay(let display): show(display)
        case .virtualDisplay(let request): changeDisplay(request)
        case .video(let request):
            guard request != self.request else { return }
            self.request = request
            if video.link != nil { show(shownDisplay) }
        case .sound(let on): setSound(on)
        case .mic(let on): setMic(on)
        case .clipboard(let item, let paste):
            clipboard.put(item)
            if paste { server.injector.stroke(KeyStroke(layout.code(typing: "v") ?? MacKey.v, .command, "V")) }
        case .menuRequest:
            guard let pid = server.frontPID else { return control.send(HostMessage.menu([])) }
            let control = control
            server.accessibility.commands(of: pid, layout: layout) { control.send(HostMessage.menu($0)) }
        case .runMenu(let path):
            guard server.settings.allowInput, let pid = server.frontPID else { return }
            let control = control
            server.accessibility.run(path, in: pid) { worked in
                if !worked { control.send(HostMessage.note("“\(path.last ?? "")” isn’t available right now.")) }
            }
        case .appsRequest: control.send(HostMessage.apps(AppCatalog.all()))
        case .openApp(let id):
            guard server.settings.allowInput else { return note("Your Mac isn’t allowing remote control.") }
            if !AppCatalog.open(id) { note("That app isn’t on this Mac.") }
        case .unlock(let password):
            Task {
                let unlocked = await server.unlock(password)
                control.send(HostMessage.unlocked(unlocked))
                pushStatus()
            }
        case .goodbye:
            finish(dropped: false)
        default:
            break
        }
    }

    private func note(_ text: String) { control.send(HostMessage.note(text)) }

    private func perform(_ action: MacAction) {
        switch action {
        case .bringWindowHere, .windowToNextDisplay:
            guard server.settings.allowInput, let pid = server.frontPID else { return }
            let screens = server.displays.active()
            var target = shownDisplay
            if action == .windowToNextDisplay, let index = screens.firstIndex(of: shownDisplay) {
                target = screens[(index + 1) % screens.count]
            }
            guard screens.count > 1 else { return note("Your Mac has only one screen right now.") }
            server.accessibility.moveWindow(of: pid, to: usableArea(of: target)) { [control] moved in
                if !moved { control.send(HostMessage.note("That window can’t be moved.")) }
            }
        case .lock, .sleep, .sleepDisplay, .wakeDisplay:
            SystemActions.perform(action, injector: server.injector)
        default:
            guard server.settings.allowInput else { return }
            SystemActions.perform(action, injector: server.injector)
        }
    }

    private func usableArea(of display: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(display)
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == display })
        else { return bounds.insetBy(dx: 0, dy: 30) }
        // AppKit measures from the bottom left of the main screen and window positions from the top left.
        let top = screen.frame.maxY - screen.visibleFrame.maxY
        return CGRect(x: bounds.minX + screen.visibleFrame.minX - screen.frame.minX, y: bounds.minY + top,
                      width: screen.visibleFrame.width, height: screen.visibleFrame.height)
    }

    // MARK: Displays

    private func changeDisplay(_ wanted: VirtualDisplayRequest) {
        let before = displayRequest
        displayRequest = wanted
        displayTask?.cancel()
        displayTask = Task { [weak self] in
            guard let self else { return }
            server.displays.darkenOthers = server.settings.darkenOthers
            // Adding a display while the others are still waking leaves it dark too.
            for _ in 0..<30 where server.displays.active().isEmpty && server.wakesScreen {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            let worked = await server.displays.apply(wanted)
            guard !Task.isCancelled, !ended else { return }
            if wanted.on, worked, let id = server.displays.virtualID {
                // Mirroring leaves the Mac usable, so someone using it doesn't end it.
                wanted.only && wanted.mirrors != true ? server.physical.start() : server.physical.stop()
                if !before.on || shownDisplay == id || wanted.only { show(id) }
            } else {
                server.physical.stop()
                if wanted.on {
                    note(wanted.mirrors == true ? "Your Mac couldn’t change its desktop size." : "Your Mac couldn’t add the extra display.")
                }
                showMain()
            }
            displaysChanged()
        }
    }

    private func showMain() {
        let all = server.displays.displays()
        if let screen = all.first(where: { $0.isMain && !$0.isVirtual }) ?? all.first { show(screen.id) }
    }

    private func show(_ display: UInt32) {
        guard server.displays.active().contains(display) else { return }
        shownDisplay = display
        shownBounds = CGDisplayBounds(display)
        server.injector.setArea(shownBounds)
        // Without permission, asking for the screen would put a prompt on a Mac nobody is sitting at.
        if video.link != nil, CGPreflightScreenCaptureAccess() {
            streamer.start(display: display, request: request, showsCursor: !drawsCursorOnPhone)
        }
        pushStatus()
    }

    func displaysChanged() {
        control.send(HostMessage.displays(server.displays.displays()))
        if !server.displays.active().contains(shownDisplay) {
            showMain()
        } else if CGDisplayBounds(shownDisplay) != shownBounds {
            show(shownDisplay)
        }
        pushStatus()
    }

    /// Someone sat down at the Mac, so it gets its own screens back. The phone can ask for them again.
    func someoneIsHere() {
        guard displayRequest.only, server.displays.only else { return }
        var request = displayRequest
        request.only = false
        changeDisplay(request)
        note("Someone is using your Mac, so its screens are back on.")
    }

    func networksChanged() { control.send(HostMessage.info(server.info)) }

    // MARK: Sound

    private func setSound(_ on: Bool) {
        guard on != soundOn else { return }
        soundOn = on
        if on {
            soundStreamer.start(remote: request.remote)
            if server.settings.muteSpeakers { speakers.mute() }
        } else {
            soundStreamer.stop()
            speakers.restore()
        }
        pushStatus()
    }

    private func setMic(_ on: Bool) {
        guard on != micLive else { return }
        if on {
            guard !MacInfo.isLocked else { return note("Unlock your Mac to use this mic.") }
            guard feed.start() else { return note("Install Reach Microphone in Reach Companion first.") }
            if server.settings.switchInput { input.useMicrophone() }
        } else {
            feed.stop()
            input.restore()
        }
        micLive = on
        if !ended { pushStatus() }
    }

    // MARK: Watching the Mac

    private var ticks = 0
    private var lastScreens: [CGDirectDisplayID] = []

    private func tick() {
        ticks += 1
        server.injector.checkPointer()
        if ticks % 10 == 0 {
            // A screen that was asleep turns up a moment after it's woken, sometimes without any notice.
            let screens = server.displays.active()
            if screens != lastScreens {
                lastScreens = screens
                displaysChanged()
            }
            pushStatus()
            // The phone pings every second, so this long without a word means it's gone.
            if CACurrentMediaTime() - lastHeard > 12 { finish(dropped: true) }
        }
    }

    private func pushStatus() {
        let status = server.status(for: self)
        guard status != lastStatus else { return }
        let wasLocked = lastStatus?.locked
        let canSeeNow = lastStatus?.screenRecording == false && status.screenRecording
        // Saved before anything below, since showing a display reports the status again.
        lastStatus = status
        control.send(HostMessage.status(status))
        if let wasLocked, wasLocked != status.locked {
            if status.locked { setMic(false) }
            // The capture can stall across the lock screen, so start it afresh.
            if video.link != nil { show(shownDisplay) }
        } else if canSeeNow {
            show(shownDisplay)
        }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendFrontApp() }
        }))
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"), object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let layout = LayoutReader.current()
                    guard layout != self.layout else { return }
                    self.layout = layout
                    self.control.send(HostMessage.layout(layout))
                }
            }))
    }

    private func sendFrontApp() {
        guard let front = NSWorkspace.shared.frontmostApplication, let app = AppCatalog.app(front) else { return }
        let known = AppCatalog.knownKeys(for: app.id, layout: layout)
        control.send(HostMessage.frontApp(FrontApp(app: app, keys: known ?? [])))
        guard known == nil else { return }
        let control = control
        server.accessibility.commands(of: front.processIdentifier, layout: layout) { commands in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let keys = AppCatalog.suggestedKeys(from: commands)
                    if !keys.isEmpty { control.send(HostMessage.frontApp(FrontApp(app: app, keys: keys))) }
                }
            }
        }
    }

    private func checkTextFocus() {
        Task { [weak self] in
            // Apps move the cursor after the click has gone through them.
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !ended, let pid = server.frontPID else { return }
            let control = control
            server.accessibility.isTyping(in: pid) { control.send(HostMessage.textFocus($0)) }
        }
    }
}

/// A link that different queues can read while main swaps it.
private final class LinkSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Link?

    var link: Link? { lock.withLock { current } }

    func replace(with link: Link?) {
        let old = lock.withLock { () -> Link? in
            defer { current = link }
            return current
        }
        old?.close()
    }

    func clear(_ link: Link?) { lock.withLock { if current === link { current = nil } } }
}

/// Tells the phone where the pointer ended up, at most 60 times a second.
private final class PointerReporter: @unchecked Sendable {
    private let link: Link
    private let queue = DispatchQueue(label: "reach.pointer", qos: .userInteractive)
    private var latest: (Int, CGPoint, Bool)?
    private var scheduled = false

    init(link: Link) { self.link = link }

    func update(_ sequence: Int, _ place: CGPoint, _ inside: Bool) {
        queue.async { [self] in
            latest = (sequence, place, inside)
            guard !scheduled else { return }
            scheduled = true
            queue.asyncAfter(deadline: .now() + 0.016) { [self] in
                scheduled = false
                guard let (sequence, place, inside) = latest else { return }
                link.send(HostMessage.pointer(seq: sequence, x: place.x, y: place.y, inside: inside))
            }
        }
    }
}
