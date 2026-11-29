import Foundation

// MARK: - Saved prompts

/// The last time a prompt went to a session.
public struct PromptUse: Equatable, Sendable {
    public var at: Date
    /// The session's name at the time, when known.
    public var session: String?
    /// Sent (Return was pressed for it), or only typed into the session.
    public var submitted: Bool
    /// The prompt's text is no longer what went.
    public var editedSince: Bool

    public init(at: Date, session: String? = nil, submitted: Bool = true, editedSince: Bool = false) {
        self.at = at
        self.session = session
        self.submitted = submitted
        self.editedSince = editedSince
    }

    /// "13:45" today, "yesterday 13:45", "21 Nov 13:45" this year, "21 Nov 2025" before that.
    public static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let time = formatter.string(from: date)
        let today = calendar.startOfDay(for: now), day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if days <= 0 { return time }
        if days == 1 { return "yesterday \(time)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMyyyy")
        let dayText = formatter.string(from: date)
        return sameYear ? "\(dayText) \(time)" : dayText
    }

    /// For a list row: "Sent 13:45", "Inserted yesterday 09:02 · edited".
    public func short(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        "\(submitted ? "Sent" : "Inserted") \(PromptUse.when(at, now: now, calendar: calendar, locale: locale))" + (editedSince ? " · edited" : "")
    }

    /// For the editor: "Sent to “api” 13:45, edited since".
    public func long(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let target = session.map { " \(submitted ? "to" : "in") “\($0)”" } ?? ""
        return "\(submitted ? "Sent" : "Inserted")\(target) \(PromptUse.when(at, now: now, calendar: calendar, locale: locale))"
            + (editedSince ? ", edited since" : "")
    }

    /// What the words mean, for a tooltip.
    public var explanation: String {
        let place = session.map { "“\($0)”" } ?? "a session"
        let what = submitted ? "This prompt was sent to \(place)." : "This prompt was typed into \(place); pressing Return there sends it."
        return what + (editedSince ? " Its text has been edited since." : "")
    }
}

public struct PromptFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: ID
    public var name: String
    /// `nil` sits at the top level.
    public var parentID: ID?
    public var createdAt: Date

    public init(id: ID = newID(), name: String, parentID: ID? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.createdAt = createdAt
    }
}

/// A prompt kept for reuse.
public struct SavedPrompt: Codable, Identifiable, Equatable, Sendable {
    public var id: ID
    public var title: String
    public var body: String
    /// `nil` is in no folder (it shows under All Prompts).
    public var folderID: ID?
    public var createdAt: Date
    public var updatedAt: Date
    public var usedAt: Date?
    public var useCount: Int
    /// The session the prompt last went to, by the name it had then.
    public var usedIn: String?
    /// Whether Return was pressed for it then too (sent), or it was only typed there. Unknown for older uses.
    public var usedSubmitted: Bool?
    /// A fingerprint of the text that went, to tell whether it has been edited since.
    public var usedText: String?
    /// Set while the prompt is in Recently Deleted.
    public var deletedAt: Date?

    public init(id: ID = newID(), title: String = "", body: String = "", folderID: ID? = nil,
                createdAt: Date = Date(), updatedAt: Date? = nil, usedAt: Date? = nil, useCount: Int = 0,
                usedIn: String? = nil, usedSubmitted: Bool? = nil, usedText: String? = nil, deletedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.folderID = folderID
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.usedAt = usedAt
        self.useCount = useCount
        self.usedIn = usedIn
        self.usedSubmitted = usedSubmitted
        self.usedText = usedText
        self.deletedAt = deletedAt
    }

    /// The title, or the first line of the text when no title was given.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let first = body.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return first.isEmpty ? "New Prompt" : String(first.prefix(80))
    }

    /// A short, stable fingerprint of a prompt's text (FNV-1a, with the length).
    public static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(text.utf8.count, radix: 16) + "-" + String(hash, radix: 16)
    }

    /// The fingerprint of the text without its spaces and line breaks: only a change to the
    /// characters themselves makes it differ.
    public static func wordsFingerprint(_ text: String) -> String {
        fingerprint(String(String.UnicodeScalarView(text.unicodeScalars.filter { !$0.properties.isWhitespace })))
    }

    /// When the prompt last went to a session, and how; nil when it never did.
    public var lastUse: PromptUse? {
        guard let usedAt else { return nil }
        // Spaces and line breaks added or removed are not an edit. Uses recorded with the fingerprint
        // of the whole text still read; those from before any fingerprint fall back to the time of the last edit.
        let edited = usedText.map { $0 != SavedPrompt.wordsFingerprint(body) && $0 != SavedPrompt.fingerprint(body) } ?? (updatedAt > usedAt)
        return PromptUse(at: usedAt, session: usedIn, submitted: usedSubmitted ?? true, editedSince: edited)
    }

    /// The text on one line, for list rows.
    public var preview: String {
        let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.joined(separator: " ").prefix(200))
    }
}

