import Foundation
import Testing
@testable import SplashdownCore

/// The compact view's reading of a Claude Code transcript: what was asked and answered is kept,
/// the work in between is one line, and everything written for the model or the file is left out.
@Suite struct ConversationTests {
    static func line(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), encoding: .utf8)! + "\n"
    }

    static func user(_ content: Any, _ more: [String: Any] = [:]) -> String {
        line(["type": "user", "timestamp": "2026-11-29T10:00:00.000Z", "message": ["role": "user", "content": content]].merging(more) { $1 })
    }

    static func assistant(_ blocks: [[String: Any]], _ more: [String: Any] = [:], model: String = "claude-fable-5-2") -> String {
        line(["type": "assistant", "timestamp": "2026-11-29T10:00:05.000Z",
              "message": ["role": "assistant", "model": model, "content": blocks]].merging(more) { $1 })
    }

    static func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
    static func tool(_ name: String, _ input: [String: Any], id: String = UUID().uuidString) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }
    static func result(_ id: String, _ content: String = "ok", error: Bool = false) -> [[String: Any]] {
        [["type": "tool_result", "tool_use_id": id, "content": content, "is_error": error]]
    }

    func read(_ lines: [String]) -> [ConversationTurn] {
        var reader = ConversationReader()
        reader.ingest(Data(lines.joined().utf8))
        return reader.turns
    }

    @Test func aTurnIsThePromptTheWorkInOneLineAndTheAnswer() {
        let turns = read([
            Self.user("Fix the retry bug", ["origin": ["kind": "human"]]),
            Self.assistant([["type": "thinking", "thinking": "hmm, secret thoughts"]]),
            Self.assistant([Self.text("Let me look at the code.")]),
            Self.assistant([Self.tool("Read", ["file_path": "/p/src/Retry.swift"], id: "t1")]),
            Self.user(Self.result("t1", "file content, a lot of it"), ["toolUseResult": ["file": "x"]]),
            Self.assistant([Self.tool("Grep", ["pattern": "withRetry"], id: "t2")]),
            Self.user(Self.result("t2")),
            Self.assistant([Self.tool("Edit", ["file_path": "/p/src/Retry.swift", "old_string": "a", "new_string": "b"], id: "t3")]),
            Self.user(Self.result("t3")),
            Self.assistant([Self.tool("Write", ["file_path": "/p/Tests/RetryTests.swift", "content": "…"], id: "t4")]),
            Self.user(Self.result("t4")),
            Self.assistant([Self.tool("Bash", ["command": "swift test --filter Retry", "description": "Run the retry tests"], id: "t5")]),
            Self.user(Self.result("t5", "exit 1", error: true)),
            Self.assistant([Self.tool("Bash", ["command": "swift test\n--filter Retry"], id: "t6")]),
            Self.user(Self.result("t6")),
            Self.assistant([Self.text("Fixed: the delay was **never reset**.")]),
            Self.assistant([Self.text("All 14 tests pass.")]),
            Self.line(["type": "system", "subtype": "turn_duration", "durationMs": 409_706, "timestamp": "2026-11-29T10:07:00.000Z"]),
        ])
        #expect(turns.count == 1)
        let turn = turns[0]
        #expect(turn.opening == .prompt)
        #expect(turn.prompt == "Fix the retry bug")
        #expect(turn.at != nil)
        #expect(turn.answer == ["Fixed: the delay was **never reset**.", "All 14 tests pass."])
        #expect(turn.summary == "6m 50s · Edited Retry.swift, RetryTests.swift · 2 commands run · read 1 file · 1 search · 1 failed")
        #expect(turn.highlights.isEmpty)
        // What was said on the way and each step, in order, for whoever opens the line.
        #expect(turn.work == [
            .text("Let me look at the code."),
            .step(ConversationStep(kind: .read, text: "Read Retry.swift", target: "/p/src/Retry.swift")),
            .step(ConversationStep(kind: .search, text: "Searched for “withRetry”")),
            .step(ConversationStep(kind: .edit, text: "Edited Retry.swift", target: "/p/src/Retry.swift")),
            .step(ConversationStep(kind: .edit, text: "Wrote RetryTests.swift", target: "/p/Tests/RetryTests.swift")),
            .step(ConversationStep(kind: .command, text: "Ran: Run the retry tests", failed: true)),
            .step(ConversationStep(kind: .command, text: "Ran: swift test --filter Retry")),
        ])
        // Thinking and tool output are nowhere.
        #expect(!"\(turn)".contains("secret thoughts") && !"\(turn)".contains("file content"))
    }

    @Test func whatIsWrittenForTheModelIsNotAPrompt() {
        let turns = read([
            Self.user("<system-reminder>\nThe user named this session x.\n</system-reminder>", ["isMeta": true]),
            Self.user("This session is being continued from a previous conversation…", ["isCompactSummary": true, "isVisibleInTranscriptOnly": true]),
            Self.user("<local-command-caveat>The command below was run directly…</local-command-caveat>", ["isMeta": true]),
            Self.user("<bash-stdout>(Bash completed with no output)</bash-stdout><bash-stderr></bash-stderr>"),
            Self.user("what subagents say", ["isSidechain": true]),
            Self.user([["type": "text", "text": "Base directory for this skill: /x"]], ["isMeta": true]),
            Self.assistant([Self.text("No response requested.")], model: "<synthetic>"),
            Self.line(["type": "system", "subtype": "stop_hook_summary", "timestamp": "2026-11-29T10:00:00.000Z"]),
            Self.line(["type": "system", "subtype": "informational", "content": "Compacted while idle", "timestamp": "2026-11-29T10:00:00.000Z"]),
            Self.line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": "<agent-message from=\"a\">report</agent-message>",
                                                             "commandMode": "prompt", "origin": ["kind": "peer", "from": "a"]]]),
            Self.line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": "<task-notification>x</task-notification>",
                                                             "commandMode": "task-notification", "origin": ["kind": "task-notification"]]]),
            Self.line(["type": "api-request-blob", "message": ["role": "user", "content": [["type": "text", "text": "\"type\":\"user\" looks like a prompt"]]]]),
            Self.line(["type": "custom-title", "customTitle": "hello"]),
            "not json at all \"type\":\"user\"\n",
        ])
        #expect(turns.isEmpty, "\(turns)")
    }

    @Test func workSetOffByATaskOrAnotherAgentIsKeptApartFromTheAnswer() {
        let turns = read([
            Self.user("Start the build in the background"),
            Self.assistant([Self.tool("Bash", ["command": "make &", "description": "Start the build"], id: "b1")]),
            Self.user(Self.result("b1")),
            Self.assistant([Self.text("Started. I will tell you when it is done.")]),
            // Reports in a row, in the old form and the new, then what Claude made of them.
            Self.line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": "<agent-message from=\"a\">report</agent-message>",
                                                             "commandMode": "prompt", "origin": ["kind": "peer", "from": "a"]]]),
            Self.user("<task-notification>\n<task-id>abc</task-id>\n</task-notification>"),
            Self.user("Another Claude session sent a message:\n<cross-session-message from=\"x\">hi</cross-session-message>", ["origin": ["kind": "peer", "from": "x"]]),
            Self.user("<task-notification>\n<task-id>abd</task-id>\n</task-notification>", ["origin": ["kind": "task-notification"]]),
            Self.assistant([Self.tool("Read", ["file_path": "/p/build.log"], id: "r1")]),
            // In the middle of the work it is part of the work.
            Self.user("<task-notification>\n<task-id>abe</task-id>\n</task-notification>", ["origin": ["kind": "task-notification"], "isMeta": true]),
            Self.assistant([Self.text("The build passed.")]),
            // One nothing came of leaves no trace.
            Self.user("<agent-message from=\"a\">report</agent-message>"),
            Self.line(["type": "system", "subtype": "scheduled_task_fire", "content": "Claude resuming /loop wakeup", "timestamp": "2026-11-29T11:00:00.000Z"]),
            Self.user("Thanks"),
        ])
        #expect(turns.map(\.opening) == [.prompt, .event, .prompt])
        #expect(turns[0].answer == ["Started. I will tell you when it is done."])
        #expect(turns[1].prompt == "Another agent reported back")
        #expect(turns[1].answer == ["The build passed."])
        #expect(turns[1].summary == "Read 1 file")
        #expect(turns[2].prompt == "Thanks")
    }

    @Test func promptsKeepWhatWasTypedAndLoseTheWrapping() {
        let turns = read([
            Self.user("\n\n<pasted_content id=\"5b59\">\nMake the output compact\n</pasted_content id=\"5b59\">\n\nand push"),
            Self.user([["type": "text", "text": "[Image #4] the branch is wrong"], ["type": "image", "source": ["type": "base64", "data": "AAAA"]]]),
            Self.user("Do it<system-reminder>\nremember the rules\n</system-reminder>"),
            Self.user("<command-name>/model</command-name>\n            <command-message>model</command-message>\n            <command-args></command-args>"),
            Self.user("<local-command-stdout>Set model to \u{1b}[1mFable 5.2\u{1b}[22m</local-command-stdout>"),
            Self.line(["type": "system", "subtype": "local_command", "isMeta": false, "timestamp": "2026-11-29T10:00:00.000Z",
                       "content": "<command-name>/rename</command-name>\n<command-message>rename</command-message>\n<command-args>claude window output</command-args>"]),
            Self.user("<command-message>code-review</command-message>\n<command-name>/code-review</command-name>\n<command-args>high</command-args>"),
            Self.user("<bash-input> killall Dock</bash-input>"),
        ])
        #expect(turns.map(\.prompt) == ["Make the output compact\n\n\nand push", "[Image #4] the branch is wrong", "Do it", "/model",
                                        "/rename claude window output", "/code-review high", "! killall Dock"])
        #expect(turns.map(\.opening) == [.prompt, .prompt, .prompt, .command, .command, .command, .command])
        #expect(turns[3].entries == [.note("Set model to Fable 5.2")])
    }

    @Test func aPromptTypedWhileClaudeWorksIsShownOnce() {
        let queued: [String: Any] = ["type": "attachment", "timestamp": "2026-11-29T10:00:09.000Z",
                                      "attachment": ["type": "queued_command", "prompt": "push to main when done", "commandMode": "prompt",
                                                     "origin": ["kind": "human"], "timestamp": "2026-11-29T10:00:08.000Z"]]
        let turns = read([
            Self.user("Build it"),
            Self.assistant([Self.tool("Bash", ["command": "make"], id: "b1")]),
            Self.line(queued),
            Self.user("push to main when done", ["origin": ["kind": "human"]]),
            Self.user(Self.result("b1")),
            Self.assistant([Self.text("Built and pushed.")]),
        ])
        #expect(turns.map(\.prompt) == ["Build it", "push to main when done"])
        #expect(turns[1].answer == ["Built and pushed."])
        #expect(turns[0].summary == "Ran 1 command")
    }

    @Test func questionsPlansInterruptionsAndErrorsAreShown() {
        let turns = read([
            Self.user("Rename Realm to Context"),
            Self.assistant([Self.tool("AskUserQuestion", ["questions": [["question": "Which browser?", "header": "Chrome", "options": []]]], id: "q1")]),
            Self.user(Self.result("q1", "Your questions have been answered"), ["toolUseResult": ["answers": ["Which browser?": "Browser 2"]]]),
            Self.assistant([Self.tool("ExitPlanMode", ["plan": "# Plan\n\n1. Rename the type"], id: "p1")]),
            Self.user(Self.result("p1", "User has approved your plan.")),
            Self.assistant([Self.tool("Edit", ["file_path": "/p/Models.swift"], id: "e1")]),
            Self.user([["type": "text", "text": "[Request interrupted by user for tool use]"]]),
            Self.assistant([Self.text("API Error: Your computer went to sleep mid-response.")], ["isApiErrorMessage": true], model: "<synthetic>"),
            Self.line(["type": "system", "subtype": "away_summary", "timestamp": "2026-11-29T10:00:00.000Z",
                       "content": "The plan is ready. Say go. (turn off recaps in /config)"]),
        ])
        #expect(turns.count == 1)
        #expect(turns[0].highlights == [
            .note("Claude asked: Which browser?"),
            .note("You answered: Browser 2"),
            .plan("# Plan\n\n1. Rename the type"),
            .note("You stopped Claude before it used a tool."),
            .problem("API Error: Your computer went to sleep mid-response."),
            .note("Recap: The plan is ready. Say go."),
        ])
        // Shown where they came: nothing here is an answer, so all of it follows the work line in order.
        #expect(turns[0].shown == turns[0].highlights)
        // The question and the plan are not counted as steps; the edit is.
        #expect(turns[0].summary == "Edited Models.swift")
        #expect(turns[0].answer.isEmpty)
    }

    @Test func aTurnStillAtWorkShowsTheLastThingSaid() {
        var reader = ConversationReader()
        reader.ingest(Data((Self.user("Go") + Self.assistant([Self.text("First I read the plan.")])
            + Self.assistant([Self.tool("Read", ["file_path": "/p/PLAN.md"], id: "r1")])).utf8))
        #expect(reader.turns[0].answer == ["First I read the plan."])
        #expect(reader.turns[0].work == [.step(ConversationStep(kind: .read, text: "Read PLAN.md", target: "/p/PLAN.md"))])
        // More work, then the real answer: what was said on the way moves into the work.
        reader.ingest(Data((Self.user(Self.result("r1")) + Self.assistant([Self.text("Now the tests.")])
            + Self.assistant([Self.tool("Bash", ["command": "swift test"], id: "b1")]) + Self.assistant([Self.text("Done.")])).utf8))
        #expect(reader.turns[0].answer == ["Done."])
        #expect(reader.turns[0].work.count == 4)
        #expect(reader.turns[0].summary == "Ran 1 command · read 1 file")
    }

    @Test func compactionMarksAPlaceAndWorkAfterACommandStandsAlone() {
        let turns = read([
            Self.user("Old question"),
            Self.assistant([Self.text("Old answer")]),
            Self.line(["type": "system", "subtype": "compact_boundary", "content": "Conversation compacted", "timestamp": "2026-11-29T10:00:00.000Z"]),
            Self.user("Summary of everything before", ["isCompactSummary": true]),
            Self.user("<command-name>/loop</command-name><command-args></command-args>"),
            Self.assistant([Self.text("Looping.")]),
        ])
        #expect(turns.map(\.opening) == [.prompt, .none, .command, .none])
        #expect(turns[1].entries == [.note("The conversation before this was summarised to make room.")])
        #expect(turns[3].answer == ["Looping."])
    }

    @Test func stepsOfOtherToolsReadAsOneLine() {
        let turns = read([
            Self.user("Research"),
            Self.assistant([Self.tool("WebSearch", ["query": "best terminal 2026"]), Self.tool("WebFetch", ["url": "https://example.com/a/b"]),
                            Self.tool("Agent", ["description": "Survey prior art", "prompt": "long"]), Self.tool("Skill", ["skill": "dataviz"]),
                            Self.tool("mcp__claude-in-chrome__tabs_context_mcp", [:]), Self.tool("TodoWrite", ["todos": []]),
                            Self.tool("NotebookEdit", ["notebook_path": "/p/a.ipynb"]), Self.tool("Glob", ["pattern": "**/*.swift"]),
                            Self.tool("Read", ["file_path": "/p/a.txt"]), Self.tool("Read", ["file_path": "/p/a.txt"]), Self.tool("Bash", [:])]),
        ])
        #expect(turns[0].steps.map(\.text) == [
            "Searched the web: best terminal 2026", "Read example.com", "Subagent: Survey prior art", "Used the skill dataviz",
            "claude-in-chrome: tabs context mcp", "TodoWrite", "Edited a.ipynb", "Searched for “**/*.swift”", "Read a.txt", "Read a.txt", "Ran: a command",
        ])
        #expect(turns[0].summary == "Edited a.ipynb · ran 1 command · read 1 file · 1 search · 2 web lookups · 1 subagent · 3 other steps")
    }

    @Test func theFileIsReadAsItGrowsAndFromTheTopWhenReplaced() throws {
        let path = NSTemporaryDirectory() + "bf-conversation-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var reader = ConversationReader()
        let scan1 = reader.scan(path: path)
        #expect(scan1 == false)
        let first = Self.user("One") + Self.assistant([Self.text("Answer one")])
        let half = Self.user("Two")
        try (first + String(half.prefix(20))).write(toFile: path, atomically: false, encoding: .utf8)
        let scan2 = reader.scan(path: path)
        #expect(scan2)
        #expect(reader.turns.map(\.prompt) == ["One"])
        let scan3 = reader.scan(path: path)
        #expect(scan3 == false)
        // The rest of the line arrives.
        let handle = try #require(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(half.dropFirst(20).utf8))
        try handle.close()
        let scan4 = reader.scan(path: path)
        #expect(scan4)
        #expect(reader.turns.map(\.prompt) == ["One", "Two"])
        // A shorter file in its place is another conversation.
        try Self.user("New").write(toFile: path, atomically: false, encoding: .utf8)
        let scan5 = reader.scan(path: path)
        #expect(scan5)
        #expect(reader.turns.map(\.prompt) == ["New"])
    }

    @Test func hugeToolOutputIsPassedOverAndLongConversationsLoseTheirOldestTurns() {
        var reader = ConversationReader()
        reader.ingest(Data((Self.user("Read it") + Self.assistant([Self.tool("Read", ["file_path": "/p/big.bin"], id: "big")])
            + Self.user(Self.result("big", String(repeating: "x", count: 60_000), error: true))).utf8))
        // Too large to be worth parsing, but a failure is never hidden.
        #expect(reader.turns[0].steps.map(\.failed) == [true])
        reader.ingest(Data((Self.assistant([Self.tool("Read", ["file_path": "/p/big2.bin"], id: "big2")])
            + Self.user(Self.result("big2", String(repeating: "y", count: 60_000) + " \"is_error\":true"))).utf8))
        #expect(reader.turns[0].steps.map(\.failed) == [true, false])
        // Two results on one large line: which failed is not guessed.
        reader.ingest(Data((Self.assistant([Self.tool("Bash", ["command": "a"], id: "p1"), Self.tool("Bash", ["command": "b"], id: "p2")])
            + Self.user(Self.result("p1", String(repeating: "z", count: 60_000)) + Self.result("p2", "no", error: true))).utf8))
        #expect(reader.turns[0].steps.map(\.failed) == [true, false, false, false])
        var lines = ""
        for index in 0..<(ConversationReader.maxTurns + 25) { lines += Self.user("Prompt \(index)") }
        reader.ingest(Data(lines.utf8))
        #expect(reader.turns.count == ConversationReader.maxTurns)
        #expect(reader.turns.last?.prompt == "Prompt \(ConversationReader.maxTurns + 24)")
        #expect(Set(reader.turns.map(\.id)).count == ConversationReader.maxTurns)
    }

    @Test func aPromptTakenBackGoesWithAllThatCameOfIt() {
        let turns = read([
            Self.user("Keep this", ["uuid": "u1", "parentUuid": "root"]),
            Self.assistant([Self.text("Kept.")], ["uuid": "a1", "parentUuid": "u1"]),
            Self.user("Do it the slow way", ["uuid": "u2", "parentUuid": "a1"]),
            Self.assistant([Self.tool("Bash", ["command": "sleep 100"], id: "s1")], ["uuid": "a2", "parentUuid": "u2"]),
            Self.user("And one more thing", ["uuid": "u3", "parentUuid": "a2"]),
            // Rewound to after "Kept." and asked again.
            Self.user("Do it the fast way", ["uuid": "u4", "parentUuid": "a1"]),
            Self.assistant([Self.text("Done fast.")], ["uuid": "a3", "parentUuid": "u4"]),
            // The same words again later are another prompt, not a second try.
            Self.user("Do it the fast way", ["uuid": "u5", "parentUuid": "a3"]),
        ])
        #expect(turns.map(\.prompt) == ["Keep this", "Do it the fast way", "Do it the fast way"])
        #expect(turns[1].answer == ["Done fast."])
        #expect(turns[1].summary == nil)
    }

    @Test func whatClaudeCodePutsBesideAPromptDoesNotHideIt() {
        let turns = read([
            Self.user([["type": "text", "text": "<ide_opened_file>The user opened Retry.swift</ide_opened_file>"],
                       ["type": "text", "text": "Fix the retry bug"]]),
            Self.user("<ide_selection>lines 1-3</ide_selection>\nAnd this part too"),
            // The tag as a word the user wrote is kept.
            Self.user("Why does the transcript contain <system-reminder> blocks?"),
            Self.user("<system-reminder> what is this?"),
        ])
        #expect(turns.map(\.prompt) == ["Fix the retry bug", "And this part too", "Why does the transcript contain <system-reminder> blocks?",
                                        "<system-reminder> what is this?"])
    }

    @Test func whatCameAfterTheAnswerIsShownAfterIt() {
        let turns = read([
            Self.user("Go"),
            Self.assistant([Self.text("On my way.")]),
            Self.assistant([Self.tool("Bash", ["command": "make"], id: "m1")]),
            Self.user([["type": "text", "text": "[Request interrupted by user]"]]),
            Self.assistant([Self.text("Done: it builds.")]),
            Self.assistant([Self.text("API Error: overloaded")], ["isApiErrorMessage": true], model: "<synthetic>"),
            Self.assistant([Self.text("And the tests pass\u{202E} too.\u{07}")]),
        ])
        #expect(turns[0].shown == [.note("You interrupted Claude."), .text("Done: it builds."), .problem("API Error: overloaded"),
                                   .text("And the tests pass too.")])
        #expect(turns[0].work == [.text("On my way."), .step(ConversationStep(kind: .command, text: "Ran: make"))])
    }

    @Test func aQueuedPromptWithAPictureIsStillAPrompt() {
        let turns = read([
            Self.user("Build it"),
            Self.assistant([Self.tool("Bash", ["command": "make"], id: "b1")]),
            Self.line(["type": "attachment", "attachment": ["type": "queued_command", "commandMode": "prompt", "origin": ["kind": "human"],
                                                             "prompt": [["type": "text", "text": "use this screenshot [Image #1]"],
                                                                        ["type": "image", "source": ["type": "base64", "data": "AAAA"]]]]]),
            Self.assistant([Self.text("Used it.")]),
        ])
        #expect(turns.map(\.prompt) == ["Build it", "use this screenshot [Image #1]"])
        #expect(turns[1].answer == ["Used it."])
    }

    @Test func thePromptAtTheFootOfClaudesScreenIsFound() {
        let rule = String(repeating: "─", count: 80)
        let output = ["⏺ - Red", "  - Blue", "", "✻ Crunched for 2s", ""]
        // The box and the line under it: four rows, five with the blank row Claude Code leaves.
        #expect(ClaudeScreen.promptRows(in: output + [rule, "❯ ", rule, "  ⏵⏵ auto mode on"]) == 4)
        #expect(ClaudeScreen.promptRows(in: output + [String(repeating: "─", count: 60) + " my session ─", "❯ two", "  lines", rule, "", "  ⏵⏵ auto mode on"]) == 6)
        // A menu open under the prompt is part of it.
        #expect(ClaudeScreen.promptRows(in: output + [rule, "❯ /mo", rule, "  /model", "  /mobile", "  /more"]) == 6)
        // A rule in the answer above is not the box.
        #expect(ClaudeScreen.promptRows(in: [rule, "text", "more", "x", rule, "❯ ", rule, " mode"]) == 4)
        // No box: a question is up, a shell, an empty screen, a single rule, one far up the screen.
        #expect(ClaudeScreen.promptRows(in: ["Do you want to proceed?", "❯ 1. Yes", "  2. No"]) == nil)
        #expect(ClaudeScreen.promptRows(in: ["user@mac ~ % ls", "a  b"]) == nil)
        #expect(ClaudeScreen.promptRows(in: []) == nil)
        #expect(ClaudeScreen.promptRows(in: output + [rule, "❯ "]) == nil)
        #expect(ClaudeScreen.promptRows(in: [rule, "❯ ", rule] + Array(repeating: "x", count: 20)) == nil)
        #expect(ClaudeScreen.promptRows(in: ["── short", "x", "── short"]) == nil)
        // Two rules around something that is not the prompt: an answer's table, a question's frame.
        #expect(ClaudeScreen.promptRows(in: output + [rule, "Do you want to proceed?", "  1. Yes", rule, "Esc to cancel"]) == nil)
        #expect(ClaudeScreen.promptRows(in: output + [rule, "", rule, " mode"]) == nil)
        // Other marks Claude Code starts the line with.
        #expect(ClaudeScreen.promptRows(in: output + [rule, "! ls", rule, "  ! for bash mode"]) == 4)
    }

    @Test func durationsReadAsPeopleSayThem() {
        #expect(ConversationTurn.duration(42) == "42s")
        #expect(ConversationTurn.duration(409) == "6m 49s")
        #expect(ConversationTurn.duration(3_900) == "1h 05m")
    }

    @Test func theSettingIsReadWrittenAndOnByDefault() {
        #expect(Settings().agentCompactView)
        let parsed = ConfigFile.parse("agent-compact-view = false\n")
        #expect(parsed.settings.agentCompactView == false)
        #expect(ConfigFile.serialize(parsed.settings).contains("agent-compact-view = false"))
        #expect(ConfigFile.serialize(Settings()).contains("agent-compact-view = true"))
        #expect(KeyActions.all.contains { $0.name == "toggle_compact_view" && $0.defaults == ["cmd+shift+b"] })
    }
}

