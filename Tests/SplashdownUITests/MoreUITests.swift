import Foundation
import Testing
import SplashdownCore
import SplashdownDaemonKit

@Suite struct MoreUITests {
    @Test func toolbarButtonsDropTheirLabelsWhenTheWindowIsNarrowAndNeverOverlap() async throws {
        // The widths below are for these seven buttons (Skills hidden), measured with the names of 2026-11-29
        // (Inbox and Usage are shorter than Action List and Token Stats were): the labels go between 1128 and
        // 1120 pt, and between 1152 and 1144 pt once the Inbox shows a count.
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        // The widths below were measured with these seven buttons; Single, Multi, Skills and Improve are left out.
        try "toolbar-hidden = single,multi,skills,improve\n".write(to: home.appendingPathComponent("state/config"), atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        _ = await app.newShell()
        // In the bar's order (2026-12-28); Inbox and Usage are the fourth and fifth.
        let order = ["overview", "prompts", "dictate", "actions", "tokens", "todos", "search"]
        func places() -> [Double] {
            let ids = (try? app.call(["cmd": "ids"])["ids"] as? [String: [Double]]) ?? [:]
            return order.compactMap { ids["toolbar.\($0)"]?.first }
        }
        /// Labelled buttons sit far apart, icon-only ones close together; either way in order, left to right.
        func settled(labels: Bool) -> Bool {
            let x = places()
            guard x.count == order.count, zip(x, x.dropFirst()).allSatisfy({ $1 - $0 >= 30 }) else { return false }
            // Measured: 81 pt from Inbox to Usage with labels (93 with a count), 37.5 without (49.5 with a count).
            return labels ? x[4] - x[3] > 70 : x[4] - x[3] < 60
        }
        // Wide, narrow, just under and just over the width where the labels go (the window opens at
        // 1320 pt, wide enough for them), ending at 1136 for the count below.
        var shot = 0
        #expect(await app.wait("toolbar as opened") { settled(labels: true) })
        for (width, labels) in [(1000.0, false), (1100.0, false), (1136.0, true)] {
            try app.call(["cmd": "resize", "width": width, "height": 700.0])
            #expect(await app.wait("toolbar at \(Int(width))") { settled(labels: labels) })
            if let dir = ProcessInfo.processInfo.environment["TB_SHOTS"] { shot += 1; try app.call(["cmd": "snapshot", "path": "\(dir)/\(shot)-\(Int(width)).png"]) }
        }
        // Something to see to: the count beside Inbox takes the room the labels had.
        _ = app.ctl("notify", "Build finished")
        #expect(await app.wait("icons once the count shows") { settled(labels: false) })
        // With the sidebar hidden there is room again.
        await app.click("sidebar.hide") { !app.bool("sidebar") }
        #expect(await app.wait("labels with the sidebar hidden") { settled(labels: true) })
        if let dir = ProcessInfo.processInfo.environment["TB_SHOTS"] { try app.call(["cmd": "snapshot", "path": "\(dir)/9-hidden.png"]) }
    }

    @Test func todosAreEditedHandedToAnAgentAndCleared() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        // The agent gets to work while the todos are written; it is waited for only when it is needed.
        _ = app.ctl("new", "--agent", "claude", "--name", "helper", "--", "STEP=0.05 '\(AppDriver.demoAgent)' finish")

        app.key("t", "cmd", "shift")
        await app.wait("todos") { app.string("panel") == "todos" }
        await app.waitTextField()
        app.type("add retry tests")
        app.enter()
        app.type("second thing")
        app.enter()
        await app.wait("added") { (app.state["todos"] as? [[String: Any]])?.count == 2 }

        // Open the todo, change its title, save.
        await app.click("todo.row.add retry tests")
        // Not just any field: the one for new todos has had the keyboard all along.
        await app.click("todo.title") { (try? app.call(["cmd": "focusedText"]))?["text"] as? String == "add retry tests" }
        app.type(" please")
        await app.click("todo.save") { (app.state["todos"] as? [[String: Any]])?.contains { $0["title"] as? String == "add retry tests please" } == true }

        // Hand it to the agent: it is pasted into the agent's prompt, not submitted.
        await app.wait("agent idle") { app.session("helper")?["agentState"] as? String == "done" }
        await app.click("todo.row.add retry tests please")
        await app.click("todo.hand") { app.string("focusedName") == "helper" && app.string("panel").isEmpty }
        await app.wait("keyboard in agent") { app.string("keyboardSession") == "helper" }
        #expect(await app.waitScreen("add retry tests please", in: "helper"))
        #expect(!app.screen("helper").contains { $0.contains("Working on") })
        app.enter()
        #expect(await app.waitScreen("Working on: add retry tests please", in: "helper"))

        // Check one off, look at the done list, clear it.
        app.key("t", "cmd", "shift")
        await app.wait("todos") { app.string("panel") == "todos" }
        await app.click("todo.toggle.second thing") {
            (app.state["todos"] as? [[String: Any]])?.first { $0["title"] as? String == "second thing" }?["done"] as? Bool == true
        }
        await app.click("todo.showdone")
        await app.click("todo.cleardone") { (app.state["todos"] as? [[String: Any]])?.count == 1 }
        // Delete the last one from its expanded row.
        await app.click("todo.row.add retry tests please")
        await app.click("todo.delete") { (app.state["todos"] as? [[String: Any]])?.isEmpty == true }
    }