/// What the prompt list is showing.
public enum PromptScope: Hashable, Sendable {
    case all, folder(ID), trash

    /// A stable name, for saved state and UI tests.
    public var key: String {
        switch self {
        case .all: return "all"
        case .trash: return "trash"
        case .folder(let id): return "folder:\(id)"
        }
    }
}

public enum PromptSort: String, CaseIterable, Codable, Sendable {
    case edited, created, title, used

    public var label: String {
        switch self {
        case .edited: return "Date Edited"
        case .created: return "Date Created"
        case .title: return "Title"
        case .used: return "Last Used"
        }
    }
}

/// A folder with how deep it sits in the tree.
public struct PromptFolderRow: Equatable, Identifiable, Sendable {
    public var folder: PromptFolder
    public var depth: Int
    public var hasChildren: Bool
    public var id: ID { folder.id }
}

/// The user's prompts and the folders they are kept in.
public struct PromptLibrary: Codable, Equatable, Sendable {
    public var folders: [PromptFolder]
    public var prompts: [SavedPrompt]
    /// "After each prompt": text put after every prompt that is sent, dropped or copied
    /// ("Review the changes, then merge to main"). The file calls it `footer`.
    public var footer: String
    /// Switched off, the text is kept but left out of prompts.
    public var footerOn: Bool
    /// Which one-time repairs have been made to the file (see `normalize`).
    public var layoutVersion: Int

    /// How long a deleted prompt can still be restored.
    public static let trashDays = 30
    static let currentLayout = 2

    public init(folders: [PromptFolder] = [], prompts: [SavedPrompt] = [], footer: String = "") {
        self.folders = folders
        self.prompts = prompts
        self.footer = footer
        self.footerOn = true
        self.layoutVersion = PromptLibrary.currentLayout
    }

    /// The prompt as it goes out: followed, after a blank line, by the "After each prompt" text when
    /// there is one and it is switched on. An empty prompt gets nothing added.
    public func composed(_ body: String) -> String {
        let body = body.trimmingCharacters(in: .newlines)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, addsFooter else { return body }
        return body + "\n\n" + activeFooter
    }

    /// The "After each prompt" text as it goes with a prompt: empty when it is not set or switched off.
    public var activeFooter: String { footerOn ? footer.trimmingCharacters(in: .whitespacesAndNewlines) : "" }

