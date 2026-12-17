import AppKit
import CoreMedia
@preconcurrency import ScreenCaptureKit
import VideoToolbox

/// Captures one display, compresses it, and paces what it sends to what the connection can carry.
///
/// The rule that keeps it responsive: never queue pictures. If the phone hasn't confirmed the last few,
/// new ones replace each other here until there's room, so a slow link shows fewer frames, not old ones.
final class ScreenStreamer: NSObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "reach.capture", qos: .userInteractive)

    /// Called on an internal queue.
    var onFrame: ((VideoFrame) -> Void)?
    var onProblem: ((String) -> Void)?

    // Everything below is only touched on `queue`.
    private var stream: SCStream?
    private var generation = 0
    private var target: (display: CGDirectDisplayID, request: VideoRequest, cursor: Bool)?
    private var encoder: VTCompressionSession?
    private var encoderSize = CGSize.zero
    private var pace = Pace(remote: false, quality: .automatic)
    private var latest: CVPixelBuffer?
    private var waiting = false
    private var needsKey = true
    private var sequence: UInt32 = 0
    private var inFlight: [(sequence: UInt32, sent: CFTimeInterval)] = []
    private var lastChange: CFTimeInterval = 0
    private var touchUps = 0
    private var restarts = 0

    // MARK: Control

    func start(display: CGDirectDisplayID, request: VideoRequest, showsCursor: Bool) {
        queue.async { [self] in
            target = (display, request, showsCursor)
            restarts = 0
            begin()
        }
    }

    func stop() {
        queue.async { [self] in
            target = nil
            generation += 1
            teardown()
        }
    }

    func acknowledge(_ acknowledged: UInt32) {
        queue.async { [self] in
            let now = CACurrentMediaTime()
            if let match = inFlight.last(where: { $0.sequence == acknowledged }) {
                if pace.confirm(delay: now - match.sent, now: now) { applyBitRate() }
            }
            inFlight.removeAll { $0.sequence <= acknowledged }
            if waiting { encodeLatest() }
        }
    }

    func requestKeyFrame() {
        queue.async { [self] in
            needsKey = true
            inFlight.removeAll()
            waiting = latest != nil
            encodeLatest()
        }
    }

    /// Lets the command-line test feed pictures without Screen Recording permission.
    func supply(_ buffer: CVPixelBuffer, request: VideoRequest) {
        queue.async { [self] in
            if target == nil {
                target = (0, request, false)
                pace = Pace(remote: request.remote, quality: request.quality)
            }
            changed(buffer)
        }
    }

    // MARK: Capture

    private func begin() {
        generation += 1
        let run = generation
        teardown()
        guard let target, !target.request.paused else { return }
        pace = Pace(remote: target.request.remote, quality: target.request.quality)
        Task { [weak self] in
            do {
                guard let content = try await Self.content(for: target.display) else {
                    self?.retry(run, "That display isn’t available.")
                    return
                }
                let filter = SCContentFilter(display: content, excludingWindows: [])
                let scale = CGFloat(filter.pointPixelScale)
                var size = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
                let limit = CGFloat(self?.pace.longestSide(phone: target.request.maxPixels) ?? 2560)
                let shrink = min(1, limit / max(size.width, size.height))
                size = CGSize(width: (size.width * shrink / 2).rounded() * 2, height: (size.height * shrink / 2).rounded() * 2)

                let configuration = SCStreamConfiguration()
                configuration.width = Int(size.width)
                configuration.height = Int(size.height)
                configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                configuration.colorSpaceName = CGColorSpace.sRGB
                configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(self?.pace.framesPerSecond ?? 30))
                configuration.queueDepth = 6
                configuration.showsCursor = target.cursor
                configuration.scalesToFit = true

                guard let self else { return }
                let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                queue.async {
                    guard run == self.generation else {
                        stream.stopCapture { _ in }
                        return
                    }
                    self.stream = stream
                    self.restarts = 0
                }
            } catch {
                self?.retry(run, error.localizedDescription)
            }
        }
    }

    /// A display that was just added takes a moment to show up.
    private static func content(for display: CGDirectDisplayID) async throws -> SCDisplay? {
        for _ in 0..<12 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let match = content.displays.first(where: { $0.displayID == display }) { return match }
            try await Task.sleep(for: .milliseconds(150))
        }
        return nil
    }

    private func retry(_ run: Int, _ reason: String) {
        queue.async { [self] in
            guard run == generation, target != nil else { return }
            restarts += 1
            if restarts == 3 { onProblem?(reason) }
            queue.asyncAfter(deadline: .now() + min(Double(restarts) * 0.4, 4)) { [weak self] in
                guard let self, run == generation else { return }
                begin()
            }
        }
    }

    private func teardown() {
        stream?.stopCapture { _ in }
        stream = nil
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        encoderSize = .zero
        latest = nil
        waiting = false
        needsKey = true
        inFlight.removeAll()
    }

    // MARK: Encoding

    private func changed(_ buffer: CVPixelBuffer) {
        latest = buffer
        waiting = true
        lastChange = CACurrentMediaTime()
        touchUps = 0
        encodeLatest()
    }

    private func encodeLatest() {
        let now = CACurrentMediaTime()
        // A confirmation that never comes must not freeze the picture.
        if let oldest = inFlight.first, now - oldest.sent > 2.5 {
            inFlight.removeAll()
            needsKey = true
        }
        guard waiting, let latest, inFlight.count < pace.window else { return }
        waiting = false
        encode(latest)
    }

    private func encode(_ buffer: CVPixelBuffer) {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        if encoder == nil || encoderSize != size { makeEncoder(size) }
        guard let encoder else { return }
        sequence &+= 1
        let current = sequence
        let key = needsKey
        needsKey = false
        inFlight.append((current, CACurrentMediaTime()))
        let properties = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary : nil
        let time = CMTime(value: CMTimeValue(CACurrentMediaTime() * 1_000_000), timescale: 1_000_000)
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: buffer, presentationTimeStamp: time,
                                                     duration: .invalid, frameProperties: properties,
                                                     infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self else { return }
            let frame = status == noErr ? sample.flatMap { Self.frame(from: $0, sequence: current, size: size) } : nil
            queue.async {
                guard let frame else {
                    // The encoder skipped it to stay within its budget. Try the same picture again shortly.
                    self.inFlight.removeAll { $0.sequence == current }
                    if key { self.needsKey = true }
                    self.waiting = true
                    self.queue.asyncAfter(deadline: .now() + 0.03) { self.encodeLatest() }
                    return
                }
                self.onFrame?(frame)
                self.scheduleTouchUp()
            }
        }
        if status != noErr {
            inFlight.removeAll { $0.sequence == current }
            VTCompressionSessionInvalidate(encoder)
            self.encoder = nil
            needsKey = true
        }
    }

    /// Once things stop moving, the same picture goes out a few more times. Each pass spends its bits on
    /// what the last one blurred, so text turns sharp about half a second after scrolling stops.
    private func scheduleTouchUp() {
        let change = lastChange
        guard touchUps < 5 else { return }
        queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, change == lastChange, touchUps < 5, inFlight.isEmpty, !waiting, let latest else { return }
            touchUps += 1
            encode(latest)
        }
    }

    private func makeEncoder(_ size: CGSize) {
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        var session: VTCompressionSession?
        let specification = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(size.width), height: Int32(size.height),
                                         codecType: kCMVideoCodecType_HEVC, encoderSpecification: specification,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
                                         refcon: nil, compressionSessionOut: &session) == noErr, let session else {
            onProblem?("This Mac couldn’t start its video encoder.")
            return
        }
        let settings: [CFString: CFTypeRef] = [
            kVTCompressionPropertyKey_RealTime: kCFBooleanTrue,
            kVTCompressionPropertyKey_AllowFrameReordering: kCFBooleanFalse,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: pace.framesPerSecond as CFNumber,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 1_000_000 as CFNumber,
            kVTCompressionPropertyKey_AverageBitRate: Int(pace.bitRate) as CFNumber,
            kVTCompressionPropertyKey_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCMFormatDescriptionTransferFunction_sRGB,
            kVTCompressionPropertyKey_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in settings { VTSessionSetProperty(session, key: key, value: value) }
        VTCompressionSessionPrepareToEncodeFrames(session)
        encoder = session
        encoderSize = size
        needsKey = true
    }

    private func applyBitRate() {
        guard let encoder else { return }
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(pace.bitRate) as CFNumber)
    }

    private static func frame(from sample: CMSampleBuffer, sequence: UInt32, size: CGSize) -> VideoFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var payload = Data(count: CMBlockBufferGetDataLength(block))
        let copied = payload.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        guard copied == noErr else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var sets: [Data] = []
        if isKey, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                               nalUnitHeaderLengthOut: nil)
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var length = 0
                if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &length,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer {
                    sets.append(Data(bytes: pointer, count: length))
                }
            }
        }
        return VideoFrame(sequence: sequence, isKey: isKey, width: Int(size.width), height: Int(size.height),
                          parameterSets: sets, payload: payload)
    }
}

