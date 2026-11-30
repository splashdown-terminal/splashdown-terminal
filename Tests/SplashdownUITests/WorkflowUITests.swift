import Foundation
import Testing

private extension AppDriver {
    /// The highest `tick-N` a session shows.
    func lastTick(_ name: String) -> Int {
        screen(name).compactMap { line in line.range(of: "tick-").flatMap { Int(line[$0.upperBound...].prefix { $0.isNumber }) } }.max() ?? 0
    }
    var controls: Set<String> { Set(((try? call(["cmd": "ids"]))?["ids"] as? [String: Any] ?? [:]).keys) }
}

@Suite struct WorkflowUITests {
    // MARK: Contexts

    @Test func contextsAreSeparateAndKeepRunning() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let counter = await app.newShell()
        app.command("i=0; while sleep 0.1; do i=$((i+1)); echo tick-$i; done")
        #expect(await app.waitScreen("tick-1"))
        let leftAt = app.lastTick(counter)

        // New context from the keyboard: ⇧⌘N, type a name, Return.
        app.key("n", "cmd", "shift")
        await app.wait("context dialog") { app.string("sheet") == "context-new" }
        await app.waitTextField()
        app.type("Hotfix")
        app.enter()
        await app.wait("context created") { app.string("activeContext") == "Hotfix" && app.string("sheet").isEmpty }
        #expect(app.string("focusedName").isEmpty) // an empty context shows no session
        let inContext = await app.newShell()
        app.command("echo context-is-$SPLASHDOWN_CONTEXT")
        #expect(await app.waitScreen("context-is-Hotfix"))

        // Switch back with ⌃1: the loop in the first context never stopped.
        app.key("1", "ctrl")
        await app.wait("first context") { app.string("activeContext") == "Main" && app.string("focusedName") == counter }
        // Ticks printed while the other context was shown prove it; no need to wait for a fixed count.
        await app.wait("ticks while away") { app.lastTick(counter) > leftAt + 2 }
        app.key("tab", "ctrl")
        await app.wait("next context") { app.string("activeContext") == "Hotfix" && app.string("keyboardSession") == inContext }

