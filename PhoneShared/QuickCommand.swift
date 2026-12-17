import Foundation

/// One question or action for a Mac, without opening a live session. Widgets, Siri and Shortcuts use it.
enum QuickCommand {
    /// Saved by the app, since extensions can't ask for it as easily.
    static var deviceName: String { SharedStore.string("deviceName") ?? "iPhone" }

    /// Sends `message` and returns the Mac's status afterwards. With no message it only asks for the status.
    @discardableResult
    static func run(_ message: ClientMessage?, on mac: PairedMac, timeout: Double = 8) async throws -> HostStatus {
        do {
            let status = try await perform(message, on: mac, timeout: timeout)
            var asleep = false
            if case .action(.sleep)? = message { asleep = true }
            MacStore.record(MacSnapshot(status: status, date: .now, reachable: !asleep, asleep: asleep), for: mac.id)
            return status
        } catch {
            if var snapshot = MacStore.snapshot(of: mac.id) {
                snapshot.reachable = false
                snapshot.date = .now
                MacStore.record(snapshot, for: mac.id)
            }
            throw error
        }
    }

    private static func perform(_ message: ClientMessage?, on mac: PairedMac, timeout: Double) async throws -> HostStatus {
        let (link, _) = try await MacConnector.connect(to: mac, label: "command", timeout: timeout)
        defer { link.close() }
        let events = AsyncThrowingStream<HostMessage, Error> { continuation in
            // The link is already open, so these run on its own queue like every other callback.
            link.queue.async {
                link.onFrame = { kind, data in
                    guard kind == .message, let reply = try? JSONDecoder().decode(HostMessage.self, from: data) else { return }
                    continuation.yield(reply)
                }
                link.onClose = { _ in continuation.finish() }
            }
            link.send(ClientMessage.hello(Hello(role: .command, session: UUID(), device: deviceName)))
            let deadline = Task {
                try await Task.sleep(for: .seconds(timeout))
                continuation.finish(throwing: ConnectProblem.unreachable)
            }
            continuation.onTermination = { _ in deadline.cancel() }
        }
        var status: HostStatus?
        for try await event in events {
            switch event {
            case .welcome(_, let current):
                status = current
                guard let message else { return current }
                link.send(message)
            case .status(let current): status = current
            case .denied(let reason): throw ConnectProblem.refused(reason)
            case .done(let worked, let reason):
                guard worked, let status else { throw ConnectProblem.refused(reason) }
                return status
            default: break
            }
        }
        // Going to sleep cuts the connection before the Mac can answer, which is what success looks like.
        if case .action(.sleep)? = message, let status { return status }
        throw ConnectProblem.unreachable
    }

    /// Knocks on every door until the Mac answers, then turns its screen on.
    static func wake(_ mac: PairedMac, for seconds: Double = 24) async throws -> HostStatus {
        let end = Date().addingTimeInterval(seconds)
        var last: Error = ConnectProblem.unreachable
        while Date() < end {
            MacConnector.sendWakePacket(to: mac)
            do { return try await run(.action(.wakeDisplay), on: mac, timeout: 5) } catch { last = error }
            try Task.checkCancellation()
        }
        throw last
    }
}

/// Sends files to a Mac over their own link, so they never hold up the live picture.
enum FileSender {
    struct Item: Sendable {
        var name: String
        var url: URL
    }

    static func send(_ items: [Item], to mac: PairedMac, paste: Bool, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (link, _) = try await MacConnector.connect(to: mac, label: "files")
        defer { link.close() }
        let outcome = AsyncStream<Result<Void, ConnectProblem>> { continuation in
            link.queue.async {
                link.onFrame = { kind, data in
                    guard kind == .message, let reply = try? JSONDecoder().decode(HostMessage.self, from: data) else { return }
                    switch reply {
                    case .filesReceived: continuation.yield(.success(()))
                    case .done(false, let reason), .denied(let reason): continuation.yield(.failure(.refused(reason)))
                    default: break
                    }
                }
                link.onClose = { _ in continuation.finish() }
            }
        }
        link.send(ClientMessage.hello(Hello(role: .files, session: UUID(), device: QuickCommand.deviceName)))
        let sizes = items.map { (try? FileManager.default.attributesOfItem(atPath: $0.url.path)[.size] as? Int64) ?? 0 }
        let total = Double(max(1, sizes.reduce(0, +)))
        var sent = 0.0
        for (item, size) in zip(items, sizes) {
            link.send(ClientMessage.fileBegin(FileHeader(name: item.name, size: size)))
            let handle = try FileHandle(forReadingFrom: item.url)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: ReachWire.fileChunk), !chunk.isEmpty {
                try Task.checkCancellation()
                try await link.sendAndWait(.fileChunk, chunk)
                sent += Double(chunk.count)
                progress(sent / total)
            }
            link.send(ClientMessage.fileEnd)
        }
        link.send(ClientMessage.filesDone(paste: paste))
        for await result in outcome { return try result.get() }
        throw ConnectProblem.unreachable
    }
}
