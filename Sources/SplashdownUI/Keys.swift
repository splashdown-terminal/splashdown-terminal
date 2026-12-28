import AppKit
import SplashdownCore
import Carbon.HIToolbox
import SwiftUI

// Key bindings in the app: reading a key press as a chord, running the action bound to it, the
// menu bar made from the action table, and Settings › Keys. The table itself is in SplashdownCore.

extension KeyChord {
    static let namedKeyCodes: [Int: String] = {
        var map: [Int: String] = [
            kVK_Return: "enter", kVK_ANSI_KeypadEnter: "enter", kVK_Tab: "tab", kVK_Space: "space", kVK_Escape: "escape",
            kVK_Delete: "backspace", kVK_ForwardDelete: "delete", kVK_UpArrow: "up", kVK_DownArrow: "down", kVK_LeftArrow: "left",
            kVK_RightArrow: "right", kVK_Home: "home", kVK_End: "end", kVK_PageUp: "page_up", kVK_PageDown: "page_down",
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                            kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() { map[code] = "f\(index + 1)" }
        return map
    }()

    /// What each key types on a US keyboard, for layouts that type no Latin letters.
    static let usKeys: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f", kVK_ANSI_G: "g",
        kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l", kVK_ANSI_M: "m", kVK_ANSI_N: "n",
        kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r", kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u",
        kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x", kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6",
        kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
    ]

    /// A character a chord can name: one printable character, not a control code or AppKit's
    /// private codes for function keys.
    static func keyCharacter(_ text: String?) -> String? {
        guard let text = text?.lowercased(), text.count == 1, let scalar = text.unicodeScalars.first else { return nil }
        if scalar.value < 0x20 || scalar.value == 0x7f || (0xF700...0xF8FF).contains(scalar.value) { return nil }
        return text
    }

    /// The chords a key press can be written as, the most exact first.
    ///
    /// The rule (it is what makes bindings work on keyboards that are not US ones):
    /// - Return, Tab, Space, Escape, the arrows, the function keys and their like are known by the
    ///   key itself, whatever the layout.
    /// - Any other key is the character it types on the keyboard layout in use, without modifiers:
    ///   on a Swedish keyboard `cmd+ö` is the Ö key and `cmd+plus` the + key right of 0.
    /// - With Shift held the key is still named by its unshifted character (`cmd+shift+1`), and the
    ///   character Shift makes of it is accepted too, without `shift` (`cmd+!`, or `cmd+plus` on a
    ///   US keyboard, where + is Shift and =).
    /// - A layout that types no Latin characters (Greek, Russian…) falls back to what the key
    ///   types on a US keyboard, as macOS does for menu shortcuts.
    static func candidates(for event: NSEvent) -> [KeyChord] {
        var mods: KeyMods = []
        if event.modifierFlags.contains(.command) { mods.insert(.cmd) }
        if event.modifierFlags.contains(.control) { mods.insert(.ctrl) }
        if event.modifierFlags.contains(.option) { mods.insert(.alt) }
        if event.modifierFlags.contains(.shift) { mods.insert(.shift) }
        if let named = namedKeyCodes[Int(event.keyCode)] { return [KeyChord(mods: mods, key: named)] }
        var result: [KeyChord] = []
        let typed = keyCharacter(event.charactersIgnoringModifiers)
        if mods.contains(.shift) {
            let plain = keyCharacter(event.characters(byApplyingModifiers: [])) ?? typed
            if let plain { result.append(KeyChord(mods: mods, key: plain)) }
            if let typed, typed != plain { result.append(KeyChord(mods: mods.subtracting(.shift), key: typed)) }
        } else if let typed {
            result.append(KeyChord(mods: mods, key: typed))
        }
        let latin = (typed?.unicodeScalars.first?.value ?? UInt32.max) <= 0x24F
        if !latin, let us = usKeys[Int(event.keyCode)], !result.contains(where: { $0.key == us }) {
            result.append(KeyChord(mods: mods, key: us))
        }
        return result
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.contains(.cmd) { flags.insert(.command) }
        if mods.contains(.ctrl) { flags.insert(.control) }
        if mods.contains(.alt) { flags.insert(.option) }
        if mods.contains(.shift) { flags.insert(.shift) }
        return flags
    }

