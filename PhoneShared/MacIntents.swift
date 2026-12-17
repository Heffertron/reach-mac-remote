import AppIntents
import WidgetKit

struct MacEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacQuery()

    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", image: .init(systemName: "laptopcomputer")) }

    init(_ mac: PairedMac) {
        id = mac.id
        name = mac.name
    }
}

struct MacQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MacEntity] {
        MacStore.load().filter { identifiers.contains($0.id) }.map(MacEntity.init)
    }
    func suggestedEntities() async throws -> [MacEntity] { MacStore.load().map(MacEntity.init) }
    func defaultResult() async -> MacEntity? { MacStore.selected.map(MacEntity.init) }
}

enum IntentProblem: Error, CustomLocalizedStringResourceConvertible {
    case notPaired
    case failed(String)
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notPaired: "Pair a Mac in Reach first."
        case .failed(let reason): "\(reason)"
        }
    }
}

/// What Siri, a shortcut or a control opened the app to do.
enum PendingOpen {
    static let arrived = Notification.Name("reach.pendingOpen")

    static func set(_ action: String, _ mac: PairedMac) {
        SharedStore.set("\(action):\(mac.id)", for: "pendingOpen")
        // The app may be on screen already, with nothing else to tell it to look.
        NotificationCenter.default.post(name: arrived, object: nil)
    }
}

private func resolve(_ entity: MacEntity?) throws -> PairedMac {
    let macs = MacStore.load()
    if let entity, let mac = macs.first(where: { $0.id == entity.id }) { return mac }
    guard let mac = MacStore.selected else { throw IntentProblem.notPaired }
    return mac
}

private func refreshWidgets() {
    WidgetCenter.shared.reloadAllTimelines()
    ControlCenter.shared.reloadAllControls()
}

struct LockMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock Mac"
    static let description = IntentDescription("Locks your Mac’s screen.")
    @Parameter(title: "Mac") var mac: MacEntity?

    init() {}
    init(_ mac: PairedMac) { self.mac = MacEntity(mac) }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try resolve(mac)
        do { try await QuickCommand.run(.action(.lock), on: target) }
        catch let problem as ConnectProblem { throw IntentProblem.failed(problem.advice) }
        refreshWidgets()
        return .result(dialog: "\(target.name) is locked.")
    }
}

struct SleepMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Put Mac to Sleep"
    static let description = IntentDescription("Locks your Mac and puts it to sleep. Away from home, a sleeping Mac may not wake again until someone is there.")
    @Parameter(title: "Mac") var mac: MacEntity?

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try resolve(mac)
        do { try await QuickCommand.run(.action(.sleep), on: target) }
        catch let problem as ConnectProblem { throw IntentProblem.failed(problem.advice) }
        refreshWidgets()
        return .result(dialog: "\(target.name) is going to sleep.")
    }
}

struct WakeMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Mac"
    static let description = IntentDescription("Wakes your Mac to its lock screen. Works best on the same network as your Mac.")
    @Parameter(title: "Mac") var mac: MacEntity?

    init() {}
    init(_ mac: PairedMac) { self.mac = MacEntity(mac) }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try resolve(mac)
        do { _ = try await QuickCommand.wake(target) }
        catch { throw IntentProblem.failed("\(target.name) didn’t wake up.") }
        refreshWidgets()
        return .result(dialog: "\(target.name) is awake.")
    }
}

/// Opens the app, because reading the saved password always needs Face ID or Touch ID.
struct UnlockMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Unlock Mac"
    static let description = IntentDescription("Opens Reach and unlocks your Mac with Face ID or Touch ID.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Mac") var mac: MacEntity?

    init() {}
    init(_ mac: PairedMac) { self.mac = MacEntity(mac) }

    func perform() async throws -> some IntentResult {
        let target = try resolve(mac)
        PendingOpen.set("unlock", target)
        return .result()
    }
}

struct ConnectMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description = IntentDescription("Opens Reach and shows your Mac’s screen.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Mac") var mac: MacEntity?

    init() {}
    init(_ mac: PairedMac) { self.mac = MacEntity(mac) }

    func perform() async throws -> some IntentResult {
        let target = try resolve(mac)
        PendingOpen.set("connect", target)
        return .result()
    }
}
