import SplashdownCore
import Foundation
import Testing

/// Stand-in for Claude Code that writes a conversation to its transcript as the real one does, and
/// reports through the real `splashdownctl`.
private let talkingAgent = #"""
#!/bin/sh
sid="conv-$$"; t="$HOME/transcript-$sid.jsonl"
hook() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
status() { printf '\033]7501;%s\033\\' "$1"; }
say() { printf '%s\n' "$1" >> "$t"; }
hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"source\":\"startup\"}"
echo ready
while IFS= read -r line; do
  case "$line" in
    one) say '{"type":"user","timestamp":"2026-11-29T10:00:00.000Z","origin":{"kind":"human"},"message":{"role":"user","content":"Fix the retry bug"}}'
         say '{"type":"assistant","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"thinking","thinking":"private thoughts"}]}}'
         say '{"type":"assistant","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/p/Retry.swift"}}]}}'
         say '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"a long diff nobody reads"}]},"toolUseResult":{}}'
         say '{"type":"assistant","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"swift test","description":"Run the tests"}}]}}'
         say '{"type":"assistant","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"text","text":"Fixed: the delay was **never reset**."}]}}'
         hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"last_assistant_message\":\"Fixed\"}";;
    two) say '{"type":"user","timestamp":"2026-11-29T10:05:00.000Z","origin":{"kind":"human"},"message":{"role":"user","content":"Thanks"}}'
         say '{"type":"assistant","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"text","text":"Any time."}]}}';;
    box) printf '%s\n' "Lots of output that the conversation already shows" "and more of it" "────────────────────────────────────────────── name ─" "❯ " "──────────────────────────────────────────────────────" "  ⏵⏵ auto mode on";;
    ask) status "state=blocked:kind=question:app=claude-code:msg=$(printf 'Which one?' | base64)";;
    answered) status "state=done:app=claude-code:msg=$(printf 'ok' | base64)";;
    quit) exit 0;;
  esac
  echo "did:$line"
