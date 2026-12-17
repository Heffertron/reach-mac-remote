// Runs the real Mac server against a pretend phone, on this Mac, without moving the pointer,
// touching the clipboard or needing Screen Recording. Run it with Tools/test-host.sh.
import AppKit
import Network
import VideoToolbox

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    print(passed ? "  ok  " : " FAIL ", name, detail)
    if !passed { failures += 1 }
}

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [HostMessage] = []
    func add(_ data: Data) {
        guard let message = try? JSONDecoder().decode(HostMessage.self, from: data) else { return print("undecodable", data.count) }
        lock.withLock { messages.append(message) }
    }
    func first<T>(_ pick: (HostMessage) -> T?) -> T? { lock.withLock { messages.lazy.compactMap(pick).first } }
    func wait<T>(_ seconds: Double = 4, _ pick: (HostMessage) -> T?) async -> T? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let found = first(pick) { return found }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

final class Decoder: @unchecked Sendable {
    var session: VTDecompressionSession?
    var format: CMVideoFormatDescription?
    var decoded = 0, lastLuma: UInt8 = 0
    func take(_ frame: VideoFrame) -> Bool {
        if frame.isKey {
            format = HEVC.format(from: frame.parameterSets)
            session = nil
            guard let format else { return false }
            VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                         imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
        }
        guard let session, let format, let sample = HEVC.sample(frame, format: format) else { return false }
        return VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            guard status == noErr, let image else { return }
            self.decoded += 1
            CVPixelBufferLockBaseAddress(image, .readOnly)
            if let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) { self.lastLuma = base.load(as: UInt8.self) }
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
        } == noErr
    }
}

func picture(_ width: Int, _ height: Int, luma: UInt8) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    CVPixelBufferLockBaseAddress(buffer!, [])
    memset(CVPixelBufferGetBaseAddressOfPlane(buffer!, 0)!, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(buffer!, 0) * height)
    memset(CVPixelBufferGetBaseAddressOfPlane(buffer!, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer!, 1) * height / 2)
    CVPixelBufferUnlockBaseAddress(buffer!, [])
    return buffer!
}