    /// One app for both halves (they start the same way): sessions reordered and moved to another
    /// context, then the context switcher and the New… menu.
    @Test func sessionsMoveBetweenContextsAndReorderAndTheContextSwitcherAndNewMenuWork() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let a = await app.newShell()
        let b = await app.newShell()
        let c = await app.newShell()
        #expect(app.sessionNames == [a, b, c])
        // Keyboard users reorder with commands; the mouse drags rows.
        app.run("session.moveup")
        await app.wait("moved up") { app.sessionNames == [a, c, b] }
        app.run("session.moveup")
        await app.wait("moved up again") { app.sessionNames == [c, a, b] }
        app.run("session.moveup") // already first: nothing happens
        app.run("session.movedown")
        await app.wait("moved down") { app.sessionNames == [a, c, b] }

        // Clearing the scrollback empties the view but the shell lives on.
        app.command("echo will-be-cleared-$((1+1))")
        #expect(await app.waitScreen("will-be-cleared-2"))
        app.key("k", "cmd")
        await app.wait("cleared") { !app.screen().contains { $0.contains("will-be-cleared-2") } }
        app.command("echo still-here-$((2+2))")
        #expect(await app.waitScreen("still-here-4"))

        // Move the running session to another context; it keeps running there.
        app.key("n", "cmd", "shift")
        await app.wait("dialog") { app.string("sheet") == "context-new" }
        await app.waitTextField()
        app.type("Second")
        app.enter()
        await app.wait("context") { app.string("activeContext") == "Second" }
        app.key("1", "ctrl")
        await app.wait("back") { app.string("activeContext") == "Main" && app.string("focusedName") == c }
        app.run("session.move.Second")
        await app.wait("moved to context") {
            let contexts = app.state["contexts"] as? [[String: Any]] ?? []
            let second = contexts.first { $0["name"] as? String == "Second" }?["id"] as? String
            return app.sessions.first { $0["name"] as? String == c }?["context"] as? String == second
        }
        app.key("2", "ctrl")
        await app.wait("there") { app.string("activeContext") == "Second" && app.string("focusedName") == c }
        // The menu bar has no Go menu, and the Context menu lists the contexts that exist, by name.
        #expect(app.state["menus"] as? [String] == ["Splashdown", "Session", "Context (Workspace)", "Edit", "View", "Window", "Help"])
        #expect(app.state["contextMenu"] as? [String] == ["New Context…", "Edit Context…", "-", "Next Context", "Previous Context", "-", "Main", "✓ Second"])
        #expect(await app.waitScreen("still-here-4", in: c))
        // Nothing waiting: jumping to "the next session that needs me" says so.
        app.key("u", "cmd", "shift")
        await app.wait("toast") { app.string("toast").contains("Nothing needs you") }