    /// Whether text is added after prompts.
    public var addsFooter: Bool { !activeFooter.isEmpty }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One entry this version cannot read is left out rather than losing the library.
        folders = try c.lossyArray(PromptFolder.self, forKey: .folders)
        prompts = try c.lossyArray(SavedPrompt.self, forKey: .prompts)
        // A file from a version that also had "Before each prompt" (`header`, `headerOn`) loads as
        // before; those two are passed over and gone the next time the file is saved.
        footer = (try? c.decodeIfPresent(String.self, forKey: .footer)) ?? ""
        footerOn = (try? c.decodeIfPresent(Bool.self, forKey: .footerOn)) ?? true
        layoutVersion = (try? c.decodeIfPresent(Int.self, forKey: .layoutVersion)) ?? 1
    }

    // MARK: Reading

    public func folder(_ id: ID?) -> PromptFolder? { folders.first { $0.id == id } }
    public func prompt(_ id: ID?) -> SavedPrompt? { prompts.first { $0.id == id } }

    public func children(of parent: ID?) -> [PromptFolder] {
        folders.filter { $0.parentID == parent }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Every folder below one, at any depth.
    public func descendants(of id: ID) -> [ID] {
        children(of: id).flatMap { [$0.id] + descendants(of: $0.id) }
    }

    /// The tree as rows, top to bottom; folders inside a collapsed one are left out.
    public func rows(collapsed: Set<ID> = []) -> [PromptFolderRow] {
        func walk(_ parent: ID?, _ depth: Int) -> [PromptFolderRow] {
            children(of: parent).flatMap { folder -> [PromptFolderRow] in
                let kids = children(of: folder.id)
                let row = PromptFolderRow(folder: folder, depth: depth, hasChildren: !kids.isEmpty)
                return [row] + (collapsed.contains(folder.id) ? [] : walk(folder.id, depth + 1))
            }
        }
        return walk(nil, 0)
    }

    /// "Work / Reviews" for a folder two levels down.
    public func path(of id: ID?) -> String {
        var names: [String] = []
        var current = folder(id)
        var seen = Set<ID>()
        while let folder = current, seen.insert(folder.id).inserted {
            names.insert(folder.name, at: 0)
            current = self.folder(folder.parentID)
        }
        return names.joined(separator: " / ")
    }

    public var live: [SavedPrompt] { prompts.filter { $0.deletedAt == nil } }
    public var trashed: [SavedPrompt] { prompts.filter { $0.deletedAt != nil } }

    /// Prompts in a scope. A folder includes the prompts of the folders inside it.
    public func prompts(in scope: PromptScope) -> [SavedPrompt] {
        switch scope {
        case .all: return live
        case .trash: return trashed
        case .folder(let id):
            let ids = Set([id] + descendants(of: id))
            return live.filter { $0.folderID.map(ids.contains) ?? false }
        }
    }

    public func count(in scope: PromptScope) -> Int { prompts(in: scope).count }

    /// The list as shown: filtered by what was typed, then sorted.
    public func list(_ scope: PromptScope, sort: PromptSort = .edited, query: String = "") -> [SavedPrompt] {
        var items = prompts(in: scope)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var scores: [ID: Int] = [:]
        if !trimmed.isEmpty {
            items = items.filter { prompt in
                if let match = Fuzzy.match(trimmed, prompt.displayTitle) {
                    scores[prompt.id] = match.score + 1000
                    return true
                }
                if prompt.body.localizedCaseInsensitiveContains(trimmed) {
                    scores[prompt.id] = 0
                    return true
                }
                return false
            }
        }
        func ordered(_ a: SavedPrompt, _ b: SavedPrompt) -> Bool {
            // Recently Deleted lists the latest deletion first.
            if scope == .trash { return (a.deletedAt ?? a.updatedAt) > (b.deletedAt ?? b.updatedAt) }
            switch sort {
            case .edited: return a.updatedAt > b.updatedAt
            case .created: return a.createdAt > b.createdAt
            case .title: return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            case .used: return (a.usedAt ?? .distantPast, a.updatedAt) > (b.usedAt ?? .distantPast, b.updatedAt)
            }
        }
        return items.sorted { a, b in
            if !trimmed.isEmpty, scores[a.id] != scores[b.id] { return (scores[a.id] ?? 0) > (scores[b.id] ?? 0) }
            return ordered(a, b)
        }
    }

    // MARK: Folders

    func uniqueFolderName(_ base: String, parent: ID?, except: ID? = nil) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "New Folder" : String(trimmed.prefix(80))
        let taken = Set(folders.filter { $0.parentID == parent && $0.id != except }.map { $0.name.lowercased() })
        if !taken.contains(name.lowercased()) { return name }
        var n = 2
        while taken.contains("\(name) \(n)".lowercased()) { n += 1 }
        return "\(name) \(n)"
    }

    @discardableResult
    public mutating func addFolder(name: String = "New Folder", parentID: ID? = nil, id: ID = newID()) -> PromptFolder {
        let parent = folder(parentID)?.id
        let created = PromptFolder(id: id, name: uniqueFolderName(name, parent: parent), parentID: parent)
        folders.append(created)
        return created
    }

    public mutating func renameFolder(_ id: ID, to name: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        folders[index].name = uniqueFolderName(name, parent: folders[index].parentID, except: id)
    }

    /// Puts a folder inside another (or at the top level). A folder cannot go inside itself.
    @discardableResult
    public mutating func moveFolder(_ id: ID, into parentID: ID?) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        if let parentID {
            guard folder(parentID) != nil, parentID != id, !descendants(of: id).contains(parentID) else { return false }
        }
        guard folders[index].parentID != parentID else { return false }
        folders[index].name = uniqueFolderName(folders[index].name, parent: parentID, except: id)
        folders[index].parentID = parentID
        return true
    }

    /// Removes a folder and the folders inside it. Their prompts go to Recently Deleted.
    public mutating func deleteFolder(_ id: ID, now: Date = Date()) {
        guard folder(id) != nil else { return }
        let gone = Set([id] + descendants(of: id))
        for index in prompts.indices where prompts[index].folderID.map(gone.contains) ?? false {
            prompts[index].folderID = nil
            if prompts[index].deletedAt == nil { prompts[index].deletedAt = now }
        }
        folders.removeAll { gone.contains($0.id) }
    }

    // MARK: Prompts

    @discardableResult
    public mutating func addPrompt(title: String = "", body: String = "", folderID: ID? = nil,
                                   id: ID = newID(), now: Date = Date()) -> SavedPrompt {
        let created = SavedPrompt(id: id, title: title, body: body, folderID: folder(folderID)?.id, createdAt: now)
        prompts.append(created)
        return created
    }

    private mutating func change(_ id: ID, _ edit: (inout SavedPrompt) -> Void) {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return }
        edit(&prompts[index])
    }

    public mutating func edit(_ id: ID, title: String? = nil, body: String? = nil, now: Date = Date()) {
        change(id) { prompt in
            let before = prompt
            if let title { prompt.title = title }
            if let body { prompt.body = body }
            if prompt != before { prompt.updatedAt = now }
        }
    }

    public mutating func movePrompt(_ id: ID, to folderID: ID?) {
        let target = folder(folderID)?.id
        change(id) { prompt in
            prompt.folderID = target
            prompt.deletedAt = nil
        }
    }

    @discardableResult
    public mutating func duplicate(_ id: ID, now: Date = Date()) -> SavedPrompt? {
        guard let original = prompt(id) else { return nil }
        return addPrompt(title: original.displayTitle + " copy", body: original.body, folderID: original.folderID, now: now)
    }

    public mutating func trash(_ id: ID, now: Date = Date()) {
        change(id) { prompt in
            if prompt.deletedAt == nil { prompt.deletedAt = now }
        }
    }

    public mutating func restore(_ id: ID) { change(id) { $0.deletedAt = nil } }

    public mutating func deleteForever(_ id: ID) { prompts.removeAll { $0.id == id && $0.deletedAt != nil } }

    public mutating func emptyTrash() { prompts.removeAll { $0.deletedAt != nil } }

    /// The prompt went to a session: `submitted` when Return was pressed for it as well.
    public mutating func noteUsed(_ id: ID, in session: String? = nil, submitted: Bool? = nil, now: Date = Date()) {
        change(id) { prompt in
            prompt.usedAt = now
            prompt.useCount += 1
            prompt.usedIn = session
            prompt.usedSubmitted = submitted
            prompt.usedText = SavedPrompt.wordsFingerprint(prompt.body)
        }
    }

    /// Repairs references to folders that no longer exist and drops prompts deleted long ago.
    public mutating func normalize(now: Date = Date()) {
        if layoutVersion < 2 {
            // Before version 2 the New Folder button put a folder inside the one being shown, which on a
            // first launch was the starter "Examples" — so everyone's own folders ended up in there.
            // They move out to the top level; the example's own "Review" stays.
            for examples in folders where examples.parentID == nil && examples.name == "Examples" {
                for index in folders.indices where folders[index].parentID == examples.id && folders[index].name != "Review" {
                    folders[index].name = uniqueFolderName(folders[index].name, parent: nil, except: folders[index].id)
                    folders[index].parentID = nil
                }
            }
        }
        layoutVersion = max(layoutVersion, PromptLibrary.currentLayout)
        var seen = Set<ID>()
        folders.removeAll { !seen.insert($0.id).inserted }
        let ids = Set(folders.map(\.id))
        for index in folders.indices {
            if let parent = folders[index].parentID, !ids.contains(parent) || parent == folders[index].id { folders[index].parentID = nil }
        }
        // A loop of folders (only possible in a hand-edited file) is opened at one of its members.
        for index in folders.indices {
            var visited = Set([folders[index].id])
            var current = folders[index].parentID
            while let parent = current {
                if !visited.insert(parent).inserted {
                    folders[index].parentID = nil
                    break
                }
                current = folder(parent)?.parentID
            }
        }
        var seenPrompts = Set<ID>()
        prompts.removeAll { !seenPrompts.insert($0.id).inserted }
        for index in prompts.indices {
            if let folder = prompts[index].folderID, !ids.contains(folder) { prompts[index].folderID = nil }
        }
        let limit = now.addingTimeInterval(-Double(PromptLibrary.trashDays) * 86_400)
        prompts.removeAll { ($0.deletedAt ?? now) < limit }
    }

    // MARK: Files

    /// The library on disk; a first launch gets a few examples, an unreadable file is kept aside.
    public static func load(from url: URL, now: Date = Date()) -> PromptLibrary {
        if FileManager.default.fileExists(atPath: url.path) {
            if var library = JSONStore.load(PromptLibrary.self, from: url) {
                library.normalize(now: now)
                return library
            }
            let backup = url.deletingLastPathComponent().appendingPathComponent("prompt-library.corrupt-\(Int(now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
        }
        return starter(now: now)
    }

    public func save(to url: URL) throws { try JSONStore.save(self, to: url) }

    /// A few prompts that show what the manager can do. Deleting them is fine.
    public static func starter(now: Date = Date()) -> PromptLibrary {
        var library = PromptLibrary()
        let examples = library.addFolder(name: "Examples")
        let review = library.addFolder(name: "Review", parentID: examples.id)
        library.addPrompt(title: "Review my changes",
                          body: "Review the uncommitted changes on {{git_branch}} in {{cwd}}.\n\nLook for bugs, missed edge cases and anything that is harder to read than it needs to be. List findings most serious first, with file and line. Do not change any code yet.",
                          folderID: review.id, now: now)
        library.addPrompt(title: "Explain this error",
                          body: "I get this error:\n\n<error>\n{{clipboard}}\n</error>\n\nFind the cause in this repository, explain it in a few sentences, and propose the smallest fix.",
                          folderID: examples.id, now: now.addingTimeInterval(-1))
        library.addPrompt(title: "Write tests for…",
                          body: "Write tests for {{what}}.\n\nCover the normal case, the edge cases and the failure paths. Follow the style of the existing tests, and run them until they pass. Depth: {{depth:the important cases|exhaustive}}.",
                          folderID: examples.id, now: now.addingTimeInterval(-2))
        return library
    }

    /// Entries for Search Everything.
    public func searchItems() -> [SearchItem] {
        live.map { prompt in
            let folder = path(of: prompt.folderID)
            return SearchItem(id: "saved-prompt:\(prompt.id)", category: .prompts, title: prompt.displayTitle,
                              subtitle: "Prompt Manager" + (folder.isEmpty ? "" : " · \(folder)"), symbol: "text.quote",
                              target: .savedPrompt(prompt.id), keywords: prompt.preview, date: prompt.usedAt ?? prompt.updatedAt)
        }
    }
}

