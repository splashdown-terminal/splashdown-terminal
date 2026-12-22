import Foundation

// "Improve my workflow": what is known about how a context is used, the suggestions made from it,
// and the check of whether an applied suggestion helped. Everything here is plain code on plain
// values; the app gathers the facts and carries out the changes.

/// What one click on a suggestion does.
public enum SuggestionAction: Codable, Equatable, Sendable {
    /// Saves a prompt in the Prompt Manager.
    case savePrompt(title: String, body: String)
    /// Has Splashdown type a prompt when an agent of the context starts a new conversation.
    case startPrompt(contextID: ID, text: String)
    /// A session that begins a new conversation each time its agent finishes, with the start prompt.
    case startOver(sessionID: ID, contextID: ID, prompt: String)
    case renameSessions([ID: String])
    /// Puts text at the prompt of a session without sending it.
    case typeInSession(sessionID: ID, text: String)
    /// Adds lines to a CLAUDE.md, under a heading of Splashdown's own.
    case appendMemory(path: String, lines: [String])
    case createSkill(name: String, description: String, body: String, folder: String)
    /// Adds rules to `permissions.allow` of a Claude Code settings file.
    case allowRules(file: String, rules: [String])
    /// Adds names to `disabledMcpjsonServers` of a Claude Code settings file.
    case disableMCP(file: String, servers: [String])
    /// One of Splashdown's own settings: `notify-on-agent`, or `toolbar-show` with a button's name.
    case splashdownSetting(key: String, value: String)
    /// The "After each prompt" text of the Prompt Manager.
    case promptFooter(String)
    case addTodo(title: String, notes: String)
    case openURL(String)
    case copy(String)

    /// What will change, as the "Show change" view prints it.
    public var preview: String {
        switch self {
        case .savePrompt(let title, let body): return "A new prompt in the Prompt Manager, “\(title)”:\n\n\(body)"
        case .startPrompt(_, let text): return "Splashdown types this when an agent in this context starts a new conversation:\n\n\(text)\n\nChange or remove it in the context's settings."
        case .startOver(_, _, let prompt):
            return "When the agent in this session finishes, Splashdown ends it and starts a new conversation in the same tab, and types:\n\n\(prompt)\n\nThat text becomes the context's start prompt when it has none, so every agent session in this context gets it when it starts a new conversation.\n\nIt stops when the agent finishes twice within a minute, after 100 rounds with nobody typing, and with the session's Stop."
        case .renameSessions(let names): return names.values.sorted().map { "• \($0)" }.joined(separator: "\n")
        case .typeInSession(_, let text): return "Typed at the session's prompt, not sent:\n\n\(text)"
        case .appendMemory(let path, let lines): return "Added to \(path):\n\n\(WorkflowAdvisor.memoryHeading)\n" + lines.map { "- \($0)" }.joined(separator: "\n")
        case .createSkill(let name, let description, let body, let folder): return "A new skill, \(folder)/\(name)/SKILL.md\n\n\(description)\n\n\(body)"
        case .allowRules(let file, let rules): return "Added to permissions.allow in \(file):\n\n" + rules.joined(separator: "\n")
        case .disableMCP(let file, let servers): return "Added to disabledMcpjsonServers in \(file):\n\n" + servers.joined(separator: "\n")
        case .splashdownSetting(let key, let value): return key == "toolbar-show" ? "The \(ToolbarItem(configName: value)?.title ?? value) button is shown in the toolbar." : "\(key) = \(value) in Splashdown's settings."
        case .promptFooter(let text): return "“After each prompt” in the Prompt Manager:\n\n\(text)"
        case .addTodo(let title, let notes): return "A todo: \(title)\n\n\(notes)"
        case .openURL(let url): return "Opens \(url)"
        case .copy(let text): return "Copied:\n\n\(text)"
        }
    }

    /// The word on the button.
    public var verb: String {
        switch self {
        case .openURL: return "Open"
        case .copy: return "Copy"
        case .addTodo: return "Add to Todos"
        case .typeInSession: return "Type It"
        default: return "Apply"
        }
    }

    /// Whether Splashdown can take the change back.
    public var canUndo: Bool {
        switch self {
        case .openURL, .copy, .typeInSession: return false
        default: return true
        }
    }
}

/// A number a suggestion rests on, measured again after it was applied.
public struct SuggestionMetric: Codable, Equatable, Sendable {
    /// Which measurement (`WorkflowAdvisor.measure`), and of what.
    public var name: String
    public var subject: String
    public var value: Double
    /// How many cases the value is from.
    public var sample: Int

    public init(name: String, subject: String = "", value: Double, sample: Int) {
        self.name = name
        self.subject = subject
        self.value = value
        self.sample = sample
    }
}

public struct Suggestion: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Splashdown makes the change.
        case fix
        /// Only the user can change it.
        case habit
        /// Something Splashdown itself lacks.
        case idea
    }

    /// The same for the same finding every time, so a dismissed one stays dismissed.
    public var id: String
    /// Which detector made it; "Not for me" silences the detector.
    public var detector: String
    public var kind: Kind
    public var title: String
    /// One sentence with the number it rests on.
    public var why: String
    public var gain: String
    public var action: SuggestionAction?
    public var metric: SuggestionMetric?
    /// Larger comes first.
    public var weight: Double
    /// Written by Claude from the findings, not by a detector.
    public var fromClaude: Bool

    public init(id: String, detector: String, kind: Kind, title: String, why: String, gain: String = "", action: SuggestionAction? = nil,
                metric: SuggestionMetric? = nil, weight: Double = 1, fromClaude: Bool = false) {
        self.id = id
        self.detector = detector
        self.kind = kind
        self.title = title
        self.why = why
        self.gain = gain
        self.action = action
        self.metric = metric
        self.weight = weight
        self.fromClaude = fromClaude
    }
}