@MainActor func run() async {
    let settings = HostSettings()
    settings.allowInput = false
    let server = HostServer(settings: settings)
    server.wakesScreen = false
    let key = PairingKey.make()
    server.start(key: key, port: 47999)
    for _ in 0..<100 { if case .ready = server.state { break }; try? await Task.sleep(for: .milliseconds(20)) }
    check("server listens", server.state == .ready(47999), "\(server.state)")
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 47999)

    // A phone with the wrong key.
    let stranger = Link(to: endpoint, key: PairingKey.make(), label: "stranger")
    nonisolated(unsafe) var strangerIn = false
    stranger.onReady = { strangerIn = true }
    stranger.start()
    try? await Task.sleep(for: .milliseconds(800))
    check("wrong key is refused", !strangerIn)
    stranger.close()

    // The live session.
    let id = UUID(), inbox = Inbox()
    let control = Link(to: endpoint, key: key, label: "control")
    control.onFrame = { kind, data in if kind == .message { inbox.add(data) } }
    control.onReady = { control.send(ClientMessage.hello(Hello(role: .control, session: id, device: "Test Phone"))) }
    control.start()
    let welcome = await inbox.wait { if case .welcome(let info, let status) = $0 { (info, status) } else { nil } }
    check("welcome", welcome != nil, welcome.map { "\($0.0.model) battery \($0.1.battery ?? -1) portable \($0.0.isPortable)" } ?? "")
    let displays = await inbox.wait { if case .displays(let list) = $0 { list } else { nil } }
    // With this Mac's screen asleep there are none to list.
    check("displays", displays?.isEmpty == server.displays.active().isEmpty, displays?.map { "\(Int($0.width))×\(Int($0.height))" }.joined(separator: ", ") ?? "")
    let layout = await inbox.wait { if case .layout(let layout) = $0 { layout } else { nil } }
    check("keyboard layout", (layout?.keys.count ?? 0) > 40,
          layout.map { "\($0.name) iso \($0.isISO) · 3=\($0.keys.first { $0.code == 0x14 }?.shift ?? "?") · v at \($0.code(typing: "v") ?? 999)" } ?? "")
    let cursor = await inbox.wait { if case .cursor(let image) = $0 { image } else { nil } }
    check("pointer picture", cursor != nil, cursor.map { "\($0.png.count) bytes" } ?? "")
    let front = await inbox.wait { if case .frontApp(let front) = $0 { front } else { nil } }
    check("front app", front != nil, front.map { "\($0.app.name), icon \($0.app.icon?.count ?? 0) bytes, \($0.keys.count) keys" } ?? "")
    // Finder rather than the front app, so this also passes while the Mac is locked.
    let started = Date(), finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first!
    let menu: [MenuCommand]? = await withCheckedContinuation { done in
        server.accessibility.commands(of: finder.processIdentifier, layout: layout ?? .american) { done.resume(returning: $0) }
    }
    check("menus", menu?.isEmpty == false, "\(menu?.count ?? 0) commands, \(menu?.filter { $0.stroke != nil }.count ?? 0) with shortcuts, \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    print("       suggested:", AppCatalog.suggestedKeys(from: menu ?? []).map { "\($0.title) \($0.stroke?.display ?? "")" }.joined(separator: ", "))
    control.send(ClientMessage.appsRequest)
    let apps = await inbox.wait(8) { if case .apps(let list) = $0 { list } else { nil } }
    check("apps", (apps?.count ?? 0) > 20, "\(apps?.count ?? 0) apps, \((apps?.reduce(0) { $0 + ($1.icon?.count ?? 0) } ?? 0) / 1024) KB of icons")
    control.send(ClientMessage.ping(1234))
    check("ping", await inbox.wait { if case .pong(let time) = $0, time == 1234 { true } else { nil } } == true)

    // Pictures: encode on the server, cross the encrypted link, decode here.
    let decoder = Decoder()
    nonisolated(unsafe) var received = 0, bytes = 0, undecodable = 0
    nonisolated(unsafe) var confirm = true
    let video = Link(to: endpoint, key: key, label: "video")
    video.onFrame = { kind, data in
        guard kind == .video, let frame = VideoFrame(data) else { return }
        received += 1; bytes += data.count
        if !decoder.take(frame) { undecodable += 1 }
        if confirm { video.send(ClientMessage.ack(frame.sequence)) }
    }
    video.onReady = { video.send(ClientMessage.hello(Hello(role: .video, session: id, device: "Test Phone"))) }
    video.start()
    try? await Task.sleep(for: .milliseconds(500))
    let request = VideoRequest(paused: false, quality: .automatic, remote: false, maxPixels: 2560)
    for index in 0..<60 {
        server.session?.streamer.supply(picture(1920, 1200, luma: UInt8(40 + index * 3)), request: request)
        try? await Task.sleep(for: .milliseconds(16))
    }
    try? await Task.sleep(for: .milliseconds(900))
    check("video arrives and decodes", received > 30 && undecodable == 0 && decoder.decoded == received,
          "\(received) frames, \(bytes / 1024) KB, \(decoder.decoded) decoded")
    check("last picture is the newest one", abs(Int(decoder.lastLuma) - (40 + 59 * 3)) <= 3, "brightness \(decoder.lastLuma) of \(40 + 59 * 3)")
    // A stalled phone must not build up a queue.
    confirm = false
    let before = received
    for index in 0..<60 {
        server.session?.streamer.supply(picture(1920, 1200, luma: UInt8(40 + index * 3)), request: request)
        try? await Task.sleep(for: .milliseconds(16))
    }
    check("no confirmations, no pile-up", received - before <= 25, "\(received - before) frames sent into a 60-frame stall")

    // Files.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reach-test-\(id)")
    FileReceiver.testFolder = folder
    let payload = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let files = Link(to: endpoint, key: key, label: "files"), fileInbox = Inbox()
    files.onFrame = { kind, data in if kind == .message { fileInbox.add(data) } }
    files.onReady = {
        files.send(ClientMessage.hello(Hello(role: .files, session: id, device: "Test Phone")))
        for name in ["../../escape.bin", "photo.heic"] {
            files.send(ClientMessage.fileBegin(FileHeader(name: name, size: Int64(payload.count))))
            for start in stride(from: 0, to: payload.count, by: ReachWire.fileChunk) {
                files.send(.fileChunk, payload.subdata(in: start..<min(payload.count, start + ReachWire.fileChunk)))
            }
            files.send(ClientMessage.fileEnd)
        }
        files.send(ClientMessage.filesDone(paste: false))
    }
    files.start()
    let count = await fileInbox.wait(8) { if case .filesReceived(let count) = $0 { count } else { nil } }
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    let same = (try? Data(contentsOf: folder.appendingPathComponent("photo.heic"))) == payload
    check("files arrive whole", count == 2 && same, names.joined(separator: ", "))
    check("a file name can’t leave the folder", names == ["escape.bin", "photo.heic"])
    try? FileManager.default.removeItem(at: folder)

    // A widget's one-off link, while the session runs.
    let command = Link(to: endpoint, key: key, label: "command"), commandInbox = Inbox()
    command.onFrame = { kind, data in if kind == .message { commandInbox.add(data) } }
    command.onReady = {
        command.send(ClientMessage.hello(Hello(role: .command, session: UUID(), device: "Widget")))
        command.send(ClientMessage.ping(7))
    }
    command.start()
    check("widget link", await commandInbox.wait { if case .pong(7) = $0 { true } else { nil } } == true && server.session != nil)
    command.close()

    // A second device takes over.
    let other = Link(to: endpoint, key: key, label: "other"), otherInbox = Inbox()
    other.onFrame = { kind, data in if kind == .message { otherInbox.add(data) } }
    other.onReady = { other.send(ClientMessage.hello(Hello(role: .control, session: UUID(), device: "Other Phone"))) }
    other.start()
    check("second device takes over", await otherInbox.wait { if case .welcome = $0 { true } else { nil } } == true
          && server.connectedDevice == "Other Phone", server.connectedDevice ?? "none")
    check("first device is told why", await inbox.wait { if case .goodbye(let why) = $0 { why } else { nil } } != nil)
    other.send(ClientMessage.goodbye)
    try? await Task.sleep(for: .milliseconds(500))
    check("goodbye ends it", server.session == nil && server.connectedDevice == nil)
    server.stop()
    UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName)
    print(failures == 0 ? "\nAll good." : "\n\(failures) failed.")
    exit(failures == 0 ? 0 : 1)
}

_ = NSApplication.shared
Task { @MainActor in await run() }
NSApplication.shared.run()