// MARK: - Variables

/// A `{{name}}` in a prompt: filled in when the prompt is sent.
public struct PromptVariable: Equatable, Sendable, Identifiable {
    public var name: String
    public var defaultValue: String
    /// Non-empty when the variable is a choice between fixed values.
    public var options: [String]
    public var id: String { name }

    public init(name: String, defaultValue: String = "", options: [String] = []) {
        self.name = name
        self.defaultValue = defaultValue
        self.options = options
    }
}

/// What a prompt can pick up from where it is sent.
public struct PromptContext: Equatable, Sendable {
    public var values: [String: String]
    public init(_ values: [String: String] = [:]) { self.values = values }

    /// Names filled in without asking.
    public static let builtIn = ["clipboard", "date", "cwd", "git_branch", "session_name", "context", "realm"]
    // `realm` is what `context` was called before; prompts written then still fill in.
}

public enum PromptTemplate {
    struct Token {
        var range: Range<String.Index>
        var variable: PromptVariable
    }

    /// `{{name}}`, `{{name=default}}` and `{{name:one|two}}`. `\{{` is a literal `{{`.
    static func tokens(in text: String) -> [Token] {
        var result: [Token] = []
        var index = text.startIndex
        while let open = text.range(of: "{{", range: index..<text.endIndex) {
            if open.lowerBound > text.startIndex, text[text.index(before: open.lowerBound)] == "\\" {
                index = open.upperBound
                continue
            }
            guard let close = text.range(of: "}}", range: open.upperBound..<text.endIndex) else { break }
            let inner = String(text[open.upperBound..<close.lowerBound])
            if let variable = parse(inner) {
                result.append(Token(range: open.lowerBound..<close.upperBound, variable: variable))
                index = close.upperBound
            } else {
                index = open.upperBound
            }
        }
        return result
    }

