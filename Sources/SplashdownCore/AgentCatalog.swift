import Foundation

/// What a line of an agent's screen means, as a regular expression (case-insensitive, `^` and `$`
/// match at line ends) tried against the last rows of the screen.
public struct ScreenRule: Codable, Equatable, Sendable {
    public enum Meaning: String, Codable, Sendable { case working, waiting, finished }

    public var pattern: String
    public var meaning: Meaning
    /// For `waiting`: what kind of answer is wanted. Permission when left out.
    public var kind: ActionKind?
    /// For `waiting`: the title of the Inbox item, when the screen has no better line.
    public var title: String?

    public init(_ pattern: String, _ meaning: Meaning, kind: ActionKind? = nil, title: String? = nil) {
        self.pattern = pattern
        self.meaning = meaning
        self.kind = kind
        self.title = title
    }

    public func matches(_ text: String) -> Bool { RegexCache.matches(pattern, text) }

    /// The rule that matches lowest on the screen: an agent that prints line after line leaves its
    /// earlier questions and "done" lines above the newest one.
    public static func latest(_ rules: [ScreenRule], in text: String) -> ScreenRule? {
        var best: (rule: ScreenRule, end: Int)?
        for rule in rules {
            guard let end = RegexCache.lastMatchEnd(rule.pattern, text) else { continue }
            if best == nil || end > best!.end { best = (rule, end) }
        }
        return best?.rule
    }
}

/// Compiled patterns, kept: the screen is looked at every second per agent session.
enum RegexCache {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var compiled: [String: NSRegularExpression?] = [:]

