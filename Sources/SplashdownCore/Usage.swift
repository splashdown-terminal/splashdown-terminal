import Foundation

/// Adds up token usage from a Claude Code conversation transcript (one JSON object per line).
///
/// The file is read incrementally: each call picks up where the last one stopped, so
/// following a long conversation costs only the new lines.
public struct TranscriptScanner: Sendable {
    struct Counts: Sendable {
        var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
        /// List price of the response when it falls inside the window, otherwise 0.
        var windowCost = 0.0
    }

    public private(set) var usage = TokenUsage()
    /// Off for the weekly scan, which only prices responses.
    var countsSkills = true
    /// Responses stamped at or after this moment are also priced, into `windowCost`.
    public private(set) var windowStart: Date?
    /// List price in USD of the responses inside the window: the weight used to split a plan limit between sessions.
    public private(set) var windowCost = 0.0
    /// The name the conversation was last given with /rename.
    public private(set) var customTitle: String?
    var offset: UInt64 = 0
    var partial = Data()
    /// A response is written once per content block, each time with the same usage; count it once.
    var seen: [String: Counts] = [:]
    /// Skill uses already counted, by the id of their tool call or prompt.
    /// Each skill use by the id of its entry, so uses repeated in another transcript of the same
    /// conversation (a fork, a resume) count once when the session's transcripts are added up.
    public private(set) var skillUses: [String: String] = [:]

    public init(countsSkills: Bool = true) { self.countsSkills = countsSkills }

    /// Sets the window to price. A different window means reading the file again from the top.
    public mutating func setWindow(_ start: Date?) {
        guard start != windowStart else { return }
        self = TranscriptScanner(countsSkills: countsSkills)
        windowStart = start
    }

