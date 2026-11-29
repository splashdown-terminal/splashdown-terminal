@testable import SplashdownCore
import Foundation
import Testing

@Suite struct KeyChordTests {
    @Test func readsModifiersNamedKeysAndCharacters() throws {
        #expect(try KeyChord.parse("cmd+shift+k") == KeyChord(mods: [.cmd, .shift], key: "k"))
        #expect(try KeyChord.parse("super+K") == KeyChord(mods: .cmd, key: "k"))
        #expect(try KeyChord.parse(" Ctrl + Alt + Enter ") == KeyChord(mods: [.ctrl, .alt], key: "enter"))
        #expect(try KeyChord.parse("opt+return") == KeyChord(mods: .alt, key: "enter"))
        #expect(try KeyChord.parse("control+option+command+shift+f12") == KeyChord(mods: [.cmd, .ctrl, .alt, .shift], key: "f12"))
        for (text, key) in [("up", "up"), ("arrow_down", "down"), ("left", "left"), ("right", "right"), ("tab", "tab"), ("space", "space"),
                            ("escape", "escape"), ("esc", "escape"), ("backspace", "backspace"), ("delete", "delete"), ("page_up", "page_up"),
                            ("home", "home"), ("end", "end"), ("f1", "f1"), ("1", "1"), ("digit_7", "7"), ("key_a", "a"), ("comma", ","),
                            ("period", "."), ("slash", "/"), ("minus", "-"), ("plus", "+"), ("equal", "="), ("semicolon", ";"),
                            ("bracket_left", "["), ("backquote", "`"), (",", ","), ("ö", "ö"), ("Ö", "ö"), ("-", "-")] {
            #expect(try KeyChord.parse("cmd+" + text) == KeyChord(mods: .cmd, key: key), "\(text)")
        }
        // The plus sign itself.
        #expect(try KeyChord.parse("cmd++") == KeyChord(mods: .cmd, key: "+"))
        #expect(try KeyChord.parse("+") == KeyChord(mods: [], key: "+"))
        #expect(try KeyChord.parse("f5") == KeyChord(mods: [], key: "f5"))
    }

    @Test func saysWhatIsWrongWithAChord() {
        func errorText(_ text: String) -> String {
            do { _ = try KeyChord.parse(text); return "" } catch { return (error as? KeyBindingError)?.message ?? "" }
        }
        #expect(errorText("cmd+shft+k").contains("“shft” is not one of cmd, ctrl, alt and shift"))
        #expect(errorText("cmd+banana").contains("no key called “banana”"))
        #expect(errorText("cmd+").contains("names no key"))
        #expect(errorText("").contains("No key given"))
        #expect(errorText("  ").contains("No key given"))
    }

    @Test func writesChordsForTheFileAndForTheEye() throws {
        let cases: [(String, String, String)] = [
            ("cmd+shift+k", "cmd+shift+k", "⇧⌘K"), ("alt+cmd+c", "cmd+alt+c", "⌥⌘C"), ("ctrl+cmd+s", "cmd+ctrl+s", "⌃⌘S"),
            ("ctrl+shift+tab", "ctrl+shift+tab", "⌃⇧⇥"), ("cmd+shift+return", "cmd+shift+enter", "⇧⌘↩"), ("cmd+,", "cmd+comma", "⌘,"),
            ("cmd++", "cmd+plus", "⌘+"), ("cmd+-", "cmd+minus", "⌘−"), ("cmd+=", "cmd+equal", "⌘="), ("cmd+alt+right", "cmd+alt+right", "⌥⌘→"),
            ("ctrl+1", "ctrl+1", "⌃1"), ("f5", "f5", "F5"), ("ctrl+alt+space", "ctrl+alt+space", "⌃⌥Space"), ("cmd+ö", "cmd+ö", "⌘Ö"),
        ]
        for (text, config, display) in cases {
            let chord = try KeyChord.parse(text)
            #expect(chord.configText == config)
            #expect(chord.display == display)
            #expect(try KeyChord.parse(chord.configText) == chord)
        }
    }

