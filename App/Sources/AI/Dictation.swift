import AVFoundation
import PCBCore
import Speech

/// Dictating into the Ask field: what's said is written there as it's
/// heard, for the person to read over, fix and send. One tap starts it, one
/// stops it; nothing is sent by a pause.
///
/// It uses SpeechAnalyzer's transcriber, the speech model of iOS and macOS
/// 26, which hears part names ("ESP32", "USB-C") far better than the older
/// on-device recognizer Talk uses.
@MainActor
@Observable
final class Dictation {
    enum State: Equatable {
        case off
        /// Asking for the microphone, or fetching the speech model the
        /// first time.
        case preparing
        case listening
        /// Stopped: the last words are being written.
        case finishing
    }

    private(set) var state = State.off
    /// The speech model is being downloaded, the first time.
    private(set) var downloading = false
    var isOn: Bool { state != .off }

    private unowned let editor: EditorModel
    @ObservationIgnored private let audio = AVAudioEngine()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var feed: AnalyzerFeed?
    @ObservationIgnored private var results: Task<Void, Never>?
    @ObservationIgnored private var tapped = false
    /// Counts starts and stops: what an earlier one hears is void.
    @ObservationIgnored private var generation = 0
    /// What the field held before; what's been heard for good; what's
    /// being heard and may still change.
    @ObservationIgnored private var base = ""
    @ObservationIgnored private var finalized = ""
    @ObservationIgnored private var volatile = ""
    /// What this wrote last, to notice the person typing in between.
    @ObservationIgnored private var written = ""

    init(editor: EditorModel) {
        self.editor = editor
    }

    func toggle() {
        switch state {
        case .off: start()
        case .preparing: cancel()
        case .listening: stop()
        case .finishing: break
        }
    }

    func start() {
        guard state == .off else { return }
        editor.stopTalking()
        state = .preparing
        generation += 1
        let mine = generation
        base = editor.requestDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        finalized = ""
        volatile = ""
        written = editor.requestDraft
        Task {
            do {
                try await begin(mine)
            } catch {
                guard generation == mine else { return }
                tearDown()
                state = .off
                editor.show("Dictation couldn’t start: \(error.localizedDescription)")
            }
        }
    }

    /// Stops listening and writes the last words.
    func stop() {
        guard state == .listening || state == .preparing else { return }
        guard state == .listening, let analyzer else { return cancel() }
        state = .finishing
        let mine = generation
        stopMicrophone()
        feed?.finish()
        PlatformSound.pop()
        Task {
            // The last words, unless they take too long.
            let finishing = Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
            let timeout = Task { try? await Task.sleep(for: .seconds(3)); finishing.cancel() }
            await finishing.value
            timeout.cancel()
            _ = await results?.value
            guard generation == mine else { return }
            tearDown()
            state = .off
        }
    }

    /// Stops at once, writing nothing more: the field is being sent.
    func cancel() {
        guard state != .off else { return }
        generation += 1
        let analyzer = analyzer
        tearDown()
        state = .off
        Task { await analyzer?.cancelAndFinishNow() }
    }

