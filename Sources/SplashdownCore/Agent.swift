import Foundation

/// One event reported by an agent's hook (Claude Code, Codex and Gemini share most of the shape).
public struct HookEvent: Equatable, Sendable {
    public var name: String
    public var agentSessionID: String?
    public var cwd: String?
    public var transcriptPath: String?
    public var prompt: String?
    public var toolName: String?
    public var toolSummary: String?
    /// The same, whole: what the user reads before allowing it.
    public var toolDetail: String?
    /// The command line of a shell tool call, whole.
    public var toolCommand: String?
    public var message: String?
    public var notificationType: String?
    public var lastAssistantMessage: String?
    /// The file a tool wrote or read, as the agent gave it.
    public var toolFilePath: String?
    public var source: String?
    public var hasBackgroundWork: Bool = false
    public var questions: [String] = []
    public var permissionMode: String?

    public init(name: String) { self.name = name }

    /// Builds an event from the JSON a hook receives on stdin.
    public init?(json: [String: Any]) {
        guard let name = (json["hook_event_name"] as? String) ?? (json["event"] as? String) ?? (json["type"] as? String) else { return nil }
        self.name = name
        agentSessionID = (json["session_id"] as? String) ?? (json["thread-id"] as? String)
        cwd = json["cwd"] as? String
        transcriptPath = json["transcript_path"] as? String
        prompt = json["prompt"] as? String
        toolName = json["tool_name"] as? String
        message = json["message"] as? String
        notificationType = json["notification_type"] as? String
        lastAssistantMessage = (json["last_assistant_message"] as? String) ?? (json["last-assistant-message"] as? String)
        source = json["source"] as? String
        permissionMode = json["permission_mode"] as? String
        if let tasks = json["background_tasks"] as? [Any], !tasks.isEmpty { hasBackgroundWork = true }
        if let crons = json["session_crons"] as? [Any], !crons.isEmpty { hasBackgroundWork = true }
        if let input = json["tool_input"] as? [String: Any] {
            let whole = HookEvent.describe(tool: toolName ?? "", input: input)
            toolSummary = TextUtil.oneLine(whole, limit: 300)
            toolDetail = TextUtil.wholeLine(whole)
            toolCommand = input["command"] as? String
            toolFilePath = (input["file_path"] as? String) ?? (input["path"] as? String)
            if let qs = input["questions"] as? [[String: Any]] {
                questions = qs.compactMap { $0["question"] as? String }
            }
        }
    }

    public init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.init(json: object)
    }

    static func summarize(tool: String, input: [String: Any]) -> String {
        TextUtil.oneLine(describe(tool: tool, input: input), limit: 300)
    }

    static func describe(tool: String, input: [String: Any]) -> String {
        // Files are named, and what is written in them is shown in the session. What these run or look for is said by one field.
        let known: [String: Set<String>] = [
            "Bash": ["command", "description", "timeout"],
            "Read": ["file_path", "offset", "limit"], "Write": ["file_path", "content"],
            "Edit": ["file_path", "old_string", "new_string", "replace_all"], "MultiEdit": ["file_path", "edits"],
            "NotebookEdit": ["notebook_path", "cell_id", "cell_type", "edit_mode", "new_source"],
        ]
        if let expected = known[tool] {
            // Anything else it was given (a command to be run outside the sandbox) is shown after it.
            let rest = input.filter { !expected.contains($0.key) }
            let main = (input["command"] ?? input["file_path"] ?? input["notebook_path"]) as? String ?? ""
            if !main.isEmpty { return TextUtil.showingHidden(main) + (rest.isEmpty ? "" : "  " + json(rest)) }
        }
        // Any other tool names its fields as it likes: a kind "description" must not stand for the rest.
        if input.count > 1 { return json(input) }
        for key in ["command", "file_path", "path", "url", "pattern", "query", "description", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return TextUtil.showingHidden(value)
            }
        }
        return json(input)
    }

    private static func json(_ input: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return TextUtil.showingHidden(text)
        }
        return ""
    }
}

public struct PendingRequest: Codable, Equatable, Sendable {
    public var kind: ActionKind
    public var title: String
    public var detail: String
    public var options: [ActionOption]
}