    @Test func readsSequences() throws {
        let trigger = try KeyTrigger.parse("ctrl+a>c")
        #expect(trigger.chords == [KeyChord(mods: .ctrl, key: "a"), KeyChord(mods: [], key: "c")])
        #expect(trigger.isSequence)
        #expect(trigger.configText == "ctrl+a>c")
        #expect(trigger.display == "⌃A C")
        #expect(throws: KeyBindingError.self) { try KeyTrigger.parse("ctrl+a>") }
        #expect(throws: KeyBindingError.self) { try KeyTrigger.parse(">c") }
        #expect(try KeyTrigger.parse("cmd+t").isSequence == false)
    }
}

@Suite struct KeyActionTableTests {
    @Test func namesAndCommandIDsAreUnique() {
        #expect(Set(KeyActions.all.map(\.name)).count == KeyActions.all.count)
        #expect(Set(KeyActions.all.map(\.command)).count == KeyActions.all.count)
        for action in KeyActions.all {
            #expect(!action.title.isEmpty && !action.symbol.isEmpty)
            #expect(action.name.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "_" || $0 == ":" }, "\(action.name)")
            #expect(KeyActions.byName[action.name] == action)
            #expect(KeyActions.byCommand[action.command] == action)
        }
    }

    @Test func everyDefaultCanBeReadAndNoneIsUsedTwice() throws {
        var seen: [KeyTrigger: String] = [:]
        for action in KeyActions.all {
            #expect(action.defaultTriggers.count == action.defaults.count, "\(action.name) has a default that cannot be read")
            for text in action.defaults {
                let trigger = try KeyTrigger.parse(text)
                #expect(trigger.configText == text, "\(action.name): \(text) is not written the way Splashdown writes it")
                #expect(seen[trigger] == nil, "\(text) is the default of both \(seen[trigger] ?? "") and \(action.name)")
                seen[trigger] = action.name
            }
        }
        #expect(KeyBindingSet.defaults.bindings.count == seen.count)
        #expect(KeyBindingSet.defaults.bindings.allSatisfy { $0.isDefault })
    }

    @Test func everyMenuItemIsAnActionOfTheTable() {
        #expect(KeyActions.menus.map(\.title) == ["Splashdown", "Session", "Context (Workspace)", "Edit", "View", "Window", "Help"])
        var listed: Set<String> = []
        for menu in KeyActions.menus {
            for name in menu.entries.flatMap(\.actionNames) {
                #expect(KeyActions.byName[name] != nil, "\(menu.title) lists “\(name)”, which is not in the table")
                listed.insert(name)
            }
        }
        // An action with a default shortcut is in a menu, where the shortcut can be looked up.
        for action in KeyActions.all where !action.defaults.isEmpty {
            #expect(listed.contains(action.name) || action.name.hasPrefix("goto_context:"), "\(action.name) has a shortcut but no menu item")
        }
        #expect(KeyActions.menus.first { $0.title == "Context (Workspace)" }?.entries.last == .contexts)
    }

