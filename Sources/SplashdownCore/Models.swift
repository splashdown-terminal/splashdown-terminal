import Foundation

public typealias ID = String

public func newID() -> ID { UUID().uuidString }

// MARK: - Sessions

public enum SessionKind: String, Codable, CaseIterable, Sendable {
    case agent, service, portForward, tool, shell

    /// A kind added by a newer version runs as a plain shell rather than failing the workspace.
    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .shell) }

    public var title: String {
        switch self {
        case .agent: return "Agents"
        case .service: return "Services"
        case .portForward: return "Port forwards"
        case .tool: return "Tools"
        case .shell: return "Shells"
        }
    }

    public var singular: String {
        switch self {
        case .agent: return "Agent"
        case .service: return "Service"
        case .portForward: return "Port forward"
        case .tool: return "Tool"
        case .shell: return "Shell"
        }
    }

    public var symbol: String {
        switch self {
        case .agent: return "sparkles"
        case .service: return "server.rack"
        case .portForward: return "arrow.left.arrow.right"
        case .tool: return "wrench.and.screwdriver"
        case .shell: return "terminal"
        }
    }
}

/// Which agent a session runs: one of the built-in ones or one the user defined in Settings > Agents.
/// The raw value is the agent's id (`codex`, or the id of a custom agent); what it is called, how it
/// is started and how its status is read are in its `AgentDefinition` (see AgentCatalog.swift).
public struct AgentKind: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static let claude = AgentKind("claude"), codex = AgentKind("codex"), gemini = AgentKind("gemini")
    public static let grok = AgentKind("grok"), aider = AgentKind("aider"), opencode = AgentKind("opencode")

    /// The built-in agents. With the user's own: `AgentCatalog.kinds`.
    public static let allCases: [AgentKind] = [.claude, .codex, .gemini, .grok, .aider, .opencode]

    /// The built-in name; a custom agent's name is in the catalog (`AgentCatalog.name(of:)`).
    public var displayName: String { AgentCatalog.builtIn.first { $0.id == rawValue }?.name ?? rawValue }

    public var binary: String { rawValue }

    /// Command line that starts a new conversation.
    public func launchCommand(sessionID: String?, settingsPath: String?) -> String {
        if self == .claude {
            var parts = ["claude"]
            if let settingsPath { parts.append("--settings \(ShellQuote.quote(settingsPath))") }
            if let sessionID { parts.append("--session-id \(ShellQuote.quote(sessionID))") }
            return parts.joined(separator: " ")
        }
        return AgentCatalog.standard.definition(self)?.launchCommand(sessionID: sessionID) ?? binary
    }

    /// Command line that resumes a previous conversation after a restart.
    public func resumeCommand(sessionID: String?, settingsPath: String?) -> String {
        if self == .claude {
            var parts = ["claude"]
            if let settingsPath { parts.append("--settings \(ShellQuote.quote(settingsPath))") }
            if let sessionID { parts.append("--resume \(ShellQuote.quote(sessionID))") } else { parts.append("--continue") }
            return parts.joined(separator: " ")
        }
        return AgentCatalog.standard.definition(self)?.resumeCommand(sessionID: sessionID) ?? binary
    }

    /// Identifies a built-in agent from a process name or the first words of a command line.
    public static func detect(processName: String) -> AgentKind? { AgentCatalog.standard.detect(processName: processName) }
    public static func detect(commandLine: String) -> AgentKind? { AgentCatalog.standard.detect(commandLine: commandLine) }
}

public struct SessionSpec: Codable, Identifiable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case id, contextID = "realmID", kind, name, command, cwd, agent, agentSessionID, autoStart, autoRestart, port, colorTag, createdAt, agentTitle, withholdSecrets, startOver }

    public var id: ID
    public var contextID: ID
    public var kind: SessionKind
    public var name: String
    /// `nil` runs the user's login shell interactively.
    public var command: String?
    public var cwd: String?
    public var agent: AgentKind?
    /// Conversation id of the agent, used to resume after a restart.
    public var agentSessionID: String?
    public var autoStart: Bool
    public var autoRestart: Bool
    public var port: Int?
    public var colorTag: String?
    public var createdAt: Date
    /// The last name the agent gave its conversation (Claude Code's /rename) that was taken as this
    /// session's name; a name read again from the same transcript is not taken a second time.
    public var agentTitle: String?
    /// Created from outside the app (`splashdownctl new` or another program): it runs without the context's
    /// secrets, so a program that can reach the service cannot read them by starting a session.
    public var withholdSecrets: Bool?
    /// An agent session that begins a new conversation each time its agent finishes, so a job that
    /// runs alone works through its items with an empty context for each (with the context's start prompt).
    public var startOver: Bool?

    public init(id: ID = newID(), contextID: ID, kind: SessionKind = .shell, name: String = "",
                command: String? = nil, cwd: String? = nil, agent: AgentKind? = nil,
                agentSessionID: String? = nil, autoStart: Bool = true, autoRestart: Bool = false,
                port: Int? = nil, colorTag: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.contextID = contextID
        self.kind = kind
        self.name = name
        self.command = command
        self.cwd = cwd
        self.agent = agent
        self.agentSessionID = agentSessionID
        self.autoStart = autoStart
        self.autoRestart = autoRestart
        self.port = port
        self.colorTag = colorTag
        self.createdAt = createdAt
    }
}

public enum RunState: String, Codable, Sendable {
    case starting, running, exited, stopped

    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .exited) }
}

public enum AgentState: String, Codable, Sendable {
    case none, idle, working, waiting, done, error

    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .none) }

    public var label: String {
        switch self {
        case .none: return ""
        case .idle: return "Idle"
        case .working: return "Working"
        case .waiting: return "Needs you"
        case .done: return "Finished"
        case .error: return "Error"
        }
    }
}

/// The permission mode of an agent session, as Claude Code names them.
public enum AgentMode: String, Codable, Sendable, CaseIterable {
    case manual, acceptEdits, plan, auto, bypass, dontAsk

