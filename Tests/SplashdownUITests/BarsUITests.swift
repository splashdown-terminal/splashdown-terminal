import SplashdownCore
import Foundation
import Testing

/// The menu bar and the session tabs follow the options in Settings > Layout; the Skills panel lists
/// the skills on disk for the selected session and adds one.
@Suite struct BarsUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }

    /// One app for what was two tests: both only need a home prepared before the start.
    @Test func menuBarAndTabsFollowTheirOptionsAndTheSkillsPanelListsAndAddsSkills() async throws {
        // Started with two rows, compact tabs and the session type shown, as if set in an earlier run.
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        // …and with a skill of the user's own.
        let skill = home.appendingPathComponent("userhome/.claude/skills/hello/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nname: hello\ndescription: Says hello\n---\n".write(to: skill, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        try "toolbar-rows = 2\nsession-row-style = compact\nsession-row-kind-icon = true\n"
            .write(to: home.appendingPathComponent("state/config"), atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        let shell = await app.newShell()
        await app.wait("bar shown") { ids(app)["toolbar.skills"] != nil && ids(app)["toolbar.search"] != nil }
        // Inbox and Todos are hidden until switched on.
        #expect(ids(app)["toolbar.actions"] == nil && ids(app)["toolbar.todos"] == nil)
        // The buttons are on a row of their own, below the one with the search field.
        let skills = ids(app)["toolbar.skills"] ?? [0, 0], search = ids(app)["toolbar.search"] ?? [0, 0]
        #expect(abs(skills[1] - search[1]) > 20, "skills \(skills), search \(search)")
        #expect(app.session(shell) != nil)

        // Settings > Toolbar: a button switched on comes, one switched off goes, and it is saved.
        _ = try app.call(["cmd": "settings", "tab": "toolbar"])
        await app.click("setting.toolbar.actions") { ids(app)["toolbar.actions"] != nil }
        await app.click("setting.toolbar.tokens") { ids(app)["toolbar.tokens"] == nil }
        _ = try app.call(["cmd": "settings", "tab": "layout"])
        await app.click("setting.sidebarGit") {
            ((try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)) ?? "").contains("sidebar-git = false")
        }
        let config = try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)
        #expect(config.contains("toolbar-hidden = usage,todos"))
        #expect(config.contains("toolbar-rows = 2"))
        #expect(config.contains("session-row-style = compact"))
        #expect(ids(app)["toolbar.actions"] != nil)
        _ = try app.call(["cmd": "closeSettings"])

        // The Skills panel lists the skill and adds a new one.
        await app.click("toolbar.skills") { app.string("panel") == "skills" }
        await app.wait("listed") { ids(app)["skill.row.hello"] != nil }
        await app.clickSoon("skills.add") { ids(app)["skills.new.name"] != nil }
        await app.waitTextField()
        app.type("my-new")
        await app.click("skills.new.create") { ids(app)["skill.row.my-new"] != nil }
        let made = home.appendingPathComponent("userhome/.claude/skills/my-new/SKILL.md")
        #expect((try? String(contentsOf: made, encoding: .utf8))?.contains("name: my-new") == true)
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