    /// The shortcuts Splashdown had before they could be changed are the defaults.
    @Test func theDefaultsAreTheShortcutsSplashdownAlwaysHad() {
        let keys = KeyBindingSet.defaults
        let expected: [String: String] = [
            "new_shell": "⌘T", "new_session": "⌘N", "new_agent:claude": "⌥⌘C", "split_right": "⌘D", "split_down": "⇧⌘D", "zoom_pane": "⇧⌘↩",
            "next_pane": "⌥⌘→", "previous_pane": "⌥⌘←", "next_session": "⌥⌘↓", "previous_session": "⌥⌘↑", "goto_session:1": "⌘1",
            "goto_session:9": "⌘9", "restart_session": "⇧⌘R", "close_pane": "⌘W", "close_session": "⇧⌘W", "new_context": "⇧⌘N",
            "next_context": "⌃⇥", "previous_context": "⌃⇧⇥", "goto_context:1": "⌃1", "goto_context:9": "⌃9", "clear_scrollback": "⌘K",
            "search_everything": "⌘P", "toggle_inbox": "⇧⌘A", "toggle_usage": "⇧⌘K", "toggle_skills": "⇧⌘L", "toggle_improve": "⇧⌘I",
            "next_needs_me": "⇧⌘U", "toggle_todos": "⇧⌘T", "toggle_prompt_manager": "⇧⌘P", "toggle_dictation": "⇧⌘M",
            "toggle_overview": "⇧⌘O", "toggle_compact_view": "⇧⌘B", "toggle_sidebar": "⌃⌘S", "font_bigger": "⌘+", "font_smaller": "⌘−", "font_reset": "⌘0",
            "open_settings": "⌘,", "edit_aliases": "⌥⌘A", "edit_env": "⌥⌘E", "edit_secrets": "⌥⌘K", "edit_keys": "⌘/",
            "copy": "⌘C", "paste": "⌘V", "cut": "⌘X", "select_all": "⌘A", "undo": "⌘Z", "redo": "⇧⌘Z", "find": "⌘F", "find_next": "⌘G",
            "find_previous": "⇧⌘G", "toggle_fullscreen": "⌃⌘F", "minimize_window": "⌘M", "hide_app": "⌘H", "hide_others": "⌥⌘H",
            "quit": "⌘Q", "stop_all_and_quit": "⌥⌘Q",
        ]
        for (action, shortcut) in expected { #expect(keys.shortcut(for: action) == shortcut, "\(action)") }
        #expect(keys.triggers(for: "font_bigger").map(\.display) == ["⌘+", "⌘="])
        #expect(keys.shortcut(for: "new_agent:codex").isEmpty)
        #expect(keys.shortcut(for: "no_such_action").isEmpty)
        // Every action with a default is covered above or is one of a numbered family.
        for action in KeyActions.all where !action.defaults.isEmpty {
            #expect(expected[action.name] != nil || action.name.hasPrefix("goto_"), "\(action.name)")
        }
    }

    @Test func textActionsAreUnescaped() throws {
        #expect(try KeyActions.typedText("text:git status\\n") == "git status\n")
        #expect(try KeyActions.typedText("text:\\e[A\\x1b\\x41\\t\\r\\\\\\u{e5}\\0") == "\u{1b}[A\u{1b}A\t\r\\å\0")
        #expect(try KeyActions.typedText("esc:b") == "\u{1b}b")
        #expect(try KeyActions.typedText("csi:17~") == "\u{1b}[17~")
        #expect(try KeyActions.typedText("new_shell") == nil)
        #expect(throws: KeyBindingError.self) { try KeyActions.typedText("text:oops\\") }
        #expect(throws: KeyBindingError.self) { try KeyActions.typedText("text:\\q") }
        #expect(throws: KeyBindingError.self) { try KeyActions.typedText("text:\\x1") }
        #expect(throws: KeyBindingError.self) { try KeyActions.typedText("text:\\xzz") }
        #expect(throws: KeyBindingError.self) { try KeyActions.typedText("text:\\u1b") }
        #expect(throws: KeyBindingError.self) { try KeyActions.validate("text:") }
        #expect(KeyActions.title(of: "text:git status\\n") == "Type “git status⏎”")
        #expect(KeyActions.title(of: "new_shell") == "New Shell")
        #expect(KeyActions.title(of: "ignore") == "Do nothing")
        #expect(KeyActions.title(of: "whatever") == "whatever")
    }
}

@Suite struct KeyBindingSetTests {
    func display(_ set: KeyBindingSet, _ action: String) -> [String] { set.triggers(for: action).map(\.display) }