    static func regex(_ pattern: String) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let known = compiled[pattern] { return known }
        let made = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
        if compiled.count > 500 { compiled.removeAll() }
        compiled[pattern] = made
        return made
    }

    static func matches(_ pattern: String, _ text: String) -> Bool {
        guard let regex = regex(pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Where the last match ends, in UTF-16 units from the start; nil without a match.
    static func lastMatchEnd(_ pattern: String, _ text: String) -> Int? {
        guard let regex = regex(pattern) else { return nil }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last.map { $0.range.upperBound }
    }

    /// The first capture group of the first match (the whole match without a group).
    static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = regex(pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let range = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
        guard let found = Range(range, in: text) else { return nil }
        return String(text[found])
    }
}

/// One agent: how it is started and resumed, what it looks like and how Splashdown reads its status.
/// The built-in agents and the user's own (Settings > Agents, `agent.<id>.…` lines in the config
/// file) are both described this way.
public struct AgentDefinition: Codable, Equatable, Identifiable, Sendable {
    /// The agent's id: what `splashdownctl new --agent` takes and what sessions are saved with.
    public var id: String
    public var name: String
    /// The command line that starts a new conversation.
    public var command: String
    /// The command line that takes up a conversation again; `{id}` stands for the conversation id.
    /// Empty: a restart runs `command`.
    public var resume: String = ""
    /// Run for a restart when no conversation id is known (`codex resume --last`). Built-in agents only.
    public var resumeLatest: String = ""
    /// Where the conversation id is read from the screen: a regular expression whose first group is
    /// the id. Empty: only an id the agent reports itself (OSC 7501, hooks) is known.
    public var idPattern: String = ""
    /// Names of the agent's process, for recognising it when it is typed into a shell. Empty: the
    /// first word of `command`.
    public var processNames: [String] = []
    /// An SF Symbol name for the agent's mark; empty for the built-in mark or the default.
    public var icon: String = ""
    /// The mark's colour as `#RRGGBB`; empty for the default.
    public var color: String = ""
    /// Environment variables for sessions that run this agent.
    public var env: [String: String] = [:]
    public var rules: [ScreenRule] = []

    // What only built-in agents have.
    public var builtIn = false
    /// One line saying how the status is detected.
    public var statusSource = ""
    /// The version this was run against, empty when it never was.
    public var verifiedVersion = ""
    /// What that run covered, or why there was none.
    public var verifiedNote = ""
    /// The agent reports `idle` and never `done` when a turn ends (OpenCode).
    public var idleEndsTurn = false
    /// The id of the agent's OSC 7501 record is its conversation id (OpenCode's `ses_…`).
    public var idFromStatus = false
    /// The conversation id is chosen by Splashdown and passed with this flag (`--session-id`).
    public var assignIDFlag = ""
    /// Whether answers can be given from the Inbox, in a few words, for the README table.
    public var answers = ""

    public init(id: String, name: String, command: String) {
        self.id = id
        self.name = name
        self.command = command
    }

    public var kind: AgentKind { AgentKind(id) }

    /// The patterns of one meaning, for the settings page and the config file.
    public func patterns(_ meaning: ScreenRule.Meaning) -> [String] { rules.filter { $0.meaning == meaning }.map(\.pattern) }

    public mutating func setPatterns(_ patterns: [String], _ meaning: ScreenRule.Meaning) {
        rules.removeAll { $0.meaning == meaning }
        rules += patterns.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { ScreenRule($0, meaning) }
    }

    public var names: [String] {
        if !processNames.isEmpty { return processNames.map { $0.lowercased() } }
        for word in command.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            let token = String(word)
            if token.contains("=") && !token.contains("/") { continue }
            if AgentCatalog.wrappers.contains(token) { continue }
            return [(token as NSString).lastPathComponent.lowercased()]
        }
        return []
    }

    public func launchCommand(sessionID: String?) -> String {
        if let sessionID, !assignIDFlag.isEmpty { return "\(command) \(assignIDFlag) \(ShellQuote.quote(sessionID))" }
        return command
    }

    /// `shell`: what reads the command. fish quotes in its own way; one whose quoting is not known here
    /// gets an id only when that needs none. `shellPath` says more exactly which it is.
    public func resumeCommand(sessionID: String?, shell: ShellKind = .zsh, shellPath: String? = nil) -> String {
        if let shellPath, let sessionID, !sessionID.isEmpty, resume.contains("{id}"), !sessionID.hasPrefix("-"),
           !sessionID.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
           let quoted = ShellQuote.quote(sessionID, forShell: shellPath) {
            return resume.replacingOccurrences(of: "{id}", with: quoted)
        }
        // An id can come off the screen: one that would be read as an option, or as keys, is none.
        if let sessionID, !sessionID.isEmpty, resume.contains("{id}"), !sessionID.hasPrefix("-"),
           shell != .other || sessionID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }),
           !sessionID.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return resume.replacingOccurrences(of: "{id}", with: shell == .fish ? ShellQuote.fishQuote(sessionID) : ShellQuote.quote(sessionID))
        }
        if !resume.isEmpty, !resume.contains("{id}") { return resume }
        return resumeLatest.isEmpty ? command : resumeLatest
    }

    /// Why this definition cannot be used, nil when it can. `others` are the ids already taken.
    public func problem(others: [String]) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The agent needs a name" }
        if id.isEmpty || !id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) {
            return "The id may hold letters, digits, - and _ only"
        }
        if others.contains(id) { return "Another agent already has the id “\(id)”" }
        if command.trimmingCharacters(in: .whitespaces).isEmpty { return "The agent needs a command" }
        for rule in rules where (try? NSRegularExpression(pattern: rule.pattern)) == nil {
            return "“\(rule.pattern)” is not a regular expression"
        }
        if !idPattern.isEmpty, (try? NSRegularExpression(pattern: idPattern)) == nil { return "“\(idPattern)” is not a regular expression" }
        for key in env.keys { if let bad = NameValidation.envProblem(key) { return "\(key): \(bad)" } }
        return nil
    }

    /// An id made from a name: lower case, other characters as `-`.
    public static func id(fromName name: String, taken: [String]) -> String {
        var base = String(name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "agent" }
        var id = base, n = 2
        while taken.contains(id) { id = "\(base)-\(n)"; n += 1 }
        return id
    }
}

/// The agents Splashdown knows: the built-in ones and those from the settings.
public struct AgentCatalog: Equatable, Sendable {
    public private(set) var definitions: [AgentDefinition]

    /// The built-in agents alone.
    public static let standard = AgentCatalog(custom: [])

    /// A custom agent with a built-in agent's id is left out: the built-in ones cannot be replaced.
    public init(custom: [AgentDefinition]) {
        var seen = Set(AgentCatalog.builtIn.map(\.id))
        definitions = AgentCatalog.builtIn
        for var definition in custom where seen.insert(definition.id).inserted {
            definition.builtIn = false
            definitions.append(definition)
        }
    }

    public var kinds: [AgentKind] { definitions.map(\.kind) }
    public var custom: [AgentDefinition] { definitions.filter { !$0.builtIn } }

    public func definition(_ kind: AgentKind?) -> AgentDefinition? {
        guard let kind else { return nil }
        return definitions.first { $0.id == kind.rawValue }
    }

    public func name(of kind: AgentKind) -> String { definition(kind)?.name ?? kind.rawValue }