/// Works out what an AI agent in a session is doing, from the best signal available.
///
/// Structured signals (OSC 7501 program status, hooks) are trusted. Titles and
/// screen text are only used until a structured signal has been seen.
public struct AgentTracker: Codable, Equatable, Sendable {
    public private(set) var agent: AgentKind?
    public private(set) var state: AgentState = .none
    public private(set) var message: String = ""
    public private(set) var pending: PendingRequest?
    public private(set) var agentSessionID: String?
    public private(set) var hasStructuredSignal = false
    /// Permission mode last reported by a hook or read off the screen.
    public private(set) var mode: AgentMode?
    /// Agent explicitly launched by Splashdown for this session; kept when the process name is unhelpful (node).
    public var declaredAgent: AgentKind?
    var lastScreenHash: Int = 0
    var screenStableSince: Date = .distantPast
    /// The screen a "finished" pattern was last acted on, so one that stays on screen counts once.
    var finishedScreenHash: Int = 0
    /// The pending request's text was read off the screen, where more of it may be drawn a moment later.
    var detailFromScreen = false
    /// The agents known here, with the user's own; not saved, the service sets it from the settings.
    public var catalog = AgentCatalog.standard

    enum CodingKeys: String, CodingKey {
        case agent, state, message, pending, agentSessionID, hasStructuredSignal, mode, declaredAgent
        case lastScreenHash, screenStableSince, finishedScreenHash
    }

    public init(declaredAgent: AgentKind? = nil, catalog: AgentCatalog = .standard) {
        self.declaredAgent = declaredAgent
        self.agent = declaredAgent
        self.catalog = catalog
        if declaredAgent != nil { state = .idle }
    }

    public var displayName: String { agent.map(catalog.name(of:)) ?? "Agent" }
    var definition: AgentDefinition? { catalog.definition(agent) }

    // MARK: Structured signals

    /// OSC 7501 report. `state == nil` means the record was cleared.
    /// `id` is the record's own id, which for some agents is the conversation (OpenCode).
    public mutating func programStatus(state raw: String?, kind: String?, app: String?, title: String?, message msg: String?, id: String? = nil) {
        hasStructuredSignal = true
        if let app, agent == nil {
            agent = catalog.detect(processName: app.replacingOccurrences(of: "-code", with: "")) ?? declaredAgent
        }
        let definition = self.definition
        if definition?.idFromStatus == true, let first = id?.split(separator: "/").first, !first.isEmpty { agentSessionID = String(first) }
        guard let raw else {
            if agent != nil { set(.idle, "") }
            return
        }
        var text = TextUtil.sanitizeDisplay(msg ?? title ?? "")
        // OpenCode names a conversation "New session - <time>" until it has thought of a title.
        if text.hasPrefix("New session - ") { text = "" }
        switch raw {
        case "working": set(.working, text)
        case "idle":
            // An agent that never says "done" has finished its turn when it goes back to idle.
            if definition?.idleEndsTurn == true, state == .working || state == .waiting { set(.done, "") } else if state != .done || definition?.idleEndsTurn != true { set(.idle, text) }
        case "done": set(.done, text)
        case "error": set(.error, text)
        case "blocked":
            let actionKind: ActionKind = kind == "question" ? .question : kind == "auth" ? .auth : .permission
            let fallbackTitle: String
            switch actionKind {
            case .question: fallbackTitle = "\(displayName) has a question"
            case .auth: fallbackTitle = "\(displayName) needs you to sign in"
            default: fallbackTitle = "\(displayName) needs permission"
            }
            // A hook may already have supplied richer detail for the same request.
            if state != .waiting || pending?.kind != actionKind {
                pending = PendingRequest(kind: actionKind, title: fallbackTitle, detail: text, options: pending?.options ?? [])
            } else if pending?.detail.isEmpty == true {
                pending?.detail = text
            }
            state = .waiting
            message = text.isEmpty ? (pending?.detail ?? "") : text
        default: break
        }
    }