    @Test func aBindingAddsAShortcutAndTakesTheChordFromItsOldAction() throws {
        let (set, problems) = KeyBindingSet.resolve(["cmd+shift+j=toggle_usage", "cmd+t=split_right"])
        #expect(problems.isEmpty)
        // The new chord comes first (it is the one shown); the default still works.
        #expect(display(set, "toggle_usage") == ["⇧⌘J", "⇧⌘K"])
        // ⌘T now splits; New Shell has lost it.
        #expect(display(set, "split_right") == ["⌘T", "⌘D"])
        #expect(display(set, "new_shell").isEmpty)
        #expect(set.action(for: try KeyTrigger.parse("cmd+t")) == "split_right")
        #expect(set.isChanged("new_shell") && set.isChanged("split_right") && !set.isChanged("new_session"))
    }

    @Test func unbindRemovesADefaultAndClearRemovesThemAll() throws {
        let (unbound, problems) = KeyBindingSet.resolve(["cmd+shift+a=unbind", "ctrl+9=unbind", "cmd+f9=unbind"])
        #expect(problems.isEmpty) // unbinding what is not bound is not an error
        #expect(unbound.shortcut(for: "toggle_inbox").isEmpty)
        #expect(unbound.action(for: try KeyTrigger.parse("ctrl+9")) == nil)
        #expect(unbound.bindings.count == KeyBindingSet.defaults.bindings.count - 2)

        let (cleared, none) = KeyBindingSet.resolve(["cmd+shift+x=new_shell", "clear", "cmd+t=new_shell", "ctrl+shift+g=text:git status\\n"])
        #expect(none.isEmpty)
        #expect(cleared.bindings.map(\.trigger.configText) == ["cmd+t", "ctrl+shift+g"])
        #expect(cleared.bindings.allSatisfy { !$0.isDefault })
        #expect(cleared.custom.map(\.action) == ["text:git status\\n"])
        #expect(KeyBindingSet.resolve(["clear"]).set.bindings.isEmpty)
        #expect(KeyBindingSet.resolve([]).set == KeyBindingSet.defaults)
    }

    @Test func whatCannotBeReadIsReportedAndTheRestStillCounts() {
        let lines = ["cmd+shift+j=toggle_usage", "cmd+shift+y=no_such_thing", "cmd+shft+y=new_shell", "nonsense",
                     "cmd+shift+j=toggle_skills", "cmd+shift+i=new_tab", "cmd+shift+e=", "global:cmd+shift+o=new_shell",
                     "cmd+shift+j=toggle_skills", "alt+5=toggle_overview", "performable:cmd+shift+c=copy", "cmd+shift+q=text:\\q"]
        let (set, problems) = KeyBindingSet.resolve(lines)
        #expect(problems.map(\.index) == [1, 2, 3, 4, 5, 6, 7, 8, 11])
        #expect(problems[0].message.contains("Unknown action “no_such_thing”"))
        #expect(problems[1].message.contains("“shft” is not one of"))
        #expect(problems[2].message.contains("write keys=action"))
        #expect(problems[3].message == "⇧⌘J is bound twice: this line (toggle_skills) replaces the 1st keybind line (toggle_usage)")
        #expect(problems[4].message == "Unknown action “new_tab”; in Splashdown it is called “new_shell”")
        #expect(problems[5].message.contains("names no action"))
        #expect(problems[6].message == "“global:” bindings are not supported")
        #expect(problems[7].message == "⇧⌘J is bound to toggle_skills twice (also by the 5th keybind line)")
        #expect(problems[8].message.contains("not an escape"))
        // The later of two lines for one chord wins, and the lines after a bad one are read.
        #expect(set.shortcut(for: "toggle_skills") == "⇧⌘J")
        #expect(set.shortcut(for: "toggle_overview") == "⌥5")
        #expect(set.triggers(for: "copy").first?.display == "⇧⌘C")
        #expect(set.shortcut(for: "toggle_usage") == "⇧⌘K")
        #expect(KeyBindingSet.ordinal(2) == "2nd" && KeyBindingSet.ordinal(3) == "3rd" && KeyBindingSet.ordinal(11) == "11th"
            && KeyBindingSet.ordinal(12) == "12th" && KeyBindingSet.ordinal(13) == "13th" && KeyBindingSet.ordinal(21) == "21st")
    }