    /// From a hook's `permission_mode`.
    public init?(reported: String) {
        switch reported {
        case "default", "manual": self = .manual
        case "acceptEdits": self = .acceptEdits
        case "plan": self = .plan
        case "auto": self = .auto
        case "bypassPermissions": self = .bypass
        case "dontAsk": self = .dontAsk
        default: return nil
        }
    }

    /// From the line under Claude Code's prompt ("⏸ plan mode on (shift+tab to cycle)").
    /// nil when the rows do not say; `.manual` when the footer is there without a mode.
    public static func onScreen(_ rows: [String]) -> AgentMode? {
        let text = rows.suffix(8).joined(separator: "\n").lowercased()
        if text.contains("plan mode on") { return .plan }
        if text.contains("accept edits on") { return .acceptEdits }
        if text.contains("auto mode on") { return .auto }
        if text.contains("bypass permissions on") { return .bypass }
        if text.contains("don't ask on") || text.contains("dont ask on") { return .dontAsk }
        if text.contains("? for shortcuts") { return .manual }
        return nil
    }

    public var label: String {
        switch self {
        case .manual: return "Manual"
        case .acceptEdits: return "Accept edits"
        case .plan: return "Plan"
        case .auto: return "Auto"
        case .bypass: return "Bypass"
        case .dontAsk: return "Don't ask"
        }
    }

    public var explanation: String {
        switch self {
        case .manual: return "Manual mode: asks before edits and commands"
        case .acceptEdits: return "Accept edits: file edits go through without asking"
        case .plan: return "Plan mode: reads and plans, changes nothing"
        case .auto: return "Auto mode: works on its own, a safety check decides what needs you"
        case .bypass: return "Bypass permissions: nothing is asked"
        case .dontAsk: return "Don't ask: anything not allowed in advance is refused"
        }
    }
}

/// Tells when a program in a terminal has asked a question and waits for typing.
public enum InputPrompt {
    static let patterns: [NSRegularExpression] = [
        #"[\[(]\s*(y|yes)\s*/\s*(n|no)\b[^\])]*[\])]"#,
        #"\b(password|passphrase|passcode|username|verification code|one-time code|otp)\b.{0,60}:\s*$"#,
        #"^\?\s.{1,120}$"#,
        #"\?\s*(\[[^\]]*\]|\([^)]*\))?\s*:?\s*$"#,
        #"\bpress (any key|enter|return)\b"#,
        #"^(enter|type|choose|select|please enter)\b.{0,60}:\s*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// `line` is the last line with text on the screen.
    public static func isQuestion(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, text.count <= 300 else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}

/// Where an agent session stands, for someone coming back to it after a while: the last thing the
/// user asked, the agent's last answer, and the last document it wrote. Kept across restarts.
public struct SessionBrief: Codable, Equatable, Sendable {
    public var prompt: String?
    public var promptAt: Date?
    public var reply: String?
    public var replyAt: Date?
    /// A document the agent wrote (a report, a plan, an analysis), by full path.
    public var document: String?
    public var documentAt: Date?

    public init(prompt: String? = nil, promptAt: Date? = nil, reply: String? = nil, replyAt: Date? = nil,
                document: String? = nil, documentAt: Date? = nil) {
        self.prompt = prompt
        self.promptAt = promptAt
        self.reply = reply
        self.replyAt = replyAt
        self.document = document
        self.documentAt = documentAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try? c.decodeIfPresent(String.self, forKey: .prompt)
        promptAt = try? c.decodeIfPresent(Date.self, forKey: .promptAt)
        reply = try? c.decodeIfPresent(String.self, forKey: .reply)
        replyAt = try? c.decodeIfPresent(Date.self, forKey: .replyAt)
        document = try? c.decodeIfPresent(String.self, forKey: .document)
        documentAt = try? c.decodeIfPresent(Date.self, forKey: .documentAt)
    }

    /// The answer to the last prompt: nil while the agent has not answered it yet.
    public var currentReply: String? {
        guard let reply, !reply.isEmpty else { return nil }
        if let promptAt, let replyAt, replyAt < promptAt { return nil }
        return reply
    }

    /// Files an agent writes that a person reads: reports, plans, analyses. Not code, and not the
    /// agent's own memory files.
    public static func isDocument(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["md", "markdown", "html", "pdf", "docx", "pptx", "xlsx", "csv", "txt"].contains(ext) else { return false }
        if path.contains("/.claude/projects/") || path.contains("/memory/") { return false }
        let name = (path as NSString).lastPathComponent.lowercased()
        return !["claude.md", "agents.md", "memory.md", "gemini.md"].contains(name)
    }

    /// The file itself when it is a document, following links: a link named "report.md" may lead to a program.
    public static func document(at path: String) -> URL? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard ["md", "markdown", "html", "pdf", "docx", "pptx", "xlsx", "csv", "txt"].contains(url.pathExtension.lowercased()),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return url
    }

    /// Takes in what a hook reported. Returns whether anything changed.
    public mutating func note(_ event: HookEvent, now: Date = Date()) -> Bool {
        let before = self
        switch event.name {
        case "UserPromptSubmit", "BeforeAgent":
            if let text = event.prompt.map({ TextUtil.oneLine($0, limit: 400) }), !text.isEmpty {
                prompt = text
                promptAt = now
            }
        case "Stop", "AfterAgent", "agent-turn-complete":
            if let text = event.lastAssistantMessage.map({ TextUtil.oneLine($0, limit: 600) }), !text.isEmpty {
                reply = text
                replyAt = now
            }
        case "PostToolUse", "AfterTool":
            if ["Write", "write_file", "create_file"].contains(event.toolName ?? ""), let path = event.toolFilePath,
               path.hasPrefix("/") || event.cwd != nil {
                let full = path.hasPrefix("/") ? path : ((event.cwd ?? "") as NSString).appendingPathComponent(path)
                if SessionBrief.isDocument(full) {
                    document = (full as NSString).standardizingPath
                    documentAt = now
                }
            }
        default: break
        }
        return self != before
    }
}

public struct SessionRuntime: Codable, Equatable, Sendable {
    public var id: ID
    public var runState: RunState = .starting
    public var exitCode: Int?
    public var pid: Int32 = 0
    public var title: String = ""
    public var cwd: String?
    public var foregroundProcess: String = ""
    public var detectedAgent: AgentKind?
    public var agentState: AgentState = .none
    public var agentMessage: String = ""
    public var lastCommand: String = ""
    public var commandRunning: Bool = false
    public var portOpen: Bool?
    public var detectedPort: Int?
    public var unread: Bool = false
    public var lastActivity: Date = Date()
    public var restartCount: Int = 0
    public var progress: Int?
    public var restored: Bool = false
    public var gitBranch: String?
    /// Commits on `gitBranch` not on its upstream yet, and the other way round; nil without an upstream.
    public var gitAhead: Int?
    public var gitBehind: Int?
    /// Where the agent last changed git (committed, switched branch, added a worktree), when that is
    /// not the session's own folder. The branch shown is the one there.
    public var agentGitDir: String?
    /// Conversation id of the agent running here, whether Splashdown started it or the user typed its name.
    public var agentSessionID: String?
    /// Tokens used by the agent conversations this session has hosted.
    public var usage: TokenUsage?
    /// How the agent treats permissions right now (plan, auto, …), when it says.
    public var agentMode: AgentMode?
    /// A program in the terminal has asked something and waits for the answer.
    public var awaitingInput: Bool?
    /// CPU used by every program in the session together, in percent of one core (200 is two whole cores),
    /// when it is 20 or more; rounded to 10, or to 50 from 100. Measured every fifth round of checks.
    public var cpu: Int?
    /// When the agent entered its current state, or when the running command started.
    public var since: Date?
    /// When something last happened that is worth looking at: the session started or ended, a command
    /// started or finished, the agent changed state. Not every line of output. Sorts the sidebar's Recent view.
    public var stateChangedAt: Date?
    /// The last prompt, answer and document, for the bar under an agent session.
    public var brief: SessionBrief?
    /// The file Claude Code writes the conversation held here to, while it runs. The compact view reads it.
    public var transcriptPath: String?
    /// The size the program in the session has been told. A window compares this with the size
    /// of its pane and corrects it, so the two cannot stay apart.
    public var cols: Int?
    public var rows: Int?

