import SplashdownCore
import Foundation
import Testing

@Suite struct AgentsUITests {
    /// A stand-in for an agent of the user's own.
    static let pilot = "#!/bin/sh\necho \"pilot ARGS:[$*]\"\nwhile IFS= read -r line; do case \"$line\" in ask) echo 'Approve? [y/n]';; esac; done\n"

    func agents(_ app: AppDriver) -> [[String: Any]] { app.state["agents"] as? [[String: Any]] ?? [] }
    func ids(_ app: AppDriver) -> [String: Any] { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any]) ?? [:] }

    @Test func anAgentAddedInSettingsIsInTheMenusSearchAndSidebar() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Self.pilot.write(to: bin.appendingPathComponent("pilot"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("pilot").path, 0o755)
        let shell = await app.newShell()

        // The page lists the built-in agents, each with how its status is read and what was verified.
        _ = try app.call(["cmd": "settings", "tab": "agents"])
        await app.wait("agents page") { app.string("settingsTab") == "agents" && ids(app)["agents.add"] != nil }
        #expect(agents(app).map { $0["id"] as? String } == ["claude", "codex", "gemini", "grok", "aider", "opencode"])
        #expect(agents(app).allSatisfy { $0["builtIn"] as? Bool == true })

        // Add one: a name and the command that starts it.
        await app.click("agents.add") { app.settingsTyping }
        app.key("a", "cmd")
        app.type("Pilot")
        app.key("tab")
        app.type("pilot --fast")
        await app.wait("agent saved") { agents(app).contains { $0["name"] as? String == "Pilot" && $0["command"] as? String == "pilot --fast" } }
        let id = try #require(agents(app).last?["id"] as? String)
        #expect(agents(app).last?["builtIn"] as? Bool == false)
        // It is in the config file, where it can be edited by hand as well.
        let config = try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)
        #expect(config.contains("agent.\(id).name = Pilot"))
        #expect(config.contains("agent.\(id).command = pilot --fast"))
        // "More" shows the rest of its fields.
        await app.clickSoon("agent.more") { ids(app)["agent.resume"] != nil && ids(app)["agent.waiting"] != nil }
        _ = try app.call(["cmd": "closeSettings"])

        // The Session ▸ New Agent menu and Search Everything have it.
        #expect((app.state["agentMenu"] as? [String])?.last == "Pilot")
        let found = try app.call(["cmd": "searchResults", "query": "new pilot", "category": "all"])["results"] as? [[String: Any]] ?? []
        #expect(found.contains { $0["title"] as? String == "New Pilot Session" })

        // The New… menu starts it; the session is named after the agent and runs its command.
        await app.wait("keyboard back") { app.string("keyboardSession") == shell }
        await app.click("new.menu")
        await app.click("new.agent.\(id)") { app.sessions.contains { $0["agent"] as? String == id } }
        let session = try #require(app.sessions.first { $0["agent"] as? String == id })
        #expect(session["name"] as? String == "Pilot")
        #expect(session["agentName"] as? String == "Pilot")
        #expect(session["kind"] as? String == "agent")
        #expect(await app.waitScreen("pilot ARGS:[--fast]"))

        // A pattern written into the config file by hand is taken up: the agent's question shows as waiting.
        // …and so is a shortcut for it: its action is `new_agent:<id>`, like the built-in agents'.
        try (config + "agent.\(id).waiting = Approve\\? \\[y/n\\]\nkeybind = cmd+alt+p=new_agent:\(id)\n").write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        // The shortcut in the menu says the file has been read again (instead of a fixed pause).
        await app.wait("shortcut in the menu") { (app.state["menuShortcuts"] as? [String: String])?["Pilot"] == "⌥⌘P" }
        app.type("ask")
        app.enter()
        await app.wait("waiting") { app.sessions.first { $0["agent"] as? String == id }?["agentState"] as? String == "waiting" }

        let before = app.sessions.filter { $0["agent"] as? String == id }.count
        app.key("p", "cmd", "opt")
        await app.wait("started with its shortcut") { app.sessions.filter { $0["agent"] as? String == id }.count == before + 1 }
        app.run("new_agent:\(id)")
        await app.wait("started by its action name") { app.sessions.filter { $0["agent"] as? String == id }.count == before + 2 }
        let listed = try app.call(["cmd": "searchResults", "query": "new pilot", "category": "all"])["results"] as? [[String: Any]] ?? []
        #expect(listed.first { $0["title"] as? String == "New Pilot Session" }?["subtitle"] as? String == "⌥⌘P")

        // Deleting it takes it out of the menus; the session stays.
        _ = try app.call(["cmd": "settings", "tab": "agents"])
        await app.click("agent.delete") { ids(app)["delete.confirm"] != nil }
        await app.click("delete.confirm") { agents(app).count == 6 }
        _ = try app.call(["cmd": "closeSettings"])
        #expect((app.state["agentMenu"] as? [String])?.contains("Pilot") == false)
        #expect(app.sessions.contains { $0["agent"] as? String == id })
    }
}

fileprivate extension AppDriver {
    /// Like `click(_:until:)`, but presses again after a quarter of a second instead of 0.8: for a
    /// moment after a panel or page has come up its controls are on screen but take no clicks
    /// (measured: about 0.2 s), and the longer wait cost most of a second each time.
    func clickSoon(_ id: String, until done: () -> Bool) async {
        for _ in 0..<16 {
            await click(id)
            let deadline = Date().addingTimeInterval(0.25)
            while Date() < deadline {
                if done() { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        Issue.record("Clicking “\(id)” had no effect — \(diagnosis)")
    }
}
