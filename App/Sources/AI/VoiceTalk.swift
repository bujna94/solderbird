import SwiftUI
import AVFoundation
import Observation
import PCBCore
import Speech

/// Talk: say what to change instead of typing it. The microphone goes to
/// Apple's speech recognition, on this Mac; each finished sentence is sent
/// to the AI as if it had been typed in the Ask field (or, on an empty
/// board, as its description), and how the job went is said back.
///
/// A few words are carried out here rather than sent: "undo", "redo",
/// "stop" while the AI works, and "stop listening".
///
/// Nothing is heard while the reply is spoken: without echo cancellation
/// the microphone would take the Mac's own voice for a request.
@MainActor
@Observable
final class VoiceTalk {
    enum State {
        case off, starting, listening, working, speaking
    }

    struct Line: Identifiable, Equatable {
        enum Kind { case heard, said, problem }

        let id = UUID()
        let kind: Kind
        let text: String
    }

    private(set) var state = State.off
    /// Dictating into the Ask field rather than talking: what's said is
    /// written there as it's heard, for the person to read over and send.
    private var dictation = false
    var isDictating: Bool { dictation && state != .off }
    /// What the field held before this stretch of speech.
    @ObservationIgnored private var dictationBase = ""
    /// What's being said, until the sentence is finished.
    private(set) var partial = ""
    /// What was heard and said, newest last.
    private(set) var lines: [Line] = []

    private unowned let editor: EditorModel
    @ObservationIgnored private let audio = AVAudioEngine()
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private let feed = AudioFeed()
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    /// Counts the starts, stops and sentences: a callback from an earlier
    /// one is void.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sentenceEnd: Task<Void, Never>?
    /// The microphone's audio is being taken.
    @ObservationIgnored private var tapped = false
    /// Recognition ending at once with nothing heard, in a row.
    @ObservationIgnored private var failures = 0
    /// A sentence started an AI job, whose outcome is to be said.
    @ObservationIgnored private var awaitingJob = false
    @ObservationIgnored private var listenedAt = ContinuousClock.now
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let speech = SpeechEvents()
    /// The reply being spoken.
    @ObservationIgnored private var speaking: ObjectIdentifier?

    /// A pause this long ends a sentence.
    private static let pause = Duration.milliseconds(900)

    init(editor: EditorModel) {
        self.editor = editor
        synthesizer.delegate = speech
        speech.finished = { [weak self] utterance in self?.finishedSpeaking(utterance) }
    }

    var isOn: Bool { state != .off }

    func toggle() {
        if isOn {
            stop()
        } else {
            dictation = false
            start()
        }
    }

    /// Starts or stops dictating into the Ask field.
    func toggleDictation() {
        if isOn {
            stop()
        } else {
            dictation = true
            start()
        }
    }

    // MARK: - Listening