    @Test func theEqualSignCanBeAKey() throws {
        #expect(try KeyBindingSet.parseLine("cmd+==font_bigger") == .bind(KeyTrigger(KeyChord(mods: .cmd, key: "=")), "font_bigger"))
        #expect(try KeyBindingSet.parseLine("==font_reset") == .bind(KeyTrigger(KeyChord(mods: [], key: "=")), "font_reset"))
        #expect(try KeyBindingSet.parseLine("cmd+equal=unbind") == .unbind(KeyTrigger(KeyChord(mods: .cmd, key: "="))))
        #expect(try KeyBindingSet.parseLine(" clear ") == .clear)
        // Text keeps its own equal signs.
        #expect(try KeyBindingSet.parseLine("ctrl+g=text:a=b") == .bind(KeyTrigger(KeyChord(mods: .ctrl, key: "g")), "text:a=b"))
        #expect(try KeyBindingSet.parseLine("cmd+k = ignore") == .bind(KeyTrigger(KeyChord(mods: .cmd, key: "k")), "ignore"))
    }

    @Test func sequencesAndTheirStartCannotBothBeBound() throws {
        let (set, problems) = KeyBindingSet.resolve(["ctrl+a>c=new_shell", "ctrl+a>n=next_session"])
        #expect(problems.isEmpty)
        let a = KeyChord(mods: .ctrl, key: "a")
        #expect(set.continues([a]))
        #expect(!set.continues([a, KeyChord(mods: [], key: "c")]))
        #expect(!set.continues([KeyChord(mods: .ctrl, key: "b")]))
        #expect(set.action(for: try KeyTrigger.parse("ctrl+a>c")) == "new_shell")
        #expect(set.action(for: KeyTrigger(a)) == nil)
        // Binding the first chord on its own afterwards replaces the sequences that start with it, and the other way round.
        let single = KeyBindingSet.resolve(["ctrl+a>c=new_shell", "ctrl+a=new_session"]).set
        #expect(single.action(for: KeyTrigger(a)) == "new_session")
        #expect(!single.continues([a]))
        let back = KeyBindingSet.resolve(["cmd+t>c=new_shell"]).set
        let t = try KeyTrigger.parse("cmd+t")
        #expect(back.action(for: t) == nil)
        #expect(back.continues([KeyChord(mods: .cmd, key: "t")]))
    }
}

@Suite struct KeybindConfigTests {
    @Test func theSettingsFileGivesBindingsAndNamesTheLinesItCannotUse() {
        let text = """
        # mine
        font-size = 15
        keybind = cmd+shift+j=toggle_usage
        keybind = cmd+shift+y=frobnicate
        keybind = "ctrl+shift+g=text:git status\\n"
        theme = Nord
        keybind = cmd+shift+j=toggle_skills
        """
        let (settings, diags) = ConfigFile.parse(text)
        #expect(settings.fontSize == 15 && settings.theme == "Nord")
        #expect(settings.keybinds == ["cmd+shift+j=toggle_usage", "cmd+shift+y=frobnicate", "ctrl+shift+g=text:git status\\n", "cmd+shift+j=toggle_skills"])
        #expect(diags.map(\.line) == [4, 7])
        #expect(diags.allSatisfy { $0.isKeybind })
        #expect(diags[0].message.contains("frobnicate"))
        #expect(diags[1].message == "⇧⌘J is bound twice: this line (toggle_skills) replaces line 3 (toggle_usage)")
        let set = KeyBindingSet.resolve(settings.keybinds).set
        #expect(set.action(for: KeyTrigger(KeyChord(mods: [.ctrl, .shift], key: "g"))) == "text:git status\\n")
        // Another setting that is wrong is reported as before, and is not a key problem.
        #expect(ConfigFile.parse("font-size = 900").diagnostics.map(\.isKeybind) == [false])
    }

