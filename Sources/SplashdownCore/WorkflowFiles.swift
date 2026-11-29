import Foundation

/// The changes "Improve my workflow" makes to Claude Code's own files, and what it reads from them.
/// Each change touches only what it adds, and can be taken back.
public enum WorkflowFiles {
    public enum Problem: Error, CustomStringConvertible, Equatable {
        case notAnObject(String)
        case exists(String)
        /// A file that is there and cannot be read as text; writing to it would replace what it holds.
        case unreadable(String)
        /// Something other than a list of strings where the list should be.
        case notAList(String)
        /// The session or context a change was for is no longer there.
        case gone(String)
        public var description: String {
            switch self {
            case .unreadable(let path): return "\(path) could not be read as text; it was left as it is"
            case .notAList(let path): return "\(path) holds something other than a list where the list should be; it was left as it is"
            case .gone(let what): return "\(what) is no longer there"
            case .notAnObject(let path): return "\(path) is not a JSON object; it was left as it is"
            case .exists(let path): return "\(path) is already there"
            }
        }
    }

    // MARK: Settings files

    static func object(_ file: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let data = try? Data(contentsOf: file) else { throw Problem.notAnObject(file.path) }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Problem.notAnObject(file.path) }
        return object
    }

    static func write(_ object: [String: Any], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Written to the file a link points at (a dotfiles repository), so the link stays one.
        let real = file.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data + Data("\n".utf8)).write(to: real, options: .atomic)
    }

    /// The list of strings at `path` in a JSON settings file (`["permissions", "allow"]`); empty when there is none.
    public static func list(_ path: [String], in file: URL) -> [String] {
        guard var value: Any = try? object(file) else { return [] }
        for key in path {
            guard let next = (value as? [String: Any])?[key] else { return [] }
            value = next
        }
        return (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    /// Adds strings to that list, keeping everything else in the file. Returns the ones that were not there yet.
    @discardableResult
    public static func add(_ values: [String], to path: [String], in file: URL) throws -> [String] {
        var root = try object(file)
        try check(path, in: root, file: file)
        let had = list(path, in: file)
        let new = values.filter { !had.contains($0) }
        guard !new.isEmpty, !path.isEmpty else { return [] }
        func set(_ object: [String: Any], _ keys: ArraySlice<String>) -> [String: Any] {
            var object = object
            guard let key = keys.first else { return object }
            if keys.count == 1 { object[key] = had + new } else { object[key] = set(object[key] as? [String: Any] ?? [:], keys.dropFirst()) }
            return object
        }
        root = set(root, path[...])
        try write(root, to: file)
        return new
    }

    /// What is at `path` must be a list of strings, or nothing, with objects on the way to it:
    /// anything else is the user's and is not replaced.
    static func check(_ path: [String], in root: [String: Any], file: URL) throws {
        var value: Any = root
        for (index, key) in path.enumerated() {
            guard let object = value as? [String: Any] else { throw Problem.notAList(file.path) }
            guard let next = object[key] else { return }
            if index == path.count - 1 {
                guard let items = next as? [Any], items.allSatisfy({ $0 is String }) else { throw Problem.notAList(file.path) }
            }
            value = next
        }
    }

    /// Takes strings out of that list again; a list left empty is removed.
    public static func remove(_ values: [String], from path: [String], in file: URL) throws {
        // A file that has gone since has nothing to take out, and is not made again.
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        var root = try object(file)
        try check(path, in: root, file: file)
        let left = list(path, in: file).filter { !values.contains($0) }
        func set(_ object: [String: Any], _ keys: ArraySlice<String>) -> [String: Any] {
            var object = object
            guard let key = keys.first else { return object }
            if keys.count == 1 {
                object[key] = left.isEmpty ? nil : left
            } else if let inner = object[key] as? [String: Any] {
                let changed = set(inner, keys.dropFirst())
                object[key] = changed.isEmpty ? nil : changed
            }
            return object
        }
        root = set(root, path[...])
        try write(root, to: file)
    }

    // MARK: CLAUDE.md

    /// Adds instructions to a CLAUDE.md under Splashdown's own heading, making the file if needed.
    /// Returns the lines that were not there yet.
    @discardableResult
    public static func appendMemory(_ lines: [String], to file: URL) throws -> [String] {
        var text = ""
        if FileManager.default.fileExists(atPath: file.path) {
            // A file in another encoding would read as empty and be replaced by the new lines alone.
            guard let read = try? String(contentsOf: file, encoding: .utf8) else { throw Problem.unreadable(file.path) }
            text = read
        }
        let have = Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -\t")) })
        let new = lines.map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !have.contains($0) }
        guard !new.isEmpty else { return [] }
        let added = new.map { "- \($0)" }.joined(separator: "\n")
        if let heading = text.range(of: WorkflowAdvisor.memoryHeading) {
            // After the last line of the section that is already there.
            let rest = text[heading.upperBound...]
            let end = rest.range(of: "\n#")?.lowerBound ?? text.endIndex
            let before = text[..<end].trimmingCharacters(in: .newlines)
            text = before + "\n" + added + "\n" + (end == text.endIndex ? "" : "\n" + text[end...].trimmingCharacters(in: .newlines) + "\n")
        } else {
            let before = text.trimmingCharacters(in: .newlines)
            text = (before.isEmpty ? "" : before + "\n\n") + WorkflowAdvisor.memoryHeading + "\n\n" + added + "\n"
        }
        let real = file.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: real, atomically: true, encoding: .utf8)
        return new
    }

    /// Takes those instructions out again; the heading goes with its last line, and a file left empty is removed.
    public static func removeMemory(_ lines: [String], from file: URL) throws {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let gone = Set(lines.map { "- \($0)" })
        var kept = text.components(separatedBy: "\n").filter { !gone.contains($0) }
        if let heading = kept.firstIndex(of: WorkflowAdvisor.memoryHeading) {
            let after = kept[(heading + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if after == nil || after!.hasPrefix("#") { kept.remove(at: heading) }
        }
        let result = kept.joined(separator: "\n").trimmingCharacters(in: .newlines)
        let real = file.resolvingSymlinksInPath()
        if result.isEmpty {
            // A file Splashdown made goes with its last line; one a link points at is someone's own and stays, empty.
            if real.path == file.standardizedFileURL.path { try FileManager.default.removeItem(at: real) } else { try "".write(to: real, atomically: true, encoding: .utf8) }
        } else {
            try (result + "\n").write(to: real, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Skills

    /// Makes a skill with its instructions written in; returns its folder.
    public static func createSkill(name: String, description: String, body: String, in skillsFolder: URL) throws -> URL {
        if let problem = SkillCatalog.nameProblem(name) { throw SkillCatalog.SettingsError.notAnObject(problem) }
        let dir = skillsFolder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dir.path) else { throw Problem.exists(dir.path) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let summary = String(description.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(1024))
        let text = "---\nname: \(name)\ndescription: \(SkillCatalog.quoteYAML(summary))\n---\n\n\(body.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        try text.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        return dir
    }

    // MARK: Reading the setup

    /// The project a folder belongs to: the nearest folder upwards with a `.git`, else the folder itself.
    public static func projectRoot(of folder: String) -> String {
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            url = url.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: folder).standardizedFileURL.path
    }

    public static func hasMemory(project root: String) -> Bool {
        ["CLAUDE.md", ".claude/CLAUDE.md", "AGENTS.md", "CLAUDE.local.md"].contains { FileManager.default.fileExists(atPath: root + "/" + $0) }
    }

    /// The MCP servers set up for the projects at `roots`: those of each project's `.mcp.json`, which
    /// a settings file can switch off, and those of Claude Code's own file (`~/.claude.json`), which only `/mcp` can.
    public static func mcpServers(roots: [String], userConfig: URL) -> [WorkflowFacts.MCPServer] {
        var found: [WorkflowFacts.MCPServer] = []
        func add(_ name: String, _ file: String?) {
            if !found.contains(where: { $0.name == name }) { found.append(WorkflowFacts.MCPServer(name: name, settingsFile: file)) }
        }
        let config = (try? object(userConfig)) ?? [:]
        let projects = config["projects"] as? [String: Any] ?? [:]
        for root in roots {
            let local = URL(fileURLWithPath: root).appendingPathComponent(".claude/settings.local.json")
            var off = Set(list(["disabledMcpjsonServers"], in: local))
            off.formUnion(list(["disabledMcpjsonServers"], in: URL(fileURLWithPath: root).appendingPathComponent(".claude/settings.json")))
            let project = projects[root] as? [String: Any] ?? [:]
            off.formUnion((project["disabledMcpjsonServers"] as? [String]) ?? [])
            let disabled = Set((project["disabledMcpServers"] as? [String]) ?? [])
            if let file = try? object(URL(fileURLWithPath: root).appendingPathComponent(".mcp.json")), let servers = file["mcpServers"] as? [String: Any] {
                for name in servers.keys.sorted() where !off.contains(name) { add(name, local.path) }
            }
            for name in ((project["mcpServers"] as? [String: Any]) ?? [:]).keys.sorted() where !disabled.contains(name) { add(name, nil) }
            for name in ((config["mcpServers"] as? [String: Any]) ?? [:]).keys.sorted() where !disabled.contains(name) { add(name, nil) }
        }
        return found
    }

    /// The allow rules in force for the projects at `roots`.
    public static func allowRules(claudeHome: URL, roots: [String]) -> Set<String> {
        var rules = Set(list(["permissions", "allow"], in: claudeHome.appendingPathComponent("settings.json")))
        for root in roots {
            for name in ["settings.json", "settings.local.json"] {
                rules.formUnion(list(["permissions", "allow"], in: URL(fileURLWithPath: root).appendingPathComponent(".claude/" + name)))
            }
        }
        return rules
    }
}