    public mutating func hook(_ event: HookEvent) {
        hasStructuredSignal = true
        if agent == nil { agent = declaredAgent ?? .claude }
        if let id = event.agentSessionID, !id.isEmpty { agentSessionID = id }
        if let reported = event.permissionMode.flatMap(AgentMode.init(reported:)) { mode = reported }
        switch event.name {
        case "SessionStart":
            if state == .none { set(.idle, "") }
        case "UserPromptSubmit", "BeforeAgent":
            set(.working, TextUtil.oneLine(event.prompt ?? "", limit: 200))
        case "PreToolUse", "BeforeTool":
            if event.toolName == "AskUserQuestion" {
                let question = event.questions.first ?? "\(displayName) has a question"
                wait(.question, title: TextUtil.oneLine(question, limit: 160),
                     detail: event.questions.dropFirst().joined(separator: "\n"))
            } else if state != .waiting {
                set(.working, toolLine(event))
            }
        case "PostToolUse", "AfterTool", "PostCompact", "SubagentStop":
            set(.working, state == .working ? message : toolLine(event))
        case "PermissionRequest":
            wait(.permission, title: "Allow \(event.toolName ?? "tool")?", detail: event.toolDetail ?? "")
        case "Elicitation":
            wait(.question, title: TextUtil.oneLine(event.message ?? "\(displayName) has a question", limit: 160), detail: "")
        case "Notification":
            let type = event.notificationType ?? ""
            let text = TextUtil.oneLine(event.message ?? "", limit: 200)
            if type == "permission_prompt" || type == "ToolPermission" {
                if state != .waiting { wait(.permission, title: text.isEmpty ? "\(displayName) needs permission" : text, detail: "") }
            } else if type == "elicitation_dialog" || type == "agent_needs_input" {
                if state != .waiting { wait(.question, title: text.isEmpty ? "\(displayName) has a question" : text, detail: "") }
            } else if type == "idle_prompt" {
                if state == .working { set(.done, text) }
            }
        case "Stop", "AfterAgent", "agent-turn-complete":
            if event.hasBackgroundWork {
                set(.working, "Background work running")
            } else {
                set(.done, TextUtil.oneLine(event.lastAssistantMessage ?? "", limit: 300))
            }
        case "StopFailure":
            set(.error, TextUtil.oneLine(event.message ?? "The agent stopped with an error", limit: 200))
        case "PermissionDenied":
            set(.working, "")
        case "SessionEnd":
            set(.none, "")
            agent = declaredAgent
            hasStructuredSignal = false
            mode = nil
        default: break
        }
    }

    // MARK: Heuristic signals

    /// Window title glyphs used by Claude Code and others.
    public mutating func title(_ title: String) {
        guard agent != nil, !hasStructuredSignal, let first = title.unicodeScalars.first else { return }
        if agent == .gemini {
            // Gemini CLI: "◇  Ready (folder)", "✦  <what it is doing>", "✋  Action Required".
            if first == "✋" || title.contains("Action Required") {
                if state != .waiting { wait(.permission, title: "Gemini needs you", detail: "") }
            } else if first == "✦" || first == "⏲" {
                if state != .waiting { set(.working, "") }
            } else if first == "◇" {
                if state == .working { set(.done, "") } else if state == .none { set(.idle, "") }
            }
            return
        }
        if (0x2800...0x28FF).contains(first.value) || "◐◑◒◓".unicodeScalars.contains(first) {
            if state != .waiting { set(.working, "") }
        } else if "✳✻✽✶✢".unicodeScalars.contains(first) {
            if state == .working { set(.done, "") } else if state == .none { set(.idle, "") }
        }
    }

    /// The process in the foreground of the terminal changed.
    public mutating func foregroundProcess(_ name: String, isShell: Bool) {
        if let detected = catalog.detect(processName: name) {
            if agent != detected {
                agent = detected
                set(.idle, "")
            } else if state == .none {
                set(.idle, "")
            }
        } else if isShell, declaredAgent == nil, agent != nil {
            // Back at the prompt: the agent exited.
            agent = nil
            hasStructuredSignal = false
            mode = nil
            set(.none, "")
        }
    }

    /// The user launched a command from the shell (reported by shell integration).
    public mutating func commandStarted(_ commandLine: String) {
        if let detected = catalog.detect(commandLine: commandLine), agent == nil {
            agent = detected
            set(.idle, "")
        }
    }

