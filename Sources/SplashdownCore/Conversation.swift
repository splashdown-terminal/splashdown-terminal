import Foundation

/// One thing the agent did with a tool, as a single line a person can read.
public struct ConversationStep: Equatable, Sendable {
    public enum Kind: String, Sendable { case edit, read, command, search, web, agent, other }
    public var kind: Kind
    /// "Edited Foo.swift", "Run the tests", "Searched for “retry”".
    public var text: String
    /// The file an edit or a read was about.
    public var target: String?
    public var failed = false

    public init(kind: Kind, text: String, target: String? = nil, failed: Bool = false) {
        self.kind = kind
        self.text = text
        self.target = target
        self.failed = failed
    }
}

/// What a turn holds, in the order it happened.
public enum ConversationEntry: Equatable, Sendable {
    /// Something the agent wrote for the user.
    case text(String)
    case step(ConversationStep)
    /// A plan the agent put forward for approval.
    case plan(String)
    /// A short remark about what happened: a question asked, an interruption, a recap.
    case note(String)
    /// Something that went wrong and the user should know about.
    case problem(String)
}

/// One prompt and everything that followed it, up to the next prompt.
public struct ConversationTurn: Identifiable, Equatable, Sendable {
    public enum Opening: String, Sendable {
        /// Something the user wrote.
        case prompt
        /// A /command or a !command the user typed.
        case command
        /// Something other than the user set the agent to work: a background task that finished, a
        /// message from another agent, a timer.
        case event
        /// The conversation went on without a prompt: its start was not read, or it was summarised.
        case none
    }

    public var id: Int
    public var opening: Opening
    public var prompt: String
    public var at: Date?
    public var entries: [ConversationEntry] = []
    /// How long the agent worked on it, when it said.
    public var seconds: Int?
    /// The entry of the transcript the prompt answers (its parent there). Two prompts with the same
    /// one are two tries at the same place: the user took the first back.
    var parent: String?

    public init(id: Int, opening: Opening, prompt: String = "", at: Date? = nil, entries: [ConversationEntry] = [], seconds: Int? = nil) {
        self.id = id
        self.opening = opening
        self.prompt = prompt
        self.at = at
        self.entries = entries
        self.seconds = seconds
    }

    public var steps: [ConversationStep] {
        entries.compactMap { if case .step(let step) = $0 { return step } else { return nil } }
    }

    /// Where the answer starts: the text after the last tool call. A turn that ends on a tool call
    /// (still at work, interrupted, waiting for a go-ahead) shows the last thing said instead.
    var answerStart: Int? {
        var lastText: Int?
        for index in entries.indices.reversed() {
            switch entries[index] {
            case .text: lastText = index
            case .step: return lastText ?? entries[..<index].lastIndex { if case .text = $0 { return true } else { return false } }
            case .plan, .note, .problem:
                // A plan or a remark between two texts does not split the answer.
                continue
            }
        }
        return lastText
    }

    /// The agent's answer: what it wrote once the work was done.
    public var answer: [String] {
        guard let start = answerStart else { return [] }
        var texts: [String] = []
        for entry in entries[start...] {
            switch entry {
            case .text(let text): texts.append(text)
            case .step: return texts
            case .plan, .note, .problem: continue
            }
        }
        return texts
    }

    /// Plans, questions, interruptions and problems: few, and each worth reading.
    public var highlights: [ConversationEntry] {
        entries.filter {
            switch $0 {
            case .plan, .note, .problem: return true
            case .text, .step: return false
            }
        }
    }

    /// What is shown under the work line, in the order it happened: the answer, with the plans,
    /// questions, interruptions and problems where they came.
    public var shown: [ConversationEntry] {
        let start = answerStart
        var answering = false
        var result: [ConversationEntry] = []
        for (index, entry) in entries.enumerated() {
            if index == start { answering = true }
            switch entry {
            case .text: if answering { result.append(entry) }
            case .step: answering = false
            case .plan, .note, .problem: result.append(entry)
            }
        }
        return result
    }