    public init(id: ID) { self.id = id }
}

// MARK: - Pane layout

public enum SplitAxis: String, Codable, Sendable {
    case horizontal, vertical

    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .horizontal) }
}

/// Where on a pane a dragged session lands: beside it on one of its sides, or in its place.
public enum PaneEdge: String, Sendable, CaseIterable {
    case left, right, top, bottom, center

    /// The part of a pane of `size` that a point is over: the middle half each way is the centre,
    /// otherwise the side the point is nearest to.
    public static func at(x: Double, y: Double, width: Double, height: Double) -> PaneEdge {
        guard width > 0, height > 0 else { return .center }
        let fx = min(1, max(0, x / width)), fy = min(1, max(0, y / height))
        if fx > 0.25, fx < 0.75, fy > 0.25, fy < 0.75 { return .center }
        let distances: [(PaneEdge, Double)] = [(.left, fx), (.right, 1 - fx), (.top, fy), (.bottom, 1 - fy)]
        return distances.min { $0.1 < $1.1 }!.0
    }
}

public indirect enum PaneLayout: Codable, Equatable, Sendable {
    case leaf(ID)
    case split(axis: SplitAxis, ratio: Double, first: PaneLayout, second: PaneLayout)

    public var sessionIDs: [ID] {
        switch self {
        case .leaf(let id): return [id]
        case .split(_, _, let a, let b): return a.sessionIDs + b.sessionIDs
        }
    }

    public func contains(_ id: ID) -> Bool { sessionIDs.contains(id) }

    /// Replaces the pane showing `target` with a split of `target` and `new`.
    public func splitting(_ target: ID, with new: ID, axis: SplitAxis) -> PaneLayout {
        switch self {
        case .leaf(let id):
            guard id == target else { return self }
            return .split(axis: axis, ratio: 0.5, first: .leaf(id), second: .leaf(new))
        case .split(let ax, let ratio, let a, let b):
            return .split(axis: ax, ratio: ratio,
                          first: a.splitting(target, with: new, axis: axis),
                          second: b.splitting(target, with: new, axis: axis))
        }
    }

    /// Removes the pane showing `target`; returns nil when nothing is left.
    public func removing(_ target: ID) -> PaneLayout? {
        switch self {
        case .leaf(let id): return id == target ? nil : self
        case .split(let ax, let ratio, let a, let b):
            let na = a.removing(target), nb = b.removing(target)
            switch (na, nb) {
            case (nil, nil): return nil
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (let x?, let y?): return .split(axis: ax, ratio: ratio, first: x, second: y)
            }
        }
    }

    public func replacing(_ target: ID, with new: ID) -> PaneLayout {
        switch self {
        case .leaf(let id): return id == target ? .leaf(new) : self
        case .split(let ax, let ratio, let a, let b):
            return .split(axis: ax, ratio: ratio, first: a.replacing(target, with: new), second: b.replacing(target, with: new))
        }
    }

    /// How far a border can be dragged: neither pane gets less than a tenth.
    public static func clampedRatio(_ ratio: Double) -> Double { min(0.9, max(0.1, ratio)) }

    /// The ratios of the splits, in reading order: for tests and the automation state.
    public var ratios: [Double] {
        guard case .split(_, let ratio, let a, let b) = self else { return [] }
        return [ratio] + a.ratios + b.ratios
    }

    /// Sets the ratio of the split found by following `path` (false = first, true = second).
    public func settingRatio(_ newRatio: Double, at path: [Bool]) -> PaneLayout {
        guard case .split(let ax, let ratio, let a, let b) = self else { return self }
        guard let head = path.first else {
            return .split(axis: ax, ratio: PaneLayout.clampedRatio(newRatio), first: a, second: b)
        }
        let rest = Array(path.dropFirst())
        return head
            ? .split(axis: ax, ratio: ratio, first: a, second: b.settingRatio(newRatio, at: rest))
            : .split(axis: ax, ratio: ratio, first: a.settingRatio(newRatio, at: rest), second: b)
    }

    /// Drops panes whose session no longer exists.
    public func pruned(keeping valid: Set<ID>) -> PaneLayout? {
        var result: PaneLayout? = self
        for id in sessionIDs where !valid.contains(id) { result = result?.removing(id) }
        return result
    }

    /// Puts `new` at one edge of the pane showing `target`, or in its place (`center`). A session that
    /// already has a pane moves: from the centre it changes places with `target`, from an edge its old
    /// pane closes. Nothing changes when `target` has no pane or is `new` itself.
    public func placing(_ new: ID, at edge: PaneEdge, of target: ID) -> PaneLayout {
        guard new != target, contains(target) else { return self }
        if edge == .center {
            guard contains(new) else { return replacing(target, with: new) }
            // Through a name no session has, so the two do not both become one.
            let marker = "\u{0}swap"
            return replacing(new, with: marker).replacing(target, with: new).replacing(marker, with: target)
        }
        // `target` is still there once `new` is taken out, as the two are different panes.
        guard let rest = contains(new) ? removing(new) : self else { return self }
        return rest.inserting(new, at: edge, of: target)
    }

    private func inserting(_ new: ID, at edge: PaneEdge, of target: ID) -> PaneLayout {
        switch self {
        case .leaf(let id):
            guard id == target else { return self }
            let axis: SplitAxis = edge == .left || edge == .right ? .horizontal : .vertical
            let before = edge == .left || edge == .top
            return .split(axis: axis, ratio: 0.5, first: .leaf(before ? new : id), second: .leaf(before ? id : new))
        case .split(let ax, let ratio, let a, let b):
            return .split(axis: ax, ratio: ratio, first: a.inserting(new, at: edge, of: target), second: b.inserting(new, at: edge, of: target))
        }
    }

    /// The panes as text, such as `h(a,v(b,c))`: for tests and the automation state.
    public func describe(_ name: (ID) -> String) -> String {
        switch self {
        case .leaf(let id): return name(id)
        case .split(let ax, _, let a, let b): return "\(ax == .horizontal ? "h" : "v")(\(a.describe(name)),\(b.describe(name)))"
        }
    }

    /// Next or previous pane in reading order, wrapping around.
    public func neighbor(of id: ID, offset: Int) -> ID? {
        let ids = sessionIDs
        guard let index = ids.firstIndex(of: id), !ids.isEmpty else { return ids.first }
        return ids[((index + offset) % ids.count + ids.count) % ids.count]
    }
}

