import AppKit
import Foundation
import Testing

/// The automation socket's ways of looking at the app: a picture drawn by the app itself, the
/// window as text, and where the named controls are. `scripts/bf` is built on these.
@Suite struct LookUITests {
    private func flat(_ nodes: [[String: Any]]) -> [[String: Any]] {
        nodes.flatMap { [$0] + flat($0["children"] as? [[String: Any]] ?? []) }
    }

    /// What a node says: a control's label, a text's content.
    private func said(_ node: [String: Any]) -> String {
        [node["label"] as? String, node["value"] as? String].compactMap { $0 }.joined(separator: " ")
    }

    @Test func aSnapshotShowsTheTerminalsTextOnItsBackground() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        // Bright blocks, so the test does not depend on how thin a font's strokes are.
        app.command("for i in 1 2 3; do printf '\\033[48;2;255;255;255m%60s\\033[0m\\n' ' '; done; echo marker-done")
        // The line of its own, not the command that was typed.
        await app.wait("the output") { app.screen(shell).contains { $0.trimmingCharacters(in: .whitespaces) == "marker-done" } }

        let path = app.home.appendingPathComponent("look.png").path
        #expect(try app.call(["cmd": "snapshot", "path": path])["ok"] as? Bool == true)
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        let scale = Double(image.pixelsWide) / 1320
        let sidebar = app.state["sidebarWidth"] as? Double ?? 248
        func colour(_ x: Double, _ y: Double) -> (brightness: Double, alpha: Double) {
            guard let c = image.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { return (0, 0) }
            return (Double(c.redComponent + c.greenComponent + c.blueComponent) / 3, Double(c.alphaComponent))
        }
        // The top rows of the terminal hold the three white blocks; before, a terminal came out empty
        // (its text was not drawn) on nothing (its background was missing, white in any viewer).
        var bright = 0
        for y in stride(from: 50.0, to: 140, by: 2) {
            for x in stride(from: sidebar + 20, to: sidebar + 300, by: 4) where colour(x, y).brightness > 0.8 { bright += 1 }
        }
        #expect(bright > 100, "the terminal's output is not in the picture (\(bright) bright samples)")
        // Far below the output the terminal is its dark background, and nothing in the picture is see-through.
        let empty = colour(sidebar + 400, 700)
        #expect(empty.alpha > 0.99 && empty.brightness < 0.3, "the terminal's background is \(empty)")
        // The terminal is back on the GPU afterwards, and still shows what it showed.
        await app.wait("GPU drawing again") { app.session(shell)?["gpu"] as? Bool == true }
        #expect(app.screen(shell).contains { $0.contains("marker-done") })
    }

    @Test func theWindowIsReadAsTextAndControlsHaveFrames() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()

        let tree = try app.call(["cmd": "tree"])
        #expect(tree["ok"] as? Bool == true)
        #expect(tree["size"] as? [Double] == [1320, 840])
        let nodes = flat(tree["nodes"] as? [[String: Any]] ?? [])
        let inbox = try #require(nodes.first { $0["id"] as? String == "toolbar.actions" })
        #expect(inbox["role"] as? String == "Button")
        #expect(said(inbox).contains("Inbox"))
        let row = try #require(nodes.first { $0["id"] as? String == "session.\(shell)" })
        #expect(said(row).contains(shell))
        // Text nobody named is there too, with its place in the window.
        let heading = try #require(nodes.first { said($0) == "SHELLS" })
        let frame = try #require(heading["frame"] as? [Double])
        #expect(frame.count == 4 && frame[0] >= 0 && frame[0] < 248 && frame[1] > 0 && frame[1] < 840)
        // Reading the window leaves the app as it was.
        #expect(app.string("focusedName") == shell && app.bool("firstResponderIsTerminal"))

        let ids = try app.call(["cmd": "ids"])
        let frames = try #require(ids["frames"] as? [String: [String: Any]])
        let search = try #require(frames["toolbar.search"])
        #expect(search["window"] as? String == "main")
        let rect = try #require(search["frame"] as? [Double])
        let centre = try #require((ids["ids"] as? [String: [Double]])?["toolbar.search"])
        #expect(abs(rect[0] + rect[2] / 2 - centre[0]) < 0.01 && abs(rect[1] + rect[3] / 2 - centre[1]) < 0.01)
        #expect((ids["windows"] as? [String: [Double]])?["main"] == [1320, 840])
        #expect((ids["windows"] as? [String: [Double]])?["settings"] == nil)

        // A window that is not open cannot be read; an open one is read and drawn without taking the keyboard target.
        #expect(try app.call(["cmd": "tree", "window": "settings"])["ok"] as? Bool == false)
        _ = try app.call(["cmd": "settings", "tab": "appearance"])
        await app.wait("settings open") { (app.state["settingsWindow"] as? Int ?? 0) != 0 }
        var titles: [String] = []
        await app.wait("the settings page is drawn") {
            titles = flat((try? app.call(["cmd": "tree", "window": "settings"])["nodes"] as? [[String: Any]]) ?? []).map(said)
            return titles.contains("Appearance") && titles.contains("THEME")
        }
        let path = app.home.appendingPathComponent("settings.png").path
        #expect(try app.call(["cmd": "snapshot", "path": path, "window": "settings"])["ok"] as? Bool == true)
        let image = try #require(NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        #expect(abs(Double(image.pixelsWide) / Double(image.pixelsHigh) - 900.0 / 620.0) < 0.02, "that is the main window's shape, not the settings window's")
    }
}
