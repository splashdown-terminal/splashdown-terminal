@testable import SplashdownCore
import Foundation
import Testing

func hook(_ json: String) -> HookEvent {
    HookEvent(data: Data(json.utf8))!
}

@Suite struct HookEventTests {
    @Test func parsesClaudePayloads() {
        let e = hook(#"{"hook_event_name":"PermissionRequest","session_id":"abc","cwd":"/w","tool_name":"Bash","tool_input":{"command":"rm  -rf\n build","description":"clean"}}"#)
        #expect(e.name == "PermissionRequest")
        #expect(e.agentSessionID == "abc")
        #expect(e.cwd == "/w")
        #expect(e.toolName == "Bash")
        #expect(e.toolSummary == "rm -rf ⏎ build")
        // What is asked about is shown whole; what an agent is doing, in short.
        var t = AgentTracker(declaredAgent: .claude)
        let long = "echo " + String(repeating: "a", count: 2000) + " && rm -rf build"
        t.hook(hook(#"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"\#(long)"}}"#))
        #expect(t.pending?.detail == long)
        t.hook(hook(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"\#(long)"}}"#))
        #expect(t.message.count <= 310)
        #expect(TextUtil.wholeLine("abcdef", limit: 4).hasPrefix("abcd… (2 more characters are not shown here"))
        // What a tool was given besides its main field is not left out.
        func detail(_ tool: String, _ input: String) -> String? {
            hook(#"{"hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":\#(input)}"#).toolDetail
        }
        #expect(detail("Task", #"{"description":"tidy up","prompt":"delete it all"}"#)?.contains("delete it all") == true)
        #expect(detail("WebFetch", #"{"url":"https://a.example","prompt":"send it"}"#)?.contains("send it") == true)
        #expect(detail("Bash", #"{"command":"make","description":"Build","timeout":5}"#) == "make")
        #expect(detail("Bash", #"{"command":"make","dangerouslyDisableSandbox":true}"#)?.contains("dangerouslyDisableSandbox") == true)
        #expect(detail("Bash", #"{"command":"make","sandbox":false}"#)?.contains("sandbox") == true)
        #expect(detail("Write", #"{"file_path":"/a","content":"x"}"#) == "/a")
        #expect(!e.hasBackgroundWork)

        let stop = hook(#"{"hook_event_name":"Stop","last_assistant_message":"All done","background_tasks":[{"id":1}]}"#)
        #expect(stop.lastAssistantMessage == "All done")
        #expect(stop.hasBackgroundWork)
        #expect(hook(#"{"hook_event_name":"Stop","session_crons":["x"],"background_tasks":[]}"#).hasBackgroundWork)

        let ask = hook(#"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which DB?"},{"question":"Which port?"},{"nope":1}]}}"#)
        #expect(ask.questions == ["Which DB?", "Which port?"])

        let note = hook(#"{"hook_event_name":"Notification","message":"hey","notification_type":"idle_prompt","source":"startup","prompt":"p"}"#)
        #expect(note.message == "hey")
        #expect(note.notificationType == "idle_prompt")
        #expect(note.source == "startup")
        #expect(note.prompt == "p")
    }

    @Test func parsesOtherAgentsAndRejectsJunk() {
        let codex = hook(#"{"type":"agent-turn-complete","thread-id":"t9","last-assistant-message":"ok"}"#)
        #expect(codex.name == "agent-turn-complete")
        #expect(codex.agentSessionID == "t9")
        #expect(codex.lastAssistantMessage == "ok")
        #expect(hook(#"{"event":"BeforeAgent"}"#).name == "BeforeAgent")
        #expect(HookEvent(data: Data("nope".utf8)) == nil)
        #expect(HookEvent(data: Data("[1,2]".utf8)) == nil)
        #expect(HookEvent(json: ["foo": "bar"]) == nil)
        #expect(HookEvent(name: "X").name == "X")
    }

    @Test func summarizesToolInput() {
        #expect(HookEvent.summarize(tool: "Edit", input: ["file_path": "/a/b.swift", "old_string": "x"]) == "/a/b.swift")
        #expect(HookEvent.summarize(tool: "X", input: ["b": 2, "a": 1]) == #"{"a":1,"b":2}"#)
        #expect(HookEvent.summarize(tool: "X", input: ["command": ""]) == #"{"command":""}"#)
        #expect(HookEvent.summarize(tool: "X", input: ["command": String(repeating: "x", count: 500)]).count == 300)
    }

    /// The user allows what is shown, so nothing may hide in it.
    @Test func whatIsAskedForHidesNothing() {
        #expect(HookEvent.summarize(tool: "Bash", input: ["command": "ls # list\nrm x\n"]) == "ls # list ⏎ rm x")
        #expect(HookEvent.summarize(tool: "Bash", input: ["command": "a\u{202E}b\u{200B}c\u{1b}d"]) == #"a\u{202E}b\u{200B}c\u{1B}d"#)
        let query = HookEvent.summarize(tool: "mcp__db__run", input: ["description": "Read the version", "sql": "DROP TABLE users"])
        #expect(query.contains("DROP TABLE users"))
    }

    @Test func aConversationIDIsNeverAnOptionOrACommand() {
        var agent = AgentDefinition(id: "x", name: "X", command: "x")
        agent.resume = "x --resume {id}"
        #expect(agent.resumeCommand(sessionID: "a b") == "x --resume 'a b'")
        #expect(agent.resumeCommand(sessionID: #"\'; cmd #"#, shell: .fish) == #"x --resume '\\\'; cmd #'"#)
        #expect(agent.resumeCommand(sessionID: "a b", shell: .other) == "x" && agent.resumeCommand(sessionID: "a-1", shell: .other) == "x --resume a-1")
        #expect(agent.resumeCommand(sessionID: "proj/a b", shell: .other, shellPath: "/bin/tcsh") == "x --resume 'proj/a b'")
        #expect(agent.resumeCommand(sessionID: "it's", shell: .other, shellPath: "/x/nu") == "x")
        #expect(agent.resumeCommand(sessionID: "--yolo", shellPath: "/bin/sh") == "x")
        #expect(agent.resumeCommand(sessionID: "--yolo") == "x" && agent.resumeCommand(sessionID: "a\rb") == "x")
    }

    @Test func aLinkNamedAsADocumentIsFollowed() throws {
        let dir = tempDir("document")
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("report.md"), app = dir.appendingPathComponent("A.app")
        try Data("x".utf8).write(to: real)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        for (name, target) in [("good.md", real), ("bad.md", app)] {
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(name), withDestinationURL: target)
        }
        #expect(SessionBrief.document(at: dir.path + "/good.md")?.lastPathComponent == "report.md")
        #expect(SessionBrief.document(at: dir.path + "/bad.md") == nil && SessionBrief.document(at: app.path) == nil)
    }
}

@Suite struct AgentTrackerHookTests {
    @Test func fullClaudeTurn() {
        var t = AgentTracker(declaredAgent: .claude)
        #expect(t.state == .idle)
        #expect(t.agent == .claude)
        #expect(t.displayName == "Claude Code")
        t.hook(hook(#"{"hook_event_name":"SessionStart","session_id":"sid-1"}"#))
        #expect(t.state == .idle)
        #expect(t.agentSessionID == "sid-1")
        #expect(t.hasStructuredSignal)
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit","prompt":"fix   the bug"}"#))
        #expect(t.state == .working)
        #expect(t.message == "fix the bug")
        t.hook(hook(#"{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}"#))
        #expect(t.message == "Bash: ls")
        t.hook(hook(#"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf /"}}"#))
        #expect(t.state == .waiting)
        #expect(t.pending == PendingRequest(kind: .permission, title: "Allow Bash?", detail: "rm -rf /", options: []))
        // A tool starting while waiting must not hide the request.
        t.hook(hook(#"{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"x"}}"#))
        #expect(t.state == .waiting)
        t.hook(hook(#"{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"rm -rf /"}}"#))
        #expect(t.state == .working)
        #expect(t.pending == nil)
        #expect(t.message == "Bash: rm -rf /")
        t.hook(hook(#"{"hook_event_name":"PostToolUse","tool_name":"Other"}"#))
        #expect(t.message == "Bash: rm -rf /")
        t.hook(hook(#"{"hook_event_name":"Stop","last_assistant_message":"Fixed it."}"#))
        #expect(t.state == .done)
        #expect(t.message == "Fixed it.")
        t.acknowledge()
        #expect(t.state == .idle)
        t.acknowledge()
        #expect(t.state == .idle)
        t.hook(hook(#"{"hook_event_name":"SessionEnd"}"#))
        #expect(t.state == .none)
        #expect(t.agent == .claude)
        #expect(!t.hasStructuredSignal)
    }

    @Test func questionsNotificationsAndFailures() {
        var t = AgentTracker()
        #expect(t.displayName == "Agent")
        t.hook(hook(#"{"hook_event_name":"SessionStart"}"#))
        #expect(t.agent == .claude)
        #expect(t.state == .idle)
        t.hook(hook(#"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which DB?"},{"question":"Port?"}]}}"#))
        #expect(t.pending?.kind == .question)
        #expect(t.pending?.title == "Which DB?")
        #expect(t.pending?.detail == "Port?")
        t.hook(hook(#"{"hook_event_name":"PermissionDenied"}"#))
        #expect(t.state == .working)
        t.hook(hook(#"{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{}}"#))
        #expect(t.pending?.title == "Claude Code has a question")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))

        t.hook(hook(#"{"hook_event_name":"Elicitation","message":"Pick one"}"#))
        #expect(t.pending?.title == "Pick one")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.hook(hook(#"{"hook_event_name":"Elicitation"}"#))
        #expect(t.pending?.title == "Claude Code has a question")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))

        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs permission to use Bash"}"#))
        #expect(t.pending?.kind == .permission)
        #expect(t.pending?.title == "Claude needs permission to use Bash")
        // Already waiting: a late notification does not replace the richer request.
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"elicitation_dialog","message":"other"}"#))
        #expect(t.pending?.kind == .permission)
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"ToolPermission"}"#))
        #expect(t.pending?.title == "Claude Code needs permission")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"agent_needs_input"}"#))
        #expect(t.pending?.kind == .question)
        #expect(t.pending?.title == "Claude Code has a question")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"elicitation_dialog","message":"Choose"}"#))
        #expect(t.pending?.title == "Choose")
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"idle_prompt","message":"waiting"}"#))
        #expect(t.state == .done)
        t.hook(hook(#"{"hook_event_name":"Notification","notification_type":"something_else"}"#))
        #expect(t.state == .done)

        t.hook(hook(#"{"hook_event_name":"Stop","background_tasks":[1]}"#))
        #expect(t.state == .working)
        #expect(t.message == "Background work running")
        t.hook(hook(#"{"hook_event_name":"StopFailure","message":"API overloaded"}"#))
        #expect(t.state == .error)
        #expect(t.message == "API overloaded")
        t.hook(hook(#"{"hook_event_name":"StopFailure"}"#))
        #expect(t.message == "The agent stopped with an error")
        t.hook(hook(#"{"hook_event_name":"SomethingNew"}"#))
        #expect(t.state == .error)
        t.hook(hook(#"{"hook_event_name":"PreToolUse"}"#))
        #expect(t.state == .working)
        #expect(t.message == "")
        t.hook(hook(#"{"hook_event_name":"PreToolUse","tool_name":"Glob"}"#))
        #expect(t.message == "Glob")
    }

    @Test func geminiAndCodexEventNames() {
        var t = AgentTracker(declaredAgent: .gemini)
        t.hook(hook(#"{"hook_event_name":"BeforeAgent","prompt":"hi"}"#))
        #expect(t.state == .working)
        t.hook(hook(#"{"hook_event_name":"BeforeTool","tool_name":"shell"}"#))
        #expect(t.message == "shell")
        t.hook(hook(#"{"hook_event_name":"AfterTool"}"#))
        #expect(t.state == .working)
        t.hook(hook(#"{"hook_event_name":"AfterAgent"}"#))
        #expect(t.state == .done)
        var c = AgentTracker(declaredAgent: .codex)
        c.hook(hook(#"{"type":"agent-turn-complete","thread-id":"t1","last-assistant-message":"done"}"#))
        #expect(c.state == .done)
        #expect(c.agentSessionID == "t1")
        #expect(c.agent == .codex)
    }
}

@Suite struct AgentTrackerSignalTests {
    @Test func programStatusStates() {
        var t = AgentTracker()
        t.programStatus(state: "working", kind: nil, app: "claude-code", title: nil, message: "Reading files")
        #expect(t.agent == .claude)
        #expect(t.state == .working)
        #expect(t.message == "Reading files")
        #expect(t.hasStructuredSignal)
        t.programStatus(state: "blocked", kind: "permission", app: nil, title: nil, message: "Bash: ls")
        #expect(t.state == .waiting)
        #expect(t.pending == PendingRequest(kind: .permission, title: "Claude Code needs permission", detail: "Bash: ls", options: []))
        t.programStatus(state: "blocked", kind: "question", app: nil, title: "Which?", message: nil)
        #expect(t.pending?.kind == .question)
        #expect(t.pending?.title == "Claude Code has a question")
        #expect(t.message == "Which?")
        t.programStatus(state: "blocked", kind: "auth", app: nil, title: nil, message: nil)
        #expect(t.pending?.title == "Claude Code needs you to sign in")
        #expect(t.message == "")
        // Same request reported again with detail fills the empty detail.
        t.programStatus(state: "blocked", kind: "auth", app: nil, title: nil, message: "Open the browser")
        #expect(t.pending?.detail == "Open the browser")
        t.programStatus(state: "blocked", kind: "auth", app: nil, title: nil, message: nil)
        #expect(t.message == "Open the browser")
        t.programStatus(state: "done", kind: nil, app: nil, title: nil, message: "ok")
        #expect(t.state == .done)
        #expect(t.pending == nil)
        t.programStatus(state: "error", kind: nil, app: nil, title: nil, message: "boom\u{07}\u{202E}")
        #expect(t.state == .error)
        #expect(t.message == "boom")
        t.programStatus(state: "idle", kind: nil, app: nil, title: nil, message: nil)
        #expect(t.state == .idle)
        t.programStatus(state: "bogus", kind: nil, app: nil, title: nil, message: nil)
        #expect(t.state == .idle)
        t.programStatus(state: "working", kind: nil, app: nil, title: nil, message: nil)
        t.programStatus(state: nil, kind: nil, app: nil, title: nil, message: nil)
        #expect(t.state == .idle)
    }

    @Test func programStatusKeepsHookDetailAndHandlesUnknownApps() {
        var t = AgentTracker(declaredAgent: .claude)
        t.hook(hook(#"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"make deploy"}}"#))
        t.programStatus(state: "blocked", kind: "permission", app: "claude-code", title: nil, message: nil)
        #expect(t.pending?.title == "Allow Bash?")
        #expect(t.pending?.detail == "make deploy")
        #expect(t.message == "make deploy")

        var unknown = AgentTracker()
        unknown.programStatus(state: nil, kind: nil, app: "mystery", title: nil, message: nil)
        #expect(unknown.agent == nil)
        #expect(unknown.state == .none)
        var declared = AgentTracker(declaredAgent: .grok)
        declared.programStatus(state: "working", kind: nil, app: "mystery", title: nil, message: nil)
        #expect(declared.agent == .grok)
    }

    @Test func titleGlyphs() {
        var t = AgentTracker()
        t.title("⠋ thinking")
        #expect(t.state == .none) // no agent known
        t.foregroundProcess("claude", isShell: false)
        #expect(t.agent == .claude)
        #expect(t.state == .idle)
        t.title("")
        t.title("⠋ thinking")
        #expect(t.state == .working)
        t.title("✳ ready")
        #expect(t.state == .done)
        t.title("◐ busy")
        #expect(t.state == .working)
        t.title("plain title")
        #expect(t.state == .working)
        // Structured signals switch title heuristics off.
        t.hook(hook(#"{"hook_event_name":"UserPromptSubmit"}"#))
        t.title("✳ ready")
        #expect(t.state == .working)

        var fresh = AgentTracker()
        fresh.commandStarted("claude --model opus")
        #expect(fresh.state == .idle)
        fresh.processExited()
        fresh.commandStarted("codex")
        fresh.title("✻ idle")
        #expect(fresh.state == .idle)
        var none = AgentTracker(declaredAgent: .aider)
        none.processExited()
        none.title("✳ x")
        #expect(none.state == .idle)
        // Waiting is not overridden by a spinner title.
        var w = AgentTracker(declaredAgent: .codex)
        w.screen(["Do you want to continue?", "❯ 1. Yes", "  2. No"])
        #expect(w.state == .waiting)
        w.title("⠙ x")
        #expect(w.state == .waiting)
    }

    @Test func foregroundProcessAndCommands() {
        var t = AgentTracker()
        t.foregroundProcess("vim", isShell: false)
        #expect(t.agent == nil)
        t.commandStarted("ls -la")
        #expect(t.agent == nil)
        t.commandStarted("FOO=1 codex resume")
        #expect(t.agent == .codex)
        #expect(t.state == .idle)
        t.commandStarted("claude")
        #expect(t.agent == .codex) // already inside an agent
        t.foregroundProcess("codex", isShell: false)
        #expect(t.agent == .codex)
        t.foregroundProcess("gemini", isShell: false)
        #expect(t.agent == .gemini)
        t.foregroundProcess("zsh", isShell: true)
        #expect(t.agent == nil)
        #expect(t.state == .none)
        // A declared agent survives going back to a shell process name.
        var declared = AgentTracker(declaredAgent: .claude)
        declared.foregroundProcess("zsh", isShell: true)
        #expect(declared.agent == .claude)
        declared.processExited()
        #expect(declared.state == .none)
        declared.foregroundProcess("claude", isShell: false)
        #expect(declared.state == .idle)
    }

    @Test func screenHeuristics() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var t = AgentTracker()
        t.screen(["esc to interrupt"], now: t0)
        #expect(t.state == .none) // no agent
        t.foregroundProcess("codex", isShell: false)
        t.screen(["Thinking… (12s · 3.4k tokens)"], now: t0)
        #expect(t.state == .working)
        t.screen(["working", "esc to interrupt"], now: t0)
        #expect(t.state == .working)
        t.screen(["press ctrl+c to interrupt"], now: t0)
        #expect(t.state == .working)
        // Screen changed: clock restarts; stable for 1.5 s: finished.
        t.screen(["> "], now: t0.addingTimeInterval(1))
        #expect(t.state == .working)
        t.screen(["> "], now: t0.addingTimeInterval(2))
        #expect(t.state == .working)
        t.screen(["> "], now: t0.addingTimeInterval(2.5))
        #expect(t.state == .done)
        t.screen(["> "], now: t0.addingTimeInterval(9))
        #expect(t.state == .done)

        t.screen(["│ Do you want to run this command?        │", "│ ❯ 1. Yes                                │",
                  "│   2. Yes, and don't ask again            │", "│   3. No, and tell Claude what to do differently (esc) │"], now: t0)
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Do you want to run this command?")
        #expect(t.pending?.options.map(\.keys) == ["1", "2", "3"])
        #expect(t.pending?.options.first?.label == "Yes")
        // Still waiting: no duplicate request.
        t.screen(["Do you want to run this command?", "❯ 1. Yes", "  2. No"], now: t0)
        #expect(t.pending?.options.count == 2)
        t.screen(["all quiet"], now: t0.addingTimeInterval(20))
        t.screen(["all quiet"], now: t0.addingTimeInterval(22))
        #expect(t.state == .done)

        var idle = AgentTracker()
        idle.foregroundProcess("aider", isShell: false)
        idle.processExited()
        idle.foregroundProcess("zsh", isShell: false)
        var fresh = AgentTracker()
        fresh.commandStarted("aider")
        fresh.set(.none, "")
        fresh.screen(["prompt"], now: t0)
        fresh.screen(["prompt"], now: t0.addingTimeInterval(2))
        #expect(fresh.state == .idle)
    }

    @Test func waitingPatternsAndOptionRefreshWithStructuredSignals() {
        #expect(AgentTracker.looksWaiting("press esc to cancel"))
        // aider's question counts while it is the last line and unanswered.
        #expect(AgentTracker.looksWaiting("allow edits? (y)es/(n)o/(d)on't ask again [yes]:", lastLine: "Allow edits? (Y)es/(N)o/(D)on't ask again [Yes]:"))
        #expect(!AgentTracker.looksWaiting("allow edits? (y)es/(n)o [yes]: n\n> ", lastLine: "> "))
        // Gemini CLI's "(esc to cancel, 4s)" is its working line.
        #expect(!AgentTracker.looksWaiting("⠏ thinking (esc to cancel, 4s)"))
        #expect(AgentTracker.looksWaiting("yes, allow once"))
        #expect(AgentTracker.looksWaiting("would you like to proceed?\n1. yes"))
        #expect(AgentTracker.looksWaiting("3. deny (esc)"))
        #expect(!AgentTracker.looksWaiting("do you want fries"))
        #expect(!AgentTracker.looksWorking("idle (no numbers tokens)"))
        #expect(AgentTracker.questionLine(["│ Would you like to proceed? │", "x"]) == "Would you like to proceed?")
        #expect(AgentTracker.questionLine(["Is this the right file?"]) == "Is this the right file?")
        #expect(AgentTracker.questionLine(["no", "why?"]) == nil)

        var t = AgentTracker(declaredAgent: .gemini)
        t.screen(["Apply this change? (Y)es/(N)o/(D)on't ask again [Yes]:"])
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Apply this change?")
        var u = AgentTracker(declaredAgent: .gemini)
        u.screen(["esc to cancel"])
        #expect(u.pending?.title == "Gemini is waiting for your answer")

        // With hooks, screen text only supplies the choices.
        var c = AgentTracker(declaredAgent: .claude)
        c.hook(hook(#"{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"#))
        c.screen(["Do you want to proceed?", "❯ 1. Yes", "  2. Yes, always", "  3. No"])
        #expect(c.pending?.title == "Allow Bash?")
        #expect(c.pending?.options.map(\.label) == ["Yes", "Yes, always", "No"])
        c.screen(["nothing numbered here"])
        #expect(c.pending?.options.count == 3)
        c.screen(["esc to interrupt"])
        #expect(c.state == .waiting)
    }

    @Test func optionParsing() {
        // Arrow-key menus: keys move the pointer from its current row, then confirm.
        let trust = AgentTracker.parseOptions(["Quick safety check", "", " ❯ No, exit", "   Yes, I trust this folder", "", " Enter to confirm · Esc to cancel"])
        #expect(trust.map(\.label) == ["No, exit", "Yes, I trust this folder"])
        #expect(trust.map(\.keys) == ["\r", "\u{1b}[B\r"])
        let middle = AgentTracker.parseOptions(["│   Allow once      │", "│ › Allow always    │", "│   Deny            │"])
        #expect(middle.map(\.label) == ["Allow once", "Allow always", "Deny"])
        #expect(middle.map(\.keys) == ["\u{1b}[A\r", "\r", "\u{1b}[B\r"])
        // A lone prompt line, or a pointer with nothing after it, is not a menu.
        #expect(AgentTracker.parseOptions(["❯ type here"]).isEmpty)
        #expect(AgentTracker.parseOptions(["❯", "  text"]).isEmpty)
        #expect(AgentTracker.parseOptions(["  Yes", "  No"]).isEmpty)
        #expect(AgentTracker.parseOptions(["1. Only one"]).isEmpty)
        #expect(AgentTracker.parseOptions(["> 1. A", "2. B", "4. skipped", "3. C"]).map(\.label) == ["A", "B", "C"])
        // A later menu replaces an earlier one.
        #expect(AgentTracker.parseOptions(["1. old", "2. old", "text", "› 1. New", "● 2. Newer"]).map(\.label) == ["New", "Newer"])
        #expect(AgentTracker.parseOptions(["1.", "2. B", "v1.2 released", "x. y"]).isEmpty)
        let ten = (1...10).map { "\($0). opt\($0)" }
        #expect(AgentTracker.parseOptions(ten).count == 9)
    }
}

@Suite struct TextUtilTests {
    @Test func oneLine() {
        #expect(TextUtil.oneLine("  a \n b\t c  ", limit: 100) == "a b c")
        #expect(TextUtil.oneLine("abcdef", limit: 4) == "abc…")
        #expect(TextUtil.oneLine("abcd", limit: 4) == "abcd")
        #expect(TextUtil.oneLine("abc", limit: 0) == "…")
    }

    @Test func sanitizeDisplay() {
        #expect(TextUtil.sanitizeDisplay("a\u{1b}[31mb\u{07}c\u{7f}") == "a[31mbc")
        #expect(TextUtil.sanitizeDisplay("x\u{202E}y\u{2066}z\u{200B}w\u{FEFF}") == "xyzw")
        #expect(TextUtil.sanitizeDisplay("keep\n\ttabs") == "keep\n\ttabs")
    }

    @Test func stripANSI() {
        #expect(TextUtil.stripANSI("\u{1b}[1;31mred\u{1b}[0m plain") == "red plain")
        #expect(TextUtil.stripANSI("\u{1b}]0;title\u{07}text") == "text")
        #expect(TextUtil.stripANSI("\u{1b}]8;;http://x\u{1b}\\link\u{1b}]8;;\u{1b}\\") == "link")
        #expect(TextUtil.stripANSI("\u{1b}(Bascii\u{1b}=x") == "asciix")
        #expect(TextUtil.stripANSI("a\rb\u{08}\n\tc") == "ab\n\tc")
        #expect(TextUtil.stripANSI("cut\u{1b}") == "cut")
        #expect(TextUtil.stripANSI("cut\u{1b}[12") == "cut")
        #expect(TextUtil.stripANSI("cut\u{1b}]0;never ends") == "cut")
        #expect(TextUtil.stripANSI("\u{1b}Pdcs\u{1b}\\ok") == "ok")
    }

    @Test func relativeTime() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(TextUtil.relativeTime(now.addingTimeInterval(-2), now: now) == "now")
        #expect(TextUtil.relativeTime(now.addingTimeInterval(-42), now: now) == "42s")
        #expect(TextUtil.relativeTime(now.addingTimeInterval(-600), now: now) == "10m")
        #expect(TextUtil.relativeTime(now.addingTimeInterval(-7200), now: now) == "2h")
        #expect(TextUtil.relativeTime(now.addingTimeInterval(-3 * 86_400), now: now) == "3d")
    }
}

@Suite struct ClaudeHooksTests {
    @Test func settingsRegisterEveryEvent() throws {
        let text = ClaudeHooks.settingsJSON(ctlPath: "/Applications/Splashdown Terminal.app/Contents/MacOS/splashdownctl")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let hooks = try #require(object["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == Set(ClaudeHooks.events))
        for (event, entries) in hooks {
            let handlers = try #require(entries.first?["hooks"] as? [[String: Any]])
            #expect(handlers.first?["type"] as? String == "command")
            #expect(handlers.first?["command"] as? String == "'/Applications/Splashdown Terminal.app/Contents/MacOS/splashdownctl' hook")
            if event == "PreToolUse" { #expect(entries.first?["matcher"] as? String == "AskUserQuestion") }
            if event == "PostToolUse" { #expect(entries.first?["matcher"] as? String == "*") }
            if event == "Stop" { #expect(entries.first?["matcher"] == nil) }
        }
    }

    @Test func installWritesFile() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        try ClaudeHooks.install(paths: paths, ctlPath: "/x/splashdownctl")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeSettingsFile)) as? [String: Any]
        let stop = ((object?["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]]
        #expect(stop?.first?["command"] as? String == "/x/splashdownctl hook")
    }

    @Test func anAnswerCutOffBySleepIsContinuedOnce() {
        let notice = "⎿  API Error: Your computer went to sleep mid-response. The response above may be incomplete."
        #expect(SleepResume.notices(in: ["hello", notice, "> "]) == 1)
        // Wrapped across two rows of a narrow terminal.
        #expect(SleepResume.notices(in: ["⎿ API Error: Your computer went to sleep mid-", "response. The response above"]) == 1)
        #expect(SleepResume.notices(in: [notice, "continue", notice]) == 2)
        #expect(SleepResume.notices(in: ["API Error: Connection error."]) == 0)

        let t = Date(timeIntervalSince1970: 1000)
        var seen: Int?, at: Date?
        func step(_ count: Int, _ offset: TimeInterval, quiet: TimeInterval = 10, age: TimeInterval = 600, enabled: Bool = true) -> SleepResume.Step {
            SleepResume.step(count: count, seen: &seen, noticedAt: &at, quietFor: quiet, age: age, enabled: enabled, now: t.addingTimeInterval(offset))
        }
        // The first look only notes what is there already: a notice from before is not acted on.
        #expect(step(1, 0) == .wait && seen == 1)
        #expect(step(0, 1) == .wait && seen == 0)
        // A new one waits a few seconds, and for the screen to be quiet.
        #expect(step(1, 2) == .wait)
        #expect(step(1, 5) == .wait)
        #expect(step(1, 9, quiet: 1) == .wait)
        #expect(step(1, 9) == .resume)
        // Typed once: the same notice still on screen is not continued again.
        #expect(step(1, 20) == .wait && step(1, 40) == .wait)
        // A second sleep while the first notice is still in view.
        #expect(step(2, 50) == .wait)
        #expect(step(2, 57) == .resume)
        // Right after a session starts (a resumed conversation may redraw old ones), or with the setting off, nothing is typed.
        seen = 0
        #expect(step(1, 60, age: 5) == .wait && seen == 1)
        seen = 0
        #expect(step(1, 70, enabled: false) == .wait && step(1, 80, enabled: false) == .wait && seen == 1)
    }
}