    /// What the agent said and did on the way to the answer, in order.
    public var work: [ConversationEntry] {
        let start = answerStart
        var answering = false
        var result: [ConversationEntry] = []
        for (index, entry) in entries.enumerated() {
            if index == start { answering = true }
            switch entry {
            case .text: if !answering { result.append(entry) }
            case .step:
                answering = false
                result.append(entry)
            case .plan, .note, .problem: continue
            }
        }
        return result
    }

    /// The work in one line: "Edited Models.swift and Config.swift · ran 4 commands · read 3 files".
    public var summary: String? {
        let steps = self.steps
        guard !steps.isEmpty else { return nil }
        var parts: [String] = []
        var edited: [String] = []
        for step in steps where step.kind == .edit {
            let name = ((step.target ?? "") as NSString).lastPathComponent
            if !name.isEmpty, !edited.contains(name) { edited.append(name) }
        }
        if !edited.isEmpty {
            let shown = edited.prefix(3).joined(separator: ", ")
            parts.append("edited \(shown)" + (edited.count > 3 ? " and \(edited.count - 3) more" : ""))
        }
        func count(_ kind: ConversationStep.Kind) -> Int { steps.filter { $0.kind == kind }.count }
        func add(_ kind: ConversationStep.Kind, _ one: String, _ many: String) {
            let n = count(kind)
            if n > 0 { parts.append(n == 1 ? one : "\(n) \(many)") }
        }
        // Edits without a file name (a tool this build does not know the shape of) are still counted.
        if edited.isEmpty { add(.edit, "made 1 edit", "edits") }
        add(.command, "ran 1 command", "commands run")
        var read: Set<String> = []
        for step in steps where step.kind == .read { read.insert(step.target ?? step.text) }
        if !read.isEmpty { parts.append(read.count == 1 ? "read 1 file" : "read \(read.count) files") }
        add(.search, "1 search", "searches")
        add(.web, "1 web lookup", "web lookups")
        add(.agent, "1 subagent", "subagents")
        add(.other, "1 other step", "other steps")
        let failed = steps.filter(\.failed).count
        if failed > 0 { parts.append("\(failed) failed") }
        var line = parts.joined(separator: " · ")
        line = line.prefix(1).uppercased() + line.dropFirst()
        if let seconds, seconds >= 1 { line = "\(ConversationTurn.duration(seconds)) · " + line }
        return line
    }

    /// "42s", "6m 49s", "1h 05m".
    public static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(String(format: "%02d", seconds % 60))s" }
        return "\(seconds / 3600)h \(String(format: "%02d", seconds % 3600 / 60))m"
    }
}

/// Reads a Claude Code conversation transcript (one JSON object per line) into what a person wants
/// to read of it: what was asked, what was answered, and one line for each thing done in between.
/// Tool output, thinking, reminders to the model and the file's bookkeeping are left out.
///
/// The file is read incrementally: each call picks up where the last one stopped. The format is
/// Claude Code's own and not documented; what this does not recognise is passed over.
public struct ConversationReader: Sendable {
    public private(set) var turns: [ConversationTurn] = []
    var offset: UInt64 = 0
    var partial = Data()
    var nextID = 0
    /// Where each tool call is, by its id, so its result can mark it as failed.
    var calls: [String: (turn: Int, entry: Int)] = [:]
    /// Questions the agent asked through its question tool, waiting for their answers.
    var questions: Set<String> = []
    /// The parent of the line being read.
    var lineParent: String?

    /// The oldest turns go when a conversation is longer than this.
    public static let maxTurns = 400
    /// A line longer than this that holds tool output is not parsed: it is megabytes of file content.
    static let largeLine = 48_000
    static let maxText = 120_000

    public init() {}

    /// Reads whatever has been appended to the file since the last call. Returns true when the turns changed.
    @discardableResult
    public mutating func scan(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        var changed = false
        if size < offset {
            // The file was replaced by a shorter one: start over.
            changed = !turns.isEmpty
            self = ConversationReader()
        }
        guard size > offset else { return changed }
        try? handle.seek(toOffset: offset)
        while true {
            let more: Bool = autoreleasepool {
                let chunk = (try? handle.read(upToCount: 1 << 20)) ?? Data()
                if chunk.isEmpty { return false }
                offset += UInt64(chunk.count)
                if ingest(chunk) { changed = true }
                return true
            }
            if !more { break }
        }
        return changed
    }

