import SwiftUI

struct SettingsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                NavigationLink { MacsView() } label: {
                    Label {
                        Text(session.mac?.name ?? "Your Macs")
                        Text(session.isConnected ? "Connected by \(session.route.rawValue)" : "Not connected").foregroundStyle(.secondary)
                    } icon: { Image(systemName: session.mac?.symbol ?? "desktopcomputer") }
                }
                if let mac = session.mac {
                    NavigationLink { UnlockPasswordView(mac: mac) } label: { Label("Unlock Your Mac", systemImage: UnlockStore.biometrySymbol) }
                }
                NavigationLink { DisplayView() } label: { Label("Display", systemImage: "display") }
                NavigationLink { ToolbarEditor() } label: { Label("Toolbar", systemImage: "slider.horizontal.below.rectangle") }
            }
            PointerSettings()
            MacLidSettings()
            Section {
                Picker("Keyboard", selection: $preferences.values.keyboardStyle) {
                    Text("Mac").tag(Preferences.KeyboardStyle.mac)
                    Text("iOS").tag(Preferences.KeyboardStyle.phone)
                }
                Toggle("Open When I Click a Text Field", isOn: $preferences.values.autoKeyboard)
                Toggle("Auto-Correct on the iOS Keyboard", isOn: $preferences.values.autocorrect)
            } header: { Text("Keyboard") }
            Section {
                Toggle("Attached Keyboard", isOn: $preferences.values.physicalKeyboard)
                Toggle("Attached Mouse", isOn: $preferences.values.useMouse)
                Toggle("Show What’s Being Sent", isOn: $preferences.values.showInputCheck)
            } header: { Text("Attached to This Device") } footer: {
                Text("On an iPhone, a mouse only works with AssistiveTouch on, in Settings › Accessibility › Touch.")
            }
            SpeechSettings()
            Section {
                Toggle("Copy from Mac to This Device", isOn: $preferences.values.shareClipboard)
            } header: { Text("Clipboard") } footer: {
                Text("What you copy on your Mac is ready to paste here. The other way only happens when you tap Paste from iPhone.")
            }
            Section {
                Toggle("Ask for \(UnlockStore.biometryName) to Open Reach", isOn: $preferences.values.appLock)
            } header: { Text("Privacy") }
            Section { NavigationLink { GesturesView() } label: { Label("Gestures", systemImage: "hand.draw") } }
            Section {
                SwiftUI.Link(destination: TipJar.url) { Label("Leave a Tip", systemImage: "heart") }
            } footer: {
                Text(TipJar.thanks)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SpeechSettings: View {
    @Environment(Preferences.self) private var preferences
    @State private var languages: [Locale] = []

    var body: some View {
        @Bindable var preferences = preferences
        Section {
            Picker("Language", selection: $preferences.values.dictationLanguage) {
                Text("This Device’s").tag("")
                names
            }
            Picker("Second Language", selection: $preferences.values.secondDictationLanguage) {
                Text("None").tag("")
                names
            }
            NavigationLink("History") { DictationHistory() }
        } header: { Text("Dictation") } footer: {
            Text("Speech becomes text on this device. With two languages, Reach types whichever one fits better.")
        }
        .task { languages = await Dictation.languages() }
        Section {
            Picker("When a Mac App Wants a Mic", selection: $preferences.values.micPolicy) {
                ForEach(Preferences.MicPolicy.allCases) { Text($0 == .ask ? "Ask Me" : $0 == .always ? "Use This One" : "Do Nothing").tag($0) }
            }
        } header: { Text("Mac Microphone") } footer: {
            Text("Needs Reach Microphone, which installs from Reach Companion on your Mac. While your Mac is listening, the mic button is orange.")
        }
    }

    private var names: some View {
        ForEach(languages, id: \.identifier) { locale in
            Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
        }
    }
}

struct GesturesView: View {
    private struct Gesture: Identifiable {
        var id: String { name }
        var name: String, does: String, symbol: String
    }
    private let pad = [
        Gesture(name: "Slide one finger", does: "Move the pointer", symbol: "cursorarrow.motionlines"),
        Gesture(name: "Tap", does: "Click", symbol: "hand.tap"),
        Gesture(name: "Tap with two fingers", does: "Right-click", symbol: "contextualmenu.and.cursorarrow"),
        Gesture(name: "Slide two fingers", does: "Scroll", symbol: "arrow.up.and.down"),
        Gesture(name: "Hold until you feel it", does: "Pick up and drag. It stays held when you lift, and a tap lets go", symbol: "hand.draw"),
        Gesture(name: "Three fingers up", does: "All Mac windows", symbol: "rectangle.3.group"),
        Gesture(name: "Three fingers down", does: "This app’s windows", symbol: "macwindow.on.rectangle"),
        Gesture(name: "Three fingers sideways", does: "Change desktop", symbol: "arrow.left.arrow.right.square"),
        Gesture(name: "Tap with three fingers", does: "Spotlight", symbol: "magnifyingglass"),
    ]
    private let picture = [
        Gesture(name: "Tap the picture", does: "Click right there", symbol: "hand.tap"),
        Gesture(name: "Slide on the picture", does: "Scroll, or move around when zoomed in", symbol: "arrow.up.and.down"),
        Gesture(name: "Pinch", does: "Zoom up to 8×. Fit puts it back", symbol: "arrow.up.left.and.arrow.down.right"),
        Gesture(name: "Hold, then slide", does: "Drag from there, and lift to drop", symbol: "hand.draw"),
    ]

    var body: some View {
        List {
            Section("Trackpad") { rows(pad) }
            Section("Picture") { rows(picture) }
        }
        .navigationTitle("Gestures")
    }

    private func rows(_ gestures: [Gesture]) -> some View {
        ForEach(gestures) { gesture in
            Label { Text(gesture.name); Text(gesture.does).foregroundStyle(.secondary) } icon: { Image(systemName: gesture.symbol) }
        }
    }
}

struct UnlockPasswordView: View {
    @Environment(\.dismiss) private var dismiss
    var mac: PairedMac
    @State private var password = ""
    @State private var saved = false
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                SecureField("Mac login password", text: $password).textContentType(.password).submitLabel(.done).onSubmit(save)
                Button(saved ? "Replace Password" : "Save Password", action: save).disabled(password.isEmpty)
            } footer: {
                Text("It stays in this device’s keychain and needs \(UnlockStore.biometryName) every time it’s used. It only travels to \(mac.name), encrypted, when you unlock it. After a restart, a Mac with FileVault needs its password typed on the Mac itself.")
            }
            if saved {
                Button("Forget Password", role: .destructive) {
                    UnlockStore.remove(for: mac.id)
                    saved = false
                }
            }
        }
        .navigationTitle("Unlock \(mac.name)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { saved = UnlockStore.has(mac.id) }
        .alert("That Couldn’t Be Saved", isPresented: $failed) {} message: { Text("Set up \(UnlockStore.biometryName) and a passcode on this device first.") }
    }

    private func save() {
        guard !password.isEmpty else { return }
        if UnlockStore.save(password, for: mac.id) {
            password = ""
            dismiss()
        } else { failed = true }
    }
}
