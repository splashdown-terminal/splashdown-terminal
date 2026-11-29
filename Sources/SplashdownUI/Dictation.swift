import AppKit
import AVFoundation
import SplashdownCore
import Speech
import SwiftUI

// MARK: - Engines

enum SpeechEvent {
    /// The microphone is open and speech is being listened for.
    case listening
    /// The phrase being heard, as understood so far.
    case hearing(String)
    /// The phrase is over; this is its final wording.
    case phraseEnded(String)
    /// Listening stopped and cannot go on. The text is for the user.
    case failed(String)
}

/// Turns speech into text. One engine can be swapped for another (Apple's recognizer today).
protocol SpeechEngine: AnyObject {
    /// Language identifiers this engine can recognize, such as `sv-SE`.
    var languages: [String] { get }
    /// Those of `candidates` that work on this Mac as it is set up now.
    func ready(_ candidates: [String]) -> [String]
    /// Starts listening. Events arrive on the main queue until `stop()`.
    func start(language: String, events: @escaping (SpeechEvent) -> Void)
    /// Stops listening. The phrase being heard is reported as ended first.
    func stop()
}

/// macOS's own speech recognition, on the Mac itself when the language allows it.
final class AppleSpeechEngine: SpeechEngine {
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var events: ((SpeechEvent) -> Void)?
    /// Counts starts, so a callback from an earlier one is ignored.
    private var run = 0
    private var phrases = PhraseTracker()
    private var phraseStarted = Date()
    private var emptyPhrases = 0

