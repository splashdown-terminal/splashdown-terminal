import Foundation
import Testing

@Suite struct SidebarRowUITests {
    /// The row that is drawn as selected is the session in front, and the rows' numbers are
    /// their places in the list, in every arrangement.
    @Test func theSelectedRowFollowsTheSessionInFront() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        var names: [String] = []
        for _ in 0..<4 { names.append(await app.newShell()) }
        func drawn() -> [String] { app.state["sidebarDrawn"] as? [String] ?? [] }
        func expected() -> [String] {
            let order = app.state["sidebarOrder"] as? [String] ?? []
            let front = app.string("focusedName")
            return order.enumerated().map { $1 + ($1 == front ? "*" : "") + " \($0 + 1)" }
        }
        for (round, arrange) in ["recent", "type", "folder"].enumerated() {
            await app.click("arrange.\(arrange)") { app.string("arrange") == arrange }
            // Every row once, each click moving the selection somewhere new.
            for name in [names[0], names[2], names[1], names[3]] {
                await app.click("session.\(name)") { app.string("focusedName") == name }
                #expect(await app.wait("\(arrange): \(name) drawn as selected") { drawn() == expected() }, "\(drawn()) != \(expected())")
            }
            // A session that moves in the list takes its number with it.
            app.command("true")
            #expect(await app.wait("\(arrange): order after a command") { drawn() == expected() }, "\(drawn()) != \(expected())")
            // Output in a session changes nothing a row shows, so no row is drawn again.
            await app.wait("quiet") { drawn() == expected() }
            try await Task.sleep(nanoseconds: 400_000_000)
            let before = app.state["sidebarDraws"] as? Int ?? -1
            // One program for the whole time, so that the row's foreground program changes only twice.
            app.command("perl -e '$|=1; for (1..20) { print \"tick-\(round)-$_\\n\"; select(undef, undef, undef, 0.05) }'")
            _ = await app.waitScreen("tick-\(round)-20")
            try await Task.sleep(nanoseconds: 300_000_000)
            let draws = (app.state["sidebarDraws"] as? Int ?? -1) - before
            // The command starting and ending changes its own row; twenty lines of output change none.
            // (In Recent the command also moves the row, and the rows below it get new numbers.)
            // Measured: 2 to 4 rows drawn; 12 when rows are not compared.
            if arrange != "recent" { #expect(draws >= 0 && draws <= 7, "\(arrange): \(draws) rows drawn") }
            app.key("2", "cmd")
            #expect(await app.wait("\(arrange): after ⌘2") { drawn() == expected() && drawn().dropFirst().first?.contains("*") == true }, "\(drawn())")
        }
    }
}