        // The context switcher and the New… menu.
        app.key("n", "cmd", "shift")
        await app.wait("dialog") { app.string("sheet") == "context-new" }
        await app.waitTextField()
        app.type("Other")
        app.enter()
        await app.wait("context") { app.string("activeContext") == "Other" }

        // The switcher lists contexts; clicking one switches to it.
        await app.click("context.switcher")
        await app.click("context.row.Main") { app.string("activeContext") == "Main" }
        // …and it creates and edits contexts.
        await app.click("context.switcher")
        await app.click("context.new") { app.string("sheet") == "context-new" }
        app.key("escape")
        await app.wait("closed") { app.string("sheet").isEmpty }
        await app.click("context.switcher")
        await app.click("context.edit") { app.string("sheet").hasPrefix("context-") && app.string("sheet") != "context-new" }
        await app.waitTextField()
        app.type("Primary") // the old name is selected, so this replaces it
        app.enter()
        await app.wait("renamed context") { app.string("activeContext") == "Primary" }
        // The hotfix context is gone: not in the switcher, and not a command.
        await app.click("context.switcher")
        await app.wait("switcher open") { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any])?["context.edit"] != nil }
        #expect(((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any])?["context.hotfix"] == nil)
        app.key("escape")

        // The New… menu starts agents and opens the dialog for long-running things.
        await app.click("new.menu")
        await app.click("new.kind.portForward") { app.string("sheet").hasPrefix("new-portForward") }
        app.key("escape")
        await app.wait("closed") { app.string("sheet").isEmpty }
        await app.click("new.menu")
        await app.click("new.agent.aider") { app.sessions.contains { $0["kind"] as? String == "agent" } }
        // No aider on the test's own PATH (whatever the Mac has installed): the session says so instead of vanishing.
        await app.wait("agent session ended") { app.sessions.first { $0["kind"] as? String == "agent" }?["runState"] as? String == "exited" }
        #expect(app.sessions.first { $0["kind"] as? String == "agent" }?["exitCode"] as? Int == 127)
        // The shell button at the bottom of the sidebar.
        let before = app.sessions.count
        await app.click("new.shell") { app.sessions.count == before + 1 }
    }

    /// One app for both (they start the same way and each needs a service to lose): the command line
    /// tool, and the app finding a new service when its own is killed or stopped.
    @Test func commandLineToolListsCreatesAndNotifiesAndTheAppReconnectsWhenTheServiceGoes() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        let listing = app.ctl("list")
        #expect(listing.contains("Main (active)"))
        #expect(listing.contains(shell))
        #expect(app.ctl("version").trimmingCharacters(in: .whitespacesAndNewlines) == SplashdownVersion.current)
        #expect(app.ctl("help").contains("splashdownctl notify"))
        #expect(app.ctl("frobnicate").contains("Unknown command"))

        // A script can put something in the Inbox…
        _ = app.ctl("notify", "Deploy finished", "v1.4.2 is live")
        await app.wait("notification") { app.actions.contains { $0["title"] as? String == "Deploy finished" && $0["detail"] as? String == "v1.4.2 is live" } }
        // A program inside a session cannot start other sessions (an agent could otherwise run anything,
        // with the context's secrets); it is told why.
        app.command("\"$SPLASHDOWN_CTL\" new --kind tool --name inner -- true; echo made=$?")
        await app.wait("refused") { app.screen().contains { $0.contains("made=1") } }
        #expect(app.screen().contains { $0.contains("Not permitted") })
        #expect(app.session("inner") == nil)
        // From a terminal outside Splashdown it can.
        _ = app.ctl("new", "--kind", "tool", "--name", "watcher", "--", "echo tool-up; sleep 60")
        await app.wait("tool session") { app.session("watcher")?["runState"] as? String == "running" }
        #expect(app.session("watcher")?["kind"] as? String == "tool")
        await app.wait("its output") { app.serviceScreen("watcher").contains { $0.contains("tool-up") } }

        // The service dies under the app: the app notices, starts a new service, and the session is
        // brought back with its history.
        app.command("echo before-service-died-$((20+3))")
        #expect(await app.waitScreen("before-service-died-23"))
        // The history comes back from the session's log on disk: wait until the line is in it (instead of a fixed pause).
        let log = SplashdownPaths(environment: ["SPLASHDOWN_HOME": app.stateDir.path]).log(for: app.sessionID(shell))
        await app.wait("history on disk") { String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self).contains("before-service-died-23") }
        let killed = app.daemonPID
        kill(killed, SIGKILL)
        await app.wait("new service", timeout: 15) { app.daemonPID != killed && app.daemonPID > 0 && app.bool("connected") }
        await app.wait("session back") { app.session(shell)?["runState"] as? String == "running" }
        #expect(await app.waitScreen("before-service-died-23", in: shell))
        #expect(await app.waitScreen("restored", in: shell))
        await app.select(shell)
        app.command("echo after-$((2+2))")
        #expect(await app.waitScreen("after-4"))

        // Stopping the service from the command line ends the sessions; the app reconnects.
        let old = app.daemonPID
        _ = app.ctl("stop")
        await app.wait("service restarted", timeout: 15) { app.daemonPID != old && app.daemonPID > 0 && app.bool("connected") }
    }
}