    var languages: [String] { SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") }.sorted() }

    private var readyAnswers: [String: Bool] = [:]
    private var readyAsked = Date.distantPast

    /// A language works when macOS has it installed for recognition on the Mac itself. The others go
    /// through Apple's dictation service, which refuses unless Dictation is turned on, and that cannot
    /// be asked about. Installing a language in Keyboard settings changes the answer, so it is asked again now and then.
    func ready(_ candidates: [String]) -> [String] {
        if Date().timeIntervalSince(readyAsked) > 20 {
            readyAnswers = [:]
            readyAsked = Date()
        }
        return candidates.filter { id in
            if let known = readyAnswers[id] { return known }
            let answer = SFSpeechRecognizer(locale: Locale(identifier: id)).map { $0.isAvailable && $0.supportsOnDeviceRecognition } ?? false
            readyAnswers[id] = answer
            return answer
        }
    }

    func start(language: String, events: @escaping (SpeechEvent) -> Void) {
        stop()
        run += 1
        let run = run
        self.events = events
        // Without these texts in the app's Info.plist macOS ends the program the moment it asks.
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            fail("Dictation works in Splashdown.app only: this copy was started without the app bundle, so macOS will not let it use the microphone.", run)
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
            guard allowed else {
                self?.fail("Splashdown may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone.", run)
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    guard let self, self.run == run else { return }
                    guard status == .authorized else {
                        self.fail("Splashdown may not use speech recognition. Allow it in System Settings › Privacy & Security › Speech Recognition.", run)
                        return
                    }
                    self.open(language: language, run: run)
                }
            }
        }
    }

    func stop() {
        guard events != nil else { return }
        let last = phrases.finish()
        let events = events
        self.events = nil
        run += 1
        closeAudio()
        if !last.isEmpty { events?(.phraseEnded(last)) }
    }

    private func fail(_ message: String, _ run: Int) {
        DispatchQueue.main.async {
            guard self.run == run, let events = self.events else { return }
            self.events = nil
            self.closeAudio()
            events(.failed(message))
        }
    }

    private func closeAudio() {
        task?.cancel()
        task = nil
        lock.withLock {
            request?.endAudio()
            request = nil
        }
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    private func open(language: String, run: Int) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) else {
            fail("macOS has no speech recognition for \(Locale.current.localizedString(forIdentifier: language) ?? language).", run)
            return
        }
        guard recognizer.isAvailable else {
            fail("Speech recognition is not available right now. It may need a network connection for this language.", run)
            return
        }
        self.recognizer = recognizer
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail("No microphone was found.", run)
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.withLock { self.request?.append(buffer) }
        }
        audio.prepare()
        do {
            try audio.start()
        } catch {
            fail("The microphone could not be opened: \(error.localizedDescription)", run)
            return
        }
        emptyPhrases = 0
        listen(run: run)
        events?(.listening)
    }

    /// Why listening stopped, with what to do about it where that is known.
    private func explain(_ error: Error?) -> String {
        if let error, DictationProblemKind.dictationOff(error as NSError) {
            return "Speech recognition stopped: Siri and Dictation are turned off on this Mac. macOS recognizes speech for apps "
                + "only while Dictation is on, even when nothing leaves the Mac: turn it on in " + AppleSpeechEngine.dictationSettings
                + " (Siri can stay off), then press the microphone again."
        }
        let reason = "Speech recognition stopped" + (error.map { ": \($0.localizedDescription)" } ?? ".")
        guard let recognizer, !recognizer.supportsOnDeviceRecognition else { return reason }
        // A language macOS cannot recognize on the Mac itself goes through Apple's dictation service,
        // which only answers when Dictation is turned on.
        let language = Locale.current.localizedString(forIdentifier: recognizer.locale.identifier) ?? recognizer.locale.identifier
        return reason + ". \(language) is not installed for recognition on this Mac, so it needs macOS Dictation: turn it on in "
            + AppleSpeechEngine.dictationSettings + " and add \(language) under Languages there."
    }

    static let dictationSettings = "System Settings › Keyboard › Dictation"

    /// Starts recognizing one stretch of speech. The recognizer closes a stretch by itself after a
    /// pause (and, when it works over the network, after about a minute): the next one starts at once.
    private func listen(run: Int) {
        guard let recognizer, self.run == run else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // Kept on this Mac when the language allows it: nothing said is sent anywhere.
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        lock.withLock { self.request = request }
        phrases = PhraseTracker()
        phraseStarted = Date()
        var heardAnything = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            // The recognizer attaches this when a stretch of speech is settled; after it, it starts its text over.
            let settled = result?.speechRecognitionMetadata != nil
            let final = result?.isFinal == true
            DispatchQueue.main.async {
                guard let self, self.run == run, let events = self.events else { return }
                if let text {
                    // After a pause the recognizer begins its text again from nothing: what was said before
                    // the pause is a phrase of its own, and stays.
                    for output in self.phrases.take(text, utteranceEnded: settled && !final) {
                        heardAnything = true
                        switch output {
                        case .hearing(let phrase): events(.hearing(phrase))
                        case .ended(let phrase): events(.phraseEnded(phrase))
                        }
                    }
                }
                guard final || error != nil else { return }
                let phrase = self.phrases.finish()
                if phrase.isEmpty && !heardAnything {
                    // Silence ends a stretch too. Stretches that end at once, again and again, mean it cannot listen.
                    self.emptyPhrases = Date().timeIntervalSince(self.phraseStarted) < 1 ? self.emptyPhrases + 1 : 0
                    if self.emptyPhrases >= 4 {
                        self.fail(self.explain(error), run)
                        return
                    }
                } else {
                    self.emptyPhrases = 0
                    if !phrase.isEmpty { events(.phraseEnded(phrase)) }
                }
                self.lock.withLock { self.request = nil }
                self.task = nil
                self.listen(run: run)
            }
        }
    }
}

/// Says what a test tells it to: there is no microphone in a test run.
final class ScriptedSpeechEngine: SpeechEngine {
    var languages = ["en-US", "sv-SE"]
    /// Languages a test declares not installed on this "Mac".
    var missing: Set<String> = []
    func ready(_ candidates: [String]) -> [String] { candidates.filter { !missing.contains($0) } }
    private(set) var language = ""
    private var events: ((SpeechEvent) -> Void)?
    var isListening: Bool { events != nil }

    func start(language: String, events: @escaping (SpeechEvent) -> Void) {
        self.language = language
        self.events = events
        events(.listening)
    }

    func stop() { events = nil }

    func say(_ event: SpeechEvent) {
        let events = events
        if case .failed = event { self.events = nil }
        events?(event)
    }
}

