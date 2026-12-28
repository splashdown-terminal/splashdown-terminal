import Foundation
import Testing

/// Every node of the window's tree, flat.
private func nodes(_ app: AppDriver, window: String = "main") -> [[String: Any]] {
    func flat(_ list: [[String: Any]]) -> [[String: Any]] { list.flatMap { [$0] + flat($0["children"] as? [[String: Any]] ?? []) } }
    return flat((try? app.call(["cmd": "tree", "window": window])["nodes"] as? [[String: Any]]) ?? [])
}

/// The tooltip of the named control ("" without one), as the window's tree gives it.
private func tip(_ app: AppDriver, _ id: String) -> String {
    nodes(app).first { $0["id"] as? String == id }?["help"] as? String ?? ""
}

@Suite struct TooltipsUITests {
    @Test func tooltipsCanBeShortenedLeftWithoutShortcutsAndSwitchedOff() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        func config() -> String { (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)) ?? "" }

        // By default a button's tooltip ends with its shortcut, and a session row explains itself.
        #expect(await app.wait("shortcut in the tooltip") { tip(app, "new.shell").hasPrefix("New shell (") })
        #expect(await app.wait("row explained") { tip(app, "session.\(shell)").contains("double-click to rename") })

        _ = try app.call(["cmd": "settings", "tab": "tooltips"])
        app.useWindow("settings")
        await app.click("setting.tooltipShortcuts") { config().contains("tooltip-shortcuts = false") }
        await app.click("setting.tooltipDetail") { config().contains("tooltip-detail = false") }
        app.useWindow("main")
        #expect(await app.wait("no shortcut") { tip(app, "new.shell") == "New shell" })
        // Short tooltips keep the few words and lose the explanation.
        #expect(await app.wait("row short") {
            let text = tip(app, "session.\(shell)")
            return text.contains("\(shell) — shell") && !text.contains("double-click to rename")
        })

        app.useWindow("settings")
        await app.click("setting.tooltips") { config().contains("tooltips = false") }
        app.useWindow("main")
        #expect(await app.wait("no tooltips") { tip(app, "new.shell").isEmpty && tip(app, "session.\(shell)").isEmpty })
        #expect((app.state["tooltips"] as? [String: Any])?["on"] as? Bool == false)
        // The settings that only matter with tooltips on are greyed out meanwhile.
        let settings = nodes(app, window: "settings")
        #expect(settings.first { $0["id"] as? String == "setting.tooltipDetail" }?["disabled"] as? Bool == true)

        // The delay is what AppKit itself will wait, asked of it, and a change takes while the app
        // runs (setting AppKit's default after launch did nothing: it read it once, at 1.5 s).
        func delay() -> Int? { (app.state["tooltips"] as? [String: Any])?["delay"] as? Int }
        #expect(await app.wait("normal delay") { delay() == 500 })
        try (config() + "tooltip-delay = short\n").write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        #expect(await app.wait("short delay") { delay() == 100 })
        try (config() + "tooltip-delay = long\n").write(to: app.stateDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        #expect(await app.wait("long delay") { delay() == 1500 })
    }
}
