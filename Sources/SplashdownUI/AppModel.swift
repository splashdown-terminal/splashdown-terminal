import AppKit
import SplashdownCore
import SplashdownDaemonKit
import Combine
import SwiftUI

public typealias AppSettings = SplashdownCore.Settings

public enum SidePanel: String, Sendable { case actions, tokens, skills, improve, todos }

public enum SettingsTab: String, CaseIterable, Sendable {
    case general, appearance, toolbar, layout, tooltips, agents, aliases, environment, secrets, shortcuts, about

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .toolbar: return "Toolbar"
        case .layout: return "Layout"
        case .tooltips: return "Tooltips"
        case .agents: return "Agents"
        case .aliases: return "Aliases"
        case .environment: return "Environment"
        case .secrets: return "Secrets"
        case .shortcuts: return "Keys"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .toolbar: return "menubar.rectangle"
        case .layout: return "rectangle.split.3x1"
        case .tooltips: return "text.bubble"
        case .agents: return "sparkles"
        case .aliases: return "character.cursor.ibeam"
        case .environment: return "curlybraces"
        case .secrets: return "key"
        case .shortcuts: return "keyboard"
        case .about: return "info.circle"
        }
    }
}

public enum Sheet: Identifiable, Equatable {
    case newSession(SessionKind, AgentKind?)
    case editSession(ID)
    case context(ID?)
    case confirmClose(ID)
    case confirmDeleteContext(ID)
    /// Asks for the variables of a prompt before it is typed into a session.
    case fillPrompt(prompt: ID, session: ID, submit: Bool, reveal: Bool)
    /// "After each prompt": the text added after every prompt.
    case promptFooter
    /// A new Claude Code skill, personal or in this project (the project's folder).
    case addSkill(project: String?)
    /// Moving a skill (its folder, or a command's file) to the Trash; `settings` are the files its
    /// on/off setting is taken out of (none when another skill of the name still uses it).
    case removeSkill(path: String, name: String, settings: [String])

    public var id: String {
        switch self {
        case .newSession(let k, let a): return "new-\(k.rawValue)-\(a?.rawValue ?? "")"
        case .editSession(let id): return "edit-\(id)"
        case .context(let id): return "context-\(id ?? "new")"
        case .confirmClose(let id): return "close-\(id)"
        case .confirmDeleteContext(let id): return "delete-context-\(id)"
        case .fillPrompt(let prompt, let session, _, _): return "fill-prompt-\(prompt)-\(session)"
        case .promptFooter: return "prompt-footer"
        case .addSkill(let project): return "add-skill-\(project ?? "")"
        case .removeSkill(let path, _, _): return "remove-skill-\(path)"
        }
    }
}

/// An in-window menu that is currently open.
public enum Dropdown: String, Sendable { case contexts, newSession }

public enum ConnectionState: Equatable {
    case connecting
    case connected
    case failed(String)
}

public struct AppCommand: Identifiable {
    public var id: String
    public var title: String
    public var symbol: String
    public var shortcut: String
    /// Other words Search Everything finds it by.
    public var keywords: String = ""
    public var run: @MainActor (AppModel) -> Void
}

/// Everything the window shows, and every action the user can take.
@MainActor
public final class AppModel: ObservableObject {
    @Published public var snapshot = Snapshot()
    private var pendingPuts: [String: DispatchWorkItem] = [:]
    @Published public var settings = AppSettings() {
        didSet { if settings != oldValue { TooltipPrefs.shared.apply(settings) } }
    }
    @Published public var connection: ConnectionState = .connecting
    @Published public var panel: SidePanel?
    @Published public var showSearch = false
    @Published public var searchCategory: SearchCategory = .all
    @Published public var showOverview = false {
        didSet { if showOverview, showPrompts { showPrompts = false } }
    }
    /// The Prompt Manager fills the main area instead of the terminal panes.
    @Published public var showPrompts = false
    @Published public var library = PromptLibrary()
    @Published public var promptScope: PromptScope = .all
    @Published public var selectedPromptID: ID?
    @Published public var promptQuery = ""
    @Published public var promptSort: PromptSort = .edited
    @Published public var renamingPromptFolderID: ID?
    @Published public var collapsedPromptFolders: Set<ID> = []
    /// Which field of the Prompt Manager should take the keyboard next.
    @Published var promptFocusRequest: PromptFocus?
    /// What is being dragged out of the Prompt Manager right now.
    var draggingPromptID: ID?
    var draggingPromptFolderID: ID?
    /// What was last typed for each prompt variable, offered again next time.
    var lastPromptValues: [String: String] = [:]
    var librarySaveWork: DispatchWorkItem?
    @Published public var sidebarVisible = true
    @Published public var sheet: Sheet?
    /// Bumped when Splashdown added or removed a skill, so the Skills panel reads them again.
    @Published var skillsChanged = 0
    @Published public var dropdown: Dropdown?
    @Published public var zoomed = false
    /// The session being dragged from the sidebar or a pane's header. While it is set, the panes in
    /// Multi show where it would land. Cleared when the mouse button is let go (`beginSessionDrag`).
    @Published public var draggingSessionID: ID?
    private var sessionDragWatch: Timer?
    @Published public var toast: String?
    /// What the service said when it refused this app, if it did (it then shows no terminals).
    public var serviceRefusal: String?
    /// Words being spoken into a session or a prompt, while that goes on.
    @Published public var dictation: DictationState?
    @Published public var renamingSessionID: ID?
    @Published public var settingsTab: SettingsTab = .general
    @Published public var highlightEntryID: ID?
    @Published public var userThemes: [TerminalTheme] = []
    @Published public var systemIsDark = true
    /// Icons of the projects sessions work in, by folder. Filled in the background.
    @Published var projectIcons: [String: NSImage] = [:]
    var projectIconPaths: [String: String] = [:]
    var projectIconChecked: [String: Date] = [:]
    /// Languages of projects without a picture of their own, by folder.
    var projectLanguages: [String: ProjectLanguage] = [:]

