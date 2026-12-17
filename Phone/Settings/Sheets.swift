import SwiftUI

struct SheetContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MacSession.self) private var session
    var sheet: WorkspaceModel.Sheet

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .display: DisplayView()
                case .controls: ControlsView()
                case .commands: CommandFinder()
                case .apps: AppsView()
                case .appKeys: AppKeysEditor()
                case .toolbar: ToolbarEditor()
                case .history: DictationHistory()
                case .pair: PairingView { dismiss() }
                case .password: if let mac = session.mac { UnlockPasswordView(mac: mac) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents(sheet == .display || sheet == .controls ? [.medium, .large] : [.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Displays

struct DisplayView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Picker("Show", selection: $preferences.values.usesExtraDisplay) {
                    Text("Mirror My Mac").tag(false)
                    Text("Extra Display").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Show")
            } footer: {
                Text(preferences.values.usesExtraDisplay
                     ? "Your Mac makes an extra screen for this device, with everything big enough to use here."
                     : "You see what’s on your Mac’s own screen.")
            }

            if !preferences.values.usesExtraDisplay {
                Section {
                    Picker("Resolution", selection: $preferences.values.mirrorSize) {
                        Text("Same as My Mac").tag(VirtualSize?.none)
                        ForEach(VirtualSize.allCases) { Text($0.title).tag(VirtualSize?.some($0)) }
                    }
                } footer: {
                    Text(preferences.values.mirrorSize == nil
                         ? "Pick a size to make everything bigger and fill this screen."
                         : "Your Mac’s desktop takes this screen’s shape, and its own screen shows the same. It goes back when you disconnect.")
                }
            }

            if session.isConnected, session.displays.count > 1 {
                Section("Your Mac’s Displays") {
                    ForEach(session.displays) { display in
                        Button { session.showDisplay(display) } label: {
                            LabeledContent {
                                if display.id == session.status.shownDisplay { Image(systemName: "checkmark").foregroundStyle(.reach).accessibilityLabel("Showing") }
                            } label: {
                                Label {
                                    Text(display.name)
                                    Text("\(Int(display.width)) × \(Int(display.height))").foregroundStyle(.secondary)
                                } icon: {
                                    Image(systemName: display.isVirtual ? "iphone.gen3.badge.play" : "display")
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if preferences.values.usesExtraDisplay {
                Section {
                    Picker("Size", selection: $preferences.values.virtualSize) {
                        ForEach(VirtualSize.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Match This Screen’s Shape", isOn: $preferences.values.matchShape)
                    Toggle("Use Only the Extra Display", isOn: $preferences.values.onlyReachDisplay)
                } header: {
                    Text("Extra Display")
                } footer: {
                    Text("Using only the extra display moves every window to it, and your Mac’s own screens go dark. They come back when you disconnect, or when someone uses the Mac.")
                }
            }

            Section {
                Picker("Picture", selection: $preferences.values.quality) {
                    ForEach(PictureQuality.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Automatic sends as much detail as the connection can carry.")
            }
        }
        .navigationTitle("Display")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: preferences.values.usesExtraDisplay) { session.applyDisplayChoice() }
        .onChange(of: preferences.values.mirrorSize) { session.applyDisplayChoice() }
        .onChange(of: preferences.values.virtualSize) { session.applyDisplayChoice() }
        .onChange(of: preferences.values.matchShape) { session.applyDisplayChoice() }
        .onChange(of: preferences.values.onlyReachDisplay) { session.applyDisplayChoice() }
        .onChange(of: preferences.values.quality) { session.sendPictureRequest() }
    }
}

// MARK: - Quick controls

struct ControlsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Toggle("Play Mac Sound Here", systemImage: "speaker.wave.2", isOn: Binding { session.status.soundOn } set: { session.setSound($0) })
                Toggle("Use This Mic on Your Mac", systemImage: "waveform", isOn: Binding { session.micLive } set: { session.setMicrophone($0) })
                    .disabled(!session.status.micInstalled)
                LabeledContent {
                    HStack {
                        Button("Quieter", systemImage: "speaker.minus") { session.perform(.volumeDown) }
                        Button("Mute", systemImage: "speaker.slash") { session.perform(.mute) }
                        Button("Louder", systemImage: "speaker.plus") { session.perform(.volumeUp) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.bordered)
                } label: { Label("Mac Volume", systemImage: "speaker") }
            } footer: {
                if session.isConnected, !session.status.micInstalled { Text("To use this device as your Mac’s mic, install Reach Microphone from Reach Companion on your Mac.") }
            }
            .disabled(!session.isConnected)
            PointerSettings()
            Section("Connection") {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let rate = session.renderer.rate
                    VStack(spacing: 10) {
                        LabeledContent("Connected by", value: session.isConnected ? session.route.rawValue : "Not connected")
                        LabeledContent("Response", value: session.roundTrip.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "–")
                        LabeledContent("Picture", value: session.isConnected ? "\(Int(rate.frames.rounded())) fps, \(rate.megabits.formatted(.number.precision(.fractionLength(1)))) Mbps" : "–")
                        if let battery = session.status.battery { LabeledContent("Mac Battery", value: "\(battery)%" + (session.status.charging ? ", charging" : "")) }
                    }
                }
            }
            if session.isConnected {
                Button("Disconnect", role: .destructive) { session.disconnect() }
            }
        }
        .navigationTitle("Controls")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PointerSettings: View {
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var preferences = preferences
        Section {
            VStack(alignment: .leading) {
                LabeledContent("Tracking Speed", value: preferences.values.trackingSpeed.formatted(.number.precision(.fractionLength(0...2))) + "×")
                Slider(value: $preferences.values.trackingSpeed, in: 0.5...2, step: 0.25) { Text("Tracking Speed") }
            }
            Toggle("Natural Scrolling", isOn: $preferences.values.naturalScrolling)
            Toggle("Left-Handed Controls", isOn: $preferences.values.leftHanded)
            Toggle("Haptics", isOn: $preferences.values.haptics)
        } header: { Text("Trackpad") }
        Section {
            Toggle("Screen as Trackpad", isOn: $preferences.values.screenAsTrackpad)
            Toggle("Touch Mode", isOn: $preferences.values.touchMode)
        } header: { Text("Touching the Picture") } footer: {
            Text("Screen as Trackpad turns the whole picture into a trackpad in full screen. In Touch Mode, one finger on the picture drags straight away, for drawing or selecting. Apple Pencil always does.")
        }
    }
}

// MARK: - Find a command

struct CommandFinder: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    /// Set when choosing a command for a key rather than running one.
    var onPick: ((MenuCommand) -> Void)?
    @State private var search = ""
    @FocusState private var searching: Bool

    private var matches: [MenuCommand] {
        let words = search.lowercased().split(separator: " ")
        guard let menu = session.menu else { return [] }
        guard !words.isEmpty else { return menu }
        return menu.filter { command in
            let text = command.path.joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        // What starts with the words comes before what merely has them somewhere.
        .sorted { rank($0, words[0]) < rank($1, words[0]) }
    }

    private func rank(_ command: MenuCommand, _ word: Substring) -> Int {
        let title = command.title.lowercased()
        return title.hasPrefix(word) ? 0 : title.contains(word) ? 1 : 2
    }

    var body: some View {
        List(matches) { command in
            Button {
                if let onPick { onPick(command) } else { session.send(.runMenu(command.path)) }
                dismiss()
            } label: {
                LabeledContent {
                    Text(command.stroke?.display ?? "").font(.callout.monospaced())
                } label: {
                    Text(command.title)
                    Text(command.place)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!command.enabled && onPick == nil)
            .opacity(command.enabled ? 1 : 0.5)
            .swipeActions { if onPick == nil { pinButton(command) } }
            .contextMenu { if onPick == nil { pinButton(command) } }
        }
        .overlay {
            if session.menu == nil { ProgressView("Reading \(session.frontApp?.app.name ?? "the app")’s menus") } else if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(session.frontApp?.app.name ?? "Mac") Menus")
        .searchFocused($searching)
        .autocorrectionDisabled()
        .navigationTitle(session.frontApp?.app.name ?? "Commands")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.requestMenu(); searching = true }
    }

    private func pinButton(_ command: MenuCommand) -> some View {
        Button("Add to Toolbar", systemImage: "pin") { session.pin(AppKey(command)) }.tint(.reach)
    }
}

extension AppKey {
    init(_ command: MenuCommand) {
        self.init(title: command.title, stroke: command.stroke, menuPath: command.stroke == nil ? command.path : nil, symbol: nil)
    }
}

// MARK: - Apps

struct AppsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let shown = session.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 10)], spacing: 18) {
                ForEach(shown.sorted { ($0.running ? 0 : 1, $0.name.lowercased()) < ($1.running ? 0 : 1, $1.name.lowercased()) }) { app in
                    Button {
                        session.send(.openApp(app.id))
                        dismiss()
                    } label: {
                        VStack(spacing: 6) {
                            AppIcon(app: app, size: 54)
                            Text(app.name).font(.caption).lineLimit(1)
                            Circle().fill(app.running ? Color.reach : .clear).frame(width: 5, height: 5)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(app.running ? "\(app.name), open" : app.name)
                    .contextMenu {
                        let item = ToolItem.app(MacApp(id: app.id, name: app.name, icon: app.icon, running: false))
                        if preferences.values.toolbar.contains(where: { $0.id == item.id }) {
                            Button("Remove from Toolbar", systemImage: "minus.circle") { preferences.values.toolbar.removeAll { $0.id == item.id } }
                        } else {
                            Button("Add to Toolbar", systemImage: "pin") { preferences.values.toolbar.insert(item, at: 0) }
                        }
                    }
                }
            }
            .padding()
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Mac Apps")
        .navigationTitle("Mac Apps")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { session.send(.appsRequest) }
    }
}

// MARK: - Keys for an app

struct AppKeysEditor: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences

    var body: some View {
        if let front = session.frontApp {
            let keys = Binding { session.keysForFrontApp } set: { preferences.values.appKeys[front.app.id] = $0 }
            List {
                Section {
                    ForEach(keys.wrappedValue) { key in
                        LabeledContent { Text(key.stroke?.display ?? "Menu").font(.callout.monospaced()) } label: {
                            Label(key.title, systemImage: key.symbol ?? "command")
                        }
                    }
                    .onMove { keys.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { keys.wrappedValue.remove(atOffsets: $0) }
                } footer: { Text("These appear in the toolbar whenever \(front.app.name) is in front.") }
                Section {
                    NavigationLink { CommandFinder { session.pin(AppKey($0)) } } label: { Label("Add from Its Menus", systemImage: "filemenu.and.selection") }
                    NavigationLink { ShortcutEditor { session.pin($0) } } label: { Label("Add a Shortcut", systemImage: "command") }
                    if preferences.values.appKeys[front.app.id] != nil {
                        Button("Use Reach’s Suggestions", systemImage: "arrow.counterclockwise") { preferences.values.appKeys[front.app.id] = nil }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("\(front.app.name) Keys")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("Connect to Your Mac First", systemImage: "app.dashed")
        }
    }
}

struct ShortcutEditor: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    var onAdd: (AppKey) -> Void
    @State private var title = ""
    @State private var modifiers: Modifiers = .command
    @State private var code: UInt16 = 0x11

    private var choices: [(code: UInt16, label: String)] {
        let typing = session.layout.keys.map { (code: $0.code, label: $0.plain.uppercased()) }.sorted { $0.label < $1.label }
        let named = MacKey.names.map { (code: $0.key, label: $0.value) }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return typing + named
    }

    var body: some View {
        let label = choices.first { $0.code == code }?.label ?? ""
        Form {
            Section {
                TextField("Name, such as New Tab", text: $title)
            }
            Section("Shortcut") {
                toggle("Command ⌘", .command)
                toggle("Shift ⇧", .shift)
                toggle("Option ⌥", .option)
                toggle("Control ⌃", .control)
                Picker("Key", selection: $code) { ForEach(choices, id: \.code) { Text($0.label).tag($0.code) } }
                LabeledContent("Sends", value: modifiers.symbols + label).font(.body.monospaced())
            }
        }
        .navigationTitle("New Shortcut")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add", systemImage: "checkmark") {
                    let stroke = KeyStroke(code: code, modifiers: modifiers, label: label)
                    onAdd(AppKey(title: title.isEmpty ? stroke.display : title, stroke: stroke, menuPath: nil, symbol: nil))
                    dismiss()
                }
            }
        }
    }

    private func toggle(_ name: String, _ modifier: Modifiers) -> some View {
        Toggle(name, isOn: Binding { modifiers.contains(modifier) } set: { if $0 { modifiers.insert(modifier) } else { modifiers.remove(modifier) } })
    }
}

// MARK: - Toolbar

struct ToolbarEditor: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        let used = Set(preferences.values.toolbar.map(\.id))
        List {
            Section("In Your Toolbar") {
                ForEach(preferences.values.toolbar) { item in
                    switch item {
                    case .tool(let tool): Label(tool.title, systemImage: tool.symbol)
                    case .app(let app): Label { Text(app.name) } icon: { AppIcon(app: app, size: 24) }
                    case .key(let key): Label(key.title, systemImage: key.symbol ?? "command")
                    }
                }
                .onMove { preferences.values.toolbar.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { preferences.values.toolbar.remove(atOffsets: $0) }
            }
            ForEach(Tool.Group.allCases) { group in
                let left = group.tools.filter { !used.contains(ToolItem.tool($0).id) }
                if !left.isEmpty {
                    Section(group.rawValue) {
                        ForEach(left, id: \.self) { tool in
                            Button { withAnimation { preferences.values.toolbar.append(.tool(tool)) } } label: {
                                LabeledContent { Image(systemName: "plus.circle.fill").foregroundStyle(.reach) } label: { Label(tool.title, systemImage: tool.symbol) }
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add \(tool.title)")
                        }
                    }
                }
            }
            Section {
                NavigationLink { ShortcutEditor { preferences.values.toolbar.insert(.key($0), at: 0) } } label: { Label("Add a Shortcut", systemImage: "command") }
                NavigationLink { AppsView() } label: { Label("Add a Mac App", systemImage: "square.grid.2x2") }
                Button("Start Over", systemImage: "arrow.counterclockwise", role: .destructive) { withAnimation { preferences.values.toolbar = ToolItem.standard } }
            } footer: { Text("In Mac Apps, touch and hold an app to add it.") }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Toolbar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Dictation

struct DictationHistory: View {
    @Environment(Dictation.self) private var dictation
    @Environment(MacSession.self) private var session
    @State private var asks = false

    var body: some View {
        List(dictation.history) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.text).textSelection(.enabled)
                Text(entry.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            }
            .swipeActions {
                Button("Type Again", systemImage: "keyboard") { session.send(.type(delete: 0, insert: entry.text)) }.tint(.reach).disabled(!session.isConnected)
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.text }
            }
        }
        .overlay {
            if dictation.history.isEmpty {
                ContentUnavailableView("Nothing Dictated Yet", systemImage: "mic", description: Text("The last 100 are kept here, on this device only."))
            }
        }
        .navigationTitle("Dictation History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !dictation.history.isEmpty {
                ToolbarItem(placement: .destructiveAction) { Button("Clear", systemImage: "trash") { asks = true } }
            }
        }
        .confirmationDialog("Clear everything you’ve dictated?", isPresented: $asks, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { dictation.clearHistory() }
        }
    }
}