/// What is known about one context when suggestions are made.
public struct WorkflowFacts: Sendable {
    public struct Session: Equatable, Sendable {
        public var id: ID
        public var name: String
        public var isAgent: Bool
        public var agent: String?
        public var folder: String?
        public var contextPercent: Double?
        public var working: Bool
        public var startOver: Bool
        public init(id: ID, name: String, isAgent: Bool = true, agent: String? = "claude", folder: String? = nil, contextPercent: Double? = nil,
                    working: Bool = false, startOver: Bool = false) {
            self.id = id
            self.name = name
            self.isAgent = isAgent
            self.agent = agent
            self.folder = folder
            self.contextPercent = contextPercent
            self.working = working
            self.startOver = startOver
        }
    }

    public struct MCPServer: Equatable, Sendable {
        public var name: String
        /// The settings file where it can be switched off for its project; nil when only `/mcp` can.
        public var settingsFile: String?
        public init(name: String, settingsFile: String? = nil) {
            self.name = name
            self.settingsFile = settingsFile
        }
    }

    public var contextID: ID
    public var contextName: String
    public var startPrompt: String
    /// What the service counted for the sessions of this context.
    public var days: [WorkflowSessionDay] = []
    public var sessions: [Session] = []
    /// The prompts typed in this context, from Splashdown's own log.
    public var prompts: [PromptRecord] = []
    public var userMemoryPath: String = ""
    public var userMemoryExists = true
    /// Project folders worked in, and whether each has a CLAUDE.md.
    public var projectMemory: [String: Bool] = [:]
    public var mcpServers: [MCPServer] = []
    public var allowRules: Set<String> = []
    /// The settings file new allow rules go in.
    public var userSettingsFile: String = ""
    public var skillsFolder: String = ""
    public var skillNames: Set<String> = []
    /// Fingerprints (`WorkflowAdvisor.print`) of the prompts already in the Prompt Manager.
    public var savedPrompts: Set<String> = []
    public var promptFooter: String = ""
    /// Times a prompt went out from the Prompt Manager.
    public var promptManagerUses = 0
    public var notifyOnAgent = true
    public var inboxShown = true
    public var now: Date

    public init(contextID: ID, contextName: String, startPrompt: String = "", now: Date = Date()) {
        self.contextID = contextID
        self.contextName = contextName
        self.startPrompt = startPrompt
        self.now = now
    }
}

public enum WorkflowAdvisor {
    public static let memoryHeading = "## Standing instructions (added by Splashdown)"
    /// How far back a pattern is looked for.
    public static let window: TimeInterval = 30 * 86_400
    /// Shell commands that only look: what may be allowed without asking, as a rule for the command
    /// with any arguments, in the settings for every project. Nothing is here that can delete, run
    /// something else or read a file's contents when given the right argument (`find -delete`,
    /// `sort -o`, `rg --pre`, `make`, `npm run`, `swift test`, `gh pr merge`, `git branch -D`, `cat ~/.ssh/…`).
    static let safeCommands: Set<String> = [
        "git status", "git diff", "git log", "git show", "git blame", "git rev-parse", "git ls-files",
        "ls", "pwd", "wc", "which", "file", "stat", "du", "df", "diff",
    ]

    // MARK: Text

    /// What two prompts that say the same thing have in common, whatever their length.
    public static func print(_ text: String) -> String {
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return SavedPrompt.fingerprint(words.joined(separator: " "))
    }

