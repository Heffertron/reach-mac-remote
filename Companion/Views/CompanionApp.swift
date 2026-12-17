import SwiftUI

@main
struct CompanionApp: App {
    @State private var model = CompanionModel()

    var body: some Scene {
        Window("Reach Companion", id: "main") {
            CompanionWindow()
                .environment(model)
                .environment(model.settings)
                .environment(model.server)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(model.needsSetup ? .presented : .suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            CompanionMenu()
                .environment(model)
                .environment(model.server)
        } label: {
            Image(systemName: model.server.connectedDevice != nil ? "cursorarrow.rays"
                  : model.server.isSharing ? "cursorarrow.motionlines" : "cursorarrow.slash")
                .accessibilityLabel("Reach Companion")
        }
    }
}

private struct CompanionMenu: View {
    @Environment(CompanionModel.self) private var model
    @Environment(HostServer.self) private var server
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let device = server.connectedDevice {
            Text("\(device) is connected")
            Button("Disconnect") { server.disconnect() }
        } else {
            Text(server.isSharing ? "Sharing. No device connected." : "Not sharing")
        }
        Button(server.isSharing ? "Stop Sharing" : "Start Sharing") { model.toggleSharing() }
        Divider()
        Button("Open Reach Companion…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SwiftUI.Link("Leave a Tip…", destination: TipJar.url)
        Divider()
        Button("Quit Reach Companion") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
