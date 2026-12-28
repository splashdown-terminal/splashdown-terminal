import Foundation

// Key bindings: one table of actions, the chords that trigger them, and the `keybind` lines of the
// settings file that change them. The syntax is Ghostty's: `keybind = cmd+shift+k=new_shell`.

public struct KeyBindingError: Error, Equatable, CustomStringConvertible, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct KeyMods: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let cmd = KeyMods(rawValue: 1)
    public static let ctrl = KeyMods(rawValue: 2)
    public static let alt = KeyMods(rawValue: 4)
    public static let shift = KeyMods(rawValue: 8)

    static let names: [String: KeyMods] = [
        "cmd": .cmd, "command": .cmd, "super": .cmd,
        "ctrl": .ctrl, "control": .ctrl,
        "alt": .alt, "opt": .alt, "option": .alt,
        "shift": .shift,
    ]
}

/// One key with its modifiers.
///
/// `key` is either a named key (`enter`, `tab`, `up`, `f5`…) or the single character the key types
/// without modifiers on the user's keyboard layout, in lower case (`a`, `1`, `ö`, `,`).
public struct KeyChord: Hashable, Sendable {
    public var mods: KeyMods
    public var key: String

    public init(mods: KeyMods, key: String) {
        self.mods = mods
        self.key = key
    }

    /// Keys with a name, as Splashdown writes them.
    public static let namedKeys: [String] = ["enter", "tab", "space", "escape", "backspace", "delete", "up", "down", "left", "right",
                                             "home", "end", "page_up", "page_down"] + (1...20).map { "f\($0)" }

    /// Characters written by name in the settings file (`+`, `=` and `>` are part of the syntax).
    static let characterNames: [(name: String, character: String)] = [
        ("plus", "+"), ("equal", "="), ("minus", "-"), ("comma", ","), ("period", "."), ("slash", "/"), ("backslash", "\\"),
        ("semicolon", ";"), ("apostrophe", "'"), ("bracket_left", "["), ("bracket_right", "]"), ("backquote", "`"), ("greater", ">"),
    ]

    /// Other spellings that are accepted, Ghostty's among them.
    static let aliases: [String: String] = {
        var map: [String: String] = [
            "return": "enter", "esc": "escape", "arrow_up": "up", "arrow_down": "down", "arrow_left": "left", "arrow_right": "right",
            "pageup": "page_up", "pagedown": "page_down", "pgup": "page_up", "pgdn": "page_down", "quote": "'", "grave_accent": "`",
            "grave": "`", "left_bracket": "[", "right_bracket": "]", "dot": ".", "hyphen": "-", "kp_enter": "enter", "numpad_enter": "enter",
            "forward_delete": "delete",
        ]
        for (name, character) in characterNames { map[name] = character }
        for name in namedKeys { map[name] = name }
        for digit in 0...9 { map["digit_\(digit)"] = "\(digit)" }
        for letter in "abcdefghijklmnopqrstuvwxyz" { map["key_\(letter)"] = String(letter) }
        return map
    }()

    public static func parse(_ text: String) throws -> KeyChord {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw KeyBindingError("No key given") }
        var parts = trimmed.components(separatedBy: "+")
        // `cmd++` and `+`: the key is the plus sign itself.
        if trimmed == "+" {
            parts = ["plus"]
        } else if trimmed.hasSuffix("++") {
            parts = Array(parts.dropLast(2)) + ["plus"]
        }
        var mods: KeyMods = []
        for part in parts.dropLast() {
            let name = part.trimmingCharacters(in: .whitespaces).lowercased()
            guard let mod = KeyMods.names[name] else {
                throw KeyBindingError("“\(trimmed)” is not a key Splashdown can read: “\(part)” is not one of cmd, ctrl, alt and shift")
            }
            mods.insert(mod)
        }
        let last = (parts.last ?? "").trimmingCharacters(in: .whitespaces)
        guard !last.isEmpty else { throw KeyBindingError("“\(trimmed)” names no key after the last +") }
        if let named = aliases[last.lowercased()] { return KeyChord(mods: mods, key: named) }
        guard last.count == 1 else { throw KeyBindingError("“\(trimmed)” is not a key Splashdown can read: there is no key called “\(last)”") }
        return KeyChord(mods: mods, key: last.lowercased())
    }

    /// As written in the settings file: `cmd+shift+k`.
    public var configText: String {
        var parts: [String] = []
        if mods.contains(.cmd) { parts.append("cmd") }
        if mods.contains(.ctrl) { parts.append("ctrl") }
        if mods.contains(.alt) { parts.append("alt") }
        if mods.contains(.shift) { parts.append("shift") }
        parts.append(KeyChord.characterNames.first { $0.character == key }?.name ?? key)
        return parts.joined(separator: "+")
    }

    static let glyphs: [String: String] = [
        "enter": "↩", "tab": "⇥", "space": "Space", "escape": "⎋", "backspace": "⌫", "delete": "⌦", "up": "↑", "down": "↓",
        "left": "←", "right": "→", "home": "↖", "end": "↘", "page_up": "⇞", "page_down": "⇟", "-": "−",
    ]

    /// As shown to the user, the way macOS writes shortcuts: `⇧⌘K`.
    public var display: String {
        var text = ""
        if mods.contains(.ctrl) { text += "⌃" }
        if mods.contains(.alt) { text += "⌥" }
        if mods.contains(.shift) { text += "⇧" }
        if mods.contains(.cmd) { text += "⌘" }
        return text + (KeyChord.glyphs[key] ?? key.uppercased())
    }
}