    /// Transcript files below a folder that were written to since `date`, subagent transcripts included.
    public static func transcripts(under root: String, modifiedSince date: Date) -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys,
                                                          options: [.skipsPackageDescendants]) else { return [] }
        var found: [String] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= date else { continue }
            found.append(url.path)
        }
        return found
    }

    /// Where Claude Code keeps the transcripts of the subagents a conversation started.
    public static func subagentTranscripts(of transcript: String) -> [String] {
        guard transcript.hasSuffix(".jsonl") else { return [] }
        let folder = String(transcript.dropLast(6)) + "/subagents"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { $0.hasSuffix(".jsonl") }.sorted().map { folder + "/" + $0 }
    }

    /// Reads whatever has been appended to the file since the last call. Returns true when totals changed.
    @discardableResult
    public mutating func scan(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset {
            // The file was replaced by a shorter one: start over.
            let window = windowStart
            self = TranscriptScanner(countsSkills: countsSkills)
            windowStart = window
        }
        guard size > offset else { return false }
        try? handle.seek(toOffset: offset)
        var changed = false
        while true {
            // A pool per megabyte: JSONSerialization leaves its objects to the autorelease pool, and a
            // background queue drains that only when the whole scan ends. Reading a week of transcripts
            // (4 GB here) held 4.3 GB until then; with this the peak stays near the largest single line.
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

    /// Feeds raw bytes; complete lines are counted, a trailing partial line waits for the rest.
    @discardableResult
    public mutating func ingest(_ data: Data) -> Bool {
        partial.append(data)
        // memchr over the raw bytes: Data's own firstIndex(of:) goes through its storage for every byte,
        // which made it most of the time spent reading a week of transcripts.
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

    /// Whether `data` contains `marker`, by memmem on the raw bytes.
    static func contains(_ data: Data, _ marker: Data) -> Bool {
        data.withUnsafeBytes { (d: UnsafeRawBufferPointer) in
            marker.withUnsafeBytes { (m: UnsafeRawBufferPointer) in
                guard let db = d.baseAddress, let mb = m.baseAddress else { return false }
                return memmem(db, d.count, mb, m.count) != nil
            }
        }
    }

    static let usageMarker = Data("\"usage\"".utf8)
    static let titleMarker = Data("\"custom-title\"".utf8)
    static let assistantMarker = Data("\"assistant\"".utf8)

    static let skillMarker = Data("\"Skill\"".utf8)
    static let commandMarker = Data("<command-name>".utf8)
    static let userMarker = Data("\"user\"".utf8)

    /// Counts a skill Claude called (a `Skill` tool call) or one typed as /name (a prompt with a
    /// `<command-name>` tag). The transcript's format is Claude Code's own and not documented; what
    /// this does not recognise is simply not counted.
    mutating func skillUse(_ data: Data) -> Bool {
        // Only a response can call one, and a call is a short line; tool output that merely
        // mentions "Skill" or a command tag is not parsed.
        // (Names that are not skills, such as /clear, are counted too; only names on disk are shown.)
        let called = TranscriptScanner.contains(data, TranscriptScanner.skillMarker)
            && TranscriptScanner.contains(data, TranscriptScanner.assistantMarker)
        // A typed command's tag comes first in its text, however long the pasted arguments after it.
        let head = data.prefix(4_096)
        let typed = TranscriptScanner.contains(head, TranscriptScanner.commandMarker) && TranscriptScanner.contains(head, TranscriptScanner.userMarker)
        guard called || typed, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        var changed = false
        func count(_ name: String, id: String) {
            let name = name.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard !name.isEmpty, !id.isEmpty, skillUses[id] == nil else { return }
            skillUses[id] = name
            usage.skills[name, default: 0] += 1
            changed = true
        }
        let content = (object["message"] as? [String: Any])?["content"]
        if called, object["type"] as? String == "assistant", let blocks = content as? [[String: Any]] {
            for block in blocks where block["type"] as? String == "tool_use" && block["name"] as? String == "Skill" {
                let input = block["input"] as? [String: Any]
                if let skill = input?["skill"] as? String ?? input?["command"] as? String { count(skill, id: block["id"] as? String ?? "") }
            }
        }
        // Typed: the text begins with the tag. A compaction summary may quote old tags further in.
        if typed, object["type"] as? String == "user", object["isMeta"] as? Bool != true, object["isCompactSummary"] as? Bool != true,
           let text = content as? String, text.drop(while: \.isWhitespace).hasPrefix("<command-"),
           let start = text.range(of: "<command-name>"), let end = text.range(of: "</command-name>", range: start.upperBound..<text.endIndex) {
            count(String(text[start.upperBound..<end.lowerBound]), id: object["uuid"] as? String ?? "")
        }
        return changed
    }

    mutating func line(_ data: Data) -> Bool {
        let skills = countsSkills && skillUse(data)
        return usageLine(data) || skills
    }

    mutating func usageLine(_ data: Data) -> Bool {
        // A title entry is a few hundred bytes; don't search megabytes of tool output for one.
        if data.count < 16_384, TranscriptScanner.contains(data, TranscriptScanner.titleMarker),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["type"] as? String == "custom-title",
           let title = (object["customTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            customTitle = title
            return false
        }
        // Most lines are prompts and tool output; only model responses carry usage.
        // Tool output can mention "usage" too and is often huge; only an assistant entry is worth parsing.
        guard data.count > 20, TranscriptScanner.contains(data, TranscriptScanner.usageMarker),
              TranscriptScanner.contains(data, TranscriptScanner.assistantMarker),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let raw = message["usage"] as? [String: Any] else { return false }
        let model = message["model"] as? String ?? ""
        guard model != "<synthetic>" else { return false }
        func int(_ key: String) -> Int { (raw[key] as? NSNumber)?.intValue ?? 0 }
        var counts = Counts(input: int("input_tokens"), output: int("output_tokens"),
                            cacheWrite: int("cache_creation_input_tokens"), cacheRead: int("cache_read_input_tokens"))
        let stamp = (object["timestamp"] as? String).flatMap(TranscriptScanner.date)
        if let windowStart, let stamp, stamp >= windowStart {
            let split = raw["cache_creation"] as? [String: Any]
            let hourWrites = (split?["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue ?? 0
            counts.windowCost = TokenPrice.cost(model: model, input: counts.input, output: counts.output, cacheWrite: counts.cacheWrite,
                                                cacheWriteOneHour: hourWrites, cacheRead: counts.cacheRead)
        }
        let key = (message["id"] as? String ?? object["uuid"] as? String ?? "") + "/" + (object["requestId"] as? String ?? "")
        if let old = seen[key] {
            usage.input -= old.input
            usage.output -= old.output
            usage.cacheWrite -= old.cacheWrite
            usage.cacheRead -= old.cacheRead
            windowCost -= old.windowCost
        } else {
            usage.messages += 1
        }
        seen[key] = counts
        usage.input += counts.input
        usage.output += counts.output
        usage.cacheWrite += counts.cacheWrite
        usage.cacheRead += counts.cacheRead
        windowCost += counts.windowCost
        if object["isSidechain"] as? Bool != true {
            usage.contextTokens = counts.input + counts.cacheWrite + counts.cacheRead
            if !model.isEmpty { usage.model = model }
        }
        if let stamp { usage.updatedAt = stamp }
        return true
    }

    // Made once: creating an ISO8601DateFormatter costs far more than parsing with one, and it was done
    // for every response read. Parsing with a shared formatter is thread-safe.
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) static let whole: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func date(_ text: String) -> Date? {
        fractional.date(from: text) ?? whole.date(from: text)
    }
}

/// API list prices, used only to weigh one session's use against another's: a response from a
/// large model, or one that writes a lot of output, takes more of a plan limit than its token count says.
public enum TokenPrice {
    /// USD per million tokens.
    public struct Rates: Equatable, Sendable {
        public var input: Double
        public var output: Double
        public var cacheRead: Double
    }

    /// Rates for a model id such as `claude-opus-5-5-20260101`. `promptTokens` matters for models priced by prompt length.
    public static func rates(model: String, promptTokens: Int = 0) -> Rates {
        var parts = model.lowercased().split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        let family = parts.first ?? ""
        // "5-5-20260101" → [5, 5]; the date at the end is not a version.
        let version = parts.dropFirst().prefix { $0.count <= 2 && Int($0) != nil }.compactMap(Int.init)
        let major = version.first ?? 0, minor = version.count > 1 ? version[1] : 0
        func rates(_ input: Double, read: Double) -> Rates { Rates(input: input, output: input * 5, cacheRead: read) }
        switch family {
        case "fable", "mythos":
            if major == 5, minor >= 2 { return rates(8, read: 0.2) }
            if major == 5, minor == 1 { return rates(10, read: 0.25) }
            return rates(10, read: 1)
        case "opus":
            if major == 5, minor >= 5 { return rates(4, read: 0.2) }
            if major == 4, minor <= 1 { return rates(15, read: 1.5) }
            return rates(5, read: 0.5)
        case "sonnet":
            if major == 5, minor >= 5 { return rates(2, read: 0.1) }
            if major == 5 { return rates(2, read: 0.2) }
            return rates(3, read: 0.3)
        case "haiku":
            if major >= 5 { return promptTokens > 100_000 ? rates(0.5, read: 0.05) : rates(0.1, read: 0.01) }
            return rates(1, read: 0.1)
        default:
            return rates(5, read: 0.5)
        }
    }

    /// USD for one response. `cacheWriteOneHour` is the part of `cacheWrite` kept for an hour, which costs more to write.
    public static func cost(model: String, input: Int, output: Int, cacheWrite: Int, cacheWriteOneHour: Int = 0, cacheRead: Int) -> Double {
        let rates = rates(model: model, promptTokens: input + cacheWrite + cacheRead)
        let hour = min(cacheWrite, max(0, cacheWriteOneHour))
        let tokens = Double(input) * rates.input + Double(output) * rates.output + Double(cacheRead) * rates.cacheRead
            + Double(cacheWrite - hour) * rates.input * 1.25 + Double(hour) * rates.input * 2
        return tokens / 1_000_000
    }
}

extension PlanUsage {
    /// When the weekly window now running began, to the hour, so a reset time that wobbles by seconds stays one window.
    public var weekStart: Date? {
        guard let reset = sevenDay?.resetsAt else { return nil }
        let start = reset.timeIntervalSince1970 - 7 * 24 * 3600
        return Date(timeIntervalSince1970: (start / 3600).rounded() * 3600)
    }

    /// The part of the week's limit one session took: the week's percentage split by cost.
    /// `sessionCost` and `allCost` are list prices of what was used since `weekStart`, on this Mac.
    public func weekShare(sessionCost: Double, allCost: Double) -> Double? {
        guard let week = sevenDay, weekStart != nil, allCost > 0, sessionCost >= 0 else { return nil }
        return week.usedPercent * min(1, sessionCost / allCost)
    }
}

/// What Claude Code passes to its status line command: the only place it reports plan limits.
public struct StatusLineReport: Equatable, Sendable {
    public var agentSessionID: String?
    public var transcriptPath: String?
    public var modelName: String?
    public var costUSD: Double?
    public var apiSeconds: Double?
    public var contextWindow: Int?
    public var contextPercent: Double?
    public var plan: PlanUsage?

    public init?(data: Data, now: Date = Date()) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        agentSessionID = json["session_id"] as? String
        transcriptPath = json["transcript_path"] as? String
        modelName = (json["model"] as? [String: Any])?["display_name"] as? String
        func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
        if let cost = json["cost"] as? [String: Any] {
            costUSD = number(cost["total_cost_usd"])
            apiSeconds = number(cost["total_api_duration_ms"]).map { $0 / 1000 }
        }
        if let context = json["context_window"] as? [String: Any] {
            contextWindow = number(context["context_window_size"]).map(Int.init)
            contextPercent = number(context["used_percentage"])
        }
        if let limits = json["rate_limits"] as? [String: Any] {
            func window(_ key: String) -> UsageWindow? {
                guard let raw = limits[key] as? [String: Any], let used = number(raw["used_percentage"]) else { return nil }
                return UsageWindow(usedPercent: min(100, max(0, used)),
                                   resetsAt: number(raw["resets_at"]).map { Date(timeIntervalSince1970: $0) },
                                   usedUSD: number(raw["used_usd"]), limitUSD: number(raw["limit_usd"]))
            }
            let usage = PlanUsage(fiveHour: window("five_hour"), sevenDay: window("seven_day"), spendLimit: window("spend_limit"), updatedAt: now)
            if !usage.isEmpty { plan = usage }
        }
    }
}

extension PlanUsage {
    /// Takes newer numbers, keeping a window the new report does not mention unless it has since reset.
    public func merging(_ newer: PlanUsage, now: Date = Date()) -> PlanUsage {
        func pick(_ old: UsageWindow?, _ new: UsageWindow?) -> UsageWindow? {
            if let new { return new }
            if let old, let reset = old.resetsAt, reset <= now { return nil }
            return old
        }
        return PlanUsage(fiveHour: pick(fiveHour, newer.fiveHour), sevenDay: pick(sevenDay, newer.sevenDay),
                         spendLimit: pick(spendLimit, newer.spendLimit), updatedAt: newer.updatedAt)
    }

    /// Windows whose reset time has passed no longer say anything.
    public func current(now: Date = Date()) -> PlanUsage {
        func live(_ window: UsageWindow?) -> UsageWindow? {
            if let window, let reset = window.resetsAt, reset <= now { return nil }
            return window
        }
        return PlanUsage(fiveHour: live(fiveHour), sevenDay: live(sevenDay), spendLimit: live(spendLimit), updatedAt: updatedAt)
    }
}

public enum TokenFormat {
    /// 950, 1.2k, 48k, 3.4M, 1.2B.
    public static func short(_ value: Int) -> String {
        let v = Double(value)
        func scaled(_ x: Double, _ suffix: String) -> String {
            let text = x >= 100 ? String(format: "%.0f", x) : String(format: "%.1f", x)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + suffix
        }
        if value < 1000 { return String(value) }
        if v < 999_950 { return scaled(v / 1000, "k") }
        if v < 999_950_000 { return scaled(v / 1_000_000, "M") }
        return scaled(v / 1_000_000_000, "B")
    }

    /// 14%, 2.3%, <0.1%, 0%.
    public static func percent(_ value: Double) -> String {
        if value <= 0 { return "0%" }
        if value < 0.05 { return "<0.1%" }
        if value >= 9.95 { return String(format: "%.0f%%", value) }
        let text = String(format: "%.1f", value)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "%"
    }

    public static func cost(_ usd: Double) -> String {
        usd < 10 ? String(format: "$%.2f", usd) : String(format: "$%.0f", usd)
    }

    /// "in 2h 14m", "in 3d 4h", "now".
    public static func until(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(date.timeIntervalSince(now))
        if seconds <= 0 { return "now" }
        if seconds < 60 { return "in under a minute" }
        let minutes = seconds / 60
        if minutes < 60 { return "in \(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "in \(hours)h \(minutes % 60)m" }
        return "in \(hours / 24)d \(hours % 24)h"
    }

    /// A readable model name from an id such as `claude-opus-5-5-20260101`.
    public static func modelName(_ id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().filter { Int($0) != nil }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }
}

/// The status line the user configured for Claude Code themselves, which Splashdown's own takes the place of.
public enum UserStatusLine {
    /// Where an administrator's Claude Code policy lives on macOS.
    public static let managedSettingsFile = "/Library/Application Support/ClaudeCode/managed-settings.json"

    /// The command to run so the user still sees their status line, or nil when they have none.
    ///
    /// Claude Code's own rules apply: `disableAllHooks` at any level turns the status line off, and an
    /// administrator's policy that disables hooks or allows only managed ones leaves only its own.
    public static func command(payload: Data, environment: [String: String], managedFile: String = managedSettingsFile) -> String? {
        let config = SkillCatalog.claudeHome(environment: environment).path
        func settings(_ file: String) -> [String: Any]? {
            guard let data = FileManager.default.contents(atPath: file) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        func statusCommand(_ json: [String: Any]) -> String? {
            guard let line = json["statusLine"] as? [String: Any], let command = line["command"] as? String else { return nil }
            return command.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func usable(_ command: String?) -> String? {
            // Never call ourselves.
            guard let command, !command.isEmpty, !(command.contains("splashdownctl") && command.contains("statusline")) else { return nil }
            return command
        }
        if let managed = settings(managedFile) {
            if managed["disableAllHooks"] as? Bool == true { return nil }
            if let own = statusCommand(managed) { return usable(own) }
            if managed["allowManagedHooksOnly"] as? Bool == true { return nil }
        }
        var files: [String] = []
        if let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
           let project = (json["workspace"] as? [String: Any])?["project_dir"] as? String ?? json["cwd"] as? String {
            files += [project + "/.claude/settings.local.json", project + "/.claude/settings.json"]
        }
        files.append(config + "/settings.json")
        let found = files.compactMap(settings)
        if found.contains(where: { $0["disableAllHooks"] as? Bool == true }) { return nil }
        for json in found {
            if let command = statusCommand(json) { return usable(command) }
        }
        return nil
    }
}
