import SplashdownCore
import CSplashdownPTY
import Darwin
import Foundation
import SwiftTerm

/// Anything that can receive frames from the host (a socket client, or a test).
public protocol HostClient: AnyObject {
    func deliver(_ frame: Frame)
}

/// Persisted next to the workspace so sessions come back after a reboot.
struct RuntimeState: Codable {
    var cwd: [ID: String] = [:]
    var stopped: Set<ID> = []
    var suppressRestore = false
    /// Last window size of each session, so a restored shell draws its prompt at the right width.
    var size: [ID: [Int]]? = [:]
    /// Last plan usage Claude Code reported, so the numbers are there right after a restart.
    var plan: PlanUsage?
    /// Each agent session's last prompt, answer and document, so the bar under it survives a restart.
    var briefs: [ID: SessionBrief]? = [:]

    init() {}

    // Read by newer and older service versions than the one that wrote it: a missing key takes
    // its default and an unreadable optional is dropped, instead of losing every saved folder.
    private enum CodingKeys: String, CodingKey { case cwd, stopped, suppressRestore, size, plan, briefs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cwd = (try? c.decodeIfPresent([ID: String].self, forKey: .cwd)) ?? [:]
        stopped = (try? c.decodeIfPresent(Set<ID>.self, forKey: .stopped)) ?? []
        suppressRestore = (try? c.decodeIfPresent(Bool.self, forKey: .suppressRestore)) ?? false
        size = (try? c.decodeIfPresent([ID: [Int]].self, forKey: .size)) ?? [:]
        plan = (try? c.decodeIfPresent(PlanUsage.self, forKey: .plan)) ?? nil
        briefs = (try? c.decodeIfPresent([ID: SessionBrief].self, forKey: .briefs)) ?? [:]
    }
}

final class LiveSession {
    let id: ID
    var master: Int32 = -1
    var pid: pid_t = 0
    var readSource: DispatchSourceRead?
    var procSource: DispatchSourceProcess?
    var writeSource: DispatchSourceWrite?
    var pendingWrite = Data()
    var engine: TermEngine
    var scanner = OSCScanner()
    var tracker: AgentTracker
    var log: FileHandle?
    var logSize = 0
    var subscribers: [ObjectIdentifier: HostClient] = [:]
    var startedAt = Date()
    var commandStartedAt: Date?
    var sawOSC7 = false
    /// When a Codex running here first went to work, for finding the session file it then wrote.
    var agentSince: Date?
    var userStopped = false
    var restartWork: DispatchWorkItem?
    var cols: Int
    var rows: Int
    /// Transcripts of the agent conversations held here, each followed incrementally.
    var transcripts: [String: TranscriptScanner] = [:]
    var currentTranscript: String?
    /// The transcript the agent running now has reported. `currentTranscript` outlives the agent (token
    /// use is still shown); this does not, so a Claude started later is not shown the last one's conversation.
    var liveTranscript: String?
    /// The id of the conversation `liveTranscript` belongs to, when a hook gave it.
    var liveConversation: String?
    /// The process in front in the session's terminal, as last looked at.
    var foregroundPID: pid_t = 0
    /// Conversations found to belong to a Claude other than the one in front here, by id.
    var foreignConversations: Set<String> = []

    func forgetLiveTranscript() {
        liveTranscript = nil
        liveConversation = nil
    }
    var usageDirty = false
    /// The start prompt Splashdown has typed here and not yet seen come back as a prompt.
    var typedStartPrompt: String?
    var usageScanning = false
    var statusReport: StatusLineReport?
    /// "Went to sleep mid-response" notices on screen already dealt with; nil until first looked.
    var sleepNotices: Int?
    var sleepNoticedAt: Date?
    /// Sleep notices on the screen at `engine.revision` `sleepCountRevision`; recounted only when the screen moved.
    var sleepCount = 0
    var sleepCountRevision: Int?
    /// The screen revision last searched for a port, so an unchanged screen is not searched again.
    var portScanRevision: Int?

    init(id: ID, cols: Int, rows: Int, scrollback: Int, declaredAgent: AgentKind?, catalog: AgentCatalog = .standard) {
        self.id = id
        self.cols = cols
        self.rows = rows
        engine = TermEngine(cols: cols, rows: rows, scrollback: scrollback)
        tracker = AgentTracker(declaredAgent: declaredAgent, catalog: catalog)
    }

    var isRunning: Bool { pid > 0 }
}

/// Owns every terminal session. Runs in the background service so sessions
/// keep running when the app quits, and are rebuilt after a reboot.
public final class SessionHost {
    public let paths: SplashdownPaths
    /// How long the app may take to prove itself. It answers at once, off its main thread, but the Mac may be very busy.
    var proofTime: TimeInterval = 15
    /// Questions not answered in time, by client; see `answeredLate`.
    var overdue: [ObjectIdentifier: String] = [:]
    /// Ends a client's connection (set by the server).
    var hangUp: ((HostClient) -> Void)?
    /// See `SessionHost.trustedParent(paths:)`.
    let trustedParent: pid_t?
    public let queue = DispatchQueue(label: "io.github.splashdown-terminal.splashdown.host")
    public var ctlPath: String
    /// Overrides the login shell (tests).
    public var shellOverride: String?
    public var baseEnvironment: [String: String]
    public var onShutdown: (() -> Void)?
    public let startedAt = Date()
    /// Identifies the program file this service runs from; windows compare it with the copy on disk.
    public var build: String?
    /// The listening socket, so a handoff can keep it open.
    public var listenFD: Int32 = -1

    /// A scrollback log past `logCap` is cut down to its last `logKeep` bytes (smaller in tests, which then write less).
    var logCap = 4 * 1024 * 1024
    var logKeep = 2 * 1024 * 1024
    /// Most rows a client can ask for at once, and most search hits it gets back.
    static let maxScreenLines = 10_000
    static let maxSearchHits = 1_000
    /// Input waiting for a program that does not read it; beyond this, more input is dropped.
    static let maxPendingWrite = 16 * 1024 * 1024