    /// A prompt in a few words, for a title or a session name.
    public static func short(_ text: String, words limit: Int = 5, characters: Int = 32) -> String {
        var out = ""
        for word in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).prefix(limit) {
            let next = out.isEmpty ? String(word) : out + " " + word
            if next.count > characters { break }
            out = next
        }
        if out.isEmpty { out = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(characters)) }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?\"'`“”"))
    }

    static func plural(_ count: Int, _ one: String, _ many: String? = nil) -> String {
        count == 1 ? "1 \(one)" : "\(count) \(many ?? one + "s")"
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds.rounded())) s" }
        if seconds < 5400 { return "\(Int((seconds / 60).rounded())) min" }
        return String(format: "%.1f h", seconds / 3600)
    }

    static func skillName(from text: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        let words = text.lowercased().split(whereSeparator: { !($0.unicodeScalars.allSatisfy(allowed.contains)) }).prefix(3)
        let name = words.joined(separator: "-")
        return String(name.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    // MARK: Suggestions

    /// Every suggestion the facts give, the most worthwhile first.
    public static func suggestions(_ facts: WorkflowFacts) -> [Suggestion] {
        var all: [Suggestion] = []
        all += repeatedPrompts(facts)
        all += repeatedLines(facts)
        all += outOfRoom(facts)
        all += fullContext(facts)
        all += names(facts)
        all += projectMemory(facts)
        all += unusedServers(facts)
        all += permissions(facts)
        all += waiting(facts)
        all += sameFolder(facts)
        all += gitButtons(facts)
        all += documentation(facts)
        var seen = Set<String>(), perDetector: [String: Int] = [:]
        // The strongest two of a kind: five cards saying the same sort of thing are one card too many, four times.
        return all.filter { seen.insert($0.id).inserted }.sorted { ($0.weight, $1.id) > ($1.weight, $0.id) }.filter {
            perDetector[$0.detector, default: 0] += 1
            return perDetector[$0.detector]! <= 2
        }
    }

    static func recent(_ facts: WorkflowFacts) -> [PromptRecord] {
        let from = facts.now.addingTimeInterval(-window)
        return facts.prompts.filter { $0.date >= from && $0.auto != true && WorkflowTally.isTyped($0.text) }
    }

    static func recentDays(_ facts: WorkflowFacts, days: Int = 14) -> [WorkflowSessionDay] {
        let from = WorkflowTally.day(facts.now.addingTimeInterval(-Double(days) * 86_400))
        return facts.days.filter { $0.day >= from }
    }

    /// The conversations in the log, each with its prompts in order.
    static func conversations(_ prompts: [PromptRecord]) -> [[PromptRecord]] {
        var byID: [String: [PromptRecord]] = [:]
        for prompt in prompts { byID[prompt.agentSessionID ?? prompt.sessionID ?? "", default: []].append(prompt) }
        return byID.values.map { $0.sorted { $0.date < $1.date } }
    }

    /// The same prompt typed again and again: run it by itself, or keep it at hand.
    static func repeatedPrompts(_ facts: WorkflowFacts) -> [Suggestion] {
        let prompts = recent(facts)
        let talks = conversations(prompts)
        var groups: [String: [PromptRecord]] = [:]
        for prompt in prompts { groups[print(prompt.text), default: []].append(prompt) }
        var out: [Suggestion] = []
        for (print, same) in groups where same.count >= 3 {
            let text = same[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let sessions = Set(same.compactMap(\.sessionID)).count
            guard sessions >= 2 || Set(same.compactMap(\.agentSessionID)).count >= 3 else { continue }
            let openers = talks.filter { $0.first.map { WorkflowAdvisor.print($0.text) } == print }.count
            let label = "“\(short(text))”"
            if openers >= 3, talks.count >= 3 {
                guard print != WorkflowAdvisor.print(facts.startPrompt) else { continue }
                let metric = SuggestionMetric(name: "opener", subject: print, value: Double(openers) / Double(talks.count), sample: talks.count)
                out.append(Suggestion(id: "start:\(facts.contextID):\(print)", detector: "start-prompt", kind: .fix,
                                      title: "Start sessions with \(label) by themselves",
                                      why: "It opened \(openers) of your last \(talks.count) conversations in this context.",
                                      gain: "\(openers) prompts not typed", action: .startPrompt(contextID: facts.contextID, text: text),
                                      metric: metric, weight: 60 + Double(openers)))
            } else if text.count >= 25, !facts.savedPrompts.contains(print) {
                let lines = text.split(separator: "\n").count
                if lines >= 3, text.count >= 200 {
                    let name = skillName(from: text)
                    guard SkillCatalog.nameProblem(name) == nil, !facts.skillNames.contains(name), !facts.skillsFolder.isEmpty else { continue }
                    out.append(Suggestion(id: "skill:\(print)", detector: "repeated-skill", kind: .fix, title: "Make /\(name) a skill",
                                          why: "You typed the same \(lines)-line instruction \(same.count) times in \(plural(sessions, "session")).",
                                          gain: "\(text.count * same.count) characters not typed",
                                          action: .createSkill(name: name, description: "\(short(text, words: 12, characters: 90)). Use when asked to do this.", body: text, folder: facts.skillsFolder),
                                          weight: 40 + Double(same.count)))
                } else {
                    out.append(Suggestion(id: "save:\(print)", detector: "repeated-prompt", kind: .fix, title: "Keep \(label) in the Prompt Manager",
                                          why: "You typed it \(same.count) times in \(plural(sessions, "session")).",
                                          gain: "Drag it onto a session instead", action: .savePrompt(title: short(text), body: text),
                                          weight: 30 + Double(same.count)))
                }
            }
        }
        return out
    }

    /// Whether a line reads as an instruction in words, not as markup, data or code that was pasted along.
    public static func isInstruction(_ line: String) -> Bool {
        guard line.count >= 20, line.count <= 200, let first = line.first, first.isLetter else { return false }
        if line.hasSuffix(">") || line.hasSuffix("{") || line.hasSuffix(";") || line.contains("\": ") || line.contains("://") || line.contains("</") { return false }
        let words = line.split(separator: " ")
        guard words.count >= 4 else { return false }
        let plain = line.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }.count
        return Double(plain) / Double(line.unicodeScalars.count) >= 0.85
    }

    /// One instruction that rides along in many different prompts belongs in CLAUDE.md.
    static func repeatedLines(_ facts: WorkflowFacts) -> [Suggestion] {
        let prompts = recent(facts)
        var seenIn: [String: (line: String, prompts: Set<String>, sessions: Set<String>)] = [:]
        for prompt in prompts {
            let whole = print(prompt.text)
            let lines = prompt.text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t-•*")) }
            guard lines.count >= 2 else { continue }
            for line in Set(lines) where isInstruction(line) {
                let key = print(line)
                var entry = seenIn[key] ?? (line, [], [])
                entry.prompts.insert(whole)
                entry.sessions.insert(prompt.sessionID ?? "")
                seenIn[key] = entry
            }
        }
        var out: [Suggestion] = []
        for (key, entry) in seenIn where entry.prompts.count >= 4 && entry.sessions.count >= 2 {
            let why = "The line “\(short(entry.line, words: 8, characters: 60))” came with \(entry.prompts.count) different prompts."
            if facts.promptManagerUses >= 3, facts.promptFooter.isEmpty {
                out.append(Suggestion(id: "footer:\(key)", detector: "repeated-line", kind: .fix, title: "Add it after each prompt by itself", why: why,
                                      gain: "\(entry.prompts.count) lines not typed", action: .promptFooter(entry.line), weight: 34 + Double(entry.prompts.count)))
            } else {
                // Typed in one project only: that project's own personal file. Else the one for every project.
                let roots = Set(entry.sessions.map { id in facts.sessions.first { $0.id == id }?.folder ?? "" })
                let path = roots.count == 1 && !(roots.first ?? "").isEmpty ? roots.first! + "/CLAUDE.local.md" : facts.userMemoryPath
                guard !path.isEmpty else { continue }
                out.append(Suggestion(id: "memory:\(key)", detector: "repeated-line", kind: .fix, title: "Say it once, in \((path as NSString).lastPathComponent)", why: why,
                                      gain: "\(entry.prompts.count) lines not typed", action: .appendMemory(path: path, lines: [entry.line]),
                                      weight: 34 + Double(entry.prompts.count)))
            }
        }
        return out
    }

    /// Conversations that ran out of room and were summarised.
    static func outOfRoom(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts)
        let hit = days.filter { $0.compactions >= 2 }
        let total = hit.reduce(0) { $0 + $1.compactions }
        guard total >= 3 else { return [] }
        let active = days.filter { $0.prompts > 0 || ($0.seconds["working"] ?? 0) > 0 }
        let metric = SuggestionMetric(name: "compactions", value: Double(days.reduce(0) { $0 + $1.compactions }) / Double(max(1, active.count)), sample: active.count)
        // A job that runs alone: summarised again and again with nobody typing.
        if let alone = hit.filter({ $0.mostCompactionsUnattended >= 3 }).max(by: { $0.mostCompactionsUnattended < $1.mostCompactionsUnattended }),
           let session = facts.sessions.first(where: { $0.id == alone.sessionID && $0.isAgent && !$0.startOver }) {
            let opener = alone.firstPromptPrint.flatMap { print in facts.prompts.first { WorkflowTally.print(of: $0.text) == print }?.text }
            let prompt = (facts.startPrompt.isEmpty ? opener ?? "" : facts.startPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty {
                return [Suggestion(id: "startover:\(session.id)", detector: "start-over", kind: .fix, title: "A fresh conversation for each job in “\(session.name)”",
                                   why: "It was summarised \(alone.mostCompactionsUnattended) times in a row with nobody typing; each summary drops detail.",
                                   gain: "No summaries", action: .startOver(sessionID: session.id, contextID: facts.contextID, prompt: prompt),
                                   metric: metric, weight: 70 + Double(alone.mostCompactionsUnattended))]
            }
        }
        return [Suggestion(id: "room:\(facts.contextID)", detector: "out-of-room", kind: .habit, title: "Give each task its own session",
                           why: "\(plural(Set(hit.map(\.sessionID)).count, "session")) ran out of room \(total) times in two weeks; each summary drops detail.",
                           gain: "Type /clear between tasks", metric: metric, weight: 45 + Double(total))]
    }

    /// A conversation that is nearly full right now.
    static func fullContext(_ facts: WorkflowFacts) -> [Suggestion] {
        guard let fullest = facts.sessions.filter({ $0.isAgent && !$0.working && ($0.contextPercent ?? 0) >= 70 }).max(by: { ($0.contextPercent ?? 0) < ($1.contextPercent ?? 0) }) else { return [] }
        let percent = Int((fullest.contextPercent ?? 0).rounded())
        return [Suggestion(id: "full:\(fullest.id):\(percent / 10)", detector: "full-context", kind: .fix, title: "“\(fullest.name)” is \(percent) % full",
                           why: "At 100 % Claude summarises on its own and chooses what to drop. Now you can say what to keep.",
                           gain: "A summary on your terms", action: .typeInSession(sessionID: fullest.id, text: "/compact keep the current task, the files in play and the decisions made"),
                           weight: 50 + Double(percent) / 10)]
    }

    /// Sessions still called what they were born as.
    static func names(_ facts: WorkflowFacts) -> [Suggestion] {
        let prompts = recent(facts)
        var names: [ID: String] = [:]
        var typedIn: [String: Set<String>] = [:]
        for prompt in prompts { typedIn[print(prompt.text), default: []].insert(prompt.sessionID ?? "") }
        var taken = Set(facts.sessions.map { $0.name.lowercased() })
        for session in facts.sessions where session.isAgent && isDefaultName(session.name, agent: session.agent) {
            // The first prompt that says what this session is for: not one typed in other sessions too.
            guard let first = prompts.filter({ $0.sessionID == session.id && (typedIn[print($0.text)]?.count ?? 0) <= 1 && $0.text.count >= 8 })
                .min(by: { $0.date < $1.date }) else { continue }
            let name = short(first.text, words: 4, characters: 28)
            guard name.count >= 3, taken.insert(name.lowercased()).inserted else { continue }
            names[session.id] = name
        }
        guard names.count >= 2 else { return [] }
        let key = names.keys.sorted().joined(separator: ",")
        return [Suggestion(id: "names:\(print(key))", detector: "names", kind: .fix, title: "Name \(names.count) sessions after what they do",
                           why: "\(names.count) agent sessions here are still called “\(facts.sessions.first { names[$0.id] != nil }?.name ?? "Claude")”.",
                           gain: "Find the right one at a glance", action: .renameSessions(names), weight: 25 + Double(names.count))]
    }

    public static func isDefaultName(_ name: String, agent: String?) -> Bool {
        var words = name.lowercased().split(separator: " ").map(String.init)
        if let last = words.last, Int(last) != nil { words.removeLast() }
        let base = words.joined(separator: " ")
        return ["claude", "claude code", "codex", "gemini", "agent", "session", "shell", agent?.lowercased() ?? "agent"].contains(base)
    }

    /// A project worked in without a CLAUDE.md.
    static func projectMemory(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts, days: 30)
        var out: [Suggestion] = []
        for (folder, has) in facts.projectMemory where !has {
            let here = days.filter { $0.folder == folder || $0.workFolder == folder }
            let prompts = here.reduce(0) { $0 + $1.prompts }
            guard prompts >= 5, let session = facts.sessions.first(where: { $0.isAgent && $0.folder == folder && !$0.working }) else { continue }
            let name = (folder as NSString).lastPathComponent
            out.append(Suggestion(id: "init:\(folder)", detector: "project-memory", kind: .fix, title: "Let Claude write a CLAUDE.md for \(name)",
                                  why: "\(prompts) prompts in \(name), which has none: every conversation starts by finding out how the project works.",
                                  gain: "Faster starts", action: .typeInSession(sessionID: session.id, text: "/init"), weight: 28 + min(20, Double(prompts) / 5)))
        }
        return out
    }

    static func serverKey(_ name: String) -> String {
        String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }

    /// MCP servers that are set up and never called: their tool lists ride along in every request.
    static func unusedServers(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts, days: 30)
        let calls = days.reduce(0) { $0 + $1.toolCalls }
        guard calls >= 100, Set(days.map(\.day)).count >= 3, !facts.mcpServers.isEmpty else { return [] }
        var used = Set<String>()
        for day in days { for tool in day.tools.keys where tool.hasPrefix("mcp__") { used.insert(String(tool.dropFirst(5).components(separatedBy: "__").first ?? "")) } }
        let unused = facts.mcpServers.filter { !used.contains(serverKey($0.name)) && !used.contains($0.name) }
        guard !unused.isEmpty else { return [] }
        let why = "\(unused.map(\.name).prefix(4).joined(separator: ", ")) \(unused.count == 1 ? "was" : "were") not called once in \(calls) tool calls."
        let byFile = Dictionary(grouping: unused.filter { $0.settingsFile != nil }, by: { $0.settingsFile! })
        if let (file, servers) = byFile.max(by: { $0.value.count < $1.value.count }) {
            return [Suggestion(id: "mcp:\(file):\(servers.map(\.name).sorted().joined(separator: ","))", detector: "unused-mcp", kind: .fix,
                               title: "Switch off \(plural(servers.count, "MCP server")) nobody calls", why: why, gain: "Less in every request",
                               action: .disableMCP(file: file, servers: servers.map(\.name).sorted()), weight: 32 + Double(servers.count))]
        }
        guard let session = facts.sessions.first(where: { $0.isAgent && !$0.working }) else { return [] }
        return [Suggestion(id: "mcp-menu:\(unused.map(\.name).sorted().joined(separator: ","))", detector: "unused-mcp", kind: .fix,
                           title: "Switch off \(plural(unused.count, "MCP server")) nobody calls", why: why, gain: "Less in every request",
                           action: .typeInSession(sessionID: session.id, text: "/mcp"), weight: 30 + Double(unused.count))]
    }

    /// The rule that would have answered a permission request: nil when the command is not one to allow unseen.
    public static func allowRule(for key: String) -> String? {
        guard key.hasPrefix("Bash("), key.hasSuffix(")") else { return nil }
        let command = String(key.dropFirst(5).dropLast())
        let program = String(command.split(separator: " ").first ?? "")
        if safeCommands.contains(command) { return "Bash(\(command) *)" }
        if safeCommands.contains(program) { return "Bash(\(program) *)" }
        return nil
    }

    /// Being asked the same harmless thing again and again.
    static func permissions(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts)
        var asked: [String: Int] = [:]
        for day in days { asked.merge(day.asked, uniquingKeysWith: +) }
        let total = days.reduce(0) { $0 + $1.permissionsAsked }, calls = days.reduce(0) { $0 + $1.toolCalls }
        let metric = SuggestionMetric(name: "asks", value: 100 * Double(total) / Double(max(1, calls)), sample: calls)
        var rules: [String: Int] = [:]
        for (key, count) in asked { if let rule = allowRule(for: key), !facts.allowRules.contains(rule) { rules[rule, default: 0] += count } }
        let wanted = rules.filter { $0.value >= 4 }
        let saved = wanted.values.reduce(0, +)
        if saved >= 5, !facts.userSettingsFile.isEmpty {
            let list = wanted.keys.sorted()
            return [Suggestion(id: "allow:\(list.joined(separator: ","))", detector: "permissions", kind: .fix, title: "Stop being asked about \(plural(list.count, "safe command"))",
                               why: "You were asked \(saved) times in two weeks for commands that only look and change nothing.", gain: "\(saved) questions fewer",
                               action: .allowRules(file: facts.userSettingsFile, rules: list), metric: metric, weight: 38 + min(20, Double(saved) / 2))]
        }
        if total >= 20, let session = facts.sessions.first(where: { $0.isAgent && !$0.working }) {
            return [Suggestion(id: "asks:\(facts.contextID)", detector: "permissions", kind: .fix, title: "Let Claude propose what to allow",
                               why: "You were asked for permission \(total) times in two weeks.", gain: "Fewer interruptions",
                               action: .typeInSession(sessionID: session.id, text: "/fewer-permission-prompts"), metric: metric, weight: 26 + min(15, Double(total) / 5))]
        }
        return []
    }

    /// Agents that sit and wait for an answer.
    static func waiting(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts, days: 7)
        let waits = days.reduce(0) { $0 + $1.waits }
        let seconds = days.reduce(0.0) { $0 + ($1.seconds["waiting"] ?? 0) }
        let longest = days.map(\.longestWait).max() ?? 0
        guard waits >= 5, seconds / Double(waits) >= 180 || longest >= 900 else { return [] }
        let metric = SuggestionMetric(name: "wait", value: seconds / Double(waits), sample: waits)
        let why = "Agents waited \(duration(seconds)) for you this week over \(waits) questions; the longest \(duration(longest))."
        if !facts.notifyOnAgent {
            return [Suggestion(id: "wait-notify", detector: "waiting", kind: .fix, title: "Be told when an agent needs you", why: why, gain: "Answers sooner",
                               action: .splashdownSetting(key: "notify-on-agent", value: "true"), metric: metric, weight: 55)]
        }
        if !facts.inboxShown {
            return [Suggestion(id: "wait-inbox", detector: "waiting", kind: .fix, title: "Show the Inbox in the toolbar", why: why, gain: "Every waiting agent in one list",
                               action: .splashdownSetting(key: "toolbar-show", value: "inbox"), metric: metric, weight: 52)]
        }
        return [Suggestion(id: "wait-habit:\(facts.contextID)", detector: "waiting", kind: .habit, title: "Answer waiting agents first", why: why,
                           gain: "⇧⌘U goes to the next one that needs you", metric: metric, weight: 35)]
    }

    /// Several agents working in one checkout at once.
    static func sameFolder(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts).filter { $0.peakWorkingInFolder >= 2 }
        let when = Set(days.map(\.day)).count
        guard when >= 2 else { return [] }
        let most = days.map(\.peakWorkingInFolder).max() ?? 2
        return [
            Suggestion(id: "worktree:\(facts.contextID)", detector: "same-folder", kind: .habit, title: "Give parallel agents a worktree each",
                       why: "On \(when) days up to \(most) agents worked in the same folder at once, where their edits can collide.",
                       gain: "Start the next one with claude --worktree", action: .copy("claude --worktree "), weight: 33 + Double(when)),
            Suggestion(id: "idea-worktree", detector: "same-folder", kind: .idea, title: "New session in its own worktree",
                       why: "Splashdown could make the worktree when a second agent starts in a folder; it happened on \(when) days here.",
                       action: .addTodo(title: "Splashdown: new agent session in its own worktree", notes: "Suggested by Improve my workflow: on \(when) days up to \(most) agents worked in the same folder at once."),
                       weight: 8),
        ]
    }

    /// Typing what a button does.
    static func gitButtons(_ facts: WorkflowFacts) -> [Suggestion] {
        let phrases: Set<String> = ["push", "push to main", "commit", "commit and push", "merge to main", "main", "commit & push", "pusha", "pusha till main"]
        let typed = recent(facts).filter { phrases.contains($0.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard typed.count >= 4 else { return [] }
        return [Suggestion(id: "git-buttons:\(facts.contextID)", detector: "git-buttons", kind: .habit, title: "Use Commit & Push in the sidebar",
                           why: "You typed “\(typed[0].text.trimmingCharacters(in: .whitespacesAndNewlines))” and the like \(typed.count) times; each is a turn for the agent.",
                           gain: "One click, no tokens", weight: 22 + Double(typed.count))]
    }

    /// Looking documentation up on the web again and again.
    static func documentation(_ facts: WorkflowFacts) -> [Suggestion] {
        let days = recentDays(facts)
        let lookups = days.reduce(0) { $0 + ($1.tools["WebFetch"] ?? 0) + ($1.tools["WebSearch"] ?? 0) }
        guard lookups >= 30, !facts.mcpServers.contains(where: { $0.name.lowercased().contains("context7") }) else { return [] }
        return [Suggestion(id: "repo-context7", detector: "documentation", kind: .habit, title: "Give Claude current library docs",
                           why: "Claude searched or fetched the web \(lookups) times in two weeks. Context7 (MIT, by Upstash) serves versioned documentation over MCP.",
                           gain: "Read it before installing", action: .openURL("https://github.com/upstash/context7"), weight: 18)]
    }

    // MARK: Did it help

    public enum Outcome: Equatable, Sendable {
        /// Too little has happened since to tell.
        case tooEarly(have: Int, need: Int)
        case better(now: SuggestionMetric)
        case same(now: SuggestionMetric)
    }

    /// How many cases a measurement needs before it says anything.
    public static func sampleNeeded(_ name: String) -> Int {
        switch name {
        case "asks": return 150
        default: return 5
        }
    }

    /// The same measurement as `baseline`, on what happened after `since`.
    public static func measure(_ baseline: SuggestionMetric, facts: WorkflowFacts, since: Date) -> SuggestionMetric {
        let day = WorkflowTally.day(since)
        let days = facts.days.filter { $0.day > day }
        switch baseline.name {
        case "opener":
            let talks = conversations(facts.prompts.filter { $0.date > since })
            let typed = talks.filter { $0.first.map { $0.auto != true && print($0.text) == baseline.subject } ?? false }.count
            return SuggestionMetric(name: baseline.name, subject: baseline.subject, value: Double(typed) / Double(max(1, talks.count)), sample: talks.count)
        case "compactions":
            let active = days.filter { $0.prompts > 0 || ($0.seconds["working"] ?? 0) > 0 }
            return SuggestionMetric(name: baseline.name, value: Double(days.reduce(0) { $0 + $1.compactions }) / Double(max(1, active.count)), sample: active.count)
        case "asks":
            let calls = days.reduce(0) { $0 + $1.toolCalls }
            return SuggestionMetric(name: baseline.name, value: 100 * Double(days.reduce(0) { $0 + $1.permissionsAsked }) / Double(max(1, calls)), sample: calls)
        case "wait":
            let waits = days.reduce(0) { $0 + $1.waits }
            return SuggestionMetric(name: baseline.name, value: days.reduce(0.0) { $0 + ($1.seconds["waiting"] ?? 0) } / Double(max(1, waits)), sample: waits)
        default:
            return SuggestionMetric(name: baseline.name, subject: baseline.subject, value: baseline.value, sample: 0)
        }
    }

    public static func outcome(_ baseline: SuggestionMetric, facts: WorkflowFacts, since: Date) -> Outcome {
        let now = measure(baseline, facts: facts, since: since)
        let need = sampleNeeded(baseline.name)
        if now.sample < need { return .tooEarly(have: now.sample, need: need) }
        return now.value <= baseline.value * 0.7 ? .better(now: now) : .same(now: now)
    }

    /// A measurement in words: "in 0 of 12 conversations".
    public static func describe(_ metric: SuggestionMetric) -> String {
        switch metric.name {
        case "opener": return "typed first in \(Int((metric.value * Double(metric.sample)).rounded())) of \(metric.sample) conversations"
        case "compactions": return String(format: "%.1f summaries per session and day", metric.value)
        case "asks": return String(format: "%.1f questions per 100 tool calls", metric.value)
        case "wait": return "\(duration(metric.value)) per question"
        default: return ""
        }
    }

    // MARK: Asking Claude

    /// Takes out what should not leave the Mac: the values given (secrets), strings shaped like keys
    /// and tokens, e-mail addresses, and the user's home folder.
    public static func redact(_ text: String, secrets: [String] = [], home: String = NSHomeDirectory(), limit: Int = 2000) -> String {
        // Cut first: nothing longer is ever sent, and a megabyte of pasted data is not searched for patterns.
        var out = String(text.prefix(limit))
        for secret in secrets where secret.count >= 6 { out = out.replacingOccurrences(of: secret, with: "[secret]") }
        if home.count > 1 { out = out.replacingOccurrences(of: home, with: "~") }
        let patterns = [
            #"(?i)bearer\s+[A-Za-z0-9._~+/=\-]{8,}"#, #"[a-z][a-z0-9+.\-]*://[^\s/:@]+:[^\s/@]+@"#,
            #"sk-[A-Za-z0-9_\-]{16,}"#, #"(sk|pk|rk)_(live|test)_[A-Za-z0-9]{10,}"#, #"glpat-[A-Za-z0-9_\-]{16,}"#, #"npm_[A-Za-z0-9]{20,}"#, #"hf_[A-Za-z0-9]{20,}"#,
            #"gh[pousr]_[A-Za-z0-9]{20,}"#, #"github_pat_[A-Za-z0-9_]{20,}"#, #"xox[abprs]-[A-Za-z0-9\-]{10,}"#,
            #"AKIA[0-9A-Z]{16}"#, #"AIza[0-9A-Za-z_\-]{30,}"#, #"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{6,}"#,
            #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
            #"(?i)(password|passwd|secret|token|api[_\-]?key|credential)[A-Za-z0-9_\-]{0,40}(\s*[:=]\s*|\s+is\s+)["']?[^\s"']{6,}"#,
            #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#,
            #"\b[A-Fa-f0-9]{32,}\b"#, #"\b[A-Za-z0-9+/]{40,}={0,2}"#,
            #"[A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9.\-]{1,255}\.[A-Za-z]{2,}"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "[redacted]")
        }
        return out
    }

    /// What is sent to Claude: the numbers, the findings, and the prompts they point at, cleaned. Shown to the user first.
    public static func digest(_ facts: WorkflowFacts, findings: [Suggestion], secrets: [String] = [], home: String = NSHomeDirectory()) -> String {
        let days = recentDays(facts)
        let prompts = recent(facts)
        func clean(_ text: String) -> String { String(redact(text, secrets: secrets, home: home).prefix(300)) }
        var groups: [String: [PromptRecord]] = [:]
        for prompt in prompts { groups[print(prompt.text), default: []].append(prompt) }
        let repeated = groups.values.filter { $0.count >= 2 }.sorted { $0.count > $1.count }.prefix(8)
            .map { ["times": $0.count, "text": clean($0[0].text)] as [String: Any] }
        let lengths = prompts.map(\.text.count).sorted()
        var tools: [String: Int] = [:], modes: [String: Int] = [:]
        for day in days { tools.merge(day.tools, uniquingKeysWith: +); modes.merge(day.modes, uniquingKeysWith: +) }
        let numbers: [String: Any] = [
            "days_measured": Set(days.map(\.day)).count,
            "sessions": Set(days.map(\.sessionID)).count,
            "prompts": days.reduce(0) { $0 + $1.prompts },
            "median_prompt_characters": lengths.isEmpty ? 0 : lengths[lengths.count / 2],
            "prompts_under_40_characters": days.reduce(0) { $0 + $1.shortPrompts },
            "tool_calls": days.reduce(0) { $0 + $1.toolCalls },
            "permission_questions": days.reduce(0) { $0 + $1.permissionsAsked },
            "times_out_of_room": days.reduce(0) { $0 + $1.compactions },
            "questions_agents_waited_on": days.reduce(0) { $0 + $1.waits },
            "minutes_agents_waited": Int(days.reduce(0.0) { $0 + ($1.seconds["waiting"] ?? 0) } / 60),
            "minutes_agents_worked": Int(days.reduce(0.0) { $0 + ($1.seconds["working"] ?? 0) } / 60),
            "permission_modes_at_prompts": modes,
            "top_tools": Dictionary(uniqueKeysWithValues: tools.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) }),
            "has_personal_claude_md": facts.userMemoryExists,
            "projects_without_claude_md": facts.projectMemory.filter { !$0.value }.count,
            "skills": facts.skillNames.count,
            "mcp_servers": facts.mcpServers.count,
        ]
        let object: [String: Any] = [
            "context": clean(facts.contextName),
            "numbers": numbers,
            "already_suggested": findings.map { ["title": clean($0.title), "why": clean($0.why)] },
            "repeated_prompts": Array(repeated),
            "recent_prompts": Array(Set(prompts.suffix(40).map { clean($0.text) })).sorted().prefix(15).map { $0 },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public static let claudeInstructions = """
    You are a workflow coach inside the Splashdown terminal. Below, as JSON, is what was measured about how one developer works with Claude Code in one context, what Splashdown has already suggested, and some of their prompts.
    Return at most three further suggestions that the data supports. Rules:
    - Each must rest on a number or a prompt that is in the data. Quote the number as it is written there. No general advice.
    - Do not repeat what is already suggested.
    - kind "memory": lines for the user's personal CLAUDE.md, in `text`, one instruction per line, at most six lines, each something this user evidently wants every time.
    - kind "skill": a procedure the user repeats, as a skill: `name` (lower case, digits, hyphens), `description` (when to use it), `text` (the steps).
    - kind "habit": something only the user can change, in `text` as one sentence saying what to do differently.
    - Title: at most eight words, an instruction. Why: one sentence.
    Write in English, plainly. If nothing further is supported, return an empty list.
    """

    public static let claudeSchema = """
    {"type":"object","properties":{"suggestions":{"type":"array","maxItems":3,"items":{"type":"object","properties":{"kind":{"type":"string","enum":["memory","skill","habit"]},"title":{"type":"string"},"why":{"type":"string"},"name":{"type":"string"},"description":{"type":"string"},"text":{"type":"string"}},"required":["kind","title","why","text"]}}},"required":["suggestions"]}
    """

    /// Turns Claude's answer into suggestions, keeping only those that hold: a number in the "why"
    /// must be one that was sent, a skill must have a usable name, and the text must be of a sane size.
    public static func claudeSuggestions(from answer: Data, digest: String, facts: WorkflowFacts) -> [Suggestion] {
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else { return [] }
        // `claude -p --output-format json` wraps the answer; the plain object is taken as it is.
        let body = (object["structured_output"] as? [String: Any]) ?? ((object["result"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }) ?? object
        guard let items = body["suggestions"] as? [[String: Any]] else { return [] }
        let sent = numbers(in: digest)
        var out: [Suggestion] = []
        for item in items.prefix(3) {
            guard let kind = item["kind"] as? String, var title = item["title"] as? String, let why = item["why"] as? String,
                  let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 4000 else { continue }
            title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(70))
            guard !title.isEmpty, why.count <= 300, numbers(in: why).isSubset(of: sent) else { continue }
            let id = "claude:\(print(title + text))"
            switch kind {
            case "memory":
                let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -•*\t")) }.filter { !$0.isEmpty && $0.count <= 240 }
                guard !lines.isEmpty, lines.count <= 6, !facts.userMemoryPath.isEmpty else { continue }
                out.append(Suggestion(id: id, detector: "claude-memory", kind: .fix, title: title, why: why, action: .appendMemory(path: facts.userMemoryPath, lines: lines), weight: 20, fromClaude: true))
            case "skill":
                let name = (item["name"] as? String) ?? ""
                guard SkillCatalog.nameProblem(name) == nil, !facts.skillNames.contains(name), !facts.skillsFolder.isEmpty else { continue }
                let description = String(((item["description"] as? String) ?? title).prefix(300))
                out.append(Suggestion(id: id, detector: "claude-skill", kind: .fix, title: title, why: why,
                                      action: .createSkill(name: name, description: description, body: text, folder: facts.skillsFolder), weight: 19, fromClaude: true))
            case "habit":
                guard text.count <= 240 else { continue }
                out.append(Suggestion(id: id, detector: "claude-habit", kind: .habit, title: title, why: why, gain: text, weight: 12, fromClaude: true))
            default:
                continue
            }
        }
        return out
    }

    /// The numbers of two digits or more in a text; what a suggestion may cite.
    static func numbers(in text: String) -> Set<String> {
        var found = Set<String>(), current = ""
        for character in text + " " {
            if character.isNumber { current.append(character) } else {
                if current.count >= 2 { found.insert(current) }
                current = ""
            }
        }
        return found
    }
}

/// What became of each suggestion, kept by the app in `workflow/suggestions.json`.
public struct SuggestionLedger: Codable, Equatable, Sendable {
    /// What is needed to take an applied change back.
    public enum Undo: Codable, Equatable, Sendable {
        case removePrompt(ID)
        case startPrompt(contextID: ID, previous: String?)
        case startOver(sessionID: ID, contextID: ID, previousPrompt: String?)
        case sessionNames([ID: String])
        case removeMemory(path: String, lines: [String])
        case removeSkill(path: String)
        case removeRules(file: String, rules: [String])
        case enableMCP(file: String, servers: [String])
        case splashdownSetting(key: String, value: String)
        case promptFooter(text: String, on: Bool)
        case removeTodo(ID)
    }

    public struct Applied: Codable, Equatable, Sendable {
        public var suggestion: Suggestion
        public var contextID: ID
        public var at: Date
        public var undo: Undo?
        public var undone: Bool
        public init(suggestion: Suggestion, contextID: ID, at: Date, undo: Undo?) {
            self.suggestion = suggestion
            self.contextID = contextID
            self.at = at
            self.undo = undo
            self.undone = false
        }
    }

    public var applied: [Applied] = []
    /// Suggestions put off, with the day they may come back.
    public var later: [String: Date] = [:]
    /// Suggestions turned down for good, and detectors silenced with them.
    public var dismissed: Set<String> = []
    public var silenced: Set<String> = []
    /// What Claude last suggested, per context, and when it was asked.
    public var fromClaude: [ID: [Suggestion]] = [:]
    public var askedClaude: [ID: Date] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applied = ((try? c.decodeIfPresent([Applied].self, forKey: .applied)) ?? nil) ?? []
        later = ((try? c.decodeIfPresent([String: Date].self, forKey: .later)) ?? nil) ?? [:]
        dismissed = ((try? c.decodeIfPresent(Set<String>.self, forKey: .dismissed)) ?? nil) ?? []
        silenced = ((try? c.decodeIfPresent(Set<String>.self, forKey: .silenced)) ?? nil) ?? []
        fromClaude = ((try? c.decodeIfPresent([ID: [Suggestion]].self, forKey: .fromClaude)) ?? nil) ?? [:]
        askedClaude = ((try? c.decodeIfPresent([ID: Date].self, forKey: .askedClaude)) ?? nil) ?? [:]
    }

    /// The suggestions still to show, in order: not applied, not turned down, not put off.
    public func open(_ all: [Suggestion], now: Date = Date()) -> [Suggestion] {
        let done = Set(applied.filter { !$0.undone }.map(\.suggestion.id))
        return all.filter { !done.contains($0.id) && !dismissed.contains($0.id) && !silenced.contains($0.detector) && (later[$0.id].map { $0 <= now } ?? true) }
    }

    public mutating func putOff(_ suggestion: Suggestion, now: Date = Date(), days: Int = 7) {
        later[suggestion.id] = now.addingTimeInterval(Double(days) * 86_400)
    }

    /// "Not for me": this one never again, and nothing more of its kind.
    public mutating func turnDown(_ suggestion: Suggestion) {
        dismissed.insert(suggestion.id)
        silenced.insert(suggestion.detector)
    }

    public mutating func record(_ suggestion: Suggestion, contextID: ID, undo: Undo?, now: Date = Date()) {
        applied.removeAll { $0.suggestion.id == suggestion.id }
        applied.append(Applied(suggestion: suggestion, contextID: contextID, at: now, undo: undo))
        later[suggestion.id] = nil
        if applied.count > 200 { applied.removeFirst(applied.count - 200) }
    }
}