@Suite struct ImproveUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }

    /// The Improve button is in the toolbar from the first start, opens its panel, and the panel says
    /// how far the counting has come until there is enough, per context. The switch for "Improve my
    /// workflow" is in Settings, on, and switching it off is saved (which makes the service delete what it counted).
    @Test func theImproveButtonOpensAPanelThatSaysHowFarTheCountingHasComeAndSettingsSwitchesItOff() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        await app.wait("button shown") { ids(app)["toolbar.improve"] != nil }
        #expect(app.string("improveStage") == "collecting")
        await app.click("toolbar.improve") { app.string("panel") == "improve" }
        await app.wait("says so") { ids(app)["improve.collecting"] != nil }
        #expect(app.state["improveSteps"] as? [String] == ["0/20 prompts", "0/5 sessions", "0/3 days"])
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-collecting.png"]) }

        // The service writes how far it has come; the panel follows without being asked.
        let context = app.string("activeContextID")
        let folder = app.stateDir.appendingPathComponent("workflow")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ counts: [(prompts: Int, sessions: Int, days: Int, context: String)]) throws {
            var progress = WorkflowProgress()
            for (prompts, sessions, days, context) in counts {
                for index in 0..<prompts { progress.prompt(context: context, session: "s\(index % max(1, sessions))", day: "2026-11-\(10 + index % max(1, days))") }
            }
            try JSONStore.save(progress, to: folder.appendingPathComponent("progress.json"))
        }
        // Another context's prompts, enough by themselves, do not count here.
        try write([(12, 2, 1, context), (40, 8, 4, "another-context")])
        await app.wait("progress shown") { app.state["improveSteps"] as? [String] == ["12/20 prompts", "2/5 sessions", "1/3 days"] }
        #expect(app.string("improveStage") == "collecting")
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-progress.png"]) }
        try write([(25, 6, 3, context)])
        await app.wait("enough") { app.string("improveStage") == "ready" && ids(app)["improve.ready"] != nil }
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-ready.png"]) }

        // Measuring switched off: the panel says so and can switch it on again.
        try "workflow-measure = false\n".write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        await app.wait("off") { app.string("improveStage") == "off" && ids(app)["improve.off"] != nil }
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-off.png"]) }
        await app.click("improve.on") { app.string("improveStage") != "off" }

        // The button closes the panel again, and the shortcut's action opens it.
        await app.click("toolbar.improve") { app.string("panel").isEmpty }
        app.run("panel.improve")
        await app.wait("opened by its command") { app.string("panel") == "improve" }

        // The switch in Settings › General.
        let config = app.stateDir.appendingPathComponent("config")
        _ = try app.call(["cmd": "settings", "tab": "general"])
        // The switch is near the end of the page; the window is made tall enough to show it.
        _ = try app.call(["cmd": "resize", "width": 900.0, "height": 1100.0])
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "window", "name": "settings"]); _ = try? app.call(["cmd": "snapshot", "path": shot + "/workflow-setting.png"]) }
        await app.click("settings.workflowMeasure") {
            (try? String(contentsOf: config, encoding: .utf8))?.contains("workflow-measure = false") == true
        }
        await app.click("settings.workflowMeasure") {
            (try? String(contentsOf: config, encoding: .utf8))?.contains("workflow-measure = true") == true
        }
        _ = try app.call(["cmd": "closeSettings"])
    }
}

