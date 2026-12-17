import AudioToolbox
import CoreAudio
import Foundation

/// Small wrappers over Core Audio's property calls.
enum AudioDevices {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr
        } ? value : nil
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address
        var value = value
        return withUnsafePointer(to: &value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    /// Finds hidden devices too, unlike the list of all devices.
    static func device(uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var name = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &name) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static var defaultOutput: AudioObjectID? { Self.get(system, address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) }
    static var defaultInput: AudioObjectID? { Self.get(system, address(kAudioHardwarePropertyDefaultInputDevice), AudioObjectID(0)) }
    static func setDefaultInput(_ id: AudioObjectID) { set(system, address(kAudioHardwarePropertyDefaultInputDevice), id) }

    static func isRunning(_ id: AudioObjectID) -> Bool {
        (get(id, address(kAudioDevicePropertyDeviceIsRunningSomewhere), UInt32(0)) ?? 0) != 0
    }
}

/// Silences the Mac's speakers while its sound plays on the phone, then puts them back as they were.
/// The capture happens before the volume, so the phone still hears everything.
@MainActor
final class SpeakerMute {
    private var changed: (device: AudioObjectID, mute: UInt32?, volume: Float32?)?

    func mute() {
        guard changed == nil, let device = AudioDevices.defaultOutput else { return }
        let muteAddress = AudioDevices.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        if let was = AudioDevices.get(device, muteAddress, UInt32(0)), AudioDevices.set(device, muteAddress, UInt32(1)) {
            changed = (device, was, nil)
            return
        }
        let volume = AudioDevices.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        if let was = AudioDevices.get(device, volume, Float32(0)), AudioDevices.set(device, volume, Float32(0)) {
            changed = (device, nil, was)
        }
    }

    func restore() {
        guard let changed else { return }
        self.changed = nil
        if let mute = changed.mute {
            AudioDevices.set(changed.device, AudioDevices.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput), mute)
        }
        if let volume = changed.volume {
            AudioDevices.set(changed.device, AudioDevices.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                                  kAudioDevicePropertyScopeOutput), volume)
        }
    }
}