// MARK: - Contexts

public struct WorkContext: Codable, Identifiable, Equatable, Sendable {
    public var id: ID
    public var name: String
    public var colorTag: String
    public var rootDirectory: String?
    public var layout: PaneLayout?
    public var focusedSessionID: ID?
    public var notes: String
    /// Typed into every agent session of this context when its agent starts a new conversation.
    public var startPrompt: String?

    public init(id: ID = newID(), name: String, colorTag: String = "aurora", rootDirectory: String? = nil,
                layout: PaneLayout? = nil, focusedSessionID: ID? = nil, notes: String = "") {
        self.id = id
        self.name = name
        self.colorTag = colorTag
        self.rootDirectory = rootDirectory
        self.layout = layout
        self.focusedSessionID = focusedSessionID
        self.notes = notes
    }
}

// MARK: - Aliases and environment

public struct AliasEntry: Codable, Identifiable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case id, name, value, enabled, contextID = "realmID", note, system }

    public var id: ID
    public var name: String
    public var value: String
    public var enabled: Bool
    /// `nil` applies everywhere.
    public var contextID: ID?
    public var note: String
    /// A line of Splashdown's block in the user's `~/.zshrc` (`Snapshot.zshrc`), never stored by Splashdown.
    public var system: Bool

    public init(id: ID = newID(), name: String = "", value: String = "", enabled: Bool = true, contextID: ID? = nil, note: String = "", system: Bool = false) {
        self.id = id
        self.name = name
        self.value = value
        self.enabled = enabled
        self.contextID = contextID
        self.note = note
        self.system = system && contextID == nil
    }
}

public struct EnvEntry: Codable, Identifiable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case id, name, value, enabled, contextID = "realmID", secret, system }

    public var id: ID
    public var name: String
    public var value: String
    public var enabled: Bool
    public var contextID: ID?
    public var secret: Bool
    /// A line of Splashdown's block in the user's `~/.zshrc` (`Snapshot.zshrc`), never stored by Splashdown.
    public var system: Bool

    public init(id: ID = newID(), name: String = "", value: String = "", enabled: Bool = true, contextID: ID? = nil, secret: Bool = false, system: Bool = false) {
        self.id = id
        self.name = name
        self.value = value
        self.enabled = enabled
        self.contextID = contextID
        self.secret = secret
        self.system = system && contextID == nil
    }
}

/// A secret environment variable. Only the name lives in the workspace; the value is kept in the Keychain.
public struct SecretEntry: Codable, Identifiable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case id, name, enabled, contextID = "realmID", hasValue }

    public var id: ID
    public var name: String
    public var enabled: Bool
    /// `nil` applies everywhere.
    public var contextID: ID?
    /// Whether a value is stored. Maintained by the background service.
    public var hasValue: Bool
    /// Secrets are Splashdown's own: one for every terminal is an export line in ~/.zshrc (a variable there).
    public var system: Bool {
        get { false }
        set {}
    }

    public init(id: ID = newID(), name: String = "", enabled: Bool = true, contextID: ID? = nil, hasValue: Bool = false) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.contextID = contextID
        self.hasValue = hasValue
    }
}

// MARK: - Token usage

