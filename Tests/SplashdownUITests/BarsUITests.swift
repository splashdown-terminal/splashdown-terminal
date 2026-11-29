import SplashdownCore
import Foundation
import Testing

/// The menu bar and the session tabs follow the options in Settings > Layout.
@Suite struct BarsUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }

    @Test func menuBarAndTabsFollowTheirOptions() async throws {
        // Started with two rows, compact tabs and the session type shown, as if set in an earlier run.
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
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
    }
}

/// The Skills panel: the skills on disk for the selected session, and adding one.
@Suite struct SkillsUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }

    @Test func skillsAreListedAndANewOneIsAdded() async throws {
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        let skill = home.appendingPathComponent("userhome/.claude/skills/hello/SKILL.md")
        try FileManager.default.createDirectory(at: skill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nname: hello\ndescription: Says hello\n---\n".write(to: skill, atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        _ = await app.newShell()
        await app.click("toolbar.skills") { app.string("panel") == "skills" }
        await app.wait("listed") { ids(app)["skill.row.hello"] != nil }

        await app.click("skills.add") { ids(app)["skills.new.name"] != nil }
        await app.waitTextField()
        app.type("my-new")
        await app.click("skills.new.create") { ids(app)["skill.row.my-new"] != nil }
        let made = home.appendingPathComponent("userhome/.claude/skills/my-new/SKILL.md")
        #expect((try? String(contentsOf: made, encoding: .utf8))?.contains("name: my-new") == true)
    }
}
