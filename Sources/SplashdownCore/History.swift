import Foundation

/// One prompt typed to an AI agent.
public struct PromptRecord: Codable, Equatable, Sendable {
    public var text: String
    public var sessionID: ID?
    public var agentSessionID: String?
    public var project: String?
    public var agent: String
    public var date: Date
    /// Typed by Splashdown itself (a context's start prompt), not by the user.
    public var auto: Bool?

    public init(text: String, sessionID: ID? = nil, agentSessionID: String? = nil, project: String? = nil,
                agent: String = "claude", date: Date = Date(), auto: Bool? = nil) {
        self.text = text
        self.sessionID = sessionID
        self.agentSessionID = agentSessionID
        self.project = project
        self.agent = agent
        self.date = date
        self.auto = auto
    }
}

extension PromptRecord {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        sessionID = try c.decodeIfPresent(ID.self, forKey: .sessionID)
        agentSessionID = try c.decodeIfPresent(String.self, forKey: .agentSessionID)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        agent = try c.value(.agent, default: "claude")
        date = try c.value(.date, default: Date())
        auto = (try? c.decodeIfPresent(Bool.self, forKey: .auto)) ?? nil
    }
}

public enum PromptHistory {
    /// Appends a prompt to Splashdown's own log (one JSON object per line).
    public static func append(_ record: PromptRecord, to url: URL) {
        guard var data = try? JSONStore.encoder().encode(record) else { return }
        data.append(0x0a)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? AtomicFile.write(data, to: url)
        }
    }

    public static func loadOwn(_ url: URL, limit: Int = 5000) -> [PromptRecord] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONStore.decoder()
        let records = text.split(separator: "\n").compactMap { try? decoder.decode(PromptRecord.self, from: Data($0.utf8)) }
        return Array(records.suffix(limit))
    }

    /// Reads Claude Code's `history.jsonl` (`display`, `project`, `sessionId`, `timestamp` in ms).
    public static func loadClaude(_ url: URL, limit: Int = 5000) -> [PromptRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        var records: [PromptRecord] = []
        for line in data.split(separator: 0x0a).suffix(limit) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let display = object["display"] as? String, !display.isEmpty else { continue }
            let ms = (object["timestamp"] as? Double) ?? 0
            records.append(PromptRecord(text: display, agentSessionID: object["sessionId"] as? String,
                                        project: object["project"] as? String, agent: "claude",
                                        date: Date(timeIntervalSince1970: ms / 1000)))
        }
        return records
    }

    /// Reads Codex's `history.jsonl` (`text`, `session_id`, `ts` in seconds).
    public static func loadCodex(_ url: URL, limit: Int = 5000) -> [PromptRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        var records: [PromptRecord] = []
        for line in data.split(separator: 0x0a).suffix(limit) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let text = object["text"] as? String, !text.isEmpty else { continue }
            let ts = (object["ts"] as? Double) ?? 0
            records.append(PromptRecord(text: text, agentSessionID: object["session_id"] as? String, agent: "codex",
                                        date: Date(timeIntervalSince1970: ts)))
        }
        return records
    }

    /// Merges sources, newest first, dropping repeats of the same prompt in the same conversation.
    public static func merged(_ sources: [[PromptRecord]], limit: Int = 4000) -> [PromptRecord] {
        var seen = Set<String>()
        var result: [PromptRecord] = []
        for record in sources.joined().sorted(by: { $0.date > $1.date }) {
            let key = (record.agentSessionID ?? record.sessionID ?? "") + "\u{0}" + record.text
            if seen.insert(key).inserted { result.append(record) }
            if result.count >= limit { break }
        }
        return result
    }

    public static func searchItems(_ records: [PromptRecord], sessionForAgentID: [String: ID] = [:]) -> [SearchItem] {
        records.enumerated().map { index, record in
            let session = record.sessionID ?? record.agentSessionID.flatMap { sessionForAgentID[$0] }
            let where_ = record.project.map { PathDisplay.leaf($0) } ?? ""
            let subtitle = [record.agent.capitalized, where_, TextUtil.relativeTime(record.date) + " ago"]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            return SearchItem(id: "prompt:\(index)", category: .prompts, title: TextUtil.oneLine(record.text, limit: 200),
                              subtitle: subtitle, symbol: "text.bubble",
                              target: .prompt(sessionID: session, text: record.text, project: record.project),
                              date: record.date)
        }
    }
}

/// Git helpers: running git and looking up the branch.
public enum Git {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var message: String
        public var description: String { message }
    }

    @discardableResult
    public static func run(_ arguments: [String], in directory: String) throws -> String {
        // Repos.git reads standard output and standard error at the same time, so a command that
        // writes a lot to both cannot fill one pipe while git waits on the other.
        let result = Repos.git(arguments, in: directory)
        guard result.code == 0 else {
            throw Failure(message: result.err.isEmpty ? "git \(arguments.first ?? "") failed" : result.err)
        }
        return result.out
    }

    /// Branch name without running git: reads `.git/HEAD`, following worktree pointers.
    public static func currentBranch(at directory: String) -> String? {
        var dir = directory
        let fm = FileManager.default
        while true {
            let dotGit = dir + "/.git"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                var gitDir = dotGit
                if !isDir.boolValue {
                    guard let pointer = try? String(contentsOfFile: dotGit, encoding: .utf8),
                          pointer.hasPrefix("gitdir:") else { return nil }
                    gitDir = pointer.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !gitDir.hasPrefix("/") { gitDir = dir + "/" + gitDir }
                }
                guard let head = try? String(contentsOfFile: gitDir + "/HEAD", encoding: .utf8) else { return nil }
                let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("ref: refs/heads/") { return String(trimmed.dropFirst(16)) }
                return String(trimmed.prefix(7))
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.isEmpty { return nil }
            dir = parent
        }
    }
}