/// What has to be pressed for a binding: one chord, or several after each other (`ctrl+a>c`).
public struct KeyTrigger: Hashable, Sendable {
    public var chords: [KeyChord]

    public init(_ chords: [KeyChord]) { self.chords = chords }
    public init(_ chord: KeyChord) { chords = [chord] }

    public static func parse(_ text: String) throws -> KeyTrigger {
        let parts = text.components(separatedBy: ">")
        guard parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw KeyBindingError("“\(text.trimmingCharacters(in: .whitespaces))” has an empty step; a sequence is written ctrl+a>c")
        }
        return KeyTrigger(try parts.map(KeyChord.parse))
    }

    public var configText: String { chords.map(\.configText).joined(separator: ">") }
    public var display: String { chords.map(\.display).joined(separator: " ") }
    public var isSequence: Bool { chords.count > 1 }
}

/// Where an action is listed in Settings › Keys and in the README.
public enum KeyActionGroup: String, CaseIterable, Sendable {
    case find, sessions, contexts, terminal, settings, app

    public var title: String {
        switch self {
        case .find: return "Find your way"
        case .sessions: return "Sessions and panes"
        case .contexts: return "Contexts (Workspaces)"
        case .terminal: return "Terminal and text"
        case .settings: return "Settings"
        case .app: return "Splashdown"
        }
    }
}

/// One thing Splashdown can do from the keyboard or a menu.
public struct KeyAction: Sendable, Equatable {
    /// The name used in `keybind` lines: `new_shell`, `goto_context:3`.
    public let name: String
    /// The older dotted id, still used by menus, tests and Search Everything: `new.shell`.
    public let command: String
    public let title: String
    public let symbol: String
    public let group: KeyActionGroup
    /// Default shortcuts as written in the settings file; the first is the one shown.
    public let defaults: [String]
    /// Listed among the commands of Search Everything.
    public let inSearch: Bool
    /// Other words for it that Search Everything and Settings › Keys also match: what the rest of
    /// the field calls it ("workspace" for a context) and the name it had before.
    public let keywords: String

    init(_ name: String, _ command: String, _ title: String, _ symbol: String, _ group: KeyActionGroup, _ defaults: [String] = [], inSearch: Bool = true,
         keywords: String? = nil) {
        self.keywords = keywords ?? (group == .contexts ? "workspace" : "")
        self.name = name
        self.command = command
        self.title = title
        self.symbol = symbol
        self.group = group
        self.defaults = defaults
        self.inSearch = inSearch
    }

    public var defaultTriggers: [KeyTrigger] { defaults.compactMap { try? KeyTrigger.parse($0) } }
}

/// An entry of a menu in the menu bar.
public indirect enum MenuEntry: Sendable, Equatable {
    /// An action, with the title it has in the menu when that differs from its own.
    case action(String, title: String? = nil)
    case separator
    case submenu(String, [MenuEntry])
    /// Not shown; there so the action's shortcut also works in windows other than the main one.
    case hidden(String)
    /// The contexts that exist, by name.
    case contexts

    public var actionNames: [String] {
        switch self {
        case .action(let name, _), .hidden(let name): return [name]
        case .submenu(_, let entries): return entries.flatMap(\.actionNames)
        case .separator, .contexts: return []
        }
    }
}

public struct MenuSpec: Sendable, Equatable {
    public let title: String
    public let entries: [MenuEntry]
}

