import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Send to Mac" in the share sheet. Files go straight to the Mac, into Downloads › Reach.
@objc(ShareController)
final class ShareController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        model.finish = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        model.start(items.flatMap { $0.attachments ?? [] })
    }
}

@MainActor
@Observable
final class ShareModel {
    enum State: Equatable { case choosing, reading, sending(Double), done(Int), failed(String) }

    private(set) var state = State.reading
    private(set) var macs = MacStore.load()
    private(set) var target: PairedMac?
    @ObservationIgnored var finish: () -> Void = {}
    @ObservationIgnored private var providers: [NSItemProvider] = []
    @ObservationIgnored private var work: Task<Void, Never>?

    func start(_ providers: [NSItemProvider]) {
        self.providers = providers
        switch macs.count {
        case 0: state = .failed("Pair a Mac in Reach first.")
        case 1: send(to: macs[0])
        default: state = .choosing
        }
    }

    func send(to mac: PairedMac) {
        target = mac
        state = .reading
        work = Task {
            var items: [FileSender.Item] = []
            defer { for item in items { try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent()) } }
            for provider in providers { if let item = await Self.read(provider) { items.append(item) } }
            guard !items.isEmpty else { return state = .failed("Reach couldn’t read that.") }
            state = .sending(0)
            do {
                try await FileSender.send(items, to: mac, paste: false) { done in
                    DispatchQueue.main.async { MainActor.assumeIsolated { if case .sending = self.state { self.state = .sending(done) } } }
                }
                state = .done(items.count)
                try? await Task.sleep(for: .seconds(1.1))
                finish()
            } catch is CancellationError {
            } catch { state = .failed((error as? ConnectProblem)?.advice ?? "That couldn’t be sent.") }
        }
    }

    func cancel() {
        work?.cancel()
        finish()
    }

    private static func read(_ provider: NSItemProvider) async -> FileSender.Item? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(for: .item) { url, _, _ in
                guard let url else { return continuation.resume(returning: nil) }
                // The original disappears as soon as this returns, so keep a copy.
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
                let copy = folder.appending(path: url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: .init(name: url.lastPathComponent, url: copy))
                } catch { continuation.resume(returning: nil) }
            }
        }
    }
}

struct ShareView: View {
    var model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                switch model.state {
                case .choosing:
                    List(model.macs) { mac in Button { model.send(to: mac) } label: { Label(mac.name, systemImage: mac.symbol) } }
                case .reading:
                    ProgressView(model.target.map { "Connecting to \($0.name)" } ?? "Getting ready")
                case .sending(let done):
                    ProgressView(value: done) { Text("Sending to \(model.target?.name ?? "your Mac")") }.frame(maxWidth: 280)
                case .done(let count):
                    Label(count == 1 ? "Sent" : "Sent \(count) files", systemImage: "checkmark.circle.fill").font(.title3.weight(.semibold))
                    Text("In Downloads › Reach on your Mac").foregroundStyle(.secondary)
                case .failed(let reason):
                    Label("Not Sent", systemImage: "exclamationmark.triangle").font(.title3.weight(.semibold))
                    Text(reason).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
            }
            .padding(model.state == .choosing ? 0 : 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Send to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { model.cancel() } } }
        }
        .tint(Color(red: 0.10, green: 0.66, blue: 0.60))
    }
}
