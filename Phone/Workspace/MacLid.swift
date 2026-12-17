import AVFoundation
import SwiftUI

/// Folded like a laptop, the iPhone Duo's outer screen can look like the lid of a Mac.
///
/// iOS only lets an app draw there while it has a camera running, so one runs for as long as the lid is wanted.
/// It's a rear camera, which faces the desk in this pose, and every frame is thrown away.
@MainActor
@Observable
final class MacLid {
    enum Camera: Equatable { case off, starting, running, denied, unavailable(String) }

    private(set) var camera = Camera.off
    /// Standing up like a laptop, with the fold running across.
    var isLaptop = false
    /// The code scanner needs the camera more.
    var isScanning = false
    /// iOS says the outer screen can be used.
    var isOffered = false
    /// The lid is on the outer screen.
    var isShowing = false
    /// Whether the lid is asked for. iOS can turn it off too.
    var isEnabled = false
    /// Closed, which puts Reach itself on the outer screen.
    private(set) var isClosed = false

    @ObservationIgnored private let capture = LidCamera()
    @ObservationIgnored private var change: Task<Void, Never>?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private weak var scene: UIWindowScene?
    @ObservationIgnored private let window = LidWindow()

    init() { capture.onChange = { [weak self] state in self?.cameraChanged(to: state) } }

    var captureSession: AVCaptureSession { capture.session }

    var status: String {
        switch camera {
        case .denied: "Reach isn’t allowed to use the camera. You can change that in Settings › Apps › Reach."
        case .unavailable(let why): why
        case _ where !isLaptop: "Fold your iPhone like a laptop, with the outer screen standing up."
        case .off: "Starts when you’re connected to your Mac."
        case .starting: "Starting…"
        case .running where isShowing: "On the outer screen now."
        case .running where isOffered: "iOS says it can show, but it hasn’t appeared."
        case .running: "The camera is on, but iOS isn’t offering the outer screen."
        }
    }

    // MARK: Closed

    func hingeMoved(isClosed: Bool, in scene: UIWindowScene) {
        self.scene = scene
        if isClosed != self.isClosed { self.isClosed = isClosed }
    }

    func showClosed(_ shows: Bool, preferences: Preferences) {
        guard shows, let scene else { return window.hide() }
        // The iOS keyboard would be on top of it. The Mac picture keeps an attached one, for when the phone is opened.
        if scene.keyWindow?.rootViewController?.presentedViewController != nil { scene.keyWindow?.endEditing(true) }
        window.show(in: scene, preferences: preferences)
    }

    // MARK: Folded like a laptop

    /// Waits a moment before starting, so the camera doesn't come on every time the phone is opened or closed
    /// past halfway. It stops at once.
    func want(_ wants: Bool) {
        guard wants != wanted else { return }
        wanted = wants
        change?.cancel()
        guard wants else { return stop() }
        change = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { await start() }
        }
    }

    private func start() async {
        camera = .starting
        guard await AVCaptureDevice.requestAccess(for: .video) else { return camera = .denied }
        guard wanted else { return }
        isEnabled = true
        capture.start()
    }

    private func stop() {
        isEnabled = false
        capture.stop()
        camera = .off
    }

    private func cameraChanged(to state: Camera) {
        // News from a camera that has been let go since.
        if wanted { camera = state }
    }
}

/// The camera behind the lid: the smallest picture it can give, at a low rate, with nowhere for it to go.
private final class LidCamera: @unchecked Sendable {
    let session = AVCaptureSession()
    @MainActor var onChange: (MacLid.Camera) -> Void = { _ in }
    private let queue = DispatchQueue(label: "reach.lid.camera")
    /// Only used on the queue.
    private var isSetUp = false
    private var observers: [NSObjectProtocol] = []

    init() {
        // The app's sound and microphone are set up for the Mac, and video has no business changing them.
        session.automaticallyConfiguresApplicationAudioSession = false
        observe(AVCaptureSession.didStartRunningNotification) { _ in .running }
        observe(AVCaptureSession.interruptionEndedNotification) { _ in .running }
        observe(AVCaptureSession.wasInterruptedNotification) { note in
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
            return switch reason {
            case .videoDeviceNotAvailableWithMultipleForegroundApps: .unavailable("Reach needs the whole inner screen for this.")
            case .videoDeviceNotAvailableDueToSystemPressure: .unavailable("Your iPhone is too warm to keep the camera on.")
            case .videoDeviceInUseByAnotherClient: .unavailable("Something else is using the camera.")
            default: .unavailable("iOS paused the camera.")
            }
        }
        observe(AVCaptureSession.runtimeErrorNotification) { note in
            .unavailable((note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "The camera stopped.")
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func start() {
        queue.async { [self] in
            if !isSetUp { isSetUp = setUp() }
            guard isSetUp else { return tell(.unavailable("Reach couldn’t start the camera.")) }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    private func setUp() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        // Without an output the camera has nothing to do and may not count as running. With no one listening
        // to this one, each frame is dropped as it arrives.
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        if session.canSetSessionPreset(.low) { session.sessionPreset = .low }
        session.addInput(input)
        session.addOutput(output)
        if (try? device.lockForConfiguration()) != nil {
            let slow = CMTime(value: 1, timescale: 15)
            if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 15 && $0.maxFrameRate >= 15 }) {
                device.activeVideoMinFrameDuration = slow
                device.activeVideoMaxFrameDuration = slow
            }
            // It's looking at a desk from no distance, so there's nothing to hunt for.
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            device.unlockForConfiguration()
        }
        return true
    }

    private func observe(_ name: Notification.Name, _ state: @escaping (Notification) -> MacLid.Camera) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] in self?.tell(state($0)) })
    }

    private func tell(_ state: MacLid.Camera) { Task { @MainActor in onChange(state) } }
}