/// The one table of actions. Menus, default shortcuts, Search Everything's commands, Settings › Keys
/// and the README's table are all made from it.
public enum KeyActions {
    public static let all: [KeyAction] = {
        var list: [KeyAction] = [
            // Find your way
            KeyAction("search_everything", "search", "Search Everything", "magnifyingglass", .find, ["cmd+p"], inSearch: false),
            KeyAction("toggle_inbox", "panel.actions", "Inbox", "tray.full", .find, ["cmd+shift+a"], keywords: "action list"),
            KeyAction("next_needs_me", "attention.next", "Go to Next Session That Needs Me", "bell.badge", .find, ["cmd+shift+u"]),
            KeyAction("toggle_usage", "panel.tokens", "Usage", "chart.bar.xaxis", .find, ["cmd+shift+k"], keywords: "token stats"),
            KeyAction("toggle_skills", "panel.skills", "Skills", "sparkles", .find, ["cmd+shift+l"]),
            KeyAction("toggle_improve", "panel.improve", "Improve My Workflow", "wand.and.stars", .find, ["cmd+shift+i"], keywords: "suggestions coach productivity"),
            KeyAction("toggle_todos", "panel.todos", "Todos", "checklist", .find, ["cmd+shift+t"]),
            KeyAction("toggle_prompt_manager", "prompts", "Prompt Manager", "text.quote", .find, ["cmd+shift+p"]),
            KeyAction("new_prompt", "prompts.new", "New Prompt", "square.and.pencil", .find),
            KeyAction("toggle_dictation", "dictate", "Dictate", "mic", .find, ["cmd+shift+m"]),
            KeyAction("layout_single", "layout.single", "Single: One Session at a Time", "rectangle", .find, keywords: "layout full window one pane"),
            KeyAction("layout_multi", "layout.multi", "Multi: Sessions Side by Side", "rectangle.split.2x1", .find, keywords: "layout split panes tile below arrange drag"),
            KeyAction("toggle_overview", "overview", "Overview of All Sessions", "square.grid.2x2", .find, ["cmd+shift+o"]),
            KeyAction("toggle_compact_view", "compact", "Compact View of Claude Sessions", "text.alignleft", .find, ["cmd+shift+b"],
                      keywords: "default view conversation reading clutter terminal output"),
            KeyAction("toggle_sidebar", "sidebar", "Toggle Sidebar", "sidebar.left", .find, ["cmd+ctrl+s"]),
            KeyAction("arrange_by_type", "arrange.type", "Arrange Sessions by Type", "square.stack.3d.up", .find),
            KeyAction("arrange_by_folder", "arrange.folder", "Arrange Sessions by Folder", "folder", .find),
            KeyAction("arrange_by_recent", "arrange.recent", "Arrange Sessions by Most Recent Change", "clock", .find),
            // Sessions and panes
            KeyAction("new_shell", "new.shell", "New Shell", "terminal", .sessions, ["cmd+t"]),
            KeyAction("new_session", "new.session", "New Session…", "plus.square", .sessions, ["cmd+n"]),
            KeyAction("new_service", "new.service", "New Service…", "server.rack", .sessions),
            KeyAction("new_port_forward", "new.portforward", "New Port Forward…", "arrow.left.arrow.right", .sessions),
            KeyAction("new_tool", "new.tool", "New Tool… (k9s, lazygit, htop)", "wrench.and.screwdriver", .sessions),
            KeyAction("split_right", "split.right", "Split Right", "rectangle.split.2x1", .sessions, ["cmd+d"]),
            KeyAction("split_down", "split.down", "Split Down", "rectangle.split.1x2", .sessions, ["cmd+shift+d"]),
            KeyAction("close_pane", "pane.close", "Close Pane", "xmark.rectangle", .sessions, ["cmd+w"]),
            KeyAction("zoom_pane", "pane.zoom", "Zoom Pane", "arrow.up.left.and.arrow.down.right", .sessions, ["cmd+shift+enter"]),
            KeyAction("next_pane", "pane.next", "Next Pane", "arrow.right.square", .sessions, ["cmd+alt+right"]),
            KeyAction("previous_pane", "pane.previous", "Previous Pane", "arrow.left.square", .sessions, ["cmd+alt+left"]),
            KeyAction("next_session", "session.next", "Next Session", "chevron.down", .sessions, ["cmd+alt+down"]),
            KeyAction("previous_session", "session.previous", "Previous Session", "chevron.up", .sessions, ["cmd+alt+up"]),
            KeyAction("close_session", "session.close", "Close Session", "xmark.circle", .sessions, ["cmd+shift+w"]),
            KeyAction("restart_session", "session.restart", "Restart Session", "arrow.clockwise", .sessions, ["cmd+shift+r"]),
            KeyAction("rename_session", "session.rename", "Rename Session", "pencil", .sessions),
            KeyAction("edit_session", "session.edit", "Edit Session…", "slider.horizontal.3", .sessions),
            KeyAction("move_session_up", "session.moveup", "Move Session Up in the Sidebar", "arrow.up", .sessions),
            KeyAction("move_session_down", "session.movedown", "Move Session Down in the Sidebar", "arrow.down", .sessions),
            // Contexts
            KeyAction("new_context", "context.new", "New Context…", "circle.hexagongrid", .contexts, ["cmd+shift+n"]),
            KeyAction("edit_context", "context.edit", "Edit Context…", "pencil.circle", .contexts),
            KeyAction("delete_context", "context.delete", "Delete Context…", "trash", .contexts),
            KeyAction("next_context", "context.next", "Next Context", "arrow.right.circle", .contexts, ["ctrl+tab"]),
            KeyAction("previous_context", "context.previous", "Previous Context", "arrow.left.circle", .contexts, ["ctrl+shift+tab"]),
            // Terminal and text
            KeyAction("copy", "edit.copy", "Copy", "doc.on.doc", .terminal, ["cmd+c"], inSearch: false),
            KeyAction("paste", "edit.paste", "Paste", "doc.on.clipboard", .terminal, ["cmd+v"], inSearch: false),
            KeyAction("cut", "edit.cut", "Cut", "scissors", .terminal, ["cmd+x"], inSearch: false),
            KeyAction("select_all", "edit.selectall", "Select All", "selection.pin.in.out", .terminal, ["cmd+a"], inSearch: false),
            KeyAction("undo", "edit.undo", "Undo", "arrow.uturn.backward", .terminal, ["cmd+z"], inSearch: false),
            KeyAction("redo", "edit.redo", "Redo", "arrow.uturn.forward", .terminal, ["cmd+shift+z"], inSearch: false),
            KeyAction("find", "edit.find", "Find in Scrollback…", "text.magnifyingglass", .terminal, ["cmd+f"], inSearch: false),
            KeyAction("find_next", "edit.findnext", "Find Next", "chevron.down.circle", .terminal, ["cmd+g"], inSearch: false),
            KeyAction("find_previous", "edit.findprevious", "Find Previous", "chevron.up.circle", .terminal, ["cmd+shift+g"], inSearch: false),
            KeyAction("clear_scrollback", "terminal.clear", "Clear Scrollback", "eraser", .terminal, ["cmd+k"]),
            KeyAction("font_bigger", "font.bigger", "Bigger Text", "textformat.size.larger", .terminal, ["cmd+plus", "cmd+equal"]),
            KeyAction("font_smaller", "font.smaller", "Smaller Text", "textformat.size.smaller", .terminal, ["cmd+minus"]),
            KeyAction("font_reset", "font.reset", "Reset Text Size", "textformat.size", .terminal, ["cmd+0"]),
            // Settings
            KeyAction("open_settings", "settings", "Settings…", "gearshape", .settings, ["cmd+comma"]),
            KeyAction("edit_aliases", "settings.aliases", "Edit Aliases…", "character.cursor.ibeam", .settings, ["cmd+alt+a"]),
            KeyAction("edit_env", "settings.env", "Edit Environment Variables…", "curlybraces", .settings, ["cmd+alt+e"]),
            KeyAction("edit_secrets", "settings.secrets", "Edit Secrets…", "key", .settings, ["cmd+alt+k"]),
            KeyAction("edit_keys", "settings.keys", "Keyboard Shortcuts…", "keyboard", .settings, ["cmd+slash"]),
            KeyAction("open_config", "settings.file", "Open Settings File", "doc.text", .settings),
            KeyAction("reload_config", "settings.reload", "Reload Settings File", "arrow.triangle.2.circlepath", .settings),
            KeyAction("import_ghostty", "settings.ghostty", "Import Settings from Ghostty", "square.and.arrow.down", .settings),
            // Splashdown
            KeyAction("update_splashdown", "app.update", "Update Splashdown", "arrow.down.circle", .app),
            KeyAction("about", "app.about", "About Splashdown", "info.circle", .app, inSearch: false),
            KeyAction("toggle_fullscreen", "window.fullscreen", "Full Screen", "arrow.up.left.and.arrow.down.right.square", .app, ["cmd+ctrl+f"], inSearch: false),
            KeyAction("minimize_window", "window.minimize", "Minimize", "minus.square", .app, ["cmd+m"], inSearch: false),
            KeyAction("zoom_window", "window.zoom", "Zoom Window", "macwindow", .app, inSearch: false),
            KeyAction("hide_app", "app.hide", "Hide Splashdown", "eye.slash", .app, ["cmd+h"], inSearch: false),
            KeyAction("hide_others", "app.hideothers", "Hide Others", "eye.slash", .app, ["cmd+alt+h"], inSearch: false),
            KeyAction("show_all", "app.showall", "Show All", "eye", .app, inSearch: false),
            KeyAction("quit", "app.quit", "Quit Splashdown (sessions keep running)", "power", .app, ["cmd+q"], inSearch: false),
            KeyAction("stop_all_and_quit", "app.stopall", "Stop All Sessions and Quit…", "power", .app, ["cmd+alt+q"], inSearch: false),
        ]
        let sessions = list.firstIndex { $0.name == "new_session" }! + 1
        list.insert(contentsOf: AgentKind.allCases.map { agent in
            KeyAction("new_agent:\(agent.rawValue)", "new.agent.\(agent.rawValue)", "New \(agent.displayName) Session", "sparkles", .sessions,
                      agent == .claude ? ["cmd+alt+c"] : [])
        }, at: sessions)
        let afterSessions = list.firstIndex { $0.name == "close_session" }!
        list.insert(contentsOf: (1...9).map {
            KeyAction("goto_session:\($0)", "session.goto.\($0)", "Go to Session \($0)", "\($0).square", .sessions, ["cmd+\($0)"], inSearch: false)
        }, at: afterSessions)
        list.append(contentsOf: (1...9).map {
            KeyAction("goto_context:\($0)", "context.goto.\($0)", "Go to Context \($0)", "\($0).circle", .contexts, ["ctrl+\($0)"], inSearch: false)
        })
        return list
    }()