    func start() {
        guard state == .off else { return }
        state = .starting
        generation += 1
        let mine = generation
        Task {
            guard await Self.allowed() else {
                guard generation == mine else { return }
                state = .off
                editor.show(Self.message(mac: "Talk needs the microphone and speech recognition. Allow Solderbird both in System Settings › Privacy & Security.", touch: "Talk needs the microphone and speech recognition. Allow Solderbird both in Settings › Apps › Solderbird."))
                return
            }
            guard generation == mine else { return }
            guard let recognizer = Self.recognizer() else {
                state = .off
                editor.show(Self.message(mac: "Speech recognition on this Mac isn’t available for your language. In System Settings › Keyboard › Dictation, choose a language to download, then try again.", touch: "Speech recognition on this device isn’t available for your language. In Settings › General › Keyboard, turn on Dictation for it, then try again."))
                return
            }
            self.recognizer = recognizer
            #if os(iOS)
            // Record and play together, replies from the speaker rather
            // than the earpiece.
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try session.setActive(true)
            } catch {
                state = .off
                editor.show("The microphone couldn’t start: \(error.localizedDescription)")
                return
            }
            #endif
            let input = audio.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                state = .off
                editor.show(Self.message(mac: "There’s no microphone to listen with. Connect one, or choose one in System Settings › Sound.", touch: "There’s no microphone to listen with."))
                return
            }
            do {
                input.installTap(onBus: 0, bufferSize: 1024, format: format, block: feed.tap)
                tapped = true
                audio.prepare()
                try audio.start()
            } catch {
                input.removeTap(onBus: 0)
                tapped = false
                state = .off
                editor.show("The microphone couldn’t start: \(error.localizedDescription)")
                return
            }
            lines = []
            failures = 0
            state = .listening
            PlatformSound.pop()
            listen()
        }
    }

    func stop() {
        generation += 1
        sentenceEnd?.cancel()
        endRecognition()
        if audio.isRunning { audio.stop() }
        // Only once the microphone was opened: touching the input before
        // that could ask for it.
        if tapped {
            audio.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        synthesizer.stopSpeaking(at: .immediate)
        awaitingJob = false
        partial = ""
        dictation = false
        state = .off
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    /// Whether the person allowed the microphone and speech recognition,
    /// asking the first time.
    private static func allowed() async -> Bool {
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            speech = await requestSpeechAuthorization()
        }
        guard speech == .authorized else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Made outside the main actor: the answer comes back on another queue,
    /// and a main-actor closure there stops the app.
    private nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Recognition in the person's language on this Mac, or in English
    /// when theirs can't be done on the Mac.
    private static func recognizer() -> SFSpeechRecognizer? {
        for locale in [Locale.current, Locale(identifier: "en-US")] {
            if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition {
                return recognizer
            }
        }
        return nil
    }

    private static func message(mac: String, touch: String) -> String {
        #if os(macOS)
        mac
        #else
        touch
        #endif
    }

    /// Starts on a new sentence.
    private func listen() {
        guard let recognizer, state != .off else { return }
        endRecognition()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = keyterms
        feed.request = request
        listenedAt = .now
        dictationBase = editor.requestDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1
        let mine = generation
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, final, failed in
            self?.heard(text, final: final, failed: failed, in: mine)
        })
    }

    private func endRecognition() {
        feed.request?.endAudio()
        feed.request = nil
        recognition?.cancel()
        recognition = nil
    }

    /// Made outside the main actor: recognition calls back on its own queue.
    private nonisolated static func handler(_ use: @escaping @MainActor (String?, Bool, Bool) -> Void) -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in use(text, final, failed) }
        }
    }

    private func heard(_ text: String?, final: Bool, failed: Bool, in sentence: Int) {
        guard sentence == generation, state == .listening || state == .working else { return }
        if dictation, let text, !text.isEmpty {
            // Into the field, as it's heard; a pause sends nothing.
            failures = 0
            editor.requestDraft = dictationBase.isEmpty ? text : dictationBase + " " + text
            if final { listen() }
            return
        }
        if let text, !text.isEmpty {
            failures = 0
            partial = text
            sentenceEnd?.cancel()
            if final {
                finishSentence()
            } else {
                sentenceEnd = Task {
                    try? await Task.sleep(for: Self.pause)
                    guard !Task.isCancelled, sentence == generation else { return }
                    finishSentence()
                }
            }
        } else if final || failed {
            // Silence for too long, or recognition gave up: start afresh,
            // unless it keeps failing straight away.
            failures = ContinuousClock.now - listenedAt < .seconds(2) ? failures + 1 : 0
            guard failures < 5 else {
                stop()
                editor.show("Speech recognition stopped working. Try Talk again in a moment.")
                return
            }
            sentenceEnd = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, sentence == generation else { return }
                listen()
            }
        }
    }

    private func finishSentence() {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""
        listen()
        // A cough or a lone "uh" isn't a request.
        guard text.filter({ $0.isLetter || $0.isNumber }).count >= 2 else { return }
        handle(text)
    }

    /// The board's references, part numbers and values, then PCB words, for
    /// recognition to expect.
    private var keyterms: [String] {
        var words: [String] = []
        var seen = Set<String>()
        for part in editor.design.parts {
            for word in [part.reference, part.mpn, part.value].compactMap({ $0 }) where seen.insert(word).inserted {
                words.append(word)
            }
        }
        words += ["PCB", "footprint", "via", "ground pour", "silkscreen", "autoroute", "GND", "VCC", "3V3", "USB-C", "LED", "MOSFET", "LDO", "resistor", "capacitor", "header", "connector", "mounting holes"]
        return Array(words.filter { (2...40).contains($0.count) }.prefix(100))
    }

    // MARK: - Each sentence

    private func handle(_ text: String) {
        log(.heard, text)
        let words = text.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
        switch words {
        case "stop listening", "stop talking", "goodbye", "thats all", "that is all":
            stop()
            PlatformSound.pop()
            return
        case "undo":
            guard let undoManager = editor.undoManager, undoManager.canUndo else { return say("Nothing to undo.") }
            undoManager.undo()
            return say("Undone.")
        case "redo":
            guard let undoManager = editor.undoManager, undoManager.canRedo else { return say("Nothing to redo.") }
            undoManager.redo()
            return say("Redone.")
        case "stop", "cancel", "cancel that", "stop that":
            guard editor.aiActivity != nil else { return say("Nothing’s running. Say “stop listening” to end Talk.") }
            awaitingJob = false
            editor.cancelStart()
            return say("Stopped. The board is as it was.")
        default:
            break
        }
        if let activity = editor.aiActivity {
            return say("Still busy: \(activity.title.trimmingCharacters(in: CharacterSet(charactersIn: "…. ")).lowercased()).")
        }
        guard AISettings.shared.canUseAI else {
            log(.problem, AISettings.shared.missingKeyMessage)
            return say("Add an API key in Settings first.")
        }
        // The same as typing it: a change to the board, or on an empty
        // board, what it should be.
        if editor.design.parts.isEmpty {
            editor.planBoard(from: text)
        } else {
            editor.askClaude(text)
        }
        if editor.aiActivity != nil {
            awaitingJob = true
            state = .working
            PlatformSound.tink()
        }
    }

    /// The AI job a sentence started is over: say how it went, in its
    /// first sentence.
    func jobEnded() {
        guard awaitingJob, state != .off else { return }
        awaitingJob = false
        if state == .working { state = .listening }
        guard let last = editor.conversation.last(where: { $0.role == .claude || $0.role == .problem }) else { return }
        let first = last.text.split(whereSeparator: { $0 == "\n" }).first.map(String.init) ?? last.text
        let sentence = first.firstMatch(of: /^.+?[.!?](?=\s|$)/).map { String($0.output) } ?? first
        say(String(sentence.prefix(180)))
    }

    // MARK: - Speaking

    /// Says something: shown in the bar, and spoken. The microphone rests
    /// meanwhile.
    private func say(_ text: String) {
        guard !text.isEmpty else { return }
        log(.said, text)
        guard state != .off else { return }
        sentenceEnd?.cancel()
        endRecognition()
        partial = ""
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        state = .speaking
        speaking = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    /// Stops the reply being spoken, to talk again straight away.
    func skipSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func finishedSpeaking(_ utterance: ObjectIdentifier) {
        // One cut short for the next isn't the end of speaking.
        guard state == .speaking, utterance == speaking else { return }
        state = editor.aiActivity == nil ? .listening : .working
        listen()
    }

    private func log(_ kind: Line.Kind, _ text: String) {
        lines = Array((lines + [Line(kind: kind, text: text)]).suffix(30))
    }
}

/// Hands the microphone's audio to the sentence being recognized. The tap
/// runs on the audio thread, so the request is behind a lock.
private final class AudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SFSpeechAudioBufferRecognitionRequest?

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    var tap: AVAudioNodeTapBlock {
        { [weak self] buffer, _ in self?.request?.append(buffer) }
    }
}

/// When a spoken reply ends, on the main actor.
private final class SpeechEvents: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    @MainActor var finished: (ObjectIdentifier) -> Void = { _ in }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.finished(id) }
    }
}
