// Runs the Mac app's display code on a made-up screen, so the real ones are left alone.
import AppKit

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    print(passed ? "  ok  " : " FAIL ", name, detail)
    if !passed { failures += 1 }
}
@MainActor func until(_ ready: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(4)
    while Date() < end { if ready() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return ready()
}
func text(_ id: CGDirectDisplayID) -> String { "\(Int(CGDisplayBounds(id).width))×\(Int(CGDisplayBounds(id).height))" }

@MainActor func run() async {
    let manager = DisplayManager()
    let real = manager.active()
    let sizes = real.map { CGDisplayBounds($0) }
    manager.leavesAlone = Set(real)
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.name = "Test Display"; descriptor.queue = .main; descriptor.maxPixelsWide = 4096; descriptor.maxPixelsHigh = 4096
    descriptor.sizeInMillimeters = CGSize(width: 600, height: 340); descriptor.vendorID = 0x5399; descriptor.productID = 0x7712; descriptor.serialNum = 1
    guard let standIn = CGVirtualDisplay(descriptor: descriptor) else { print("No test display."); exit(1) }
    let settings = CGVirtualDisplaySettings(); settings.hiDPI = 1
    settings.modes = [CGVirtualDisplayMode(width: 1920, height: 1080, refreshRate: 60)]
    _ = standIn.apply(settings)
    let mac = standIn.displayID
    let normal = CGSize(width: 1920, height: 1080)
    check("a Mac screen to test with", await until { CGDisplayBounds(mac).size == normal && CGDisplayCopyDisplayMode(mac)?.width == 1920 })

    func ask(_ size: VirtualSize, _ aspect: Double, only: Bool = true, mirrors: Bool = true) async -> Bool {
        await manager.apply(VirtualDisplayRequest(on: true, size: size, aspect: aspect, only: only, mirrors: mirrors))
    }
    let poses: [(String, VirtualSize, Double)] = [("iPhone upright", .balanced, 0.797), ("open", .balanced, 2.128), ("half-folded", .balanced, 1.439),
                                                   ("open, upright", .balanced, 1.279), ("larger text", .largerText, 1.439)]
    for (name, size, aspect) in poses {
        let wanted = size.shaped(toAspect: aspect)
        let worked = await ask(size, aspect)
        check("\(name): takes the phone's shape", worked && CGDisplayBounds(manager.virtualID!).size == wanted, text(manager.virtualID!))
        let pixels = CGDisplayCopyDisplayMode(manager.virtualID!)?.pixelWidth ?? 0
        check("\(name): in full detail", pixels == Int(wanted.width) * 2, "\(pixels) pixels wide")
        check("\(name): the Mac's screen shows the same", await until { CGDisplayMirrorsDisplay(mac) == manager.virtualID && CGDisplayBounds(mac).size == wanted }, text(mac))
        let listed = manager.displays().filter { !real.contains($0.id) }
        check("\(name): the phone is offered one screen, not two", listed.count == 1 && listed[0].isVirtual)
    }
    _ = await ask(.balanced, 1.6, only: false, mirrors: false)
    check("extra display instead: the Mac's screen goes back", await until { CGDisplayMirrorsDisplay(mac) == 0 && CGDisplayBounds(mac).size == normal }, text(mac))
    _ = await ask(.balanced, 1.6)
    check("and mirrors again", await until { CGDisplayMirrorsDisplay(mac) == manager.virtualID })
    let gone = manager.virtualID!
    _ = await manager.apply(VirtualDisplayRequest(on: false, size: .balanced, aspect: nil, only: false))
    check("disconnecting puts everything back", await until { !manager.active().contains(gone) && CGDisplayMirrorsDisplay(mac) == 0 && CGDisplayBounds(mac).size == normal }, text(mac))
    check("the real screens never changed size", real.map { CGDisplayBounds($0).size } == sizes.map(\.size))
    print(failures == 0 ? "\nAll good." : "\n\(failures) failed.")
    withExtendedLifetime(standIn) {}
    exit(failures == 0 ? 0 : 1)
}
Task { await run() }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