    /// The action that starts one of the user's own agents (Settings > Agents). They are not in the
    /// table, which is fixed, but can be bound, are in the New Agent menu and in Search Everything.
    public static func agentAction(_ agent: AgentDefinition) -> KeyAction {
        KeyAction("new_agent:\(agent.id)", "new.agent.\(agent.id)", "New \(agent.name) Session", "sparkles", .sessions)
    }

    /// The id in `new_agent:<id>` when it is not a built-in agent's: one of the user's own, which
    /// may be defined further down the settings file or not at all (the binding then does nothing).
    public static func customAgentID(_ action: String) -> String? {
        guard action.hasPrefix("new_agent:"), byName[action] == nil else { return nil }
        let id = String(action.dropFirst("new_agent:".count))
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }

    /// Action names from before the rename of 2026-11-29 (Action List became Inbox, Token Stats
    /// became Usage). A `keybind` line that uses one still works; Splashdown writes the new name.
    public static let aliases: [String: String] = ["toggle_action_list": "toggle_inbox", "toggle_token_stats": "toggle_usage"]

    /// The name an action has now, for one written with an older name.
    public static func canonical(_ action: String) -> String { aliases[action] ?? action }

    public static let byName: [String: KeyAction] = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    public static let byCommand: [String: KeyAction] = Dictionary(all.map { ($0.command, $0) }, uniquingKeysWith: { first, _ in first })