    /// Last rows of the visible screen. The state is only taken from it when no structured signal
    /// exists; the choices and the command of a request that is waiting are always read from it.
    /// `settle` is how long a screen must stay unchanged to count as finished (shorter in tests).
    public mutating func screen(_ rows: [String], now: Date = Date(), settle: TimeInterval = 1.5) {
        guard agent != nil else { return }
        let tail = Array(rows.suffix(30))
        let original = tail.joined(separator: "\n")
        let text = original.lowercased()
        let definition = self.definition
        // The mode can change with a keypress, which no hook reports; the footer shows it at once.
        if agent == .claude, let shown = AgentMode.onScreen(tail) { mode = shown }
        if agentSessionID == nil, let pattern = definition?.idPattern, !pattern.isEmpty,
           let id = RegexCache.capture(pattern, original)?.trimmingCharacters(in: .whitespaces), !id.isEmpty, id.count <= 200 {
            agentSessionID = id
        }
        // Options are always refreshed so the Inbox can offer the real choices.
        if state == .waiting, pending != nil {
            let options = AgentTracker.parseOptions(tail)
            if !options.isEmpty { pending?.options = options }
            if pending?.kind == .permission, let command = AgentTracker.commandLine(tail), detailFromScreen || pending?.detail.isEmpty == true || pending?.detail.lowercased() == "permission needs input" {
                pending?.detail = command
                detailFromScreen = true
            }
        }
        guard !hasStructuredSignal else { return }

        // The agent's own rules first, the one matching lowest on screen; the general signs otherwise.
        let rule = ScreenRule.latest(definition?.rules ?? [], in: original)
        let waitingRule = rule?.meaning == .waiting ? rule : nil
        if waitingRule != nil || (rule == nil && AgentTracker.looksWaiting(text, lastLine: tail.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "")) {
            let question = AgentTracker.questionLine(tail) ?? waitingRule?.title ?? "\(displayName) is waiting for your answer"
            let title = waitingRule?.kind == .auth ? (waitingRule?.title ?? question) : question
            // Also when it already waits: the next question may follow the answer at once (aider).
            if state != .waiting || pending?.title != title {
                pending = nil
                wait(waitingRule?.kind ?? .permission, title: title, detail: AgentTracker.commandLine(tail) ?? "")
                detailFromScreen = pending?.detail.isEmpty == false
                pending?.options = AgentTracker.parseOptions(tail)
            }
            return
        }
        if rule?.meaning == .working || (rule == nil && AgentTracker.looksWorking(text)) {
            set(.working, "")
            lastScreenHash = text.hashValue
            screenStableSince = now
            return
        }
        let hash = text.hashValue
        if rule?.meaning == .finished {
            if hash != finishedScreenHash {
                finishedScreenHash = hash
                lastScreenHash = hash
                set(.done, "")
            }
            return
        }
        if hash != lastScreenHash {
            lastScreenHash = hash
            screenStableSince = now
            return
        }
        if now.timeIntervalSince(screenStableSince) >= settle {
            if state == .working {
                // aider after Ctrl-C: the turn was stopped, not finished.
                if text.contains("^c again to exit") { set(.idle, "") } else { set(.done, "") }
            } else if state == .waiting {
                // An answered permission ends the turn as far as the screen can tell; an answered
                // start-up dialog (trust this folder, sign in) leaves the agent ready, not finished.
                if pending?.kind == .permission { set(.done, "") } else { set(.idle, "") }
            } else if state == .none {
                set(.idle, "")
            }
        }
    }

    /// The conversation id found outside the agent's own reports (Codex's session file).
    public mutating func adopt(conversation id: String) {
        if agentSessionID == nil { agentSessionID = id }
    }

    /// The user looked at the session: a finished turn becomes plain idle.
    public mutating func acknowledge() {
        if state == .done { set(.idle, message) }
    }

    /// The process exited.
    public mutating func processExited() {
        agent = declaredAgent
        hasStructuredSignal = false
        pending = nil
        mode = nil
        state = .none
        message = ""
    }

    // MARK: Helpers

    mutating func set(_ new: AgentState, _ text: String) {
        state = new
        message = text
        if new != .waiting { pending = nil }
    }

    mutating func wait(_ kind: ActionKind, title: String, detail: String) {
        pending = PendingRequest(kind: kind, title: title, detail: detail, options: pending?.options ?? [])
        state = .waiting
        message = title
        detailFromScreen = false
    }

    func toolLine(_ event: HookEvent) -> String {
        guard let tool = event.toolName else { return "" }
        let summary = event.toolSummary ?? ""
        return summary.isEmpty ? tool : "\(tool): \(summary)"
    }

