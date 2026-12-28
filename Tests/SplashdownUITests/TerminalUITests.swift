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
            // Ask the shell for its size until its answer matches the pane's; a size still on its way
            // is asked again instead of waited out with a fixed pause.
            var view = size(name)
            var said = "nothing"
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline {
                step += 1
                let tag = "sz\(step)"
                view = size(name)
                guard view.cols > 0 else { try? await Task.sleep(nanoseconds: 25_000_000); continue }
                app.command("clear; echo \(tag)=$(stty size | tr ' ' x)=")
                let answer = Date().addingTimeInterval(2)
                var line: String?
                while Date() < answer, line == nil {
                    line = app.screen(name).first { $0.hasPrefix(tag + "=") }
                    if line == nil { try? await Task.sleep(nanoseconds: 25_000_000) }
                }
                said = line ?? "nothing"
                view = size(name)
                if line?.contains("\(tag)=\(view.rows)x\(view.cols)=") == true { return }
            }
            Issue.record("after \(what): the pane is \(view.cols)x\(view.rows) but the shell says \(said)")
        }

        await agrees(first, "opening")
        let wide = size(first).cols

        app.run("panel.tokens")
        await app.wait("panel open") { app.string("panel") == "tokens" && size(first).cols < wide }
        await agrees(first, "opening a side panel")

        // A session created while the panel is open starts at the narrow width.
        let second = await app.newShell()
        await agrees(second, "creating a session beside a panel")

        // Closing the panel is checked below with a program running, "closing the panel beside an agent".
        app.run("panel.tokens")
        await app.wait("panel closed") { app.string("panel").isEmpty && size(second).cols == wide }

        // The first session was hidden while the pane changed width; it catches up when shown.
        await app.select(first)
        await app.wait("keyboard") { app.string("keyboardSession") == first }
        await agrees(first, "coming back to a session that was hidden")

        // Agents: a program that keeps printing the size it has been told.
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nwhile true; do echo \"tty=$(stty size | tr ' ' x)=\"; sleep 0.05; done\n".write(to: fake, atomically: true, encoding: .utf8)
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
        // Opening the panel beside a running program is the shell's "opening a side panel" above,
        // and the agent's start beside an open panel.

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

    /// The border between two panes stays under the pointer the whole way, however many moves the
    /// drag is made of, sideways and up and down (a SwiftUI gesture lost the pointer to the terminals,
    /// and each move once added the whole distance so far, so the border ran ahead).
    @Test func theBorderBetweenPanesFollowsThePointer() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let a = await app.newShell()
        let b = await app.newShell()
        let c = await app.newShell()
        _ = try app.call(["cmd": "layout", "tree": ["h", a, ["v", b, c]]])
        await app.wait("three panes") { app.string("layoutTree") == "h(\(a),v(\(b),\(c)))" }
        func place(_ id: String) -> [Double]? { (try? app.call(["cmd": "ids"])["ids"] as? [String: [Double]])?[id] }
        func ratios() -> [Double] { app.state["layoutRatios"] as? [Double] ?? [] }
        var side: [Double]?, middle: [Double]?
        await app.wait("borders") { side = place("pane.split.root"); middle = place("pane.split.2"); return side != nil && middle != nil }
        guard let side, let middle else { return }

        await app.drag("pane.split.root", by: 120, steps: 8) {
            guard let x = place("pane.split.root")?[0], let ratio = ratios().first else { return false }
            return abs(x - (side[0] + 120)) <= 2 && ratio > 0.5
        }
        await app.drag("pane.split.root", by: -200, steps: 10) {
            guard let x = place("pane.split.root")?[0], let ratio = ratios().first else { return false }
            return abs(x - (side[0] - 80)) <= 2 && ratio < 0.5
        }
        // The border between the two panes on the right, downwards.
        await app.drag("pane.split.2", by: 0, dy: 90, steps: 6) {
            guard let y = place("pane.split.2")?[1], ratios().count == 2 else { return false }
            return abs(y - (middle[1] + 90)) <= 2 && ratios()[1] > 0.5
        }
    }

    /// Single shows the selected session alone and keeps the panes; Multi shows them, and a session
    /// dropped on a pane's side goes beside it there.
    @Test func singleShowsOneSessionAndMultiArrangesThemByDropping() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let a = await app.newShell()
        let b = await app.newShell()
        let c = await app.newShell()
        #expect(app.string("layoutMode") == "single")
        #expect(app.string("layoutTree") == c)

        // The bar from the left: Single, Multi, Overview, Prompt Manager, Dictate, Improve, …, Search.
        let ids = try app.call(["cmd": "ids"])["ids"] as? [String: [Double]] ?? [:]
        let order = ["toolbar.single", "toolbar.multi", "toolbar.overview", "toolbar.prompts", "toolbar.dictate", "toolbar.improve", "toolbar.search"]
        let xs = order.compactMap { ids[$0]?[0] }
        #expect(xs.count == order.count, "missing: \(order.filter { ids[$0] == nil })")
        #expect(xs == xs.sorted(), "\(zip(order, xs).map { "\($0) \(Int($1))" })")

        await app.click("toolbar.multi") { app.string("layoutMode") == "multi" }
        func drop(_ session: String, _ edge: String, of onto: String) throws -> Bool {
            try app.call(["cmd": "sessionDrop", "session": session, "onto": onto, "edge": edge])["ok"] as? Bool ?? false
        }
        #expect(try drop(a, "right", of: c))
        #expect(try drop(b, "bottom", of: a))
        await app.wait("arranged") { app.string("layoutTree") == "h(\(c),v(\(a),\(b)))" && app.string("focusedName") == b }
        // Typing goes to the session just dropped.
        await app.waitPrompt(b)
        app.command("echo dropped-$((40+2))")
        #expect(await app.waitScreen("dropped-42", in: b))
        // A pane moved by its title: its old place closes. Onto the middle of another, the two change places.
        #expect(try drop(c, "top", of: b))
        await app.wait("moved") { app.string("layoutTree") == "v(\(a),v(\(c),\(b)))" }
        #expect(try drop(a, "center", of: b))
        await app.wait("swapped") { app.string("layoutTree") == "v(\(b),v(\(c),\(a)))" }
        #expect(try !drop(a, "left", of: a))

        // Single shows only the selected session; going through other sessions there does not undo
        // the arrangement made in Multi.
        await app.click("toolbar.single") { app.string("layoutMode") == "single" }
        let d = await app.newShell()
        await app.click("session.\(c)") { app.string("focusedName") == c }
        await app.click("session.\(d)") { app.string("focusedName") == d }
        await app.click("toolbar.multi") { app.string("layoutMode") == "multi" && app.string("layoutTree") == "v(\(b),v(\(c),\(a)))" }

        // A split made in Single is shown: ⌘D switches to Multi.
        await app.click("toolbar.single") { app.string("layoutMode") == "single" }
        app.key("d", "cmd")
        await app.wait("split shows") { app.string("layoutMode") == "multi" && (app.state["panes"] as? [String])?.count == 4 }
        #expect(app.sessionNames.contains(d))
    }

    /// One app for both: the second part needs sessions, and the first makes one.
    @Test func aTypedCommandRunsAndNumberAndArrowShortcutsSwitchSessions() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        #expect(app.sessions.isEmpty)
        let a = await app.newShell()
        app.command("echo splashdown-$((6*7))")
        #expect(await app.waitScreen("splashdown-42"))
        // Sidebar subtitle and toolbar follow the shell's directory and last command.
        app.command("cd /usr/share")
        await app.wait("cwd shown") { app.session(a)?["cwd"] as? String == "/usr/share" }
        #expect((app.session(a)?["subtitle"] as? String)?.contains("share") == true)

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
    /// And a prompt drag that ended outside Splashdown leaves its marker behind: other text dropped on a
    /// session afterwards must not be taken for that prompt.
    @Test func pastingFollowsWhatTheProgramAskedForAndAStaleDragTypesNothing() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        _ = try app.call(["cmd": "seed", "prompts": [["Two", "echo first-$((2+3))\necho sec\u{1}ond-$((3+4))\u{1b}\u{9b}"],
                                                    ["Old", "echo old-prompt-$((1+1))"]]])
        func rows(_ text: String) -> Int { app.screen(shell).filter { $0.contains(text) }.count }

        // The stale drag: refused and forgotten, so the next drop is not taken for it either. Whether
        // it typed anything is checked below, once the shell has run a later command.
        let stale = try app.call(["cmd": "promptDrop", "prompt": "Old", "session": shell, "text": "some other text"])
        #expect(stale["ok"] as? Bool == false)
        #expect(stale["dragging"] as? Bool == false)

        // zsh's line editor asks for bracketed paste: both lines land in it and nothing runs.
        #expect(try app.call(["cmd": "promptDrop", "prompt": "Two", "session": shell])["ok"] as? Bool == true)
        #expect(await app.waitScreen("echo second-$((3+4))", in: shell))
        #expect(rows("200~") == 0 && rows("201~") == 0)
        #expect(app.state["unbracketedPastes"] as? Int == 0)
        app.key("c", "ctrl")
        // The shell runs commands in order, so had a pasted line run, its output would be in before this.
        app.command("echo after-$((1+1))")
        #expect(await app.waitScreen("after-2", in: shell))
        #expect(rows("first-5") == 0 && rows("second-7") == 0)
        #expect(rows("old-prompt") == 0 && rows("some other text") == 0)
        let prompts = app.state["prompts"] as? [[String: Any]] ?? []
        #expect(prompts.first { $0["title"] as? String == "Old" }?["uses"] as? Int == 0)

        // cat does not: the lines go as typed, and no markers show up as text. The terminal echoes both;
        // cat prints the first back at its line break, and the second once Return ends that line too.
        // Once cat-2 shows, zsh has already switched bracketed paste off on its way to running cat.
        app.command("clear; echo cat-$((1+1)); cat")
        #expect(await app.waitScreen("cat-2", in: shell))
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