// MARK: - State

/// A dictation under way: where the words go, and what has been said.
public struct DictationState: Equatable {
    public enum Target: Equatable {
        /// Into a session: the words wait in a bar under it until they are inserted.
        case session(ID)
        /// Into a saved prompt: the words are added to its text as they are heard.
        case prompt(ID)
    }

    public enum Phase: Equatable {
        case starting
        case listening
        /// The microphone is off; what was said is kept.
        case paused
        case failed(String)
    }

    public var target: Target
    public var phase: Phase = .starting
    public var transcript = DictationTranscript()
    /// A prompt's text before and after the place the words go, and the whole text as last written.
    var promptBase = ""
    var promptTail = ""
    var promptWritten = ""
    /// The selected text the words take the place of. It stays in the prompt until the first word is heard.
    var promptSelected = ""
    /// The cursor or selection as last seen in the prompt's editor (nil: the keyboard was elsewhere).
    /// Somewhere else between two phrases, the words follow it.
    var promptSelection: NSRange?
}

extension AppModel {
    /// The language listened for: the chosen one while it works on this Mac, otherwise one that does.
    public var dictationLanguage: String {
        let working = dictationLanguages
        return DictationLanguage.pick(chosen: settings.dictationLanguage, preferred: Locale.preferredLanguages, supported: working.isEmpty ? speech.languages : working) ?? "en-US"
    }

    /// Languages offered in the menu: of the Mac's own, Swedish and English, those that work on this Mac now.
    public var dictationLanguages: [String] {
        let asked = [settings.dictationLanguage] + Locale.preferredLanguages
        func language(_ id: String) -> String { String(id.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-").first ?? "") }
        let wanted = Set((asked + ["sv-SE", "en-US"]).map(language))
        let working = speech.ready(speech.languages.filter { wanted.contains(language($0)) })
        return DictationLanguage.offered(preferred: asked, always: ["sv-SE", "en-US"], supported: working)
    }

    /// Where languages are installed for dictation.
    public func openDictationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    public static func languageName(_ id: String) -> String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }

    /// The saved prompt open in the Prompt Manager, when words can be added to it.
    var dictatablePrompt: SavedPrompt? {
        guard showPrompts, let prompt = selectedPrompt, prompt.deletedAt == nil else { return nil }
        return prompt
    }

    /// The microphone button and its shortcut: starts dictating where the user is, or pauses and resumes it.
    public func toggleDictation() {
        if let current = dictation {
            // Started somewhere else: go there instead of leaving a microphone open out of sight.
            if case .session(let id) = current.target, focusedSessionID != id || showPrompts {
                if showPrompts { leavePrompts() }
                select(id)
                return
            }
            switch current.phase {
            case .listening, .starting: pauseDictation()
            case .paused, .failed: resumeDictation()
            }
            return
        }
        if let prompt = dictatablePrompt {
            startDictation(.prompt(prompt.id))
        } else if let session = focusedSessionID {
            startDictation(.session(session))
        } else {
            show("Open a session to dictate into")
        }
    }

    public func startDictation(_ target: DictationState.Target) {
        if dictation != nil { cancelDictation() }
        var state = DictationState(target: target)
        switch target {
        case .session(let id):
            if let problem = promptTargetProblem(id) {
                show(problem)
                return
            }
        case .prompt(let id):
            guard let prompt = library.prompt(id), prompt.deletedAt == nil else { return }
            placeDictation(&state, in: prompt.body)
        }
        dictation = state
        listen()
    }

    private func listen() {
        guard dictation != nil else { return }
        dictation?.phase = .starting
        speech.start(language: dictationLanguage) { [weak self] event in self?.heard(event) }
    }

    private func heard(_ event: SpeechEvent) {
        // Before the event counts: text typed since the last one must not take a finished phrase with it.
        // The cursor is looked at here only: once the event has ended a phrase, a cursor moved while
        // that phrase was being heard would look like one moved between phrases, and take its last words.
        takeInTypedText(orMovedCursor: true)
        guard var state = dictation else { return }
        switch event {
        case .listening:
            state.phase = .listening
        case .hearing(let phrase):
            state.transcript.hear(phrase)
        case .phraseEnded(let phrase):
            state.transcript.endPhrase(phrase)
        case .failed(let message):
            state.transcript.endPhrase()
            state.phase = .failed(message)
        }
        dictation = state
        writeDictationToPrompt()
    }

    /// The text view a prompt with this text is being edited in.
    private func promptTextView(showing body: String) -> NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor, text.string == body { return text }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return mainWindow?.contentView.flatMap(find)
    }