    /// The chord as a menu item's key equivalent.
    var keyEquivalent: String {
        func scalar(_ value: Int) -> String { String(UnicodeScalar(value)!) }
        switch key {
        case "enter": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "escape": return "\u{1b}"
        case "backspace": return "\u{8}"
        case "delete": return scalar(NSDeleteFunctionKey)
        case "up": return scalar(NSUpArrowFunctionKey)
        case "down": return scalar(NSDownArrowFunctionKey)
        case "left": return scalar(NSLeftArrowFunctionKey)
        case "right": return scalar(NSRightArrowFunctionKey)
        case "home": return scalar(NSHomeFunctionKey)
        case "end": return scalar(NSEndFunctionKey)
        case "page_up": return scalar(NSPageUpFunctionKey)
        case "page_down": return scalar(NSPageDownFunctionKey)
        default:
            if key.hasPrefix("f"), let number = Int(key.dropFirst()), (1...20).contains(number) { return scalar(NSF1FunctionKey + number - 1) }
            // AppKit's convention for Shift with a letter is an upper-case key equivalent.
            return mods.contains(.shift) && key.first?.isLetter == true ? key.uppercased() : key
        }
    }
}

/// Actions that AppKit carries out itself, through the responder chain: the menu item sends the
/// selector to whatever has the keyboard, so Copy works in a terminal and in a text field alike.
enum ResponderAction {
    static let all: [String: (selector: Selector, tag: Int)] = [
        "undo": (Selector(("undo:")), 0),
        "redo": (Selector(("redo:")), 0),
        "cut": (#selector(NSText.cut(_:)), 0),
        "copy": (#selector(NSText.copy(_:)), 0),
        "paste": (#selector(NSText.paste(_:)), 0),
        "select_all": (#selector(NSText.selectAll(_:)), 0),
        "find": (#selector(NSTextView.performFindPanelAction(_:)), Int(NSFindPanelAction.showFindPanel.rawValue)),
        "find_next": (#selector(NSTextView.performFindPanelAction(_:)), Int(NSFindPanelAction.next.rawValue)),
        "find_previous": (#selector(NSTextView.performFindPanelAction(_:)), Int(NSFindPanelAction.previous.rawValue)),
        "toggle_fullscreen": (#selector(NSWindow.toggleFullScreen(_:)), 0),
        "minimize_window": (#selector(NSWindow.performMiniaturize(_:)), 0),
        "zoom_window": (#selector(NSWindow.performZoom(_:)), 0),
        "hide_app": (#selector(NSApplication.hide(_:)), 0),
        "hide_others": (#selector(NSApplication.hideOtherApplications(_:)), 0),
        "show_all": (#selector(NSApplication.unhideAllApplications(_:)), 0),
        "quit": (#selector(NSApplication.terminate(_:)), 0),
    ]
}

extension AppModel {
    // MARK: Running actions

    /// What each action of the table does, apart from the ones AppKit carries out (`ResponderAction`).
    static let actionHandlers: [String: @MainActor (AppModel) -> Void] = {
        var map: [String: @MainActor (AppModel) -> Void] = [
            "search_everything": { $0.showSearch ? $0.closeSearch() : $0.openSearch() },
            "toggle_inbox": { $0.toggle(.actions) },
            "next_needs_me": { $0.jumpToNextAttention() },
            "toggle_usage": { $0.toggle(.tokens) },
            "toggle_skills": { $0.toggle(.skills) },
            "toggle_improve": { $0.toggle(.improve) },
            "toggle_todos": { $0.toggle(.todos) },
            "toggle_prompt_manager": { $0.togglePrompts() },
            "new_prompt": { $0.openPrompts(); $0.newPrompt() },
            "toggle_dictation": { $0.toggleDictation() },
            "toggle_overview": { $0.showOverview.toggle() },
            "layout_single": { $0.setLayoutMode(.single) },
            "layout_multi": { $0.setLayoutMode(.multi) },
            "toggle_compact_view": { $0.toggleCompactView() },
            "toggle_sidebar": { $0.sidebarVisible.toggle() },
            "arrange_by_type": { $0.setArrange(.type) },
            "arrange_by_folder": { $0.setArrange(.folder) },
            "arrange_by_recent": { $0.setArrange(.recent) },
            "new_shell": { $0.newShell() },
            "new_session": { $0.sheet = .newSession(.service, nil) },
            "new_service": { $0.sheet = .newSession(.service, nil) },
            "new_port_forward": { $0.sheet = .newSession(.portForward, nil) },
            "new_tool": { $0.sheet = .newSession(.tool, nil) },
            "split_right": { $0.newShell(inNewPane: .horizontal) },
            "split_down": { $0.newShell(inNewPane: .vertical) },
            "close_pane": { $0.closePane() },
            "zoom_pane": { $0.zoomed.toggle() },
            "next_pane": { $0.focusPane(offset: 1) },
            "previous_pane": { $0.focusPane(offset: -1) },
            "next_session": { $0.selectSession(offset: 1) },
            "previous_session": { $0.selectSession(offset: -1) },
            "close_session": { m in if let id = m.focusedSessionID { m.requestClose(id) } },
            "restart_session": { m in if let id = m.focusedSessionID { m.restart(id) } },
            "rename_session": { m in m.sidebarVisible = true; m.renamingSessionID = m.focusedSessionID },
            "edit_session": { m in if let id = m.focusedSessionID { m.sheet = .editSession(id) } },
            "move_session_up": { $0.moveFocusedSession(by: -1) },
            "move_session_down": { $0.moveFocusedSession(by: 1) },
            "new_context": { $0.sheet = .context(nil) },
            "edit_context": { $0.sheet = .context($0.activeContext?.id) },
            "delete_context": { m in if let id = m.activeContext?.id { m.sheet = .confirmDeleteContext(id) } },
            "next_context": { $0.switchContext(offset: 1) },
            "previous_context": { $0.switchContext(offset: -1) },
            "clear_scrollback": { m in if let id = m.focusedSessionID { m.controller(for: id).clear() } },
            "font_bigger": { $0.changeFontSize(by: 1) },
            "font_smaller": { $0.changeFontSize(by: -1) },
            "font_reset": { $0.changeFontSize(by: 0) },
            "open_settings": { $0.openSettings(.general) },
            "edit_aliases": { $0.openSettings(.aliases) },
            "edit_env": { $0.openSettings(.environment) },
            "edit_secrets": { $0.openSettings(.secrets) },
            "edit_keys": { $0.openSettings(.shortcuts) },
            "open_config": { $0.openConfigFile() },
            "reload_config": { $0.reloadConfig(always: true) },
            "import_ghostty": { $0.importGhosttyConfig() },
            "update_splashdown": { $0.updateSplashdown() },
            "about": { $0.openSettings(.about) },
            "stop_all_and_quit": { _ in (NSApp.delegate as? AppDelegate)?.quitAndStop(nil) },
        ]
        for agent in AgentKind.allCases { map["new_agent:\(agent.rawValue)"] = { $0.newAgent(agent) } }
        for number in 1...9 {
            map["goto_session:\(number)"] = { $0.selectSession(number: number) }
            // A number no context has does nothing; it is still taken, so that ⌃3 does not reach the
            // terminal as Escape one day and switch context the next.
            map["goto_context:\(number)"] = { m in
                if m.workspace.contexts.indices.contains(number - 1) { m.switchContext(m.workspace.contexts[number - 1].id) }
            }
        }
        return map
    }()

    /// Actions of the table nothing carries out. Empty; a test keeps it so.
    static var actionsWithoutHandler: [String] {
        KeyActions.all.map(\.name).filter { actionHandlers[$0] == nil && ResponderAction.all[$0] == nil }
    }

    /// Carries out an action as named in a `keybind` line. False when there is no such action.
    @discardableResult
    public func perform(_ action: String) -> Bool {
        let action = KeyActions.canonical(action) // a name from before a rename still works
        if action == "ignore" { return true }
        if let handler = AppModel.actionHandlers[action] {
            handler(self)
            return true
        }
        if let native = ResponderAction.all[action] {
            let sender = NSMenuItem()
            sender.tag = native.tag
            if !NSApp.sendAction(native.selector, to: nil, from: sender) {
                // A background copy of the app has no key window for AppKit to start from.
                _ = (mainWindow?.firstResponder ?? mainWindow)?.tryToPerform(native.selector, with: sender)
            }
            return true
        }
        // One of the user's own agents; nothing when it is not defined (any more).
        if let agent = KeyActions.customAgentID(action) {
            if agents.definition(AgentKind(agent)) != nil { newAgent(AgentKind(agent)) }
            return true
        }
        if let text = try? KeyActions.typedText(action) {
            if let id = focusedSessionID { sendText(id, text) }
            return true
        }
        return false
    }

    /// The shortcut of an action as shown in the window: `⇧⌘A`, empty when it has none.
    public func keyLabel(_ action: String) -> String { keys.shortcut(for: action) }

    /// The same for the end of a tooltip: ` (⇧⌘A)`.
    /// Nothing when Settings ▸ Tooltips leaves shortcuts out.
    public func keyTip(_ action: String) -> String {
        guard settings.tooltipShortcuts else { return "" }
        let label = keyLabel(action)
        return label.isEmpty ? "" : " (\(label))"
    }

    /// The shortcut shown for a button of the toolbar. Search also opens with Shift twice.
    func shortcut(of item: SplashdownCore.ToolbarItem) -> String {
        let label = keyLabel(item.action)
        guard item == .search, settings.doubleShiftSearch else { return label }
        return label.isEmpty ? "⇧⇧" : "⇧⇧ or \(label)"
    }

    var searchKeyTip: String {
        guard settings.tooltipShortcuts else { return "" }
        let label = shortcut(of: .search)
        return label.isEmpty ? "" : " (\(label))"
    }

    // MARK: The settings file

    /// Reads the settings file again and applies what changed, key bindings included.
    /// Without `always` only when its text differs from what was last read.
    public func reloadConfig(always: Bool = false) {
        let loaded = ConfigFile.loadChecked(paths: paths)
        guard always || loaded.text != lastConfigText else { return }
        lastConfigText = loaded.text
        if loaded.settings != settings {
            settings = loaded.settings
            applySettingsToTerminals()
        }
        applyKeys(loaded.settings.keybinds, problems: loaded.diagnostics.filter(\.isKeybind), announce: true)
        if always { show(configProblems.isEmpty ? "Settings file read again" : problemSummary, seconds: configProblems.isEmpty ? 2.6 : 8) }
    }

    func applyKeys(_ keybinds: [String], problems: [ConfigDiagnostic], announce: Bool) {
        let resolved = KeyBindingSet.resolve(keybinds).set
        if resolved != keys { keys = resolved }
        pendingChords = []
        guard problems != configProblems else { return }
        configProblems = problems
        if announce, !problems.isEmpty { show(problemSummary, seconds: 8) }
    }

    /// The first problem with the key bindings in the settings file, for the bar at the foot of the window.
    var problemSummary: String {
        guard let first = configProblems.first else { return "" }
        let more = configProblems.count > 1 ? " (and \(configProblems.count - 1) more: Settings › Keys)" : ""
        return "Settings file, line \(first.line): \(first.message)\(more)"
    }

    /// Follows the settings file, so an edit made in any editor applies at once.
    func watchConfig() {
        configWatch?.cancel()
        configWatch = nil
        // The file is replaced, not written in place, by Splashdown and by most editors; until it
        // exists its folder is watched instead.
        let file = paths.configFile.path
        var descriptor = open(file, O_EVTONLY)
        if descriptor < 0 { descriptor = open(paths.home.path, O_EVTONLY) }
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.configWatch?.cancel()
                self.configWatch = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.reloadConfig()
                    self.watchConfig()
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        configWatch = source
    }

    func openConfigFile() {
        try? ConfigFile.rewrite(paths: paths, current: settings) { $0 }
        if !AppDelegate.testMode { NSWorkspace.shared.open(paths.configFile) }
    }

    func rewriteConfig(_ change: (String) -> String) {
        do {
            try ConfigFile.rewrite(paths: paths, current: settings, change)
            reloadConfig()
        } catch {
            show("The settings file could not be changed: \(error.localizedDescription)", seconds: 8)
        }
    }

    /// Gives an action these shortcuts and no others; nil gives it back the ones it comes with.
    /// Written to the settings file as `keybind` lines.
    public func setKeys(_ action: String, to triggers: [KeyTrigger]?) {
        rewriteConfig { ConfigFile.settingKeys($0, action: action, to: triggers) }
    }

    /// Takes a binding made in the settings file out of it.
    public func removeKeybind(_ trigger: KeyTrigger) {
        rewriteConfig { ConfigFile.removingKeybind($0, trigger: trigger) }
    }

    // MARK: Key presses

    /// Runs the action a key press is bound to. Returns true when the press was used up: by a
    /// binding, or as a step of a sequence.
    func handleKey(_ event: NSEvent) -> Bool {
        let candidates = KeyChord.candidates(for: event)
        // While an input method is composing, keys without ⌘ or ⌃ are its to read.
        if let client = mainWindow?.firstResponder as? NSTextInputClient, client.hasMarkedText(),
           event.modifierFlags.intersection([.command, .control]).isEmpty { return false }
        for chord in candidates {
            let sequence = pendingChords + [chord]
            if let action = keys.action(for: KeyTrigger(sequence)) {
                endSequence()
                perform(action)
                return true
            }
            if keys.continues(sequence) {
                pendingChords = sequence
                show(KeyTrigger(sequence).display + " …", seconds: nil)
                return true
            }
        }
        guard !pendingChords.isEmpty else { return false }
        // A sequence that leads nowhere ends there; the key is not passed on.
        endSequence()
        return true
    }

    private func endSequence() {
        guard !pendingChords.isEmpty else { return }
        if toast == KeyTrigger(pendingChords).display + " …" { toast = nil }
        pendingChords = []
    }
}

// MARK: - Menu bar

extension AppDelegate {
    @objc func runAction(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        model.perform(name)
    }

    /// A menu item for an action, with the shortcut it has now.
    func menuItem(_ name: String, title: String? = nil, trigger: KeyTrigger? = nil) -> NSMenuItem {
        let action = KeyActions.byName[name]
        let item = NSMenuItem(title: title ?? action?.title ?? name, action: #selector(runAction(_:)), keyEquivalent: "")
        if let native = ResponderAction.all[name] {
            item.action = native.selector
            item.tag = native.tag
        } else {
            item.target = self
        }
        item.representedObject = name
        // Only a single chord can be a key equivalent; a sequence is shown in Settings › Keys.
        let shown = trigger ?? model.keys.triggers(for: name).first { !$0.isSequence }
        if let shown, !shown.isSequence, let chord = shown.chords.first {
            item.keyEquivalent = chord.keyEquivalent
            item.keyEquivalentModifierMask = chord.modifierFlags
        }
        return item
    }

    /// Items that are not shown, for the action's shortcuts the menu does not list. Key presses in
    /// the main window are handled before the menu sees them; these make the same shortcuts work
    /// while another window (Settings) has the keyboard.
    func hiddenItems(_ name: String, skippingFirst: Bool) -> [NSMenuItem] {
        let triggers = model.keys.triggers(for: name).filter { !$0.isSequence }
        return triggers.dropFirst(skippingFirst ? 1 : 0).map { trigger in
            let item = menuItem(name, trigger: trigger)
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            return item
        }
    }

    func fill(_ menu: NSMenu, _ entries: [MenuEntry]) {
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .action(let name, let title):
                menu.addItem(menuItem(name, title: title))
                // The same action twice in the menus (New Claude Code Session) lists its extra shortcuts once.
                if !listedInMenu.contains(name) { hiddenItems(name, skippingFirst: true).forEach(menu.addItem) }
                listedInMenu.insert(name)
            case .hidden(let name):
                hiddenItems(name, skippingFirst: false).forEach(menu.addItem)
            case .submenu(let title, let entries):
                let sub = NSMenu()
                fill(sub, entries)
                menu.addItem(submenu(sub, title))
                if title == "New Agent" {
                    // The user's own agents follow the built-in ones; `menuNeedsUpdate` keeps them current.
                    agentMenuFixedItems = sub.numberOfItems
                    agentMenu = sub
                    sub.delegate = self
                    listAgents(in: sub)
                }
            case .contexts:
                // The contexts themselves, filled in by `menuNeedsUpdate` each time the menu is used.
                contextMenuFixedItems = menu.numberOfItems
                contextMenu = menu
                menu.delegate = self
                listContexts(in: menu)
            }
        }
    }

    /// Builds the menu bar from the action table and the bindings in force. Called again whenever
    /// the bindings change.
    func buildMenu() {
        let main = NSMenu()
        listedInMenu = []
        for spec in KeyActions.menus {
            let menu = NSMenu(title: spec.title)
            fill(menu, spec.entries)
            main.addItem(submenu(menu, spec.title))
            if spec.title == "Window" { NSApp.windowsMenu = menu }
            if spec.title == "Help" { NSApp.helpMenu = menu }
        }
        NSApp.mainMenu = main
    }

    /// Lists the user's own agents (Settings > Agents) after the built-in ones in Session ▸ New Agent,
    /// each with the shortcut bound to its `new_agent:<id>`, if any.
    func listAgents(in menu: NSMenu) {
        while menu.numberOfItems > agentMenuFixedItems { menu.removeItem(at: menu.numberOfItems - 1) }
        for agent in model.agents.custom { menu.addItem(menuItem("new_agent:\(agent.id)", title: agent.name)) }
    }

    /// Lists the contexts that exist at the end of the Context menu: each with the shortcut of
    /// "Go to Context N" (⌃1 to ⌃9 unless changed), the one being shown with a check mark.
    func listContexts(in menu: NSMenu) {
        while menu.numberOfItems > contextMenuFixedItems { menu.removeItem(at: menu.numberOfItems - 1) }
        let contexts = model.workspace.contexts
        if !contexts.isEmpty { menu.addItem(.separator()) }
        for (index, context) in contexts.enumerated() {
            let entry = NSMenuItem(title: context.name, action: #selector(selectContext(_:)), keyEquivalent: "")
            if index < 9, let chord = model.keys.triggers(for: "goto_context:\(index + 1)").first(where: { !$0.isSequence })?.chords.first {
                entry.keyEquivalent = chord.keyEquivalent
                entry.keyEquivalentModifierMask = chord.modifierFlags
            }
            entry.representedObject = context.id
            entry.state = context.id == model.workspace.activeContextID ? .on : .off
            entry.target = self
            menu.addItem(entry)
        }
        // A number no context has still takes its shortcut (see `actionHandlers`).
        for number in stride(from: contexts.count + 1, through: 9, by: 1) {
            hiddenItems("goto_context:\(number)", skippingFirst: false).forEach(menu.addItem)
        }
    }

    /// The menu bar as it is: each item's title with the shortcut it shows. For tests.
    func menuShortcuts() -> [String: String] {
        var result: [String: String] = [:]
        func walk(_ menu: NSMenu) {
            if menu === contextMenu || menu === agentMenu { menuNeedsUpdate(menu) }
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let sub = item.submenu { walk(sub); continue }
                guard !item.keyEquivalent.isEmpty else { continue }
                let flags = item.keyEquivalentModifierMask
                var mods: KeyMods = []
                if flags.contains(.command) { mods.insert(.cmd) }
                if flags.contains(.control) { mods.insert(.ctrl) }
                if flags.contains(.option) { mods.insert(.alt) }
                if flags.contains(.shift) { mods.insert(.shift) }
                let named = KeyChord.namedKeys.first { KeyChord(mods: [], key: $0).keyEquivalent == item.keyEquivalent }
                result[item.title] = KeyChord(mods: mods, key: named ?? item.keyEquivalent.lowercased()).display
            }
        }
        if let main = NSApp.mainMenu { walk(main) }
        return result
    }

    /// While Settings › Keys is recording a shortcut, the next key press in the Settings window is
    /// that shortcut. Returns true when the press was taken.
    func recordKey(_ event: NSEvent) -> Bool {
        guard let record = model.keyRecorder, event.window === settingsWindow, let chord = KeyChord.candidates(for: event).first else { return false }
        record(chord)
        return true
    }
}

// MARK: - Settings › Keys

struct KeysSettings: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var recording: String?
    @State private var hint = ""
    @State private var conflict: Conflict?

    struct Conflict: Equatable {
        var action: String
        var trigger: KeyTrigger
        var holder: String
    }

    static let fixed: [(String, String)] = [
        ("Search everything, also (General › Shift twice)", "⇧⇧"),
        ("Show or hide Splashdown from anywhere (General)", "⌃⌥Space"),
        ("New line in an agent prompt", "⇧↩"),
        ("Select with the mouse inside a full-screen app", "⇧ drag"),
        ("Open a link", "⌘ click"),
    ]

    func matches(_ action: KeyAction) -> Bool {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return true }
        let shortcuts = model.keys.triggers(for: action.name).flatMap { [$0.display, $0.configText] }.joined(separator: " ")
        let text = "\(action.title) \(action.name) \(action.name.replacingOccurrences(of: "_", with: " ")) \(shortcuts) \(action.keywords)".lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    var body: some View {
        SettingsPage(title: "Keys", subtitle: "Every shortcut can be changed. Record a new one here, or write keybind lines in the settings file, as in Ghostty: keybind = cmd+shift+k=new_shell. The menus, tooltips and Search Everything show what is in force.") {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                    TextField("Search actions and shortcuts", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 13))
                        .autoID("keys.search")
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Tok.bg2).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke))
                Button("Open Settings File") { model.openConfigFile() }
                    .buttonStyle(QuietButtonStyle()).autoID("keys.openFile")
            }
            if !model.configProblems.isEmpty {
                SettingGroup(title: "Problems in the settings file") {
                    ForEach(Array(model.configProblems.enumerated()), id: \.offset) { _, problem in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Tok.warn)
                            Text("Line \(problem.line): \(problem.message)").font(.system(size: 12.5)).foregroundStyle(Tok.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            if !model.lastGhosttySkipped.isEmpty {
                SettingGroup(title: "Not imported from Ghostty") {
                    ForEach(Array(model.lastGhosttySkipped.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tok.text2)
                            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
                    }
                }
            }
            ForEach(KeyActionGroup.allCases, id: \.self) { group in
                // The user's own agents can be given a shortcut like the built-in ones.
                let own = group == .sessions ? model.agents.custom.map(KeyActions.agentAction) : []
                let actions = (KeyActions.all + own).filter { $0.group == group && matches($0) }
                if !actions.isEmpty {
                    SettingGroup(title: group.title) {
                        ForEach(Array(actions.enumerated()), id: \.element.name) { index, action in
                            if index > 0 { Divider().overlay(Tok.stroke) }
                            row(action)
                        }
                    }
                }
            }
            let custom = model.keys.custom.filter { binding in
                // A binding to one of the user's agents is shown on that agent's row above.
                if let agent = KeyActions.customAgentID(binding.action), model.agents.definition(AgentKind(agent)) != nil { return false }
                return true
            }.filter { binding in
                query.isEmpty || "\(binding.action) \(binding.trigger.display) \(binding.trigger.configText)".lowercased().contains(query.lowercased())
            }
            if !custom.isEmpty {
                SettingGroup(title: "Your own (from the settings file)") {
                    ForEach(Array(custom.enumerated()), id: \.offset) { index, binding in
                        if index > 0 { Divider().overlay(Tok.stroke) }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(KeyActions.title(of: binding.action)).font(.system(size: 13)).foregroundStyle(Tok.text).lineLimit(1)
                                Text(binding.action).font(.system(size: 11, design: .monospaced)).foregroundStyle(Tok.text3).lineLimit(1)
                            }
                            Spacer()
                            keycap(binding.trigger.display)
                            Button("Remove") { model.removeKeybind(binding.trigger) }
                                .buttonStyle(QuietButtonStyle()).autoID("keys.removeCustom.\(binding.trigger.configText)")
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            if query.isEmpty {
                SettingGroup(title: "Not changeable here") {
                    ForEach(Array(KeysSettings.fixed.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider().overlay(Tok.stroke) }
                        HStack {
                            Text(item.0).font(.system(size: 13)).foregroundStyle(Tok.text)
                            Spacer()
                            Text(item.1).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tok.text2)
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
        }
        .onDisappear { stopRecording() }
    }

    func keycap(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Tok.bg3).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    @ViewBuilder func row(_ action: KeyAction) -> some View {
        let triggers = model.keys.triggers(for: action.name)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: action.symbol).font(.system(size: 12)).foregroundStyle(Tok.text2).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title).font(.system(size: 13)).foregroundStyle(Tok.text).lineLimit(1)
                    Text(action.name).font(.system(size: 11, design: .monospaced)).foregroundStyle(Tok.text3)
                }
                Spacer(minLength: 8)
                if recording == action.name {
                    Text(hint.isEmpty ? "Press the keys… Esc cancels" : hint).font(.system(size: 12)).foregroundStyle(Tok.accent)
                    Button("Cancel") { stopRecording() }.buttonStyle(QuietButtonStyle()).autoID("keys.cancel.\(action.name)")
                } else {
                    ForEach(triggers, id: \.self) { keycap($0.display) }
                    if model.keys.isChanged(action.name) {
                        Button("Reset") { model.setKeys(action.name, to: nil) }
                            .buttonStyle(QuietButtonStyle()).tip("Back to \(action.defaultTriggers.map(\.display).joined(separator: ", ").ifEmpty("no shortcut"))")
                            .autoID("keys.reset.\(action.name)")
                    }
                    if !triggers.isEmpty {
                        Button("Remove") { model.setKeys(action.name, to: []) }
                            .buttonStyle(QuietButtonStyle()).tip("Leave this action without a shortcut; the keys then go to the terminal")
                            .autoID("keys.remove.\(action.name)")
                    }
                    Button("Record") { startRecording(action.name) }
                        .buttonStyle(QuietButtonStyle()).autoID("keys.record.\(action.name)")
                }
            }
            if let conflict, conflict.action == action.name {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Tok.warn)
                    Text("\(conflict.trigger.display) is the shortcut for “\(KeyActions.title(of: conflict.holder))”.")
                        .font(.system(size: 12)).foregroundStyle(Tok.text)
                    Spacer()
                    Button("Cancel") { self.conflict = nil }.buttonStyle(QuietButtonStyle()).autoID("keys.conflict.cancel")
                    Button("Use It Here") {
                        self.conflict = nil
                        model.setKeys(conflict.action, to: [conflict.trigger])
                    }
                    .buttonStyle(PrimaryButtonStyle()).autoID("keys.conflict.replace")
                }
            }
        }
        .padding(.vertical, 4)
    }

    func startRecording(_ name: String) {
        conflict = nil
        hint = ""
        recording = name
        // The field being typed in would otherwise still hold the keyboard.
        NSApp.keyWindow?.makeFirstResponder(nil)
        model.keyRecorder = { chord in
            if chord.key == "escape", chord.mods.isEmpty {
                stopRecording()
                return
            }
            // A plain letter as a shortcut would make that letter impossible to type.
            guard !chord.mods.intersection([.cmd, .ctrl, .alt]).isEmpty || (chord.key.hasPrefix("f") && chord.key.count > 1) else {
                hint = "Hold ⌘, ⌃ or ⌥ with the key"
                return
            }
            let trigger = KeyTrigger(chord)
            stopRecording()
            if let holder = model.keys.action(for: trigger), holder != name {
                conflict = Conflict(action: name, trigger: trigger, holder: holder)
            } else {
                model.setKeys(name, to: [trigger])
            }
        }
    }

    func stopRecording() {
        recording = nil
        hint = ""
        model.keyRecorder = nil
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
