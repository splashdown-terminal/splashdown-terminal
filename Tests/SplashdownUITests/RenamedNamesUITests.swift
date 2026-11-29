import Foundation
import Testing

/// The renames of 2026-11-29, in the running app: a settings file written with the old names
/// behaves as before, the window shows the new names, and "workspace" finds contexts.
@Suite struct RenamedNamesUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:] }
    func results(_ app: AppDriver, _ query: String, _ category: String) -> [[String: Any]] {
        (try? app.call(["cmd": "searchResults", "query": query, "category": category]))?["results"] as? [[String: Any]] ?? []
    }

    @Test func aSettingsFileWithTheOldNamesStillWorksAndWorkspaceFindsContexts() async throws {
        let written = "toolbar-hidden = actions\nquick-terminal-hotkey = false\nkeybind = cmd+shift+j=toggle_token_stats\n"
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        try written.write(to: home.appendingPathComponent("state/config"), atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        _ = await app.newShell()

        // Nothing is reported, and the file is left as the user wrote it.
        #expect(app.state["configProblems"] as? [String] == [])
        #expect(try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8) == written)
        // `toolbar-hidden = actions` hides the Inbox button and nothing else.
        await app.wait("bar shown") { ids(app)["toolbar.tokens"] != nil }
        #expect(ids(app)["toolbar.actions"] == nil && ids(app)["toolbar.todos"] != nil)
        // `toggle_token_stats` is the action now called `toggle_usage`: shown under the new name, and the chord works.
        let shortcuts = app.state["shortcuts"] as? [String: String] ?? [:]
        let menu = app.state["menuShortcuts"] as? [String: String] ?? [:]
        #expect(shortcuts["toggle_usage"] == "⇧⌘J ⇧⌘K")
        #expect(shortcuts["toggle_token_stats"] == nil)
        #expect(menu["Usage"] == "⇧⌘J" && menu["Inbox"] == "⇧⌘A")
        #expect(menu["Token Stats"] == nil && menu["Action List"] == nil)
        app.key("j", "cmd", "shift")
        await app.wait("usage panel") { app.string("panel") == "tokens" }
        // A script that runs an action by its old name still gets it.
        _ = try app.call(["cmd": "run", "id": "toggle_action_list"])
        await app.wait("inbox panel") { app.string("panel") == "actions" }
        _ = try app.call(["cmd": "run", "id": "toggle_inbox"])
        await app.wait("panel closed") { app.string("panel").isEmpty }

        // The menu bar names the concept with both words; the commands keep the short form.
        #expect((app.state["menus"] as? [String] ?? []).contains("Context (Workspace)"))
        let commands = results(app, "workspace", "commands").compactMap { $0["title"] as? String }
        for title in ["New Context…", "Edit Context…", "Delete Context…", "Next Context", "Previous Context"] {
            #expect(commands.contains(title), "\(title) not in \(commands)")
        }
        let contexts = results(app, "workspace", "sessions")
        #expect(contexts.count == (app.state["contexts"] as? [[String: Any]] ?? []).count && !contexts.isEmpty)
        #expect(contexts.allSatisfy { ($0["subtitle"] as? String ?? "").hasPrefix("Context (Workspace) · ") })
        // The old names of the two panels find them too.
        #expect(results(app, "action list", "commands").first?["title"] as? String == "Inbox")
        #expect(results(app, "token stats", "commands").first?["title"] as? String == "Usage")
    }
}