    /// The cursor or selection in the prompt's editor, while the keyboard is in it.
    private func selectionInPrompt(_ body: String) -> NSRange? {
        guard let view = promptTextView(showing: body), mainWindow?.firstResponder === view else { return nil }
        return view.selectedRange()
    }

    /// Notes where in a prompt's text the words go: at the cursor in its editor, in place of what is
    /// selected there, or at the end while the keyboard is somewhere else.
    private func placeDictation(_ state: inout DictationState, in body: String) {
        state.promptWritten = body
        state.promptSelection = selectionInPrompt(body)
        if let selection = state.promptSelection, let range = Range(selection, in: body) {
            state.promptBase = String(body[..<range.lowerBound])
            state.promptSelected = String(body[range])
            state.promptTail = String(body[range.upperBound...])
        } else {
            (state.promptBase, state.promptSelected, state.promptTail) = (body, "", "")
        }
    }

    /// The prompt was typed in while it was being dictated into, or the cursor was put somewhere
    /// else in it: what was said so far is part of the text now, and the words go on from the cursor.
    private func takeInTypedText(orMovedCursor: Bool = false) {
        guard var state = dictation, case .prompt(let id) = state.target, let prompt = library.prompt(id) else { return }
        let typed = prompt.body != state.promptWritten
        // A cursor moved by hand counts between phrases only: a phrase still being heard stays where it began.
        let selection = selectionInPrompt(prompt.body)
        let moved = orMovedCursor && state.transcript.hearing.isEmpty && selection != nil && selection != state.promptSelection
        guard typed || moved else { return }
        placeDictation(&state, in: prompt.body)
        let phrase = state.transcript.hearing
        state.transcript = DictationTranscript()
        state.transcript.hear(phrase)
        dictation = state
    }

    /// Keeps a prompt's text in step with what is being said into it.
    private func writeDictationToPrompt() {
        takeInTypedText()
        guard var state = dictation, case .prompt(let id) = state.target else { return }
        guard let prompt = library.prompt(id), prompt.deletedAt == nil else {
            // The prompt is gone. Not `cancelDictation`: that writes once more, which would come back here.
            speech.stop()
            dictation = nil
            return
        }
        // Selected text stays until there is a word to put in its place.
        let spoken = state.transcript.text
        let text = spoken.isEmpty ? state.promptBase + state.promptSelected + state.promptTail
            : DictationTranscript.insert(spoken, between: state.promptBase, and: state.promptTail)
        guard text != prompt.body else { return }
        let editor = promptTextView(showing: prompt.body)
        state.promptWritten = text
        // The cursor goes right after the words, so typing and the next phrase carry on from there.
        let start = (state.promptBase as NSString).length
        let cursor = spoken.isEmpty ? NSRange(location: start, length: (state.promptSelected as NSString).length)
            : NSRange(location: (DictationTranscript.join(state.promptBase, spoken) as NSString).length, length: 0)
        state.promptSelection = editor.flatMap { mainWindow?.firstResponder === $0 ? cursor : nil }
        dictation = state
        editPrompt(id, body: text)
        // The editor is given the text here and now: left to pick it up by itself a moment later,
        // it would put the cursor wherever it liked.
        if let editor {
            if editor.string != text { editor.string = text }
            editor.setSelectedRange(cursor)
            editor.scrollRangeToVisible(cursor)
        }
    }

    /// The text in the bar was changed by hand. The microphone is turned off first, so a phrase
    /// still being heard cannot write over the change.
    public func editDictation(_ text: String) {
        guard let state = dictation, text != state.transcript.text else { return }
        if state.phase == .listening || state.phase == .starting { pauseDictation() }
        dictation?.transcript.edit(text)
    }