        // Deleting a context asks first, then closes its sessions.
        app.run("context.delete")
        await app.waitDialog("delete-context")
        app.key("escape")
        await app.wait("cancelled") { app.string("sheet").isEmpty }
        #expect((app.state["contexts"] as? [[String: Any]])?.count == 2)
        app.run("context.delete")
        await app.waitDialog("delete-context")
        app.enter()
        await app.wait("deleted") { (app.state["contexts"] as? [[String: Any]])?.count == 1 }
        #expect(app.string("activeContext") == "Main")
        #expect(!app.sessionNames.contains(inContext) || app.sessionNames.filter { $0 == inContext }.count == 1)
    }

    // MARK: Search

    @Test func searchEverythingFindsSessionsOutputCommandsAndPrompts() async throws {
        // A prompt typed to Claude last week, as Claude Code records it.
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        let claude = home.appendingPathComponent("userhome/.claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let line = #"{"display":"refactor the retry logic in payments","project":"/work/payments","sessionId":"abc","timestamp":1795000000000}"#
        try (line + "\n").write(to: claude.appendingPathComponent("history.jsonl"), atomically: true, encoding: .utf8)

        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        let first = await app.newShell()
        app.command("echo zebra-$((4700+11))")
        #expect(await app.waitScreen("zebra-4711"))
        let second = await app.newShell()
        #expect(app.string("focusedName") == second)

        // Shift twice opens search with the keyboard in the field; Escape closes it.
        app.doubleShift()
        await app.wait("search open") { app.bool("showSearch") }
        await app.waitTextField()
        app.key("escape")
        await app.wait("search closed") { !app.bool("showSearch") && app.string("keyboardSession") == second }

        // Find a session by a few letters of its name and jump to it.
        app.key("p", "cmd")
        await app.wait("search open") { app.bool("showSearch") }
        await app.waitTextField()
        app.type(first)
        await app.wait("best match is listed first") { (app.state["searchTitles"] as? [String])?.first == first }
        app.enter()
        await app.wait("jumped to session") { app.string("focusedName") == first && !app.bool("showSearch") }

        // Find text that only exists in another session's output.
        app.key("p", "cmd")
        await app.wait("search open") { app.bool("showSearch") }
        await app.waitTextField()
        app.key("tab") // All → Sessions
        await app.wait("category") { app.string("searchCategory") == "sessions" }
        app.key("tab", "shift")
        await app.wait("category back") { app.string("searchCategory") == "all" }
        app.key("escape")
        await app.wait("closed") { !app.bool("showSearch") }
        app.key("2", "cmd")
        await app.wait("second") { app.string("focusedName") == second }
        _ = try app.call(["cmd": "search", "category": "output"])
        await app.wait("search open") { app.bool("showSearch") && app.string("searchCategory") == "output" }
        await app.waitTextField()
        // The list follows every keystroke: first everything, then only what matches.
        app.type("zebra-")
        await app.wait("list narrows") { (app.state["searchTitles"] as? [String])?.allSatisfy { $0.contains("zebra-") } == true && (app.state["searchTitles"] as? [String])?.isEmpty == false }
        app.type("4711")
        // The palette waits briefly before asking the service; Return only once the answer is listed.
        await app.wait("list narrows further") { (app.state["searchTitles"] as? [String])?.allSatisfy { $0.contains("zebra-4711") } == true && (app.state["searchTitles"] as? [String])?.isEmpty == false }
        app.enter()
        await app.wait("jumped to output") { app.string("focusedName") == first && !app.bool("showSearch") }

        // Run a command by name.
        let before = app.sessions.count
        _ = try app.call(["cmd": "search", "category": "commands"])
        await app.wait("search open") { app.bool("showSearch") }
        await app.waitTextField()
        app.type("split right")
        app.enter()
        await app.wait("command ran") { app.sessions.count == before + 1 }

        // Prompts typed to agents are searchable, including Claude Code's own history.
        let results = try app.call(["cmd": "searchResults", "query": "retry logic", "category": "prompts"])["results"] as? [[String: Any]] ?? []
        #expect(results.first?["title"] as? String == "refactor the retry logic in payments")
        #expect((results.first?["subtitle"] as? String)?.contains("payments") == true)
        // Loose letters do not match unrelated things.
        let none = try app.call(["cmd": "searchResults", "query": "qzxv", "category": "all"])["results"] as? [[String: Any]] ?? []
        #expect(none.isEmpty)
    }

    // MARK: Agents and the Inbox

    @Test func inboxCollectsAgentQuestionsAndAnswersThem() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        let agent = AppDriver.demoAgent
        _ = app.ctl("new", "--agent", "codex", "--name", "payments", "--", "STEP=0 '\(agent)' permission")
        _ = app.ctl("new", "--agent", "gemini", "--name", "migrations", "--", "STEP=0 '\(agent)' question")
        await app.wait("both agents waiting") { app.actions.filter { ["permission", "question"].contains($0["kind"] as? String ?? "") }.count == 2 }

        await app.wait("choices read from the screen") {
            (app.actions.first { $0["kind"] as? String == "permission" }?["options"] as? [String])?.count == 3
        }
        let permission = try #require(app.actions.first { $0["kind"] as? String == "permission" })
        #expect(permission["detail"] as? String == "npm test -- payments/retry")
        #expect((permission["options"] as? [String])?.first == "Yes")
        #expect((permission["options"] as? [String])?.count == 3)
        #expect(app.session("payments")?["agentState"] as? String == "waiting")

        // Open the list and answer both without visiting either session.
        app.key("a", "cmd", "shift")
        await app.wait("panel") { app.string("panel") == "actions" }
        await app.click("option.payments.1")
        await app.wait("permission answered") { app.session("payments")?["agentState"] as? String == "done" }
        #expect(app.serviceScreen("payments").contains { $0.contains("Answer: 1") })
        await app.click("option.migrations.2")
        await app.wait("question answered") { app.session("migrations")?["agentState"] as? String == "done" }
        await app.wait("finished items") { app.actions.filter { $0["kind"] as? String == "finished" }.count == 2 }
        #expect(app.actions.allSatisfy { $0["kind"] as? String == "finished" })

        // Follow up from the card: the text is typed into that agent and submitted.
        await app.click("reply.payments")
        app.type("add tests")
        app.enter()
        await app.wait("follow-up ran") { (app.session("payments")?["agentMessage"] as? String)?.contains("Finished: add tests") == true }
        // The row's second line no longer repeats the state; the third line and the symbol say it.
        #expect((app.session("payments")?["subtitle"] as? String)?.contains("Finished") == false)

        // Looking at a session clears its "finished" item; the rest can be cleared at once.
        await app.click("open.migrations")
        await app.wait("opened") { app.string("focusedName") == "migrations" }
        await app.wait("reviewed") { !app.actions.contains { ($0["session"] as? String) == app.sessionID("migrations") } }
        await app.click("actions.clear")
        await app.wait("cleared") { app.actions.isEmpty }
        // The agent's own screen shows the answers that were sent.
        #expect(app.serviceScreen("migrations").contains { $0.contains("Using option 2") })
    }

    // MARK: Aliases and environment

    @Test func aliasesAndVariablesApplyToOpenShellsWithoutRestart() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()

        _ = try app.call(["cmd": "settings", "tab": "aliases"])
        await app.click("editor.add") { app.settingsTyping }
        app.type("hej")
        app.key("tab")
        app.type("echo hej fran splashdown")
        app.key("return")
        await app.wait("alias saved") { (app.state["zshrcAliases"] as? [[String: Any]])?.first?["value"] as? String == "echo hej fran splashdown" }

        _ = try app.call(["cmd": "settings", "tab": "environment"])
        // The filter field has the keyboard after switching page; wait for the new row to take it.
        await app.click("section.add.global") { app.settingsTyping }
        app.type("STAGE")
        app.key("tab")
        app.type("dev")
        app.key("return")
        await app.wait("variable saved") { (app.state["zshrcEnv"] as? [[String: Any]])?.first?["value"] as? String == "dev" }
        // Sent to the service (it waits a moment after the last change) and written for open shells.
        await app.wait("in the shells' file") {
            let dir = app.stateDir.appendingPathComponent("vars")
            return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).contains { name in
                name.hasSuffix(".sh") && (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8))?.contains("_splashdown_zb STAGE dev") == true
            }
        }
        _ = try app.call(["cmd": "closeSettings"])

        // The shell was opened before any of this existed; its next prompt picks both up.
        await app.wait("keyboard back") { app.string("keyboardSession") == shell }
        app.enter()
        app.command("hej; echo stage=$STAGE")
        #expect(await app.waitScreen("hej fran splashdown"))
        #expect(await app.waitScreen("stage=dev"))
        // A new shell has them from the start.
        _ = await app.newShell()
        app.command("hej && echo again-$STAGE")
        #expect(await app.waitScreen("again-dev"))
    }

    // MARK: Services

    @Test func serviceCreatedFromTheDialogReportsPortAndFailure() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        let port = 20_000 + Int.random(in: 0..<20_000)

        // ⌘N, type the command, Return.
        app.key("n", "cmd")
        await app.wait("dialog") { app.string("sheet").hasPrefix("new-service") }
        await app.waitTextField()
        app.type("echo listening on http://localhost:\(port); nc -lk 127.0.0.1 \(port)")
        app.enter()
        await app.wait("service running") { app.sessions.contains { $0["kind"] as? String == "service" && $0["runState"] as? String == "running" } }
        let name = app.string("focusedName")
        #expect(app.string("sheet").isEmpty)
        // The port was read from the output and is checked for real.
        await app.wait("port up", timeout: 15) { (app.session(name)?["subtitle"] as? String)?.contains(":\(port) up") == true }

        // A service that dies shows up in the Inbox with a Restart button.
        _ = app.ctl("new", "--kind", "service", "--name", "worker", "--", "echo worker-start-$$; sleep 0.1; exit 3")
        await app.wait("failed item") { app.actions.contains { $0["kind"] as? String == "failed" } }
        #expect(app.session("worker")?["exitCode"] as? Int == 3)
        app.key("a", "cmd", "shift")
        await app.click("option.worker.1")
        await app.wait("restarted") { app.serviceScreen("worker").filter { $0.contains("worker-start-") }.count == 2 }
    }

    // MARK: Restarts

    @Test func everythingComesBackAfterACrash() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let first = await app.newShell()
        app.command("cd /usr/share && echo before-crash-$((40+2))")
        #expect(await app.waitScreen("before-crash-42"))
        app.key("d", "cmd")
        await app.wait("split") { (app.state["panes"] as? [String])?.count == 2 }
        let second = app.string("focusedName")
        await app.waitPrompt(second)
        app.command("echo second-$((1+1))")
        #expect(await app.waitScreen("second-2", in: second))
        _ = app.ctl("new", "--kind", "service", "--name", "ticker", "--", "while true; do date +tick-%S; sleep 0.2; done")
        await app.wait("service") { app.session("ticker")?["runState"] as? String == "running" }
        await app.wait("cwd saved") { app.session(first)?["cwd"] as? String == "/usr/share" }
        // The service writes its state to disk a moment after a change; crash only once it has.
        await app.wait("state on disk") {
            let read = { (name: String) in (try? String(contentsOf: app.stateDir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
            return read("workspace.json").contains("ticker") && read("runtime.json").replacingOccurrences(of: "\\/", with: "/").contains("/usr/share")
        }

        app.crash() // SIGKILL to app and service: nothing gets a chance to clean up
        try app.launch()

        await app.wait("sessions back") { app.sessions.count == 3 && app.sessions.allSatisfy { $0["runState"] as? String == "running" } }
        #expect((app.state["panes"] as? [String])?.count == 2) // same layout
        #expect(app.session(first)?["cwd"] as? String == "/usr/share") // same folder
        #expect(await app.waitScreen("before-crash-42", in: first)) // scrollback is back
        #expect(await app.waitScreen("restored", in: first))
        #expect(await app.waitScreen("second-2", in: second))
        // The shells work, and the service restarted by itself.
        await app.select(first)
        app.command("pwd && echo alive-$((5+5))")
        #expect(await app.waitScreen("alive-10"))
        await app.wait("ticker runs") { app.session("ticker")?["runState"] as? String == "running" }
    }

    @Test func renameCloseAndConfirm() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        app.run("session.rename")
        await app.waitTextField()
        // The old name is selected, so typing replaces it.
        app.type("api shell")
        app.enter()
        await app.wait("renamed") { app.sessionNames == ["api shell"] }
        await app.wait("keyboard back") { app.string("keyboardSession") == "api shell" }
        #expect(shell != "api shell")

        // Closing a busy session asks; Escape keeps it, Return closes it.
        app.command("sleep 300")
        await app.wait("busy") { (app.session("api shell")?["subtitle"] as? String)?.contains("sleep 300") == true }
        app.key("w", "cmd", "shift")
        await app.waitDialog("close-")
        app.type("x") // typing while the dialog is open must not reach the terminal
        app.key("escape")
        await app.wait("kept") { app.string("sheet").isEmpty && app.sessions.count == 1 }
        #expect(!app.screen().contains { $0.hasSuffix("x") && !$0.contains("sleep") })
        app.key("w", "cmd", "shift")
        await app.waitDialog("close-")
        app.enter()
        await app.wait("closed") { app.sessions.isEmpty }
        // An idle shell closes straight away, and typing `exit` closes it too.
        _ = await app.newShell()
        app.command("exit")
        await app.wait("exit closes") { app.sessions.isEmpty }
    }

    // MARK: Every screen opens

    // Jumping to the agent that needs me (⇧⌘U) needs the same start, a shell and an agent waiting, so it
    // is checked at the end here instead of in an app of its own.
    @Test func everyPanelDialogAndSettingsPageOpensAndThenTheAgentThatNeedsMeIsOneKeyAway() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        _ = app.ctl("new", "--agent", "claude", "--name", "agent", "--", "STEP=0 '\(AppDriver.demoAgent)' question")
        await app.wait("agent waiting") { app.session("agent")?["agentState"] as? String == "waiting" }

        // Appearance and Shortcuts (the slowest pages to draw) are opened and used by
        // LookUITests.theWindowIsReadAsTextAndControlsHaveFrames and KeysUITests.settingsRecordsResetsAndWarnsAboutConflicts,
        // Aliases and Environment by aliasesAndVariablesApplyToOpenShellsWithoutRestart above.
        for tab in ["general", "about"] {
            _ = try app.call(["cmd": "settings", "tab": tab])
            await app.wait("settings \(tab)") { app.string("settingsTab") == tab && (app.state["settingsWindow"] as? Int ?? 0) != 0 }
        }
        _ = try app.call(["cmd": "closeSettings"])

        app.key("o", "cmd", "shift")
        // Its card for the agent is drawn, not just the switch flipped.
        await app.wait("overview") { app.bool("showOverview") && app.controls.contains("overview.agent") }
        app.key("o", "cmd", "shift")
        await app.wait("overview closed") { !app.bool("showOverview") }

        app.key("a", "cmd", "shift")
        await app.wait("actions") { app.string("panel") == "actions" }
        await app.click("peek.agent")
        app.key("t", "cmd", "shift")
        await app.wait("todos") { app.string("panel") == "todos" }
        // Closing the panel gives the keyboard back to the terminal. (Adding, checking and clearing
        // todos: MoreUITests.todosAreEditedHandedToAnAgentAndCleared; todos in search: SearchConfigTests.buildsItemsForEverything.)
        app.key("t", "cmd", "shift")
        await app.wait("todos closed") { app.string("panel").isEmpty && app.bool("firstResponderIsTerminal") }

        // New Service and New Context are opened and used by tests above; Edit Context and Edit Session by
        // MoreUITests.sessionsMoveBetweenContextsAndReorderAndTheContextSwitcherAndNewMenuWork and MoreUITests.everythingThatLooksClickableIs.
        for (command, sheet) in [("new.portforward", "new-portForward"), ("new.tool", "new-tool")] {
            app.run(command)
            await app.wait("sheet \(sheet)") { app.string("sheet").hasPrefix(sheet) }
            app.key("escape")
            await app.wait("sheet closed") { app.string("sheet").isEmpty }
        }

        for category in ["all", "sessions", "prompts", "output", "commands", "actions", "todos", "settings"] {
            _ = try app.call(["cmd": "search", "category": category])
            await app.wait("search \(category)") { app.bool("showSearch") && app.string("searchCategory") == category }
        }
        app.key("escape")

        app.key("s", "cmd", "ctrl")
        await app.wait("sidebar hidden") { !app.bool("sidebar") }
        app.key("s", "cmd", "ctrl")
        await app.wait("sidebar shown") { app.bool("sidebar") }
        for theme in ["Splashdown Light", "Tokyo Night", "Splashdown Dark"] {
            app.run("theme.\(theme)")
            await app.wait("theme \(theme)") { app.string("theme") == theme }
        }
        // After all of that the keyboard still lands in a terminal: ⇧⌘U goes to the waiting agent,
        // and it is answered in place, exactly as in any terminal.
        #expect(app.string("focusedName") == shell)
        app.key("u", "cmd", "shift")
        await app.wait("jumped") { app.string("focusedName") == "agent" && app.string("keyboardSession") == "agent" }
        app.type("1")
        await app.wait("answered") { app.session("agent")?["agentState"] as? String != "waiting" }
    }
}
