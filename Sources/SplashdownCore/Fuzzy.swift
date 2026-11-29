import Foundation

public struct FuzzyMatch: Equatable, Sendable {
    public var score: Int
    /// Character offsets in the candidate that matched the query.
    public var positions: [Int]
}

public enum Fuzzy {
    /// Matches the way editors match file names: the query is found either as a
    /// contiguous run, or as word starts and camelCase humps, each optionally
    /// continued letter by letter ("ps" → PaymentService, "paysvc" → payment-svc).
    /// Letters scattered through the middle of words do not match.
    public static func match(_ query: String, _ candidate: String) -> FuzzyMatch? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        if q.isEmpty { return FuzzyMatch(score: 0, positions: []) }
        let original = Array(candidate)
        let c = original.map { Character($0.lowercased()) }
        guard q.count <= c.count else { return nil }

        // A contiguous run wins outright and keeps highlights together.
        if let range = find(q, in: c) {
            var score = 100 + q.count * 10
            if range == 0 { score += 40 } else if isBoundary(original, range) { score += 25 }
            score -= min(20, c.count - q.count)
            return FuzzyMatch(score: score, positions: Array(range..<(range + q.count)))
        }

        var positions: [Int] = []
        var budget = 4000
        guard humps(q, 0, c, original, from: 0, previous: -2, into: &positions, budget: &budget) else { return nil }
        var score = 40 + q.count * 6
        for (index, position) in positions.enumerated() where index > 0 && position == positions[index - 1] + 1 { score += 4 }
        if positions.first == 0 { score += 12 }
        score -= min(15, (c.count - q.count) / 4)
        return FuzzyMatch(score: score, positions: positions)
    }

    /// Depth-first search for a hump match: every matched character sits on a
    /// word boundary or directly follows the previous matched character.
    static func humps(_ q: [Character], _ qi: Int, _ c: [Character], _ original: [Character], from start: Int,
                      previous: Int, into positions: inout [Int], budget: inout Int) -> Bool {
        if qi == q.count { return true }
        guard start < c.count, c.count - start >= q.count - qi else { return false }
        for index in start..<c.count where c[index] == q[qi] {
            guard index == previous + 1 || isBoundary(original, index) else { continue }
            budget -= 1
            if budget <= 0 { return false }
            positions.append(index)
            if humps(q, qi + 1, c, original, from: index + 1, previous: index, into: &positions, budget: &budget) { return true }
            positions.removeLast()
        }
        return false
    }

    static func find(_ needle: [Character], in haystack: [Character]) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        outer: for start in 0...(haystack.count - needle.count) {
            for offset in 0..<needle.count where haystack[start + offset] != needle[offset] { continue outer }
            return start
        }
        return nil
    }

    static func isBoundary(_ chars: [Character], _ index: Int) -> Bool {
        if index == 0 { return true }
        let prev = chars[index - 1], cur = chars[index]
        if !prev.isLetter && !prev.isNumber { return true }
        if prev.isLowercase && cur.isUppercase { return true }
        return false
    }
}

// MARK: - Search everywhere

public enum SearchCategory: String, CaseIterable, Codable, Sendable {
    case all, sessions, prompts, output, commands, actions, todos, settings

    public var title: String {
        switch self {
        case .all: return "All"
        case .sessions: return "Sessions"
        case .prompts: return "Prompts"
        case .output: return "Output"
        case .commands: return "Commands"
        case .actions: return "Inbox"
        case .todos: return "Todos"
        case .settings: return "Settings"
        }
    }
}

public struct SearchItem: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case session(ID)
        case context(ID)
        case prompt(sessionID: ID?, text: String, project: String?)
        case output(sessionID: ID, row: Int)
        case command(String)
        case todo(ID)
        /// A prompt kept in the Prompt Manager.
        case savedPrompt(ID)
        case alias(ID)
        case env(ID)
        case secret(ID)
        case action(ID)
    }

    public var id: String
    public var category: SearchCategory
    public var title: String
    public var subtitle: String
    public var symbol: String
    public var target: Target
    /// Extra text that can match but is not shown as the title.
    public var keywords: String
    public var date: Date?

    public init(id: String, category: SearchCategory, title: String, subtitle: String = "", symbol: String,
                target: Target, keywords: String = "", date: Date? = nil) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.target = target
        self.keywords = keywords
        self.date = date
    }
}

public struct SearchResult: Identifiable, Equatable, Sendable {
    public var item: SearchItem
    public var score: Int
    public var titlePositions: [Int]
    public var id: String { item.id }
}

