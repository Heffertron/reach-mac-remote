import GameController
import SwiftUI

/// The Mac on top, a toolbar, and a trackpad or keyboard below. Or beside, or on the other half of the fold.
struct WorkspaceView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace
    @Environment(Dictation.self) private var dictation
    @Environment(MacLid.self) private var lid
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var keyboardHeight: CGFloat = 0

    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { proxy in
            let safe = proxy.safeAreaInsets
            let toEdges = reachesEdges(proxy)
            let window = CGSize(width: proxy.size.width + safe.leading + safe.trailing, height: proxy.size.height + safe.top + safe.bottom)
            let bend = fold(in: proxy)?.offsetBy(dx: safe.leading, dy: safe.top)
            let isLaptop = bend.map { $0.width > $0.height } ?? false
            let arrange = { (panel: ControlPanel) in
                WorkspaceLayout(size: window, insets: Edges(top: safe.top, left: safe.leading, bottom: safe.bottom, right: safe.trailing),
                                fold: bend, panel: panel, phoneKeyboard: keyboardHeight, leftHanded: preferences.values.leftHanded, toEdges: toEdges)
            }
            let layout = arrange(workspace.shownPanel)
            // The Mac fits its desktop to the picture's shape without a keyboard, so it doesn't rearrange its
            // windows every time someone types, and still follows a turn or a fold while they do.
            let shape = arrange(workspace.isFullScreen ? .none : .trackpad).picture.size
            ZStack(alignment: .topLeading) {
                picture(layout)
                    .frame(width: layout.picture.width, height: layout.picture.height)
                    // Placed by its centre. With an offset, SwiftUI resizes the UIKit view inside and leaves it
                    // centred where it was, so a turn or a fold cuts the picture off.
                    .position(x: layout.picture.midX, y: layout.picture.midY)
                    .transaction { $0.animation = nil; $0.disablesAnimations = true }
                if !workspace.isFullScreen {
                    controls(layout)
                        .frame(width: layout.controls.width, height: layout.controls.height)
                        .position(x: layout.controls.midX, y: layout.controls.midY)
                        .transition(.opacity)
                }
                PhoneKeyboard(session: session, isUp: workspace.shownPanel == .phoneKeyboard && workspace.sheet == nil && !session.isPictureHidden,
                              correction: preferences.values.autocorrect) { workspace.showTrackpad() }
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            // The layout is in the whole window's coordinates, and this view starts inside its safe area.
            .frame(width: window.width, height: window.height, alignment: .topLeading)
            .offset(x: -safe.leading, y: -safe.top)
            // The Mac's menu bar is there instead, with its own clock.
            .statusBarHidden(workspace.isFullScreen || toEdges || session.isPictureHidden)
            .onChange(of: shape, initial: true) { session.pictureAreaChanged(shape) }
            .onChange(of: isLaptop, initial: true) { lid.isLaptop = isLaptop }
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: layout)
        }
        .ignoresSafeArea(.keyboard)
        .persistentSystemOverlays(workspace.isFullScreen ? .hidden : .automatic)
        .defersSystemGestures(on: .bottom)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = workspace.screen?.window else { return }
            let local = window.convert(frame, from: window.screen.coordinateSpace)
            keyboardHeight = max(0, window.bounds.maxY - local.minY)
        }
        .onChange(of: session.typingChecks) {
            // A real keyboard is already under their hands.
            guard preferences.values.autoKeyboard, GCKeyboard.coalesced == nil else { return }
            workspace.macIsTyping(session.isTypingOnMac, style: preferences.values.keyboardStyle)
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .connected, workspace.unlockWhenConnected {
                workspace.unlockWhenConnected = false
                if session.status.locked { session.unlock() }
            }
            if phase != .connected { dictation.stop() }
        }
        .sheet(item: $workspace.sheet) { SheetContent(sheet: $0) }
        .confirmationDialog("Put \(session.mac?.name ?? "your Mac") to sleep?", isPresented: $workspace.confirmsSleep, titleVisibility: .visible) {
            Button("Sleep") { session.perform(.sleep) }
        } message: {
            Text(session.route.isRemote
                 ? "You’re not on its Wi-Fi, so you may not be able to wake it from here."
                 : "It locks first. You can wake it from here while you’re on the same Wi-Fi.")
        }
        .modifier(SendingPickers())
        .modifier(MacLidAccessory())
    }

    /// Whether the picture can have the whole display. An unfolded iPhone Duo has no camera cut into it, only a
    /// status bar, which can go. A closed one, and every other iPhone, has a camera to stay clear of.
    private func reachesEdges(_ proxy: GeometryProxy) -> Bool {
        if #available(iOS 27.1, *), !proxy.reservedRegions(kind: .division, options: .includeInactive).isEmpty { return true }
        guard widthClass == .regular, heightClass == .regular else { return false }
        // An iPad window keeps its status bar and window controls until the picture is full screen.
        return workspace.isFullScreen || UIDevice.current.userInterfaceIdiom == .phone
    }

    private func fold(in proxy: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return proxy.reservedRegions(kind: .division).first(where: \.isActive)?.frame
    }

    // MARK: Picture

    private var mode: MacScreenUIView.Mode {
        if preferences.values.touchMode { return .touchMode }
        // With the trackpad put away, the whole picture can be one.
        return workspace.isFullScreen && preferences.values.screenAsTrackpad ? .wholeScreenTrackpad : .touchPicture
    }

    private func picture(_ layout: WorkspaceLayout) -> some View {
        ZStack {
            MacScreen(session: session, workspace: workspace, mode: mode,
                      takesKeys: preferences.values.physicalKeyboard && workspace.shownPanel != .phoneKeyboard
                          && workspace.sheet == nil && workspace.picking == nil,
                      usesMouse: preferences.values.useMouse && workspace.sheet == nil,
                      alignsTop: layout.isFolded)
                .opacity(session.isConnected ? 1 : 0.25)
                .overlay {
                    if workspace.isDragging, mode == .wholeScreenTrackpad {
                        Rectangle().strokeBorder(.reach, lineWidth: 3).allowsHitTesting(false)
                    }
                }
            PictureOverlays()
        }
        .clipped()
    }

    // MARK: Controls

    private func controls(_ layout: WorkspaceLayout) -> some View {
        VStack(spacing: 0) {
            ToolbarView(showsInput: workspace.panel != .trackpad)
                .frame(height: WorkspaceLayout.toolbarHeight)
            if dictation.state != .off { DictationBar().padding(.horizontal, 8).padding(.bottom, 6) }
            switch workspace.panel {
            case .trackpad:
                TrackpadPanel().padding(.horizontal, 8).padding(.bottom, 8)
            case .macKeyboard:
                MacKeyboard(session: session)
                    .frame(maxWidth: 1100)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
            case .phoneKeyboard, .none:
                Spacer(minLength: 0)
            }
        }
        .padding(EdgeInsets(top: layout.controlsInsets.top, leading: layout.controlsInsets.left,
                            bottom: layout.controlsInsets.bottom, trailing: layout.controlsInsets.right))
        .background(Color.deck)
    }
}

