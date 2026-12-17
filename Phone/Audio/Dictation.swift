import AVFoundation
import Observation
import Speech

/// Turns speech into typing on the Mac. Recognition runs on this device; only the words leave it.
@MainActor
@Observable
final class Dictation {
    enum State: Equatable { case off, preparing, listening }

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        var date = Date()
        var text: String
    }

    private(set) var state: State = .off
    /// What's been heard since the mic was tapped.
    private(set) var heard = ""
    private(set) var history: [Entry] = Dictation.loadHistory()
    var onEdit: ((_ delete: Int, _ insert: String) -> Void)?
    var onProblem: ((String) -> Void)?

    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var feed: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var readers: [Task<Void, Never>] = []
    @ObservationIgnored private var setup: Task<Void, Never>?
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var settled = ""
    @ObservationIgnored private var typed = ""

    /// One language's view of what's being said. With two languages on, the surer one gets typed.
    private struct Track {
        var final = ""
        var maybe = ""
        var confidence = 0.0
        var weight = 0.0
        var maybeConfidence = 0.0
        var settledTo = 0.0
        var text: String { final + maybe }
        var score: Double {
            let length = Double(maybe.count)
            return weight + length > 0 ? (confidence + maybeConfidence * length) / (weight + length) : 0
        }
    }

    static func languages() async -> [Locale] {
        await SpeechTranscriber.supportedLocales.sorted {
            (Locale.current.localizedString(forIdentifier: $0.identifier) ?? "") < (Locale.current.localizedString(forIdentifier: $1.identifier) ?? "")
        }
    }

    func toggle(_ languages: [String]) { state == .off ? start(languages) : stop() }

    func start(_ languages: [String]) {
        guard state == .off else { return }
        state = .preparing
        heard = ""
        settled = ""
        typed = ""
        setup = Task {
            do {
                try await begin(languages)
                if !Task.isCancelled { state = .listening }
            } catch is CancellationError {
            } catch let problem as Problem {
                onProblem?(problem.text)
                await finish()
            } catch {
                onProblem?("Dictation couldn’t start: \(error.localizedDescription)")
                await finish()
            }
        }
    }

    private struct Problem: Error { let text: String }

    private func begin(_ identifiers: [String]) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw Problem(text: "Allow the microphone for Reach in Settings › Privacy & Security › Microphone.")
        }
        var locales: [Locale] = []
        for identifier in identifiers.isEmpty ? [Locale.current.identifier] : identifiers {
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)), !locales.contains(locale) {
                locales.append(locale)
            }
        }
        guard !locales.isEmpty else { throw Problem(text: "Dictation isn’t available in this language on this device.") }
        let transcribers = locales.map {
            SpeechTranscriber(locale: $0, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                              attributeOptions: [.transcriptionConfidence, .audioTimeRange])
        }
        if let download = try await AssetInventory.assetInstallationRequest(supporting: transcribers) {
            onProblem?("Getting this language ready. It only happens once.")
            try await download.downloadAndInstall()
        }
        try Task.checkCancellation()
        tracks = Array(repeating: Track(), count: transcribers.count)
        for (index, transcriber) in transcribers.enumerated() {
            readers.append(Task { [weak self] in
                do {
                    for try await result in transcriber.results { self?.hear(result, index) }
                } catch {
                    self?.stop()
                }
            })
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: transcribers) else {
            throw Problem(text: "Dictation isn’t available on this device.")
        }
        let analyzer = SpeechAnalyzer(modules: transcribers)
        self.analyzer = analyzer
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
        self.feed = feed
        try await analyzer.start(inputSequence: stream)
        try startMicrophone(format, feed)
    }

    private func startMicrophone(_ format: AVAudioFormat, _ feed: AsyncStream<AnalyzerInput>.Continuation) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let natural = engine.inputNode.outputFormat(forBus: 0)
        guard natural.sampleRate > 0 else { throw Problem(text: "This device’s microphone is busy.") }
        let box = ConverterBox(from: natural, to: format)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: natural) { @Sendable buffer, _ in
            if let converted = box.convert(buffer) { feed.yield(AnalyzerInput(buffer: converted)) }
        }
        try engine.start()
        self.engine = engine
    }

    func stop() {
        guard state != .off else { return }
        setup?.cancel()
        Task { await finish() }
    }

    private func finish() async {
        guard state != .off else { return }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        feed?.finish()
        feed = nil
        // Let the recogniser settle the last few words before closing up.
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        try? await Task.sleep(for: .milliseconds(150))
        analyzer = nil
        readers.forEach { $0.cancel() }
        readers.removeAll()
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            history = ([Entry(text: text)] + history).prefix(100).map(\.self)
            saveHistory()
        }
        state = .off
    }

    private func hear(_ result: SpeechTranscriber.Result, _ index: Int) {
        guard tracks.indices.contains(index) else { return }
        var total = 0.0, weight = 0.0
        for run in result.text.runs {
            let length = Double(result.text[run.range].characters.count)
            total += (run.transcriptionConfidence ?? 0.5) * length
            weight += length
        }
        let text = String(result.text.characters)
        if result.isFinal {
            tracks[index].final += text
            tracks[index].confidence += total
            tracks[index].weight += weight
            tracks[index].maybe = ""
            tracks[index].settledTo = result.range.end.seconds
        } else {
            tracks[index].maybe = text
            tracks[index].maybeConfidence = weight > 0 ? total / weight : 0
        }
        let best = tracks.max { $0.score < $1.score }?.text ?? ""
        type(settled + best)

        // Once every language has made up its mind about a stretch, it can't change any more.
        let ends = tracks.map(\.settledTo)
        if tracks.allSatisfy({ $0.maybe.isEmpty && !$0.final.isEmpty }), (ends.max() ?? 0) - (ends.min() ?? 0) < 0.6 {
            settled += best
            tracks = tracks.map { var fresh = Track(); fresh.settledTo = $0.settledTo; return fresh }
        }
    }

    /// Types only the difference, so a corrected word becomes a few deletes and a few letters.
    private func type(_ text: String) {
        guard text != typed else { return }
        let shared = zip(typed, text).prefix { $0 == $1 }.count
        onEdit?(typed.count - shared, String(text.dropFirst(shared)))
        typed = text
        heard = text
    }

    // MARK: History

    private static let file = URL.applicationSupportDirectory.appending(path: "dictation.json")

    private static func loadHistory() -> [Entry] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private func saveHistory() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(history).write(to: Self.file, options: .completeFileProtection)
    }

    func clearHistory() {
        history = []
        saveHistory()
    }

    private final class ConverterBox: @unchecked Sendable {
        private let converter: AVAudioConverter?
        private let output: AVAudioFormat
        private let same: Bool
        init(from input: AVAudioFormat, to output: AVAudioFormat) {
            same = input == output
            self.output = output
            converter = AVAudioConverter(from: input, to: output)
        }
        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if same { return buffer.copy() as? AVAudioPCMBuffer }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate) + 32
            guard let converter, let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
            var supplied = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            return error == nil && converted.frameLength > 0 ? converted : nil
        }
    }
}