/// Tokens an agent has used, added up from its conversation transcripts.
public struct TokenUsage: Codable, Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0
    /// Model responses counted.
    public var messages = 0
    public var model = ""
    /// Size of the conversation the model last read: how full its context window is.
    public var contextTokens = 0
    public var contextWindow: Int?
    public var contextPercent: Double?
    /// Cost at list price as estimated by the agent itself.
    public var costUSD: Double?
    public var apiSeconds: Double?
    /// Estimated part of the plan's weekly limit this session has taken, 0 to 100.
    public var weekPercent: Double?
    public var updatedAt = Date()
    /// How many times each skill (or command) was used: by Claude, or typed as /name. By the name
    /// it was called by (a plugin's skill as plugin:skill).
    public var skills: [String: Int] = [:]

    public init() {}

    public var total: Int { input + output + cacheWrite + cacheRead }
}

public struct UsageWindow: Codable, Equatable, Sendable {
    /// 0 to 100.
    public var usedPercent: Double
    public var resetsAt: Date?
    public var usedUSD: Double?
    public var limitUSD: Double?

    public init(usedPercent: Double, resetsAt: Date? = nil, usedUSD: Double? = nil, limitUSD: Double? = nil) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.usedUSD = usedUSD
        self.limitUSD = limitUSD
    }
}

/// How much of the subscription's limits is used, as last reported by Claude Code.
public struct PlanUsage: Codable, Equatable, Sendable {
    public var fiveHour: UsageWindow?
    public var sevenDay: UsageWindow?
    public var spendLimit: UsageWindow?
    public var updatedAt: Date

    public init(fiveHour: UsageWindow? = nil, sevenDay: UsageWindow? = nil, spendLimit: UsageWindow? = nil, updatedAt: Date = Date()) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.spendLimit = spendLimit
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil && spendLimit == nil }
}

// MARK: - Todos

public enum TodoPriority: Int, Codable, CaseIterable, Sendable, Comparable {
    case low = 0, normal = 1, high = 2
    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .normal) }
    public static func < (a: TodoPriority, b: TodoPriority) -> Bool { a.rawValue < b.rawValue }
    public var label: String { ["Low", "Normal", "High"][rawValue] }
}

public struct TodoItem: Codable, Identifiable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case id, title, notes, done, contextID = "realmID", sessionID, priority, createdAt, completedAt }

    public var id: ID
    public var title: String
    public var notes: String
    public var done: Bool
    public var contextID: ID?
    public var sessionID: ID?
    public var priority: TodoPriority
    public var createdAt: Date
    public var completedAt: Date?

    public init(id: ID = newID(), title: String, notes: String = "", done: Bool = false, contextID: ID? = nil,
                sessionID: ID? = nil, priority: TodoPriority = .normal, createdAt: Date = Date(), completedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.notes = notes
        self.done = done
        self.contextID = contextID
        self.sessionID = sessionID
        self.priority = priority
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

// MARK: - Inbox

public enum ActionKind: String, Codable, Sendable {
    case permission, question, auth, finished, failed, commandFinished, notification

    public init(from decoder: Decoder) throws { self = try decodeEnum(decoder, fallback: .notification) }

    /// Items that stay until the underlying state changes, as opposed to ones cleared by looking at the session.
    public var blocking: Bool {
        switch self {
        case .permission, .question, .auth, .failed: return true
        case .finished, .commandFinished, .notification: return false
        }
    }

    public var label: String {
        switch self {
        case .permission: return "Permission"
        case .question: return "Question"
        case .auth: return "Sign-in"
        case .finished: return "Finished"
        case .failed: return "Failed"
        case .commandFinished: return "Command finished"
        case .notification: return "Notice"
        }
    }

    public var rank: Int {
        switch self {
        case .permission: return 0
        case .question: return 1
        case .auth: return 2
        case .failed: return 3
        case .finished: return 4
        case .commandFinished: return 5
        case .notification: return 6
        }
    }
}

public struct ActionOption: Codable, Equatable, Sendable {
    public var label: String
    /// Text typed into the session when chosen.
    public var keys: String
    public init(label: String, keys: String) {
        self.label = label
        self.keys = keys
    }
}

public struct ActionItem: Codable, Identifiable, Equatable, Sendable {
    public var id: ID
    public var sessionID: ID
    public var kind: ActionKind
    public var title: String
    public var detail: String
    public var options: [ActionOption]
    public var createdAt: Date

    public init(id: ID = newID(), sessionID: ID, kind: ActionKind, title: String, detail: String = "",
                options: [ActionOption] = [], createdAt: Date = Date()) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.title = title
        self.detail = detail
        self.options = options
        self.createdAt = createdAt
    }
}

// MARK: - Workspace

public struct Workspace: Codable, Equatable, Sendable {
    /// Saved under the names from when a context was called a realm, so earlier versions and a
    /// service still running one keep reading it.
    enum CodingKeys: String, CodingKey { case contexts = "realms", sessions, aliases, env, secrets, todos, activeContextID = "activeRealmID" }

    public var contexts: [WorkContext]
    public var sessions: [SessionSpec]
    public var aliases: [AliasEntry]
    public var env: [EnvEntry]
    public var secrets: [SecretEntry]
    public var todos: [TodoItem]
    public var activeContextID: ID?

    public init(contexts: [WorkContext] = [], sessions: [SessionSpec] = [], aliases: [AliasEntry] = [],
                env: [EnvEntry] = [], secrets: [SecretEntry] = [], todos: [TodoItem] = [], activeContextID: ID? = nil) {
        self.contexts = contexts
        self.sessions = sessions
        self.aliases = aliases
        self.env = env
        self.secrets = secrets
        self.todos = todos
        self.activeContextID = activeContextID
    }