    public let paths: SplashdownPaths
    public var client: DaemonClient?
    public var openSettingsWindow: (() -> Void)?
    public weak var mainWindow: NSWindow?
    public var ctlPath: String
    var controllers: [ID: TerminalController] = [:]
    /// The conversations read for the compact view, by session.
    var conversations: [ID: ConversationFollower] = [:]
    /// How much of a pane's height the terminal keeps under the conversation in the compact view,
    /// once the line between them has been dragged. Until then it is worked out from the pane's height.
    @Published var compactTerminalShare: Double?
    /// What turns speech into text. A test run has no microphone and is told what was said.
    lazy var speech: SpeechEngine = ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1" ? ScriptedSpeechEngine() : AppleSpeechEngine()
    var prompts: [PromptRecord] = []
    /// Titles the search list is showing right now (read by UI tests).
    var visibleSearchTitles: [String] = []
    var promptsLoadedAt = Date.distantPast
    private var toastWork: DispatchWorkItem?
    private var triedServiceSwap = false
    /// This launch follows an update the app installed itself.
    private var justUpdated = false
    @Published public var updating = false
    /// Repositories of the active context, as last looked at.
    @Published public var repos: [RepoStatus] = []
    /// Repositories a commit and push is running in.
    @Published public var repoBusy: Set<String> = []
    /// Widths while their edge is being dragged.
    @Published var draggedSidebarWidth: CGFloat?
    @Published var draggedPanelWidth: CGFloat?
    /// GitHub Actions of each repository in `repos`, by root; missing when it has none or gh cannot tell.
    @Published public var repoActions: [String: ActionsStatus] = [:]
    var actionsCheckRunning = false
    var actionsCheckedAt: [String: Date] = [:]
    /// Why finished runs failed, by run and attempt. A finished attempt does not change, so each is
    /// asked about once; one gh could not answer is asked again after ten minutes, not at every check.
    var actionFailures: [String: RunFailure] = [:]
    var actionFailureAsked: [String: Date] = [:]
    var repoScanRunning = false
    var repoFetchWanted = false
    var repoFetchedAt: [String: Date] = [:]
    var repoTimer: Timer?
    /// How far the counting for "Improve my workflow" has come, as the service last wrote it. nil when nothing is counted yet.
    @Published public var workflowProgress: WorkflowProgress?
    var workflowProgressStamp: Date?
    var workflowTimer: Timer?
    /// What "Improve my workflow" shows for the context in view (see Improve.swift).
    @Published public var improve = ImproveState()
    /// What became of each suggestion; kept in `improve.json`.
    var ledger = SuggestionLedger()
    /// What the service has counted, as last asked for.
    var improveDays: [WorkflowSessionDay] = []
    /// Splashdown's prompt log as last read, with the file's stamp, so it is decoded again only when it has grown.
    var improvePrompts: (stamp: [AnyHashable], prompts: [PromptRecord]) = ([], [])
    /// The context the text shown for consent was made for, and whether the secrets are being fetched for one.
    var improveConsentContext: ID?
    var improvePreparing = false
    /// The last address a suggestion opened (for tests, where no browser is started).
    public var openedURL: String?
    /// What the last commit and push said, one line per repository (read by UI tests).
    var lastRepoResult: [String] = []
    /// What went wrong in a repository the last time a git button was pressed there, by root.
    @Published public var repoErrors: [String: String] = [:]
    /// Per repository: git settings a button stopped at, which start programs the user has not allowed.
    @Published public var repoQuestions: [String: GitQuestion] = [:]
    /// The last document opened from a session's status bar (for tests; the file opens in its app).
    public var openedDocument: String?
    /// Ends this copy of the app once its replacement is set to start (replaced in tests).
    public var quitForRelaunch: () -> Void = { NSApp.terminate(nil) }
    private var reconnecting = false
    private var pendingFocus: ID?
    private var focusGeneration = 0
    private var pending = PendingEdits()
    private var lastFromService: Snapshot?
    private var reapplyWork: DispatchWorkItem?
    /// On battery with the battery saver on (`AppSettings.batterySaver`): terminals draw fewer frames
    /// and routine sidebar updates wait (`receive`).
    private(set) var savingBattery = false
    private var powerObserver: AnyObject?
    /// Read when the window opens and again whenever the power source changes.
    private var onBattery = PowerSource.onBattery()
    /// A routine update held back while saving battery, applied by `heldWork`.
    private var heldSnapshot: Snapshot?
    private var heldWork: DispatchWorkItem?
    /// When an update was last shown, in seconds of uptime (not the clock, which can be set back).
    private var lastShown: TimeInterval = -.infinity
    /// How long routine updates (activity, tokens, CPU, the program in front) may wait on battery.
    static let batteryUpdateSpacing: TimeInterval = 2
    var appIsActive = true
    /// The key bindings in force: the defaults, changed by the settings file's `keybind` lines.
    @Published public var keys = KeyBindingSet.defaults
    /// `keybind` lines of the settings file that could not be used, with their line numbers.
    @Published public var configProblems: [ConfigDiagnostic] = []
    /// Set while Settings › Keys waits for the shortcut to record; gets the next key press there.
    var keyRecorder: ((KeyChord) -> Void)?
    /// The chords pressed so far of a key sequence (`ctrl+a>c`).
    var pendingChords: [KeyChord] = []
    var configWatch: DispatchSourceFileSystemObject?
    /// What the last import from Ghostty could not use.
    @Published var lastGhosttySkipped: [String] = []
    /// The settings file as last read, to tell a real change from our own write coming back.
    var lastConfigText: String?