done
"""#

/// Claude sessions in the compact view: the conversation as text above the terminal, and the switch
/// between that and the terminal alone.
@Suite struct CompactViewUITests {
    func ids(_ app: AppDriver) -> [String: [Double]] {
        ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: [Double]]) ?? [:]
    }
    func compact(_ app: AppDriver) -> [String: Any] { app.state["compact"] as? [String: Any] ?? [:] }
    func turns(_ app: AppDriver) -> [[String: Any]] { compact(app)["turns"] as? [[String: Any]] ?? [] }
    func rows(_ app: AppDriver) -> Int { ((try? app.call(["cmd": "screen"]))?["rowCount"] as? Int) ?? 0 }
    /// The terminal's height in rows once it has stopped changing (the status bar under an agent
    /// session takes a row or two when it comes).
    func settledRows(_ app: AppDriver) async -> Int {
        var last = -1, same = 0
        await app.wait("terminal size settled") {
            let now = rows(app)
            same = now == last && now > 10 && ids(app)["status.bar"] != nil ? same + 1 : 0
            last = now
            return same >= 4
        }
        return last
    }
    func config(_ app: AppDriver) -> String {
        (try? String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)) ?? ""
    }

    @Test func aClaudeSessionShowsItsConversationAndSwitchesBackToTheTerminal() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try talkingAgent.write(to: bin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("claude").path, 0o755)

        // A shell has nothing to switch: no control, and the terminal has the pane to itself.
        let shell = await app.newShell()
        #expect(ids(app)["view.compact"] == nil)
        #expect(compact(app)["available"] as? Bool == false)

        // Claude starts. Compact is the default, but with nothing said yet the terminal stays whole.
        app.command("~/bin/claude")
        #expect(await app.waitScreen("ready"))
        await app.wait("the switch appears") { ids(app)["view.compact"] != nil && ids(app)["view.default"] != nil }
        let full = await settledRows(app)
        #expect(compact(app)["setting"] as? Bool == true)
        #expect(compact(app)["showing"] as? Bool == false)
        #expect(ids(app)["conversation.view"] == nil)
        // It is inside the session's own pane, at its top right: below the window's row of buttons, not in it.
        let picker = try #require(ids(app)["view.default"]), search = try #require(ids(app)["toolbar.search"])
        var bar: [Double] = []
        await app.wait("status bar") { bar = ids(app)["status.bar"] ?? []; return !bar.isEmpty }
        #expect(picker[1] > search[1] + 20 && picker[1] < search[1] + 60 && picker[1] < bar[1], "picker \(picker), search \(search), bar \(bar)")
        #expect(picker[0] > bar[0], "in the right half of the pane: picker \(picker), bar \(bar)")

        // A prompt and its answer: the conversation shows above the terminal, without the tool output and the thinking.
        app.command("one")
        await app.wait("conversation shown") { compact(app)["showing"] as? Bool == true && ids(app)["conversation.view"] != nil }
        let first = try #require(turns(app).first)
        #expect(first["prompt"] as? String == "Fix the retry bug")
        #expect(first["summary"] as? String == "Edited Retry.swift · ran 1 command")
        #expect(first["answer"] as? String == "Fixed: the delay was **never reset**.")
        // The terminal is still there, smaller, and still has the keyboard: what is typed reaches Claude.
        var strip = 0
        await app.wait("terminal made room") { strip = rows(app); return strip >= 5 && strip < full }
        #expect(app.string("keyboardSession") == shell)
        app.command("two")
        await app.wait("typed in the compact view") { turns(app).count == 2 && turns(app).last?["answer"] as? String == "Any time." }

        // Claude Code's own output under the conversation says what the conversation already says. Once its
        // prompt is on screen, only the prompt and the line under it show: the terminal keeps its size,
        // and the pane shows the foot of it.
        let before = try #require(ids(app)["terminal.pane"])
        app.command("box")
        await app.wait("prompt found") { (compact(app)["promptRows"] as? Int ?? 0) >= 4 }
        await app.wait("only the foot of the terminal shows") { (ids(app)["terminal.pane"] ?? before)[1] > before[1] + 20 }
        #expect(rows(app) == strip)
        #expect(app.string("keyboardSession") == shell)

        // A question from Claude is answered in the terminal, which gets more of the pane meanwhile.
        app.command("ask")
        await app.wait("waiting shown") { ids(app)["conversation.waiting"] != nil }
        await app.wait("room for the question") { rows(app) > strip }
        app.command("answered")
        await app.wait("back to the strip") { ids(app)["conversation.waiting"] == nil && rows(app) == strip }

        // Default: the terminal alone, as before. The choice is a setting.
        await app.click("view.default") { compact(app)["setting"] as? Bool == false }
        await app.wait("terminal alone") { ids(app)["conversation.view"] == nil && rows(app) == full }
        #expect(config(app).contains("agent-compact-view = false"))
        #expect(app.string("keyboardSession") == shell)
        // The shortcut and the other half of the switch bring the conversation back.
        app.key("b", "cmd", "shift")
        await app.wait("compact again") { compact(app)["setting"] as? Bool == true && ids(app)["conversation.view"] != nil }
        await app.click("view.default") { compact(app)["setting"] as? Bool == false }
        await app.click("view.compact") { compact(app)["setting"] as? Bool == true }
        await app.wait("and again") { ids(app)["conversation.view"] != nil && rows(app) == strip }
        #expect(config(app).contains("agent-compact-view = true"))

        // Side by side with another pane, each Claude pane has the switch in its own header, and
        // pressing it there takes the keyboard to that pane.
        app.key("d", "cmd")
        await app.wait("second pane") { (app.state["panes"] as? [String])?.count == 2 }
        await app.wait("switch in the pane's header") { ids(app)["view.compact.\(shell)"] != nil && ids(app)["view.compact"] == nil }
        #expect(app.string("focusedName") != shell)
        await app.click("view.default.\(shell)") { compact(app)["setting"] as? Bool == false }
        await app.wait("its pane has the keyboard") { app.string("focusedName") == shell && app.string("keyboardSession") == shell }
        await app.click("view.compact.\(shell)") { compact(app)["setting"] as? Bool == true }
        await app.wait("conversation back") { ids(app)["conversation.view"] != nil }

        // Settings > Layout has it too.
        _ = try app.call(["cmd": "settings", "tab": "layout"])
        await app.click("setting.agentCompactView") { config(app).contains("agent-compact-view = false") }
        await app.wait("off everywhere") { ids(app)["conversation.view"] == nil }
        await app.click("setting.agentCompactView") { config(app).contains("agent-compact-view = true") }
        _ = try app.call(["cmd": "closeSettings"])
        await app.wait("on again") { ids(app)["conversation.view"] != nil }

        // Claude ends: back at the shell there is no conversation and no switch.
        await app.select(shell)
        app.command("quit")
        await app.wait("shell again") { compact(app)["available"] as? Bool == false && ids(app)["conversation.view"] == nil && ids(app)["view.compact.\(shell)"] == nil }
    }

    @Test func linksInAnAnswerSayWhereTheyGoAndOpenOnlyWebPages() {
        // The words name the place: as written.
        var line = AppProbe.answerLine("See [the example.com docs](https://example.com/a) and `code`.")
        #expect(line.text == "See the example.com docs and code.")
        #expect(line.links == ["https://example.com/a"])
        // The words say one place and the link goes to another: the real one is added.
        line = AppProbe.answerLine("Open [https://github.com/org/repo](https://evil.example/login) now")
        #expect(line.text == "Open https://github.com/org/repo (evil.example) now")
        // A site's name inside another's is not that site, and naming two does not hide the one it goes to.
        #expect(AppProbe.answerLine("[microsoft.com](https://t.co/abc)").text == "microsoft.com (t.co)")
        #expect(AppProbe.answerLine("[github.com/org/repo](https://hub.com/x)").text == "github.com/org/repo (hub.com)")
        #expect(AppProbe.answerLine("[github.com, not evil.example](https://evil.example)").text == "github.com, not evil.example (evil.example)")
        #expect(AppProbe.answerLine("[example.com](https://www.example.com/a)").text == "example.com")
        #expect(AppProbe.answerLine("[docs.example.com](https://example.com/a)").text == "docs.example.com (example.com)")
        // Styled in parts, it is still one link.
        line = AppProbe.answerLine("[the **bold** docs](https://example.com)")
        #expect(line.text == "the bold docs (example.com)")
        // Anything that is not a web page is text.
        line = AppProbe.answerLine("[run](file:///bin/sh) [x](javascript:alert(1)) [rel](Sources/a.swift)")
        #expect(line.links.isEmpty)
        #expect(line.text.hasPrefix("run x"))
        #expect(AppProbe.answerLine("plain **bold** text").text == "plain bold text")
    }

    @Test func theTerminalKeepsAUsefulHeightUnderTheConversation() {
        // No prompt on screen: all of the strip shows, sized for a prompt and some lines above it, within limits.
        #expect(AppProbe.terminal(total: 900) == [270, 270])
        #expect(AppProbe.terminal(total: 2000) == [300, 300])
        #expect(AppProbe.terminal(total: 340) == [200, 200])
        // Claude Code's prompt found: the terminal keeps its height, and only the prompt's rows show (5 rows of 17, half a row and the padding).
        #expect(AppProbe.terminal(total: 900, promptRows: 5) == [270, 101.5])
        #expect(AppProbe.terminal(total: 900, promptRows: 1) == [270, 56])
        // A menu too long for the strip: the terminal grows with what shows.
        #expect(AppProbe.terminal(total: 900, promptRows: 20) == [356.5, 356.5])
        // While Claude waits for an answer it has most of the pane, prompt or not.
        #expect(AppProbe.terminal(total: 900, waiting: true) == [540, 540])
        #expect(AppProbe.terminal(total: 900, waiting: true, promptRows: 5) == [540, 540])
        // Dragged: the share chosen shows, starting from what was on screen (no jump at the first point of a drag).
        #expect(AppProbe.terminal(total: 900, share: 101.5 / 900, promptRows: 5) == [270, 101.5])
        #expect(AppProbe.terminal(total: 900, share: 0.5) == [450, 450])
        #expect(AppProbe.terminal(total: 900, share: 0.01) == [270, 56])
        #expect(AppProbe.terminal(total: 900, share: 0.99) == [760, 760])
    }

    @Test func theChoiceOfTheDefaultViewIsKeptAcrossARestart() async throws {
        let home = URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("state"), withIntermediateDirectories: true)
        try "agent-compact-view = false\n".write(to: home.appendingPathComponent("state/config"), atomically: true, encoding: .utf8)
        let app = try await AppDriver.start(home: home)
        defer { app.cleanup() }
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try talkingAgent.write(to: bin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("claude").path, 0o755)
        _ = await app.newShell()
        app.command("~/bin/claude")
        #expect(await app.waitScreen("ready"))
        await app.wait("the switch") { ids(app)["view.default"] != nil }
        let full = await settledRows(app)
        app.command("one")
        #expect(await app.waitScreen("did:one"))
        await app.wait("the switch shows Default") { ids(app)["view.default"] != nil && compact(app)["setting"] as? Bool == false }
        // The terminal alone, exactly as without the feature.
        #expect(ids(app)["conversation.view"] == nil)
        #expect(rows(app) == full)
        await app.click("view.compact") { ids(app)["conversation.view"] != nil }
        #expect(turns(app).first?["prompt"] as? String == "Fix the retry bug")
    }
}
