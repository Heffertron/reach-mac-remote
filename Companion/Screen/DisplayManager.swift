import AppKit
import CoreGraphics

/// The Mac's screens, plus the Reach Display: an extra one that exists only for the phone.
///
/// "Only the Reach Display" mirrors every real screen onto it, so all windows move over, and then
/// blacks the real screens out with their gamma tables. Mirroring at the phone's size does the same and
/// leaves them lit. Both changes belong to this process, so macOS undoes them by itself if Reach Companion
/// quits or crashes. Nobody can be left with a dark Mac, or a strange resolution.
@MainActor
final class DisplayManager {
    private var virtual: CGVirtualDisplay?
    private var appliedSize: CGSize?
    private(set) var only = false
    private var mirrors = false
    /// How each of the Mac's own screens was before they joined the mirror.
    private var before: [CGDirectDisplayID: (mode: CGDisplayMode?, origin: CGPoint)] = [:]
    /// Screens the test leaves out of it.
    var leavesAlone: Set<CGDirectDisplayID> = []
    private var gammaTimer: Timer?

    var darkenOthers = true { didSet { if only { updateGamma() } } }
    /// Screens came, went or changed shape.
    var onChange: (() -> Void)?
    private var changeTask: Task<Void, Never>?

    var virtualID: CGDirectDisplayID? { virtual?.displayID }

    init() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, info in
            guard !flags.contains(.beginConfigurationFlag), let info else { return }
            let manager = Unmanaged<DisplayManager>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { manager.screensChanged() } }
        }, pointer)
    }

    private func screensChanged() {
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            // A single change arrives as a burst of callbacks.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            if only { updateGamma() }
            onChange?()
        }
    }

    // MARK: Listing

    func displays() -> [DisplayInfo] {
        active().filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.map { id in
            let bounds = CGDisplayBounds(id)
            return DisplayInfo(id: id, name: name(of: id), width: bounds.width, height: bounds.height,
                               isVirtual: id == virtualID, isMain: CGDisplayIsMain(id) != 0)
        }
        .sorted { ($0.isVirtual ? 0 : 1, $0.isMain ? 0 : 1, $0.id) < ($1.isVirtual ? 0 : 1, $1.isMain ? 0 : 1, $1.id) }
    }

    func active() -> [CGDirectDisplayID] { list(CGGetActiveDisplayList) }
    private func physical() -> [CGDirectDisplayID] { list(CGGetOnlineDisplayList).filter { $0 != virtualID && !leavesAlone.contains($0) } }

    private func list(_ call: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError)
        -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard call(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private func name(of id: CGDirectDisplayID) -> String {
        if id == virtualID { return "Reach Display" }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id }
        return screen?.localizedName ?? (CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display")
    }

    // MARK: The Reach Display

    /// Returns once macOS has the display in the requested shape.
    func apply(_ request: VirtualDisplayRequest) async -> Bool {
        guard request.on else {
            removeVirtual()
            return true
        }
        let size = request.size.shaped(toAspect: request.aspect.map { CGFloat($0) })
        if virtual == nil {
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.name = "Reach Display"
            descriptor.queue = .main
            descriptor.maxPixelsWide = 4096
            descriptor.maxPixelsHigh = 4096
            descriptor.sizeInMillimeters = CGSize(width: 340, height: 212)
            descriptor.vendorID = 0x5245
            descriptor.productID = 0x4143
            descriptor.serialNum = 1
            virtual = CGVirtualDisplay(descriptor: descriptor)
            appliedSize = nil
        }
        guard let virtual else { return false }
        if appliedSize != size {
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = 1
            settings.modes = [CGVirtualDisplayMode(width: UInt32(size.width), height: UInt32(size.height), refreshRate: 60)]
            guard virtual.apply(settings) else { return false }
            appliedSize = size
        }
        for turn in 0..<40 {
            if isSharp(virtual.displayID, at: size), active().contains(virtual.displayID) { break }
            // macOS sometimes opens a tall display at twice the room and half the detail, which makes everything tiny.
            if turn % 8 == 5 { sharpen(virtual.displayID, at: size) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // A newer request has taken over, and will finish the job.
        guard !Task.isCancelled, active().contains(virtual.displayID) else { return false }
        mirrors = request.mirrors ?? false
        // Already mirrored and only the shape is new: saying it again makes the Mac's own screens follow.
        if request.only || only { setOnly(request.only) }
        if mirrors, !only {
            // An extra screen isn't what they asked for, so leave the Mac as it was.
            removeVirtual()
            return false
        }
        return true
    }

    private func isSharp(_ id: CGDirectDisplayID, at size: CGSize) -> Bool {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return false }
        return CGDisplayBounds(id).size == size && mode.pixelWidth == Int(size.width) * 2
    }

    private func sharpen(_ id: CGDirectDisplayID, at size: CGSize) {
        let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
        guard let mode = all.first(where: { $0.width == Int(size.width) && $0.height == Int(size.height) && $0.pixelWidth == $0.width * 2 }) else { return }
        configure { CGConfigureDisplayWithDisplayMode($0, id, mode, nil) }
    }

    func removeVirtual() {
        if only { setOnly(false) }
        virtual = nil
        appliedSize = nil
    }

    private func setOnly(_ on: Bool) {
        guard let virtualID else { only = false; return }
        if on {
            if !only { for id in physical() { before[id] = (CGDisplayCopyDisplayMode(id), CGDisplayBounds(id).origin) } }
            let worked = configure { config in
                for id in physical() { CGConfigureDisplayMirrorOfDisplay(config, id, virtualID) }
            }
            only = only || worked
        } else {
            only = false
            configure { config in
                for id in physical() { CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay) }
            }
            // macOS ignores a screen's mode while it's still leaving the mirror, so this is a step of its own.
            configure { config in
                for id in physical() {
                    guard let was = before[id] else { continue }
                    if let mode = was.mode { CGConfigureDisplayWithDisplayMode(config, id, mode, nil) }
                    CGConfigureDisplayOrigin(config, id, Int32(was.origin.x), Int32(was.origin.y))
                }
            }
            before = [:]
        }
        updateGamma()
    }

    /// Makes one change to the screens. `.forAppOnly`: macOS undoes it when this process ends, however it ends.
    @discardableResult
    private func configure(_ change: (CGDisplayConfigRef) -> Void) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        change(config)
        return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
    }

    private func updateGamma() {
        gammaTimer?.invalidate()
        gammaTimer = nil
        guard only, darkenOthers, !mirrors else {
            CGDisplayRestoreColorSyncSettings()
            return
        }
        darken()
        // Night Shift, True Tone and display utilities rewrite the same tables, so keep them black.
        gammaTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.darken() }
        }
    }

    private func darken() {
        for id in physical() { CGSetDisplayTransferByFormula(id, 0, 0, 1, 0, 0, 1, 0, 0, 1) }
    }
}