    /// `text` is the lowercased tail of the screen, `lastLine` its last line with text.
    static func looksWaiting(_ text: String, lastLine: String = "") -> Bool {
        // Gemini CLI shows "(esc to cancel, 4s)" while it works.
        if text.replacingOccurrences(of: "(esc to cancel,", with: "").contains("esc to cancel") { return true }
        if text.contains("no, and tell claude what to do differently") { return true }
        // aider asks on the last line and leaves answered questions on screen above it.
        if text.contains("(y)es/(n)o") { return letterChoices(lastLine) != nil }
        if text.contains("yes, allow once") || text.contains("allow once") { return true }
        if (text.contains("do you want") || text.contains("would you like")) && (text.contains("❯") || text.contains("1. yes")) { return true }
        if text.range(of: #"\d+\.\s*deny\s*\(esc\)"#, options: .regularExpression) != nil { return true }
        return false
    }

    static func looksWorking(_ text: String) -> Bool {
        if text.contains("esc to interrupt") || text.contains("ctrl+c to interrupt") { return true }
        return text.range(of: #"\([^)\n]*\d[^)\n]*tokens\s*\)"#, options: .regularExpression) != nil
    }

    /// Choices on screen: numbered (`❯ 1. Yes` / `2. No`) or, failing that, an arrow-key menu.
    public static func parseOptions(_ rows: [String]) -> [ActionOption] {
        var options: [ActionOption] = []
        var expected = 1
        var pointed: Int?
        for row in rows {
            var line = row.trimmingCharacters(in: .whitespaces)
            var hasPointer = false
            for prefix in ["│", "❯", ">", "›", "●"] where line.hasPrefix(prefix) {
                if prefix != "│" { hasPointer = true }
                line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            if line.hasSuffix("│") { line = String(line.dropLast()).trimmingCharacters(in: .whitespaces) }
            guard let dot = line.firstIndex(of: "."), let number = Int(line[..<dot]) else { continue }
            if number == 1 { options = []; expected = 1; pointed = nil }
            guard number == expected, number <= 9 else { continue }
            let label = line[line.index(after: dot)...].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            if hasPointer { pointed = options.count }
            options.append(ActionOption(label: TextUtil.oneLine(label, limit: 60), keys: String(number)))
            expected += 1
        }
        if options.count >= 2 {
            // Codex's folder trust dialog ("enter continue · esc back") only moves its pointer on a
            // number key; the choice is made with Return, so the keys go there from the pointer.
            if let pointed, rows.contains(where: { $0.lowercased().contains("enter continue") }) {
                for index in options.indices {
                    let moves = index < pointed ? String(repeating: "\u{1b}[A", count: pointed - index)
                                                : String(repeating: "\u{1b}[B", count: index - pointed)
                    options[index].keys = moves + "\r"
                }
            }
            return options
        }
        if let letters = rows.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).flatMap(letterChoices) { return letters.options }
        if let row = rows.last(where: { $0.contains("⇆ select") && $0.contains("enter confirm") }) {
            let menu = sideBySideMenu(row)
            if menu.count >= 2 { return menu }
        }
        return parseCursorMenu(rows)
    }

    /// aider's questions: `Add .aider* to .gitignore (recommended)? (Y)es/(N)o [Yes]:` — each choice
    /// is answered with its letter and Return. nil when the line is not such a question, or when an
    /// answer has already been typed after the colon.
    static func letterChoices(_ line: String) -> (question: String, options: [ActionOption])? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: #"\((\w)\)[^/\[\]:()]*(/\((\w)\)[^/\[\]:()]*)+(\[[^\]]*\])?:$"#, options: .regularExpression) else { return nil }
        var choices = String(trimmed[range])
        if let bracket = choices.firstIndex(of: "[") { choices = String(choices[..<bracket]) }
        if choices.hasSuffix(":") { choices.removeLast() }
        var options: [ActionOption] = []
        for part in choices.split(separator: "/") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard piece.hasPrefix("("), piece.count >= 3, let letter = piece.dropFirst().first else { continue }
            let label = String(letter) + piece.dropFirst(3)
            options.append(ActionOption(label: TextUtil.oneLine(label, limit: 60), keys: String(letter).lowercased() + "\r"))
        }
        guard options.count >= 2 else { return nil }
        return (TextUtil.oneLine(String(trimmed[..<range.lowerBound]), limit: 160), options)
    }

