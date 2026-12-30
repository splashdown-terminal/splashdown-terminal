import Foundation

public enum CursorShape: String, Codable, CaseIterable, Sendable { case block, bar, underline }
public enum NotifyMode: String, Codable, CaseIterable, Sendable { case never, unfocused, always }
/// How the sidebar groups sessions.
public enum SidebarArrange: String, Codable, CaseIterable, Sendable { case type, folder, recent }
/// How the sessions of a context share the window. `layout-mode` in the settings file.
public enum LayoutMode: String, Codable, CaseIterable, Sendable {
    /// The selected session fills the window; the panes arranged in Multi are kept for later.
    case single
    /// The panes side by side and below each other; a session dragged onto a pane's edge goes there.
    case multi
}
/// A button in the menu bar above the terminals.
public enum ToolbarItem: String, Codable, CaseIterable, Sendable {
    // In the order the bar shows them, from the left (decided by the product owner, 2026-12-28:
    // Single, Multi, Overview, Prompt Manager, Dictate, Improve, the others, then Search).
    case single, multi, overview, prompts, dictate, improve, actions, tokens, skills, todos, search

    /// Shown until the user says otherwise; Inbox and Todos are opt-in.
    /// Decided by the product owner (2026-11-28): Inbox and Todos are hidden until the user
    /// switches them on in Settings > Toolbar. This also applies to a config file written before
    /// `toolbar-hidden` existed; that is intended, not an upgrade bug.
    public static let shownByDefault: Set<ToolbarItem> = Set(allCases).subtracting([.actions, .todos])

    /// The name in the `toolbar-hidden` line of the settings file. Inbox and Usage were called
    /// Action List and Token Stats until 2026-11-29; their old names are still read (`configAliases`).
    public var configName: String {
        switch self {
        case .actions: return "inbox"
        case .tokens: return "usage"
        default: return rawValue
        }
    }

    /// Names from before the rename of 2026-11-29, accepted when reading.
    static let configAliases: [String: ToolbarItem] = ["actions": .actions, "tokens": .tokens]

    public init?(configName: String) {
        if let item = ToolbarItem.allCases.first(where: { $0.configName == configName }) ?? ToolbarItem.configAliases[configName] {
            self = item
        } else {
            return nil
        }
    }

    public var title: String {
        switch self {
        case .single: return "Single"
        case .multi: return "Multi"
        case .actions: return "Inbox"
        case .tokens: return "Usage"
        case .skills: return "Skills"
        case .improve: return "Improve"
        case .todos: return "Todos"
        case .prompts: return "Prompt Manager"
        case .dictate: return "Dictate"
        case .overview: return "Overview"
        case .search: return "Search"
        }
    }
}
/// How much a session's row (its tab) in the sidebar shows.
public enum SessionRowStyle: String, Codable, CaseIterable, Sendable {
    /// One line: the name.
    case compact
    /// Two lines: the name and what is going on.
    case medium
    /// The name, what is going on, and the branch with how long it has been working or idle.
    case standard = "default"

    public var title: String {
        switch self {
        case .compact: return "Compact"
        case .medium: return "Medium"
        case .standard: return "Default"
        }
    }
}

/// How long the pointer rests on something before its tooltip shows.
public enum TooltipDelay: String, CaseIterable, Sendable {
    case immediate
    case veryShort = "very-short"
    case medium
    /// Whatever the Mac is set to: 1.5 s unless `defaults write` says otherwise.
    case system = "macos"

    /// Also the names of the first version (short, normal, long), which were 100, 500 and 1500 ms.
    public init?(setting: String) {
        switch setting {
        case "short": self = .veryShort
        case "normal": self = .medium
        case "long": self = .system
        default: self.init(rawValue: setting)
        }
    }

    public var title: String {
        switch self {
        case .immediate: return "Immediate"
        case .veryShort: return "Very short"
        case .medium: return "Medium"
        case .system: return "macOS setting"
        }
    }

    /// In milliseconds; nil for the Mac's own, which only the app can ask AppKit for.
    public var milliseconds: Int? {
        switch self {
        case .immediate: return 0
        case .veryShort: return 100
        case .medium: return 500
        case .system: return nil
        }
    }
}