// MARK: - On the workspace

/// Offers the lid to iOS from the view it belongs to, and runs the camera only while it's wanted.
struct MacLidAccessory: ViewModifier {
    @Environment(MacLid.self) private var lid
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase

    private var wants: Bool {
        preferences.values.macLid && lid.isLaptop && session.isConnected && scenePhase != .background
            && !lid.isScanning && workspace.picking != .camera
    }

    private var showsClosed: Bool {
        preferences.values.macLid && !preferences.values.usesReachClosed && lid.isClosed
    }

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            @Bindable var lid = lid
            content
                .background { if lid.isEnabled { LidPreview(session: lid.captureSession).frame(width: 1, height: 1).accessibilityHidden(true) } }
                .sceneAccessory {
                    CameraCaptureAccessory(isEnabled: $lid.isEnabled) { LidView(lid: lid, preferences: preferences) }
                        .onAvailabilityChange { lid.isOffered = $0 }
                }
                .onChange(of: wants, initial: true) { lid.want(wants) }
                .background { HingeReader { lid.hingeMoved(isClosed: $0, in: $1) }.accessibilityHidden(true) }
                .onChange(of: showsClosed, initial: true) {
                    lid.showClosed(showsClosed, preferences: preferences)
                    session.isPictureHidden = showsClosed
                }
        } else {
            content
        }
    }
}

/// Says whether the phone is closed: at once, and whenever that changes. SwiftUI's own version doesn't promise
/// the first of those, and Reach can be opened on a closed phone.
@available(iOS 27.1, *)
private struct HingeReader: UIViewRepresentable {
    let onChange: (Bool, UIWindowScene) -> Void

    final class HingeView: UIView {
        var onChange: (Bool, UIWindowScene) -> Void = { _, _ in }
        private var isClosed: Bool?

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            addInteraction(UIHingeInteraction { [weak self] _, update in
                guard let self, let hinge = update.hinge else { return }
                isClosed = hinge.status == .closed
                report()
            })
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        private func report() {
            guard let isClosed, let scene = window?.windowScene else { return }
            // Not in the middle of SwiftUI putting this view in place.
            Task { onChange(isClosed, scene) }
        }
    }

    func makeUIView(context: Context) -> HingeView { HingeView() }
    func updateUIView(_ view: HingeView, context: Context) { view.onChange = onChange }
}

/// Apple expects a camera app to show its picture somewhere, so there is one, a point across and behind the Mac.
private struct LidPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        (view.layer as? AVCaptureVideoPreviewLayer)?.session = session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}

// MARK: - The lid

/// A lid filling the outer screen, with its bottom edge on the hinge. That's how a real one is fixed, so it's
/// the right way up whenever the phone stands like a laptop, whichever way iOS has turned the screen.
private struct TurnedLid: View {
    let style: Preferences.LidStyle
    let glow: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orientation = UIInterfaceOrientation.unknown

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let turns = quarterTurns(size)
            let isSideways = turns % 2 == 1
            ZStack {
                LidArt(style: style, glow: glow)
                    .id(style)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: style)
            .frame(width: isSideways ? size.height : size.width, height: isSideways ? size.width : size.height)
            .rotationEffect(.degrees(Double(turns) * 90))
            .position(x: size.width / 2, y: size.height / 2)
        }
        .ignoresSafeArea()
        .background { OrientationReader { orientation = $0 } }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    /// Clockwise. Held upright, the outer screen has the hinge on its left.
    private func quarterTurns(_ size: CGSize) -> Int {
        let isTall = size.height > size.width
        // The shape decides if the two disagree, so the lid can be upside down at worst, never on its side.
        guard orientation.isPortrait == isTall else { return isTall ? 1 : 0 }
        return switch orientation {
        case .portrait: 1
        case .landscapeRight: 0
        case .landscapeLeft: 2
        case .portraitUpsideDown: 3
        default: isTall ? 1 : 0
        }
    }
}