/// The trackpad with the microphone and keyboard in its bottom corners, under the thumbs.
struct TrackpadPanel: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.white.opacity(0.055))
            if workspace.isDragLocked {
                Label("Holding. Tap to let go.", systemImage: "hand.draw")
                    .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }
            TrackpadSurface(session: session) { held, locked in workspace.setDrag(held: held, locked: locked) }
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
            VStack {
                Spacer()
                HStack {
                    MicrophoneButton()
                    Spacer()
                    Button { workspace.showKeyboard(preferences.values.keyboardStyle) } label: {
                        Image(systemName: "keyboard").padCorner()
                    }
                    .accessibilityLabel("Keyboard")
                    .contextMenu { KeyboardStyleMenu() }
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .padding(10)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func padCorner(active: Color? = nil) -> some View {
        font(.system(size: 19, weight: .medium))
            .frame(width: 50, height: 50)
            .foregroundStyle(active == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .background(active.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.09)), in: .circle)
            .contentShape(.circle)
    }
}

struct KeyboardStyleMenu: View {
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace
    var body: some View {
        Button("Mac Keyboard", systemImage: "keyboard") { choose(.mac) }
        Button("iPhone Keyboard", systemImage: "keyboard.chevron.compact.down") { choose(.phone) }
    }
    private func choose(_ style: Preferences.KeyboardStyle) {
        preferences.values.keyboardStyle = style
        workspace.showKeyboard(style)
    }
}

/// Tap to dictate. While the Mac is using this microphone it's orange, and a tap stops that instead.
struct MicrophoneButton: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(Dictation.self) private var dictation
    @Environment(WorkspaceModel.self) private var workspace
    var compact = false

    var body: some View {
        Button(action: tap) {
            let image = Image(systemName: session.micLive ? "mic.fill" : dictation.state == .off ? "mic" : "stop.fill")
            let active: Color? = session.micLive ? .orange : dictation.state == .off ? nil : .reach
            if compact {
                image.toolIcon(active: active)
            } else {
                image.padCorner(active: active)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.micLive ? "Stop using this mic on your Mac" : dictation.state == .off ? "Dictate" : "Stop dictating")
        .contextMenu {
            Button("Dictate", systemImage: "mic") { startDictation() }
            Button(session.micLive ? "Stop Using as Mac Mic" : "Use as Mac Mic", systemImage: "waveform") {
                dictation.stop()
                session.setMicrophone(!session.micLive)
            }
            .disabled(!session.status.micInstalled)
            Button("Dictation History", systemImage: "clock.arrow.circlepath") { workspace.sheet = .history }
        }
    }

    private func tap() {
        if session.micLive { session.setMicrophone(false) } else if dictation.state == .off { startDictation() } else { dictation.stop() }
    }

    private func startDictation() {
        session.setMicrophone(false)
        let values = preferences.values
        dictation.start([values.dictationLanguage.isEmpty ? Locale.current.identifier : values.dictationLanguage, values.secondDictationLanguage]
            .filter { !$0.isEmpty })
    }
}

struct DictationBar: View {
    @Environment(Dictation.self) private var dictation
    @Environment(MacSession.self) private var session

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: dictation.state == .listening).foregroundStyle(.reach)
            Text(dictation.heard.isEmpty ? (dictation.state == .preparing ? "Getting ready…" : "Speak. It types as you go.") : dictation.heard)
                .font(.footnote).lineLimit(1).truncationMode(.head)
                .foregroundStyle(dictation.heard.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Return", systemImage: "return") { session.press(KeyStroke(MacKey.returnKey, [], "⏎")) }.labelStyle(.iconOnly)
            Button("Done") { dictation.stop() }.font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(.white.opacity(0.08), in: .capsule)
    }
}