/// User settings. Stored in `config` using Ghostty's `key = value` syntax.
public struct Settings: Equatable, Sendable {
    public var fontFamily: String = ""
    public var fontSize: Double = 13
    public var theme: String = "Splashdown Dark"
    public var lightTheme: String = ""
    public var cursorStyle: CursorShape = .block
    public var cursorBlink: Bool = true
    public var scrollbackLines: Int = 10_000
    public var optionAsMeta: Bool = true
    public var shell: String = ""
    public var copyOnSelect: Bool = false
    public var confirmClose: Bool = true
    public var restoreSessions: Bool = true
    public var notifyOnCommandFinish: NotifyMode = .unfocused
    public var notifyAfterSeconds: Int = 10
    public var notifyOnAgent: Bool = true
    /// Type "continue" into a Claude session whose answer was cut off because the Mac went to sleep.
    public var resumeAfterSleep: Bool = true
    /// Count how the user works (prompts, tool calls, waiting time; no text) for "Improve my workflow".
    /// Off also deletes what was counted.
    public var workflowMeasure: Bool = true
    /// The user has seen what "Ask Claude for more" sends and said it may be sent without asking each time.
    public var workflowClaude: Bool = false
    public var bellSound: Bool = false
    /// Notifications (an agent finished or waits, a long command ended) arrive silently unless this is on.
    public var notificationSound: Bool = false
    /// On battery: terminals draw fewer frames, the service checks sessions every 3 s instead of every
    /// second, and the sidebar takes routine updates at most every 2 s. See `PowerSource`.
    public var batterySaver: Bool = true
    public var backgroundOpacity: Double = 1
    /// Draw terminals with Metal on the GPU, as Ghostty, kitty and Alacritty do; off draws them with
    /// Core Graphics on the CPU.
    public var gpuRendering: Bool = true
    public var windowPadding: Double = 8
    /// ⌃⌥Space shows or hides Splashdown from anywhere. `show-hide-hotkey` in the settings file.
    /// Off in Splashdown Dev: both apps run at once, and one key cannot show both.
    public var showHideHotkey: Bool = AppVariant.current == .release
    public var doubleShiftSearch: Bool = true
    public var sidebarArrange: SidebarArrange = .type
    public var layoutMode: LayoutMode = .single
    /// The language dictation listens for, such as `sv-SE`. Empty: the language the Mac is set to.
    public var dictationLanguage: String = ""
    public var sidebarWidth: Double = 248
    public var panelWidth: Double = 380
    /// The buttons shown in the menu bar, in their fixed order.
    public var toolbarItems: Set<ToolbarItem> = ToolbarItem.shownByDefault
    /// 1: the session's name and the buttons on one line. 2: the buttons on a line of their own.
    public var toolbarRows: Int = 1
    public var sessionRowStyle: SessionRowStyle = .standard
    /// A symbol for what a session is (shell, service, agent…) at the start of its row.
    public var sessionKindIcon: Bool = false
    /// The project's own icon on a session's row.
    public var sessionProjectIcon: Bool = true
    /// The git section (branch, changes and git buttons) at the foot of the sidebar.
    public var sidebarGit: Bool = true
    /// A thin bar under each agent session: what was last asked, the answer, and what is left to do in git.
    public var agentStatusBar: Bool = true
    /// Claude sessions show the conversation as text to read (what was asked, what was answered, one
    /// line for the work in between) above a strip of the terminal, instead of the terminal alone.
    public var agentCompactView: Bool = true
    /// Tooltips when the pointer rests on a button, a label or a mark. Off: none anywhere.
    public var tooltips: Bool = true
    /// How long the pointer rests before a tooltip shows.
    public var tooltipDelay: TooltipDelay = .veryShort
    /// Tooltips also explain (what a mark means, why a run failed, what a click does); off: a few words.
    public var tooltipDetail: Bool = true
    /// Tooltips end with the button's keyboard shortcut, such as (⌘T).
    public var tooltipShortcuts: Bool = true
    /// The values of the `keybind` lines, in the order of the file. See `KeyBindingSet`.
    public var keybinds: [String] = []
    /// The user's own agents (Settings > Agents); the built-in ones are in `AgentCatalog.builtIn`.
    public var agents: [AgentDefinition] = []

    public init() {}

    /// The built-in agents and the user's own.
    public var agentCatalog: AgentCatalog { AgentCatalog(custom: agents) }

    public func shows(_ item: ToolbarItem) -> Bool { toolbarItems.contains(item) }

    /// Theme to use for the given system appearance.
    public func themeName(dark: Bool) -> String {
        (!dark && !lightTheme.isEmpty) ? lightTheme : theme
    }
}

public struct ConfigDiagnostic: Equatable, Sendable {
    public var line: Int
    public var message: String
    /// About a `keybind` line. These are shown to the user; a setting Splashdown does not know is not.
    public var isKeybind: Bool

