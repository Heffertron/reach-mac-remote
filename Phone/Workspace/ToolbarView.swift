import SwiftUI

extension View {
    func toolIcon(active: Color? = nil) -> some View {
        font(.system(size: 17, weight: .medium))
            .frame(minWidth: 44, minHeight: 40)
            .foregroundStyle(active == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
            .background(active.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.white.opacity(0.07)), in: .rect(cornerRadius: 11, style: .continuous))
            .contentShape(.rect)
    }
}

/// Settings on the left, Mac Apps, the front app's own keys, then the tools they chose. It scrolls.
struct ToolbarView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace
    var showsInput: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button { workspace.sheet = .settings } label: { Image(systemName: "gearshape").toolIcon() }
                .accessibilityLabel("Settings")
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    // At the top of their list, Mac Apps comes before everything, the front app's keys included.
                    let tools = preferences.values.toolbar
                    let startsWithApps = tools.first == .tool(.openApp)
                    if startsWithApps { ToolButton(item: .tool(.openApp)) }
                    appKeys
                    ForEach(startsWithApps ? Array(tools.dropFirst()) : tools) { ToolButton(item: $0) }
                    Button { workspace.sheet = .toolbar } label: { Image(systemName: "ellipsis").toolIcon() }
                        .accessibilityLabel("Customise Toolbar")
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled(false)
            .clipShape(.rect(cornerRadius: 11, style: .continuous))
            if showsInput {
                MicrophoneButton(compact: true)
                Button { workspace.showTrackpad() } label: { Image(systemName: "rectangle.and.hand.point.up.left").toolIcon() }
                    .accessibilityLabel("Trackpad")
                    .contextMenu { KeyboardStyleMenu() }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    @ViewBuilder private var appKeys: some View {
        let keys = session.keysForFrontApp
        if let front = session.frontApp, !keys.isEmpty || front.app.icon != nil {
            Button { workspace.sheet = .appKeys } label: {
                Group {
                    if let icon = front.app.icon.flatMap(UIImage.init(data:)) { Image(uiImage: icon).resizable().scaledToFit().frame(width: 28, height: 28) } else {
                        Image(systemName: "app.dashed").font(.system(size: 18))
                    }
                }
                .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Keys for \(front.app.name)")
            ForEach(keys) { key in
                Button { session.run(key) } label: { AppKeyFace(key: key) }
                    .accessibilityLabel(key.title)
                    .contextMenu {
                        Text(key.title)
                        Button("Change Keys for \(front.app.name)…", systemImage: "pencil") { workspace.sheet = .appKeys }
                        Button("Remove", systemImage: "minus.circle", role: .destructive) {
                            preferences.values.appKeys[front.app.id] = keys.filter { $0 != key }
                        }
                    }
            }
            Divider().frame(height: 22)
        }
    }
}

extension MacSession {
    /// The person's own choice for this app, or what Reach suggests.
    var keysForFrontApp: [AppKey] {
        guard let frontApp else { return [] }
        return preferences.values.appKeys[frontApp.app.id] ?? frontApp.keys
    }

    func pin(_ key: AppKey) {
        guard let frontApp, !keysForFrontApp.contains(key) else { return }
        preferences.values.appKeys[frontApp.app.id] = [key] + keysForFrontApp
        show("Added to the keys for \(frontApp.app.name)", symbol: "pin")
    }
}

struct AppKeyFace: View {
    var key: AppKey
    var body: some View {
        Group {
            if let symbol = key.symbol { Image(systemName: symbol).font(.system(size: 17, weight: .medium)) } else {
                Text(key.title).font(.footnote.weight(.medium)).lineLimit(1).frame(maxWidth: 110)
            }
        }
        .padding(.horizontal, key.symbol == nil ? 11 : 0)
        .frame(minWidth: 44, minHeight: 40)
        .background(Color.reach.opacity(0.22), in: .rect(cornerRadius: 11, style: .continuous))
        .contentShape(.rect)
    }
}

struct ToolButton: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(WorkspaceModel.self) private var workspace
    var item: ToolItem

    var body: some View {
        switch item {
        case .key(let key):
            Button { session.run(key) } label: { AppKeyFace(key: key) }.accessibilityLabel(key.title)
        case .app(let app):
            Button { session.send(.openApp(app.id)) } label: { AppIcon(app: app, size: 30).frame(width: 44, height: 40).contentShape(.rect) }
                .accessibilityLabel("Open \(app.name)")
        case .tool(.sendToMac):
            Menu { SendMenu() } label: { Image(systemName: Tool.sendToMac.symbol).toolIcon() }.accessibilityLabel(Tool.sendToMac.title)
        case .tool(let tool):
            if let code = tool.key {
                RepeatingKey(tool: tool, code: code)
            } else {
                Button { run(tool) } label: { Image(systemName: symbol(tool)).toolIcon(active: isOn(tool) ? .reach : nil) }
                    .accessibilityLabel(tool.title)
            }
        }
    }

    private func isOn(_ tool: Tool) -> Bool {
        switch tool {
        case .touchMode: preferences.values.touchMode
        case .sound: session.status.soundOn
        default: false
        }
    }

    private func symbol(_ tool: Tool) -> String { tool == .sound && session.status.soundOn ? "speaker.wave.2.fill" : tool.symbol }

    private func run(_ tool: Tool) {
        if let action = tool.action { return session.perform(action) }
        if let shortcut = tool.shortcut { return session.press(shortcut.key, shortcut.modifiers) }
        switch tool {
        case .display: workspace.sheet = .display
        case .controls: workspace.sheet = .controls
        case .findCommand: workspace.sheet = .commands
        case .openApp: workspace.sheet = .apps
        case .fullScreen: workspace.isFullScreen = true
        case .touchMode: preferences.values.touchMode.toggle()
        case .sound: session.setSound(!session.status.soundOn)
        case .sleep: workspace.confirmsSleep = true
        case .pasteFromPhone: session.pasteFromPhone()
        default: break
        }
    }
}

/// Tap for one press. Keep holding and the key stays down on the Mac, so it repeats like a real one.
struct RepeatingKey: View {
    @Environment(MacSession.self) private var session
    var tool: Tool
    var code: UInt16
    @GestureState private var isHeld = false

    var body: some View {
        Image(systemName: tool.symbol)
            .toolIcon(active: isHeld ? .reach : nil)
            .onTapGesture { tap() }
            .gesture(
                LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($isHeld) { value, held, _ in if case .second(true, _) = value { held = true } }
            )
            .onChange(of: isHeld) { _, held in session.send(.key(code: code, down: held, modifiers: [])) }
            .onDisappear { if isHeld { session.send(.key(code: code, down: false, modifiers: [])) } }
            .accessibilityElement()
            .accessibilityLabel(tool.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap() }
    }

    private func tap() { session.press(KeyStroke(code, [], MacKey.names[code] ?? tool.title)) }
}

struct AppIcon: View {
    var app: MacApp
    var size: CGFloat
    var body: some View {
        if let image = app.icon.flatMap(UIImage.init(data:)) {
            Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22).fill(.white.opacity(0.12)).frame(width: size, height: size)
                .overlay { Text(app.name.prefix(1)).font(.system(size: size * 0.5, weight: .semibold)) }
        }
    }
}