    /// The menu bar.
    public static let menus: [MenuSpec] = [
        MenuSpec(title: "Splashdown", entries: [
            .action("about"), .action("update_splashdown"), .separator,
            .action("open_settings"), .action("edit_aliases", title: "Aliases…"), .action("edit_env", title: "Environment Variables…"),
            .action("edit_secrets", title: "Secrets…"), .action("open_config"), .action("reload_config"), .action("import_ghostty"), .separator,
            .action("hide_app"), .action("hide_others"), .action("show_all"), .separator,
            .action("quit"), .action("stop_all_and_quit"),
        ]),
        MenuSpec(title: "Session", entries: [
            .action("new_shell"), .action("new_session"), .action("new_agent:claude"),
            .submenu("New Agent", AgentKind.allCases.map { .action("new_agent:\($0.rawValue)", title: $0.displayName) }),
            .action("new_service"), .action("new_port_forward"), .action("new_tool", title: "New Tool…"), .separator,
            .action("split_right"), .action("split_down"), .action("zoom_pane"), .separator,
            .action("next_pane"), .action("previous_pane"), .action("next_session"), .action("previous_session"),
        ] + (1...9).map { .hidden("goto_session:\($0)") } + [
            .separator,
            .action("rename_session", title: "Rename"), .action("edit_session", title: "Edit…"), .action("restart_session", title: "Restart"), .separator,
            .action("close_pane", title: "Hide Pane"), .action("close_session"),
        ]),
        MenuSpec(title: "Context (Workspace)", entries: [
            .action("new_context"), .action("edit_context"), .separator,
            .action("next_context"), .action("previous_context"), .contexts,
        ]),
        MenuSpec(title: "Edit", entries: [
            .action("undo"), .action("redo"), .separator,
            .action("cut"), .action("copy"), .action("paste"), .action("select_all"), .separator,
            .action("find"), .action("find_next"), .action("find_previous"), .separator,
            .action("clear_scrollback"),
        ]),
        MenuSpec(title: "View", entries: [
            .action("search_everything"), .action("toggle_inbox"), .action("toggle_usage"), .action("toggle_skills"), .action("toggle_improve"),
            .action("next_needs_me"), .action("toggle_todos"), .action("toggle_prompt_manager"), .action("toggle_dictation"),
            .action("layout_single", title: "Single"), .action("layout_multi", title: "Multi"),
            .action("toggle_overview", title: "Overview"), .action("toggle_compact_view"), .separator,
            .action("toggle_sidebar"), .action("arrange_by_folder"), .action("arrange_by_type"), .action("arrange_by_recent"), .separator,
            .action("font_bigger"), .action("font_smaller"), .action("font_reset"), .separator,
            .action("toggle_fullscreen", title: "Enter Full Screen"),
        ]),
        MenuSpec(title: "Window", entries: [.action("minimize_window"), .action("zoom_window", title: "Zoom")]),
        MenuSpec(title: "Help", entries: [.action("edit_keys", title: "Keyboard Shortcuts")]),
    ]

    // MARK: Actions with a value of their own

    /// What a `text:`, `esc:` or `csi:` action types, nil for every other action.
    public static func typedText(_ action: String) throws -> String? {
        if action.hasPrefix("text:") { return try unescape(String(action.dropFirst(5))) }
        if action.hasPrefix("esc:") { return "\u{1b}" + (try unescape(String(action.dropFirst(4)))) }
        if action.hasPrefix("csi:") { return "\u{1b}[" + (try unescape(String(action.dropFirst(4)))) }
        return nil
    }

