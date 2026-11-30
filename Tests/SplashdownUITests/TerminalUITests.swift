import Foundation
import SplashdownDaemonKit
import Testing

@Suite struct TerminalUITests {
    /// An agent that restarts Splashdown from its own terminal passes that session's variables on to the
    /// app. The service treats a process claiming a session it is not running under as untrusted and shows
    /// it no terminals, so the app must start itself again without them, and still work afterwards.
    @Test func anAppStartedFromInsideASessionDropsThatSessionsIdentity() async throws {
        let app = try await AppDriver.start(environment: [
            "SPLASHDOWN_SESSION_ID": "AAAAAAAA-0000-0000-0000-000000000000",
            "SPLASHDOWN_SOCKET": "/tmp/not-this-apps-service.sock",
        ])
        defer { app.cleanup() }
        let state = try app.call(["cmd": "state"])
        #expect(state["launchedWithSessionID"] as? Bool == false)
        // What the service reads: the environment the process was started with.
        if let pid = app.process?.processIdentifier {
            let seen = ProcInfo.environment(pid)
            #expect(seen["SPLASHDOWN_SESSION_ID"] == nil && seen["SPLASHDOWN_SOCKET"] == nil)
            #expect(seen["SPLASHDOWN_TEST_MODE"] == "1", "the rest of the environment is kept")
        }
        let shell = await app.newShell()
        app.command("echo here-$((6*7))")
        #expect(await app.waitScreen("here-42", in: shell, timeout: 8))
        #expect(state["serviceRefusal"] as? String == "")
    }

    /// The program in a pane must always be told the size the pane really has. When it is not,
    /// full-screen programs such as Claude Code draw for the wrong width and their lines wrap
    /// over each other.
    @Test func theProgramAlwaysKnowsTheSizeOfItsPane() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let first = await app.newShell()

        func size(_ name: String) -> (cols: Int, rows: Int) {
            let reply = (try? app.call(["cmd": "screen", "session": app.sessionID(name)])) ?? [:]
            return (reply["cols"] as? Int ?? 0, reply["rowCount"] as? Int ?? 0)
        }
        var step = 0
        func agrees(_ name: String, _ what: String) async {
            step += 1
            let tag = "sz\(step)"
            var view = size(name)
            let ok = await app.wait("size after \(what)", timeout: 6) {
                view = size(name)
                return view.cols > 0
            }
            #expect(ok)
            // Give the size time to settle and reach the shell, then ask the shell itself.
            try? await Task.sleep(nanoseconds: 400_000_000)
            view = size(name)
            app.command("clear; echo \(tag)=$(stty size | tr ' ' x)=")
            let expected = "\(tag)=\(view.rows)x\(view.cols)="
            let seen = await app.waitScreen(expected, in: name, timeout: 5)
            #expect(seen, "after \(what): the pane is \(view.cols)x\(view.rows) but the shell says \(app.screen(name).first { $0.contains(tag + "=") && !$0.contains("echo") } ?? "nothing")")
        }

        await agrees(first, "opening")
        let wide = size(first).cols

        app.run("panel.tokens")
        await app.wait("panel open") { app.string("panel") == "tokens" && size(first).cols < wide }
        await agrees(first, "opening a side panel")

        // A session created while the panel is open starts at the narrow width.
        let second = await app.newShell()
        await agrees(second, "creating a session beside a panel")

        app.run("panel.tokens")
        await app.wait("panel closed") { app.string("panel").isEmpty && size(second).cols == wide }
        await agrees(second, "closing the panel")

        // The first session was hidden while the pane changed width; it catches up when shown.
        await app.select(first)
        await app.wait("keyboard") { app.string("keyboardSession") == first }
        await agrees(first, "coming back to a session that was hidden")

        // Agents: a program that keeps printing the size it has been told.
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nwhile true; do echo \"tty=$(stty size | tr ' ' x)=\"; sleep 0.2; done\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try "path=(\(bin.path) $path)\n".write(to: app.userHome.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
        func reports(_ name: String, _ what: String) async {
            var view = size(name)
            var last = ""
            let ok = await app.wait("size after \(what)", timeout: 6) {
                view = size(name)
                last = app.screen(name).last { $0.contains("tty=") } ?? ""
                return view.cols > 0 && last.contains("tty=\(view.rows)x\(view.cols)=")
            }
            #expect(ok, "after \(what): the pane is \(view.cols)x\(view.rows) but the program says \(last)")
        }