    /// OpenCode's choices, side by side on one row and picked with the arrow keys:
    ///
    ///     ┃   Allow once   Always allow   Reject   ctrl+f fullscreen  ⇆ select  enter confirm
    ///
    /// The first is selected when the question appears; which one is selected later cannot be read
    /// from the text, so the keys assume nobody has moved the selection.
    static func sideBySideMenu(_ row: String) -> [ActionOption] {
        var line = row.trimmingCharacters(in: .whitespaces)
        for prefix in ["┃", "│"] where line.hasPrefix(prefix) { line = String(line.dropFirst()) }
        var labels: [String] = []
        for piece in line.components(separatedBy: "  ").map({ $0.trimmingCharacters(in: .whitespaces) }) where !piece.isEmpty {
            if piece.hasPrefix("ctrl+") || piece.hasPrefix("⇆") || piece.hasPrefix("enter ") || piece.hasPrefix("esc ") { break }
            labels.append(piece)
        }
        guard labels.count >= 2, labels.count <= 6 else { return [] }
        return labels.enumerated().map { index, label in
            ActionOption(label: TextUtil.oneLine(label, limit: 60), keys: String(repeating: "\u{1b}[C", count: index) + "\r")
        }
    }

    /// The command an agent asks to run, shown as `$ command` between the question and the choices (Codex,
    /// OpenCode). All rows of it, each on a line of its own: the screen does not say whether a row ends where
    /// the command has a space, a line break or neither. When the question above it is not on screen, the
    /// command may begin higher up, and that is said.
    static func commandLine(_ rows: [String]) -> String? {
        func isQuestion(_ row: String) -> Bool {
            let row = row.lowercased()
            return row.contains("would you like to") || row.contains("permission required") || row.contains("do you want to")
        }
        let question = rows.lastIndex(where: isQuestion)
        // OpenCode has a panel to the right of its question. Where it begins is read off the question's own row, never off
        // a wide gap in the command: what comes after that must not go missing.
        var panel: Int?
        if let question, rows[question].trimmingCharacters(in: .whitespaces).hasPrefix("┃"),
           let gap = rows[question].range(of: #"\S {5,}(?=\S)"#, options: .regularExpression) {
            panel = rows[question].distance(from: rows[question].startIndex, to: gap.upperBound)
        }
        let lines = rows.map { row -> String in
            var line = row
            if let panel, row.count > panel, row[row.index(row.startIndex, offsetBy: panel - 1)] == " " { line = String(row.prefix(panel)) }
            line = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["┃", "│"] where line.hasPrefix(prefix) { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return line.trimmingCharacters(in: CharacterSet(charactersIn: " │┃"))
        }
        // The first after the question: a later row that starts the same way is part of the command.
        let first = question.flatMap { q in lines[q...].firstIndex { $0.hasPrefix("$ ") } }
        guard let start = first ?? lines.lastIndex(where: { $0.hasPrefix("$ ") }) else { return nil }
        // The last row that begins the choices, for the same reason.
        func number(_ index: Int) -> Int? {
            lines[index].range(of: #"^[❯>›●]?\s*\d\.\s"#, options: .regularExpression).flatMap { range in
                lines[index][range].first { $0.isNumber }?.wholeNumberValue
            }
        }
        let pointer = lines.lastIndex { $0.hasPrefix("❯ ") || $0.hasPrefix("› ") }
        // The pointer can be on any of numbered choices; they begin at the 1.
        let numbered = pointer == nil || number(pointer!) != nil ? lines.indices.last { number($0) == 1 } : nil
        let choices = rows.lastIndex { $0.contains("⇆ select") } ?? numbered ?? pointer
        let end = choices.flatMap { $0 > start ? $0 : nil } ?? lines.count
        let command = ([String(lines[start].dropFirst(2))] + lines[(start + 1)..<end])
            .map { TextUtil.oneLine(TextUtil.showingHidden($0), limit: .max) }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !command.isEmpty else { return nil }
        // A command can hold the words of a question itself; then one above it began it.
        let above = question.map { q in lines[..<q].contains { $0.hasPrefix("$ ") } } ?? true
        return (first == nil || above ? "(The beginning may not be shown here: read it in the session before you answer)\n" : "") + TextUtil.whole(command)
    }

    /// Choices picked with the arrow keys, where a pointer marks the current one:
    ///
    ///     ❯ No, exit
    ///       Yes, I trust this folder
    ///
    /// Each option's keys move the pointer from where it is and press Return.
    static func parseCursorMenu(_ rows: [String]) -> [ActionOption] {
        func pointerColumn(_ row: String) -> Int? {
            let chars = Array(row)
            guard let first = chars.firstIndex(where: { $0 != " " && $0 != "│" }), chars[first] == "❯" || chars[first] == "›" else { return nil }
            guard let text = chars[(first + 1)...].firstIndex(where: { $0 != " " }) else { return nil }
            return text
        }
        func textColumn(_ row: String) -> Int? {
            Array(row).firstIndex(where: { $0 != " " && $0 != "│" })
        }
        func label(_ row: String, from column: Int) -> String {
            var text = String(Array(row)[column...]).trimmingCharacters(in: .whitespaces)
            if text.hasSuffix("│") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
            return TextUtil.oneLine(text, limit: 60)
        }
        guard let pointer = rows.lastIndex(where: { pointerColumn($0) != nil }), let column = pointerColumn(rows[pointer]) else { return [] }
        var top = pointer, bottom = pointer
        while top > 0, textColumn(rows[top - 1]) == column { top -= 1 }
        while bottom + 1 < rows.count, textColumn(rows[bottom + 1]) == column { bottom += 1 }
        guard bottom - top >= 1, bottom - top < 9 else { return [] }
        return (top...bottom).map { index in
            let moves = index < pointer ? String(repeating: "\u{1b}[A", count: pointer - index)
                                        : String(repeating: "\u{1b}[B", count: index - pointer)
            return ActionOption(label: label(rows[index], from: column), keys: moves + "\r")
        }
    }

    static func questionLine(_ rows: [String]) -> String? {
        if let last = rows.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), let asked = letterChoices(last), !asked.question.isEmpty {
            return asked.question
        }
        for row in rows.reversed() {
            let line = row.trimmingCharacters(in: CharacterSet(charactersIn: " │╭╮╰╯─┃"))
            let lower = line.lowercased()
            if lower.contains("do you want") || lower.contains("would you like") || (line.hasSuffix("?") && line.count > 8) {
                return TextUtil.oneLine(line, limit: 160)
            }
        }
        return nil
    }
}