    /// Reads `\n`, `\r`, `\t`, `\e`, `\\`, `\0`, `\xHH` and `\u{HHHH}`.
    public static func unescape(_ text: String) throws -> String {
        var result = String.UnicodeScalarView()
        var scalars = Array(text.unicodeScalars)[...]
        while let scalar = scalars.popFirst() {
            guard scalar == "\\" else {
                result.append(scalar)
                continue
            }
            guard let next = scalars.popFirst() else { throw KeyBindingError("The text ends in a single \\ (write \\\\ for a backslash)") }
            switch next {
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "e": result.append("\u{1b}")
            case "0": result.append("\0")
            case "\\", "\"", "'": result.append(next)
            case "x":
                let digits = String(String.UnicodeScalarView(scalars.prefix(2)))
                guard digits.count == 2, let value = UInt8(digits, radix: 16) else { throw KeyBindingError("\\x needs two hex digits, as in \\x1b") }
                scalars = scalars.dropFirst(2)
                result.append(UnicodeScalar(value))
            case "u":
                guard scalars.first == "{", let close = scalars.firstIndex(of: "}"),
                      let value = UInt32(String(String.UnicodeScalarView(scalars[(scalars.startIndex + 1)..<close])), radix: 16),
                      let made = UnicodeScalar(value) else { throw KeyBindingError("\\u needs a code point in braces, as in \\u{1b}") }
                scalars = scalars[(close + 1)...]
                result.append(made)
            default:
                throw KeyBindingError("“\\\(next)” is not an escape Splashdown knows (\\n \\r \\t \\e \\\\ \\xHH \\u{HHHH})")
            }
        }
        return String(result)
    }

    /// Checks an action as written after the `=` of a `keybind` line.
    public static func validate(_ action: String) throws {
        if byName[action] != nil || action == "ignore" || customAgentID(action) != nil { return }
        if let text = try typedText(action) {
            if text.isEmpty { throw KeyBindingError("“\(action)” types nothing") }
            return
        }
        // Ghostty's names for the same thing are pointed out, since the syntax invites them.
        if let mapped = fromGhostty(action) { throw KeyBindingError("Unknown action “\(action)”; in Splashdown it is called “\(mapped)”") }
        throw KeyBindingError("Unknown action “\(action)” (the names are listed in Settings › Keys)")
    }

    /// A title for any action a binding can have.
    public static func title(of action: String) -> String {
        if let known = byName[action] { return known.title }
        if action == "ignore" { return "Do nothing" }
        if let agent = customAgentID(action) { return "New \(agent) Session" }
        if let text = try? typedText(action) {
            let shown = text.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\r", with: "⏎")
                .replacingOccurrences(of: "\u{1b}", with: "⎋").replacingOccurrences(of: "\t", with: "⇥")
            return "Type “\(shown)”"
        }
        return action
    }

    // MARK: Ghostty

    /// The Splashdown action that does what a Ghostty action does, nil when there is none.
    public static func fromGhostty(_ action: String) -> String? {
        let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.first ?? "", value = parts.count > 1 ? parts[1] : ""
        switch name {
        case "text", "esc", "csi":
            if let text = try? typedText(action), !text.isEmpty { return action }
            return nil
        case "ignore": return "ignore"
        case "new_tab": return "new_shell"
        case "new_split":
            switch value {
            case "right", "auto", "": return "split_right"
            case "down": return "split_down"
            default: return nil
            }
        case "goto_split":
            switch value {
            case "next", "right", "down": return "next_pane"
            case "previous", "left", "up": return "previous_pane"
            default: return nil
            }
        case "toggle_split_zoom": return "zoom_pane"
        case "close_surface": return "close_pane"
        case "close_tab": return "close_session"
        case "next_tab": return "next_session"
        case "previous_tab": return "previous_session"
        case "goto_tab": return Int(value).flatMap { (1...9).contains($0) ? "goto_session:\($0)" : nil }
        case "toggle_fullscreen": return "toggle_fullscreen"
        case "increase_font_size": return "font_bigger"
        case "decrease_font_size": return "font_smaller"
        case "reset_font_size": return "font_reset"
        case "copy_to_clipboard": return "copy"
        case "paste_from_clipboard": return "paste"
        case "select_all": return "select_all"
        case "clear_screen": return "clear_scrollback"
        case "start_search", "search": return "find"
        case "toggle_command_palette": return "search_everything"
        case "open_config": return "open_config"
        case "reload_config": return "reload_config"
        case "undo": return "undo"
        case "redo": return "redo"
        case "quit": return "quit"
        default: return nil
        }
    }

    // MARK: README