    public func pauseDictation() {
        guard let state = dictation, state.phase == .listening || state.phase == .starting else { return }
        speech.stop()
        guard dictation != nil else { return }
        dictation?.transcript.endPhrase()
        dictation?.phase = .paused
        writeDictationToPrompt()
    }

    public func resumeDictation() {
        guard let state = dictation, state.phase != .listening, state.phase != .starting else { return }
        listen()
    }

    /// Listens for another language from here on. What was said stays.
    public func setDictationLanguage(_ id: String) {
        updateSettings { $0.dictationLanguage = id }
        guard let state = dictation, state.phase == .listening || state.phase == .starting else { return }
        pauseDictation()
        listen()
    }

    /// Ends the dictation and throws away what was said into a session. A prompt keeps its words: they are its text already.
    public func cancelDictation() {
        guard let state = dictation else { return }
        speech.stop()
        if dictation != nil { writeDictationToPrompt() }
        dictation = nil
        if case .session = state.target, !showPrompts { focusTerminal() }
    }

    /// Types what was said into the session. `submit` also presses Return.
    public func insertDictation(submit: Bool = false) {
        guard let state = dictation, case .session(let id) = state.target else {
            cancelDictation()
            return
        }
        speech.stop()
        let text = (dictation?.transcript.text ?? state.transcript.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            cancelDictation()
            return
        }
        if let problem = promptTargetProblem(id) {
            // The words are kept: the session can be started and the insert tried again.
            dictation?.transcript.endPhrase()
            dictation?.phase = .paused
            show(problem)
            return
        }
        dictation = nil
        guard controller(for: id).paste(text) else { return }
        // Return goes as a separate write, so the agent reads it as the key and not as pasted text.
        if submit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.sendText(id, "\r") } }
        select(id)
        focusTerminal()
        if !submit { show("Typed — Return sends it", seconds: 2.2) }
    }
}

// MARK: - Views

/// A dot that beats while the microphone is open.
struct ListeningDot: View {
    var phase: DictationState.Phase
    @State private var beat = false

    var body: some View {
        let listening = phase == .listening
        Circle()
            .fill(listening ? Tok.bad : Tok.text3)
            .frame(width: 8, height: 8)
            .opacity(listening && beat ? 0.35 : 1)
            .animation(listening ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default, value: beat)
            .onAppear { beat = true }
            .accessibilityHidden(true)
    }
}

/// Chooses the language to listen for.
struct DictationLanguageMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let current = model.dictationLanguage
        let languages = model.dictationLanguages
        Menu {
            ForEach(languages, id: \.self) { id in
                Button { model.setDictationLanguage(id) } label: {
                    if id == current { Label(AppModel.languageName(id), systemImage: "checkmark") } else { Text(AppModel.languageName(id)) }
                }
            }
            if languages.isEmpty { Text("No language is installed for dictation") }
            Divider()
            // Only languages macOS has installed are listed; this is where more are added.
            Button("Add a Language in Keyboard Settings…") { model.openDictationSettings() }
        } label: {
            Text(AppModel.languageName(current)).font(.system(size: 11.5)).foregroundStyle(Tok.text2).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("The language listened for. One at a time: change it here when you switch. Only languages installed for dictation on this Mac are listed.")
        .accessibilityLabel("Dictation language")
    }
}

/// Why dictation stopped, with a way to the setting when the answer is there.
struct DictationProblem: View {
    var message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(message).font(.system(size: 11.5)).foregroundStyle(Tok.warn).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .autoID("dictation.problem")
            if message.contains(AppleSpeechEngine.dictationSettings) {
                Button("Open Keyboard Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .autoID("dictation.settings")
                .buttonStyle(QuietButtonStyle()).fixedSize()
                .help("Dictation is near the bottom of Keyboard settings")
            }
        }
    }
}

/// Under a session while it is dictated into: the words so far, to check and correct before they are typed.
struct DictationBar: View {
    @ObservedObject var model: AppModel
    var state: DictationState
    @FocusState private var focused: Bool