public enum TextUtil {
    /// Collapses whitespace to single spaces and truncates with an ellipsis.
    public static func oneLine(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(max(0, limit - 1))) + "…"
    }

    /// What the user decides on, uncut. One too long to be shown says how much is missing.
    static func wholeLine(_ text: String, limit: Int = 20_000) -> String {
        whole(oneLine(text, limit: .max), limit: limit)
    }

    static func whole(_ line: String, limit: Int = 20_000) -> String {
        guard line.count > limit else { return line }
        return line.prefix(limit) + "… (\(line.count - limit) more characters are not shown here: read them in the session before you answer)"
    }

    /// Makes line breaks and invisible characters visible, in text the user decides on: a second command
    /// on a line of its own must not read as part of the first.
    public static func showingHidden(_ text: String) -> String {
        var out = ""
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar == "\t": out += " "
            case .control where scalar == "\n" || scalar == "\r", .lineSeparator, .paragraphSeparator: out += " ⏎ "
            // A joiner inside an emoji is no trick.
            case .format where scalar.value == 0x200D: out.unicodeScalars.append(scalar)
            case .control, .format: out += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Removes control characters and text-direction overrides from untrusted text.
    public static func sanitizeDisplay(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar.value < 0x20 && scalar != "\n" && scalar != "\t" { return false }
            if scalar.value == 0x7f { return false }
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { return false }
            if (0x200B...0x200F).contains(scalar.value) || scalar.value == 0xFEFF { return false }
            return true
        }))
    }

    /// Removes ANSI escape sequences, leaving printable text.
    public static func stripANSI(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var it = text.unicodeScalars.makeIterator()
        var pendingScalar: Unicode.Scalar?
        func next() -> Unicode.Scalar? {
            if let p = pendingScalar { pendingScalar = nil; return p }
            return it.next()
        }
        while let c = next() {
            guard c == "\u{1b}" else {
                if c.value >= 0x20 || c == "\n" || c == "\t" { out.append(c) }
                continue
            }
            guard let kind = next() else { break }
            if kind == "[" {
                while let p = next() { if (0x40...0x7e).contains(p.value) { break } }
            } else if kind == "]" || kind == "P" || kind == "_" || kind == "^" {
                while let p = next() {
                    if p == "\u{07}" { break }
                    if p == "\u{1b}" { _ = next(); break }
                }
            } else if kind == "(" || kind == ")" || kind == "#" {
                _ = next()
            }
        }
        return String(out)
    }

    public static func relativeTime(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 5 { return "now" }
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86_400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86_400)d"
    }
}