@Suite struct ImproveSuggestionsUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }
    func cards(_ app: AppDriver) -> [String] { app.state["improveCards"] as? [String] ?? [] }
    func results(_ app: AppDriver) -> [String] { app.state["improveResults"] as? [String] ?? [] }

    /// From what was typed in a context to suggestions with one button each: shown, applied, taken
    /// back, put off, turned down; and Claude asked for more only after the user has seen what is sent.
    /// Then what the first suggestion sets, a context's start prompt, and a session's "start over" are
    /// set in their editors and saved (one app for what was two tests).
    @Test func suggestionsAreMadeShownAppliedUndonePutOffAndTurnedDownAndTheEditorsSetTheStartPromptAndStartingOver() async throws {
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        let bin = home.appendingPathComponent("userhome/.local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        // A stand-in for Claude Code: an agent that waits when started in a session, and an answer when asked with -p.
        let claude = bin.appendingPathComponent("claude")
        try """
        #!/bin/sh
        case "$1" in
          -p) cat > "$HOME/asked.txt"
              printf '%s' '{"structured_output":{"suggestions":[{"kind":"memory","title":"Say the language once","why":"You write Swedish and English.","text":"- Answer in the language I write in."},{"kind":"habit","title":"Made-up number","why":"You did this 9999 times.","text":"Nothing."}]}}';;
          *) echo ready; while IFS= read -r line; do echo "did:$line"; done;;
        esac
        """.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        _ = await app.newShell()
        _ = app.ctl("new", "--agent", "claude", "--name", "Claude", "--", claude.path)
        _ = app.ctl("new", "--agent", "claude", "--name", "Claude 2", "--", claude.path)
        await app.wait("agents") { app.session("Claude") != nil && app.session("Claude 2") != nil }
        let one = app.sessionID("Claude"), two = app.sessionID("Claude 2")

        // What Splashdown has logged: "starta" opens every conversation, "push" is typed again and again.
        var lines = Data()
        func log(_ text: String, _ session: String, _ talk: String, hoursAgo: Double) throws {
            lines.append(try JSONStore.encoder().encode(PromptRecord(text: text, sessionID: session, agentSessionID: talk, date: Date().addingTimeInterval(-hoursAgo * 3600))))
            lines.append(0x0a)
        }
        for index in 0..<4 {
            let session = index % 2 == 0 ? one : two
            try log("starta", session, "talk-\(index)", hoursAgo: 40 - Double(index))
            try log(index % 2 == 0 ? "fix the login flow please" : "speed up the slow tests", session, "talk-\(index)", hoursAgo: 39.5 - Double(index))
            try log("push", session, "talk-\(index)", hoursAgo: 39 - Double(index))
        }
        try lines.write(to: app.stateDir.appendingPathComponent("prompts.jsonl"))

        await app.click("toolbar.improve") { app.string("panel") == "improve" }
        await app.wait("cards", timeout: 10) { cards(app).count == 3 }
        #expect(cards(app) == ["Start sessions with “starta” by themselves", "Name 2 sessions after what they do", "Use Commit & Push in the sidebar"])
        #expect((app.state["improveWhy"] as? [String])?.first == "It opened 4 of your last 4 conversations in this context.")
        #expect(app.string("improveStage") == "ready")
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-cards.png"]) }

        // Show change says exactly what Apply will do.
        await app.click("improve.show.1") { ids(app)["improve.preview.1"] != nil }
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-change.png"]) }

        // Apply: the context gets its start prompt, and the card moves to Applied.
        let workspace = app.stateDir.appendingPathComponent("workspace.json")
        func saved() -> String { (try? String(contentsOf: workspace, encoding: .utf8)) ?? "" }
        await app.click("improve.apply.1") { results(app).count == 1 }
        #expect(results(app).first?.contains("Start sessions with “starta” by themselves") == true)
        #expect(results(app).first?.hasPrefix("tooEarly:") == true)
        #expect(cards(app).count == 2)
        await app.wait("start prompt saved") { saved().contains("\"startPrompt\" : \"starta\"") || saved().contains("\"startPrompt\":\"starta\"") }
        // Undo takes it back.
        await app.click("improve.undo.1") { results(app).isEmpty }
        await app.wait("start prompt gone") { !saved().contains("starta") }
        // Taken back, it is not offered again at once.
        #expect(cards(app) == ["Name 2 sessions after what they do", "Use Commit & Push in the sidebar"])

        // Names: both sessions are renamed after their first prompt that says something.
        await app.click("improve.apply.1") { app.session("Claude") == nil }
        await app.wait("renamed") { app.session("fix the login flow") != nil && app.session("speed up the slow") != nil }
        await app.click("improve.undo.1") { app.session("Claude") != nil && app.session("Claude 2") != nil }

        // Later puts a card away; Not for me ends its kind.
        await app.wait("one card left") { cards(app) == ["Use Commit & Push in the sidebar"] }
        await app.click("improve.dismiss.1") { cards(app).isEmpty }
        let ledger = try String(contentsOf: app.stateDir.appendingPathComponent("improve.json"), encoding: .utf8)
        #expect(ledger.contains("git-buttons"))

        // Claude: first what would be sent is shown, and nothing is sent before a yes.
        await app.click("improve.ask") { !app.string("improveConsent").isEmpty }
        #expect(app.string("improveConsent").contains("starta"))
        #expect(!FileManager.default.fileExists(atPath: app.userHome.appendingPathComponent("asked.txt").path))
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-consent.png"]) }
        await app.click("improve.nosend") { app.string("improveConsent").isEmpty }
        #expect(!FileManager.default.fileExists(atPath: app.userHome.appendingPathComponent("asked.txt").path))
        await app.click("improve.ask") { !app.string("improveConsent").isEmpty }
        await app.click("improve.send") { app.string("improveConsent").isEmpty }
        await app.wait("Claude's suggestion", timeout: 15) { cards(app) == ["Say the language once"] }
        // What was sent is what was shown; the suggestion citing a number that was never sent is dropped.
        let asked = try String(contentsOf: app.userHome.appendingPathComponent("asked.txt"), encoding: .utf8)
        #expect(asked.contains("\"repeated_prompts\""))
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/improve-claude.png"]) }
        // Applying it writes the line into the personal CLAUDE.md, under Splashdown's heading.
        let memory = app.userHome.appendingPathComponent(".claude/CLAUDE.md")
        await app.click("improve.apply.1") { FileManager.default.fileExists(atPath: memory.path) }
        #expect(try String(contentsOf: memory, encoding: .utf8).contains("- Answer in the language I write in."))
        await app.click("improve.undo.1") { !FileManager.default.fileExists(atPath: memory.path) }

        // The context's start prompt, set in its editor.
        func compact() -> String { saved().replacingOccurrences(of: " ", with: "") }
        _ = try app.call(["cmd": "sheet", "name": "editContext"])
        await app.wait("context editor") { app.string("sheet").hasPrefix("context-") }
        await app.click("context.startPrompt")
        app.type("starta")
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/context-startprompt.png"]) }
        await app.click("context.save") { app.string("sheet").isEmpty }
        await app.wait("start prompt saved") { compact().contains("\"startPrompt\":\"starta\"") }
        // An agent session's editor has the "start over" switch.
        _ = try app.call(["cmd": "sheet", "name": "editSession", "session": one])
        await app.wait("session editor") { !app.string("sheet").isEmpty }
        await app.click("session.startOver")
        await app.click("session.save") { app.string("sheet").isEmpty }
        await app.wait("start over saved") { compact().contains("\"startOver\":true") }
    }
}