    /// Reads workspaces saved by earlier and later versions too: missing lists are empty, and an
    /// entry that cannot be read is left out instead of failing the whole workspace.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contexts = try c.lossyArray(WorkContext.self, forKey: .contexts)
        sessions = try c.lossyArray(SessionSpec.self, forKey: .sessions)
        aliases = try c.lossyArray(AliasEntry.self, forKey: .aliases)
        env = try c.lossyArray(EnvEntry.self, forKey: .env)
        secrets = try c.lossyArray(SecretEntry.self, forKey: .secrets)
        todos = try c.lossyArray(TodoItem.self, forKey: .todos)
        activeContextID = try c.decodeIfPresent(ID.self, forKey: .activeContextID)
    }

    public static func starter() -> Workspace {
        let context = WorkContext(name: "Main")
        return Workspace(contexts: [context], activeContextID: context.id)
    }

    public func session(_ id: ID) -> SessionSpec? { sessions.first { $0.id == id } }
    public func context(_ id: ID?) -> WorkContext? { contexts.first { $0.id == id } }
    public func sessions(in contextID: ID) -> [SessionSpec] { sessions.filter { $0.contextID == contextID } }

    public var activeContext: WorkContext? { context(activeContextID) ?? contexts.first }

    /// Makes sure the document is internally consistent after loading or editing.
    public mutating func normalize() {
        if contexts.isEmpty { contexts = [WorkContext(name: "Main")] }
        let contextIDs = Set(contexts.map(\.id))
        sessions.removeAll { !contextIDs.contains($0.contextID) }
        if activeContextID == nil || !contextIDs.contains(activeContextID!) { activeContextID = contexts[0].id }
        for index in contexts.indices {
            let valid = Set(sessions(in: contexts[index].id).map(\.id))
            contexts[index].layout = contexts[index].layout?.pruned(keeping: valid)
            if let focused = contexts[index].focusedSessionID, !valid.contains(focused) {
                contexts[index].focusedSessionID = contexts[index].layout?.sessionIDs.first
            }
        }
        aliases.removeAll { $0.contextID != nil && !contextIDs.contains($0.contextID!) }
        env.removeAll { $0.contextID != nil && !contextIDs.contains($0.contextID!) }
        secrets.removeAll { $0.contextID != nil && !contextIDs.contains($0.contextID!) }
        for index in todos.indices {
            if let r = todos[index].contextID, !contextIDs.contains(r) { todos[index].contextID = nil }
            if let s = todos[index].sessionID, session(s) == nil { todos[index].sessionID = nil }
        }
    }

    /// Default name for a new session of a kind, unique inside its context.
    public func uniqueName(_ base: String, in contextID: ID) -> String {
        let taken = Set(sessions(in: contextID).map(\.name))
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}

public struct Snapshot: Codable, Equatable, Sendable {
    public var workspace: Workspace
    public var runtimes: [ID: SessionRuntime]
    public var actions: [ActionItem]
    public var revision: Int
    public var plan: PlanUsage?
    /// Set when the Keychain could not be read or written; shown in the secrets editor.
    public var secretsProblem: String?
    /// The aliases and variables in the user's `~/.zshrc`, Splashdown's block there.
    public var zshrc: ZshrcState
    /// Claude Code's folder for sessions whose context sets no `CLAUDE_CONFIG_DIR` of its own
    /// (`CLAUDE_CONFIG_DIR` from the service's environment, or `$HOME/.claude`).
    public var claudeHome: String?

    public init(workspace: Workspace = Workspace(), runtimes: [ID: SessionRuntime] = [:], actions: [ActionItem] = [], revision: Int = 0,
                plan: PlanUsage? = nil, secretsProblem: String? = nil, zshrc: ZshrcState = ZshrcState()) {
        self.zshrc = zshrc
        self.claudeHome = nil
        self.workspace = workspace
        self.runtimes = runtimes
        self.actions = actions
        self.revision = revision
        self.plan = plan
        self.secretsProblem = secretsProblem
    }

    public var sortedActions: [ActionItem] {
        actions.sorted { ($0.kind.rank, $0.createdAt) < ($1.kind.rank, $1.createdAt) }
    }

    /// Equal but for what no window shows: the revision and when each session last printed something.
    public func looksTheSame(as other: Snapshot) -> Bool {
        guard workspace == other.workspace, actions == other.actions, plan == other.plan,
              secretsProblem == other.secretsProblem, zshrc == other.zshrc, claudeHome == other.claudeHome,
              runtimes.count == other.runtimes.count else { return false }
        for (id, runtime) in runtimes {
            guard var theirs = other.runtimes[id] else { return false }
            theirs.lastActivity = runtime.lastActivity
            if theirs != runtime { return false }
        }
        return true
    }

    /// True when `new` differs only in what changes all the time while programs run: the time of the
    /// last output, token counts, CPU, the terminal's title and progress. Everything else (sessions,
    /// layouts, the inbox, and every other fact about a session) is shown at once. The window may hold
    /// routine changes back on battery.
    public func onlyRoutineChange(to new: Snapshot) -> Bool {
        guard workspace == new.workspace, actions == new.actions, plan == new.plan, secretsProblem == new.secretsProblem,
              zshrc == new.zshrc, claudeHome == new.claudeHome, Set(runtimes.keys) == Set(new.runtimes.keys) else { return false }
        for (id, before) in runtimes {
            guard var after = new.runtimes[id] else { return false }
            after.lastActivity = before.lastActivity
            after.usage = before.usage
            after.cpu = before.cpu
            after.title = before.title
            after.progress = before.progress
            if after != before { return false }
        }
        return true
    }
}

// MARK: - Decoding files from other versions

// Every key that has a default may be missing (see Lenient.swift). Encoding is synthesized.

extension SessionSpec {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        contextID = try c.decode(ID.self, forKey: .contextID)
        kind = try c.value(.kind, default: .shell)
        name = try c.value(.name, default: "")
        command = try c.decodeIfPresent(String.self, forKey: .command)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        agent = c.lenient(AgentKind.self, forKey: .agent)
        agentSessionID = try c.decodeIfPresent(String.self, forKey: .agentSessionID)
        autoStart = try c.value(.autoStart, default: true)
        autoRestart = try c.value(.autoRestart, default: false)
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        colorTag = try c.decodeIfPresent(String.self, forKey: .colorTag)
        createdAt = try c.value(.createdAt, default: Date())
        agentTitle = try c.decodeIfPresent(String.self, forKey: .agentTitle)
        withholdSecrets = try? c.decodeIfPresent(Bool.self, forKey: .withholdSecrets)
        startOver = (try? c.decodeIfPresent(Bool.self, forKey: .startOver)) ?? nil
    }
}