    public init(line: Int, message: String, isKeybind: Bool = false) {
        self.line = line
        self.message = message
        self.isKeybind = isKeybind
    }
}

public enum ConfigFile {
    public static func parseLines(_ text: String) -> [(line: Int, key: String, value: String)] {
        var result: [(Int, String, String)] = []
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else {
                result.append((index + 1, line, ""))
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            result.append((index + 1, key, value))
        }
        return result
    }

    static func bool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    public static func parse(_ text: String, base: Settings = Settings()) -> (settings: Settings, diagnostics: [ConfigDiagnostic]) {
        var (s, diags, keybinds) = parseSettings(text, base: base)
        s.keybinds = keybinds.map(\.value)
        for problem in KeyBindingSet.resolve(s.keybinds, lineNumbers: keybinds.map(\.line)).problems {
            diags.append(ConfigDiagnostic(line: keybinds[problem.index].line, message: problem.message, isKeybind: true))
        }
        return (s, diags.sorted { $0.line < $1.line })
    }

    /// Everything but the `keybind` lines, which are handed back as they are.
    static func parseSettings(_ text: String, base: Settings) -> (settings: Settings, diagnostics: [ConfigDiagnostic], keybinds: [(line: Int, value: String)]) {
        var s = base
        var diags: [ConfigDiagnostic] = []
        var keybinds: [(line: Int, value: String)] = []
        var agentLines: [(line: Int, key: String, value: String)] = []
        func bad(_ line: Int, _ key: String, _ value: String) {
            diags.append(ConfigDiagnostic(line: line, message: "Invalid value “\(value)” for \(key)"))
        }
        for (line, key, value) in parseLines(text) {
            switch key {
            case "font-family": s.fontFamily = value
            case "font-size":
                if let v = Double(value), v >= 6, v <= 72 { s.fontSize = v } else { bad(line, key, value) }
            case "theme":
                // Ghostty allows `light:Name,dark:Name`.
                if value.contains(":") {
                    for part in value.split(separator: ",") {
                        let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                        guard pair.count == 2 else { continue }
                        if pair[0] == "light" { s.lightTheme = pair[1] } else if pair[0] == "dark" { s.theme = pair[1] }
                    }
                } else {
                    s.theme = value
                    s.lightTheme = ""
                }
            case "cursor-style":
                if let v = CursorShape(rawValue: value) { s.cursorStyle = v } else { bad(line, key, value) }
            case "cursor-style-blink":
                if let v = bool(value) { s.cursorBlink = v } else { bad(line, key, value) }
            case "scrollback-lines":
                if let v = Int(value), v >= 0, v <= 1_000_000 { s.scrollbackLines = v } else { bad(line, key, value) }
            case "scrollback-limit":
                // Ghostty counts bytes; convert roughly at 100 bytes per line.
                if let v = Int(value), v >= 0 { s.scrollbackLines = min(1_000_000, max(1000, v / 100)) } else { bad(line, key, value) }
            case "macos-option-as-alt":
                if let v = bool(value) { s.optionAsMeta = v } else if ["left", "right"].contains(value) { s.optionAsMeta = true } else { bad(line, key, value) }
            case "command", "shell": s.shell = value
            case "copy-on-select":
                if let v = bool(value) { s.copyOnSelect = v } else if value == "clipboard" { s.copyOnSelect = true } else { bad(line, key, value) }
            case "confirm-close-surface", "confirm-close":
                if let v = bool(value) { s.confirmClose = v } else if value == "always" { s.confirmClose = true } else { bad(line, key, value) }
            case "restore-sessions", "window-save-state":
                if let v = bool(value) { s.restoreSessions = v } else if value == "always" || value == "default" { s.restoreSessions = true } else if value == "never" { s.restoreSessions = false } else { bad(line, key, value) }
            case "notify-on-command-finish":
                if let v = NotifyMode(rawValue: value) { s.notifyOnCommandFinish = v } else { bad(line, key, value) }
            case "notify-on-command-finish-after":
                let digits = value.hasSuffix("s") ? String(value.dropLast()) : value
                if let v = Int(digits), v >= 0 { s.notifyAfterSeconds = v } else { bad(line, key, value) }
            case "notify-on-agent":
                if let v = bool(value) { s.notifyOnAgent = v } else { bad(line, key, value) }
            case "resume-after-sleep":
                if let v = bool(value) { s.resumeAfterSleep = v } else { bad(line, key, value) }
            case "workflow-measure":
                if let v = bool(value) { s.workflowMeasure = v } else { bad(line, key, value) }
            case "workflow-claude":
                if let v = bool(value) { s.workflowClaude = v } else { bad(line, key, value) }
            case "bell-sound":
                if let v = bool(value) { s.bellSound = v } else { bad(line, key, value) }
            case "notification-sound":
                if let v = bool(value) { s.notificationSound = v } else { bad(line, key, value) }
            case "battery-saver":
                if let v = bool(value) { s.batterySaver = v } else { bad(line, key, value) }
            case "background-opacity":
                if let v = Double(value), v >= 0.2, v <= 1 { s.backgroundOpacity = v } else { bad(line, key, value) }
            case "gpu-rendering":
                if let v = bool(value) { s.gpuRendering = v } else { bad(line, key, value) }
            case "window-padding-x", "window-padding-y", "window-padding":
                if let v = Double(value.split(separator: ",").first.map(String.init) ?? ""), v >= 0, v <= 64 { s.windowPadding = v } else { bad(line, key, value) }
            case "show-hide-hotkey", "quick-terminal-hotkey": // the second: the name until 2026-11-29
                if let v = bool(value) { s.showHideHotkey = v } else { bad(line, key, value) }
            case "double-shift-search":
                if let v = bool(value) { s.doubleShiftSearch = v } else { bad(line, key, value) }
            case "sidebar-width":
                if let v = Double(value), v >= 120, v <= 1200 { s.sidebarWidth = v } else { bad(line, key, value) }
            case "panel-width":
                if let v = Double(value), v >= 160, v <= 1600 { s.panelWidth = v } else { bad(line, key, value) }
            case "sidebar-arrange":
                if let v = SidebarArrange(rawValue: value) { s.sidebarArrange = v } else { bad(line, key, value) }
            case "layout-mode":
                if let v = LayoutMode(rawValue: value) { s.layoutMode = v } else { bad(line, key, value) }
            case "toolbar-hidden":
                // The buttons hidden, so a button added in a later version shows up by itself.
                let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let items = names.compactMap(ToolbarItem.init(configName:))
                // A name this build does not know (from a later one) is passed over, not the whole list.
                s.toolbarItems = Set(ToolbarItem.allCases).subtracting(items)
            case "toolbar-rows":
                if let v = Int(value), v == 1 || v == 2 { s.toolbarRows = v } else { bad(line, key, value) }
            case "session-row-style":
                if let v = SessionRowStyle(rawValue: value) { s.sessionRowStyle = v } else { bad(line, key, value) }
            case "session-row-kind-icon":
                if let v = bool(value) { s.sessionKindIcon = v } else { bad(line, key, value) }
            case "session-row-project-icon":
                if let v = bool(value) { s.sessionProjectIcon = v } else { bad(line, key, value) }
            case "sidebar-git":
                if let v = bool(value) { s.sidebarGit = v } else { bad(line, key, value) }
            case "agent-status-bar":
                if let v = bool(value) { s.agentStatusBar = v } else { bad(line, key, value) }
            case "agent-compact-view":
                if let v = bool(value) { s.agentCompactView = v } else { bad(line, key, value) }
            case "tooltips":
                if let v = bool(value) { s.tooltips = v } else { bad(line, key, value) }
            case "tooltip-delay":
                if let v = TooltipDelay(setting: value) { s.tooltipDelay = v } else { bad(line, key, value) }
            case "tooltip-detail":
                if let v = bool(value) { s.tooltipDetail = v } else { bad(line, key, value) }
            case "tooltip-shortcuts":
                if let v = bool(value) { s.tooltipShortcuts = v } else { bad(line, key, value) }
            case "dictation-language":
                if value.count <= 20, value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) { s.dictationLanguage = value } else { bad(line, key, value) }
            case "keybind":
                keybinds.append((line, value))
            default:
                if key.hasPrefix("agent.") { agentLines.append((line, key, value)); continue }
                diags.append(ConfigDiagnostic(line: line, message: "Unknown setting “\(key)” (ignored)"))
            }
        }
        // A file without agent lines keeps the base's agents (importing a Ghostty config, say).
        if !agentLines.isEmpty {
            let parsed = AgentCatalog.parse(agentLines)
            s.agents = parsed.agents
            diags += parsed.diagnostics
        }
        return (s, diags, keybinds)
    }

    /// One setting as written to the file: the keys that set it (the one Splashdown writes first)
    /// and its value, nil when it is left out.
    struct Entry {
        let keys: [String]
        let value: (Settings) -> String?
    }

    static let entries: [Entry] = [
        Entry(keys: ["font-family"]) { $0.fontFamily.isEmpty ? nil : $0.fontFamily },
        Entry(keys: ["font-size"]) { trim($0.fontSize) },
        Entry(keys: ["theme"]) { $0.lightTheme.isEmpty ? $0.theme : "light:\($0.lightTheme),dark:\($0.theme)" },
        Entry(keys: ["cursor-style"]) { $0.cursorStyle.rawValue },
        Entry(keys: ["cursor-style-blink"]) { String($0.cursorBlink) },
        Entry(keys: ["scrollback-lines", "scrollback-limit"]) { String($0.scrollbackLines) },
        Entry(keys: ["macos-option-as-alt"]) { String($0.optionAsMeta) },
        Entry(keys: ["command", "shell"]) { $0.shell.isEmpty ? nil : $0.shell },
        Entry(keys: ["copy-on-select"]) { String($0.copyOnSelect) },
        Entry(keys: ["confirm-close", "confirm-close-surface"]) { String($0.confirmClose) },
        Entry(keys: ["restore-sessions", "window-save-state"]) { String($0.restoreSessions) },
        Entry(keys: ["notify-on-command-finish"]) { $0.notifyOnCommandFinish.rawValue },
        Entry(keys: ["notify-on-command-finish-after"]) { String($0.notifyAfterSeconds) },
        Entry(keys: ["notify-on-agent"]) { String($0.notifyOnAgent) },
        Entry(keys: ["resume-after-sleep"]) { String($0.resumeAfterSleep) },
        Entry(keys: ["workflow-measure"]) { String($0.workflowMeasure) },
        Entry(keys: ["workflow-claude"]) { String($0.workflowClaude) },
        Entry(keys: ["bell-sound"]) { String($0.bellSound) },
        Entry(keys: ["notification-sound"]) { String($0.notificationSound) },
        Entry(keys: ["battery-saver"]) { String($0.batterySaver) },
        Entry(keys: ["background-opacity"]) { trim($0.backgroundOpacity) },
        Entry(keys: ["gpu-rendering"]) { String($0.gpuRendering) },
        Entry(keys: ["window-padding", "window-padding-x", "window-padding-y"]) { trim($0.windowPadding) },
        Entry(keys: ["show-hide-hotkey", "quick-terminal-hotkey"]) { String($0.showHideHotkey) },
        Entry(keys: ["double-shift-search"]) { String($0.doubleShiftSearch) },
        Entry(keys: ["sidebar-arrange"]) { $0.sidebarArrange.rawValue },
        Entry(keys: ["layout-mode"]) { $0.layoutMode.rawValue },
        Entry(keys: ["dictation-language"]) { $0.dictationLanguage },
        Entry(keys: ["sidebar-width"]) { trim($0.sidebarWidth) },
        Entry(keys: ["panel-width"]) { trim($0.panelWidth) },
        Entry(keys: ["toolbar-hidden"]) { s in
            ToolbarItem.allCases.filter { !s.toolbarItems.contains($0) }.map(\.configName).joined(separator: ",")
        },
        Entry(keys: ["toolbar-rows"]) { String($0.toolbarRows) },
        Entry(keys: ["session-row-style"]) { $0.sessionRowStyle.rawValue },
        Entry(keys: ["session-row-kind-icon"]) { String($0.sessionKindIcon) },
        Entry(keys: ["session-row-project-icon"]) { String($0.sessionProjectIcon) },
        Entry(keys: ["sidebar-git"]) { String($0.sidebarGit) },
        Entry(keys: ["agent-status-bar"]) { String($0.agentStatusBar) },
        Entry(keys: ["agent-compact-view"]) { String($0.agentCompactView) },
        Entry(keys: ["tooltips"]) { String($0.tooltips) },
        Entry(keys: ["tooltip-delay"]) { $0.tooltipDelay.rawValue },
        Entry(keys: ["tooltip-detail"]) { String($0.tooltipDetail) },
        Entry(keys: ["tooltip-shortcuts"]) { String($0.tooltipShortcuts) },
    ]

    /// A whole new file with every setting.
    public static func serialize(_ s: Settings) -> String {
        var lines = ["# Splashdown settings. Same syntax as Ghostty: key = value.", "# Edit here or in Splashdown > Settings."]
        for entry in entries { if let value = entry.value(s) { lines.append("\(entry.keys[0]) = \(value)") } }
        lines += AgentCatalog.serialize(s.agents)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The key a line sets, nil for blank lines, comments and lines without `=`.
    static func key(of line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { return nil }
        return trimmed[..<eq].trimmingCharacters(in: .whitespaces)
    }

    /// The file the user has, with only the settings that changed rewritten: lines that set them
    /// get the new value, settings not in the file yet are added at the end, and every other line
    /// (comments, settings Splashdown does not know, lines it cannot read) stays exactly as it was.
    public static func patch(_ text: String, with new: Settings) -> String {
        let current = parse(text).settings
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { lines.removeLast() }
        for entry in entries {
            let before = entry.value(current), after = entry.value(new)
            guard before != after else { continue }
            let line = "\(entry.keys[0]) = \(after ?? "")"
            var found = false
            for index in lines.indices {
                guard let key = key(of: lines[index]), entry.keys.contains(key) else { continue }
                lines[index] = line
                found = true
            }
            if !found, after != nil { lines.append(line) }
        }
        // The agents are several lines each: all of them are written again when any changed.
        if current.agents != new.agents {
            lines.removeAll { key(of: $0)?.hasPrefix("agent.") == true }
            lines += AgentCatalog.serialize(new.agents)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func trim(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }

    public static func load(paths: SplashdownPaths) -> Settings {
        guard let text = try? String(contentsOf: paths.configFile, encoding: .utf8) else { return Settings() }
        return parse(text).settings
    }

    /// The settings with what could not be read, and the text they were read from (nil without a file).
    public static func loadChecked(paths: SplashdownPaths) -> (settings: Settings, diagnostics: [ConfigDiagnostic], text: String?) {
        guard let text = try? String(contentsOf: paths.configFile, encoding: .utf8) else { return (Settings(), [], nil) }
        let parsed = parse(text)
        return (parsed.settings, parsed.diagnostics, text)
    }

    /// Rewrites the settings file as text: `change` gets what is there (a new file's worth when
    /// there is none) and returns what should be. Used for the `keybind` lines.
    public static func rewrite(paths: SplashdownPaths, current: Settings, _ change: (String) -> String) throws {
        let url = paths.configFile
        let text: String
        if FileManager.default.fileExists(atPath: url.path) {
            // One that exists but cannot be read as text is left alone.
            text = try String(contentsOf: url, encoding: .utf8)
        } else {
            text = serialize(current)
        }
        let changed = change(text)
        if changed != text || !FileManager.default.fileExists(atPath: url.path) { try AtomicFile.write(changed, to: url) }
    }

    /// Writes the settings into the existing file without disturbing what else it holds. A file
    /// that cannot be read as text is kept as `config.bak-<time>` before a new one is written.
    public static func save(_ settings: Settings, paths: SplashdownPaths) throws {
        let url = paths.configFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            try AtomicFile.write(serialize(settings), to: url)
            return
        }
        // One that exists but cannot be read is not replaced.
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            let backup = url.deletingLastPathComponent().appendingPathComponent("config.bak-\(Int(Date().timeIntervalSince1970))")
            if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: url, to: backup) }
            try AtomicFile.write(serialize(settings), to: url)
            return
        }
        let patched = patch(text, with: settings)
        if patched != text { try AtomicFile.write(patched, to: url) }
    }

    /// Locations Ghostty reads its configuration from.
    public static func ghosttyConfigCandidates(home: String = NSHomeDirectory()) -> [String] {
        [home + "/.config/ghostty/config",
         home + "/Library/Application Support/com.mitchellh.ghostty/config"]
    }

    /// Applies the settings Splashdown understands from a Ghostty config; returns what was skipped.
    /// `keybinds` are the Ghostty key bindings that have a Splashdown action, as `keybind` values to add
    /// to the settings file (`addingKeybinds`); they are also in the returned settings.
    public static func importGhostty(_ text: String, into base: Settings) -> (settings: Settings, imported: Int, skipped: [String], keybinds: [String]) {
        var (settings, diags, lines) = parseSettings(text, base: base)
        let total = parseLines(text).count
        let keys = importGhosttyKeybinds(lines.map(\.value))
        settings.keybinds = parse(addingKeybinds(base.keybinds.map { "keybind = \($0)\n" }.joined(), keys.keybinds)).settings.keybinds
        let skipped = diags.map(\.message) + keys.skipped
        return (settings, total - skipped.count, skipped, keys.keybinds)
    }
}