@Suite struct MarkdownBlocksTests {
    @Test func anAnswerIsSplitIntoItsBlocks() {
        let text = """
        # Result

        The fix is in `Retry.swift`.
        It took two tries.

        - first
          continued
        - [x] done
          - nested
        1. one
        2) two

        ```swift
        let a = 1

        let b = 2
        ```

        | File | Lines |
        |---|---:|
        | a.swift | 10 |
        | b `x|y` | 2 | extra |
        | short |

        > quoted
        > again

        ---
        after
        """
        #expect(Markdown.blocks(text) == [
            .heading(level: 1, text: "Result"),
            .paragraph("The fix is in `Retry.swift`.\nIt took two tries."),
            .item(depth: 0, marker: "•", text: "first\ncontinued"),
            .item(depth: 0, marker: "☑", text: "done"),
            .item(depth: 1, marker: "•", text: "nested"),
            .item(depth: 0, marker: "1.", text: "one"),
            .item(depth: 0, marker: "2.", text: "two"),
            .code(language: "swift", text: "let a = 1\n\nlet b = 2"),
            .table(header: ["File", "Lines"], rows: [["a.swift", "10"], ["b `x|y`", "2"], ["short", ""]]),
            .quote("quoted\nagain"),
            .rule,
            .paragraph("after"),
        ])
    }

    @Test func oddMarkdownStaysReadable() {
        // A fence never closed takes the rest; text that only looks like a list or a heading stays text.
        #expect(Markdown.blocks("```\nopen") == [.code(language: "", text: "open")])
        #expect(Markdown.blocks("#hashtag\n2026. A year\n-dash\n*emphasis* here") == [.paragraph("#hashtag\n2026. A year\n-dash\n*emphasis* here")])
        #expect(Markdown.blocks("| not | a table |\nnext") == [.paragraph("| not | a table |\nnext")])
        #expect(Markdown.blocks("   - item\n      ```\n      code\n      ```") == [.item(depth: 1, marker: "•", text: "item"), .code(language: "", text: "code")])
        #expect(Markdown.blocks("") == [])
        #expect(Markdown.blocks("a\r\n\r\nb") == [.paragraph("a"), .paragraph("b")])
        #expect(Markdown.blocks("**bold** start\n***") == [.paragraph("**bold** start"), .rule])
        #expect(Markdown.blocks("## Working with C#\n# F#\n## Closed ##\n# #") == [
            .heading(level: 2, text: "Working with C#"), .heading(level: 1, text: "F#"), .heading(level: 2, text: "Closed"), .heading(level: 1, text: "#"),
        ])
    }
}