/// Which way iOS has turned the screen this is on.
private struct OrientationReader: UIViewRepresentable {
    let onChange: (UIInterfaceOrientation) -> Void

    final class ReaderView: UIView {
        var onChange: (UIInterfaceOrientation) -> Void = { _ in }
        private var watch: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Upside down is the same size, so a change of size isn't enough to go by.
            watch = window?.windowScene?.observe(\.effectiveGeometry, options: [.initial, .new]) { [weak self] scene, _ in
                Task { @MainActor in self?.onChange(scene.effectiveGeometry.interfaceOrientation) }
            }
        }
    }

    func makeUIView(context: Context) -> ReaderView { ReaderView() }
    func updateUIView(_ view: ReaderView, context: Context) { view.onChange = onChange }
}

/// The lid while the phone is folded like a laptop.
struct LidView: View {
    let lid: MacLid
    let preferences: Preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glow = 0.0

    var body: some View {
        TurnedLid(style: preferences.values.macLidColour, glow: glow)
            .onAppear {
                lid.isShowing = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.2).delay(0.25)) { glow = 1 }
            }
            .onDisappear { lid.isShowing = false }
    }
}

// MARK: - Closed

/// Over everything in Reach, sheets included, so it's all still there when the phone is opened again.
@MainActor
private final class LidWindow {
    private var window: UIWindow?

    func show(in scene: UIWindowScene, preferences: Preferences) {
        guard window == nil else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: ClosedLid(preferences: preferences))
        // Not the key window, so an attached keyboard goes on typing on the Mac.
        window.isHidden = false
        self.window = window
    }

    func hide() {
        guard let window else { return }
        self.window = nil
        window.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.2) { window.alpha = 0 } completion: { _ in window.isHidden = true }
    }
}

/// The lid while the phone is closed. Like a closed laptop's, it does nothing, and its logo is dark. While the
/// phone charges, the logo breathes slowly, like the sleep light on older Macs.
private struct ClosedLid: View {
    let preferences: Preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCharging = false
    @State private var glow = 0.0

    var body: some View {
        TurnedLid(style: preferences.values.macLidColour, glow: glow)
            .accessibilityElement()
            .accessibilityLabel("Mac lid. Open your iPhone to use Reach.")
            .onAppear {
                UIDevice.current.isBatteryMonitoringEnabled = true
                checkPower()
            }
            .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = false }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in checkPower() }
            .task(id: isCharging) { await breathe() }
    }

    private func checkPower() { isCharging = UIDevice.current.batteryState == .charging }

    private func breathe() async {
        guard isCharging else { return withAnimation(.easeOut(duration: 0.8)) { glow = 0 } }
        guard !reduceMotion else { return glow = 0.7 }
        let breath = 2.4
        var isRising = true
        while !Task.isCancelled {
            withAnimation(.easeInOut(duration: breath)) { glow = isRising ? 1 : 0.5 }
            isRising.toggle()
            try? await Task.sleep(for: .seconds(breath))
        }
    }
}

#Preview("On its side", traits: .fixedLayout(width: 678, height: 466)) { LidView(lid: MacLid(), preferences: Preferences()) }
#Preview("Not turned", traits: .fixedLayout(width: 466, height: 678)) { LidView(lid: MacLid(), preferences: Preferences()) }

// MARK: - Its settings

struct MacLidSettings: View {
    @Environment(MacLid.self) private var lid
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        if #available(iOS 27.1, *), UIDevice.current.userInterfaceIdiom == .phone {
            Section {
                Toggle("Mac Lid", isOn: $preferences.values.macLid)
                if preferences.values.macLid {
                    NavigationLink { LidPicker(choice: $preferences.values.macLidColour) } label: {
                        LabeledContent("Lid") {
                            HStack(spacing: 10) {
                                Text(preferences.values.macLidColour.fullTitle)
                                LidArt(style: preferences.values.macLidColour).frame(width: 42, height: 29).clipShape(.rect(cornerRadius: 5, style: .continuous))
                            }
                        }
                    }
                    Toggle("Use Reach When Closed", isOn: $preferences.values.usesReachClosed)
                    Text(lid.status).font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("iPhone Duo") } footer: {
                Text("""
                Fold your iPhone like a laptop and its outer screen looks like the lid of a Mac. iOS only allows this while a camera is on, so you’ll see the green dot and it uses more battery. Nothing is recorded or sent.

                Close it and the lid stays, with no camera. A logo that lights up goes dark, and pulses while your iPhone is charging. Like a laptop, it can’t be used until you open it, unless you turn on Use Reach When Closed.
                """)
            }
        }
    }
}