@Suite struct ClickUITests {
    @Test func everythingThatLooksClickableIs() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        // The empty context offers a shell.
        await app.click("start.shell") { app.sessions.count == 1 }
        let first = app.string("focusedName")
        await app.waitPrompt(first)
        app.command("echo marker-$((50+5))")
        #expect(await app.waitScreen("marker-55"))
        app.key("d", "cmd")
        await app.wait("split") { (app.state["panes"] as? [String])?.count == 2 }
        let second = app.string("focusedName")

        // Pane header buttons.
        await app.click("pane.zoom.\(first)") { app.bool("zoomed") && app.string("focusedName") == first }
        await app.click("pane.unzoom") { !app.bool("zoomed") }
        await app.click("pane.hide.\(second)") { (app.state["panes"] as? [String])?.count == 1 }
        #expect(app.sessionNames.contains(second))

        // Toolbar buttons and the sidebar toggle.
        await app.click("toolbar.actions") { app.string("panel") == "actions" }
        await app.click("toolbar.todos") { app.string("panel") == "todos" }
        await app.click("toolbar.todos") { app.string("panel").isEmpty }
        await app.click("sidebar.hide") { !app.bool("sidebar") }
        await app.click("sidebar.show") { app.bool("sidebar") }

        // Overview: click a card to go to that session.
        await app.click("toolbar.overview") { app.bool("showOverview") }
        await app.click("overview.\(second)") { app.string("focusedName") == second && !app.bool("showOverview") }

