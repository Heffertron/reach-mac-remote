// The Mac server on its own, for test-session.sh. Input is off and nothing is captured.
import AppKit

@MainActor func serve() async {
    let settings = HostSettings()
    settings.allowInput = false
    let server = HostServer(settings: settings)
    server.wakesScreen = false
    let key = Data(base64URL: CommandLine.arguments[1])!
    server.start(key: key, port: 47998)
    for _ in 0..<100 { if case .ready = server.state { break }; try? await Task.sleep(for: .milliseconds(20)) }
    print("host ready \(server.info.id) \(server.displays.displays().isEmpty ? "asleep" : "awake")")
    fflush(stdout)
    try? await Task.sleep(for: .seconds(Double(CommandLine.arguments[2])!))
    server.stop()
    try? await Task.sleep(for: .milliseconds(400))
    exit(0)
}
Task { await serve() }
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