    @Test func savingOtherSettingsLeavesTheKeybindLinesAlone() {
        let text = "font-size = 13\nkeybind = cmd+shift+j=toggle_usage\n# note\nkeybind = clear\n"
        var settings = ConfigFile.parse(text).settings
        settings.fontSize = 17
        #expect(ConfigFile.patch(text, with: settings) == "font-size = 17\nkeybind = cmd+shift+j=toggle_usage\n# note\nkeybind = clear\n")
    }

    func keybinds(_ text: String) -> [String] { ConfigFile.parse(text).settings.keybinds }
    func shortcuts(_ text: String, _ action: String) -> [String] {
        KeyBindingSet.resolve(keybinds(text)).set.triggers(for: action).map(\.configText)
    }

    @Test func changingAShortcutWritesOnlyWhatIsNeeded() throws {
        let start = "# my settings\nfont-size = 15\nunknown-thing = 1\n"
        let j = try KeyTrigger.parse("cmd+shift+j")
        // A new shortcut: the default is taken away and the new one given.
        let changed = ConfigFile.settingKeys(start, action: "toggle_usage", to: [j])
        #expect(changed == start + "keybind = cmd+shift+k=unbind\nkeybind = cmd+shift+j=toggle_usage\n")
        #expect(shortcuts(changed, "toggle_usage") == ["cmd+shift+j"])
        #expect(ConfigFile.parse(changed).diagnostics.filter(\.isKeybind).isEmpty)
        // Changing it again replaces the line instead of piling up.
        let again = ConfigFile.settingKeys(changed, action: "toggle_usage", to: [try KeyTrigger.parse("cmd+shift+y")])
        #expect(again == start + "keybind = cmd+shift+k=unbind\nkeybind = cmd+shift+y=toggle_usage\n")
        // Back to the default: nothing of it is left in the file.
        #expect(ConfigFile.settingKeys(again, action: "toggle_usage", to: nil) == start)
        // No shortcut at all.
        let none = ConfigFile.settingKeys(start, action: "font_bigger", to: [])
        #expect(none == start + "keybind = cmd+plus=unbind\nkeybind = cmd+equal=unbind\n")
        #expect(shortcuts(none, "font_bigger").isEmpty)
        // Setting what it already has changes nothing.
        #expect(ConfigFile.settingKeys(start, action: "new_shell", to: [try KeyTrigger.parse("cmd+t")]) == start)
        #expect(ConfigFile.settingKeys("", action: "new_shell", to: nil) == "\n")
    }

    @Test func aChordTakenFromAnotherActionIsTaken() throws {
        let t = try KeyTrigger.parse("cmd+t")
        // From a default.
        let taken = ConfigFile.settingKeys("", action: "split_right", to: [t])
        #expect(shortcuts(taken, "split_right") == ["cmd+t"])
        #expect(shortcuts(taken, "new_shell").isEmpty)
        #expect(ConfigFile.parse(taken).diagnostics.isEmpty)
        // New Shell reset takes it back; Split Right is left with none, since its own ⌘D was given up.
        let reset = ConfigFile.settingKeys(taken, action: "new_shell", to: nil)
        #expect(shortcuts(reset, "new_shell") == ["cmd+t"])
        #expect(shortcuts(reset, "split_right").isEmpty)
        #expect(ConfigFile.settingKeys(reset, action: "split_right", to: nil).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        // From a line in the file: that line goes, so nothing is bound twice.
        let file = "keybind = cmd+shift+j=toggle_skills\nkeybind = cmd+shift+y=text:hello\n"
        let moved = ConfigFile.settingKeys(file, action: "toggle_todos", to: [try KeyTrigger.parse("cmd+shift+j")])
        #expect(!moved.contains("toggle_skills"))
        #expect(moved.contains("keybind = cmd+shift+y=text:hello"))
        #expect(shortcuts(moved, "toggle_todos") == ["cmd+shift+j"])
        #expect(ConfigFile.parse(moved).diagnostics.isEmpty)
    }