    /// The shortcut table of the README, made from the action table.
    public static func readmeTable() -> String {
        var lines = ["| Do this | Default shortcut | Name for `keybind` |", "|---|---|---|"]
        func shown(_ action: KeyAction) -> String { action.defaultTriggers.map { "`\($0.display)`" }.joined(separator: " or ") }
        for group in KeyActionGroup.allCases {
            for action in all where action.group == group && !action.defaults.isEmpty {
                if action.name.hasPrefix("goto_session:") || action.name.hasPrefix("goto_context:") {
                    guard action.name.hasSuffix(":1"), let last = byName[String(action.name.dropLast()) + "9"] else { continue }
                    let title = action.title.dropLast(2) + " 1–9"
                    lines.append("| \(title) | \(shown(action)) – \(shown(last)) | `\(action.name.dropLast())1` … `\(action.name.dropLast())9` |")
                } else {
                    lines.append("| \(action.title) | \(shown(action)) | `\(action.name)` |")
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// One binding in force.
public struct KeyBinding: Equatable, Sendable {
    public var trigger: KeyTrigger
    public var action: String
    /// False when a `keybind` line made it.
    public var isDefault: Bool
}

public struct KeyBindingProblem: Equatable, Sendable {
    /// Which of the `keybind` lines, counted from 0.
    public var index: Int
    public var message: String
}

/// The bindings in force: the defaults, changed by the `keybind` lines of the settings file.
public struct KeyBindingSet: Equatable, Sendable {
    public private(set) var bindings: [KeyBinding]

    public static let defaults: KeyBindingSet = KeyBindingSet(bindings: KeyActions.all.flatMap { action in
        action.defaultTriggers.map { KeyBinding(trigger: $0, action: action.name, isDefault: true) }
    })

    public init(bindings: [KeyBinding] = []) { self.bindings = bindings }

    public func action(for trigger: KeyTrigger) -> String? { bindings.first { $0.trigger == trigger }?.action }

    /// The shortcuts of an action: those from the settings file first, then the defaults still in force.
    public func triggers(for action: String) -> [KeyTrigger] {
        let own = bindings.filter { $0.action == action }
        return (own.filter { !$0.isDefault } + own.filter(\.isDefault)).map(\.trigger)
    }

    /// The shortcut to show for an action, empty when it has none.
    public func shortcut(for action: String) -> String { triggers(for: action).first?.display ?? "" }

    /// True when pressing these chords is the start of a longer sequence.
    public func continues(_ chords: [KeyChord]) -> Bool {
        bindings.contains { $0.trigger.chords.count > chords.count && Array($0.trigger.chords.prefix(chords.count)) == chords }
    }

    /// True when the action's shortcuts are not the ones it comes with.
    public func isChanged(_ action: String) -> Bool {
        Set(triggers(for: action)) != Set(KeyActions.byName[action]?.defaultTriggers ?? [])
    }

    /// Bindings from the settings file to things outside the table: `text:` and its kind, and `ignore`.
    public var custom: [KeyBinding] { bindings.filter { KeyActions.byName[$0.action] == nil } }

    mutating func bind(_ trigger: KeyTrigger, to action: String) {
        unbind(trigger)
        // A sequence and a shorter one that starts it cannot both be pressed; the newer one stays.
        bindings.removeAll { other in
            let a = other.trigger.chords, b = trigger.chords
            return a.count != b.count && Array(a.prefix(min(a.count, b.count))) == Array(b.prefix(min(a.count, b.count)))
        }
        bindings.append(KeyBinding(trigger: trigger, action: action, isDefault: false))
    }

    mutating func unbind(_ trigger: KeyTrigger) { bindings.removeAll { $0.trigger == trigger } }

    /// One `keybind` value split into its trigger and action. `clear` has neither.
    public enum Line: Equatable, Sendable {
        case clear
        case unbind(KeyTrigger)
        case bind(KeyTrigger, String)
    }

    public static func parseLine(_ value: String) throws -> Line {
        let text = value.trimmingCharacters(in: .whitespaces)
        if text == "clear" { return .clear }
        guard let eq = ConfigFile.bindingSplit(text) else {
            throw KeyBindingError("“\(text)” is not a key binding: write keys=action, for example cmd+shift+k=new_shell")
        }
        var keys = String(text[..<eq])
        let action = text[text.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        // Ghostty's prefixes: these two change nothing here, the others ask for what Splashdown cannot do.
        while let colon = keys.firstIndex(of: ":") {
            let prefix = keys[..<colon].trimmingCharacters(in: .whitespaces)
            guard !prefix.isEmpty, prefix.allSatisfy(\.isLetter) else { break }
            guard ["all", "performable"].contains(prefix) else {
                throw KeyBindingError("“\(prefix):” bindings are not supported")
            }
            keys = String(keys[keys.index(after: colon)...])
        }
        let trigger = try KeyTrigger.parse(keys)
        guard !action.isEmpty else { throw KeyBindingError("“\(text)” names no action after the =") }
        if action == "unbind" { return .unbind(trigger) }
        let named = KeyActions.canonical(action)
        try KeyActions.validate(named)
        return .bind(trigger, named)
    }

    /// Applies `keybind` values in order to the defaults. A line that cannot be read is reported and
    /// passed over; the rest still count. `lineNumbers` are where the values stand in the settings
    /// file, for the messages.
    public static func resolve(_ lines: [String], lineNumbers: [Int]? = nil) -> (set: KeyBindingSet, problems: [KeyBindingProblem]) {
        var set = KeyBindingSet.defaults
        var problems: [KeyBindingProblem] = []
        var madeBy: [KeyTrigger: Int] = [:]
        func place(_ index: Int) -> String {
            if let lineNumbers, lineNumbers.indices.contains(index) { return "line \(lineNumbers[index])" }
            return "the \(ordinal(index + 1)) keybind line"
        }
        for (index, value) in lines.enumerated() {
            do {
                switch try parseLine(value) {
                case .clear:
                    set.bindings.removeAll()
                    madeBy.removeAll()
                case .unbind(let trigger):
                    set.unbind(trigger)
                    madeBy[trigger] = nil
                case .bind(let trigger, let action):
                    if let earlier = madeBy[trigger], let was = set.action(for: trigger) {
                        problems.append(KeyBindingProblem(index: index, message: was == action
                            ? "\(trigger.display) is bound to \(action) twice (also by \(place(earlier)))"
                            : "\(trigger.display) is bound twice: this line (\(action)) replaces \(place(earlier)) (\(was))"))
                    }
                    set.bind(trigger, to: action)
                    madeBy[trigger] = index
                }
            } catch {
                problems.append(KeyBindingProblem(index: index, message: (error as? KeyBindingError)?.message ?? "\(error)"))
            }
        }
        return (set, problems)
    }

    static func ordinal(_ n: Int) -> String {
        switch (n % 10, n % 100) {
        case (1, let h) where h != 11: return "\(n)st"
        case (2, let h) where h != 12: return "\(n)nd"
        case (3, let h) where h != 13: return "\(n)rd"
        default: return "\(n)th"
        }
    }
}

// MARK: - The settings file

extension ConfigFile {
    /// The `keybind` lines of a settings file: where they are and what they say.
    static func keybindLines(_ lines: [String]) -> [(index: Int, value: String)] {
        lines.enumerated().compactMap { index, line in
            guard key(of: line) == "keybind" else { return nil }
            return parseLines(line).first.map { (index, $0.value) }
        }
    }

    static func splitLines(_ text: String) -> [String] {
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") || text.isEmpty { lines.removeLast() }
        return lines
    }

    /// The settings file with one action's shortcuts changed: `triggers` are the only ones it has
    /// afterwards, nil gives it back the ones it comes with. A chord taken from another action is
    /// taken. Only `keybind` lines about this action or these chords are touched.
    public static func settingKeys(_ text: String, action: String, to triggers: [KeyTrigger]?) -> String {
        let action = KeyActions.canonical(action)
        let defaults = KeyActions.byName[action]?.defaultTriggers ?? []
        let wanted = triggers ?? defaults
        var lines = splitLines(text)
        // Out go the lines that gave this action a chord, took one of its own away, or use a chord it gets now.
        let stale = keybindLines(lines).filter { entry in
            switch try? KeyBindingSet.parseLine(entry.value) {
            case .bind(let trigger, let bound): return bound == action || wanted.contains(trigger)
            case .unbind(let trigger): return defaults.contains(trigger) || wanted.contains(trigger)
            default: return false
            }
        }
        for entry in stale.reversed() { lines.remove(at: entry.index) }
        let now = KeyBindingSet.resolve(keybindLines(lines).map(\.value)).set
        let has = now.triggers(for: action)
        for trigger in has where !wanted.contains(trigger) { lines.append("keybind = \(trigger.configText)=unbind") }
        for trigger in wanted where !has.contains(trigger) {
            lines.append("keybind = \(trigger.configText)=\(action)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The settings file without the `keybind` lines that bind this chord.
    public static func removingKeybind(_ text: String, trigger: KeyTrigger) -> String {
        var lines = splitLines(text)
        for entry in keybindLines(lines).reversed() {
            if case .bind(let bound, _)? = try? KeyBindingSet.parseLine(entry.value), bound == trigger { lines.remove(at: entry.index) }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The settings file with `keybind` values added at the end; a line already there for the same
    /// chord is replaced.
    public static func addingKeybinds(_ text: String, _ values: [String]) -> String {
        var result = text
        for value in values {
            if case .bind(let trigger, _)? = try? KeyBindingSet.parseLine(value) { result = removingKeybind(result, trigger: trigger) }
            var lines = splitLines(result)
            lines.append("keybind = \(value)")
            result = lines.joined(separator: "\n") + "\n"
        }
        return result
    }

    /// Ghostty `keybind` values turned into Splashdown's; what has no counterpart is listed, not dropped.
    public static func importGhosttyKeybinds(_ values: [String]) -> (keybinds: [String], skipped: [String]) {
        var keybinds: [String] = [], skipped: [String] = []
        for value in values {
            let text = value.trimmingCharacters(in: .whitespaces)
            // Ghostty's `clear` removes Ghostty's defaults; Splashdown's own are another set and stay.
            if text == "clear" {
                skipped.append("keybind = clear (Splashdown keeps its own defaults)")
                continue
            }
            guard let split = bindingSplit(text), split != text.startIndex else {
                skipped.append("keybind = \(text) (not a binding)")
                continue
            }
            let keys = String(text[..<split]), action = String(text[text.index(after: split)...])
            guard let mapped = action == "unbind" ? "unbind" : KeyActions.fromGhostty(action) else {
                skipped.append("keybind = \(text) (no Splashdown action for “\(action)”)")
                continue
            }
            let line = "\(keys)=\(mapped)"
            do {
                _ = try KeyBindingSet.parseLine(line)
                keybinds.append(line)
            } catch {
                skipped.append("keybind = \(text) (\((error as? KeyBindingError)?.message ?? "not understood"))")
            }
        }
        return (keybinds, skipped)
    }

    /// Where the keys of a `keybind` value end.
    public static func bindingSplit(_ text: String) -> String.Index? {
        guard var eq = text.firstIndex(of: "=") else { return nil }
        let after = text.index(after: eq)
        if (eq == text.startIndex || text[text.index(before: eq)] == "+"), after < text.endIndex, text[after] == "=" { eq = after }
        return eq
    }
}