    /// Feeds raw bytes; complete lines are read, a trailing partial line waits for the rest.
    @discardableResult
    public mutating func ingest(_ data: Data) -> Bool {
        partial.append(data)
        let first = partial.startIndex
        var lines: [Range<Int>] = []
        var rest = 0
        partial.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var start = 0
            while start < raw.count, let hit = memchr(base + start, 0x0a, raw.count - start) {
                let end = UnsafeRawPointer(hit) - base
                lines.append(start..<end)
                start = end + 1
            }
            rest = start
        }
        var changed = false
        for range in lines where line(partial[(first + range.lowerBound)..<(first + range.upperBound)]) { changed = true }
        partial = Data(partial[(first + rest)...])
        return changed
    }

    static let userMarker = Data("\"type\":\"user\"".utf8)
    static let assistantMarker = Data("\"type\":\"assistant\"".utf8)
    static let systemMarker = Data("\"type\":\"system\"".utf8)
    static let queuedMarker = Data("\"queued_command\"".utf8)
    static let resultMarker = Data("\"type\":\"tool_result\"".utf8)

    mutating func line(_ data: Data) -> Bool {
        guard data.count > 20 else { return false }
        // Most of the file is bookkeeping (requests, snapshots, records); only four kinds of line matter.
        let user = TranscriptScanner.contains(data, ConversationReader.userMarker)
        let wanted = user || TranscriptScanner.contains(data, ConversationReader.assistantMarker)
            || TranscriptScanner.contains(data, ConversationReader.systemMarker)
            || TranscriptScanner.contains(data, ConversationReader.queuedMarker)
        guard wanted else { return false }
        if user, data.count > ConversationReader.largeLine, TranscriptScanner.contains(data, ConversationReader.resultMarker) {
            return largeResult(data)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        // What subagents say among themselves is not the conversation.
        if object["isSidechain"] as? Bool == true { return false }
        let stamp = (object["timestamp"] as? String).flatMap(TranscriptScanner.date)
        lineParent = object["parentUuid"] as? String
        switch object["type"] as? String {
        case "user": return userEntry(object, at: stamp)
        case "assistant": return assistantEntry(object, at: stamp)
        case "system": return systemEntry(object, at: stamp)
        case "attachment": return attachment(object, at: stamp)
        default: return false
        }
    }

    static let errorMarker = Data("\"is_error\":true".utf8)
    static let callMarker = Data("\"tool_use_id\":\"".utf8)

    /// A tool result too large to parse: megabytes of output are not read, but a failure is still marked.
    mutating func largeResult(_ data: Data) -> Bool {
        guard TranscriptScanner.contains(data, ConversationReader.errorMarker),
              let marker = data.range(of: ConversationReader.callMarker),
              // Several results on one line: which of them failed cannot be told without reading it all.
              data[marker.upperBound...].range(of: ConversationReader.callMarker) == nil else { return false }
        let rest = data[marker.upperBound...].prefix(120)
        guard let end = rest.firstIndex(of: UInt8(ascii: "\"")), let id = String(data: rest[..<end], encoding: .utf8) else { return false }
        return fail(id)
    }

    /// Marks the step of a tool call as failed. Returns whether it changed.
    mutating func fail(_ id: String) -> Bool {
        guard let place = calls[id], let index = turns.firstIndex(where: { $0.id == place.turn }),
              turns[index].entries.indices.contains(place.entry), case .step(var step) = turns[index].entries[place.entry], !step.failed else { return false }
        step.failed = true
        turns[index].entries[place.entry] = .step(step)
        return true
    }

    // MARK: Entries

    mutating func userEntry(_ object: [String: Any], at stamp: Date?) -> Bool {
        let content = (object["message"] as? [String: Any])?["content"]
        var changed = false
        var texts: [String] = []
        if let text = content as? String {
            texts.append(text)
        } else if let blocks = content as? [[String: Any]] {
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    // What Claude Code puts beside a prompt (the file open in the editor, a reminder) is a block of its own.
                    if let text = block["text"] as? String, !ConversationReader.isHarness(text) { texts.append(text) }
                case "tool_result":
                    if result(block, of: object) { changed = true }
                default: break
                }
            }
        }
        let text = texts.joined(separator: "\n")
        // Only what a person wrote is a prompt. What a background task or another agent sent is not read
        // out, but what Claude does about it is kept apart from the answer to the last prompt.
        if let origin = object["origin"] as? [String: Any], let kind = origin["kind"] as? String, kind != "human" {
            guard !text.isEmpty else { return changed }
            return woken(kind == "task-notification" ? ConversationReader.taskEvent : ConversationReader.peerEvent, at: stamp) || changed
        }
        // Notes to the model, and the summary a long conversation is replaced with.
        if object["isMeta"] as? Bool == true || object["isCompactSummary"] as? Bool == true { return changed }
        guard !text.isEmpty else { return changed }
        return said(text, at: stamp) || changed
    }

    /// Takes in the result of a tool call. Returns whether anything shown changed.
    mutating func result(_ block: [String: Any], of object: [String: Any]) -> Bool {
        guard let id = block["tool_use_id"] as? String else { return false }
        if questions.remove(id) != nil {
            let answers = (object["toolUseResult"] as? [String: Any])?["answers"] as? [String: Any] ?? [:]
            let given = answers.values.compactMap { $0 as? String }.filter { !$0.isEmpty }.sorted()
            if !given.isEmpty {
                append(.note("You answered: " + ConversationReader.clip(given.joined(separator: "; "), 400)), at: nil)
                return true
            }
            return false
        }
        guard block["is_error"] as? Bool == true else { return false }
        return fail(id)
    }

    mutating func assistantEntry(_ object: [String: Any], at stamp: Date?) -> Bool {
        guard let message = object["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { return false }
        let synthetic = message["model"] as? String == "<synthetic>"
        let failure = object["isApiErrorMessage"] as? Bool == true
        var changed = false
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if failure {
                    append(.problem(ConversationReader.clip(text, 600)), at: stamp)
                } else if synthetic {
                    // Claude Code's own filler, such as "No response requested."
                    continue
                } else {
                    append(.text(ConversationReader.clip(text, ConversationReader.maxText)), at: stamp)
                }
                changed = true
            case "tool_use":
                if call(block, at: stamp) { changed = true }
            default: break // Thinking, and whatever comes later.
            }
        }
        return changed
    }

    mutating func call(_ block: [String: Any], at stamp: Date?) -> Bool {
        let name = block["name"] as? String ?? ""
        let input = block["input"] as? [String: Any] ?? [:]
        let id = block["id"] as? String ?? ""
        func string(_ key: String) -> String? {
            (input[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func file(_ path: String?) -> String { path.map { ($0 as NSString).lastPathComponent } ?? "a file" }
        let step: ConversationStep
        switch name {
        case "AskUserQuestion":
            let asked = (input["questions"] as? [[String: Any]] ?? []).compactMap { $0["question"] as? String }
            guard !asked.isEmpty else { return false }
            if !id.isEmpty { questions.insert(id) }
            append(.note("Claude asked: " + ConversationReader.clip(asked.joined(separator: " "), 600)), at: stamp)
            return true
        case "ExitPlanMode":
            guard let plan = string("plan") else { return false }
            append(.plan(ConversationReader.clip(plan, ConversationReader.maxText)), at: stamp)
            return true
        case "Edit", "MultiEdit":
            step = ConversationStep(kind: .edit, text: "Edited \(file(string("file_path")))", target: string("file_path"))
        case "Write":
            step = ConversationStep(kind: .edit, text: "Wrote \(file(string("file_path")))", target: string("file_path"))
        case "NotebookEdit":
            step = ConversationStep(kind: .edit, text: "Edited \(file(string("notebook_path")))", target: string("notebook_path"))
        case "Read":
            step = ConversationStep(kind: .read, text: "Read \(file(string("file_path")))", target: string("file_path"))
        case "Bash":
            let what = string("description") ?? string("command").map { TextUtil.oneLine($0, limit: 100) } ?? "a command"
            step = ConversationStep(kind: .command, text: "Ran: " + ConversationReader.clip(TextUtil.oneLine(what, limit: 140), 140))
        case "Grep", "Glob":
            step = ConversationStep(kind: .search, text: "Searched for \u{201C}\(TextUtil.oneLine(string("pattern") ?? "", limit: 80))\u{201D}")
        case "WebSearch":
            step = ConversationStep(kind: .web, text: "Searched the web: \(TextUtil.oneLine(string("query") ?? "", limit: 100))")
        case "WebFetch":
            let host = string("url").flatMap { URL(string: $0)?.host } ?? string("url") ?? "a page"
            step = ConversationStep(kind: .web, text: "Read \(TextUtil.oneLine(host, limit: 80))")
        case "Agent", "Task":
            step = ConversationStep(kind: .agent, text: "Subagent: \(TextUtil.oneLine(string("description") ?? "a task", limit: 100))")
        case "Skill":
            step = ConversationStep(kind: .other, text: "Used the skill \(string("skill") ?? string("command") ?? "")")
        default:
            step = ConversationStep(kind: .other, text: ConversationReader.toolName(name))
        }
        var clean = step
        clean.text = TextUtil.sanitizeDisplay(step.text)
        append(.step(clean), at: stamp)
        if !id.isEmpty, let turn = turns.last { calls[id] = (turn.id, turn.entries.count - 1) }
        return true
    }

    /// `mcp__claude-in-chrome__navigate` → "claude-in-chrome: navigate"; other names as they are.
    static func toolName(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name.isEmpty ? "A tool" : name }
        let parts = name.dropFirst(5).components(separatedBy: "__")
        guard parts.count >= 2 else { return String(name.dropFirst(5)) }
        return parts[0] + ": " + parts.dropFirst().joined(separator: " ").replacingOccurrences(of: "_", with: " ")
    }

    mutating func systemEntry(_ object: [String: Any], at stamp: Date?) -> Bool {
        switch object["subtype"] as? String {
        case "turn_duration":
            guard let ms = (object["durationMs"] as? NSNumber)?.doubleValue, ms >= 0, !turns.isEmpty else { return false }
            turns[turns.count - 1].seconds = Int((ms / 1000).rounded())
            return true
        case "compact_boundary":
            begin(.none, "", at: stamp)
            append(.note("The conversation before this was summarised to make room."), at: stamp)
            return true
        case "away_summary":
            guard var text = object["content"] as? String else { return false }
            text = text.replacingOccurrences(of: "(turn off recaps in /config)", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return false }
            append(.note("Recap: " + ConversationReader.clip(text, 1_200)), at: stamp)
            return true
        case "scheduled_task_fire":
            return woken(ConversationReader.timerEvent, at: stamp)
        case "local_command":
            guard object["isMeta"] as? Bool != true, let text = object["content"] as? String else { return false }
            return said(text, at: stamp)
        default:
            return false
        }
    }

    /// A prompt typed while the agent was at work is recorded as an attachment, and only there.
    mutating func attachment(_ object: [String: Any], at stamp: Date?) -> Bool {
        guard let attachment = object["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command" else { return false }
        // Words alone, or blocks as in a prompt (with a picture, say).
        let blocks = (attachment["prompt"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
        let text = attachment["prompt"] as? String ?? blocks.filter { !ConversationReader.isHarness($0) }.joined(separator: "\n")
        guard !text.isEmpty else { return false }
        let when = (attachment["timestamp"] as? String).flatMap(TranscriptScanner.date) ?? stamp
        let kind = (attachment["origin"] as? [String: Any])?["kind"] as? String
        if kind == "task-notification" || attachment["commandMode"] as? String == "task-notification" {
            return woken(ConversationReader.taskEvent, at: when)
        }
        if let kind, kind != "human" { return woken(ConversationReader.peerEvent, at: when) }
        guard attachment["commandMode"] as? String ?? "prompt" == "prompt" else { return false }
        return said(text, at: when)
    }

    // MARK: What the user typed

    /// Tags Claude Code wraps around text that is not the user's own words.
    static let harnessTags = ["local-command-caveat", "bash-stdout", "bash-stderr", "user-prompt-submit-hook", "system-reminder", "tools-used-before-summary",
                              "user-memory-input", "ide_opened_file", "ide_selection", "ide_diagnostics", "command-stdout"]

    /// Whether the text is one of Claude Code's own blocks that says nothing to the reader.
    static func isHarness(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A block has its closing tag; the opening one alone is a word the user wrote.
        return harnessTags.contains { (trimmed.hasPrefix("<\($0)>") || trimmed.hasPrefix("<\($0) ")) && trimmed.contains("</\($0)>") }
    }

    /// Takes in text recorded as coming from the user: a prompt, a command, or something Claude Code
    /// wrote in the user's name. Returns whether anything was added.
    mutating func said(_ raw: String, at stamp: Date?) -> Bool {
        var text = raw
        for tag in ["system-reminder", "ide_opened_file", "ide_selection", "ide_diagnostics"] { text = ConversationReader.removing(tag, from: text) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.hasPrefix("[Request interrupted by user") {
            append(.note(text.contains("tool use") ? "You stopped Claude before it used a tool." : "You interrupted Claude."), at: stamp)
            return true
        }
        if text.hasPrefix("<command-name>") || text.hasPrefix("<command-message>") {
            guard let name = ConversationReader.inside("command-name", of: text)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return false }
            let arguments = ConversationReader.inside("command-args", of: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let command = (name.hasPrefix("/") ? name : "/" + name) + (arguments.isEmpty ? "" : " " + arguments)
            begin(.command, ConversationReader.clip(command, 2_000), at: stamp)
            return true
        }
        if text.hasPrefix("<bash-input>") {
            guard let command = ConversationReader.inside("bash-input", of: text)?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else { return false }
            begin(.command, "! " + ConversationReader.clip(command, 2_000), at: stamp)
            return true
        }
        for tag in ["local-command-stdout", "local-command-stderr"] where text.hasPrefix("<\(tag)>") {
            let output = ConversationReader.plain(ConversationReader.inside(tag, of: text) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !output.isEmpty else { return false }
            append(.note(ConversationReader.clip(output, 600)), at: stamp)
            return true
        }
        func wrapped(_ tag: String) -> Bool { text.hasPrefix("<\(tag)>") || text.hasPrefix("<\(tag) ") }
        if wrapped("task-notification") { return woken(ConversationReader.taskEvent, at: stamp) }
        if ["agent-message", "cross-session-message", "teammate-message"].contains(where: wrapped) { return woken(ConversationReader.peerEvent, at: stamp) }
        if ConversationReader.isHarness(text) { return false }
        // Pasted text is part of what was asked; the tags around it are not.
        text = text.replacingOccurrences(of: #"</?pasted_content[^>]*>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        text = ConversationReader.clip(text, ConversationReader.maxText)
        // Recorded twice (as the prompt and as a queued one): once is enough.
        if let last = turns.last, last.opening == .prompt, last.prompt == text, last.entries.isEmpty { return false }
        begin(.prompt, text, at: stamp)
        return true
    }

    static let taskEvent = "A background task finished"
    static let peerEvent = "Another agent reported back"
    static let timerEvent = "A timer woke Claude"

    /// Something other than the user set Claude to work. Returns whether a new turn began: one that
    /// arrives while Claude is in the middle of the work is part of that work, and several in a row
    /// with nothing done between them are one.
    @discardableResult
    mutating func woken(_ what: String, at stamp: Date?) -> Bool {
        guard let last = turns.last else { return false }
        if last.opening == .event, last.entries.isEmpty { return false }
        // Only once Claude has said its piece is what follows something new.
        guard let latest = last.entries.last(where: { if case .note = $0 { return false } else { return true } }) else { return false }
        if case .step = latest { return false }
        begin(.event, what, at: stamp)
        return true
    }

    mutating func begin(_ opening: ConversationTurn.Opening, _ prompt: String, at stamp: Date?) {
        // An empty turn that only marked a place gives way, and so does news of an event nothing came of.
        if let last = turns.last, last.opening == .none || last.opening == .event, last.entries.isEmpty { turns.removeLast() }
        var turn = ConversationTurn(id: nextID, opening: opening, prompt: prompt, at: stamp)
        if opening == .prompt || opening == .command, let parent = lineParent {
            // A second try at the same place: the first, and all that came of it, was taken back
            // (a rewind, or an interruption and another go). Claude Code no longer shows it either.
            if let taken = turns.firstIndex(where: { $0.parent == parent }) { turns.removeSubrange(taken...) }
            turn.parent = parent
        }
        turns.append(turn)
        nextID += 1
        if turns.count > ConversationReader.maxTurns {
            turns.removeFirst(turns.count - ConversationReader.maxTurns)
            let oldest = turns.first?.id ?? 0
            calls = calls.filter { $0.value.turn >= oldest }
        }
    }

    mutating func append(_ entry: ConversationEntry, at stamp: Date?) {
        // Work after a typed command (/model, /rename) belongs to no prompt; neither does the start of a file read from the middle.
        if turns.isEmpty || turns.last?.opening == .command, isWork(entry) { begin(.none, "", at: stamp) }
        if turns.isEmpty { begin(.none, "", at: stamp) }
        turns[turns.count - 1].entries.append(entry)
        if turns[turns.count - 1].at == nil { turns[turns.count - 1].at = stamp }
    }

    func isWork(_ entry: ConversationEntry) -> Bool {
        switch entry {
        case .text, .step, .plan, .problem: return true
        case .note: return false
        }
    }

    // MARK: Text

    /// The text within a limit, and without characters that would change how the rest is displayed
    /// (control characters, text-direction overrides): it comes from the model and from what it read.
    static func clip(_ text: String, _ limit: Int) -> String {
        let clean = TextUtil.sanitizeDisplay(text)
        return clean.count > limit ? String(clean.prefix(limit)) + "…" : clean
    }

    /// The text between `<tag>` and `</tag>`, the first time they occur.
    static func inside(_ tag: String, of text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>"), let end = text.range(of: "</\(tag)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }

    /// The text without any `<tag>…</tag>` blocks.
    static func removing(_ tag: String, from text: String) -> String {
        guard text.contains("<\(tag)>") else { return text }
        var result = text
        while let start = result.range(of: "<\(tag)>") {
            // Only a whole block: the tag alone is a word the user wrote.
            guard let end = result.range(of: "</\(tag)>", range: start.upperBound..<result.endIndex) else { break }
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return result
    }

    /// Text without terminal colour codes.
    static func plain(_ text: String) -> String {
        guard text.contains("\u{1b}") else { return text }
        return text.replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

/// What Claude Code draws at the foot of its screen: the box the prompt is typed in, between two
/// rules, and under it a line or two of its own (the mode, a hint, a menu while one is open).
public enum ClaudeScreen {
    /// A rule across the screen. The upper one of the prompt's box may carry the session's name at its end.
    static func isRule(_ row: String) -> Bool {
        let trimmed = row.trimmingCharacters(in: .whitespaces)
        return trimmed.prefix(8).count == 8 && trimmed.prefix(8).allSatisfy { $0 == "─" }
    }

    /// What Claude Code starts the prompt's line with: for a prompt, a shell command, a note to remember, a background task.
    static let marks: Set<Character> = ["❯", ">", "›", "!", "#", "&"]

    /// How many rows at the foot of the screen hold the prompt's box and what is under it, given the
    /// rows on screen from the top. Nil when there is no such box to be seen (a question is up, another
    /// program has the screen, the screen is scrolled back).
    public static func promptRows(in rows: [String]) -> Int? {
        guard let lower = rows.lastIndex(where: isRule), rows.count - lower <= 14,
              let upper = rows[..<lower].lastIndex(where: isRule), (2...14).contains(lower - upper) else { return nil }
        // Between the two is what is being typed, after the prompt's mark: two rules in an answer or
        // around a question are not the box.
        let first = rows[upper + 1].trimmingCharacters(in: .whitespaces)
        guard let mark = first.first, marks.contains(mark) else { return nil }
        let count = rows.count - upper
        return count <= 24 ? count : nil
    }
}