    @Test func afterClearAResetWritesTheDefaultsOut() throws {
        let file = "keybind = clear\nkeybind = cmd+t=new_shell\n"
        let reset = ConfigFile.settingKeys(file, action: "font_bigger", to: nil)
        #expect(shortcuts(reset, "font_bigger") == ["cmd+plus", "cmd+equal"])
        #expect(shortcuts(reset, "new_shell") == ["cmd+t"])
        #expect(reset.hasPrefix("keybind = clear\n"))
    }

    @Test func removingAndAddingLines() throws {
        let file = "font-size = 14\nkeybind = ctrl+shift+g=text:git status\\n\nkeybind = cmd+shift+j=toggle_skills\n"
        let removed = ConfigFile.removingKeybind(file, trigger: try KeyTrigger.parse("ctrl+shift+g"))
        #expect(removed == "font-size = 14\nkeybind = cmd+shift+j=toggle_skills\n")
        let added = ConfigFile.addingKeybinds(removed, ["cmd+shift+j=toggle_todos", "alt+5=toggle_overview"])
        #expect(added == "font-size = 14\nkeybind = cmd+shift+j=toggle_todos\nkeybind = alt+5=toggle_overview\n")
        #expect(ConfigFile.addingKeybinds(added, ["alt+5=toggle_overview"]) == added)
    }