        // Search from the toolbar; click a result.
        await app.click("toolbar.search") { app.bool("showSearch") }
        await app.waitTextField()
        app.type(first)
        await app.click("search.row.0") { app.string("focusedName") == first && !app.bool("showSearch") }

        // A notice from a script can be dismissed with its ✕.
        _ = app.ctl("notify", "Build finished")
        await app.wait("notice") { app.actions.contains { $0["title"] as? String == "Build finished" } }
        await app.click("toolbar.actions") { app.string("panel") == "actions" }
        await app.click("dismiss.notice") { app.actions.isEmpty }
        await app.click("toolbar.actions") { app.string("panel").isEmpty }

        // Edit a session: give the shell a start folder and a new name.
        app.run("session.edit")
        await app.wait("edit dialog") { app.string("sheet").hasPrefix("edit-") }
        await app.click("session.save") { app.string("sheet").isEmpty }

        // Settings: switches and theme swatches respond to clicks.
        _ = try app.call(["cmd": "settings", "tab": "general"])
        let before = (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)) ?? ""
        #expect(!before.contains("bell-sound = true"))
        await app.click("setting.bell") {
            (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8))?.contains("bell-sound = true") == true
        }
        await app.click("setting.confirmClose") {
            (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8))?.contains("confirm-close = false") == true
        }
        await app.click("settings.tab.appearance") { app.string("settingsTab") == "appearance" }
        await app.click("swatch.Nord") { app.string("theme") == "Nord" }
        _ = try app.call(["cmd": "closeSettings"])

        // With "ask before closing" off, a busy session closes without a dialog.
        await app.select(first)
        app.command("sleep 300")
        await app.wait("busy") { (app.session(first)?["subtitle"] as? String)?.contains("sleep 300") == true }
        app.key("w", "cmd", "shift")
        await app.wait("closed at once") { !app.sessionNames.contains(first) && app.string("sheet").isEmpty }
    }
}