    public init(paths: SplashdownPaths = SplashdownPaths(), ctlPath: String? = nil) {
        self.paths = paths
        GitApprovals.shared.keep(in: paths.gitApprovalsFile)
        let beside = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("splashdownctl").path
        self.ctlPath = ctlPath ?? beside ?? "splashdownctl"
        let loaded = ConfigFile.loadChecked(paths: paths)
        settings = loaded.settings
        // Observers do not run during init.
        TooltipPrefs.shared.apply(settings)
        lastConfigText = loaded.text
        applyKeys(loaded.settings.keybinds, problems: loaded.diagnostics.filter(\.isKeybind), announce: false)
        if !configProblems.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.configProblems.isEmpty else { return }
                self.show(self.problemSummary, seconds: 8)
            }
        }
        reloadUserThemes()
        library = PromptLibrary.load(from: paths.promptLibraryFile)
        startRepoWatch()
        startWorkflowWatch()
        followPowerSource()
        powerObserver = PowerSource.observe { [weak self] battery in
            self?.onBattery = battery
            self?.followPowerSource()
        }
        if FileManager.default.fileExists(atPath: paths.updatePendingFile.path) {
            try? FileManager.default.removeItem(at: paths.updatePendingFile)
            justUpdated = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.show("Splashdown is updated — now running \(SplashdownVersion.current)", seconds: 5)
            }
        }
    }

    // MARK: Updating

    /// Fetches the latest Splashdown, installs it and restarts the app. Sessions keep running throughout.
    public func updateSplashdown() {
        guard !updating, let executable = Bundle.main.executableURL else { return }
        updating = true
        show("Checking for updates…", seconds: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Updater.run(executable: executable, currentVersion: SplashdownVersion.current) { message in
                DispatchQueue.main.async { self.show(message, seconds: nil) }
            }
            DispatchQueue.main.async {
                self.updating = false
                switch outcome {
                case .upToDate(let version): self.show("Splashdown \(version) is the latest version", seconds: 4)
                case .failed(let reason): self.show("Update failed: \(reason)", seconds: 10)
                case .installed(let version):
                    self.show("Splashdown \(version) is installed — restarting…", seconds: nil)
                    self.relaunch(executable: executable)
                }
            }
        }
    }

    /// Starts the copy of the app now on disk as soon as this one has quit.
    func relaunch(executable: URL) {
        try? Data().write(to: paths.updatePendingFile)
        client?.flush()
        // The automation socket is for tests and demos; an updated copy never inherits it.
        let notPassedOn: Set<String> = ["SPLASHDOWN_SESSION_ID", "SPLASHDOWN_SOCKET", "SPLASHDOWN_AUTOMATION", "SPLASHDOWN_ALLOW_AUTOMATION"]
        var command = "unset SPLASHDOWN_AUTOMATION SPLASHDOWN_ALLOW_AUTOMATION; while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; "
        if let bundle = Updater.bundle(ofExecutable: executable) {
            command += "exec /usr/bin/open -n \(ShellQuote.quote(bundle.path))"
            // `open` starts the app with a clean environment; Splashdown's own settings (a relocated home) are passed on.
            for (key, value) in ProcessInfo.processInfo.environment.sorted(by: { $0.key < $1.key })
            where key.hasPrefix("SPLASHDOWN_") && !notPassedOn.contains(key) {
                command += " --env \(ShellQuote.quote(key + "=" + value))"
            }
        } else {
            command += "exec \(ShellQuote.quote(executable.path))"
        }
        guard DaemonLauncher.spawnDetached("/bin/sh", ["-c", command], logFile: "/dev/null", extraEnvironment: [:]) else {
            show("The update is installed. Quit and reopen Splashdown to use it.", seconds: 10)
            return
        }
        quitForRelaunch()
    }

    // MARK: Derived state

    public var workspace: Workspace { snapshot.workspace }
    public var activeContext: WorkContext? { workspace.activeContext }
    public var focusedSessionID: ID? {
        guard let context = activeContext else { return nil }
        if let id = context.focusedSessionID, context.layout?.contains(id) == true { return id }
        return context.layout?.sessionIDs.first
    }
    public var focusedSession: SessionSpec? { focusedSessionID.flatMap { workspace.session($0) } }
    public var theme: TerminalTheme { TerminalTheme.named(settings.themeName(dark: systemIsDark), extra: userThemes) }
    public var allThemes: [TerminalTheme] { TerminalTheme.builtIn + userThemes }

    /// The sessions listed under a kind in the sidebar.
    public func sessions(of kind: SessionKind, in contextID: ID? = nil) -> [SessionSpec] {
        guard let context = contextID ?? activeContext?.id else { return [] }
        return workspace.sessions(in: context).filter { listedKind(of: $0) == kind }
    }

    /// A shell with an agent running in it (Claude typed at the prompt) is listed with the agents,
    /// and goes back to the shells when the agent exits.
    public func listedKind(of session: SessionSpec) -> SessionKind {
        session.kind == .shell && runtime(session.id)?.detectedAgent != nil ? .agent : session.kind
    }

    public func runtime(_ id: ID) -> SessionRuntime? { snapshot.runtimes[id] }

    public func actions(for sessionID: ID) -> [ActionItem] { snapshot.actions.filter { $0.sessionID == sessionID } }

    public var blockingActionCount: Int { snapshot.actions.filter { $0.kind.blocking }.count }

    public func attentionCount(context: ID) -> Int {
        let ids = Set(workspace.sessions(in: context).map(\.id))
        return snapshot.actions.filter { ids.contains($0.sessionID) && $0.kind.blocking }.count
    }

    public var openTodoCount: Int { workspace.todos.filter { !$0.done }.count }

    // MARK: Connection

    /// Starts the background service if needed and connects to it.
    public func connect() {
        connection = .connecting
        let paths = self.paths, ctl = self.ctlPath
        DispatchQueue.global(qos: .userInitiated).async {
            let running = DaemonLauncher.ensureRunning(paths: paths, ctlPath: ctl)
            DispatchQueue.main.async {
                guard running, let client = DaemonClient(socketPath: paths.socket) else {
                    self.connection = .failed("The Splashdown background service could not be started. Details are in \(PathDisplay.short(paths.daemonLog.path)).")
                    return
                }
                self.attach(client)
            }
        }
    }

    /// Wires an established connection to the model.
    public func attach(_ client: DaemonClient) {
        self.client = client
        client.onWelcomeBuild = { [weak self, weak client] version, build in
            guard let self, let client, self.client === client else { return }
            let mustReplace = version != SplashdownProtocol.version
            // The service is an older copy than the one on disk (after an update): have it replace itself.
            // Once per launch, so two different copies of the app never pass the service back and forth.
            guard mustReplace || build != BuildIdentity.of(path: self.ctlPath), !self.triedServiceSwap else { return }
            self.triedServiceSwap = true
            self.swapService(client, orRestartIt: mustReplace || self.justUpdated)
        }
        client.onSnapshot = { [weak self] snapshot in self?.receive(snapshot) }
        client.onOutput = { [weak self] id, data, replay in self?.controllers[id]?.feed(data, replay: replay) }
        client.onEvent = { [weak self] event, id, title, body in self?.handle(event, id, title, body) }
        client.onDisconnect = { [weak self] in self?.lostConnection() }
        // Refused requests otherwise leave nothing on screen but empty terminals. Once per connection.
        var noticedRefusal = false
        client.onError = { [weak self] text in
            guard let self, !noticedRefusal, let notice = LaunchEnvironment.refusalNotice(forServiceError: text) else { return }
            noticedRefusal = true
            self.serviceRefusal = notice
            self.show(notice, seconds: nil)
        }
        client.start(clientName: "app")
    }

    /// Asks the running service to hand its sessions to the current copy without ending them.
    /// A service too old to know how answers the ping instead; it is then restarted if it has to be.
    func swapService(_ client: DaemonClient, orRestartIt restart: Bool) {
        client.send(.handoff(ctlPath: ctlPath))
        client.ping { [weak self, weak client] in
            guard let self, let client, self.client === client, restart else { return }
            self.upgradeService()
        }
    }

    /// What was held back belongs to the old connection; the new one starts with a whole snapshot.
    func dropHeld() {
        heldWork?.cancel()
        heldWork = nil
        heldSnapshot = nil
    }

    func upgradeService() {
        dropHeld()
        // An older service is running: ask it to stop (sessions are saved and restored by the new one).
        client?.send(.shutdown(killSessions: false))
        client?.flush()
        client?.onDisconnect = nil
        client?.close()
        client = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.reconnect() }
    }

    func lostConnection() {
        client = nil
        dropHeld()
        connection = .connecting
        guard !reconnecting else { return }
        reconnect()
    }

    func reconnect() {
        reconnecting = true
        for (_, controller) in controllers { controller.attached = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.reconnecting = false
            self.connect()
        }
    }

    func receive(_ new: Snapshot) {
        // On battery a routine update (`Snapshot.onlyRoutineChange`) waits until 2 s have passed since the last one
        // shown; anything else, and the latest held one with it, is shown at once.
        if savingBattery, connection == .connected, pending.isEmpty, (lastFromService ?? snapshot).onlyRoutineChange(to: new) {
            let wait = AppModel.batteryUpdateSpacing - (ProcessInfo.processInfo.systemUptime - lastShown)
            if wait > 0 {
                heldSnapshot = new
                if heldWork == nil {
                    let work = DispatchWorkItem { [weak self] in self?.releaseHeld() }
                    heldWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
                }
                return
            }
        }
        heldWork?.cancel()
        heldWork = nil
        heldSnapshot = nil
        lastShown = ProcessInfo.processInfo.systemUptime
        show(new)
    }

    /// Shows the update held back while saving battery, if any.
    func releaseHeld() {
        heldWork?.cancel()
        heldWork = nil
        // Only while the connection it came from is still the one in use.
        guard client != nil, connection == .connected, let held = heldSnapshot else {
            heldSnapshot = nil
            return
        }
        heldSnapshot = nil
        lastShown = ProcessInfo.processInfo.systemUptime
        show(held)
    }

    func show(_ new: Snapshot) {
        let first = connection != .connected
        connection = .connected
        let old = snapshot
        // Our own just-made changes stay in place until the service has caught up.
        lastFromService = new
        let new = pending.apply(to: new)
        // Most of what the service sends while agents work changes nothing on screen (a new revision,
        // the time of the last output). Publishing it anyway re-evaluates every view that reads the model.
        if !snapshot.looksTheSame(as: new) { snapshot = new }
        if !pending.isEmpty {
            // If the service never confirms a change, its view wins once the change has expired.
            reapplyWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let raw = self.lastFromService, self.connection == .connected else { return }
                // An update held back on battery is newer than the last one shown.
                if self.heldSnapshot != nil { self.releaseHeld() } else { self.receive(raw) }
            }
            reapplyWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + pending.window + 0.1, execute: work)
        } else {
            reapplyWork?.cancel()
            reapplyWork = nil
        }
        // Forget terminals of sessions that are gone.
        let valid = Set(new.workspace.sessions.map(\.id))
        for id in controllers.keys where !valid.contains(id) { controllers[id] = nil }
        for id in conversations.keys where !valid.contains(id) { conversations.removeValue(forKey: id)?.close() }
        if first {
            for (_, controller) in controllers where !controller.attached {
                controller.attachIfNeeded()
                controller.attachSoon()
            }
        }
        // A session whose program has another size than its pane is told the right one.
        for (_, controller) in controllers { controller.syncSize() }
        ensureLayout()
        if let pending = pendingFocus, valid.contains(pending) {
            pendingFocus = nil
            select(pending)
        }
        if old.workspace.activeContextID != new.workspace.activeContextID || first { reportFocus() }
        if let renaming = renamingSessionID, !valid.contains(renaming) { renamingSessionID = nil }
        // Something other than the user moved the focus (a session closed, another window): follow it.
        if old.workspace.activeContext?.focusedSessionID != new.workspace.activeContext?.focusedSessionID {
            updateFrameRates()
            if !(mainWindow?.firstResponder is NSText) { focusTerminal() }
        }
    }

    /// Every context with sessions shows at least one pane.
    func ensureLayout() {
        guard var context = activeContext else { return }
        let sessions = workspace.sessions(in: context.id)
        if context.layout == nil, let first = sessions.first {
            context.layout = .leaf(first.id)
            context.focusedSessionID = first.id
            putContext(context)
        } else if let layout = context.layout, context.focusedSessionID == nil || !layout.contains(context.focusedSessionID!) {
            context.focusedSessionID = layout.sessionIDs.first
            putContext(context)
        }
    }

    func handle(_ event: DaemonEvent, _ id: ID?, _ title: String, _ body: String) {
        switch event {
        case .bell:
            // A test copy counts the bell instead of ringing it on the owner's Mac.
            if settings.bellSound { if AppDelegate.testMode { TestSounds.silenced += 1 } else { NSSound.beep() } }
        case .agentWaiting, .agentFinished:
            if settings.notifyOnAgent { Notifier.shared.post(title: title, body: body, sessionID: id, onlyWhenInactive: id == focusedSessionID, model: self) }
        case .commandFinished, .serviceFailed, .notification:
            Notifier.shared.post(title: title, body: body, sessionID: id, onlyWhenInactive: id == focusedSessionID, model: self)
        }
    }

    // MARK: Terminals

    func controller(for id: ID) -> TerminalController {
        if let existing = controllers[id] { return existing }
        let controller = TerminalController(sessionID: id, model: self)
        controllers[id] = controller
        controller.attachIfNeeded()
        controller.attachSoon()
        updateFrameRates()
        return controller
    }

    /// How often each terminal may draw. The one with the keyboard follows the display; the
    /// others on screen, and every terminal while Splashdown is in the background, draw at most
    /// `otherFrameRate` frames a second. An agent's spinner needs no more, and each frame costs
    /// the render thread, the main thread's display cycle and the window server.
    static let otherFrameRate: Float = otherFrameRateOverride ?? 15
    /// `SPLASHDOWN_OTHER_FPS` decides for the other terminals, also on battery (measurements).
    static let otherFrameRateOverride: Float? = ProcessInfo.processInfo.environment["SPLASHDOWN_OTHER_FPS"].flatMap(Float.init)

    /// On battery: the terminal with the keyboard draws at most 30 frames a second, the others 10.
    static let batteryKeyboardFrameRate: Float = 30
    static let batteryOtherFrameRate: Float = 10

    func updateFrameRates() {
        for (id, controller) in controllers {
            let keyboard = appIsActive && id == focusedSessionID
            if savingBattery {
                controller.view.maximumFrameRate = keyboard ? AppModel.batteryKeyboardFrameRate : (AppModel.otherFrameRateOverride ?? AppModel.batteryOtherFrameRate)
            } else {
                controller.view.maximumFrameRate = keyboard ? 0 : AppModel.otherFrameRate
            }
        }
    }

    func sendInput(_ id: ID, _ data: Data) { client?.sendInput(id, data) }

    public func sendText(_ id: ID, _ text: String) { sendInput(id, Data(text.utf8)) }

    func reportFocus() {
        client?.send(.focus(appIsActive ? focusedSessionID : nil))
        updateFrameRates()
    }

    public func setAppActive(_ active: Bool) {
        appIsActive = active
        reportFocus()
    }

    /// Gives the keyboard to the focused session's terminal. The pane may not be
    /// on screen yet (SwiftUI inserts it a moment later), so this keeps trying briefly.
    func focusTerminal() {
        focusGeneration += 1
        attemptFocus(generation: focusGeneration, triesLeft: 40)
    }

    private func attemptFocus(generation: Int, triesLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (triesLeft == 40 ? 0 : 0.015)) { [weak self] in
            guard let self, generation == self.focusGeneration else { return }
            guard let id = self.focusedSessionID, !self.showSearch, !self.showPrompts, self.sheet == nil else { return }
            // Words waiting under a session are corrected and sent from their own field; Return must not land in the terminal.
            if case .session = self.dictation?.target { return }
            let view = self.controller(for: id).view
            if let window = view.window {
                if window.firstResponder !== view { window.makeFirstResponder(view) }
            } else if triesLeft > 0 {
                self.attemptFocus(generation: generation, triesLeft: triesLeft - 1)
            }
        }
    }

    public func applySettingsToTerminals() {
        for (_, controller) in controllers { controller.applySettings() }
        followPowerSource()
    }

    func followPowerSource() {
        let saving = settings.batterySaver && onBattery
        guard saving != savingBattery else { return }
        savingBattery = saving
        updateFrameRates()
        if !saving { releaseHeld() }
    }

    // MARK: Contexts

    func putContext(_ context: WorkContext) {
        if let index = snapshot.workspace.contexts.firstIndex(where: { $0.id == context.id }) {
            guard snapshot.workspace.contexts[index] != context else { return }
            snapshot.workspace.contexts[index] = context
        } else {
            snapshot.workspace.contexts.append(context)
        }
        pending.note(context: context)
        client?.send(.putContext(context))
    }

    public func switchContext(_ id: ID) {
        guard workspace.context(id) != nil, id != workspace.activeContextID else { return }
        snapshot.workspace.activeContextID = id
        zoomed = false
        pending.note(activeContext: id)
        client?.send(.setActiveContext(id))
        ensureLayout()
        reportFocus()
        focusTerminal()
    }

    public func switchContext(offset: Int) {
        let contexts = workspace.contexts
        guard let index = contexts.firstIndex(where: { $0.id == workspace.activeContextID }), contexts.count > 1 else { return }
        switchContext(contexts[((index + offset) % contexts.count + contexts.count) % contexts.count].id)
    }

    @discardableResult
    public func createContext(name: String, colorTag: String, rootDirectory: String?) -> WorkContext {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let context = WorkContext(name: trimmed.isEmpty ? "Context \(workspace.contexts.count + 1)" : trimmed, colorTag: colorTag, rootDirectory: rootDirectory)
        pending.note(context: context, isNew: true)
        putContext(context)
        switchContext(context.id)
        return context
    }

    public func deleteContext(_ id: ID) {
        guard workspace.contexts.count > 1 else {
            show("A workspace needs at least one context")
            return
        }
        let sessionIDs = workspace.sessions(in: id).map(\.id)
        pending.note(deletedContext: id, sessions: sessionIDs)
        snapshot.workspace.sessions.removeAll { $0.contextID == id }
        snapshot.workspace.contexts.removeAll { $0.id == id }
        for session in sessionIDs { controllers[session] = nil }
        if snapshot.workspace.activeContextID == id { snapshot.workspace.activeContextID = snapshot.workspace.contexts.first?.id }
        client?.send(.deleteContext(id))
        ensureLayout()
        reportFocus()
        focusTerminal()
    }

    // MARK: Sessions

    public func select(_ id: ID) {
        guard let session = workspace.session(id) else {
            pendingFocus = id
            return
        }
        if session.contextID != workspace.activeContextID { switchContext(session.contextID) }
        guard var context = workspace.context(session.contextID) else { return }
        if let layout = context.layout {
            if !layout.contains(id) {
                if let focused = context.focusedSessionID, layout.contains(focused) {
                    context.layout = layout.replacing(focused, with: id)
                } else {
                    context.layout = .leaf(id)
                }
            }
        } else {
            context.layout = .leaf(id)
        }
        context.focusedSessionID = id
        putContext(context)
        showOverview = false
        leavePrompts()
        reportFocus()
        focusTerminal()
    }

    /// Creates a session, shows it in the focused pane and focuses it.
    @discardableResult
    public func createSession(_ spec: SessionSpec, inNewPane axis: SplitAxis? = nil) -> ID {
        var spec = spec
        if spec.name.isEmpty {
            spec.name = workspace.uniqueName(spec.agent.map(agents.name(of:)) ?? spec.kind.singular, in: spec.contextID)
        }
        snapshot.workspace.sessions.append(spec)
        var runtime = SessionRuntime(id: spec.id)
        runtime.runState = .starting
        snapshot.runtimes[spec.id] = runtime
        pending.note(session: spec, isNew: true)
        // Tell the service how big the pane will be, so the first prompt is drawn at the right width.
        if let focused = focusedSessionID, let current = controllers[focused], current.cols > 0 {
            let cols = axis == .horizontal ? max(20, current.cols / 2) : current.cols
            let rows = axis == .vertical ? max(5, current.rows / 2) : current.rows
            client?.send(.resize(spec.id, cols: cols, rows: rows))
        }
        client?.send(.putSession(spec, start: true))
        if var context = workspace.context(spec.contextID) {
            if let axis, let focused = context.focusedSessionID, let layout = context.layout, layout.contains(focused) {
                context.layout = layout.splitting(focused, with: spec.id, axis: axis)
                showSplits()
            } else if let focused = context.focusedSessionID, let layout = context.layout, layout.contains(focused) {
                context.layout = layout.replacing(focused, with: spec.id)
            } else {
                context.layout = .leaf(spec.id)
            }
            context.focusedSessionID = spec.id
            putContext(context)
        }
        zoomed = false
        showOverview = false
        leavePrompts()
        reportFocus()
        focusTerminal()
        return spec.id
    }

    func defaultDirectory() -> String? {
        if let id = focusedSessionID, let cwd = runtime(id)?.cwd { return cwd }
        return activeContext?.rootDirectory
    }

    @discardableResult
    public func newShell(inNewPane axis: SplitAxis? = nil) -> ID? {
        guard let context = activeContext else { return nil }
        return createSession(SessionSpec(contextID: context.id, kind: .shell, cwd: defaultDirectory()), inNewPane: axis)
    }

    /// The built-in agents and the user's own (Settings > Agents).
    public var agents: AgentCatalog { settings.agentCatalog }

    @discardableResult
    public func newAgent(_ agent: AgentKind, inNewPane axis: SplitAxis? = nil) -> ID? {
        guard let context = activeContext else { return nil }
        return createSession(SessionSpec(contextID: context.id, kind: .agent, cwd: defaultDirectory(), agent: agent), inNewPane: axis)
    }

    public func updateSession(_ spec: SessionSpec) {
        guard let index = snapshot.workspace.sessions.firstIndex(where: { $0.id == spec.id }) else { return }
        snapshot.workspace.sessions[index] = spec
        pending.note(session: spec)
        client?.send(.putSession(spec, start: false))
    }

    public func rename(_ id: ID, to name: String) {
        guard var spec = workspace.session(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingSessionID = nil
        focusTerminal()
        guard !trimmed.isEmpty, trimmed != spec.name else { return }
        spec.name = String(trimmed.prefix(80))
        updateSession(spec)
    }

    /// Return in a yes/no dialog.
    public func confirmSheet() {
        guard let current = sheet else { return }
        switch current {
        case .confirmClose(let id):
            sheet = nil
            closeSession(id)
        case .confirmDeleteContext(let id):
            sheet = nil
            deleteContext(id)
        default:
            break
        }
    }

    /// Asks before closing when something is still running there.
    public func requestClose(_ id: ID) {
        guard let rt = runtime(id), workspace.session(id) != nil else { return }
        let busy = rt.runState == .running && (rt.commandRunning || rt.agentState == .working || rt.agentState == .waiting)
        if settings.confirmClose && busy {
            sheet = .confirmClose(id)
        } else {
            closeSession(id)
        }
    }

    public func closeSession(_ id: ID) {
        guard workspace.session(id) != nil else { return }
        if var context = workspace.contexts.first(where: { $0.layout?.contains(id) == true }) {
            let remaining = workspace.sessions(in: context.id).filter { $0.id != id }
            let hidden = remaining.first { context.layout?.contains($0.id) != true }
            if let layout = context.layout {
                if let replacement = hidden, layout.sessionIDs.count == 1 {
                    context.layout = .leaf(replacement.id)
                } else {
                    context.layout = layout.removing(id)
                }
            }
            if context.focusedSessionID == id { context.focusedSessionID = context.layout?.sessionIDs.first }
            putContext(context)
        }
        snapshot.workspace.sessions.removeAll { $0.id == id }
        controllers[id] = nil
        pending.note(deletedSession: id)
        client?.send(.deleteSession(id))
        zoomed = false
        reportFocus()
        focusTerminal()
    }

    /// Hides the focused pane; the session keeps running and stays in the sidebar.
    // MARK: Single and Multi

    public var layoutMode: LayoutMode { settings.layoutMode }

    /// The panes show where a dragged session would land: in Multi, with all panes in view.
    var dropZonesShown: Bool { draggingSessionID != nil && layoutMode == .multi && !zoomed }

    /// Single shows the selected session alone; Multi shows the context's panes. The panes are kept
    /// either way, so going back to Multi finds them as they were left.
    public func setLayoutMode(_ mode: LayoutMode) {
        zoomed = false
        showOverview = false
        leavePrompts()
        if mode != layoutMode {
            if mode == .single { rememberArrangements() } else { restoreArrangements() }
        }
        updateSettings { $0.layoutMode = mode }
        reportFocus()
        focusTerminal()
    }

    /// Each context's panes as Multi left them. Selecting a session in Single shows it in the focused
    /// pane's place, as it always has; going back to Multi puts the arrangement back. Kept while the
    /// app runs: after a restart in Single, Multi shows the panes as Single last left them.
    private var multiArrangements: [ID: (layout: PaneLayout, focused: ID?)] = [:]

    private func rememberArrangements() {
        multiArrangements = [:]
        for context in workspace.contexts {
            if let layout = context.layout { multiArrangements[context.id] = (layout, context.focusedSessionID) }
        }
    }

    private func restoreArrangements() {
        defer { multiArrangements = [:] }
        for (id, saved) in multiArrangements {
            guard var context = workspace.context(id) else { continue }
            // Sessions closed or moved to another context meanwhile are left out.
            let valid = Set(workspace.sessions(in: id).map(\.id))
            guard let layout = saved.layout.pruned(keeping: valid) else { continue }
            context.layout = layout
            // The session looked at last in Single stays focused when it has a pane; otherwise the one focused before.
            if !(context.focusedSessionID.map(layout.contains) ?? false) {
                context.focusedSessionID = saved.focused.flatMap { layout.contains($0) ? $0 : nil } ?? layout.sessionIDs.first
            }
            putContext(context)
        }
    }

    /// A drag of a session has started. A drag let go outside the window, or given up with Esc, tells
    /// nobody here; the mouse button does, so it is watched until it is up.
    func beginSessionDrag(_ id: ID) {
        draggingPromptID = nil
        draggingPromptFolderID = nil
        draggingSessionID = id
        sessionDragWatch?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.endSessionDrag()
            }
        }
        // Common modes: AppKit runs its own loop while something is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        sessionDragWatch = timer
    }

    func endSessionDrag() {
        sessionDragWatch?.invalidate()
        sessionDragWatch = nil
        if draggingSessionID != nil { draggingSessionID = nil }
    }

    /// Puts a session beside a pane (or in its place) and focuses it: what dropping it there does.
    @discardableResult
    public func placeSession(_ id: ID, at edge: PaneEdge, of target: ID) -> Bool {
        guard let session = workspace.session(id), var context = activeContext, session.contextID == context.id,
              let layout = context.layout, layout.contains(target), id != target else { return false }
        context.layout = layout.placing(id, at: edge, of: target)
        context.focusedSessionID = id
        putContext(context)
        zoomed = false
        showSplits()
        reportFocus()
        focusTerminal()
        return true
    }

    /// A split only shows in Multi; one made in Single (⌘D, Open in Split Right) switches to it.
    /// The split is made in what Single shows, so the arrangement remembered from Multi is let go.
    func showSplits() {
        multiArrangements = [:]
        if layoutMode != .multi { updateSettings { $0.layoutMode = .multi } }
    }

    public func closePane() {
        guard var context = activeContext, let id = focusedSessionID, let layout = context.layout else { return }
        guard layout.sessionIDs.count > 1 else {
            requestClose(id)
            return
        }
        context.layout = layout.removing(id)
        context.focusedSessionID = context.layout?.sessionIDs.first
        putContext(context)
        zoomed = false
        reportFocus()
        focusTerminal()
    }

    public func focusPane(offset: Int) {
        guard var context = activeContext, let id = focusedSessionID, let next = context.layout?.neighbor(of: id, offset: offset) else { return }
        context.focusedSessionID = next
        putContext(context)
        reportFocus()
        focusTerminal()
    }

    public func focusPane(_ id: ID) {
        guard var context = activeContext, context.layout?.contains(id) == true, context.focusedSessionID != id else { return }
        context.focusedSessionID = id
        putContext(context)
        reportFocus()
    }

    public func selectSession(offset: Int) {
        guard let context = activeContext else { return }
        let ordered = orderedSessions(in: context.id)
        guard !ordered.isEmpty else { return }
        let index = ordered.firstIndex { $0.id == focusedSessionID } ?? 0
        select(ordered[((index + offset) % ordered.count + ordered.count) % ordered.count].id)
    }

    public func selectSession(number: Int) {
        guard let context = activeContext else { return }
        let ordered = orderedSessions(in: context.id)
        guard ordered.indices.contains(number - 1) else { return }
        select(ordered[number - 1].id)
    }

    /// Sidebar order: grouped by kind or by folder, then as arranged by the user; or, in Recent, the
    /// session whose state last changed first.
    public func orderedSessions(in contextID: ID) -> [SessionSpec] {
        if settings.sidebarArrange == .recent { return recentSessions(in: contextID) }
        guard settings.sidebarArrange == .folder else { return SessionKind.allCases.flatMap { sessions(of: $0, in: contextID) } }
        let byID = Dictionary(workspace.sessions(in: contextID).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return folderGroups(in: contextID).flatMap { $0.ids.compactMap { byID[$0] } }
    }

    /// The context's sessions, the one whose state changed last on top (see `SessionRuntime.stateChangedAt`).
    /// A session with no change yet counts from when it was created; ties keep the user's order.
    public func recentSessions(in contextID: ID) -> [SessionSpec] {
        let listed = workspace.sessions(in: contextID)
        return listed.enumerated().sorted { a, b in
            let ta = runtime(a.element.id)?.stateChangedAt ?? a.element.createdAt
            let tb = runtime(b.element.id)?.stateChangedAt ?? b.element.createdAt
            return ta != tb ? ta > tb : a.offset < b.offset
        }.map(\.element)
    }

    /// The folder a session works in.
    public func folder(of session: SessionSpec) -> String? { runtime(session.id)?.cwd ?? session.cwd }

    /// The context's sessions laid out as the folder structure they work in.
    public func folderGroups(in contextID: ID) -> [FolderGroup] {
        FolderTree.build(workspace.sessions(in: contextID).map { (id: $0.id, path: folder(of: $0)) })
    }

    public func setArrange(_ arrange: SidebarArrange) {
        updateSettings { $0.sidebarArrange = arrange }
    }

    /// Opens a shell in a folder (the + on a folder heading).
    public func newShell(in directory: String?) {
        guard let context = activeContext else { return }
        createSession(SessionSpec(contextID: context.id, kind: .shell, cwd: directory ?? defaultDirectory()))
    }

    // MARK: Project icons

    /// The icon of the project a folder belongs to: its own picture, else a badge for its main language.
    /// Looked up in the background and cached.
    func projectIcon(for directory: String?) -> NSImage? {
        guard let directory else { return nil }
        if Date().timeIntervalSince(projectIconChecked[directory] ?? .distantPast) > 120 {
            projectIconChecked[directory] = Date()
            let known = projectIconPaths[directory] ?? projectLanguages[directory].map { "lang:" + $0.rawValue }
            DispatchQueue.global(qos: .utility).async {
                let path = ProjectIcon.find(for: directory)
                let language = path == nil ? ProjectLanguage.detect(for: directory) : nil
                let key = path ?? language.map { "lang:" + $0.rawValue }
                guard key != known else { return }
                let image = path.flatMap { AppModel.thumbnail($0) } ?? language.map { AppModel.languageBadge($0) }
                DispatchQueue.main.async {
                    self.projectIconPaths[directory] = path != nil && image != nil ? path : nil
                    self.projectLanguages[directory] = path == nil ? language : nil
                    self.projectIcons[directory] = image
                }
            }
        }
        return projectIcons[directory]
    }

    /// A stand-in icon: the language's short name on its colour.
    nonisolated static func languageBadge(_ language: ProjectLanguage, side: Int = 64) -> NSImage {
        let image = NSImage(size: NSSize(width: side / 2, height: side / 2))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        let rgb = language.color
        let color = NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                            blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        color.setFill()
        rect.fill()
        // Dark text on light colours, white on the rest.
        let luma = 0.299 * Double((rgb >> 16) & 0xFF) + 0.587 * Double((rgb >> 8) & 0xFF) + 0.114 * Double(rgb & 0xFF)
        let text = language.label as NSString
        let fontSize = CGFloat(side) * (text.length <= 2 ? 0.46 : text.length == 3 ? 0.34 : 0.27)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: luma > 170 ? NSColor(white: 0.1, alpha: 1) : NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(bitmap)
        return image
    }

    /// A small copy of a picture, so a large app icon is not scaled on every redraw.
    nonisolated static func thumbnail(_ path: String, side: Int = 64) -> NSImage? {
        guard let source = NSImage(contentsOfFile: path), source.size.width > 0, source.size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let scale = min(CGFloat(side) / source.size.width, CGFloat(side) / source.size.height)
        let size = NSSize(width: source.size.width * scale, height: source.size.height * scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: (CGFloat(side) - size.width) / 2, y: (CGFloat(side) - size.height) / 2, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: side / 2, height: side / 2))
        image.addRepresentation(bitmap)
        return image
    }

    // MARK: Token usage

    /// Sessions that have used tokens, most first, across all contexts.
    public func sessionsByUsage() -> [(session: SessionSpec, usage: TokenUsage)] {
        workspace.sessions.compactMap { session in
            guard let usage = runtime(session.id)?.usage, usage.total > 0 else { return nil }
            return (session, usage)
        }.sorted { $0.usage.total > $1.usage.total }
    }

    public func setRatio(_ ratio: Double, at path: [Bool]) {
        guard var context = activeContext, let layout = context.layout else { return }
        context.layout = layout.settingRatio(ratio, at: path)
        putContext(context)
    }

    public func restart(_ id: ID) { client?.send(.restartSession(id)) }
    public func stop(_ id: ID) { client?.send(.stopSession(id)) }

    public func move(_ id: ID, toContext contextID: ID) {
        guard var spec = workspace.session(id), spec.contextID != contextID, workspace.context(contextID) != nil else { return }
        if var old = workspace.context(spec.contextID), old.layout?.contains(id) == true {
            old.layout = old.layout?.removing(id)
            if old.focusedSessionID == id { old.focusedSessionID = old.layout?.sessionIDs.first }
            putContext(old)
        }
        spec.contextID = contextID
        updateSession(spec)
        ensureLayout()
    }

    public func reorder(_ id: ID, before target: ID) {
        var sessions = workspace.sessions
        guard id != target, let from = sessions.firstIndex(where: { $0.id == id }) else { return }
        let moved = sessions.remove(at: from)
        guard let to = sessions.firstIndex(where: { $0.id == target }) else { return }
        sessions.insert(moved, at: to)
        snapshot.workspace.sessions = sessions
        client?.send(.reorder(sessions: sessions.map(\.id), contexts: []))
    }

    /// Moves the focused session one place up or down among the sessions of its kind.
    public func moveFocusedSession(by offset: Int) {
        // In Recent the order is the sessions' own, not the user's.
        guard let session = focusedSession, settings.sidebarArrange != .recent else { return }
        let peers = settings.sidebarArrange == .folder
            ? orderedSessions(in: session.contextID).filter { folder(of: $0) == folder(of: session) }
            : sessions(of: listedKind(of: session), in: session.contextID)
        guard let index = peers.firstIndex(where: { $0.id == session.id }), peers.indices.contains(index + offset) else { return }
        if offset < 0 {
            reorder(session.id, before: peers[index + offset].id)
        } else {
            reorder(peers[index + offset].id, before: session.id)
        }
    }

    /// Jumps to the next session that is waiting for the user, across contexts.
    public func jumpToNextAttention() {
        let blocking = snapshot.sortedActions
        guard !blocking.isEmpty else {
            show("Nothing needs you right now")
            return
        }
        let ids = blocking.map(\.sessionID)
        if let current = focusedSessionID, let index = ids.firstIndex(of: current), index + 1 < ids.count {
            select(ids[index + 1])
        } else {
            select(ids[0])
        }
    }

    // MARK: Inbox

    public func answer(_ item: ActionItem, option: ActionOption) {
        if item.kind == .failed && option.keys == "\r" {
            restart(item.sessionID)
            client?.send(.dismissAction(item.id))
        } else {
            sendText(item.sessionID, option.keys)
        }
    }

    public func reply(_ item: ActionItem, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sendText(item.sessionID, trimmed)
        // Submit as a separate write so TUIs treat it as the Return key, not pasted text.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.sendText(item.sessionID, "\r") }
    }

    public func dismiss(_ item: ActionItem) {
        snapshot.actions.removeAll { $0.id == item.id }
        client?.send(.dismissAction(item.id))
    }

    public func clearReviewItems() {
        snapshot.actions.removeAll { !$0.kind.blocking }
        client?.send(.dismissAllActions)
    }

    // MARK: Todos

    func putTodos(_ todos: [TodoItem]) {
        snapshot.workspace.todos = todos
        pending.note(todos: todos)
        client?.send(.putTodos(todos))
    }

    @discardableResult
    public func addTodo(_ title: String, contextID: ID? = nil, sessionID: ID? = nil, priority: TodoPriority = .normal) -> TodoItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let todo = TodoItem(title: trimmed, contextID: contextID, sessionID: sessionID, priority: priority)
        putTodos(workspace.todos + [todo])
        return todo
    }

    public func updateTodo(_ todo: TodoItem) {
        var todos = workspace.todos
        guard let index = todos.firstIndex(where: { $0.id == todo.id }) else { return }
        var updated = todo
        if updated.done && !todos[index].done { updated.completedAt = Date() }
        if !updated.done { updated.completedAt = nil }
        todos[index] = updated
        putTodos(todos)
    }

    public func toggleTodo(_ id: ID) {
        guard var todo = workspace.todos.first(where: { $0.id == id }) else { return }
        todo.done.toggle()
        updateTodo(todo)
    }

    public func deleteTodo(_ id: ID) { putTodos(workspace.todos.filter { $0.id != id }) }

    public func clearCompletedTodos() { putTodos(workspace.todos.filter { !$0.done }) }

    public func moveTodo(_ id: ID, before target: ID) {
        var todos = workspace.todos
        guard id != target, let from = todos.firstIndex(where: { $0.id == id }) else { return }
        let moved = todos.remove(at: from)
        guard let to = todos.firstIndex(where: { $0.id == target }) else { return }
        todos.insert(moved, at: to)
        putTodos(todos)
    }

    /// Types a todo into an agent session as a prompt (without submitting it).
    public func sendTodoToSession(_ todo: TodoItem, sessionID: ID) {
        guard workspace.session(sessionID) != nil else { return }
        let text = todo.notes.isEmpty ? todo.title : "\(todo.title)\n\(todo.notes)"
        guard controller(for: sessionID).paste(text) else { return }
        select(sessionID)
        panel = nil
    }

    // MARK: Aliases and environment

    /// The rows of an editor: Splashdown's own, and the ones for "All terminals" (`system`), which are
    /// the lines of the ~/.zshrc block, made from the block's `generation`.
    public func setAliases(_ rows: [AliasEntry], zshrc generation: Int? = nil) {
        // A line in ~/.zshrc is always on.
        let own = rows.filter { !$0.system }, file = rows.filter(\.system).map { var e = $0; e.enabled = true; return e }
        let fileChanged = generation != nil && file != snapshot.zshrc.aliases
        guard own != workspace.aliases || fileChanged else { return }
        snapshot.workspace.aliases = own
        if generation == snapshot.zshrc.generation { snapshot.zshrc.aliases = file }
        send(.putAliases(rows, zshrc: generation), slot: "aliases", settled: fileChanged)
    }

    public func setEnv(_ rows: [EnvEntry], zshrc generation: Int? = nil) {
        let own = rows.filter { !$0.system }, file = rows.filter(\.system).map { var e = $0; e.enabled = true; return e }
        let fileChanged = generation != nil && file != snapshot.zshrc.env
        guard own != workspace.env || fileChanged else { return }
        snapshot.workspace.env = own
        if generation == snapshot.zshrc.generation { snapshot.zshrc.env = file }
        send(.putEnv(rows, zshrc: generation), slot: "env", settled: fileChanged)
    }

    /// With a change to ~/.zshrc, sent once typing pauses, so the file is not written on every
    /// keystroke (a terminal opened meanwhile would get half a value). The latest list wins.
    private func send(_ message: ClientMessage, slot: String, settled: Bool) {
        pendingPuts[slot]?.cancel()
        guard settled else {
            pendingPuts[slot] = nil
            client?.send(message)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingPuts[slot] = nil
            self?.client?.send(message)
        }
        pendingPuts[slot] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Sends a change to ~/.zshrc still waiting for typing to pause, as an editor is left: a shell
    /// used right after closing Settings has it.
    public func flushPendingPuts() {
        let waiting = Array(pendingPuts.values)
        pendingPuts = [:]
        for work in waiting {
            work.perform()
            work.cancel()
        }
    }

    /// Names, scopes and switches of the secrets. Values are sent one at a time with `setSecretValue`.
    public func setSecrets(_ secrets: [SecretEntry]) {
        let known = Dictionary(workspace.secrets.map { ($0.id, $0.hasValue) }, uniquingKeysWith: { a, _ in a })
        let merged = secrets.map { entry -> SecretEntry in
            var entry = entry
            entry.hasValue = known[entry.id] ?? false
            return entry
        }
        guard merged != workspace.secrets else { return }
        snapshot.workspace.secrets = merged
        client?.send(.putSecrets(merged))
    }

    /// Stores a secret's value in the Keychain (through the background service). Empty removes it.
    public func setSecretValue(_ id: ID, _ value: String) {
        if let index = snapshot.workspace.secrets.firstIndex(where: { $0.id == id }) {
            snapshot.workspace.secrets[index].hasValue = !value.isEmpty
        }
        client?.send(.setSecretValue(id: id, value: value))
    }

    public func revealSecret(_ id: ID, _ completion: @escaping (String?) -> Void) {
        guard let client else {
            completion(nil)
            return
        }
        client.secretValue(id, completion)
    }

    @discardableResult
    public func addSecret(name: String, value: String, contextID: ID? = nil, enabled: Bool = true) -> SecretEntry {
        let entry = SecretEntry(name: name, enabled: enabled, contextID: contextID)
        setSecrets(workspace.secrets + [entry])
        if !value.isEmpty { setSecretValue(entry.id, value) }
        return entry
    }

    public func openSettings(_ tab: SettingsTab, highlight: ID? = nil) {
        settingsTab = tab
        highlightEntryID = highlight
        openSettingsWindow?()
    }

    // MARK: Settings

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        var copy = settings
        change(&copy)
        guard copy != settings else { return }
        settings = copy
        try? ConfigFile.save(copy, paths: paths)
        // Our own write is not news when the file watcher reports it.
        lastConfigText = try? String(contentsOf: paths.configFile, encoding: .utf8)
        applySettingsToTerminals()
    }

    public func changeFontSize(by delta: Double) {
        updateSettings { $0.fontSize = min(72, max(6, delta == 0 ? 13 : $0.fontSize + delta)) }
    }

    public func reloadUserThemes() {
        let home = NSHomeDirectory()
        userThemes = TerminalTheme.loadUserThemes(directories: [paths.home.appendingPathComponent("themes").path,
                                                                home + "/.config/ghostty/themes"])
    }

    public func importGhosttyConfig() {
        for path in ConfigFile.ghosttyConfigCandidates() {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let result = ConfigFile.importGhostty(text, into: settings)
            settings = result.settings
            try? ConfigFile.save(result.settings, paths: paths)
            if !result.keybinds.isEmpty {
                try? ConfigFile.rewrite(paths: paths, current: result.settings) { ConfigFile.addingKeybinds($0, result.keybinds) }
            }
            lastConfigText = nil
            reloadConfig()
            reloadUserThemes()
            applySettingsToTerminals()
            lastGhosttySkipped = result.skipped
            let keys = result.keybinds.isEmpty ? "" : " (\(result.keybinds.count) key binding\(result.keybinds.count == 1 ? "" : "s"))"
            // What was passed over is named, not only counted; the full list is kept for Settings.
            let skipped = result.skipped.isEmpty ? "" : " · not supported: " + result.skipped.prefix(3).joined(separator: "; ")
                + (result.skipped.count > 3 ? " and \(result.skipped.count - 3) more" : "")
            show("Imported \(result.imported) setting\(result.imported == 1 ? "" : "s") from Ghostty\(keys)\(skipped)", seconds: result.skipped.isEmpty ? 2.6 : 10)
            return
        }
        show("No Ghostty configuration found")
    }

    // MARK: Search

    func loadPromptsIfStale() {
        guard Date().timeIntervalSince(promptsLoadedAt) > 5 else { return }
        promptsLoadedAt = Date()
        let own = paths.promptsFile
        let home = NSHomeDirectory()
        DispatchQueue.global(qos: .userInitiated).async {
            let merged = PromptHistory.merged([
                PromptHistory.loadOwn(own),
                PromptHistory.loadClaude(URL(fileURLWithPath: home + "/.claude/history.jsonl")),
                PromptHistory.loadCodex(URL(fileURLWithPath: home + "/.codex/history.jsonl")),
            ])
            DispatchQueue.main.async { self.prompts = merged }
        }
    }

    public func openSearch(_ category: SearchCategory = .all) {
        loadPromptsIfStale()
        searchCategory = category
        if mainWindow?.firstResponder is SplashdownTerminalView { mainWindow?.makeFirstResponder(nil) }
        showSearch = true
    }

    public func closeSearch() {
        // End text editing cleanly before the field goes away.
        if mainWindow?.firstResponder is NSText { mainWindow?.makeFirstResponder(nil) }
        showSearch = false
        focusTerminal()
    }

    public func searchItems() -> [SearchItem] {
        var items = SearchEngine.items(snapshot: snapshot)
        for command in commands {
            items.append(SearchItem(id: "command:\(command.id)", category: .commands, title: command.title,
                                    subtitle: command.shortcut, symbol: command.symbol, target: .command(command.id),
                                    keywords: command.keywords))
        }
        var agentMap: [String: ID] = [:]
        for session in workspace.sessions { if let id = session.agentSessionID { agentMap[id] = session.id } }
        items.append(contentsOf: library.searchItems())
        items.append(contentsOf: PromptHistory.searchItems(prompts, sessionForAgentID: agentMap))
        return items
    }

    public func activate(_ item: SearchItem, alternate: Bool = false) {
        closeSearch()
        switch item.target {
        case .session(let id): select(id)
        case .context(let id): switchContext(id)
        case .prompt(let sessionID, let text, _):
            if alternate, let focused = focusedSessionID {
                _ = controller(for: focused).paste(text)
            } else if let sessionID, workspace.session(sessionID) != nil {
                select(sessionID)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                show("Prompt copied")
            }
        case .output(let sessionID, _):
            select(sessionID)
        case .command(let id): run(id)
        case .todo:
            panel = .todos
        case .savedPrompt(let id):
            if alternate, let focused = focusedSessionID {
                sendPrompt(id, to: focused, reveal: true)
            } else {
                openPrompts(select: id)
            }
        case .alias(let id): openSettings(.aliases, highlight: id)
        case .env(let id): openSettings(.environment, highlight: id)
        case .secret(let id): openSettings(.secrets, highlight: id)
        case .action(let id):
            if let action = snapshot.actions.first(where: { $0.id == id }) { select(action.sessionID) }
            panel = .actions
        }
    }

    // MARK: Commands

    /// Runs a command by its id (`new.shell`) or by its action name (`new_shell`).
    public func run(_ id: String) {
        if let action = KeyActions.byCommand[id] ?? KeyActions.byName[KeyActions.canonical(id)] {
            perform(action.name)
        } else if let command = commands.first(where: { $0.id == id }) {
            command.run(self)
        } else if KeyActions.customAgentID(id) != nil {
            perform(id) // `new_agent:<id>` of one of the user's own agents
        }
    }

    /// The commands Search Everything lists: the actions of the table, with the shortcut each has
    /// now, and the ones that depend on what exists (contexts, themes).
    public var commands: [AppCommand] {
        var list: [AppCommand] = KeyActions.all.filter(\.inSearch).map { action in
            AppCommand(id: action.command, title: action.title, symbol: action.symbol, shortcut: keys.shortcut(for: action.name), keywords: action.keywords) { $0.perform(action.name) }
        }
        // The user's own agents (Settings > Agents), after the built-in ones.
        let own = agents.custom.map(KeyActions.agentAction).map { action in
            AppCommand(id: action.command, title: action.title, symbol: action.symbol, shortcut: keys.shortcut(for: action.name), keywords: action.keywords) { $0.perform(action.name) }
        }
        let afterAgents = (list.lastIndex { $0.id.hasPrefix("new.agent.") } ?? list.count - 1) + 1
        list.insert(contentsOf: own, at: afterAgents)
        for context in workspace.contexts where context.id != workspace.activeContextID {
            list.append(AppCommand(id: "session.move.\(context.name)", title: "Move Session to Context “\(context.name)”", symbol: "arrow.right.circle", shortcut: "", keywords: "workspace") { m in
                if let id = m.focusedSessionID { m.move(id, toContext: context.id) }
            })
        }
        for theme in allThemes {
            list.append(AppCommand(id: "theme.\(theme.name)", title: "Theme: \(theme.name)", symbol: "paintpalette", shortcut: "") { m in
                m.updateSettings { $0.theme = theme.name; $0.lightTheme = "" }
            })
        }
        return list
    }

    public func toggle(_ which: SidePanel) {
        panel = panel == which ? nil : which
        if panel == .improve { readWorkflowProgress() }
        if panel == nil { focusTerminal() }
    }

    /// Shows a short message at the bottom of the window; with `seconds` nil it stays until the next one.
    public func show(_ message: String, seconds: Double? = 2.6) {
        toast = message
        toastWork?.cancel()
        toastWork = nil
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
