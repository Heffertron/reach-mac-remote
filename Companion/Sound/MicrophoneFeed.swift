import AVFoundation
import CoreAudio

/// Plays the phone's microphone into Reach Microphone, the virtual device that Mac apps can listen to.
///
/// The driver has two ends: a microphone everyone sees, and a hidden output that only this class uses.
/// Whatever goes into the output comes out of the microphone.
final class MicrophoneFeed: @unchecked Sendable {
    static let microphoneUID = "com.chrishefferman.reach.microphone"
    static let feedUID = "com.chrishefferman.reach.microphone.feed"

    static var microphone: AudioObjectID? { AudioDevices.device(uid: microphoneUID) }
    static var isInstalled: Bool { microphone != nil }

    private let decoder = OpusDecoder(channels: 1)
    private let ring = SampleRing(channels: 1)
    private var device: AudioObjectID?
    private var proc: AudioDeviceIOProcID?

    func start() -> Bool {
        guard proc == nil else { return true }
        guard let device = AudioDevices.device(uid: Self.feedUID) else { return false }
        ring.reset()
        let ring = ring
        var id: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&id, device, nil) { _, _, _, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), buffer.mNumberChannels > 0 else { continue }
                ring.read(into: data, frames: Int(buffer.mDataByteSize) / 4 / Int(buffer.mNumberChannels),
                          channels: Int(buffer.mNumberChannels))
            }
        }
        guard status == noErr, let id else { return false }
        guard AudioDeviceStart(device, id) == noErr else {
            AudioDeviceDestroyIOProcID(device, id)
            return false
        }
        self.device = device
        proc = id
        return true
    }

    func stop() {
        guard let device, let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.device = nil
        self.proc = nil
    }

    func receive(_ packet: Data) {
        guard let buffer = decoder?.decode(packet), let samples = buffer.floatChannelData else { return }
        ring.write([UnsafePointer(samples[0])], frames: Int(buffer.frameLength))
    }
}

/// Makes Reach Microphone the Mac's input while the phone is talking, then puts the old one back.
/// It only undoes what it did: an input someone picked by hand stays picked.
@MainActor
final class InputSwitcher {
    private var previous: AudioObjectID?

    func useMicrophone() {
        guard let microphone = MicrophoneFeed.microphone, let current = AudioDevices.defaultInput, current != microphone else { return }
        previous = current
        AudioDevices.setDefaultInput(microphone)
    }

    func restore() {
        defer { previous = nil }
        guard let previous, AudioDevices.defaultInput == MicrophoneFeed.microphone else { return }
        AudioDevices.setDefaultInput(previous)
    }
}