extension ScreenStreamer: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sample.imageBuffer else { return }
        changed(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            guard stream === self.stream || self.stream == nil else { return }
            self.stream = nil
            retry(generation, error.localizedDescription)
        }
    }
}

/// Decides how many bits a second the link can take, from how long each picture takes to be confirmed.
struct Pace {
    let framesPerSecond: Int
    private(set) var bitRate: Double
    private let floor = 350_000.0
    private let ceiling: Double
    private let quality: PictureQuality
    private let remote: Bool
    private var best = 0.05
    private var bestUntil: CFTimeInterval = 0
    private var lastChange: CFTimeInterval = 0

    init(remote: Bool, quality: PictureQuality) {
        self.remote = remote
        self.quality = quality
        switch (quality, remote) {
        case (.dataSaver, _): (bitRate, ceiling, framesPerSecond) = (1_200_000, 2_500_000, 20)
        case (.automatic, true): (bitRate, ceiling, framesPerSecond) = (4_000_000, 14_000_000, 30)
        case (.sharp, true): (bitRate, ceiling, framesPerSecond) = (6_000_000, 25_000_000, 30)
        case (.automatic, false): (bitRate, ceiling, framesPerSecond) = (16_000_000, 40_000_000, 60)
        case (.sharp, false): (bitRate, ceiling, framesPerSecond) = (24_000_000, 60_000_000, 60)
        }
    }

    /// How many unconfirmed pictures may be on their way at once.
    var window: Int { min(24, max(2, Int((best + 0.07) * Double(framesPerSecond)) + 1)) }

    func longestSide(phone: Int) -> Int {
        // Room to zoom in without the picture going soft.
        switch quality {
        case .dataSaver: 1600
        case .automatic: remote ? 2560 : max(2880, min(3840, phone))
        case .sharp: 3840
        }
    }

    /// Returns true when the bit rate moved enough to tell the encoder.
    mutating func confirm(delay: CFTimeInterval, now: CFTimeInterval) -> Bool {
        if delay < best || now > bestUntil {
            best = max(0.002, min(delay, 0.6))
            bestUntil = now + 12
        }
        let queueing = delay - best
        if queueing > 0.12, now - lastChange > 0.35 {
            bitRate = max(floor, bitRate * (queueing > 0.4 ? 0.6 : 0.8))
        } else if queueing < 0.05, now - lastChange > 0.5, bitRate < ceiling {
            bitRate = min(ceiling, bitRate * 1.08)
        } else {
            return false
        }
        lastChange = now
        return true
    }
}