extension SessionRuntime {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        runState = try c.value(.runState, default: .starting)
        exitCode = try c.decodeIfPresent(Int.self, forKey: .exitCode)
        pid = try c.value(.pid, default: 0)
        title = try c.value(.title, default: "")
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        foregroundProcess = try c.value(.foregroundProcess, default: "")
        detectedAgent = c.lenient(AgentKind.self, forKey: .detectedAgent)
        agentState = try c.value(.agentState, default: .none)
        agentMessage = try c.value(.agentMessage, default: "")
        lastCommand = try c.value(.lastCommand, default: "")
        commandRunning = try c.value(.commandRunning, default: false)
        portOpen = try c.decodeIfPresent(Bool.self, forKey: .portOpen)
        detectedPort = try c.decodeIfPresent(Int.self, forKey: .detectedPort)
        unread = try c.value(.unread, default: false)
        lastActivity = try c.value(.lastActivity, default: Date())
        restartCount = try c.value(.restartCount, default: 0)
        progress = try c.decodeIfPresent(Int.self, forKey: .progress)
        restored = try c.value(.restored, default: false)
        gitBranch = try c.decodeIfPresent(String.self, forKey: .gitBranch)
        gitAhead = try c.decodeIfPresent(Int.self, forKey: .gitAhead)
        gitBehind = try c.decodeIfPresent(Int.self, forKey: .gitBehind)
        agentGitDir = try c.decodeIfPresent(String.self, forKey: .agentGitDir)
        agentSessionID = try c.decodeIfPresent(String.self, forKey: .agentSessionID)
        usage = c.lenient(TokenUsage.self, forKey: .usage)
        agentMode = c.lenient(AgentMode.self, forKey: .agentMode)
        awaitingInput = try c.decodeIfPresent(Bool.self, forKey: .awaitingInput)
        cpu = try c.decodeIfPresent(Int.self, forKey: .cpu)
        since = try c.decodeIfPresent(Date.self, forKey: .since)
        stateChangedAt = try? c.decodeIfPresent(Date.self, forKey: .stateChangedAt)
        brief = try? c.decodeIfPresent(SessionBrief.self, forKey: .brief)
        transcriptPath = try? c.decodeIfPresent(String.self, forKey: .transcriptPath)
        cols = try c.decodeIfPresent(Int.self, forKey: .cols)
        rows = try c.decodeIfPresent(Int.self, forKey: .rows)
    }
}

extension WorkContext {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        name = try c.value(.name, default: "")
        colorTag = try c.value(.colorTag, default: "aurora")
        rootDirectory = try c.decodeIfPresent(String.self, forKey: .rootDirectory)
        // A layout this version cannot read is rebuilt from the context's sessions.
        layout = c.lenient(PaneLayout.self, forKey: .layout)
        focusedSessionID = try c.decodeIfPresent(ID.self, forKey: .focusedSessionID)
        notes = try c.value(.notes, default: "")
        startPrompt = (try? c.decodeIfPresent(String.self, forKey: .startPrompt)) ?? nil
    }
}

extension AliasEntry {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        name = try c.value(.name, default: "")
        value = try c.value(.value, default: "")
        enabled = try c.value(.enabled, default: true)
        contextID = try c.decodeIfPresent(ID.self, forKey: .contextID)
        note = try c.value(.note, default: "")
        system = try c.value(.system, default: false) && contextID == nil
    }
}

extension EnvEntry {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        name = try c.value(.name, default: "")
        value = try c.value(.value, default: "")
        enabled = try c.value(.enabled, default: true)
        contextID = try c.decodeIfPresent(ID.self, forKey: .contextID)
        secret = try c.value(.secret, default: false)
        system = try c.value(.system, default: false) && contextID == nil
    }
}

extension SecretEntry {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        name = try c.value(.name, default: "")
        enabled = try c.value(.enabled, default: true)
        contextID = try c.decodeIfPresent(ID.self, forKey: .contextID)
        hasValue = try c.value(.hasValue, default: false)
    }
}

// MARK: - Where an alias, variable or secret applies

/// Where an alias, variable or secret applies: everywhere on the Mac, in every Splashdown session, or in one context.
public enum EntryScope: Equatable, Hashable, Sendable {
    case system
    case splashdown
    case context(ID)

    public init(system: Bool, contextID: ID?) {
        if let contextID { self = .context(contextID) } else { self = system ? .system : .splashdown }
    }

    public var system: Bool { self == .system }
    public var contextID: ID? { if case .context(let id) = self { return id } else { return nil } }
}

/// An alias, variable or secret: something with a scope.
public protocol Scoped {
    var contextID: ID? { get set }
    var system: Bool { get set }
}

extension Scoped {
    public var scope: EntryScope {
        get { EntryScope(system: system, contextID: contextID) }
        set {
            contextID = newValue.contextID
            system = newValue.system
        }
    }
}

extension AliasEntry: Scoped {}
extension EnvEntry: Scoped {}
extension SecretEntry: Scoped {}

extension TokenUsage {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.value(.input, default: 0)
        output = try c.value(.output, default: 0)
        cacheWrite = try c.value(.cacheWrite, default: 0)
        cacheRead = try c.value(.cacheRead, default: 0)
        messages = try c.value(.messages, default: 0)
        model = try c.value(.model, default: "")
        contextTokens = try c.value(.contextTokens, default: 0)
        contextWindow = try c.decodeIfPresent(Int.self, forKey: .contextWindow)
        contextPercent = try c.decodeIfPresent(Double.self, forKey: .contextPercent)
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
        apiSeconds = try c.decodeIfPresent(Double.self, forKey: .apiSeconds)
        weekPercent = try c.decodeIfPresent(Double.self, forKey: .weekPercent)
        updatedAt = try c.value(.updatedAt, default: Date())
        skills = try c.value(.skills, default: [:])
    }
}