    private func begin(_ mine: Int) async throws {
        guard await VoiceTalk.allowed() else {
            guard generation == mine else { return }
            state = .off
            editor.show(Self.message(mac: "Dictation needs the microphone and speech recognition. Allow Solderbird both in System Settings › Privacy & Security.", touch: "Dictation needs the microphone and speech recognition. Allow Solderbird both in Settings › Apps › Solderbird."))
            return
        }
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = found else { throw DictationError.language }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            downloading = true
            defer { downloading = false }
            try await install.downloadAndInstall()
        }
        guard generation == mine else { return }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = Self.keyterms(for: editor.design)
        try? await analyzer.setContext(context)

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
        let input = audio.inputNode
        let micFormat = input.outputFormat(forBus: 0)
        guard micFormat.sampleRate > 0, micFormat.channelCount > 0 else { throw DictationError.noMicrophone }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: micFormat) ?? micFormat
        try await analyzer.prepareToAnalyze(in: format)
        guard generation == mine else { return }

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let feed = AnalyzerFeed(continuation: continuation, from: micFormat, to: format)
        self.feed = feed
        self.analyzer = analyzer
        try await analyzer.start(inputSequence: stream)
        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let final = result.isFinal
                    self?.heard(text, final: final, in: mine)
                }
            } catch {}
        }

        input.installTap(onBus: 0, bufferSize: 2048, format: micFormat, block: Self.tap(feeding: feed))
        tapped = true
        audio.prepare()
        try audio.start()
        guard generation == mine else { return }
        state = .listening
        PlatformSound.pop()
    }

    /// Made outside the main actor: the microphone calls it on the audio
    /// thread.
    private nonisolated static func tap(feeding feed: AnalyzerFeed) -> AVAudioNodeTapBlock {
        { buffer, _ in feed.append(buffer) }
    }

    private func heard(_ text: String, final: Bool, in sentence: Int) {
        guard sentence == generation else { return }
        // Typed into while listening: what's there now is kept.
        if editor.requestDraft != written {
            base = editor.requestDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            finalized = ""
        }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if final {
            finalized = Self.join(finalized, words)
            volatile = ""
        } else {
            volatile = words
        }
        let draft = Self.join(base, Self.tidy(Self.join(finalized, volatile)))
        editor.requestDraft = draft
        written = draft
    }

    private func stopMicrophone() {
        if audio.isRunning { audio.stop() }
        if tapped {
            audio.inputNode.removeTap(onBus: 0)
            tapped = false
        }
    }

    private func tearDown() {
        stopMicrophone()
        feed?.finish()
        feed = nil
        results?.cancel()
        results = nil
        analyzer = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private static func join(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Part names as people write them: "ESP 32 S3" → "ESP32-S3",
    /// "USB C" → "USB-C".
    static func tidy(_ text: String) -> String {
        var text = text
        let rules: [(String, String)] = [
            (#"(?i)\bE\.?S\.?P\.? ?(32|8266)\b"#, "ESP$1"),
            (#"(?i)\bESP(32) ?-? ?(S2|S3|C3|C6|H2|P4)\b"#, "ESP$1-$2"),
            (#"(?i)\bUSB ?-? ?C\b"#, "USB-C"),
            (#"(?i)\bI ?(2|squared) ?C\b"#, "I²C"),
            (#"(?i)\bRP ?2040\b"#, "RP2040"),
            (#"(?i)\bWS ?2812 ?B?\b"#, "WS2812B"),
        ]
        for (pattern, replacement) in rules {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.replacing(#/ESP32-([a-z]\d)/#) { "ESP32-" + $0.output.1.uppercased() }
    }

    /// The board's references, part numbers and values, then words a board
    /// description uses, for recognition to expect.
    static func keyterms(for design: Design) -> [String] {
        var words: [String] = []
        var seen = Set<String>()
        for part in design.parts {
            for word in [part.reference, part.mpn, part.value].compactMap({ $0 }) where seen.insert(word).inserted {
                words.append(word)
            }
        }
        words += ["ESP32", "ESP32-S3", "ESP32-C3", "RP2040", "STM32", "USB-C", "PCB", "LED", "RGB", "WS2812B", "addressable LEDs", "LiPo", "I²C", "SPI", "UART", "GPIO", "MOSFET", "LDO", "buck converter", "stepper", "servo", "sensor", "button", "mounting holes", "header", "connector", "GND", "3V3", "5V"]
        return Array(words.filter { (2...40).contains($0.count) }.prefix(100))
    }

    private static func message(mac: String, touch: String) -> String {
        #if os(macOS)
        mac
        #else
        touch
        #endif
    }
}

private enum DictationError: LocalizedError {
    case language, noMicrophone

    var errorDescription: String? {
        switch self {
        case .language: "speech recognition isn’t available for your language on this device."
        case .noMicrophone: "there’s no microphone to listen with."
        }
    }
}

/// Hands the microphone's audio to the analyzer, in the format it takes.
/// The microphone calls it on the audio thread.
private final class AnalyzerFeed: @unchecked Sendable {
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat

    init(continuation: AsyncStream<AnalyzerInput>.Continuation, from source: AVAudioFormat, to format: AVAudioFormat) {
        self.continuation = continuation
        self.format = format
        converter = source == format ? nil : AVAudioConverter(from: source, to: format)
        converter?.primeMethod = .none
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convert(buffer) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }

    func finish() {
        continuation.finish()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