    /// Ids name files (scrollback logs, variable files), so ids from clients must be plain:
    /// letters, digits, `-` and `_`, at most 128 of them. UUIDs qualify.
    static func isSafeID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128 else { return false }
        return id.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || b == 0x2d || b == 0x5f
        }
    }

    /// A line in the service's own log (its standard error goes to daemon.log).
    static func note(_ text: String) {
        FileHandle.standardError.write(Data("splashdown: \(text)\n".utf8))
    }

    var workspace: Workspace
    var runtimes: [ID: SessionRuntime] = [:]
    var live: [ID: LiveSession] = [:]
    var actions: [ActionItem] = []
    var clients: [ObjectIdentifier: HostClient] = [:]
    var focus: [ObjectIdentifier: ID] = [:]
    /// What each client may do, decided when it connected, and who it is.
    var roles: [ObjectIdentifier: ClientRole] = [:]
    var peers: [ObjectIdentifier: PeerInfo] = [:]
    /// Clients that look like the app and have not answered yet (see `UnprovenOwner`).
    var unproven: [ObjectIdentifier: UnprovenOwner] = [:]
    /// Who last used each connection from the other end.
    var speaker: [ObjectIdentifier: PeerInfo.Identity] = [:]
    var runtimeState: RuntimeState
    var settings: Settings {
        didSet {
            if settings.workflowMeasure != oldValue.workflowMeasure { workflow.setEnabled(settings.workflowMeasure) }
            guard settings.agents != oldValue.agents else { return }
            catalog = settings.agentCatalog
            for session in live.values { session.tracker.catalog = catalog }
        }
    }
    /// The built-in agents and the user's own, from the settings.
    var catalog = AgentCatalog.standard
    var settingsStamp: Date?
    var revision = 0
    var broadcastScheduled = false
    var saveScheduled = false
    var ticker: DispatchSourceTimer?
    /// Splashdown's block in `~/.zshrc`, as last read or written (see Zshrc.swift). The generation
    /// starts from the clock, so a window that knew a service before this one never matches it.
    var zshrc = ZshrcState(generation: Int(Date().timeIntervalSince1970 * 1000))
    /// The file as last read or written (modified, size, file number).
    var zshrcStamp: [AnyHashable]?
    /// The block's lines in the order they are in the file.
    var zshrcLayout: [ZshrcBlock.Item] = []
    /// The text between the markers as last read or written, so Splashdown's own write is not taken for an edit.
    var zshrcBlockText: String?
    /// A change seen in the file that is waited on for a moment, in case it is still being saved.
    var zshrcPendingStamp: (stamp: [AnyHashable]?, seen: Date)?
    /// The folder zsh reads `.zshrc` from, as the user's own zsh says (`ZDOTDIR` may be set in `.zshenv`).
    var zshrcDirectory: String?
    /// When zsh was last asked for it, while the answer is pending or after asking failed.
    var zshrcDirectoryAsked: Date?
    /// What `~/.zshenv` looked like when zsh was asked for ZDOTDIR, so a change there is asked about again.
    var zshrcDirectorySource: [AnyHashable]?
    var lastSize = (cols: 100, rows: 30)
    var portChecksInFlight = Set<ID>()
    var pendingSize: [ID: [Int]] = [:]
    /// Contexts and sessions deleted while this service has been running; never re-created by a late edit.
    var deletedIDs = Set<ID>()
    let secretStore: SecretStore
    /// Counts how sessions are used, for "Improve my workflow" (see WorkflowRecorder).
    let workflow: WorkflowRecorder
    /// When each session set to start over last did, and how many times in a row with nobody typing.
    var startedOver: [ID: Date] = [:]
    var startOverRounds: [ID: Int] = [:]
    /// Sessions whose next start is a new conversation, not a resumed one.
    var freshStarts = Set<ID>()
    /// Most times a session starts over without the user typing in it; a job that never runs dry stops here.
    public var startOverLimit = 100
    /// Rounds of periodic work between two savings of those counts.
    public var workflowSaveTicks = 300
    /// Secret values by id, read from the store on first use. nil until then, or when reading failed.
    var secretValues: [ID: String]?
    var secretsProblem: String?
    var plan: PlanUsage?
    /// Every Claude Code transcript on this Mac written to in the current weekly window, to know what a session's share is of.
    var weekScanners: [String: TranscriptScanner] = [:]
    /// List price of everything Claude Code used here since the weekly window began. nil until first added up.
    var weekTotalCost: Double?
    var weekStart: Date?
    var weekScanning = false
    var tickCount = 0
    /// Seconds between rounds right now: `tickInterval`, or three times that on battery (`savingBattery`).
    var tickSpacing: TimeInterval = 0
    /// On battery with the battery saver on: rounds of checks come every 3 s instead of every second.
    var savingBattery = false
    let powerWatch = PowerSource.Watch()
    /// Whether the Mac runs on battery, when not `powerWatch` (tests).
    var onBattery: (() -> Bool)?
    /// Per process in a session, as at the last measurement; and when that was.
    var cpuSeen: [pid_t: CPUSeen] = [:]
    var cpuSeenAt: TimeInterval?
    /// Ended children not collected yet; the periodic tick keeps trying, so none stays a zombie.
    var pidsToReap = Set<pid_t>()
    /// Rounds of periodic work between two looks at all of the week's transcripts.
    var weekScanTicks = 120
    /// Rounds of periodic work between two CPU measurements (fewer in tests, which then wait less).
    var cpuTicks = 5
    /// How long an agent's screen must stay still before a turn read off it counts as finished (shorter in tests).
    var screenSettle: TimeInterval = 1.5
    /// How long a hung-up process gets to end before it is killed (shorter in tests, which wait for it).
    var killGrace: TimeInterval = 1.5
    /// How long after its agent finished a session set to start over begins again (shorter in tests).
    var startOverDelay: TimeInterval = 1
    /// How long a session runs before, and a sleep notice stands before, "continue" is typed (shortened in tests).
    public var sleepWarmUp = SleepResume.warmUp
    public var sleepSettle = SleepResume.settle
    /// Seconds between rounds of periodic work. `SPLASHDOWN_TICK` shortens it so tests need not wait for it.
    public var tickInterval: TimeInterval = ProcessInfo.processInfo.environment["SPLASHDOWN_TICK"].flatMap(Double.init).map { min(1, max(0.05, $0)) } ?? 1

    /// Where secret values are kept: the Keychain. `SPLASHDOWN_SECRETS_FILE` (a plain file, for tests)
    /// counts only with a Splashdown folder of its own, so it can never move the user's real secrets out.
    static func secretStore(paths: SplashdownPaths, environment: [String: String]) -> SecretStore {
        if let file = environment["SPLASHDOWN_SECRETS_FILE"], !file.isEmpty, !paths.isStandardHome {
            return FileSecretStore(url: URL(fileURLWithPath: file))
        }
        return KeychainSecretStore.forHome(paths)
    }

    public init(paths: SplashdownPaths, ctlPath: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                secretStore: SecretStore? = nil, workflowKeys: SecretStore? = nil) {
        self.paths = paths
        GitApprovals.shared.keep(in: paths.gitApprovalsFile)
        self.trustedParent = SessionHost.trustedParent(paths: paths)
        self.ctlPath = ctlPath
        self.baseEnvironment = environment
        self.build = BuildIdentity.of(path: ctlPath)
        self.secretStore = secretStore ?? SessionHost.secretStore(paths: paths, environment: environment)
        workflow = WorkflowRecorder(paths: paths, keys: workflowKeys ?? WorkflowRecorder.keyStore(paths: paths, environment: environment),
                                    note: SessionHost.note)
        try? paths.ensure()
        // Scrollback and state are private to this user.
        SessionHost.makePrivate(paths)
        workspace = JSONStore.loadWorkspace(paths: paths)
        runtimeState = JSONStore.load(RuntimeState.self, from: paths.runtimeFile) ?? RuntimeState()
        settings = ConfigFile.load(paths: paths)
        catalog = settings.agentCatalog
        workflow.setEnabled(settings.workflowMeasure)
        plan = runtimeState.plan?.current()
        for session in workspace.sessions {
            var runtime = SessionRuntime(id: session.id)
            runtime.brief = runtimeState.briefs?[session.id]
            runtimes[session.id] = runtime
        }
    }

    // MARK: Lifecycle

    /// Writes support files and brings sessions back. Call once, on `queue`.
    public func start(adopting handoff: Handoff? = nil) {
        try? ShellIntegration.install(into: paths.integrationDir)
        try? ClaudeHooks.install(paths: paths, ctlPath: ctlPath)
        if !workspace.secrets.isEmpty { syncSecretFlags() }
        // Settings' entries for every terminal stored by an earlier build of this one are Splashdown's now.
        for index in workspace.aliases.indices { workspace.aliases[index].system = false }
        for index in workspace.env.indices { workspace.env[index].system = false }
        readZshrc()
        writeVarsFiles()
        let restore = settings.restoreSessions && !runtimeState.suppressRestore
        runtimeState.suppressRestore = false
        if let handoff { prepareAdoption(handoff) }
        for session in workspace.sessions {
            if let handoff, adopt(session, from: handoff) { continue }
            let hadLog = FileManager.default.fileExists(atPath: paths.log(for: session.id).path)
            let wanted: Bool
            switch session.kind {
            case .service, .portForward: wanted = session.autoStart
            default: wanted = true
            }
            if restore && wanted && !runtimeState.stopped.contains(session.id) {
                startSession(session.id, restored: hadLog)
            } else {
                runtimes[session.id]?.runState = .stopped
                runtimes[session.id]?.cwd = runtimeState.cwd[session.id]
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.tick() }
        ticker = timer
        followPowerSource()
        timer.resume()
        scheduleSave()
    }

    public func shutdown(killSessions: Bool) {
        runtimeState.suppressRestore = killSessions
        saveWorkflow()
        saveNow()
        // What is on disk now is what the next service starts from; nothing that happens while this
        // one winds down (its sessions ending, a save that was already scheduled) may replace it.
        isShutDown = true
        ticker?.cancel()
        for (_, session) in live where session.isRunning {
            session.userStopped = true
            session.restartWork?.cancel()
            kill(-session.pid, SIGHUP)
            kill(session.pid, SIGHUP)
        }
        onShutdown?()
    }

    // MARK: Clients

    /// `peer` is who connected; nil for a client inside this process, which may do everything.
    public func addClient(_ client: HostClient, peer: PeerInfo? = nil) {
        let key = ObjectIdentifier(client)
        clients[key] = client
        let role = role(for: peer)
        peers[key] = peer
        roles[key] = role
        if role == .owner, mustProve(peer) {
            roles[key] = .tool
            askForProof(client)
        }
    }

    public func removeClient(_ client: HostClient) {
        let key = ObjectIdentifier(client)
        clients[key] = nil
        focus[key] = nil
        roles[key] = nil
        peers[key] = nil
        unproven[key] = nil
        overdue[key] = nil
        speaker[key] = nil
        takesChanges[key] = nil
        for (_, session) in live { session.subscribers[key] = nil }
    }

    public func snapshot() -> Snapshot {
Snapshot(workspace: workspace, runtimes: runtimes, actions: actions, revision: revision,
                 plan: plan?.current(), secretsProblem: secretsProblem, zshrc: zshrc)
            .withClaude(home: claudeHome)
    }

    /// Clients that asked for changes instead of whole snapshots: true once they hold `lastBroadcast`.
    var takesChanges: [ObjectIdentifier: Bool] = [:]
    /// The snapshot last sent to every client, which the next change is made against.
    var lastBroadcast: Snapshot?

    func changed(save: Bool = false) {
        if save { scheduleSave() }
        guard !broadcastScheduled else { return }
        broadcastScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            guard let self else { return }
            self.broadcastScheduled = false
            self.revision += 1
            let snapshot = self.snapshot()
            var whole: Frame?
            var change: Frame?
            for (key, client) in self.clients {
                if self.takesChanges[key] == true, let last = self.lastBroadcast {
                    if change == nil { change = Frame.message(ServerMessage.snapshotChange(SnapshotChange(from: last, to: snapshot))) }
                    client.deliver(change!)
                } else {
                    if whole == nil { whole = Frame.message(ServerMessage.snapshot(snapshot)) }
                    client.deliver(whole!)
                    if self.takesChanges[key] == false { self.takesChanges[key] = true }
                }
            }
            self.lastBroadcast = snapshot
        }
    }

    func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            self?.saveScheduled = false
            self?.saveNow()
        }
    }

    private var isShutDown = false

    func saveNow() {
        guard !isShutDown else { return }
        try? JSONStore.save(workspace, to: paths.workspaceFile)
        for (id, rt) in runtimes { if let cwd = rt.cwd { runtimeState.cwd[id] = cwd } }
        let known = Set(workspace.sessions.map(\.id))
        runtimeState.cwd = runtimeState.cwd.filter { known.contains($0.key) }
        runtimeState.stopped = runtimeState.stopped.intersection(known)
        var sizes: [ID: [Int]] = [:]
        for (id, session) in live where known.contains(id) { sizes[id] = [session.cols, session.rows] }
        runtimeState.size = sizes
        runtimeState.plan = plan
        var briefs: [ID: SessionBrief] = [:]
        for (id, rt) in runtimes where known.contains(id) { if let brief = rt.brief { briefs[id] = brief } }
        runtimeState.briefs = briefs
        try? JSONStore.save(runtimeState, to: paths.runtimeFile)
    }

    func emit(_ event: DaemonEvent, session: ID?, title: String, body: String) {
        let frame = Frame.message(ServerMessage.event(event, sessionID: session, title: title, body: body))
        for (_, client) in clients { client.deliver(frame) }
    }

    func isFocused(_ id: ID) -> Bool { focus.values.contains(id) }

    // MARK: Messages

    public func handle(_ frame: Frame, from client: HostClient) {
        if holdUntilProven(frame, from: client) { return }
        switch frame {
        case .input(let session, let data):
            // Typing into a session is for the app alone.
            guard roles[ObjectIdentifier(client)] ?? .owner == .owner else {
                refuse("type into a session", from: client)
                return
            }
            input(session, data)
        case .json:
            guard let message = frame.decode(ClientMessage.self) else {
                client.deliver(.message(ServerMessage.error("Unreadable message")))
                return
            }
            handle(message, from: client)
        default:
            break
        }
    }

    public func handle(_ message: ClientMessage, from client: HostClient) {
        let key = ObjectIdentifier(client)
        let role = roles[key] ?? .owner
        guard permits(message, role: role, peer: peers[key]) else {
            refuse(SessionHost.describe(message), from: client)
            return
        }
        switch message {
        case .hello(let version, _, let changes):
            client.deliver(.message(ServerMessage.welcome(version: SplashdownProtocol.version, pid: getpid(), startedAt: startedAt, build: build)))
            if version == SplashdownProtocol.version {
                client.deliver(.message(ServerMessage.snapshot(snapshot())))
            }
            // This snapshot may be newer than the last one broadcast, so the next broadcast goes to
            // this client whole too; only after that is it in step with the others.
            if changes == true { takesChanges[key] = false } else { takesChanges[key] = nil }
        case .reorder(let sessions, let contexts):
            workspace.sessions = reordered(workspace.sessions, by: sessions)
            workspace.contexts = reordered(workspace.contexts, by: contexts)
            changed(save: true)
        case .putContext(var context):
            guard SessionHost.isSafeID(context.id) else {
                client.deliver(.message(ServerMessage.error("Invalid context id")))
                return
            }
            // A window may still be sending edits for something that was just deleted.
            guard !deletedIDs.contains(context.id) else { return }
            let valid = Set(workspace.sessions(in: context.id).map(\.id))
            context.layout = context.layout?.pruned(keeping: valid)
            if let index = workspace.contexts.firstIndex(where: { $0.id == context.id }) {
                workspace.contexts[index] = context
            } else {
                workspace.contexts.append(context)
                writeVarsFiles()
            }
            changed(save: true)
        case .deleteContext(let id):
            guard workspace.contexts.count > 1, workspace.context(id) != nil else { return }
            for session in workspace.sessions(in: id) { removeSession(session.id) }
            workspace.contexts.removeAll { $0.id == id }
            deletedIDs.insert(id)
            workspace.normalize()
            changed(save: true)
        case .setActiveContext(let id):
            guard workspace.context(id) != nil else { return }
            workspace.activeContextID = id
            changed(save: true)
        case .putSession(var spec, let start):
            if role != .owner { spec.withholdSecrets = true }
            guard SessionHost.isSafeID(spec.id) else {
                client.deliver(.message(ServerMessage.error("Invalid session id")))
                return
            }
            guard workspace.context(spec.contextID) != nil, !deletedIDs.contains(spec.id) else { return }
            if let index = workspace.sessions.firstIndex(where: { $0.id == spec.id }) {
                if spec.agentSessionID == nil { spec.agentSessionID = workspace.sessions[index].agentSessionID }
                workspace.sessions[index] = spec
            } else {
                if spec.name.isEmpty { spec.name = workspace.uniqueName(spec.kind.singular, in: spec.contextID) }
                workspace.sessions.append(spec)
                runtimes[spec.id] = SessionRuntime(id: spec.id)
                runtimes[spec.id]?.runState = .stopped
                if start { startSession(spec.id, restored: false) }
            }
            changed(save: true)
        case .deleteSession(let id):
            guard SessionHost.isSafeID(id) else { return }
            removeSession(id)
            changed(save: true)
        case .restartSession(let id):
            restartSession(id)
        case .stopSession(let id):
            stopSession(id)
        case .attach(let id):
            guard let session = live[id] else {
                client.deliver(.replay(session: id, data: savedLog(id)))
                return
            }
            session.log?.synchronizeFile()
            client.deliver(.replay(session: id, data: savedLog(id)))
            session.subscribers[key] = client
        case .detach(let id):
            live[id]?.subscribers[key] = nil
        case .resize(let id, let cols, let rows):
            resize(id, cols: cols, rows: rows)
        case .focus(let id):
            focus[key] = id
            if let id { acknowledge(id) }
        case .putAliases(var aliases, let generation):
            // A line in ~/.zshrc is always on.
            for index in aliases.indices where aliases[index].system { aliases[index].enabled = true }
            let before = Set(workspace.aliases.map(\.id))
            workspace.aliases = aliases.filter { !$0.system }
            if let generation {
                // Only what can be a line goes in the file; the rest (a value over several lines, a row
                // still being typed) is Splashdown's, as is one moved there that could not be written now.
                let lines = ZshrcBlock.writableAliases(aliases), ids = Set(lines.map(\.id))
                let written = putZshrc(aliases: lines, generation: generation)
                workspace.aliases += aliases.filter { $0.system && (!ids.contains($0.id) || !written && before.contains($0.id)) }
                    .map { var e = $0; e.system = false; return e }
            }
            writeVarsFiles()
            nudgeShells()
            changed(save: true)
        case .putEnv(var env, let generation):
            for index in env.indices where env[index].system { env[index].enabled = true }
            let before = Set(workspace.env.map(\.id))
            workspace.env = env.filter { !$0.system }
            if let generation {
                let lines = ZshrcBlock.writableEnv(env), ids = Set(lines.map(\.id))
                let written = putZshrc(env: lines, generation: generation)
                workspace.env += env.filter { $0.system && (!ids.contains($0.id) || !written && before.contains($0.id)) }
                    .map { var e = $0; e.system = false; return e }
            }
            writeVarsFiles()
            nudgeShells()
            changed(save: true)
        case .putTodos(let todos):
            workspace.todos = todos
            changed(save: true)
        case .putSecrets(let secrets):
            putSecrets(secrets)
        case .setSecretValue(let id, let value):
            setSecretValue(id, value)
        case .secretValue(let request, let id):
            client.deliver(.message(ServerMessage.secretValue(request: request, value: loadSecrets()?[id])))
        case .secretEnv(let request, let sessionID):
            let values = workspace.session(sessionID).map { secretEnvironment(for: $0) } ?? [:]
            client.deliver(.message(ServerMessage.secretEnv(request: request, values: values)))
        case .statusLine(let sessionID, let payload):
            statusLine(sessionID, payload)
        case .dismissAction(let id):
            actions.removeAll { $0.id == id }
            changed()
        case .dismissAllActions:
            actions.removeAll { !$0.kind.blocking }
            changed()
        case .hook(let sessionID, let payload):
            hook(sessionID, payload)
        case .notify(let sessionID, let title, let body):
            notify(sessionID, title: title, body: body)
        case .screenText(let request, let sessionID, let lines):
            let count = max(0, min(lines, SessionHost.maxScreenLines))
            client.deliver(.message(ServerMessage.screenText(request: request, lines: live[sessionID]?.engine.screenRows(last: count) ?? [])))
        case .searchOutput(let request, let query, let limit):
            let count = max(0, min(limit, SessionHost.maxSearchHits))
            client.deliver(.message(ServerMessage.searchResults(request: request, hits: searchOutput(query, limit: count))))
        case .shutdown(let killSessions):
            shutdown(killSessions: killSessions)
        case .handoff(let ctlPath):
            // Returns only when the replacement could not be started; this service then carries on.
            let problem = handOff(to: ctlPath)
            client.deliver(.message(ServerMessage.error("Could not hand over to \(ctlPath): \(problem)")))
        case .proof(let answer):
            answeredLate(answer, on: client) // or nothing was asked
        case .ping(let request):
            client.deliver(.message(ServerMessage.pong(request: request)))
        case .workflowDays(let request):
            saveWorkflow()
            do {
                client.deliver(.message(ServerMessage.workflowDays(request: request, days: try workflow.days(), problem: nil)))
            } catch {
                client.deliver(.message(ServerMessage.workflowDays(request: request, days: [], problem: "\(error)")))
            }
        }
    }

    /// Answers a request the client may not make, and notes it in the service's log.
    func refuse(_ what: String, from client: HostClient) {
        let key = ObjectIdentifier(client)
        let role = roles[key] ?? .owner
        let who = peers[key].map { " (pid \($0.pid), \($0.executable ?? "ended"))" } ?? ""
        SessionHost.note("refused: \(role.label)\(who) asked to \(what)")
        client.deliver(.message(ServerMessage.error("Not permitted: \(role.label) cannot \(what)")))
    }

    static func describe(_ message: ClientMessage) -> String {
        switch message {
        case .secretValue, .secretEnv: return "read secrets"
        case .workflowDays: return "read what was counted"
        case .setSecretValue, .putSecrets: return "change secrets"
        case .screenText, .searchOutput, .attach: return "read session output"
        case .putSession: return "create or change a session"
        case .handoff: return "replace the background service"
        case .shutdown: return "stop the background service"
        case .hook, .statusLine, .notify: return "report for another session"
        case .putAliases, .putEnv: return "change aliases or variables"
        default: return "change the workspace"
        }
    }

    func reordered<T: Identifiable>(_ items: [T], by order: [ID]) -> [T] where T.ID == ID {
        guard !order.isEmpty else { return items }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return items.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? (order.count + a.offset)
            let rb = rank[b.element.id] ?? (order.count + b.offset)
            return ra < rb
        }.map(\.element)
    }

    // MARK: Starting and stopping

    func shellPath() -> String {
        if let shellOverride { return shellOverride }
        if !settings.shell.isEmpty, FileManager.default.isExecutableFile(atPath: settings.shell) { return settings.shell }
        return ProcInfo.userShell()
    }

    func environment(for spec: SessionSpec) -> [String: String] {
        var env = baseEnvironment
        let strip = ["GHOSTTY_", "CLAUDE_CODE_", "ITERM_", "KITTY_", "WEZTERM_", "SPLASHDOWN_"]
        for key in env.keys where strip.contains(where: { key.hasPrefix($0) }) { env[key] = nil }
        for key in ["CLAUDECODE", "TMUX", "TMUX_PANE", "STY", "TERM_SESSION_ID", "LC_TERMINAL", "LC_TERMINAL_VERSION",
                    "TERMINFO", "__CFBundleIdentifier", "XPC_SERVICE_NAME", "OLDPWD", "PWD", "SHLVL"] { env[key] = nil }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Splashdown"
        env["TERM_PROGRAM_VERSION"] = SplashdownVersion.current
        if env["LANG"] == nil && env["LC_ALL"] == nil { env["LANG"] = "en_US.UTF-8" }
        if env["HOME"] == nil { env["HOME"] = NSHomeDirectory() }
        env["SHELL"] = shellPath()
        env["SPLASHDOWN_SESSION_ID"] = spec.id
        env["SPLASHDOWN_SOCKET"] = paths.socket
        env["SPLASHDOWN_HOME"] = paths.home.path
        env["SPLASHDOWN_CTL"] = ctlPath
        let contextName = workspace.context(spec.contextID)?.name ?? ""
        env["SPLASHDOWN_CONTEXT"] = contextName
        env["SPLASHDOWN_REALM"] = contextName // the name from before contexts were renamed; scripts may use it
        env["SPLASHDOWN_CLAUDE_SETTINGS"] = paths.claudeSettingsFile.path
        // The ~/.zshrc block's variables first (a shell reads them again from the file), Splashdown's after.
        for (key, value) in AliasEnvFile.envDictionary(zshrc.env + workspace.env, contextID: spec.contextID) { env[key] = value }
        for (key, value) in secretEnvironment(for: spec) { env[key] = value }
        // What the agent's own definition sets (Settings > Agents) comes last.
        if spec.kind == .agent, let definition = catalog.definition(spec.agent ?? catalog.detect(commandLine: spec.command ?? "")) {
            for (key, value) in definition.env where NameValidation.envProblem(key) == nil { env[key] = value }
        }
        return env
    }

    /// The command line to run for a session; nil means an interactive login shell.
    func commandLine(for spec: SessionSpec, resume: Bool) -> String? {
        guard spec.kind == .agent, let agent = spec.agent ?? catalog.detect(commandLine: spec.command ?? "") else {
            let trimmed = spec.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let custom = spec.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        func remember(_ id: String) {
            if let index = workspace.sessions.firstIndex(where: { $0.id == spec.id }) { workspace.sessions[index].agentSessionID = id }
        }
        if agent == .claude {
            let base = custom.isEmpty ? "claude" : custom
            var parts = [base, "--settings", ShellQuote.quote(paths.claudeSettingsFile.path)]
            if let id = spec.agentSessionID, resume, claudeTranscriptExists(id) {
                parts += ["--resume", id]
            } else {
                let id = UUID().uuidString.lowercased()
                remember(id)
                parts += ["--session-id", id]
            }
            return parts.joined(separator: " ")
        }
        if !custom.isEmpty { return custom }
        guard let definition = catalog.definition(agent) else { return agent.rawValue }
        if agent == .gemini {
            // Gemini CLI takes the conversation id Splashdown chooses, as Claude Code does. It is only
            // resumed when Gemini has a file for it: `--resume` with an id it does not know ends the run.
            if let id = spec.agentSessionID, resume, geminiSessionExists(id) { return definition.resumeCommand(sessionID: id) }
            let id = UUID().uuidString.lowercased()
            remember(id)
            return definition.launchCommand(sessionID: id)
        }
        if agent == .codex {
            // A conversation Codex no longer has (deleted, or never written) starts anew.
            if let id = spec.agentSessionID, resume, CodexSessions.exists(home: CodexSessions.home(environment: baseEnvironment), id: id) {
                return definition.resumeCommand(sessionID: id)
            }
            if spec.agentSessionID != nil {
                if let index = workspace.sessions.firstIndex(where: { $0.id == spec.id }) { workspace.sessions[index].agentSessionID = nil }
            }
            return definition.launchCommand(sessionID: nil)
        }
        // Without a known conversation there is nothing to resume: "the latest one" may belong to
        // another session in the same folder.
        guard resume, let id = spec.agentSessionID, !id.isEmpty else {
            return resume && definition.resume.isEmpty == false && !definition.resume.contains("{id}") ? definition.resume : definition.launchCommand(sessionID: nil)
        }
        return definition.resumeCommand(sessionID: id, shell: ShellKind(path: shellPath()), shellPath: shellPath())
    }

    /// Whether Gemini CLI has a saved conversation with this id (`~/.gemini/tmp/<project>/chats/session-<time>-<first 8 of the id>…`).
    func geminiSessionExists(_ id: String) -> Bool {
        guard id.count >= 8, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return false }
        let root = (baseEnvironment["GEMINI_CLI_HOME"] ?? baseEnvironment["HOME"] ?? NSHomeDirectory()) + "/.gemini/tmp"
        let short = String(id.prefix(8))
        for project in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            for file in (try? FileManager.default.contentsOfDirectory(atPath: "\(root)/\(project)/chats")) ?? [] where file.contains(short) { return true }
        }
        return false
    }

    /// Codex does not say which conversation it holds; its session file does (see `CodexSessions`).
    /// Codex writes that file when the first prompt of a conversation is sent, so the file looked for
    /// is the one that appears in the session's folder right after this session first went to work.
    /// Two Codex sessions in one folder whose first prompts are sent within seconds may be mixed up.
    func followCodex(_ session: LiveSession) {
        let id = session.id
        guard session.tracker.agent == .codex, runtimes[id]?.agentSessionID == nil, session.tracker.agentSessionID == nil else { return }
        if session.agentSince == nil {
            // A turn shorter than the time between two looks is only seen once it has finished.
            if session.tracker.state == .working { session.agentSince = runtimes[id]?.since ?? Date() }
            if session.tracker.state == .done || session.tracker.state == .waiting { session.agentSince = (runtimes[id]?.since ?? Date()).addingTimeInterval(-5) }
        }
        guard let asked = session.agentSince, Date().timeIntervalSince(asked) < 300, let cwd = runtimes[id]?.cwd else { return }
        let claimed = Set(runtimes.values.compactMap(\.agentSessionID) + workspace.sessions.compactMap(\.agentSessionID))
        guard let found = CodexSessions.conversation(home: CodexSessions.home(environment: baseEnvironment), cwd: cwd,
                                                     since: asked, until: asked.addingTimeInterval(60), claimed: claimed) else { return }
        session.tracker.adopt(conversation: found)
        noteConversation(session)
    }

    /// Saves the conversation id the tracker knows with the session, so a restart can resume it.
    func noteConversation(_ session: LiveSession) {
        // A session about to start over is done with the conversation it held; it must not be noted again for resuming.
        guard !freshStarts.contains(session.id), let agentID = session.tracker.agentSessionID,
              let index = workspace.sessions.firstIndex(where: { $0.id == session.id }),
              workspace.sessions[index].agentSessionID != agentID,
              workspace.sessions[index].kind == .agent else { return }
        workspace.sessions[index].agentSessionID = agentID
        changed(save: true)
    }

    func claudeTranscriptExists(_ id: String) -> Bool { claudeTranscript(id) != nil }

    /// Where Claude Code keeps its own files.
    var claudeHome: String {
        SkillCatalog.claudeHome(environment: baseEnvironment).path
    }

    /// The transcript of a Claude Code conversation, when it has one yet.
    func claudeTranscript(_ id: String) -> String? {
        let root = claudeHome + "/projects"
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              let projects = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
        return projects.lazy.map { "\(root)/\($0)/\(id).jsonl" }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whether a conversation belongs to a Claude other than the one in front in the session's terminal.
    /// Claude Code keeps a file per process naming the conversation it holds. Only a positive finding
    /// counts: the Claude in front is known and holds another conversation, and this one is some other
    /// process's. Anything less (no record, a record not yet rewritten after /clear) is not foreign.
    func isForeign(_ conversation: String?, in session: LiveSession) -> Bool {
        guard let conversation, !conversation.isEmpty, conversation != session.liveConversation else { return false }
        if session.foreignConversations.contains(conversation) { return true }
        // Asked now: what the last periodic look saw may be the shell that started this Claude.
        let current = session.master >= 0 ? splashdown_pty_foreground_pgrp(session.master) : 0
        let front = current > 0 ? current : session.foregroundPID
        guard front > 0 else { return false }
        func record(_ name: String) -> (pid: pid_t, conversation: String)? {
            guard let data = FileManager.default.contents(atPath: "\(claudeHome)/sessions/\(name)"),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (object["pid"] as? NSNumber)?.int32Value, let held = object["sessionId"] as? String else { return nil }
            return (pid, held)
        }
        guard let own = record("\(front).json"), own.pid == front, own.conversation != conversation else { return false }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "\(claudeHome)/sessions")) ?? []
        for name in names where name.hasSuffix(".json") && name != "\(front).json" {
            if let other = record(name), other.conversation == conversation, other.pid != front {
                session.foreignConversations.insert(conversation)
                return true
            }
        }
        return false
    }

    /// A Claude Code that reports nothing here (started past the shell integration: by its full path,
    /// from a script, as `command claude`) still notes which conversation it holds, in a file named
    /// after its process. Its transcript is followed from that: token use, and the name /rename gives.
    func followUnreportedClaude(_ session: LiveSession, pid: pid_t) {
        guard session.tracker.agent == .claude, !session.tracker.hasStructuredSignal,
              let data = FileManager.default.contents(atPath: "\(claudeHome)/sessions/\(pid).json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["pid"] as? NSNumber)?.int32Value == pid,
              let conversation = object["sessionId"] as? String,
              let path = claudeTranscript(conversation), session.liveTranscript != path else { return }
        follow(path, in: session, conversation: conversation)
        session.usageDirty = true
    }

    func startSession(_ id: ID, restored: Bool) {
        // An agent defined in Settings a moment ago is in the file, perhaps not read yet.
        reloadSettingsIfChanged()
        guard let spec = workspace.session(id) else { return }
        if let existing = live[id], existing.isRunning { return }
        let previous = live[id]
        previous?.restartWork?.cancel()
        // A size a window has just announced is newer than the one saved before a restart.
        let saved = pendingSize[id] ?? runtimeState.size?[id]
        pendingSize[id] = nil
        let initial = (saved?.count == 2 && saved![0] >= 2 && saved![1] >= 1) ? (cols: saved![0], rows: saved![1]) : lastSize
        let session = previous ?? LiveSession(id: id, cols: initial.cols, rows: initial.rows,
                                              scrollback: settings.scrollbackLines, declaredAgent: spec.kind == .agent ? (spec.agent ?? catalog.detect(commandLine: spec.command ?? "")) : nil, catalog: catalog)
        live[id] = session
        session.userStopped = false
        runtimeState.stopped.remove(id)

        // Scrollback from before: prime the engine, reset stray modes and mark the boundary.
        let logURL = paths.log(for: id)
        if session.log == nil {
            SessionHost.createLogIfMissing(logURL)
            setAsideUnreadableLog(id)
            if restored || previous == nil, let old = try? Data(contentsOf: logURL), !old.isEmpty {
                let kept = ReplaySanitizer.truncate(old, keep: logKeep)
                if kept.count != old.count { SessionHost.writeLog(kept, to: logURL) }
                replay(kept, in: session)
            }
            session.log = try? FileHandle(forUpdating: logURL)
            session.logSize = Int((try? session.log?.seekToEnd()) ?? 0)
        }
        if session.logSize > 0 {
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
            let label = restored ? "restored \(stamp)" : "restarted \(stamp)"
            // Leaving the alternate screen when it is not active would move the cursor over old output.
            let leaveAlt = session.engine.terminal.inputStateSnapshot().isAlternateBuffer ? "\u{1b}[?1049l" : ""
            let reset = "\(leaveAlt)\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?1004l\u{1b}[?2004l\u{1b}[?1l\u{1b}[<u\u{1b}[?25h\u{1b}[0m"
            let divider = "\(reset)\r\n\u{1b}[2m──────── \(label) ────────\u{1b}[0m\r\n"
            record(session, Array(divider.utf8), parse: true)
        }

        // Starting over: a new conversation, whatever this session held before.
        let fresh = freshStarts.remove(id) != nil
        var launched = spec
        if fresh {
            launched.agentSessionID = nil
            if let index = workspace.sessions.firstIndex(where: { $0.id == id }) { workspace.sessions[index].agentSessionID = nil }
        }
        let resume = !fresh && (restored || (runtimes[id]?.restartCount ?? 0) > 0 || spec.agentSessionID != nil)
        let command = commandLine(for: launched, resume: resume)
        let env = environment(for: spec)
        let launch = ShellIntegration.launch(shell: shellPath(), command: command, integrationDir: paths.integrationDir.path,
                                             varsFile: paths.varsFile(context: spec.contextID).path, baseEnvironment: env)
        var cwd = runtimeState.cwd[id] ?? spec.cwd ?? workspace.context(spec.contextID)?.rootDirectory ?? env["HOME"] ?? "/"
        if restored == false, let specCwd = spec.cwd, spec.kind != .shell { cwd = specCwd }
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir) || !isDir.boolValue {
            let fallback = env["HOME"] ?? "/"
            record(session, Array("\u{1b}[33mFolder \(cwd) no longer exists; starting in \(fallback).\u{1b}[0m\r\n".utf8), parse: true)
            cwd = fallback
        }

        var master: Int32 = -1
        var spawnError: Int32 = 0
        let argv = [launch.executable] + launch.arguments
        let pid = SessionHost.spawn(path: launch.executable, argv: argv, env: launch.environment, cwd: cwd,
                                    cols: session.cols, rows: session.rows, master: &master, error: &spawnError)
        var runtime = runtimes[id] ?? SessionRuntime(id: id)
        runtime.restored = restored
        runtime.cols = session.cols
        runtime.rows = session.rows
        runtime.cwd = cwd
        runtime.gitBranch = Git.currentBranch(at: cwd)
        runtime.exitCode = nil
        runtime.cpu = nil
        runtime.lastActivity = Date()
        guard pid > 0 else {
            let reason = String(cString: strerror(spawnError))
            record(session, Array("\u{1b}[31mCould not start \(launch.executable): \(reason)\u{1b}[0m\r\n".utf8), parse: true)
            runtime.runState = .exited
            runtime.exitCode = 127
            runtimes[id] = runtime
            changed()
            return
        }
        session.master = master
        session.pid = pid
        session.startedAt = Date()
        // A fresh start settles whatever the previous run was waiting on or failed with.
        actions.removeAll { $0.sessionID == id && $0.kind.blocking }
        session.sawOSC7 = false
        session.tracker = AgentTracker(declaredAgent: session.tracker.declaredAgent, catalog: catalog)
        session.agentSince = nil
        runtime.pid = pid
        runtime.runState = .running
        runtime.detectedAgent = session.tracker.agent
        runtime.agentState = session.tracker.state
        runtime.agentMessage = ""
        runtime.agentMode = nil
        // The run before this one had its own conversation.
        session.forgetLiveTranscript()
        runtime.transcriptPath = nil
        runtime.awaitingInput = nil
        runtime.commandRunning = command != nil
        runtime.since = command != nil || session.tracker.state != .none ? Date() : nil
        runtime.stateChangedAt = Date()
        runtime.lastCommand = command.map { TextUtil.oneLine($0, limit: 200) } ?? ""
        runtimes[id] = runtime

        watch(session, master: master, pid: pid)
        changed(save: true)
    }

    /// Follows a session's terminal output and its process.
    func watch(_ session: LiveSession, master: Int32, pid: pid_t) {
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        let read = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        read.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            self.drain(session)
        }
        read.setCancelHandler { close(master) }
        read.resume()
        session.readSource = read

        let proc = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        proc.setEventHandler { [weak self, weak session] in
            guard let self, let session else { return }
            self.exited(session, pid: pid)
        }
        proc.resume()
        session.procSource = proc
    }

    /// Starts a program on a new terminal. `error` is errno right after the attempt, read before anything can change it.
    static func spawn(path: String, argv: [String], env: [String: String], cwd: String, cols: Int, rows: Int,
                      master: inout Int32, error: inout Int32) -> pid_t {
        var cArgv: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
        cArgv.append(nil)
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        cEnv.append(nil)
        defer {
            for p in cArgv { free(p) }
            for p in cEnv { free(p) }
        }
        let pid = splashdown_spawn_pty(path, cArgv, cEnv, cwd, UInt16(clamping: cols), UInt16(clamping: rows), &master)
        error = errno
        return pid
    }

    /// Scrollback logs are readable by this user only.
    /// Scrollback, prompts and state are this user's alone: folders 0700, files 0600, including any
    /// written by an older version with looser modes. Only the owner's bits are kept.
    static func makePrivate(_ paths: SplashdownPaths) {
        let fm = FileManager.default
        for dir in [paths.home, paths.logsDir, paths.integrationDir, paths.varsDir] {
            chmod(dir.path, 0o700)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let path = dir.appendingPathComponent(name).path
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 != 0 else { continue }
                chmod(path, info.st_mode & 0o700)
            }
        }
    }

    /// Feeds old output to the session's terminal. The session is named in a file meanwhile: should its
    /// output ever bring the service down, the next start knows whose it was instead of ending the same way.
    func replay(_ old: Data, in session: LiveSession) {
        try? Data(session.id.utf8).write(to: paths.replayingFile)
        _ = session.engine.feed(ReplaySanitizer.sanitize([UInt8](old)))
        try? FileManager.default.removeItem(at: paths.replayingFile)
    }

    /// Moves a session's output out of the way when the last service ended while reading it. It is kept, as "….log.unread".
    func setAsideUnreadableLog(_ id: ID) {
        guard let named = PlainFile.text(paths.replayingFile.path), named == id else { return }
        let log = paths.log(for: id), aside = log.appendingPathExtension("unread")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: log, to: aside)
        try? FileManager.default.removeItem(at: paths.replayingFile)
        SessionHost.createLogIfMissing(log)
    }

    static func createLogIfMissing(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
    }

    static func writeLog(_ data: Data, to url: URL) {
        try? data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    func stopSession(_ id: ID) {
        guard let session = live[id] else { return }
        session.userStopped = true
        session.restartWork?.cancel()
        runtimeState.stopped.insert(id)
        if session.isRunning {
            terminate(session)
        } else {
            runtimes[id]?.runState = .stopped
            changed(save: true)
        }
    }

    func terminate(_ session: LiveSession) {
        let pid = session.pid
        guard pid > 0 else { return }
        kill(-pid, SIGHUP)
        kill(pid, SIGHUP)
        queue.asyncAfter(deadline: .now() + killGrace) { [weak session] in
            guard let session, session.pid == pid else { return }
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
        }
    }

    /// For a session that is being forgotten: end the process and collect it, so no zombie is left behind.
    func terminateAndReap(_ session: LiveSession) {
        let pid = session.pid
        guard pid > 0 else { return }
        session.procSource?.cancel()
        session.procSource = nil
        session.pid = 0
        kill(-pid, SIGHUP)
        kill(pid, SIGHUP)
        var reaped = false
        let reaper = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        reaper.setEventHandler {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                reaped = true
                reaper.cancel()
            }
        }
        reaper.resume()
        queue.asyncAfter(deadline: .now() + killGrace) { [weak self] in
            guard !reaped else { return }
            reaper.cancel()
            var status: Int32 = 0
            // Already ended (perhaps before the reaper started watching): collect it, and signal nothing.
            if waitpid(pid, &status, WNOHANG) == pid { return }
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
            if waitpid(pid, &status, WNOHANG) != pid { self?.pidsToReap.insert(pid) }
        }
    }

    /// Collects children that ended after they were given up on. Skips the pid of a running
    /// session, should the number have been reused for it, so its exit status is not taken.
    func reapStragglers() {
        guard !pidsToReap.isEmpty else { return }
        let running = Set(live.values.map(\.pid))
        for pid in pidsToReap where !running.contains(pid) {
            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result < 0 && errno == ECHILD) { pidsToReap.remove(pid) }
        }
    }

    func restartSession(_ id: ID) {
        guard workspace.session(id) != nil else { return }
        if let session = live[id], session.isRunning {
            session.userStopped = true
            session.restartWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.runtimes[id]?.restartCount += 1
                self?.startSession(id, restored: false)
            }
            session.restartWork = work
            terminate(session)
            // exited() runs the work item once the old process is gone.
        } else {
            runtimes[id]?.restartCount += 1
            startSession(id, restored: false)
        }
    }

    func removeSession(_ id: ID) {
        deletedIDs.insert(id)
        workflow.end(id, identity: workflowIdentity)
        if let session = live[id] {
            session.userStopped = true
            session.restartWork?.cancel()
            session.restartWork = nil
            if session.isRunning { terminateAndReap(session) }
            session.readSource?.cancel()
            session.readSource = nil
            try? session.log?.close()
            session.log = nil
        }
        live[id] = nil
        runtimes[id] = nil
        actions.removeAll { $0.sessionID == id }
        workspace.sessions.removeAll { $0.id == id }
        workspace.normalize()
        try? FileManager.default.removeItem(at: paths.log(for: id))
    }

    func exited(_ session: LiveSession, pid: pid_t, attempt: Int = 0) {
        // Someone else (removeSession) took over this process in the meantime.
        if attempt > 0 && session.pid != pid { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        // The exit notification can arrive a hair before the status can be collected.
        // Look again shortly (up to about 100 ms), without holding up the queue meanwhile.
        if result == 0 && attempt < 50 {
            queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self, weak session] in
                guard let self, let session else { return }
                self.exited(session, pid: pid, attempt: attempt + 1)
            }
            return
        }
        let code = result == pid ? Int(splashdown_decode_wait_status(status)) : -1
        if result == 0 { pidsToReap.insert(pid) }
        guard session.pid == pid else { return }
        drain(session) // whatever is still buffered
        session.procSource?.cancel()
        session.procSource = nil
        session.readSource?.cancel()
        session.readSource = nil
        session.writeSource?.cancel()
        session.writeSource = nil
        session.pendingWrite.removeAll()
        session.master = -1
        session.pid = 0
        apply(session.engine.processExited(), to: session)
        session.tracker.processExited()
        session.forgetLiveTranscript()
        workflow.end(session.id, identity: workflowIdentity)

        let id = session.id
        guard let spec = workspace.session(id), live[id] === session else { return }
        let ranFor = Date().timeIntervalSince(session.startedAt)
        if let work = session.restartWork, !work.isCancelled {
            session.restartWork = nil
            work.perform()
            return
        }
        // A shell the user exited closes like a tab does. One that dies at once with an error stays, so the error can be read.
        let typedSomething = !(runtimes[id]?.lastCommand.isEmpty ?? true)
        if spec.kind == .shell && spec.command == nil && !session.userStopped && (code == 0 || ranFor > 1.5 || typedSomething) {
            removeSession(id)
            changed(save: true)
            return
        }
        let lastOutput = session.engine.screenRows(last: 1000).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("────────") }
            .suffix(3).joined(separator: "\n")
        let note = session.userStopped ? "Stopped" : "Process exited with code \(code)"
        let hint = session.userStopped ? "" : " — press Return to restart"
        record(session, Array("\r\n\u{1b}[2m[\(note)\(hint)]\u{1b}[0m\r\n".utf8), parse: true)
        var runtime = runtimes[id] ?? SessionRuntime(id: id)
        runtime.runState = session.userStopped ? .stopped : .exited
        runtime.exitCode = code
        runtime.cpu = nil
        runtime.pid = 0
        runtime.commandRunning = false
        runtime.agentState = .none
        runtime.agentMessage = ""
        runtime.agentSessionID = nil
        runtime.transcriptPath = nil
        runtime.agentMode = nil
        runtime.awaitingInput = nil
        runtime.since = nil
        runtime.stateChangedAt = Date()
        runtime.portOpen = spec.port == nil ? nil : false
        runtime.foregroundProcess = ""
        runtimes[id] = runtime
        actions.removeAll { $0.sessionID == id && $0.kind.blocking }

        if !session.userStopped {
            if spec.autoRestart {
                let attempt = ranFor > 30 ? 0 : min(5, runtime.restartCount)
                let delay = min(30.0, pow(2.0, Double(attempt)))
                record(session, Array("\u{1b}[2m[Restarting in \(Int(delay))s]\u{1b}[0m\r\n".utf8), parse: true)
                let work = DispatchWorkItem { [weak self] in
                    self?.runtimes[id]?.restartCount += 1
                    self?.startSession(id, restored: false)
                }
                session.restartWork = work
                queue.asyncAfter(deadline: .now() + delay, execute: work)
            }
            if (spec.kind == .service || spec.kind == .portForward) && code != 0 {
                addAction(ActionItem(sessionID: id, kind: .failed, title: "\(spec.name) stopped (exit \(code))",
                                     detail: lastOutput,
                                     options: [ActionOption(label: "Restart", keys: "\r")]))
                emit(.serviceFailed, session: id, title: "\(spec.name) stopped", body: "Exit code \(code)")
            }
        }
        changed(save: true)
    }

    // MARK: Output

    func drain(_ session: LiveSession) {
        guard session.master >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var total = 0
        while total < 1_048_576 {
            let n = read(session.master, &buffer, buffer.count)
            if n <= 0 { break }
            total += n
            output(session, Array(buffer[0..<n]))
            if n < buffer.count { break }
        }
    }

    func output(_ session: LiveSession, _ bytes: [UInt8]) {
        record(session, bytes, parse: true)
        for event in session.scanner.feed(bytes) { osc(event, session) }
        runtimes[session.id]?.lastActivity = Date()
    }

    /// Appends to the scrollback log, updates the engine and forwards to attached windows.
    func record(_ session: LiveSession, _ bytes: [UInt8], parse: Bool) {
        if let log = session.log {
            try? log.write(contentsOf: Data(bytes))
            session.logSize += bytes.count
            if session.logSize > logCap { compactLog(session) }
        }
        if parse { apply(session.engine.feed(bytes), to: session) }
        if !session.subscribers.isEmpty {
            let frame = Frame.output(session: session.id, data: Data(bytes))
            for (_, client) in session.subscribers { client.deliver(frame) }
        }
    }

    func compactLog(_ session: LiveSession) {
        let url = paths.log(for: session.id)
        try? session.log?.synchronize()
        guard let data = try? Data(contentsOf: url) else { return }
        var kept = Data(session.engine.modePreamble())
        kept.append(ReplaySanitizer.truncate(data, keep: logKeep))
        try? session.log?.close()
        SessionHost.writeLog(kept, to: url)
        session.log = try? FileHandle(forUpdating: url)
        session.logSize = Int((try? session.log?.seekToEnd()) ?? 0)
    }

    func savedLog(_ id: ID) -> Data {
        guard SessionHost.isSafeID(id), let data = try? Data(contentsOf: paths.log(for: id)) else { return Data() }
        return Data(ReplaySanitizer.sanitize([UInt8](data)))
    }

    func apply(_ events: [TermEngine.Event], to session: LiveSession) {
        let id = session.id
        for event in events {
            switch event {
            case .reply(let bytes):
                // With a window attached the window's terminal answers; otherwise we do.
                if session.subscribers.isEmpty { write(session, Data(bytes)) }
            case .title(let title):
                let clean = TextUtil.sanitizeDisplay(title)
                if runtimes[id]?.title != clean {
                    runtimes[id]?.title = clean
                    session.tracker.title(clean)
                    syncAgent(session)
                    changed()
                }
            case .cwd(let value):
                let shell = splashdown_pty_foreground_pgrp(session.master)
                let real = shell > 0 ? ProcInfo.workingDirectory(shell) : nil
                // A program that has just ended has no folder, and its last words prove nothing.
                guard let value, real != nil || shell > 0 && kill(shell, 0) != 0 && errno == EPERM,
                      let path = SessionHost.folder(reported: value, real: real) else { continue }
                // Only a report that was right shows that the shell sends them, so that the folder need not be looked up.
                if let real, let found = GitGuard.real(real), found == GitGuard.real(SessionHost.reportedPath(value)?.path ?? "") { session.sawOSC7 = true }
                setCwd(id, path)
            case .bell:
                if !isFocused(id) {
                    runtimes[id]?.unread = true
                    changed()
                }
                emit(.bell, session: id, title: workspace.session(id)?.name ?? "", body: "")
            case .notify(let title, let body):
                notify(id, title: title, body: body)
            case .programStatus(let records):
                // An agent may keep a record of its own and one per conversation (OpenCode): one that
                // waits for the user counts before one that works, and that before the latest.
                let root = records.last { $0.state == .blocked } ?? records.last { $0.state == .working } ?? records.last
                session.tracker.programStatus(state: root?.state.rawValue, kind: root?.kind?.rawValue,
                                              app: root?.effectiveApp, title: root?.title, message: root?.message,
                                              id: records.last { !$0.id.isEmpty }?.id)
                noteConversation(session)
                syncAgent(session)
            case .progress(let value):
                if runtimes[id]?.progress != value {
                    runtimes[id]?.progress = value
                    changed()
                }
            }
        }
    }

    /// The folder of a session whose terminal reported one (OSC 7), where `real` is the folder of the program
    /// in the foreground. Anything can print a report, also a computer reached over ssh, so it only decides
    /// how the real folder is written (through which links). Nor does the Mac's own name count, which
    /// changes with the network while a shell goes on using the one it started with.
    static func folder(reported value: String, real: String?) -> String? {
        let report = reportedPath(value), path = report?.path
        if let real {
            guard let path, let there = realpath(path, nil), let here = realpath(real, nil) else { return real }
            defer { free(there); free(here) }
            return strcmp(there, here) == 0 ? path : real
        }
        // The program's folder cannot be read (another user's, as after sudo): the name is all there is.
        return report.map { !$0.host.isEmpty && TerminalLinks.isThisMac($0.host) } == true ? path : nil
    }

    /// The path in an OSC 7 report, and the name of the computer when it has one.
    static func reportedPath(_ value: String) -> (host: String, path: String)? {
        if value.hasPrefix("/") { return ("", value) }
        guard value.hasPrefix("file://") else { return nil }
        let rest = value.dropFirst(7)
        guard let slash = rest.firstIndex(of: "/"), let path = String(rest[slash...]).removingPercentEncoding else { return nil }
        return (String(rest[..<slash]), path)
    }

    func setCwd(_ id: ID, _ path: String) {
        guard runtimes[id]?.cwd != path else { return }
        runtimes[id]?.cwd = path
        let dir = gitDir(id) ?? path
        runtimes[id]?.gitBranch = Git.currentBranch(at: dir)
        changed(save: true)
        refreshAheadBehind(force: true)
    }

    func osc(_ event: OSCScanner.Event, _ session: LiveSession) {
        let id = session.id
        switch event.code {
        case ShellIntegration.commandOSC:
            guard let data = Data(base64Encoded: event.payload) else { return }
            let command = TextUtil.oneLine(TextUtil.sanitizeDisplay(String(decoding: data, as: UTF8.self)), limit: 400)
            runtimes[id]?.lastCommand = command
            runtimes[id]?.commandRunning = true
            session.commandStartedAt = Date()
            runtimes[id]?.since = session.commandStartedAt
            runtimes[id]?.stateChangedAt = Date()
            session.tracker.commandStarted(command)
            syncAgent(session)
            changed()
        case 133:
            let parts = event.payload.split(separator: ";").map(String.init)
            guard let kind = parts.first else { return }
            if kind == "C" {
                if session.commandStartedAt == nil { session.commandStartedAt = Date() }
                if runtimes[id]?.commandRunning != true { runtimes[id]?.stateChangedAt = Date() }
                runtimes[id]?.commandRunning = true
                if runtimes[id]?.agentState == AgentState.none { runtimes[id]?.since = session.commandStartedAt }
                changed()
            } else if kind == "D" {
                let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
                let started = session.commandStartedAt
                session.commandStartedAt = nil
                runtimes[id]?.commandRunning = false
                runtimes[id]?.awaitingInput = nil
                runtimes[id]?.stateChangedAt = Date()
                if runtimes[id]?.agentState == AgentState.none { runtimes[id]?.since = nil }
                runtimes[id]?.exitCode = code
                if let started { commandFinished(session, code: code, duration: Date().timeIntervalSince(started)) }
                changed()
            } else if kind == "A" {
                if runtimes[id]?.commandRunning == true {
                    runtimes[id]?.commandRunning = false
                    changed()
                }
            }
        case 9, 99, 777:
            // OSC 777 is already reported by the engine.
            if event.code != 777, let note = OSCScanner.notification(event) { notify(id, title: note.title, body: note.body) }
        default:
            break
        }
    }

    func commandFinished(_ session: LiveSession, code: Int, duration: TimeInterval) {
        let id = session.id
        guard settings.notifyOnCommandFinish != .never, duration >= Double(settings.notifyAfterSeconds) else { return }
        if settings.notifyOnCommandFinish == .unfocused && isFocused(id) { return }
        let command = runtimes[id]?.lastCommand ?? "Command"
        let title = code == 0 ? "Finished: \(command)" : "Failed (exit \(code)): \(command)"
        let seconds = Int(duration)
        let took = seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
        addAction(ActionItem(sessionID: id, kind: .commandFinished, title: TextUtil.oneLine(title, limit: 160), detail: "Took \(took)"))
        runtimes[id]?.unread = true
        emit(.commandFinished, session: id, title: workspace.session(id)?.name ?? "", body: "\(title) · \(took)")
    }

    func notify(_ sessionID: ID?, title: String, body: String) {
        let cleanTitle = TextUtil.oneLine(TextUtil.sanitizeDisplay(title), limit: 120)
        let cleanBody = TextUtil.oneLine(TextUtil.sanitizeDisplay(body), limit: 300)
        guard !(cleanTitle.isEmpty && cleanBody.isEmpty) else { return }
        if let id = sessionID, workspace.session(id) != nil {
            // Agents with structured status already produce precise items.
            if live[id]?.tracker.hasStructuredSignal != true && !isFocused(id) {
                addAction(ActionItem(sessionID: id, kind: .notification, title: cleanTitle.isEmpty ? cleanBody : cleanTitle,
                                     detail: cleanTitle.isEmpty ? "" : cleanBody))
                runtimes[id]?.unread = true
            }
        } else {
            // Sent from outside any session (a script, a CI hook): listed without a session.
            actions.removeAll { $0.sessionID.isEmpty && $0.title == (cleanTitle.isEmpty ? cleanBody : cleanTitle) }
            actions.append(ActionItem(sessionID: "", kind: .notification, title: cleanTitle.isEmpty ? cleanBody : cleanTitle,
                                      detail: cleanTitle.isEmpty ? "" : cleanBody))
            if actions.count > 300 { actions.removeFirst(actions.count - 300) }
        }
        emit(.notification, session: sessionID, title: cleanTitle, body: cleanBody)
        changed()
    }

    // MARK: Input

    func input(_ id: ID, _ data: Data) {
        guard let session = live[id] else {
            if workspace.session(id) != nil, data.contains(0x0d) || data.contains(0x0a) { startSession(id, restored: false) }
            return
        }
        guard session.isRunning else {
            if data.contains(0x0d) || data.contains(0x0a) { restartSession(id) }
            return
        }
        write(session, data)
    }

    func write(_ session: LiveSession, _ data: Data) {
        guard session.master >= 0, !data.isEmpty else { return }
        guard session.pendingWrite.count + data.count <= SessionHost.maxPendingWrite else {
            SessionHost.note("session \(session.id) is not reading its input; dropped \(data.count) bytes")
            return
        }
        session.pendingWrite.append(data)
        flush(session)
    }

    func flush(_ session: LiveSession) {
        while !session.pendingWrite.isEmpty, session.master >= 0 {
            let n = session.pendingWrite.withUnsafeBytes { Darwin.write(session.master, $0.baseAddress, min($0.count, 16_384)) }
            if n > 0 {
                session.pendingWrite.removeFirst(n)
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                if session.writeSource == nil {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: session.master, queue: queue)
                    source.setEventHandler { [weak self, weak session] in
                        guard let self, let session else { return }
                        session.writeSource?.cancel()
                        session.writeSource = nil
                        self.flush(session)
                    }
                    source.resume()
                    session.writeSource = source
                }
                return
            } else {
                session.pendingWrite.removeAll()
                return
            }
        }
    }

    func resize(_ id: ID, cols: Int, rows: Int) {
        guard cols >= 2, rows >= 1, cols <= 1000, rows <= 1000 else { return }
        lastSize = (cols, rows)
        guard let session = live[id] else {
            // A window announces the size before it creates the session, so the first prompt fits.
            if pendingSize.count < 64 { pendingSize[id] = [cols, rows] }
            return
        }
        guard session.cols != cols || session.rows != rows else { return }
        session.cols = cols
        session.rows = rows
        scheduleSave()
        session.engine.resize(cols: cols, rows: rows)
        if session.master >= 0 { _ = splashdown_pty_resize(session.master, UInt16(cols), UInt16(rows)) }
        runtimes[id]?.cols = cols
        runtimes[id]?.rows = rows
        changed()
    }

    // MARK: Agents and the inbox

    func hook(_ id: ID, _ payload: Data) {
        guard let session = live[id], let event = HookEvent(data: payload) else { return }
        // A Claude that the one here started itself (`claude -p` through its shell tool) reports to the
        // same session. What it uses is counted, but it is not the session's agent: its starting,
        // stopping and ending say nothing about the one the user talks to.
        if isForeign(event.agentSessionID, in: session) {
            if let path = event.transcriptPath, !path.isEmpty, session.transcripts[path] == nil {
                session.transcripts[path] = TranscriptScanner()
                session.usageDirty = true
            }
            return
        }
        let busy = session.tracker.state == .working
        session.tracker.hook(event)
        workflow.hook(id, context: workspace.session(id)?.contextID, event)
        if let path = event.transcriptPath, !path.isEmpty {
            // When Claude Code's own records do not say whose conversation this is (see `isForeign`), a
            // second one is still not the one to show: a start while the first is at work, or a report
            // from a conversation other than the one held.
            let other = event.agentSessionID != nil && session.liveConversation != nil && event.agentSessionID != session.liveConversation
            let nested = event.name == "SessionStart" ? (other && busy && event.source == "startup") : other
            follow(path, in: session, conversation: event.agentSessionID, takesOver: !nested)
        }
        noteGitWork(id, event)
        session.usageDirty = true
        noteConversation(session)
        if let prompt = event.prompt, !prompt.isEmpty, event.name == "UserPromptSubmit" || event.name == "BeforeAgent" {
            // The context's start prompt, typed by Splashdown, is told apart from what the user types.
            let auto = session.typedStartPrompt.map { WorkflowTally.print(of: $0) == WorkflowTally.print(of: prompt) } ?? false
            if auto { session.typedStartPrompt = nil } else if WorkflowTally.isTyped(prompt) { startOverRounds[id] = nil }
            PromptHistory.append(PromptRecord(text: prompt, sessionID: id, agentSessionID: event.agentSessionID,
                                              project: event.cwd, agent: (session.tracker.agent ?? .claude).rawValue, auto: auto ? true : nil),
                                 to: paths.promptsFile)
        }
        if event.name == "SessionStart", (event.source ?? "startup") == "startup" { typeStartPrompt(session) }
        var brief = runtimes[id]?.brief ?? SessionBrief()
        let briefChanged = brief.note(event)
        if briefChanged { runtimes[id]?.brief = brief }
        syncAgent(session)
        if briefChanged { changed(save: true) }
        // After the finish is noted in the inbox, so what starting over says there is not replaced by it.
        if event.name == "Stop" || event.name == "AfterAgent", !event.hasBackgroundWork { startOver(session) }
    }

    /// Copies tracker state into the runtime and keeps the inbox in step.
    func syncAgent(_ session: LiveSession) {
        let id = session.id
        guard var runtime = runtimes[id] else { return }
        let before = runtime.agentState
        if session.tracker.state == .waiting {
            // Read the choices off the screen now, and again shortly: the menu may be drawn just after the status report.
            session.tracker.screen(session.engine.screenRows(last: 30), settle: screenSettle)
            if before != .waiting {
                for delay in [0.12, 0.4] {
                    queue.asyncAfter(deadline: .now() + delay) { [weak self, weak session] in
                        guard let self, let session, session.tracker.state == .waiting else { return }
                        self.syncAgent(session)
                    }
                }
            }
        }
        let tracker = session.tracker
        // The agent is gone: whichever starts next reports its own conversation.
        if tracker.agent == nil { session.forgetLiveTranscript() }
        let name = workspace.session(id)?.name ?? ""
        if tracker.state == .done && isFocused(id) { session.tracker.acknowledge() }
        let state = session.tracker.state
        let stateChanged = before != state
        if runtime.detectedAgent == tracker.agent, !stateChanged, runtime.agentMessage == tracker.message, runtime.agentMode == tracker.mode,
           runtime.agentSessionID == (tracker.agent == nil ? nil : (tracker.agentSessionID ?? workspace.session(id)?.agentSessionID)),
           runtime.transcriptPath == (tracker.agent == .claude ? session.liveTranscript : nil),
           tracker.pending.map({ p in actions.contains { $0.sessionID == id && $0.kind == p.kind && $0.title == p.title && $0.options == p.options && $0.detail == p.detail } }) ?? true {
            return
        }
        runtime.detectedAgent = tracker.agent
        runtime.agentState = state
        runtime.agentMessage = tracker.message
        runtime.agentMode = tracker.agent == nil ? nil : tracker.mode
        // Looking at a finished turn makes it idle; the idle time still counts from when it finished.
        if stateChanged, !(before == .done && state == .idle) {
            runtime.since = state == .none && !runtime.commandRunning ? nil : Date()
            runtime.stateChangedAt = Date()
        }
        if state != .none { runtime.awaitingInput = nil }
        runtime.agentSessionID = tracker.agent == nil ? nil : (tracker.agentSessionID ?? workspace.session(id)?.agentSessionID)
        runtime.transcriptPath = tracker.agent == .claude ? session.liveTranscript : nil
        runtimes[id] = runtime
        // At the change itself, not at the next round: a question answered within a second is still a question.
        if stateChanged { workflow.observe(id, state: state, contextPercent: runtime.usage?.contextPercent) }

        if let pending = tracker.pending, state == .waiting {
            if let index = actions.firstIndex(where: { $0.sessionID == id && $0.kind.blocking && $0.kind != .failed }) {
                actions[index].kind = pending.kind
                actions[index].title = pending.title
                actions[index].detail = pending.detail
                actions[index].options = pending.options
            } else {
                actions.append(ActionItem(sessionID: id, kind: pending.kind, title: pending.title, detail: pending.detail, options: pending.options))
                emit(.agentWaiting, session: id, title: name, body: pending.title)
            }
            actions.removeAll { $0.sessionID == id && $0.kind == .finished }
        } else {
            actions.removeAll { $0.sessionID == id && $0.kind.blocking && $0.kind != .failed }
        }
        if stateChanged {
            if state == .working { actions.removeAll { $0.sessionID == id && $0.kind == .finished } }
            // The agent went on after an error: what stopped it is gone, so the row stops asking for a look.
            if [.working, .waiting, .done].contains(state) { actions.removeAll { $0.sessionID == id && $0.kind == .failed } }
            if state == .done && before != .done {
                actions.removeAll { $0.sessionID == id && $0.kind == .finished }
                actions.append(ActionItem(sessionID: id, kind: .finished, title: "\(tracker.displayName) finished", detail: tracker.message))
                runtimes[id]?.unread = true
                emit(.agentFinished, session: id, title: name, body: tracker.message.isEmpty ? "\(tracker.displayName) finished" : tracker.message)
            }
            if state == .error {
                addAction(ActionItem(sessionID: id, kind: .failed, title: "\(tracker.displayName) hit an error in \(name)", detail: tracker.message))
            }
        }
        changed()
    }

    func addAction(_ item: ActionItem) {
        actions.removeAll { $0.sessionID == item.sessionID && $0.kind == item.kind }
        actions.append(item)
        if actions.count > 300 { actions.removeFirst(actions.count - 300) }
        changed()
    }

    /// The user is looking at the session: clear what only needed a glance.
    func acknowledge(_ id: ID) {
        let before = actions.count
        actions.removeAll { $0.sessionID == id && !$0.kind.blocking }
        var dirty = before != actions.count
        if runtimes[id]?.unread == true {
            runtimes[id]?.unread = false
            dirty = true
        }
        if let session = live[id], session.tracker.state == .done {
            session.tracker.acknowledge()
            runtimes[id]?.agentState = session.tracker.state
            dirty = true
        }
        if dirty { changed() }
    }

    // MARK: Periodic work

    func tick() {
        tickCount += 1
        reapStragglers()
        reloadSettingsIfChanged()
        followPowerSource()
        readZshrc()
        if let current = plan, current.current() != current {
            // A limit window ran out: its numbers no longer mean anything.
            plan = current.current()
            changed(save: true)
        }
        followWeek()
        if tickCount % weekScanTicks == 0 { scanWeek() }
        refreshAheadBehind()
        if tickCount % cpuTicks == 0 { measureCPU() }
        for (_, session) in live {
            // While an agent works its transcript grows without any hook firing.
            // A /rename writes to the transcript without any hook firing either; reading on is cheap.
            if tickCount % 5 == 0, runtimes[session.id]?.agentState != AgentState.none,
               session.currentTranscript != nil || session.tracker.agent == .codex { session.usageDirty = true }
            if session.usageDirty { scanUsage(session) }
        }
        let shellName = (shellPath() as NSString).lastPathComponent
        for (id, session) in live where session.isRunning {
            guard let spec = workspace.session(id) else { continue }
            let fg = splashdown_pty_foreground_pgrp(session.master)
            session.foregroundPID = fg
            if fg > 0 {
                let name = ProcInfo.displayName(fg)
                if runtimes[id]?.foregroundProcess != name {
                    runtimes[id]?.foregroundProcess = name
                    changed()
                }
                let isShell = fg == session.pid && spec.command == nil || name == shellName
                session.tracker.foregroundProcess(name, isShell: isShell)
                if !session.sawOSC7, let cwd = ProcInfo.workingDirectory(fg == session.pid ? session.pid : fg) { setCwd(id, cwd) }
            }
            // Right after a (re)start the screen still shows the previous run, perhaps a question it
            // asked; the new program gets a moment to report itself or redraw before the screen is read.
            if session.tracker.agent != nil, Date().timeIntervalSince(session.startedAt) >= max(0.5, 2 * tickInterval) {
                session.tracker.screen(session.engine.screenRows(last: 30), settle: screenSettle)
            }
            if fg > 0, tickCount % 5 == 0 { followUnreportedClaude(session, pid: fg) }
            if session.tracker.agent == nil { session.agentSince = nil }
            followCodex(session)
            // A conversation id read off the screen (a custom agent's id pattern).
            noteConversation(session)
            syncAgent(session)
            if session.tracker.agent == .claude, session.tracker.state != .waiting { resumeAfterSleep(session) }
            if session.tracker.agent == nil {
                // A program that asked something and has printed nothing since is waiting for the answer.
                let quiet = Date().timeIntervalSince(runtimes[id]?.lastActivity ?? Date()) >= max(0.5, 2 * tickInterval)
                let isShell = fg > 0 && (fg == session.pid && spec.command == nil || runtimes[id]?.foregroundProcess == shellName)
                let asking = fg > 0 && !isShell && quiet && InputPrompt.isQuestion(session.engine.screenRows(last: 1).last ?? "")
                if (runtimes[id]?.awaitingInput ?? false) != asking {
                    runtimes[id]?.awaitingInput = asking ? true : nil
                    if asking { runtimes[id]?.stateChangedAt = Date() }
                    changed()
                }
            }
            // The branch of the session in view is looked up every round, the others' every fifth.
            if isFocused(id) || tickCount % 5 == 0, let dir = gitDir(id) {
                let branch = Git.currentBranch(at: dir)
                if runtimes[id]?.gitBranch != branch {
                    runtimes[id]?.gitBranch = branch
                    changed()
                    refreshAheadBehind(force: true)
                }
            }
            if spec.kind == .service || spec.kind == .portForward {
                if spec.port == nil, runtimes[id]?.detectedPort == nil, session.portScanRevision != session.engine.revision {
                    session.portScanRevision = session.engine.revision
                    if let port = SessionHost.detectPort(session.engine.screenRows(last: 40)) {
                        runtimes[id]?.detectedPort = port
                        changed()
                    }
                }
                // Every round while a server starts up, then every fifth: a server that runs stays up.
                if let port = spec.port ?? runtimes[id]?.detectedPort,
                   Date().timeIntervalSince(session.startedAt) < 30 || tickCount % 5 == 0 { checkPort(id, port) }
            }
        }
        countWorkflow()
    }

    // MARK: Start prompt, and starting over

    /// How long after an agent reports that it has started its prompt is ready to be typed at (shortened in tests).
    public var startPromptDelay: TimeInterval = 1.2
    /// A session that finishes again within this long of having started over has nothing left to do.
    public var startOverPause: TimeInterval = 60

    /// Types the context's start prompt into an agent session whose agent just began a new conversation.
    func typeStartPrompt(_ session: LiveSession) {
        let id = session.id
        guard let spec = workspace.session(id), spec.kind == .agent,
              let prompt = workspace.context(spec.contextID)?.startPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return }
        queue.asyncAfter(deadline: .now() + startPromptDelay) { [weak self, weak session] in
            // Not into a question the agent is asking (whether to trust the folder, say), nor on top of work under way.
            guard let self, let session, session.isRunning, self.live[id] === session,
                  session.tracker.state != .working, session.tracker.state != .waiting else { return }
            session.typedStartPrompt = prompt
            self.workflow.expect(id, prompt)
            // Line breaks inside the prompt would send it in pieces; it goes as one line.
            self.write(session, Data(prompt.replacingOccurrences(of: "\n", with: " ").utf8))
            self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self, weak session] in
                guard let self, let session, session.isRunning else { return }
                self.write(session, Data("\r".utf8))
            }
        }
    }

    /// A session set to start over begins a new conversation when its agent has finished: the old
    /// one ends, a new one starts in the same tab, and the start prompt is typed again.
    func startOver(_ session: LiveSession) {
        let id = session.id
        guard let index = workspace.sessions.firstIndex(where: { $0.id == id }), workspace.sessions[index].startOver == true,
              workspace.sessions[index].kind == .agent,
              !(workspace.context(workspace.sessions[index].contextID)?.startPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let quick = startedOver[id].map { Date().timeIntervalSince($0) < startOverPause } ?? false
        let rounds = startOverRounds[id] ?? 0
        if quick || rounds >= startOverLimit {
            // It came back at once: there is nothing left to do, and going round again would never end.
            // And a job that never runs dry is not left to run for ever with nobody looking.
            workspace.sessions[index].startOver = false
            startedOver[id] = nil
            startOverRounds[id] = nil
            addAction(ActionItem(sessionID: id, kind: .finished, title: quick ? "\(workspace.sessions[index].name) has nothing left to do" : "\(workspace.sessions[index].name) stopped starting over",
                                 detail: quick ? "It finished twice within a minute, so it no longer starts over."
                                     : "It started over \(rounds) times in a row with nobody typing. Switch it on again in Edit Session to carry on."))
            changed(save: true)
            return
        }
        startedOver[id] = Date()
        startOverRounds[id] = rounds + 1
        // The next start is a new conversation: the one held now is not resumed, however it is noted meanwhile.
        freshStarts.insert(id)
        workspace.sessions[index].agentSessionID = nil
        changed(save: true)
        queue.asyncAfter(deadline: .now() + startOverDelay) { [weak self] in
            guard let self else { return }
            guard self.workspace.session(id)?.startOver == true, self.live[id]?.userStopped != true else {
                self.freshStarts.remove(id)
                return
            }
            self.restartSession(id)
        }
    }

    // MARK: Improve my workflow

    /// Who a session is, for its counts.
    func workflowIdentity(_ id: ID) -> WorkflowRecorder.Identity? {
        guard let spec = workspace.session(id) else { return nil }
        let runtime = runtimes[id]
        return WorkflowRecorder.Identity(contextID: spec.contextID, contextName: workspace.context(spec.contextID)?.name, kind: spec.kind.rawValue,
                                         agent: (runtime?.detectedAgent ?? spec.agent)?.rawValue,
                                         conversation: runtime?.agentSessionID ?? spec.agentSessionID,
                                         folder: runtime?.cwd ?? spec.cwd, workFolder: runtime?.agentGitDir)
    }

    /// Gives the time since the last round to the state each session was in, and notes how many agents work side by side.
    func countWorkflow() {
        guard workflow.enabled else { return }
        var inContext: [ID: Int] = [:], inFolder: [String: Int] = [:]
        var working: [(id: ID, context: ID, folder: String?)] = []
        for (id, session) in live {
            let runtime = runtimes[id]
            let state = session.isRunning ? (runtime?.agentState ?? AgentState.none) : AgentState.none
            workflow.observe(id, state: state, contextPercent: runtime?.usage?.contextPercent)
            guard state == .working, let spec = workspace.session(id) else { continue }
            let folder = runtime?.agentGitDir ?? runtime?.cwd
            inContext[spec.contextID, default: 0] += 1
            if let folder { inFolder[folder, default: 0] += 1 }
            working.append((id, spec.contextID, folder))
        }
        for agent in working {
            workflow.together(agent.id, inContext: inContext[agent.context] ?? 1, inFolder: agent.folder.flatMap { inFolder[$0] } ?? 1)
        }
        // The panel shows the progress, so it is written soon after it moves; the counts themselves less often.
        if tickCount % 3 == 0 { workflow.saveProgress(contexts: Set(workspace.contexts.map(\.id))) }
        if tickCount % workflowSaveTicks == 0 { saveWorkflow() }
    }

    func saveWorkflow() {
        workflow.saveProgress(contexts: Set(workspace.contexts.map(\.id)))
        workflow.flush(identity: workflowIdentity)
    }

    /// Types "continue" when Claude says its answer stopped because the Mac went to sleep.
    func resumeAfterSleep(_ session: LiveSession) {
        let now = Date()
        if session.sleepCountRevision != session.engine.revision {
            session.sleepCountRevision = session.engine.revision
            session.sleepCount = SleepResume.notices(in: session.engine.screenRows(last: 40))
        }
        let count = session.sleepCount
        let quiet = now.timeIntervalSince(runtimes[session.id]?.lastActivity ?? now)
        guard SleepResume.step(count: count, seen: &session.sleepNotices, noticedAt: &session.sleepNoticedAt, quietFor: quiet,
                               age: now.timeIntervalSince(session.startedAt), enabled: settings.resumeAfterSleep, now: now,
                               warmUp: sleepWarmUp, settle: sleepSettle) == .resume else { return }
        SessionHost.note("resuming \(session.id) after sleep")
        write(session, Data("continue".utf8))
        // Return goes on its own, so Claude reads it as the key and not as part of a paste.
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self, weak session] in
            guard let self, let session, session.isRunning else { return }
            self.write(session, Data("\r".utf8))
        }
        let name = workspace.session(session.id)?.name ?? ""
        addAction(ActionItem(sessionID: session.id, kind: .notification, title: "Resumed after sleep",
                             detail: "The Mac slept mid-answer, so “continue” was typed into \(name)"))
    }

    func checkPort(_ id: ID, _ port: Int) {
        guard !portChecksInFlight.contains(id) else { return }
        portChecksInFlight.insert(id)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let open = ProcInfo.portOpen(port)
            self?.queue.async {
                guard let self else { return }
                self.portChecksInFlight.remove(id)
                // An answer that arrives after the session ended says nothing about it any more.
                if self.runtimes[id]?.runState == .running, self.runtimes[id]?.portOpen != open {
                    self.runtimes[id]?.portOpen = open
                    self.changed()
                }
            }
        }
    }

    /// Finds the port a dev server or port-forward announced, e.g. `http://localhost:5173` or `127.0.0.1:8080 ->`.
    static func detectPort(_ rows: [String]) -> Int? {
        let pattern = #"(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d{2,5})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for row in rows {
            let range = NSRange(row.startIndex..., in: row)
            if let match = regex.firstMatch(in: row, range: range), let r = Range(match.range(at: 1), in: row),
               let port = Int(row[r]), port > 0, port < 65_536 {
                return port
            }
        }
        return nil
    }

    /// Spaces the rounds of checks 3 s apart while the Mac runs on battery (and the battery saver is
    /// on), 1 s otherwise. Work counted in rounds (the branch of other sessions every fifth, the week's
    /// tokens every 120th) slows down with it.
    func followPowerSource() {
        savingBattery = settings.batterySaver && (onBattery?() ?? powerWatch.onBattery())
        let spacing = tickInterval * (savingBattery ? 3 : 1)
        guard spacing != tickSpacing, let ticker else { return }
        tickSpacing = spacing
        // The leeway lets the system bunch wake-ups; at most half a second, so a round is never later than that.
        ticker.schedule(deadline: .now() + spacing, repeating: spacing, leeway: .milliseconds(Int(min(spacing * 500, 500))))
    }

    /// How much CPU each session's programs used since the last measurement, all of them together:
    /// the shell, the agent, and the builds and tests it starts. Shown in the sidebar from 20 %.
    /// Only the sessions' own process trees are read, not every process on the Mac.
    ///
    /// Each process counts what its own time and its waited-for children's time grew by. A child that
    /// was counted while it ran and has been waited for since shows up again, whole, in an ancestor's
    /// children's time: what was counted for it is taken off there, but never more than that time grew,
    /// so a child that left the tree, or was waited for by someone else, takes nothing off.
    func measureCPU() {
        let now = ProcessInfo.processInfo.systemUptime
        var seen: [pid_t: CPUSeen] = [:]
        var used: [ID: Int64] = [:]
        for (id, session) in live where session.isRunning && session.pid > 0 {
            var total: Int64 = 0
            for (pid, parent) in ProcInfo.tree(session.pid) {
                let old = cpuSeen[pid]
                guard let sample = ProcInfo.cpuSample(pid) else {
                    // Listed but not readable this time (it may have ended just now): kept for next time.
                    if let old, old.missed < 3 { seen[pid] = old.missing() }
                    continue
                }
                var entry = CPUSeen(session: id, parent: parent, start: sample.start, own: sample.own, children: sample.children)
                if let old, old.start == sample.start {
                    total += Int64(entry.own &- min(entry.own, old.own)) + Int64(entry.children &- min(entry.children, old.children))
                    entry.missed = 0
                } else {
                    // Started since the last measurement (or took the pid of one that ended): all its time is new.
                    total += Int64(entry.own) + Int64(entry.children)
                }
                seen[pid] = entry
            }
            used[id] = total
        }
        // Processes gone from the trees. One that still runs (it left the tree) is just forgotten. One that
        // ended is owed to the nearest ancestor still here, whose children's time took in its whole time.
        var owed: [pid_t: UInt64] = [:]
        for (pid, old) in cpuSeen where seen[pid] == nil {
            if ProcInfo.cpuSample(pid)?.start == old.start { continue }
            var ancestor = old.parent
            var steps = 0
            while ancestor > 0, seen[ancestor] == nil, let gone = cpuSeen[ancestor], steps < 64 {
                ancestor = gone.parent
                steps += 1
            }
            guard let holder = seen[ancestor], cpuSeen[ancestor]?.start == holder.start else { continue }
            if holder.missed > 0 {
                // The ancestor could not be read this time: decide next time, when its growth is known.
                if old.missed < 3 { seen[pid] = old.missing() }
                continue
            }
            owed[ancestor, default: 0] += old.own + old.children
        }
        for (ancestor, amount) in owed {
            guard let now = seen[ancestor], let before = cpuSeen[ancestor] else { continue }
            let grew = now.children &- min(now.children, before.children)
            used[now.session, default: 0] -= Int64(min(amount, grew))
        }
        let since = cpuSeenAt
        cpuSeen = seen
        cpuSeenAt = now
        guard let since, now - since > 0.2 else { return }
        let elapsed = (now - since) * 1e9
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        for (id, runtime) in runtimes where runtime.cpu != nil || used[id] != nil {
            // Never more than the Mac has: a long run that could not be read lands in one measurement.
            let cpu = SessionHost.shownCPU(min(cores * 100, Double(max(0, used[id] ?? 0)) / elapsed * 100))
            if runtime.cpu != cpu {
                runtimes[id]?.cpu = cpu
                changed()
            }
        }
    }

    struct CPUSeen {
        var session: ID
        /// The parent when listed (0 for the session's own process).
        var parent: pid_t
        var start: UInt64
        /// Nanoseconds of CPU: the process's own, and that of the children it has waited for.
        var own: UInt64
        var children: UInt64
        /// Measurements in a row in which it was listed but could not be read.
        var missed = 0

        func missing() -> CPUSeen {
            var copy = self
            copy.missed += 1
            return copy
        }
    }

    /// CPU as the sidebar shows it: nothing below 20 %, rounded to 10 below 100 % and to 50 above, so
    /// that small changes send nothing to the window.
    static func shownCPU(_ percent: Double) -> Int? {
        guard percent >= 20 else { return nil }
        return percent < 100 ? Int((percent / 10).rounded()) * 10 : Int((percent / 50).rounded()) * 50
    }

    func reloadSettingsIfChanged() {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: paths.configFile.path))?[.modificationDate] as? Date
        guard stamp != settingsStamp else { return }
        settingsStamp = stamp
        settings = ConfigFile.load(paths: paths)
    }

    /// Lines for an open zsh: each variable of the ~/.zshrc block is exported only when its value
    /// is new since this shell last read the vars file. The first read (as the shell starts, just
    /// after ~/.zshrc ran) only notes them, so a later line of the user's in ~/.zshrc still wins;
    /// a variable added or changed in Settings afterwards reaches the shell at its next prompt.
    static func zshBlockEnv(_ env: [EnvEntry]) -> String {
        let entries = AliasEnvFile.effectiveEnv(env, contextID: nil)
        // Written with no variables too: the shell's first read must mark it ready, or the first
        // variable added later would only be noted.
        guard !entries.isEmpty else { return #"if [ -n "${ZSH_VERSION:-}" ]; then _splashdown_zb_ready=1; fi"# + "\n" }
        var lines = [
            #"if [ -n "${ZSH_VERSION:-}" ]; then"#,
            "  typeset -gA _splashdown_zb_seen",
            "  _splashdown_zb() {",
            #"    if (( ${+_splashdown_zb_seen[$1]} )) && [[ "${_splashdown_zb_seen[$1]}" == "$2" ]]; then return 0; fi"#,
            "    _splashdown_zb_seen[$1]=$2",
            #"    if [[ -n "${_splashdown_zb_ready:-}" ]]; then export "$1=$2"; fi"#,
            "    return 0",
            "  }",
        ]
        for entry in entries { lines.append("  _splashdown_zb \(entry.name) \(ShellQuote.quote(entry.value))") }
        lines += ["  _splashdown_zb_ready=1", "fi"]
        return lines.joined(separator: "\n") + "\n"
    }

    func writeVarsFiles() {
        // The block's aliases go to every Splashdown shell, zsh too: an alias added or changed in Settings
        // reaches shells already open at their next prompt (zsh reads ~/.zshrc only as it starts).
        // The block's variables go to shells that do not read ~/.zshrc (bash, fish). zsh has them
        // from the file itself as it starts, where a later line of the user's may change them; an
        // open zsh takes one only when Settings adds or changes it after that (see `zshBlockEnv`).
        let aliases = zshrc.aliases + workspace.aliases, env = zshrc.env + workspace.env
        let forBash = AliasEnvFile.posixScript(aliases: [], env: zshrc.env, contextID: nil)
            .split(separator: "\n").dropFirst().map { "  " + $0 }
        let forZsh = SessionHost.zshBlockEnv(zshrc.env)
        for context in workspace.contexts {
            let url = paths.varsFile(context: context.id)
            var posix = AliasEnvFile.posixScript(aliases: aliases, env: workspace.env, secrets: workspace.secrets, contextID: context.id)
            if !forBash.isEmpty {
                let header = posix.firstIndex(of: "\n").map { posix.index(after: $0) } ?? posix.endIndex
                posix.insert(contentsOf: (["if [ -z \"${ZSH_VERSION:-}\" ]; then"] + forBash + ["fi"]).joined(separator: "\n") + "\n", at: header)
            }
            let header = posix.firstIndex(of: "\n").map { posix.index(after: $0) } ?? posix.endIndex
            posix.insert(contentsOf: forZsh, at: header)
            try? AtomicFile.write(posix, to: url)
            try? AtomicFile.write(AliasEnvFile.fishScript(aliases: aliases, env: env, secrets: workspace.secrets, contextID: context.id),
                                  to: URL(fileURLWithPath: url.path + ".fish"))
        }
    }

    // MARK: Secrets

    /// Values from the store, read once and then kept in memory. nil when the store cannot be read.
    func loadSecrets() -> [ID: String]? {
        if let secretValues { return secretValues }
        do {
            secretValues = try secretStore.load()
            if secretsProblem != nil {
                secretsProblem = nil
                changed()
            }
        } catch {
            let message = "\(error)"
            if secretsProblem != message {
                secretsProblem = message
                actions.removeAll { $0.sessionID.isEmpty && $0.title == "Secrets are not available" }
                actions.append(ActionItem(sessionID: "", kind: .notification, title: "Secrets are not available", detail: message))
                changed()
            }
        }
        return secretValues
    }

    /// Writes values back. Never called when reading failed, so a locked Keychain cannot lose what is in it.
    func storeSecrets(_ values: [ID: String]) {
        do {
            try secretStore.save(values)
            secretValues = values
            secretsProblem = nil
        } catch {
            secretsProblem = "\(error)"
        }
    }

    /// Marks which secrets have a value. Returns true when a flag changed.
    @discardableResult
    func syncSecretFlags() -> Bool {
        guard let values = loadSecrets() else { return false }
        var dirty = false
        for index in workspace.secrets.indices {
            let has = !(values[workspace.secrets[index].id] ?? "").isEmpty
            if workspace.secrets[index].hasValue != has {
                workspace.secrets[index].hasValue = has
                dirty = true
            }
        }
        return dirty
    }

    func putSecrets(_ secrets: [SecretEntry]) {
        let known = Dictionary(workspace.secrets.map { ($0.id, $0.hasValue) }, uniquingKeysWith: { a, _ in a })
        workspace.secrets = secrets.map { entry in
            var entry = entry
            entry.hasValue = known[entry.id] ?? false
            return entry
        }
        workspace.normalize()
        // Values of secrets that were deleted go too.
        if let values = loadSecrets() {
            let keep = Set(workspace.secrets.map(\.id))
            let pruned = values.filter { keep.contains($0.key) }
            if pruned.count != values.count { storeSecrets(pruned) }
        }
        syncSecretFlags()
        writeVarsFiles()
        changed(save: true)
    }

    func setSecretValue(_ id: ID, _ value: String) {
        guard workspace.secrets.contains(where: { $0.id == id }), var values = loadSecrets() else {
            changed()
            return
        }
        if value.isEmpty { values[id] = nil } else { values[id] = value }
        if values != secretValues { storeSecrets(values) }
        syncSecretFlags()
        // Rewriting the files is what makes open shells ask for the new value at their next prompt.
        writeVarsFiles()
        changed(save: true)
    }

    /// Secret variables for a context; context-specific ones win over global ones of the same name.
    /// The secrets a session runs with: its context's, unless it was created from outside the app.
    func secretEnvironment(for spec: SessionSpec) -> [String: String] {
        spec.withholdSecrets == true ? [:] : secretEnvironment(contextID: spec.contextID)
    }

    func secretEnvironment(contextID: ID?) -> [String: String] {
        let entries = AliasEnvFile.effectiveSecrets(workspace.secrets, contextID: contextID)
        guard !entries.isEmpty, let values = loadSecrets() else { return [:] }
        var result: [String: String] = [:]
        for entry in entries { if let value = values[entry.id], !value.isEmpty { result[entry.name] = value } }
        return result
    }

    // MARK: The branch an agent works on

    /// The folder whose branch a session shows: where its agent last changed git, else its own folder.
    func gitDir(_ id: ID) -> String? {
        if let dir = runtimes[id]?.agentGitDir {
            if FileManager.default.fileExists(atPath: dir) { return dir }
            // The worktree was removed: back to the session's own folder.
            runtimes[id]?.agentGitDir = nil
            changed()
        }
        return runtimes[id]?.cwd
    }

    /// An agent ran a shell command that commits, switches branch or adds a worktree, or works in a
    /// repository other than the session's: from now on the session shows that branch.
    func noteGitWork(_ id: ID, _ event: HookEvent) {
        guard let cwd = runtimes[id]?.cwd else { return }
        let base = event.cwd ?? cwd
        var target: String?
        if ["PostToolUse", "AfterTool"].contains(event.name), let command = event.toolCommand {
            target = GitActivity.directory(command: command, cwd: base, home: baseEnvironment["HOME"] ?? NSHomeDirectory())
        }
        if target == nil, let agentCwd = event.cwd, Repos.root(of: agentCwd) != Repos.root(of: cwd), Repos.root(of: agentCwd) != nil {
            target = agentCwd
        }
        guard let target, FileManager.default.fileExists(atPath: target), Repos.root(of: target) != nil else { return }
        let dir: String? = Repos.root(of: target) == Repos.root(of: cwd) ? nil : target
        guard runtimes[id]?.agentGitDir != dir else {
            // Same place, but a commit there changes what is to push.
            refreshAheadBehind(force: true)
            return
        }
        runtimes[id]?.agentGitDir = dir
        runtimes[id]?.gitBranch = Git.currentBranch(at: dir ?? cwd)
        changed(save: true)
        refreshAheadBehind(force: true)
    }

    var aheadBehindRunning = false
    var aheadBehindAt = Date.distantPast
    /// Per folder: the ref stamp, when it was counted and what came out. An unchanged stamp means nothing to
    /// count, so no git runs. A count that found nothing (no remote, or git failed) is tried again after a
    /// minute, and any count after five, for ref changes a stamp cannot see.
    var aheadBehindSeen: [String: (stamp: [Double], at: Date, value: (ahead: Int?, behind: Int?))] = [:]

    /// Counts what each session's branch has to push and to pull, off the service's queue: every 15
    /// seconds, and at once when a branch changed.
    func refreshAheadBehind(force: Bool = false) {
        let now = Date()
        guard !aheadBehindRunning, force || now.timeIntervalSince(aheadBehindAt) >= max(1, 15 * tickInterval) else { return }
        var dirs: [ID: String] = [:]
        for id in live.keys {
            guard runtimes[id]?.gitBranch != nil, let dir = gitDir(id) else { continue }
            dirs[id] = dir
        }
        aheadBehindAt = now
        guard !dirs.isEmpty else { return }
        aheadBehindRunning = true
        let seen = force ? [:] : aheadBehindSeen
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var counted: [String: (ahead: Int?, behind: Int?)] = [:]
            var fresh: [String: (stamp: [Double], at: Date, value: (ahead: Int?, behind: Int?))] = [:]
            for dir in Set(dirs.values) {
                let stamp = Repos.refStamp(of: dir) ?? []
                if let old = seen[dir], old.stamp == stamp,
                   now.timeIntervalSince(old.at) < (old.value.ahead != nil || old.value.behind != nil ? 300 : 60) {
                    counted[dir] = old.value
                    fresh[dir] = old
                    continue
                }
                let value = GitActivity.aheadBehind(at: dir)
                counted[dir] = value
                fresh[dir] = (stamp, now, value)
            }
            self?.queue.async {
                guard let self else { return }
                self.aheadBehindRunning = false
                self.aheadBehindSeen = fresh
                var any = false
                for (id, dir) in dirs {
                    guard let value = counted[dir], self.runtimes[id] != nil else { continue }
                    if self.runtimes[id]?.gitAhead != value.ahead || self.runtimes[id]?.gitBehind != value.behind {
                        self.runtimes[id]?.gitAhead = value.ahead
                        self.runtimes[id]?.gitBehind = value.behind
                        any = true
                    }
                }
                if any { self.changed() }
            }
        }
    }

    /// The agent's conversation was given a name (Claude Code's /rename): the session takes it.
    func takeAgentTitle(_ session: LiveSession) {
        guard let path = session.currentTranscript, let title = session.transcripts[path]?.customTitle,
              let index = workspace.sessions.firstIndex(where: { $0.id == session.id }),
              workspace.sessions[index].agentTitle != title else { return }
        let name = String(TextUtil.sanitizeDisplay(title).prefix(80))
        workspace.sessions[index].agentTitle = title
        if !name.isEmpty { workspace.sessions[index].name = name }
        changed(save: true)
    }

    // MARK: Token usage

    /// `takesOver`: the report may change which conversation the session shows. One that may not still
    /// sets it when none is known, or when it comes from the conversation already shown.
    func follow(_ path: String, in session: LiveSession, conversation: String? = nil, takesOver: Bool = true) {
        // A session taken over from the previous service knows its transcript but has not read it yet.
        if session.transcripts[path] == nil { session.transcripts[path] = TranscriptScanner() }
        if takesOver || session.liveTranscript == nil || (conversation != nil && conversation == session.liveConversation) {
            session.liveTranscript = path
            if let conversation { session.liveConversation = conversation }
        }
        defer { publishTranscript(session) }
        guard session.currentTranscript != path else { return }
        session.currentTranscript = path
        session.statusReport = nil
    }

    /// Tells windows which file holds the conversation of the Claude Code running in a session, for
    /// the compact view. Other agents write other formats, and a session without an agent has none.
    func publishTranscript(_ session: LiveSession) {
        let path = session.tracker.agent == .claude ? session.liveTranscript : nil
        guard let runtime = runtimes[session.id], runtime.transcriptPath != path else { return }
        runtimes[session.id]?.transcriptPath = path
        changed()
    }

    /// Claude Code ran its status line: the report carries plan limits, cost and context size.
    func statusLine(_ id: ID, _ payload: Data) {
        guard let report = StatusLineReport(data: payload) else { return }
        if let newer = report.plan {
            let merged = (plan ?? PlanUsage()).merging(newer)
            if merged != plan {
                plan = merged
                followWeek()
                republishUsage()
                changed(save: true)
            }
        }
        guard let session = live[id] else { return }
        if isForeign(report.agentSessionID, in: session) { return }
        if let path = report.transcriptPath, !path.isEmpty { follow(path, in: session, conversation: report.agentSessionID, takesOver: false) }
        session.statusReport = report
        session.usageDirty = true
    }

    /// Reads what is new in the session's transcripts, off the service's queue.
    func scanUsage(_ session: LiveSession) {
        guard !session.usageScanning else { return }
        session.usageDirty = false
        guard !session.transcripts.isEmpty else {
            publishUsage(session)
            return
        }
        session.usageScanning = true
        var scanners = session.transcripts
        let window = weekStart
        DispatchQueue.global(qos: .utility).async { [weak self, weak session] in
            // Subagents write their own transcripts beside the conversation that started them.
            for path in Array(scanners.keys) {
                for agent in TranscriptScanner.subagentTranscripts(of: path) where scanners[agent] == nil { scanners[agent] = TranscriptScanner() }
            }
            for path in scanners.keys {
                scanners[path]?.setWindow(window)
                scanners[path]?.scan(path: path)
            }
            self?.queue.async {
                guard let self, let session else { return }
                session.usageScanning = false
                for (path, scanner) in scanners { session.transcripts[path] = scanner }
                self.takeAgentTitle(session)
                // The week turned over while reading: read again against the new window.
                if window != self.weekStart { session.usageDirty = true }
                self.publishUsage(session)
            }
        }
    }

    /// Where Claude Code keeps its transcripts.
    var transcriptRoots: [String] {
        [claudeHome + "/projects"]
    }

    /// Keeps the weekly window in step with the plan; a new window means adding everything up again.
    func followWeek() {
        let start = plan?.weekStart
        guard start != weekStart else { return }
        weekStart = start
        weekScanners = [:]
        weekTotalCost = nil
        for session in live.values { session.usageDirty = true }
        scanWeek()
    }

    /// Adds up what Claude Code used on this Mac since the weekly window began, off the service's queue.
    /// The plan's percentage covers all of it, so one session's part is its share of this total.
    func scanWeek() {
        guard !weekScanning, let start = weekStart else { return }
        weekScanning = true
        var scanners = weekScanners
        let roots = transcriptRoots
        // Conversations held here count even when their transcript lives somewhere else.
        let followed = live.values.flatMap { Array($0.transcripts.keys) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // One file can be reached by two paths (a linked folder); it must be counted once.
            var paths = Set<String>()
            for root in roots { paths.formUnion(TranscriptScanner.transcripts(under: root, modifiedSince: start)) }
            for path in followed {
                paths.insert(path)
                paths.formUnion(TranscriptScanner.subagentTranscripts(of: path))
            }
            paths = Set(paths.map { ($0 as NSString).resolvingSymlinksInPath })
            for path in paths {
                var scanner = scanners[path] ?? TranscriptScanner(countsSkills: false)
                scanner.setWindow(start)
                scanner.scan(path: path)
                scanners[path] = scanner
            }
            let total = scanners.values.reduce(0) { $0 + $1.windowCost }
            self?.queue.async {
                guard let self else { return }
                self.weekScanning = false
                guard self.weekStart == start else { return }
                self.weekScanners = scanners
                if self.weekTotalCost != total {
                    self.weekTotalCost = total
                    self.republishUsage()
                }
            }
        }
    }

    func republishUsage() {
        for session in live.values { publishUsage(session) }
    }

    func publishUsage(_ session: LiveSession) {
        guard runtimes[session.id] != nil else { return }
        var total = TokenUsage()
        var any = false
        var weekCost = 0.0
        var skillUses: [String: String] = [:]
        for (path, scanner) in session.transcripts {
            let part = scanner.usage
            // Skill uses count from any transcript, each entry once; tokens and the model only from
            // one with responses, so a new transcript holding only a typed /command does not blank the model.
            skillUses.merge(scanner.skillUses) { a, _ in a }
            guard part.messages > 0 else { continue }
            any = true
            if scanner.windowStart == weekStart { weekCost += scanner.windowCost }
            total.input += part.input
            total.output += part.output
            total.cacheWrite += part.cacheWrite
            total.cacheRead += part.cacheRead
            total.messages += part.messages
            if path == session.currentTranscript || (total.model.isEmpty && !part.model.isEmpty) {
                total.model = part.model
                total.contextTokens = part.contextTokens
                total.updatedAt = part.updatedAt
            }
        }
        if session.tracker.agent == .codex,
           let conversation = session.tracker.agentSessionID ?? runtimes[session.id]?.agentSessionID ?? workspace.session(session.id)?.agentSessionID,
           let codexUsage = CodexSessions.usage(home: CodexSessions.home(environment: baseEnvironment), id: conversation) {
            total = codexUsage
            any = true
        }
        total.skills = skillUses.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        // Skill uses alone are published too, for the Skills panel; Usage lists only sessions with tokens.
        if !total.skills.isEmpty { any = true }
        if let report = session.statusReport {
            any = true
            total.costUSD = report.costUSD
            total.apiSeconds = report.apiSeconds
            total.contextWindow = report.contextWindow
            total.contextPercent = report.contextPercent
        }
        if total.messages > 0, let weekTotalCost {
            // The total is added up less often than a session's own use, so it can lag behind it.
            total.weekPercent = plan?.weekShare(sessionCost: weekCost, allCost: max(weekTotalCost, weekCost))
        }
        let usage = any ? total : nil
        if runtimes[session.id]?.usage != usage {
            runtimes[session.id]?.usage = usage
            changed()
        }
    }

    /// Tells every open shell to look at its variables file now, instead of at its next prompt.
    /// bash and fish reload on WINCH (zsh notices by itself); the signal goes to the shell only,
    /// not to what runs inside it, and does nothing to a program that has not asked for it.
    func nudgeShells() {
        for session in live.values where session.pid > 0 { kill(session.pid, SIGWINCH) }
    }

    func searchOutput(_ query: String, limit: Int) -> [OutputHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard needle.count >= 2, limit > 0 else { return [] }
        var hits: [OutputHit] = []
        let order = workspace.sessions.map(\.id)
        for id in order {
            guard let session = live[id] else { continue }
            var perSession = 0
            for (row, text) in session.engine.rows(scrollback: 5000).reversed() {
                if text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    hits.append(OutputHit(sessionID: id, row: row, text: TextUtil.oneLine(text, limit: 240)))
                    perSession += 1
                    if perSession >= 8 || hits.count >= limit { break }
                }
            }
            if hits.count >= limit { break }
        }
        return hits
    }
}

public enum SplashdownVersion {
    public static let current = "0.1.0"
}
