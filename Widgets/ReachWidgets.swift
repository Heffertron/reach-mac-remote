import AppIntents
import SwiftUI
import WidgetKit

@main
struct ReachWidgets: WidgetBundle {
    var body: some Widget {
        MacWidget()
        ConnectControl()
        UnlockControl()
        LockControl()
        WakeControl()
    }
}

// MARK: - Home Screen

struct ChooseMacIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Mac"
    @Parameter(title: "Mac") var mac: MacEntity?
}

struct MacEntry: TimelineEntry {
    var date: Date
    var mac: PairedMac?
    var others: [PairedMac] = []
    var snapshot: MacSnapshot?

    var status: String {
        guard mac != nil else { return "No Mac paired" }
        guard let snapshot else { return "Not checked yet" }
        if snapshot.asleep { return "Asleep" }
        if !snapshot.reachable { return "Not answering" }
        return snapshot.status.locked ? "Locked" : "Unlocked"
    }

    var symbol: String {
        guard let snapshot, snapshot.reachable else { return snapshot?.asleep == true ? "moon.zzz" : "wifi.slash" }
        return snapshot.status.locked ? "lock.fill" : "lock.open.fill"
    }

    var isUp: Bool { snapshot?.reachable == true }
}

struct MacProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MacEntry { MacEntry(date: .now) }

    func snapshot(for configuration: ChooseMacIntent, in context: Context) async -> MacEntry { entry(for: configuration) }

    func timeline(for configuration: ChooseMacIntent, in context: Context) async -> Timeline<MacEntry> {
        if let mac = entry(for: configuration).mac {
            // Something may have just recorded a fresh answer, and asking again would only cost time.
            let age = MacStore.snapshot(of: mac.id).map { Date().timeIntervalSince($0.date) } ?? .infinity
            if age > 20 { _ = try? await QuickCommand.run(nil, on: mac, timeout: 6) }
        }
        return Timeline(entries: [entry(for: configuration)], policy: .after(.now.addingTimeInterval(20 * 60)))
    }

    private func entry(for configuration: ChooseMacIntent) -> MacEntry {
        let macs = MacStore.load()
        let mac = macs.first { $0.id == configuration.mac?.id } ?? MacStore.selected
        return MacEntry(date: .now, mac: mac, others: macs.filter { $0.id != mac?.id }, snapshot: mac.flatMap { MacStore.snapshot(of: $0.id) })
    }
}

struct MacWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "mac", intent: ChooseMacIntent.self, provider: MacProvider()) { entry in
            MacWidgetView(entry: entry).containerBackground(for: .widget) { Color(red: 0.075, green: 0.082, blue: 0.096) }
        }
        .configurationDisplayName("Your Mac")
        .description("See how your Mac is doing, and connect, lock, unlock or wake it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular])
    }
}