/// Settings handed to `claude --settings` so every Claude Code run reports to Splashdown.
public enum ClaudeHooks {
    public static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
                                "Notification", "Stop", "StopFailure", "SessionEnd", "Elicitation", "PermissionDenied"]

    public static func settingsJSON(ctlPath: String) -> String {
        var hooks: [String: Any] = [:]
        let command = "\(ShellQuote.quote(ctlPath)) hook"
        for event in events {
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5]]]
            if event == "PreToolUse" { entry["matcher"] = "AskUserQuestion" }
            if event == "PostToolUse" { entry["matcher"] = "*" }
            hooks[event] = [entry]
        }
        // The status line command is how Claude Code reports plan usage; `splashdownctl statusline`
        // records it and then runs the user's own status line, so nothing changes on screen.
        let statusLine: [String: Any] = ["type": "command", "command": "\(ShellQuote.quote(ctlPath)) statusline"]
        let data = try! JSONSerialization.data(withJSONObject: ["hooks": hooks, "statusLine": statusLine], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8)! + "\n"
    }

    public static func install(paths: SplashdownPaths, ctlPath: String) throws {
        try AtomicFile.write(settingsJSON(ctlPath: ctlPath), to: paths.claudeSettingsFile)
    }
}

// MARK: - Decoding hand-overs from other versions

extension PendingRequest {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.value(.kind, default: .permission)
        title = try c.value(.title, default: "")
        detail = try c.value(.detail, default: "")
        options = try c.lossyArray(ActionOption.self, forKey: .options)
    }
}

extension AgentTracker {
    /// Every key may be missing and an agent or mode this version does not know is forgotten,
    /// so a newer or older background service can take over the session (see Lenient.swift).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = c.lenient(AgentKind.self, forKey: .agent)
        state = try c.value(.state, default: .none)
        message = try c.value(.message, default: "")
        pending = c.lenient(PendingRequest.self, forKey: .pending)
        agentSessionID = try c.decodeIfPresent(String.self, forKey: .agentSessionID)
        hasStructuredSignal = try c.value(.hasStructuredSignal, default: false)
        mode = c.lenient(AgentMode.self, forKey: .mode)
        declaredAgent = c.lenient(AgentKind.self, forKey: .declaredAgent)
        lastScreenHash = try c.value(.lastScreenHash, default: 0)
        screenStableSince = try c.value(.screenStableSince, default: .distantPast)
        finishedScreenHash = try c.value(.finishedScreenHash, default: 0)
    }
}


// MARK: - Answers cut off by sleep

/// Claude Code ends an answer with "API Error: Your computer went to sleep mid-response. The response
/// above may be incomplete." when the Mac slept while it was streaming. Such a turn just stops; the
/// service types "continue" for it once the session has been quiet a moment.
public enum SleepResume {
    static let marker = "wenttosleepmid-response"

    /// How many of those notices the screen shows. Spaces and line breaks are ignored, so a notice
    /// wrapped across rows of a narrow terminal still counts.
    public static func notices(in rows: [String]) -> Int {
        let text = String(String.UnicodeScalarView(rows.joined().lowercased().unicodeScalars.filter { !$0.properties.isWhitespace }))
        return text.components(separatedBy: marker).count - 1
    }

    /// Seconds a new notice has to stand, with nothing printed, before "continue" is typed: the
    /// network is often not back the instant the Mac wakes.
    public static let settle: TimeInterval = 6
    /// A session younger than this is only looked at: a resumed conversation may redraw an old notice.
    public static let warmUp: TimeInterval = 30

    public enum Step: Equatable { case wait, resume }

    /// What to do on one look at the screen. `seen` is the count acted on (or accepted) so far;
    /// `noticedAt` when a new notice was first seen.
    public static func step(count: Int, seen: inout Int?, noticedAt: inout Date?, quietFor: TimeInterval,
                            age: TimeInterval, enabled: Bool, now: Date = Date(),
                            warmUp: TimeInterval = SleepResume.warmUp, settle: TimeInterval = SleepResume.settle) -> Step {
        guard let known = seen, age >= warmUp, enabled else {
            seen = count
            noticedAt = nil
            return .wait
        }
        guard count > known else {
            seen = count
            noticedAt = nil
            return .wait
        }
        let first = noticedAt ?? now
        noticedAt = first
        guard now.timeIntervalSince(first) >= settle, quietFor >= settle / 2 else { return .wait }
        seen = count
        noticedAt = nil
        return .resume
    }
}
