import Carbon.HIToolbox
import Foundation
import Testing

/// Key bindings, driven through the running app: the settings file's `keybind` lines, the menus and
/// Search Everything that show them, and Settings › Keys that writes them.
@Suite struct KeysUITests {
    /// A private home whose settings file has these lines (and every toolbar button, as other tests get).
    static func home(config: String) throws -> URL {
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        try ("toolbar-hidden =\n" + config).write(to: home.appendingPathComponent("state/config"), atomically: true, encoding: .utf8)
        return home
    }

    func shortcuts(_ app: AppDriver) -> [String: String] { app.state["shortcuts"] as? [String: String] ?? [:] }
    func menu(_ app: AppDriver) -> [String: String] { app.state["menuShortcuts"] as? [String: String] ?? [:] }
    func config(_ app: AppDriver) -> String { (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)) ?? "" }
    func searchSubtitle(_ app: AppDriver, _ title: String) -> String? {
        let results = (try? app.call(["cmd": "searchResults", "query": title, "category": "commands"]))?["results"] as? [[String: Any]] ?? []
        return results.first { $0["title"] as? String == title }?["subtitle"] as? String
    }

    @Test func aReboundShortcutWorksAndShowsInTheMenuAndInSearch() async throws {
        let app = try await AppDriver.start(home: try KeysUITests.home(config: """
        keybind = cmd+shift+j=toggle_usage
        keybind = cmd+shift+k=unbind
        keybind = alt+5=toggle_overview
        """))
        defer { app.cleanup() }
        _ = await app.newShell()
        // Every action of the table is carried out by something.
        #expect(app.state["actionsWithoutHandler"] as? [String] == [])
        #expect(app.state["configProblems"] as? [String] == [])

        // The new chord (on a letter) opens the panel, and the menu and Search Everything show it.
        #expect(shortcuts(app)["toggle_usage"] == "⇧⌘J")
        #expect(menu(app)["Usage"] == "⇧⌘J")
        #expect(searchSubtitle(app, "Usage") == "⇧⌘J")
        app.key("j", "cmd", "shift")
        await app.wait("usage with the new shortcut") { app.string("panel") == "tokens" }
        // The old one no longer does anything: had ⇧⌘K closed the panel, ⇧⌘J right after would open it again.
        // (Keys are handled in the order they are sent, so no pause is needed to see that.)
        app.key("k", "cmd", "shift")
        app.key("j", "cmd", "shift")
        await app.wait("panel closed") { app.string("panel").isEmpty }
        // A chord on a digit.
        app.key("5", "opt")
        await app.wait("overview with ⌥5") { app.bool("showOverview") }
        app.key("5", "opt")
        await app.wait("overview closed") { !app.bool("showOverview") }
        // Untouched defaults are as they were, in the menu too.
        #expect(menu(app)["New Shell"] == "⌘T")
        #expect(menu(app)["Inbox"] == "⇧⌘A")
        #expect(menu(app)["Next Context"] == "⌃⇥")
        #expect(menu(app)["Zoom Pane"] == "⇧⌘↩")
        #expect(menu(app)["Main"] == "⌃1")
        #expect(searchSubtitle(app, "New Shell") == "⌘T")

        // The file changes while the app runs: no restart, the menu follows.
        try "toolbar-hidden =\nkeybind = cmd+shift+y=toggle_usage\nkeybind = cmd+t=unbind\nkeybind = cmd+shift+e=new_shell\n"
            .write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        await app.wait("the file read again") { shortcuts(app)["toggle_usage"] == "⇧⌘Y ⇧⌘K" && shortcuts(app)["new_shell"] == "⇧⌘E" }
        await app.wait("menu rebuilt") { menu(app)["Usage"] == "⇧⌘Y" && menu(app)["New Shell"] == "⇧⌘E" }
        #expect(searchSubtitle(app, "New Shell") == "⇧⌘E")
        #expect(menu(app)["Overview"] == "⇧⌘O")
        // ⌘T is unbound now. It is pressed first, and the steps after it give a shell it might wrongly
        // start the time to show up, so no pause of its own is needed.
        let before = app.sessions.count
        app.key("t", "cmd")
        app.key("y", "cmd", "shift")
        await app.wait("usage after the reload") { app.string("panel") == "tokens" }
        app.key("k", "cmd", "shift") // the default is back
        await app.wait("closed by the default") { app.string("panel").isEmpty }
        #expect(app.sessions.count == before)
        app.key("e", "cmd", "shift")
        await app.wait("new shell with its new shortcut") { app.sessions.count == before + 1 }
    }

    @Test func anUnboundDefaultReachesTheProgramAndATextBindingTypes() async throws {
        let app = try await AppDriver.start(home: try KeysUITests.home(config: """
        keybind = ctrl+3=unbind
        keybind = cmd+shift+a=unbind
        keybind = ctrl+shift+g=text:echo typed-$((40+2))\\n
        keybind = ctrl+a>c=text:sequence-$((50+5))\\n
        keybind = ctrl+shift+x=esc:b
        """))
        defer { app.cleanup() }
        let shell = await app.newShell()
        #expect(app.state["configProblems"] as? [String] == [])
        #expect(menu(app)["Inbox"] == nil)
        #expect(shortcuts(app)["goto_context:3"] == "" && shortcuts(app)["goto_context:2"] == "⌃2")

        // The text binding types into the focused session, and the shell runs it.
        app.key("g", "ctrl", "shift")
        #expect(await app.waitScreen("typed-42"))

        // The unbound ⇧⌘A opens nothing. (Keys are handled in order: once ⌃A below has shown its toast,
        // ⇧⌘A has been handled too, so no pause is needed.)
        app.key("a", "cmd", "shift")

        // A sequence: ⌃A waits for the next key (and is not typed), then C completes it.
        app.key("a", "ctrl")
        await app.wait("waiting for the rest of the sequence") { app.string("toast") == "⌃A …" }
        #expect(app.string("panel").isEmpty)
        #expect(app.string("keyboardSession") == shell)
        app.key("c")
        #expect(await app.waitScreen("sequence-55"))
        #expect(app.string("toast").isEmpty)
        // A key that completes nothing ends the sequence and is not typed either.
        app.key("a", "ctrl")
        await app.wait("waiting again") { app.string("toast") == "⌃A …" }
        app.key("z")
        await app.wait("sequence dropped") { app.string("toast").isEmpty }
        app.command("echo after-$((60+6))")
        #expect(await app.waitScreen("after-66"))
        #expect(!app.screen().contains { $0.contains("zecho") })

        // With the kitty keyboard protocol on, as agents turn it on, a program sees keys exactly:
        // ⌃3 is no longer Splashdown's, so it arrives; ⌃2 still is, so it does not.
        app.command("printf '\\e[>1u'; echo protocol-$((2+2)); cat -v")
        #expect(await app.waitScreen("protocol-4"))
        app.key("2", "ctrl")
        app.key("3", "ctrl")
        #expect(await app.waitScreen("^[[51;5u"))
        #expect(!app.screen().contains { $0.contains("^[[50;5u") })
        // A binding that sends an escape sequence: ESC b.
        app.key("x", "ctrl", "shift")
        #expect(await app.waitScreen("^[b"))
    }

    @Test func problemsInTheSettingsFileAreShownAndTheRestLoads() async throws {
        let app = try await AppDriver.start(home: try KeysUITests.home(config: """
        font-size = 15
        keybind = cmd+shift+y=frobnicate
        keybind = cmd+shft+y=new_shell
        keybind = cmd+shift+j=toggle_usage
        keybind = cmd+shift+j=toggle_skills
        theme = Dracula
        """))
        defer { app.cleanup() }
        _ = await app.newShell()
        // Lines are counted in the file, whose first line here is the toolbar setting.
        let problems = app.state["configProblems"] as? [String] ?? []
        #expect(problems.count == 3)
        #expect(problems.first == "line 3: Unknown action “frobnicate” (the names are listed in Settings › Keys)")
        #expect(problems.dropFirst().first?.hasPrefix("line 4: “cmd+shft+y” is not a key Splashdown can read") == true)
        #expect(problems.last == "line 6: ⇧⌘J is bound twice: this line (toggle_skills) replaces line 5 (toggle_usage)")
        // Everything else in the file counts.
        #expect(app.state["fontSize"] as? Double == 15)
        #expect(app.string("theme") == "Dracula")
        app.key("j", "cmd", "shift")
        await app.wait("the later line won") { app.string("panel") == "skills" }
        // The Keys page lists them too.
        _ = try app.call(["cmd": "settings", "tab": "shortcuts"])
        await app.wait("keys page") { app.string("settingsTab") == "shortcuts" && (app.state["settingsWindow"] as? Int ?? 0) != 0 }
        _ = try app.call(["cmd": "closeSettings"])
        // Named in the bar at the foot of the window (the app waits a moment after starting before it
        // says so, which is why the steps above come first).
        await app.wait("the problem is announced") { app.string("toast").hasPrefix("Settings file, line 3: Unknown action “frobnicate”") }
        #expect(app.string("toast").contains("and 2 more"))

        // Fixing the file clears the list without a restart.
        try "toolbar-hidden =\nfont-size = 15\nkeybind = cmd+shift+j=toggle_skills\n"
            .write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        await app.wait("problems gone") { (app.state["configProblems"] as? [String] ?? ["?"]).isEmpty }
        // And a new mistake is announced when it is made.
        try "toolbar-hidden =\nfont-size = 16\nkeybind = cmd+shift+j=toggle_skils\n"
            .write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        await app.wait("new problem announced") { app.string("toast").hasPrefix("Settings file, line 3: Unknown action “toggle_skils”") }
        #expect(app.state["fontSize"] as? Double == 16)
    }

    @Test func settingsRecordsResetsAndWarnsAboutConflicts() async throws {
        let app = try await AppDriver.start(home: try KeysUITests.home(config: "# my own notes\nfont-size = 14\nmystery-setting = 7\n"))
        defer { app.cleanup() }
        _ = await app.newShell()
        _ = try app.call(["cmd": "settings", "tab": "shortcuts"])
        await app.wait("keys page") { app.string("settingsTab") == "shortcuts" && (app.state["settingsWindow"] as? Int ?? 0) != 0 }

        // Search narrows the list to the action.
        await app.click("keys.search") { app.settingsTyping }
        app.type("usage")
        let ids = { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:] }
        await app.wait("list narrowed") { ids()["keys.record.toggle_usage"] != nil && ids()["keys.record.new_shell"] == nil }

        // Record ⇧⌘J: the key press is taken as the shortcut, not run.
        await app.click("keys.record.toggle_usage") { app.bool("recordingKey") }
        // A bare letter is refused, and recording goes on: had it ended recording (or been taken),
        // ⇧⌘J right after would not be recorded below.
        app.key("j")
        #expect(app.bool("recordingKey"))
        app.key("j", "cmd", "shift")
        await app.wait("recorded") { shortcuts(app)["toggle_usage"] == "⇧⌘J" && !app.bool("recordingKey") }
        #expect(app.string("panel").isEmpty)
        // Written as keybind lines; everything else in the file is as it was.
        #expect(config(app) == "toolbar-hidden =\n# my own notes\nfont-size = 14\nmystery-setting = 7\nkeybind = cmd+shift+k=unbind\nkeybind = cmd+shift+j=toggle_usage\n")
        await app.wait("menu shows it") { menu(app)["Usage"] == "⇧⌘J" }

        // A chord another action has: a warning, and nothing changes until it is confirmed.
        await app.click("keys.record.toggle_usage") { app.bool("recordingKey") }
        app.key("t", "cmd")
        await app.wait("conflict shown") { ids()["keys.conflict.replace"] != nil }
        #expect(shortcuts(app)["toggle_usage"] == "⇧⌘J" && shortcuts(app)["new_shell"] == "⌘T")
        await app.click("keys.conflict.cancel") { ids()["keys.conflict.replace"] == nil }
        #expect(shortcuts(app)["new_shell"] == "⌘T")
        await app.click("keys.record.toggle_usage") { app.bool("recordingKey") }
        app.key("t", "cmd")
        await app.wait("conflict shown again") { ids()["keys.conflict.replace"] != nil }
        await app.click("keys.conflict.replace") { shortcuts(app)["toggle_usage"] == "⌘T" }
        #expect(shortcuts(app)["new_shell"] == "")

        // Escape leaves recording without a change.
        await app.click("keys.record.toggle_usage") { app.bool("recordingKey") }
        app.key("escape")
        await app.wait("recording cancelled") { !app.bool("recordingKey") }
        #expect(shortcuts(app)["toggle_usage"] == "⌘T")

        // Remove leaves the action without a shortcut; Reset gives the default back and cleans the file.
        await app.click("keys.remove.toggle_usage") { shortcuts(app)["toggle_usage"] == "" }
        await app.click("keys.reset.toggle_usage") { shortcuts(app)["toggle_usage"] == "⇧⌘K" }
        #expect(shortcuts(app)["new_shell"] == "⌘T")
        #expect(config(app) == "toolbar-hidden =\n# my own notes\nfont-size = 14\nmystery-setting = 7\n")
        await app.wait("menu back") { menu(app)["Usage"] == "⇧⌘K" && menu(app)["New Shell"] == "⌘T" }

        // Back in the main window the default works again.
        _ = try app.call(["cmd": "closeSettings"])
        app.key("k", "cmd", "shift")
        await app.wait("default works") { app.string("panel") == "tokens" }
    }

    /// Ghostty's settings, a theme from its folder, and its key bindings come over in one import.
    /// (One app for what was two tests: both start from a Ghostty folder in the home.)
    @Test func ghosttySettingsThemesAndKeyBindingsAreImported() async throws {
        let home = try KeysUITests.home(config: "")
        let ghostty = home.appendingPathComponent("userhome/.config/ghostty")
        try FileManager.default.createDirectory(at: ghostty.appendingPathComponent("themes"), withIntermediateDirectories: true)
        try """
        # my ghostty config
        font-size = 15
        theme = Dracula
        cursor-style = bar
        keybind = cmd+shift+enter=toggle_split_zoom
        keybind = ctrl+shift+t=new_tab
        keybind = cmd+alt+j=new_split:down
        keybind = global:cmd+grave_accent=toggle_quick_terminal
        keybind = cmd+shift+i=inspector:toggle

        """.write(to: ghostty.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "background = #101820\nforeground = #f2aa4c\npalette = 1=#ff0000\n"
            .write(to: ghostty.appendingPathComponent("themes/Sunset"), atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        _ = await app.newShell()
        #expect(app.state["fontSize"] as? Double == 13)
        app.run("import_ghostty")
        await app.wait("imported") { app.state["fontSize"] as? Double == 15 && app.string("theme") == "Dracula" && shortcuts(app)["split_down"] == "⌥⌘J ⇧⌘D" }
        #expect(shortcuts(app)["new_shell"] == "⌃⇧T ⌘T")
        #expect(app.string("toast").contains("Imported 6 settings from Ghostty (3 key bindings)"))
        // What has no counterpart is named.
        #expect(app.string("toast").contains("not supported: keybind = global:cmd+grave_accent=toggle_quick_terminal"))
        #expect(app.string("toast").contains("inspector:toggle"))
        // The whole list is kept for Settings › Keys.
        #expect(app.state["ghosttySkipped"] as? [String] == [
            "keybind = global:cmd+grave_accent=toggle_quick_terminal (no Splashdown action for “toggle_quick_terminal”)",
            "keybind = cmd+shift+i=inspector:toggle (no Splashdown action for “inspector:toggle”)",
        ])
        #expect(config(app).contains("cursor-style = bar"))
        #expect(config(app).contains("keybind = ctrl+shift+t=new_shell\n"))
        #expect(config(app).contains("keybind = cmd+alt+j=split_down\n"))
        // Importing again adds nothing twice. The import is done by the time `run` answers (it runs on
        // the main thread before the reply), so no pause is needed.
        let once = config(app)
        app.run("import_ghostty")
        #expect(config(app) == once)
        // A theme file from Ghostty's folder is available by name.
        app.run("theme.Sunset")
        await app.wait("user theme") { app.string("theme") == "Sunset" }
        #expect(config(app).contains("theme = Sunset"))
        let before = app.sessions.count
        app.key("t", "ctrl", "shift")
        await app.wait("the imported binding works") { app.sessions.count == before + 1 }
        // The keyboard follows a moment after the session is there; what is typed before goes to the shell it left.
        await app.wait("keyboard in the new shell") { app.string("focusedName") == "Shell 2" && app.string("keyboardSession") == "Shell 2" }
        await app.waitPrompt("Shell 2")
        app.command("echo themed-$((3*3))")
        #expect(await app.waitScreen("themed-9"))
    }

    /// How a key press is read as a chord: by the character it types on the layout in use, so that
    /// bindings work on keyboards that are not US ones. Runs in this process, on made-up key events.
    @MainActor @Test func keyPressesAreReadByCharacterNotByPosition() {
        // A letter and a digit.
        #expect(AppProbe.chords(keyCode: kVK_ANSI_J, typed: "j", mods: ["cmd"]) == ["cmd+j"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_5, typed: "5", mods: ["opt"]) == ["alt+5"])
        // Shift: the unshifted character with shift, then what Shift makes of it, without.
        #expect(AppProbe.chords(keyCode: kVK_ANSI_J, typed: "J", mods: ["cmd", "shift"]) == ["cmd+shift+j"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_1, typed: "!", mods: ["cmd", "shift"]) == ["cmd+shift+1", "cmd+!"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_Equal, typed: "+", mods: ["cmd", "shift"]).contains("cmd+plus"))
        // A Swedish keyboard: Ö sits where a US one has the semicolon, + where it has the minus. The character counts.
        #expect(AppProbe.chords(keyCode: kVK_ANSI_Semicolon, typed: "ö", mods: ["cmd"]) == ["cmd+ö"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_Minus, typed: "+", mods: ["cmd"]) == ["cmd+plus"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_Slash, typed: "-", mods: ["cmd"]) == ["cmd+minus"])
        // A layout without Latin letters, and a dead key that types nothing: the key's US position stands in.
        #expect(AppProbe.chords(keyCode: kVK_ANSI_Z, typed: "я", mods: ["cmd"]) == ["cmd+я", "cmd+z"])
        #expect(AppProbe.chords(keyCode: kVK_ANSI_RightBracket, typed: "", mods: ["cmd"]) == ["cmd+bracket_right"])
        // Named keys are the key itself, whatever it "types".
        #expect(AppProbe.chords(keyCode: kVK_Return, typed: "\r", mods: ["cmd", "shift"]) == ["cmd+shift+enter"])
        #expect(AppProbe.chords(keyCode: kVK_Tab, typed: "\u{19}", mods: ["ctrl", "shift"]) == ["ctrl+shift+tab"])
        #expect(AppProbe.chords(keyCode: kVK_LeftArrow, typed: "\u{F702}", mods: ["cmd", "opt"]) == ["cmd+alt+left"])
        #expect(AppProbe.chords(keyCode: kVK_F5, typed: "\u{F708}", mods: []) == ["f5"])
        #expect(AppProbe.chords(keyCode: kVK_Delete, typed: "\u{7f}", mods: ["cmd"]) == ["cmd+backspace"])
        // With Control the event's own text is a control code; the key is still its character.
        #expect(AppProbe.chords(keyCode: kVK_ANSI_A, typed: "a", mods: ["ctrl"]) == ["ctrl+a"])
        #expect(AppProbe.actionsWithoutHandler.isEmpty)
    }

    /// Tests send keys by the hundred; a key nothing takes made AppKit play the system alert on the
    /// owner's Mac, once per key, from every test copy running. A test copy counts it instead.
    @Test func aKeyNothingTakesMakesNoSoundInATestCopy() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = try app.call(["cmd": "settings", "tab": "general"])
        await app.wait("settings open") { app.string("settingsTab") == "general" }
        for key in ["x", "down", "j"] { app.key(key) }
        #expect(await app.wait("the alert counted, not played") { (app.state["soundsSilenced"] as? Int ?? 0) >= 3 }, "\(app.state["soundsSilenced"] ?? "none")")
    }
}