/// The automation socket can type into panes and read screens: naming a path alone does not open it
/// in a release build.
@Suite struct AutomationGateTests {
    @Test func theSocketNeedsMoreThanAPathOutsideDebugBuilds() {
        let path = "/tmp/x.sock"
        // Never for the user's own sessions, by whatever name the folder is given.
        let real = SplashdownPaths(environment: ["HOME": NSHomeDirectory()]).home.path
        for home in [nil, real, real + "/../Splashdown", real + "/"] {
            var env = ["SPLASHDOWN_AUTOMATION": path, "SPLASHDOWN_TEST_MODE": "1", "SPLASHDOWN_ALLOW_AUTOMATION": "1", "HOME": NSHomeDirectory()]
            env["SPLASHDOWN_HOME"] = home
            #expect(AppProbe.automationPath(env, debug: true) == nil)
        }
        let link = "/tmp/bf-link-\(UUID().uuidString.prefix(6))"
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        defer { try? FileManager.default.removeItem(atPath: link) }
        #expect(AppProbe.automationPath(["SPLASHDOWN_AUTOMATION": path, "SPLASHDOWN_HOME": link], debug: true) == nil)
        // A home of its own, as tests and demos have.
        let own = ["SPLASHDOWN_HOME": "/tmp/bf-gate-home"]
        #expect(AppProbe.automationPath(own, debug: false) == nil)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": ""]) { $1 }, debug: true) == nil)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": path]) { $1 }, debug: false) == nil)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": path, "SPLASHDOWN_ALLOW_AUTOMATION": "0"]) { $1 }, debug: false) == nil)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": path, "SPLASHDOWN_TEST_MODE": "1"]) { $1 }, debug: false) == path)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": path, "SPLASHDOWN_ALLOW_AUTOMATION": "1"]) { $1 }, debug: false) == path)
        #expect(AppProbe.automationPath(own.merging(["SPLASHDOWN_AUTOMATION": path]) { $1 }, debug: true) == path)
    }
}

/// Text Splashdown pastes for you loses the control characters a program would act on.
@Suite struct PasteTextTests {
    @Test func whatWaitsForAnAnswerIsShownWhole() {
        #expect(AppProbe.inboxLines("permission") == nil && AppProbe.inboxLines("question") == nil)
        #expect(AppProbe.inboxLines("finished") == 4 && AppProbe.inboxLines("failed") == 4)
    }

    @MainActor @Test func aNamedControlIsFoundAgainWhenItsViewComesBack() {
        #expect(AppProbe.controlIsFoundAfterComingBack() == [true, false, true])
    }

    @Test func questionsInOldOutputAreNotAnswered() async {
        #expect(await AppProbe.answers(to: "\u{1b}[c", old: false) == 1)
        #expect(await AppProbe.answers(to: "\u{1b}[c", old: true) == 0)
    }

    @Test func aDroppedFilesNameIsTypedAsAWordAndNeverAsKeys() {
        #expect(AppProbe.dropped(["/a/b c.png", "/d"], shell: "/bin/zsh") == "'/a/b c.png' /d ")
        #expect(AppProbe.dropped(["/a/\u{15}touch x\r#.png"], shell: "/bin/zsh") == nil)
        #expect(AppProbe.dropped(["/ok", "/a\nb"], shell: "/bin/bash") == nil)
        #expect(AppProbe.dropped([#"/a\'; b"#], shell: "/opt/bin/fish") == #"'/a\\\'; b' "#)
        #expect(AppProbe.dropped(["/a!b c"], shell: "/bin/tcsh") == #"'/a\!b c' "#)
        // A shell not known here gets only what every shell reads alike.
        #expect(AppProbe.dropped(["/a b"], shell: "/opt/bin/nu") == "'/a b' ")
        #expect(AppProbe.dropped(["/ok", "/it's"], shell: "/opt/bin/nu") == nil)
    }

    @Test func controlCharactersAreTakenOut() {
        #expect(AppProbe.sanitizedPaste("a\tb\nc\r\nd") == "a\tb\nc\r\nd")
        #expect(AppProbe.sanitizedPaste("x\u{1b}[201~y") == "x[201~y") // ESC cannot end a bracketed paste early
        #expect(AppProbe.sanitizedPaste("\u{0}\u{3}\u{4}\u{8}\u{7f}\u{9b}\u{85}ok") == "ok")
        #expect(AppProbe.sanitizedPaste("héllo ✓ 日本") == "héllo ✓ 日本")
    }
}