struct MacWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: MacEntry
    private let accent = Color(red: 0.10, green: 0.66, blue: 0.60)

    private func link(_ action: String, _ mac: PairedMac) -> URL { URL(string: "reach://\(action)/\(mac.id)")! }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .systemSmall: small
            case .systemMedium: medium
            default: large
            }
        }
        .widgetURL(entry.mac.map { link("connect", $0) })
        .foregroundStyle(.white)
    }

    private var battery: some View {
        Group {
            if let level = entry.snapshot?.status.battery {
                Label("\(level)%", systemImage: entry.snapshot?.status.charging == true ? "battery.100percent.bolt" : level > 60 ? "battery.75percent" : level > 25 ? "battery.50percent" : "battery.25percent")
                    .font(.caption).foregroundStyle(level <= 20 && entry.snapshot?.status.charging != true ? .red : .white.opacity(0.65))
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: entry.mac?.symbol ?? "laptopcomputer").font(.title2).foregroundStyle(accent).widgetAccentable()
            Text(entry.mac?.name ?? "Reach").font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            Label(entry.status, systemImage: entry.symbol).font(.caption).foregroundStyle(.white.opacity(0.65))
            battery
        }
    }

    private var small: some View {
        VStack(alignment: .leading) {
            heading
            Spacer(minLength: 4)
            if let mac = entry.mac {
                HStack {
                    Text(entry.isUp ? "Connect" : "Open").font(.caption.weight(.semibold))
                    Spacer()
                    if entry.isUp, entry.snapshot?.status.locked == false { act("lock", "Lock", LockMacIntent(mac)) } else if !entry.isUp { act("sun.max", "Wake", WakeMacIntent(mac)) }
                }
            } else { Text("Open Reach to pair").font(.caption) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func act(_ symbol: String, _ name: String, _ intent: some AppIntent) -> some View {
        Button(intent: intent) { Image(systemName: symbol).font(.callout.weight(.semibold)).frame(width: 34, height: 34).background(.white.opacity(0.14), in: .circle) }
            .buttonStyle(.plain).accessibilityLabel(name)
    }

    private var medium: some View {
        HStack(spacing: 16) {
            heading.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let mac = entry.mac { buttons(mac).frame(width: 150) }
        }
    }

    private func buttons(_ mac: PairedMac) -> some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                SwiftUI.Link(destination: link("connect", mac)) { tile("macbook.and.iphone", "Connect", filled: true) }
                SwiftUI.Link(destination: link("unlock", mac)) { tile("lock.open", "Unlock") }
            }
            GridRow {
                Button(intent: LockMacIntent(mac)) { tile("lock", "Lock") }.buttonStyle(.plain)
                Button(intent: WakeMacIntent(mac)) { tile("sun.max", "Wake") }.buttonStyle(.plain)
            }
        }
    }

    private func tile(_ symbol: String, _ name: String, filled: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.body.weight(.semibold))
            Text(name).font(.caption2.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(filled ? AnyShapeStyle(accent) : AnyShapeStyle(.white.opacity(0.12)), in: .rect(cornerRadius: 14, style: .continuous))
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            if let mac = entry.mac { buttons(mac).frame(height: 150) }
            ForEach(entry.others.prefix(2)) { mac in
                SwiftUI.Link(destination: link("connect", mac)) {
                    HStack {
                        Label(mac.name, systemImage: mac.symbol).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .padding(12).background(.white.opacity(0.08), in: .rect(cornerRadius: 12))
                }
            }
            Spacer(minLength: 0)
            if let date = entry.snapshot?.date { Text("Checked \(date, style: .relative) ago").font(.caption2).foregroundStyle(.white.opacity(0.5)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circular: some View {
        ZStack {
            if let level = entry.snapshot?.status.battery, entry.isUp {
                Gauge(value: Double(level), in: 0...100) { Image(systemName: "laptopcomputer") } currentValueLabel: { Text("\(level)") }.gaugeStyle(.accessoryCircular)
            } else {
                AccessoryWidgetBackground()
                Image(systemName: entry.symbol).font(.title3)
            }
        }
        .accessibilityLabel("\(entry.mac?.name ?? "Mac"), \(entry.status)")
    }

    private var rectangular: some View {
        VStack(alignment: .leading) {
            Label(entry.mac?.name ?? "Reach", systemImage: "laptopcomputer").font(.headline).lineLimit(1)
            Text(entry.status)
            if let level = entry.snapshot?.status.battery { Text("Battery \(level)%").foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Control Center, Lock Screen and Action button

struct ConnectControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "connect") {
            ControlWidgetButton(action: ConnectMacIntent()) { Label("Connect to Mac", systemImage: "macbook.and.iphone") }
        }
        .displayName("Connect to Mac")
    }
}

struct UnlockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "unlock") {
            ControlWidgetButton(action: UnlockMacIntent()) { Label("Unlock Mac", systemImage: "lock.open") }
        }
        .displayName("Unlock Mac")
    }
}

struct LockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "lock") {
            ControlWidgetButton(action: LockMacIntent()) { Label("Lock Mac", systemImage: "lock") }
        }
        .displayName("Lock Mac")
    }
}

struct WakeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "wake") {
            ControlWidgetButton(action: WakeMacIntent()) { Label("Wake Mac", systemImage: "sun.max") }
        }
        .displayName("Wake Mac")
    }
}
