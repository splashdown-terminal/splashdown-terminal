import Foundation

/// A Claude Code skill (a folder with a SKILL.md) or command (a .md file in a commands folder),
/// as found on disk.
public struct SkillInfo: Identifiable, Equatable, Sendable {
    public enum Source: Equatable, Hashable, Sendable {
        /// `~/.claude/skills` or `~/.claude/commands`.
        case personal
        /// A project's `.claude` folder (the folder holding it).
        case project(String)
        /// Synced from claude.ai; Claude Code says not to edit these.
        case synced
        /// From an installed plugin; managed with /plugin in Claude Code.
        case plugin(String)
    }

    public enum Kind: Sendable { case skill, command }

    /// The name it is called by: the folder's (or file's) name, or the one its frontmatter gives.
    public var name: String
    public var description: String
    public var source: Source
    public var kind: Kind
    /// The skill's folder, or the command's file.
    public var path: String
    /// The file to open to edit it.
    public var file: String

    public var id: String { path }

    /// What a transcript calls it by: a plugin's skill as plugin:skill.
    public var callNames: [String] {
        if case .plugin(let plugin) = source { return ["\(plugin):\(name)"] }
        return [name]
    }

    /// Whether Splashdown may change it: plugin and synced skills are someone else's.
    public var isOwn: Bool {
        switch source {
        case .personal, .project: return true
        case .synced, .plugin: return false
        }
    }

    public init(name: String, description: String, source: Source, kind: Kind, path: String, file: String) {
        self.name = name
        self.description = description
        self.source = source
        self.kind = kind
        self.path = path
        self.file = file
    }
}

/// The states Claude Code's `skillOverrides` setting knows. Absent means on.
public enum SkillState: String, CaseIterable, Sendable {
    case on
    case nameOnly = "name-only"
    case userOnly = "user-invocable-only"
    case off

    public var title: String {
        switch self {
        case .on: return "On"
        case .nameOnly: return "Name only"
        case .userOnly: return "Only when typed"
        case .off: return "Off"
        }
    }

    public var detail: String {
        switch self {
        case .on: return "Claude can use it, and you can type it"
        case .nameOnly: return "Claude sees only its name until it is used"
        case .userOnly: return "Claude does not use it by itself; you can still type it"
        case .off: return "Hidden from Claude and from the / menu"
        }
    }
}