    static func parse(_ inner: String) -> PromptVariable? {
        var name = inner, defaultValue = "", options: [String] = []
        if let split = inner.firstIndex(where: { $0 == "=" || $0 == ":" }) {
            name = String(inner[..<split])
            let rest = String(inner[inner.index(after: split)...])
            if inner[split] == "=" {
                defaultValue = rest.trimmingCharacters(in: .whitespaces)
            } else {
                options = rest.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !options.isEmpty else { return nil }
                defaultValue = options[0]
            }
        }
        name = name.trimmingCharacters(in: .whitespaces)
        guard let first = name.unicodeScalars.first, !CharacterSet.decimalDigits.contains(first), !name.contains("\n"),
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }) else { return nil }
        return PromptVariable(name: name, defaultValue: defaultValue, options: options)
    }

    /// Every variable in the text, once each, in order of appearance.
    public static func variables(in text: String) -> [PromptVariable] {
        var seen = Set<String>()
        var result: [PromptVariable] = []
        for token in tokens(in: text) where seen.insert(token.variable.name).inserted {
            // A later mention may carry the default or the choices.
            let richer = tokens(in: text).map(\.variable).first { $0.name == token.variable.name && (!$0.defaultValue.isEmpty || !$0.options.isEmpty) }
            result.append(richer ?? token.variable)
        }
        return result
    }

    /// The variables the user has to fill in: those the context does not already answer.
    public static func questions(in text: String, context: PromptContext = PromptContext()) -> [PromptVariable] {
        variables(in: text).filter { context.values[$0.name] == nil }
    }

    /// The text with every variable replaced. Unanswered ones get their default, or stay as written.
    public static func fill(_ text: String, values: [String: String] = [:], context: PromptContext = PromptContext()) -> String {
        // `\{{` is unescaped in the template's own text only: a value typed in, or taken from the
        // context, is put in exactly as it is.
        func literal(_ part: Substring) -> String { part.replacingOccurrences(of: "\\{{", with: "{{") }
        var result = ""
        var index = text.startIndex
        for token in tokens(in: text) {
            result += literal(text[index..<token.range.lowerBound])
            let name = token.variable.name
            if let value = context.values[name] ?? values[name].flatMap({ $0.isEmpty ? nil : $0 }) {
                result += value
            } else if let fallback = variables(in: text).first(where: { $0.name == name })?.defaultValue, !fallback.isEmpty {
                result += literal(Substring(fallback))
            } else if values[name] != nil {
                result += ""
            } else {
                result += literal(text[token.range])
            }
            index = token.range.upperBound
        }
        result += literal(text[index...])
        return result
    }

    /// What is typed into a session: filled in, without trailing blank lines.
    public static func render(_ text: String, values: [String: String] = [:], context: PromptContext = PromptContext()) -> String {
        var filled = fill(text, values: values, context: context)
        while let last = filled.last, last.isWhitespace { filled.removeLast() }
        return filled
    }

    /// A rough size, for the editor's footer.
    public static func approximateTokens(_ text: String) -> Int { text.isEmpty ? 0 : max(1, (text.utf8.count + 3) / 4) }
}

// MARK: - Decoding libraries written by other versions

extension PromptFolder {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        name = try c.value(.name, default: "")
        parentID = try c.decodeIfPresent(ID.self, forKey: .parentID)
        createdAt = try c.value(.createdAt, default: Date())
    }
}

extension SavedPrompt {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        title = try c.value(.title, default: "")
        body = try c.value(.body, default: "")
        folderID = try c.decodeIfPresent(ID.self, forKey: .folderID)
        createdAt = try c.value(.createdAt, default: Date())
        updatedAt = try c.value(.updatedAt, default: createdAt)
        usedAt = try c.decodeIfPresent(Date.self, forKey: .usedAt)
        useCount = try c.value(.useCount, default: 0)
        usedIn = try? c.decodeIfPresent(String.self, forKey: .usedIn)
        usedSubmitted = try? c.decodeIfPresent(Bool.self, forKey: .usedSubmitted)
        usedText = try? c.decodeIfPresent(String.self, forKey: .usedText)
        deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}