    @Test func rewritingTheFileOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bfkeys-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        #expect(ConfigFile.loadChecked(paths: paths).text == nil)
        var settings = Settings()
        settings.fontSize = 16
        // Without a file, a whole one is written first.
        try ConfigFile.rewrite(paths: paths, current: settings) { ConfigFile.addingKeybinds($0, ["cmd+shift+y=nope", "alt+5=toggle_overview"]) }
        let loaded = ConfigFile.loadChecked(paths: paths)
        #expect(loaded.settings.fontSize == 16)
        #expect(loaded.settings.keybinds == ["cmd+shift+y=nope", "alt+5=toggle_overview"])
        #expect(loaded.diagnostics.count == 1 && loaded.diagnostics[0].isKeybind)
        #expect(loaded.text?.hasSuffix("keybind = cmd+shift+y=nope\nkeybind = alt+5=toggle_overview\n") == true)
        try ConfigFile.rewrite(paths: paths, current: settings) { $0 }
        #expect(ConfigFile.loadChecked(paths: paths).text == loaded.text)
    }

    @Test func ghosttyBindingsAreImportedAndTheRestListed() {
        let ghostty = """
        font-size = 18
        keybind = cmd+shift+enter=toggle_split_zoom
        keybind = ctrl+shift+t=new_tab
        keybind = cmd+alt+j=new_split:down
        keybind = cmd+alt+l=goto_split:right
        keybind = cmd+3=goto_tab:3
        keybind = cmd+shift+c=copy_to_clipboard
        keybind = cmd+==increase_font_size:1
        keybind = ctrl+shift+g=text:git status\\n
        keybind = cmd+k=unbind
        keybind = global:cmd+grave_accent=toggle_quick_terminal
        keybind = cmd+shift+i=inspector:toggle
        keybind = unconsumed:ctrl+b=new_tab
        keybind = cmd+alt+u=new_split:up
        keybind = cmd+12=goto_tab:12
        keybind = clear
        keybind = oops
        """
        var base = Settings()
        base.keybinds = ["alt+5=toggle_overview", "ctrl+shift+t=toggle_todos"]
        let result = ConfigFile.importGhostty(ghostty, into: base)
        #expect(result.settings.fontSize == 18)
        #expect(result.keybinds == ["cmd+shift+enter=zoom_pane", "ctrl+shift+t=new_shell", "cmd+alt+j=split_down", "cmd+alt+l=next_pane",
                                    "cmd+3=goto_session:3", "cmd+shift+c=copy", "cmd+==font_bigger", "ctrl+shift+g=text:git status\\n",
                                    "cmd+k=unbind"])
        // The bindings already in Splashdown's file stay, except the chord that is imported.
        #expect(result.settings.keybinds == ["alt+5=toggle_overview"] + result.keybinds)
        #expect(result.imported == 10)
        #expect(result.skipped.count == 7)
        #expect(result.skipped[0].contains("toggle_quick_terminal"))
        #expect(result.skipped[1] == "keybind = cmd+shift+i=inspector:toggle (no Splashdown action for “inspector:toggle”)")
        #expect(result.skipped[2].contains("“unconsumed:” bindings are not supported"))
        #expect(result.skipped[3].contains("new_split:up"))
        #expect(result.skipped[4].contains("goto_tab:12"))
        #expect(result.skipped[5].contains("Splashdown keeps its own defaults"))
        #expect(result.skipped[6].contains("not a binding"))
        #expect(KeyBindingSet.resolve(result.settings.keybinds).problems.isEmpty)
        for (ghostty, splashdown) in [("goto_split:previous", "previous_pane"), ("close_surface", "close_pane"), ("close_tab", "close_session"),
                                   ("next_tab", "next_session"), ("previous_tab", "previous_session"), ("toggle_fullscreen", "toggle_fullscreen"),
                                   ("decrease_font_size:1", "font_smaller"), ("reset_font_size", "font_reset"), ("paste_from_clipboard", "paste"),
                                   ("select_all", "select_all"), ("clear_screen", "clear_scrollback"), ("new_split:right", "split_right"),
                                   ("toggle_command_palette", "search_everything"), ("open_config", "open_config"), ("reload_config", "reload_config"),
                                   ("quit", "quit"), ("undo", "undo"), ("redo", "redo"), ("start_search", "find"), ("ignore", "ignore"),
                                   ("esc:b", "esc:b")] {
            #expect(KeyActions.fromGhostty(ghostty) == splashdown, "\(ghostty)")
        }
        for unknown in ["new_window", "goto_split:sideways", "new_split:left", "text:", "text:\\q", "scroll_to_top"] {
            #expect(KeyActions.fromGhostty(unknown) == nil, "\(unknown)")
        }
    }

    /// The README's table is made from the action table: when a default changes, this fails until
    /// the README is written again (`SPLASHDOWN_WRITE_README=1 swift test --filter readme` does it).
    @Test func theReadmeTableIsTheActionTable() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let readme = try String(contentsOf: url, encoding: .utf8)
        let begin = "<!-- shortcuts:begin (made from Sources/SplashdownCore/KeyBindings.swift) -->\n", end = "\n<!-- shortcuts:end -->"
        let start = try #require(readme.range(of: begin)), stop = try #require(readme.range(of: end))
        let table = KeyActions.readmeTable()
        if ProcessInfo.processInfo.environment["SPLASHDOWN_WRITE_README"] == "1" {
            try (readme[..<start.upperBound] + table + readme[stop.lowerBound...]).write(to: url, atomically: true, encoding: .utf8)
            return
        }
        #expect(String(readme[start.upperBound..<stop.lowerBound]) == table)
        #expect(table.contains("| New Shell | `⌘T` | `new_shell` |"))
        #expect(table.contains("| Bigger Text | `⌘+` or `⌘=` | `font_bigger` |"))
        #expect(table.contains("| Go to Context 1–9 | `⌃1` – `⌃9` | `goto_context:1` … `goto_context:9` |"))
        #expect(!table.contains("new_service"))
    }
}