/// Finds Claude Code's skills and changes the settings Claude Code reads for them.
/// Where they live and how they are switched off follow Claude Code's documentation
/// (code.claude.com/docs/en/skills): personal, project (and its parents up to the repository),
/// synced, and plugin skills; `skillOverrides` in settings for on and off.
public enum SkillCatalog {
    /// Claude Code's own folder: `CLAUDE_CONFIG_DIR`, or `~/.claude`.
    public static func claudeHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        guard let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty else { return URL(fileURLWithPath: home).appendingPathComponent(".claude") }
        return URL(fileURLWithPath: expandHome(dir, home: home))
    }

    /// `~`, `$HOME` or `${HOME}` at the start of a path, as a shell would read it there.
    public static func expandHome(_ path: String, home: String) -> String {
        for lead in ["~", "${HOME}", "$HOME"] where path == lead || path.hasPrefix(lead + "/") {
            return home + path.dropFirst(lead.count)
        }
        return path
    }

    /// Every skill and command for a session working in `project` (nil: only the ones everywhere).
    public static func scan(claudeHome: URL, project: String?, pluginsRoot: URL? = nil) -> [SkillInfo] {
        var found: [SkillInfo] = []
        found += skills(in: claudeHome.appendingPathComponent("skills"), source: .personal)
        found += commands(in: claudeHome.appendingPathComponent("commands"), source: .personal)
        for root in projectRoots(project, claudeHome: claudeHome) {
            let dot = URL(fileURLWithPath: root).appendingPathComponent(".claude")
            found += skills(in: dot.appendingPathComponent("skills"), source: .project(root))
            found += commands(in: dot.appendingPathComponent("commands"), source: .project(root))
        }
        let synced = claudeHome.appendingPathComponent("skills/synced")
        for folder in subfolders(synced) { found += skills(in: folder, source: .synced) }
        for (plugin, folder) in pluginFolders(claudeHome: claudeHome, root: pluginsRoot, project: project) {
            found += skills(in: folder.appendingPathComponent("skills"), source: .plugin(plugin))
            found += commands(in: folder.appendingPathComponent("commands"), source: .plugin(plugin))
        }
        return found
    }

    /// The project's folder and, inside a git repository, its parents up to the repository's root,
    /// where Claude Code looks for `.claude/skills`; the nearest first. Outside a repository, only
    /// the folder itself. Never the home folder, whose `.claude` is the personal one.
    public static func projectRoots(_ project: String?, claudeHome: URL) -> [String] {
        guard let project, !project.isEmpty else { return [] }
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        let start = URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path
        guard start.hasPrefix("/"), start != "/", start != home else { return [] }
        // A folder whose .claude is Claude Code's own folder (CLAUDE_CONFIG_DIR pointing there) is read as personal.
        let own = claudeHome.resolvingSymlinksInPath().standardizedFileURL.path
        var roots: [String] = []
        var dir = start
        while true {
            if dir + "/.claude" != own { roots.append(dir) }
            if fm.fileExists(atPath: dir + "/.git") { return roots }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent == "/" || parent == home || parent.isEmpty { break }
            dir = parent
        }
        return start + "/.claude" == own ? [] : [start]
    }

    static func subfolders(_ url: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names.sorted().compactMap { name in
            var isDir: ObjCBool = false
            let child = url.appendingPathComponent(name)
            guard !name.hasPrefix("."), FileManager.default.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return child
        }
    }

    static func skills(in folder: URL, source: SkillInfo.Source) -> [SkillInfo] {
        subfolders(folder).compactMap { dir in
            // `synced` under the personal folder is claude.ai's, read on its own.
            if source == .personal && dir.lastPathComponent == "synced" { return nil }
            let file = dir.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let front = frontmatter(text)
            let name = front["name"].flatMap { $0.isEmpty ? nil : $0 } ?? dir.lastPathComponent
            return SkillInfo(name: name, description: front["description"] ?? "", source: source, kind: .skill, path: dir.path, file: file.path)
        }
    }

    /// Commands, also in subfolders. A subfolder only sorts them: the command is still called by
    /// its file's name (code.claude.com/docs: the folder shows in its description).
    static func commands(in folder: URL, source: SkillInfo.Source, prefix: String = "") -> [SkillInfo] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var result: [SkillInfo] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let file = folder.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if prefix.split(separator: ":").count < 4 { result += commands(in: file, source: source, prefix: prefix + name + ":") }
                continue
            }
            guard name.hasSuffix(".md"), let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let front = frontmatter(text)
            var description = front["description"] ?? ""
            if description.isEmpty {
                // A command often has no frontmatter: its first line of text says what it does.
                description = body(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty }.map { String($0.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces) } ?? ""
            }
            if !prefix.isEmpty { description = "(\(prefix.split(separator: ":").joined(separator: "/"))) " + description }
            result.append(SkillInfo(name: String(name.dropLast(3)), description: description, source: source, kind: .command,
                                    path: file.path, file: file.path))
        }
        return result
    }

    /// Installed plugins and their folders, from `installed_plugins.json` (read loosely: its layout
    /// is not documented beyond each install having an `installPath`). One per plugin; one switched
    /// off in `enabledPlugins`, or installed for another project, is left out.
    static func pluginFolders(claudeHome: URL, root: URL?, project: String?) -> [(String, URL)] {
        // The list is in the plugins folder; a relocated cache may be that folder or one inside it.
        let candidates = [root, root?.deletingLastPathComponent(), claudeHome.appendingPathComponent("plugins")].compactMap { $0 }
        guard let data = candidates.lazy.compactMap({ try? Data(contentsOf: $0.appendingPathComponent("installed_plugins.json")) }).first,
              let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var enabled: [String: Bool] = [:]
        for file in settingsFiles(claudeHome: claudeHome, project: project) {
            for (id, value) in readObject(file)?["enabledPlugins"] as? [String: Any] ?? [:] { if let on = value as? Bool { enabled[id] = on } }
        }
        let roots = Set(projectRoots(project, claudeHome: claudeHome))
        var result: [(String, URL)] = []
        var seen = Set<String>()
        func walk(_ value: Any, id: String?) {
            if let object = value as? [String: Any] {
                if let path = object["installPath"] as? String, let id, enabled[id] != false {
                    let forProject = (object["projectPath"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
                    // An id is name@origin; the skills are called by the name.
                    let plugin = String(id.split(separator: "@").first ?? Substring(id))
                    if forProject == nil || roots.contains(forProject!), seen.insert(plugin).inserted {
                        result.append((plugin, URL(fileURLWithPath: path)))
                    }
                }
                // In a fixed order, a project's install before the user's, so the same one wins every time.
                let keys = object.keys.sorted()
                for key in keys { walk(object[key]!, id: key.contains("@") ? key : id) }
            } else if let array = value as? [Any] {
                let projectFirst = array.sorted { a, b in
                    ((a as? [String: Any])?["projectPath"] != nil ? 0 : 1) < ((b as? [String: Any])?["projectPath"] != nil ? 0 : 1)
                }
                for child in projectFirst { walk(child, id: id) }
            }
        }
        walk(json, id: nil)
        return result.sorted { $0.0 < $1.0 }
    }

    /// The `key: value` lines between the leading `---` lines; quoted values unquoted, folded (`>`)
    /// and literal (`|`) values joined.
    public static func frontmatter(_ text: String) -> [String: String] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var result: [String: String] = [:]
        var index = 1
        while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "---" {
            let line = lines[index]
            index += 1
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value == ">" || value == "|" || value == ">-" || value == "|-" {
                var parts: [String] = []
                while index < lines.count, lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") || lines[index].isEmpty,
                      lines[index].trimmingCharacters(in: .whitespaces) != "---" {
                    parts.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                value = parts.joined(separator: value.hasPrefix(">") ? " " : "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                // A plain value may go on over indented lines.
                while index < lines.count, lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") {
                    let more = lines[index].trimmingCharacters(in: .whitespaces)
                    if !more.isEmpty { value += (value.isEmpty ? "" : " ") + more }
                    index += 1
                }
            }
            if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            } else if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            result[key] = value
        }
        return result
    }

    /// The text after the frontmatter.
    static func body(_ text: String) -> String {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return text }
        return lines[(close + 1)...].joined(separator: "\n")
    }

    // MARK: On and off

    /// The settings files Claude Code reads `skillOverrides` from for a skill, the one that wins last:
    /// the user's, then (for a session in a project) the project's shared and local ones.
    public static func settingsFiles(claudeHome: URL, project: String?) -> [URL] {
        var files = [claudeHome.appendingPathComponent("settings.json")]
        if let root = projectRoot(project, claudeHome: claudeHome) {
            let dot = URL(fileURLWithPath: root).appendingPathComponent(".claude")
            files.append(dot.appendingPathComponent("settings.json"))
            files.append(dot.appendingPathComponent("settings.local.json"))
        }
        return files
    }

    /// Where a project's settings are, and new project skills go: the session's own folder, which
    /// is where Claude Code reads `.claude/settings*.json` from (skills are also found further up).
    public static func projectRoot(_ project: String?, claudeHome: URL) -> String? {
        guard let project, let first = projectRoots(project, claudeHome: claudeHome).first else { return nil }
        // Only the session's own folder; when that is left out (its .claude is Claude's own), none.
        return first == URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path ? first : nil
    }

    /// What each name is set to, and in which file, as Claude Code would see it in that project.
    public static func states(claudeHome: URL, project: String?) -> [String: (state: SkillState, file: URL)] {
        var result: [String: (SkillState, URL)] = [:]
        for file in settingsFiles(claudeHome: claudeHome, project: project) {
            guard let object = readObject(file), let overrides = object["skillOverrides"] as? [String: Any] else { continue }
            for (name, value) in overrides {
                if let text = value as? String, let state = SkillState(rawValue: text) { result[name] = (state, file) }
            }
        }
        return result
    }

    /// The file a change for this skill is written to: the user's settings for one found everywhere,
    /// the project's own local settings (as Claude Code's /skills menu writes them) for a project's.
    public static func settingsFile(for skill: SkillInfo, claudeHome: URL, project: String?) -> URL {
        if case .project = skill.source, let root = projectRoot(project, claudeHome: claudeHome) {
            return URL(fileURLWithPath: root).appendingPathComponent(".claude/settings.local.json")
        }
        return claudeHome.appendingPathComponent("settings.json")
    }

    /// Sets a skill on or off where Claude Code will see it, and returns what it now is with where
    /// that is set (nil file: nowhere, so on). Written to the skill's own file (`settingsFile`). A
    /// setting for it in a file Claude Code reads after that one would still win: one in the
    /// project's local settings (the user's own, which /skills writes too) is taken out; one in the
    /// project's shared settings is left, and the result says so. Back on with an earlier file still
    /// saying otherwise, "on" is written, which is what overrides it.
    @discardableResult
    public static func change(_ skill: SkillInfo, to state: SkillState, claudeHome: URL, project: String?) throws -> (state: SkillState, file: URL?) {
        let target = settingsFile(for: skill, claudeHome: claudeHome, project: project)
        let files = settingsFiles(claudeHome: claudeHome, project: project)
        try setState(state, for: skill.name, in: target)
        // The project's local settings win over the target; one there for it is set the same way.
        if let local = files.last, local != target, files.count == 3, value(skill.name, in: local) != nil {
            // Back on: the entry goes (an explicit "on" is added below only if something still says otherwise).
            try setState(state, for: skill.name, in: local, explicit: state != .on)
        }
        if state == .on, let current = states(claudeHome: claudeHome, project: project)[skill.name], current.state != .on,
           let at = files.firstIndex(of: current.file), let mine = files.firstIndex(of: target), at < mine {
            try setState(.on, for: skill.name, in: target, explicit: true)
        }
        let now = states(claudeHome: claudeHome, project: project)[skill.name]
        return (now?.state ?? .on, now?.file)
    }

    static func value(_ name: String, in file: URL) -> String? {
        (readObject(file)?["skillOverrides"] as? [String: Any])?[name] as? String
    }

    public enum SettingsError: Error, CustomStringConvertible, Equatable {
        case notAnObject(String)
        public var description: String {
            switch self {
            case .notAnObject(let path): return "\(path) is not a JSON object, so Splashdown leaves it alone"
            }
        }
    }

    /// Sets `skillOverrides[name]` in a settings file (`.on` removes the entry, on being the
    /// default), keeping everything else in it. The file is made if it does not exist; one that is
    /// not a JSON object is not touched.
    public static func setState(_ state: SkillState, for name: String, in file: URL, explicit: Bool = false) throws {
        var object: [String: Any] = [:]
        // Back on (the default) with nothing to take out: no file is made or rewritten.
        if state == .on, !explicit, value(name, in: file) == nil, readObject(file) != nil || !FileManager.default.fileExists(atPath: file.path) { return }
        if FileManager.default.fileExists(atPath: file.path) {
            guard let read = readObject(file) else { throw SettingsError.notAnObject(file.path) }
            object = read
        }
        var overrides = object["skillOverrides"] as? [String: Any] ?? [:]
        if state == .on && !explicit { overrides[name] = nil } else { overrides[name] = state.rawValue }
        if overrides.isEmpty { object["skillOverrides"] = nil } else { object["skillOverrides"] = overrides }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Written to the file a link points at (a dotfiles repository), so the link stays one.
        let real = file.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data + Data("\n".utf8)).write(to: real, options: .atomic)
    }

    static func readObject(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: Adding

    /// Why a name cannot be a skill's: Claude Code calls it by its folder's name, so lower case,
    /// digits and hyphens; nil when it can.
    public static func nameProblem(_ name: String) -> String? {
        if name.isEmpty { return "A name is needed" }
        if name.count > 64 { return "At most 64 characters" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        if !name.unicodeScalars.allSatisfy(allowed.contains) { return "Lower-case letters, digits and hyphens only" }
        if name.hasPrefix("-") || name.hasSuffix("-") { return "Cannot start or end with a hyphen" }
        if name == "synced" || name.contains("anthropic") || name.contains("claude") { return "Names with “claude” or “anthropic” are Claude's own" }
        return nil
    }

    /// Makes a skill's folder with a SKILL.md in `skillsFolder`; returns the file.
    public static func create(name: String, description: String, in skillsFolder: URL) throws -> URL {
        let dir = skillsFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dir.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: dir.path])
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let summary = String(description.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(1024))
        let text = """
        ---
        name: \(name)
        description: \(quoteYAML(summary.isEmpty ? "What this skill does, and when Claude should use it." : summary))
        ---

        # \(name)

        Write here what Claude should do when it uses this skill.

        """
        let file = dir.appendingPathComponent("SKILL.md")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    static func quoteYAML(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// How many times a skill was used, out of counts by the name it was called by.
    public static func uses(_ skill: SkillInfo, in counts: [String: Int]) -> Int {
        skill.callNames.reduce(0) { $0 + (counts[$1] ?? 0) }
    }
}