        app.run("panel.tokens")
        await app.wait("panel open") { app.string("panel") == "tokens" && size(first).cols < wide }
        let before = Set(app.sessions.compactMap { $0["name"] as? String })
        app.run("new.agent.claude")
        var agent = ""
        await app.wait("agent created") {
            agent = app.sessions.compactMap { $0["name"] as? String }.first { !before.contains($0) } ?? ""
            return !agent.isEmpty && app.string("focusedName") == agent
        }
        await reports(agent, "starting an agent beside a panel")
        app.run("panel.tokens")
        await app.wait("panel closed") { app.string("panel").isEmpty }
        await reports(agent, "closing the panel beside an agent")
        app.run("panel.tokens")
        await app.wait("panel open") { app.string("panel") == "tokens" }
        await reports(agent, "opening the panel beside an agent")

        _ = app.ctl("new", "--agent", "claude", "--name", "helper", "--", fake.path)
        await app.wait("helper exists") { app.session("helper") != nil }
        await app.select("helper")
        await reports("helper", "showing an agent started from the command line")

        _ = try app.call(["cmd": "resize", "width": 1000.0, "height": 640.0])
        await app.wait("window smaller") { size("helper").cols < wide }
        await reports("helper", "making the window smaller")

        // If the program ends up with another size than the pane for any reason, it is put right
        // without anyone touching the window. This is what went wrong for Claude Code's input box.
        let pane = size("helper")
        _ = try app.call(["cmd": "ptySize", "session": app.sessionID("helper"), "cols": pane.cols + 14, "rows": pane.rows])
        await app.wait("wrong size arrived or already corrected", timeout: 2) {
            app.screen("helper").contains { $0.contains("tty=\(pane.rows)x\(pane.cols + 14)=") }
        }
        await reports("helper", "the program was told a wrong size")
        #expect(size("helper").cols == pane.cols)
    }
    @Test func typedCommandRunsAndShowsInTheTerminalView() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        #expect(app.sessions.isEmpty)
        let shell = await app.newShell()
        app.command("echo splashdown-$((6*7))")
        #expect(await app.waitScreen("splashdown-42"))
        // Sidebar subtitle and toolbar follow the shell's directory and last command.
        app.command("cd /usr/share")
        await app.wait("cwd shown") { app.session(shell)?["cwd"] as? String == "/usr/share" }
        #expect((app.session(shell)?["subtitle"] as? String)?.contains("share") == true)
    }

    @Test func splitsFocusAndZoom() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let first = await app.newShell()
        app.key("d", "cmd")
        await app.wait("split right") { (app.state["panes"] as? [String])?.count == 2 }
        let second = app.string("focusedName")
        #expect(second != first)
        await app.waitPrompt(second)
        app.key("d", "cmd", "shift")
        await app.wait("split down") { (app.state["panes"] as? [String])?.count == 3 }
        let third = app.string("focusedName")
        await app.waitPrompt(third)

        // Typing lands only in the focused pane.
        app.command("echo in-third")
        #expect(await app.waitScreen("in-third", in: third))
        app.key("left", "cmd", "opt")
        await app.wait("previous pane") { app.string("focusedName") == second && app.string("keyboardSession") == second }
        app.command("echo in-second")
        #expect(await app.waitScreen("in-second", in: second))
        #expect(!app.screen(third).contains { $0.contains("in-second") })
        #expect(!app.screen(first).contains { $0.contains("in-") })
        app.key("right", "cmd", "opt")
        await app.wait("next pane") { app.string("focusedName") == third && app.string("keyboardSession") == third }

        // Zoom shows one pane; unzoom brings the layout back.
        app.key("return", "cmd", "shift")
        await app.wait("zoomed") { app.bool("zoomed") }
        app.key("return", "cmd", "shift")
        await app.wait("unzoomed") { !app.bool("zoomed") }

        // ⌘W hides the pane but the session keeps running in the sidebar.
        app.key("w", "cmd")
        await app.wait("pane hidden") { (app.state["panes"] as? [String])?.count == 2 }
        #expect(app.sessionNames.contains(third))
        #expect(app.session(third)?["runState"] as? String == "running")
    }

    @Test func numberAndBracketShortcutsSwitchSessions() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let a = await app.newShell()
        let b = await app.newShell()
        let c = await app.newShell()
        app.key("1", "cmd")
        await app.wait("⌘1") { app.string("focusedName") == a }
        app.key("3", "cmd")
        await app.wait("⌘3") { app.string("focusedName") == c }
        app.key("up", "cmd", "opt")
        await app.wait("previous session") { app.string("focusedName") == b }
        app.key("down", "cmd", "opt")
        await app.wait("next session") { app.string("focusedName") == c }
        // Whatever is selected, the keyboard is in its terminal.
        await app.wait("keyboard follows") { app.string("keyboardSession") == c }
        app.command("echo here-$((2+3))")
        #expect(await app.waitScreen("here-5", in: c))
    }

    @Test func shiftEnterAndOptionKeysReachPrograms() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        // Option works as Meta: Option-B arrives as ESC b.
        app.command("echo started-$((1+1)); cat -v")
        #expect(await app.waitScreen("started-2"))
        app.key("b", "opt")
        #expect(await app.waitScreen("^[b"))
        app.key("c", "ctrl")
        // With the kitty keyboard protocol on (as agents turn it on), Shift+Return is distinct from Return.
        app.command("printf '\\e[>1u'; echo protocol-$((2+2)); cat -v")
        #expect(await app.waitScreen("protocol-4"))
        app.key("return", "shift")
        #expect(await app.waitScreen("^[[13;2u"))
        app.key("c", "ctrl")
        app.command("printf '\\e[<u'")
    }

    @Test func unicodeAndWideCharactersRender() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        app.command("printf 'caf\\xc3\\xa9 \\xe6\\x97\\xa5\\xe6\\x9c\\xac \\xf0\\x9f\\x8c\\x88 ok\\n'")
        #expect(await app.waitScreen("café 日本 🌈 ok"))
    }

    @Test func fullScreenProgramSurvivesReattach() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        app.command("printf '\\e[?1049h\\e[2J\\e[HFULL-SCREEN-APP'; sleep 60")
        #expect(await app.waitScreen("FULL-SCREEN-APP"))
        // Quit the app; the program keeps running. Reopen and it is still there.
        let service = app.daemonPID
        app.quitApp()
        try app.launch()
        #expect(app.daemonPID == service)
        #expect(await app.waitScreen("FULL-SCREEN-APP", in: shell))
        #expect(app.session(shell)?["runState"] as? String == "running")
    }

    @Test func textSizeShortcutsAndThemeCommand() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        let size = app.state["fontSize"] as? Double ?? 0
        app.key("+", "cmd")
        await app.wait("bigger") { app.state["fontSize"] as? Double == size + 1 }
        app.key("-", "cmd")
        app.key("-", "cmd")
        await app.wait("smaller") { app.state["fontSize"] as? Double == size - 1 }
        app.key("0", "cmd")
        await app.wait("reset") { app.state["fontSize"] as? Double == 13 }
        app.run("theme.Splashdown Light")
        await app.wait("theme") { app.string("theme") == "Splashdown Light" }
        // Settings are written in Ghostty's syntax.
        let config = try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)
        #expect(config.contains("theme = Splashdown Light"))
        #expect(config.contains("font-size = 13"))
        // The terminal keeps working after the change.
        app.command("echo still-$((1+1))")
        #expect(await app.waitScreen("still-2"))
    }

    /// Text Splashdown types for you (a prompt, a todo) is a bracketed paste only for a program that asked
    /// for one. Anything else would see the markers as typed text, so it gets the text as typed, with
    /// control characters taken out either way.
    @Test func pastingFollowsWhatTheProgramAskedFor() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        _ = try app.call(["cmd": "seed", "prompts": [["Two", "echo first-$((2+3))\necho sec\u{1}ond-$((3+4))\u{1b}\u{9b}"]]])
        func rows(_ text: String) -> Int { app.screen(shell).filter { $0.contains(text) }.count }

        // zsh's line editor asks for bracketed paste: both lines land in it and nothing runs.
        #expect(try app.call(["cmd": "promptDrop", "prompt": "Two", "session": shell])["ok"] as? Bool == true)
        #expect(await app.waitScreen("echo second-$((3+4))", in: shell))
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(rows("first-5") == 0 && rows("second-7") == 0)
        #expect(rows("200~") == 0 && rows("201~") == 0)
        #expect(app.state["unbracketedPastes"] as? Int == 0)
        app.key("c", "ctrl")

        // cat does not: the lines go as typed, and no markers show up as text. The terminal echoes both;
        // cat prints the first back at its line break, and the second once Return ends that line too.
        app.command("clear; cat")
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(try app.call(["cmd": "promptDrop", "prompt": "Two", "session": shell])["ok"] as? Bool == true)
        #expect(await app.wait("first line printed back, second typed") {
            rows("echo first-$((2+3))") >= 2 && rows("echo second-$((3+4))") >= 1
        })
        app.key("return")
        #expect(await app.wait("second line printed back") { rows("echo second-$((3+4))") >= 2 })
        #expect(rows("200~") == 0 && rows("201~") == 0)
        // Multi-line text there asks first; under test the question answers itself.
        #expect(app.state["unbracketedPastes"] as? Int == 1)
        app.key("c", "ctrl")
        await app.waitPrompt(shell)
    }

    /// A prompt drag that ended outside Splashdown leaves its marker behind. Other text dropped on a
    /// session afterwards must not be taken for that prompt.
    @Test func aStalePromptDragDoesNotTypeTheOldPrompt() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        _ = try app.call(["cmd": "seed", "prompts": [["Old", "echo old-prompt-$((1+1))"]]])
        let reply = try app.call(["cmd": "promptDrop", "prompt": "Old", "session": shell, "text": "some other text"])
        #expect(reply["ok"] as? Bool == false)
        #expect(reply["dragging"] as? Bool == false) // forgotten, so the next drop is not taken for it either
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(!app.screen(shell).contains { $0.contains("old-prompt") || $0.contains("some other text") })
        let prompts = app.state["prompts"] as? [[String: Any]] ?? []
        #expect(prompts.first { $0["title"] as? String == "Old" }?["uses"] as? Int == 0)
    }

    /// A program prints file paths as links. A click opens the file in the session's folder.
    @Test func aPathLinkOpensTheFileInTheSessionFolder() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "x".write(to: folder.appendingPathComponent("docs/STATUS.md"), atomically: true, encoding: .utf8)
        app.command("cd '\(folder.path)'")
        func target(_ link: String) -> String {
            (try? app.call(["cmd": "linkTarget", "session": shell, "link": link])["target"] as? String) ?? "?"
        }
        let file = URL(fileURLWithPath: folder.path + "/docs/STATUS.md").absoluteString
        #expect(await app.wait("the session's folder is known") { target("docs/STATUS.md") == file })
        #expect(target("/docs/STATUS.md") == file)
        #expect(target("docs/STATUS.md:3") == file)
        #expect(target("https://example.com/docs/STATUS.md") == "")
    }

    /// Terminals are drawn with Metal, as Ghostty does, and the setting switches them back to Core Graphics.
    @Test func terminalsAreDrawnOnTheGPUAndTheSettingTurnsItOff() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let name = await app.newShell()
        // The pipeline itself draws real pixels on this Mac.
        let check = try app.call(["cmd": "gpuCheck"])
        #expect(check["ok"] as? Bool == true, "Metal check: \(check)")
        await app.wait("drawn with Metal") { app.session(name)?["gpu"] as? Bool == true }
        app.command("echo gpu-$((40+2))")
        #expect(await app.waitScreen("gpu-42", in: name, timeout: 5))

        _ = try app.call(["cmd": "settings", "tab": "general"])
        await app.click("setting.gpu") {
            (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8))?.contains("gpu-rendering = false") == true
        }
        _ = try app.call(["cmd": "closeSettings"])
        await app.wait("drawn with Core Graphics") { app.session(name)?["gpu"] as? Bool == false }
        app.command("echo cpu-$((40+3))")
        #expect(await app.waitScreen("cpu-43", in: name, timeout: 5))
    }
}