public enum SearchEngine {
    /// Ranks items against the query. An empty query returns items in their given order.
    public static func search(_ query: String, in items: [SearchItem], category: SearchCategory = .all, limit: Int = 60) -> [SearchResult] {
        let pool = category == .all ? items : items.filter { $0.category == category }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return pool.prefix(limit).map { SearchResult(item: $0, score: 0, titlePositions: []) }
        }
        var results: [SearchResult] = []
        for item in pool {
            if let m = Fuzzy.match(trimmed, item.title) {
                results.append(SearchResult(item: item, score: m.score + bonus(item), titlePositions: m.positions))
            } else if let m = Fuzzy.match(trimmed, item.subtitle), !item.subtitle.isEmpty {
                results.append(SearchResult(item: item, score: m.score / 2 + bonus(item) - 10, titlePositions: []))
            } else if !item.keywords.isEmpty, let m = Fuzzy.match(trimmed, item.keywords) {
                results.append(SearchResult(item: item, score: m.score / 2 + bonus(item) - 15, titlePositions: []))
            }
        }
        results.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return (a.item.date ?? .distantPast) > (b.item.date ?? .distantPast)
        }
        return Array(results.prefix(limit))
    }

    static func bonus(_ item: SearchItem) -> Int {
        switch item.category {
        case .sessions: return 12
        case .commands: return 8
        case .actions: return 8
        case .todos: return 4
        default: return 0
        }
    }

    public static func items(snapshot: Snapshot) -> [SearchItem] {
        var items: [SearchItem] = []
        let ws = snapshot.workspace
        for context in ws.contexts {
            items.append(SearchItem(id: "context:\(context.id)", category: .sessions, title: context.name,
                                    subtitle: "Context (Workspace) · \(ws.sessions(in: context.id).count) sessions",
                                    symbol: "circle.hexagongrid", target: .context(context.id)))
        }
        for session in ws.sessions {
            let rt = snapshot.runtimes[session.id]
            let context = ws.context(session.contextID)?.name ?? ""
            var parts = [context, session.kind.singular]
            if let cwd = rt?.cwd ?? session.cwd { parts.append(PathDisplay.short(cwd)) }
            if let branch = rt?.gitBranch { parts.append(branch) }
            items.append(SearchItem(id: "session:\(session.id)", category: .sessions, title: session.name,
                                    subtitle: parts.filter { !$0.isEmpty }.joined(separator: " · "),
                                    symbol: session.kind.symbol, target: .session(session.id),
                                    keywords: [session.command ?? "", rt?.title ?? "", rt?.lastCommand ?? ""].joined(separator: " "),
                                    date: rt?.lastActivity))
        }
        for action in snapshot.actions {
            let name = ws.session(action.sessionID)?.name ?? ""
            items.append(SearchItem(id: "action:\(action.id)", category: .actions, title: action.title,
                                    subtitle: "\(action.kind.label) · \(name)", symbol: "bell.badge",
                                    target: .action(action.id), keywords: action.detail, date: action.createdAt))
        }
        for todo in ws.todos {
            items.append(SearchItem(id: "todo:\(todo.id)", category: .todos, title: todo.title,
                                    subtitle: todo.done ? "Todo · done" : "Todo", symbol: todo.done ? "checkmark.circle" : "circle",
                                    target: .todo(todo.id), keywords: todo.notes, date: todo.createdAt))
        }
        for alias in ws.aliases {
            items.append(SearchItem(id: "alias:\(alias.id)", category: .settings, title: alias.name,
                                    subtitle: "Alias · \(alias.value)", symbol: "character.cursor.ibeam", target: .alias(alias.id)))
        }
        for env in ws.env {
            items.append(SearchItem(id: "env:\(env.id)", category: .settings, title: env.name,
                                    subtitle: "Environment · \(env.secret ? "••••••" : env.value)", symbol: "curlybraces", target: .env(env.id)))
        }
        for secret in ws.secrets {
            items.append(SearchItem(id: "secret:\(secret.id)", category: .settings, title: secret.name,
                                    subtitle: "Secret · stored in the Keychain", symbol: "key", target: .secret(secret.id)))
        }
        return items
    }
}

public enum PathDisplay {
    /// macOS reports /tmp, /var and /etc with or without their /private prefix; treat both as the same place.
    static func normalized(_ path: String) -> String {
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] where path == prefix || path.hasPrefix(prefix + "/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    public static func short(_ path: String, home: String = NSHomeDirectory()) -> String {
        let path = normalized(path), home = normalized(home)
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func leaf(_ path: String, home: String = NSHomeDirectory()) -> String {
        if normalized(path) == normalized(home) { return "~" }
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? "/" : last
    }
}
