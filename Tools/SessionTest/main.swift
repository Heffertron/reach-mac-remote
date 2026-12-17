// Runs the phone's real session code against the real Mac server, with no screen on either side.
import Foundation

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    print(passed ? "  ok  " : " FAIL ", name, detail)
    if !passed { failures += 1 }
}
@MainActor func until(_ seconds: Double, _ ready: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if ready() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return ready()
}
let key = Data(base64URL: CommandLine.arguments[1])!, id = CommandLine.arguments[2]

@MainActor func run() async {
    let preferences = Preferences()
    preferences.values.shareClipboard = false
    let session = MacSession(preferences: preferences)
    session.keepScreenOn = { _ in }
    session.pictureAreaChanged(CGSize(width: 390, height: 430))
    let started = Date()
    session.pair(PairingCode(id: id, name: "Test", model: "", key: key, port: 47998, hosts: ["127.0.0.1"], tailscale: [], hardwareAddresses: []))
    check("connects", await until(8) { session.isConnected }, String(format: "in %.0f ms", Date().timeIntervalSince(started) * 1000))
    check("learns the Mac's name", session.mac?.name == session.info?.name && session.info?.id == id)
    if CommandLine.arguments[3] == "asleep" { print("  --   displays not checked, because this Mac's screen is asleep") } else {
        check("displays arrive", await until(3) { !session.displays.isEmpty && session.shownDisplay != nil }, session.shownDisplay.map { "\($0.name) \(Int($0.width))×\(Int($0.height))" } ?? "")
    }
    check("keyboard layout arrives", await until(3) { session.layout.name != KeyboardLayout.american.name || session.layout.keys.count > 40 }, session.layout.name)
    check("pointer picture arrives", await until(3) { session.cursor != nil })
    check("front app arrives", await until(3) { session.frontApp != nil })
    check("apps arrive", await until(6) { session.apps.count > 10 }, "\(session.apps.count)")
    check("response time", await until(4) { session.roundTrip != nil }, session.roundTrip.map { String(format: "%.1f ms", $0 * 1000) } ?? "")
    let first = session.info?.id
    session.suspend()
    check("lets go when the app leaves the screen", !session.isConnected)
    try? await Task.sleep(for: .milliseconds(600))
    session.resume()
    check("comes back when it returns", await until(8) { session.isConnected } && session.info?.id == first)
    try? await Task.sleep(for: .seconds(7))
    check("stays connected when idle", session.isConnected)
    check("mirrors, adding no display", !preferences.values.usesExtraDisplay && !session.status.virtualDisplayOn && !session.displays.contains(where: \.isVirtual))
    // Another phone takes over: say so, and don't fight for it back.
    let other = MacSession(preferences: preferences)
    other.keepScreenOn = { _ in }
    other.pair(PairingCode(id: id, name: "Test", model: "", key: key, port: 47998, hosts: ["127.0.0.1"], tailscale: [], hardwareAddresses: []))
    check("a second device takes over", await until(8) { other.isConnected })
    check("the first is told, and stops", await until(3) { if case .ended = session.phase { true } else { false } }, "\(session.phase)")
    try? await Task.sleep(for: .seconds(2))
    check("and doesn't take it back", other.isConnected)
    other.disconnect()
    check("wrong key is recognised", await {
        session.pair(PairingCode(id: id, name: "Test", model: "", key: PairingKey.make(), port: 47998, hosts: ["127.0.0.1"], tailscale: [], hardwareAddresses: []))
        return await until(9) { session.phase == .retrying(.pairingChanged) }
    }(), "\(session.phase)")
    session.disconnect()
    print(failures == 0 ? "\nAll good." : "\n\(failures) failed.")
    exit(failures == 0 ? 0 : 1)
}
Task { await run() }
RunLoop.main.run()