    var status: String {
        switch state.phase {
        case .starting: return "Starting…"
        case .listening: return "Listening"
        case .paused: return "Paused"
        case .failed: return "Stopped"
        }
    }

    var body: some View {
        let listening = state.phase == .listening || state.phase == .starting
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ListeningDot(phase: state.phase)
                Text(status).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tok.text)
                DictationLanguageMenu(model: model)
                Spacer(minLength: 6)
                Text("Return types it · ⌘Return sends it · Esc discards").font(.system(size: 10.5)).foregroundStyle(Tok.text3).lineLimit(1)
            }
            if case .failed(let message) = state.phase {
                DictationProblem(message: message)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(listening ? "Speak — your words appear here" : "Nothing said yet",
                          text: Binding(get: { state.transcript.text }, set: { model.editDictation($0) }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .lineLimit(1...6)
                    .foregroundStyle(Tok.text)
                    .focused($focused)
                    .onSubmit { model.insertDictation() }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Tok.bg0)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(listening ? Tok.accent.opacity(0.6) : Tok.stroke))
                    .accessibilityLabel("Dictated text")
                    .autoID("dictation.text")
                IconButton(symbol: listening ? "pause.fill" : "mic.fill",
                           help: (listening ? "Pause the microphone" : "Listen again") + model.keyTip("toggle_dictation"), size: 12) {
                    listening ? model.pauseDictation() : model.resumeDictation()
                }
                .autoID("dictation.mic")
                Button("Discard") { model.cancelDictation() }.buttonStyle(QuietButtonStyle())
                    .help("Throw away what was said (Esc)").autoID("dictation.cancel")
                Button("Send") { model.insertDictation(submit: true) }.buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(state.transcript.isEmpty)
                    .help("Type it into the session and press Return (⌘Return)").autoID("dictation.send")
                Button { model.insertDictation() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.right.to.line").font(.system(size: 11, weight: .semibold))
                        Text("Insert")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(state.transcript.isEmpty)
                .help("Type it into the session. It is not sent until you press Return there.")
                .autoID("dictation.insert")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Tok.bg1)
        .overlay(alignment: .top) { Rectangle().fill(Tok.stroke).frame(height: 1) }
        .onExitCommand { model.cancelDictation() }
        .onAppear { DispatchQueue.main.async { focused = true } }
        // Out of sight (another context, a hidden pane): the words stay, the microphone does not.
        .onDisappear { if model.dictation?.target == state.target { model.pauseDictation() } }
        .onChange(of: state.phase) { _, phase in if phase == .listening { focused = true } }
    }
}

/// In the prompt editor while words are spoken into the prompt.
struct PromptDictationRow: View {
    @ObservedObject var model: AppModel
    var state: DictationState

    var body: some View {
        let listening = state.phase == .listening || state.phase == .starting
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ListeningDot(phase: state.phase)
                Text(listening ? (state.promptTail.isEmpty && state.promptSelected.isEmpty ? "Listening — words go to the end" : "Listening — words go in at the cursor") : (state.phase == .paused ? "Dictation paused" : "Dictation stopped"))
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tok.text).lineLimit(1)
                DictationLanguageMenu(model: model)
                Spacer(minLength: 6)
                IconButton(symbol: listening ? "pause.fill" : "mic.fill", help: (listening ? "Pause the microphone" : "Listen again") + model.keyTip("toggle_dictation"), size: 12) {
                    listening ? model.pauseDictation() : model.resumeDictation()
                }
                .autoID("prompt.dictation.mic")
                Button("Done") { model.cancelDictation() }.buttonStyle(QuietButtonStyle())
                    .help("Stop dictating. What was said stays in the prompt.").autoID("prompt.dictation.done")
            }
            if case .failed(let message) = state.phase {
                DictationProblem(message: message)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Tok.bg1)
        .overlay(alignment: .top) { Rectangle().fill(Tok.stroke).frame(height: 1) }
        .onDisappear { if model.dictation?.target == state.target { model.cancelDictation() } }
    }
}