extension UsageWindow {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usedPercent = try c.value(.usedPercent, default: 0)
        resetsAt = try c.decodeIfPresent(Date.self, forKey: .resetsAt)
        usedUSD = try c.decodeIfPresent(Double.self, forKey: .usedUSD)
        limitUSD = try c.decodeIfPresent(Double.self, forKey: .limitUSD)
    }
}

extension PlanUsage {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour = c.lenient(UsageWindow.self, forKey: .fiveHour)
        sevenDay = c.lenient(UsageWindow.self, forKey: .sevenDay)
        spendLimit = c.lenient(UsageWindow.self, forKey: .spendLimit)
        updatedAt = try c.value(.updatedAt, default: Date())
    }
}

extension TodoItem {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        title = try c.value(.title, default: "")
        notes = try c.value(.notes, default: "")
        done = try c.value(.done, default: false)
        contextID = try c.decodeIfPresent(ID.self, forKey: .contextID)
        sessionID = try c.decodeIfPresent(ID.self, forKey: .sessionID)
        priority = try c.value(.priority, default: .normal)
        createdAt = try c.value(.createdAt, default: Date())
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
    }
}

extension ActionOption {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.value(.label, default: "")
        keys = try c.value(.keys, default: "")
    }
}

extension ActionItem {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        sessionID = try c.decode(ID.self, forKey: .sessionID)
        kind = try c.value(.kind, default: .notification)
        title = try c.value(.title, default: "")
        detail = try c.value(.detail, default: "")
        options = try c.lossyArray(ActionOption.self, forKey: .options)
        createdAt = try c.value(.createdAt, default: Date())
    }
}

extension Snapshot {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.value(.workspace, default: Workspace())
        runtimes = try c.lossyDictionary(SessionRuntime.self, forKey: .runtimes)
        actions = try c.lossyArray(ActionItem.self, forKey: .actions)
        revision = try c.value(.revision, default: 0)
        plan = c.lenient(PlanUsage.self, forKey: .plan)
        secretsProblem = try c.decodeIfPresent(String.self, forKey: .secretsProblem)
        zshrc = c.lenient(ZshrcState.self, forKey: .zshrc) ?? ZshrcState()
        claudeHome = try c.decodeIfPresent(String.self, forKey: .claudeHome)
    }
}

/// The aliases and variables of Splashdown's block in the user's `~/.zshrc`: the file is where they
/// live, and Settings edits them there. Read from the file whenever it changes.
public struct ZshrcState: Codable, Equatable, Sendable {
    /// The file; nil when there is none to edit (a development build, or zsh not asked yet).
    public var path: String?
    /// The block's aliases and variables, all `system`.
    public var aliases: [AliasEntry]
    public var env: [EnvEntry]
    /// Changes whenever the file was changed by someone else (or the service started again): a list
    /// Settings made from another generation is not written, and Settings shows the file again.
    public var generation: Int
    /// Why the file cannot be edited, when it cannot.
    public var problem: String?

    public init(path: String? = nil, aliases: [AliasEntry] = [], env: [EnvEntry] = [], generation: Int = 0, problem: String? = nil) {
        self.path = path
        self.aliases = aliases
        self.env = env
        self.generation = generation
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        aliases = try c.lossyArray(AliasEntry.self, forKey: .aliases)
        env = try c.lossyArray(EnvEntry.self, forKey: .env)
        generation = try c.value(.generation, default: 0)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
    }
}

extension Snapshot {
    public func withClaude(home: String?) -> Snapshot {
        var copy = self
        copy.claudeHome = home
        return copy
    }
}

/// What changed between two snapshots: the sessions whose runtime state moved, and everything else
/// only when any of it did. The service sends this instead of the whole snapshot to clients that
/// asked for it, since most rounds only one session's state (its process, status, last output) moved.
public struct SnapshotChange: Codable, Equatable, Sendable {
    /// The revision this applies to; the receiver must hold exactly that one.
    public var base: Int
    public var revision: Int
    public var runtimes: [ID: SessionRuntime]
    public var removedRuntimes: [ID]
    /// The new snapshot without its runtimes, when anything outside the runtimes changed.
    public var rest: Snapshot?

    public init(from old: Snapshot, to new: Snapshot) {
        base = old.revision
        revision = new.revision
        runtimes = new.runtimes.filter { old.runtimes[$0.key] != $0.value }
        removedRuntimes = old.runtimes.keys.filter { new.runtimes[$0] == nil }.sorted()
        var outside = new
        outside.runtimes = [:]
        var before = old
        before.runtimes = [:]
        before.revision = new.revision
        rest = outside == before ? nil : outside
    }

    /// `old` with this change made, or nil when `old` is not the revision it was made from.
    public func applied(to old: Snapshot) -> Snapshot? {
        guard old.revision == base else { return nil }
        var new = rest ?? old
        var runtimes = old.runtimes
        for id in removedRuntimes { runtimes[id] = nil }
        runtimes.merge(self.runtimes) { $1 }
        new.runtimes = runtimes
        new.revision = revision
        return new
    }

    enum CodingKeys: String, CodingKey { case base, revision, runtimes, removedRuntimes, rest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        base = try c.decode(Int.self, forKey: .base)
        revision = try c.decode(Int.self, forKey: .revision)
        // Strict, unlike a whole snapshot: a runtime dropped here would leave the client's old one standing.
        // An unreadable change is ignored, and the next one no longer fits the client, which then connects again.
        runtimes = try c.decode([ID: SessionRuntime].self, forKey: .runtimes)
        removedRuntimes = try c.decodeIfPresent([ID].self, forKey: .removedRuntimes) ?? []
        rest = try c.decodeIfPresent(Snapshot.self, forKey: .rest)
    }
}