    /// The agent with this id or, failing that, this name (as typed after `--agent`).
    public func find(_ text: String) -> AgentKind? {
        if let exact = definitions.first(where: { $0.id == text }) { return exact.kind }
        return definitions.first { $0.id.caseInsensitiveCompare(text) == .orderedSame || $0.name.caseInsensitiveCompare(text) == .orderedSame }?.kind
    }

    static let wrappers: Set<String> = ["command", "exec", "env", "noglob", "nocorrect", "sudo", "npx", "bunx"]

    /// Identifies an agent from a process name.
    public func detect(processName: String) -> AgentKind? {
        let name = (processName as NSString).lastPathComponent.lowercased()
        guard !name.isEmpty else { return nil }
        return definitions.first { $0.names.contains(name) }?.kind
    }

    /// Identifies an agent from the first words of a command line.
    public func detect(commandLine: String) -> AgentKind? {
        for word in commandLine.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            let token = String(word)
            if token.contains("=") && !token.contains("/") { continue } // VAR=value prefix
            if AgentCatalog.wrappers.contains(token) { continue }
            return detect(processName: token)
        }
        return nil
    }

    // MARK: Built-in agents

    /// What is true of each built-in agent, as run on 2026-11-28.
    public static let builtIn: [AgentDefinition] = {
        var claude = AgentDefinition(id: "claude", name: "Claude Code", command: "claude")
        claude.resume = "claude --resume {id}"
        claude.resumeLatest = "claude --continue"
        claude.processNames = ["claude", "claude-code"]
        claude.assignIDFlag = "--session-id"
        claude.statusSource = "OSC 7501 from Claude Code itself, then hooks passed for the run with --settings, then the screen"
        claude.verifiedVersion = "2.1.330"
        claude.verifiedNote = "Run live, signed in"
        claude.answers = "Yes"

        var codex = AgentDefinition(id: "codex", name: "Codex", command: "codex")
        codex.resume = "codex resume {id}"
        codex.resumeLatest = "codex resume --last"
        codex.statusSource = "OSC 7501 from Codex itself; the screen for its sign-in and folder trust dialogs. The conversation id is read from Codex's own session file"
        codex.verifiedVersion = "0.172.0"
        codex.verifiedNote = "Run live against a local stand-in for the model API; not signed in to an account"
        codex.answers = "Yes"
        codex.rules = [
            ScreenRule(#"trust this folder\?|do you trust the contents of this directory\?"#, .waiting, kind: .question, title: "Trust this folder?"),
            ScreenRule(#"sign in with chatgpt"#, .waiting, kind: .auth, title: "Codex needs you to sign in"),
            ScreenRule(#"press enter to confirm or esc to cancel|allow command\?"#, .waiting),
            ScreenRule(#"\((?:\d+[hm] )*\d+s • [^)\n]*to interrupt\)"#, .working),
        ]

        var gemini = AgentDefinition(id: "gemini", name: "Gemini", command: "gemini")
        gemini.resume = "gemini --resume {id}"
        gemini.resumeLatest = "gemini --resume latest"
        gemini.assignIDFlag = "--session-id"
        gemini.statusSource = "The window title Gemini CLI sets (◇ Ready, ✦ working, ✋ Action Required), then the screen"
        gemini.verifiedVersion = "0.71.1"
        gemini.verifiedNote = "Start-up, folder trust and sign-in dialogs run live; a turn was not, for lack of an account"
        gemini.answers = "Dialogs yes; tool approvals not verified"
        gemini.rules = [
            ScreenRule(#"do you trust the files in this folder\?"#, .waiting, kind: .question, title: "Do you trust the files in this folder?"),
            ScreenRule(#"how would you like to authenticate"#, .waiting, kind: .auth, title: "Gemini needs you to sign in"),
            ScreenRule(#"│ apply this change|│ allow execution|waiting for user confirmation|do you want to proceed\?"#, .waiting),
            ScreenRule(#"\(esc to cancel,"#, .working),
        ]

        var grok = AgentDefinition(id: "grok", name: "Grok", command: "grok")
        grok.resume = "grok -r {id}"
        grok.resumeLatest = "grok -c"
        grok.statusSource = "OSC 7501 if Grok sends it, then the screen"
        grok.verifiedNote = "Not installed here (no Homebrew package from its maker); commands follow its documentation"
        grok.answers = "Not verified"

        var aider = AgentDefinition(id: "aider", name: "aider", command: "aider")
        aider.resume = "aider --restore-chat-history"
        aider.statusSource = "The screen: the “Waiting for …” line while it works, its (Y)es/(N)o questions"
        aider.verifiedVersion = "0.86.2"
        aider.verifiedNote = "Run live against a local stand-in for the model API; no account"
        aider.answers = "Yes"
        aider.rules = [
            ScreenRule(#"^\s*[░█]{2}\s+\S"#, .working),
        ]

        var opencode = AgentDefinition(id: "opencode", name: "OpenCode", command: "opencode")
        opencode.resume = "opencode --session {id}"
        opencode.resumeLatest = "opencode --continue"
        opencode.processNames = ["opencode", "opencode2", "open-code"]
        opencode.statusSource = "OSC 7501 from OpenCode itself, which also carries the conversation id"
        opencode.verifiedVersion = "2.4.1"
        opencode.verifiedNote = "Run live with one of OpenCode's free models; no account"
        opencode.answers = "Yes"
        opencode.idleEndsTurn = true
        opencode.idFromStatus = true
        opencode.rules = [
            ScreenRule(#"△ permission required"#, .waiting),
            ScreenRule(#"esc (again to )?interrupt"#, .working),
        ]

        return [claude, codex, gemini, grok, aider, opencode].map {
            var definition = $0
            definition.builtIn = true
            return definition
        }
    }()
}

// MARK: - The config file

extension AgentCatalog {
    /// Reads `agent.<id>.<field> = value` lines. Lines for a built-in agent's id and fields this
    /// version does not know are reported.
    public static func parse(_ lines: [(line: Int, key: String, value: String)]) -> (agents: [AgentDefinition], diagnostics: [ConfigDiagnostic]) {
        var order: [String] = []
        var found: [String: AgentDefinition] = [:]
        var diagnostics: [ConfigDiagnostic] = []
        let builtInIDs = Set(builtIn.map(\.id))
        for (line, key, value) in lines {
            let parts = key.split(separator: ".", maxSplits: 2).map(String.init)
            guard parts.count == 3, parts[0] == "agent" else {
                diagnostics.append(ConfigDiagnostic(line: line, message: "Unknown setting “\(key)” (ignored)"))
                continue
            }
            let id = parts[1]
            if builtInIDs.contains(id) {
                diagnostics.append(ConfigDiagnostic(line: line, message: "“\(id)” is a built-in agent and cannot be changed (ignored)"))
                continue
            }
            if found[id] == nil {
                found[id] = AgentDefinition(id: id, name: id, command: "")
                order.append(id)
            }
            switch parts[2] {
            case "name": found[id]?.name = value
            case "command": found[id]?.command = value
            case "resume": found[id]?.resume = value
            case "id-pattern": found[id]?.idPattern = value
            case "icon": found[id]?.icon = value
            case "color": found[id]?.color = value
            case "process": found[id]?.processNames.append(value)
            case "env":
                if let eq = value.firstIndex(of: "="), NameValidation.envProblem(String(value[..<eq])) == nil {
                    found[id]?.env[String(value[..<eq])] = String(value[value.index(after: eq)...])
                } else {
                    diagnostics.append(ConfigDiagnostic(line: line, message: "Invalid value “\(value)” for \(key): expected NAME=value"))
                }
            case "working", "waiting", "finished":
                if (try? NSRegularExpression(pattern: value)) != nil, !value.isEmpty {
                    found[id]?.rules.append(ScreenRule(value, ScreenRule.Meaning(rawValue: parts[2])!))
                } else {
                    diagnostics.append(ConfigDiagnostic(line: line, message: "Invalid value “\(value)” for \(key): not a regular expression"))
                }
            default:
                diagnostics.append(ConfigDiagnostic(line: line, message: "Unknown setting “\(key)” (ignored)"))
            }
        }
        var agents: [AgentDefinition] = []
        for id in order {
            guard let agent = found[id] else { continue }
            if let problem = agent.problem(others: agents.map(\.id)) {
                diagnostics.append(ConfigDiagnostic(line: 0, message: "Agent “\(id)”: \(problem) (ignored)"))
            } else {
                agents.append(agent)
            }
        }
        return (agents, diagnostics)
    }

    /// The lines that describe the custom agents, in the order `parse` reads them back.
    public static func serialize(_ agents: [AgentDefinition]) -> [String] {
        var lines: [String] = []
        for agent in agents {
            let prefix = "agent.\(agent.id)."
            lines.append("\(prefix)name = \(agent.name)")
            lines.append("\(prefix)command = \(agent.command)")
            if !agent.resume.isEmpty { lines.append("\(prefix)resume = \(agent.resume)") }
            if !agent.idPattern.isEmpty { lines.append("\(prefix)id-pattern = \(agent.idPattern)") }
            if !agent.icon.isEmpty { lines.append("\(prefix)icon = \(agent.icon)") }
            if !agent.color.isEmpty { lines.append("\(prefix)color = \(agent.color)") }
            for name in agent.processNames { lines.append("\(prefix)process = \(name)") }
            for key in agent.env.keys.sorted() { lines.append("\(prefix)env = \(key)=\(agent.env[key] ?? "")") }
            for rule in agent.rules { lines.append("\(prefix)\(rule.meaning.rawValue) = \(rule.pattern)") }
        }
        return lines
    }
}

// MARK: - Codex's own session files

/// Codex names no conversation id on its screen or in its status reports; it writes one file per
/// conversation, `sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`, whose first line holds the id and
/// the folder it was started in.
public enum CodexSessions {
    public static func home(environment: [String: String]) -> String {
        if let custom = environment["CODEX_HOME"], !custom.isEmpty { return custom }
        return (environment["HOME"] ?? NSHomeDirectory()) + "/.codex"
    }

    /// The id of the conversation in `cwd` whose file was made between `since` and `until`: the oldest
    /// such file that no other session has claimed. Looks at the folders of `since`'s day and the day after.
    public static func conversation(home: String, cwd: String, since: Date, until: Date = .distantFuture, claimed: Set<String> = [], now: Date = Date()) -> String? {
        let fm = FileManager.default
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var candidates: [(Date, String)] = []
        var folders = Set<String>()
        for day in [since, since.addingTimeInterval(86_400), now] {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            folders.insert(String(format: "%@/sessions/%04d/%02d/%02d", home, parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
        }
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                let path = folder + "/" + name
                guard let created = (try? fm.attributesOfItem(atPath: path))?[.creationDate] as? Date,
                      created >= since.addingTimeInterval(-2), created <= until else { continue }
                candidates.append((created, path))
            }
        }
        let wanted = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        for (_, path) in candidates.sorted(by: { $0.0 < $1.0 }) {
            guard let meta = firstLine(path), let payload = meta["payload"] as? [String: Any],
                  let id = (payload["id"] as? String) ?? (payload["session_id"] as? String), !claimed.contains(id),
                  let folder = payload["cwd"] as? String,
                  URL(fileURLWithPath: folder).resolvingSymlinksInPath().path == wanted else { continue }
            return id
        }
        return nil
    }

    /// Whether Codex still has the conversation (a file named after it, in any day's folder).
    public static func exists(home: String, id: String) -> Bool {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              let all = FileManager.default.enumerator(atPath: home + "/sessions") else { return false }
        for case let name as String in all where name.hasSuffix("-\(id).jsonl") { return true }
        return false
    }

    /// The latest cumulative token report Codex writes to its rollout file.
    public static func usage(home: String, id: String) -> TokenUsage? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              let all = FileManager.default.enumerator(atPath: home + "/sessions") else { return nil }
        for case let name as String in all where name.hasSuffix("-\(id).jsonl") {
            let path = home + "/sessions/" + name
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            let size = ((try? handle.seekToEnd()) ?? 0)
            let start = size > 1_048_576 ? size - 1_048_576 : 0
            try? handle.seek(toOffset: start)
            let data = (try? handle.readToEnd()) ?? nil
            guard let data, let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() {
                guard let bytes = line.data(using: .utf8),
                      let row = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
                      let payload = row["payload"] as? [String: Any],
                      payload["type"] as? String == "token_count",
                      let info = payload["info"] as? [String: Any],
                      let totals = info["total_token_usage"] as? [String: Any] else { continue }
                var usage = TokenUsage()
                let input = totals["input_tokens"] as? Int ?? 0
                usage.cacheRead = totals["cached_input_tokens"] as? Int ?? 0
                usage.input = max(0, input - usage.cacheRead)
                usage.output = totals["output_tokens"] as? Int ?? 0
                usage.contextWindow = info["model_context_window"] as? Int
                usage.updatedAt = ISO8601DateFormatter().date(from: row["timestamp"] as? String ?? "") ?? Date()
                return usage
            }
        }
        return nil
    }

    /// The first line of a file as JSON; it holds the whole system prompt, so it can be long.
    static func firstLine(_ path: String) -> [String: Any]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < 4_000_000 {
            guard let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty else { break }
            if let newline = chunk.firstIndex(of: 0x0a) {
                data.append(chunk[chunk.startIndex..<newline])
                break
            }
            data.append(chunk)
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
