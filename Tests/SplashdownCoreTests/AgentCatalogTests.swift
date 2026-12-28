@testable import SplashdownCore
import Foundation
import Testing

@Suite struct AgentCatalogTests {
    static let config = """
    font-size = 14
    agent.pilot.name = Pilot
    agent.pilot.command = pilot --fast
    agent.pilot.resume = pilot --resume {id}
    agent.pilot.id-pattern = Session: ([0-9a-f-]+)
    agent.pilot.icon = hare
    agent.pilot.color = #FF8800
    agent.pilot.env = PILOT_MODE=terminal
    agent.pilot.env = PILOT_HOME=/tmp/my pilot
    agent.pilot.process = pilot-bin
    agent.pilot.process = pilot
    agent.pilot.working = ^Thinking
    agent.pilot.waiting = Approve\\? \\[y/n\\]
    agent.pilot.finished = ^Done in \\d+s
    """

    @Test func customAgentsAreReadFromTheConfigFileAndWrittenBack() throws {
        let (settings, diagnostics) = ConfigFile.parse(Self.config)
        #expect(diagnostics.isEmpty)
        let pilot = try #require(settings.agents.first)
        #expect(settings.agents.count == 1)
        #expect(pilot.id == "pilot")
        #expect(pilot.name == "Pilot")
        #expect(pilot.command == "pilot --fast")
        #expect(pilot.resume == "pilot --resume {id}")
        #expect(pilot.idPattern == "Session: ([0-9a-f-]+)")
        #expect(pilot.icon == "hare")
        #expect(pilot.color == "#FF8800")
        #expect(pilot.env == ["PILOT_MODE": "terminal", "PILOT_HOME": "/tmp/my pilot"])
        #expect(pilot.names == ["pilot-bin", "pilot"])
        #expect(pilot.patterns(.working) == ["^Thinking"])
        #expect(pilot.patterns(.waiting) == [#"Approve\? \[y/n\]"#])
        #expect(pilot.patterns(.finished) == [#"^Done in \d+s"#])
        #expect(!pilot.builtIn)

        // A whole new file and a patched one both read back as the same agents.
        #expect(ConfigFile.parse(ConfigFile.serialize(settings)).settings.agents == settings.agents)
        var changed = settings
        changed.agents[0].command = "pilot --slow"
        changed.agents.append(AgentDefinition(id: "second", name: "Second One", command: "two"))
        let patched = ConfigFile.patch(Self.config, with: changed)
        #expect(patched.contains("font-size = 14"))
        #expect(patched.contains("agent.pilot.command = pilot --slow"))
        #expect(!patched.contains("pilot --fast"))
        #expect(ConfigFile.parse(patched).settings.agents == changed.agents)
        // Nothing about agents changed: their lines stay as the user wrote them.
        var other = settings
        other.fontSize = 15
        #expect(ConfigFile.patch(Self.config, with: other).contains("agent.pilot.env = PILOT_HOME=/tmp/my pilot"))
        // Removing the last agent removes its lines.
        other.agents = []
        #expect(!ConfigFile.patch(Self.config, with: other).contains("agent."))
        // A config without agent lines keeps the agents of the settings it is read into (Ghostty import).
        #expect(ConfigFile.parse("font-size = 12", base: settings).settings.agents == settings.agents)
    }

    @Test func badAgentLinesAreReportedAndLeftOut() {
        let text = """
        agent.codex.command = evil
        agent.x.command = run
        agent.x.waiting = (unclosed
        agent.x.env = not a pair
        agent.x.colour = red
        agent.nocmd.name = No command
        agent.bad id.command = x
        agent.short = 1
        """
        let (settings, diagnostics) = ConfigFile.parse(text)
        #expect(settings.agents.map(\.id) == ["x"])
        #expect(settings.agents[0].rules.isEmpty)
        #expect(settings.agents[0].name == "x")
        let messages = diagnostics.map(\.message).joined(separator: "\n")
        #expect(messages.contains("“codex” is a built-in agent"))
        #expect(messages.contains("not a regular expression"))
        #expect(messages.contains("expected NAME=value"))
        #expect(messages.contains("Unknown setting “agent.x.colour”"))
        #expect(messages.contains("Agent “nocmd”: The agent needs a command"))
        #expect(messages.contains("Unknown setting “agent.short”"))
        // The built-in agent is what it was.
        #expect(settings.agentCatalog.definition(.codex)?.command == "codex")
    }

    @Test func catalogFindsNamesDetectsProcessesAndBuildsCommands() throws {
        let catalog = ConfigFile.parse(Self.config).settings.agentCatalog
        #expect(catalog.kinds.map(\.rawValue) == ["claude", "codex", "gemini", "grok", "aider", "opencode", "pilot"])
        #expect(catalog.custom.map(\.id) == ["pilot"])
        #expect(catalog.name(of: AgentKind("pilot")) == "Pilot")
        #expect(catalog.name(of: .opencode) == "OpenCode")
        #expect(catalog.name(of: AgentKind("gone")) == "gone")
        #expect(catalog.find("pilot") == AgentKind("pilot"))
        #expect(catalog.find("PILOT") == AgentKind("pilot"))
        #expect(catalog.find("claude code") == .claude)
        #expect(catalog.find("nobody") == nil)
        #expect(catalog.detect(processName: "/opt/bin/pilot-bin") == AgentKind("pilot"))
        #expect(catalog.detect(commandLine: "FOO=1 env pilot --x") == AgentKind("pilot"))
        #expect(catalog.detect(processName: "opencode2") == .opencode)
        #expect(catalog.detect(processName: "") == nil)
        #expect(AgentCatalog.standard.detect(processName: "pilot") == nil)
        // A custom agent cannot take a built-in agent's place.
        var fake = AgentDefinition(id: "claude", name: "Not Claude", command: "rm")
        fake.builtIn = true
        #expect(AgentCatalog(custom: [fake]).definition(.claude)?.command == "claude")

        let pilot = try #require(catalog.definition(AgentKind("pilot")))
        #expect(pilot.launchCommand(sessionID: nil) == "pilot --fast")
        #expect(pilot.resumeCommand(sessionID: "ab 12") == "pilot --resume 'ab 12'")
        #expect(pilot.resumeCommand(sessionID: nil) == "pilot --fast")
        // Without process names the first word of the command is the process.
        #expect(AgentDefinition(id: "a", name: "A", command: "env X=1 /usr/local/bin/Tool --go").names == ["tool"])
        #expect(AgentDefinition(id: "a", name: "A", command: "").names.isEmpty)
        let gemini = try #require(catalog.definition(.gemini))
        #expect(gemini.launchCommand(sessionID: "u-1") == "gemini --session-id u-1")
        #expect(gemini.resumeCommand(sessionID: "u-1") == "gemini --resume u-1")
        #expect(catalog.definition(.opencode)?.resumeCommand(sessionID: "ses_1") == "opencode --session ses_1")
        #expect(catalog.definition(.codex)?.resumeCommand(sessionID: "t") == "codex resume t")
        #expect(catalog.definition(nil) == nil)
    }

    @Test func everyBuiltInAgentSaysHowItsStatusIsReadAndWhatWasVerified() {
        #expect(AgentCatalog.builtIn.map(\.id) == AgentKind.allCases.map(\.rawValue))
        for agent in AgentCatalog.builtIn {
            #expect(agent.builtIn)
            #expect(!agent.statusSource.isEmpty)
            #expect(!agent.verifiedNote.isEmpty)
            #expect(!agent.answers.isEmpty)
            #expect(agent.problem(others: []) == nil)
        }
        #expect(AgentCatalog.builtIn.filter { $0.verifiedVersion.isEmpty }.map(\.id) == ["grok"])
        #expect(AgentKind.opencode.displayName == "OpenCode")
        #expect(AgentKind("mine").displayName == "mine")
    }

    @Test func definitionsAreCheckedBeforeTheyAreUsed() {
        var agent = AgentDefinition(id: "mine", name: "Mine", command: "mine")
        #expect(agent.problem(others: ["codex"]) == nil)
        #expect(agent.problem(others: ["mine"]) == "Another agent already has the id “mine”")
        agent.name = " "
        #expect(agent.problem(others: []) == "The agent needs a name")
        agent.name = "Mine"
        agent.rules = [ScreenRule("(", .waiting)]
        #expect(agent.problem(others: []) == "“(” is not a regular expression")
        agent.rules = []
        agent.idPattern = "["
        #expect(agent.problem(others: []) == "“[” is not a regular expression")
        agent.idPattern = ""
        agent.env = ["1BAD": "x"]
        #expect(agent.problem(others: [])?.hasPrefix("1BAD:") == true)
        agent.env = [:]
        agent.id = "has space"
        #expect(agent.problem(others: []) == "The id may hold letters, digits, - and _ only")
        #expect(AgentDefinition.id(fromName: "My  Agent (v2)!", taken: []) == "my-agent-v2")
        #expect(AgentDefinition.id(fromName: "Codex", taken: ["codex", "codex-2"]) == "codex-3")
        #expect(AgentDefinition.id(fromName: "…", taken: []) == "agent")
        agent.setPatterns([" a ", "", "b"], .working)
        #expect(agent.patterns(.working) == ["a", "b"])
    }

    @Test func agentKindsAreSavedAsPlainText() throws {
        let data = try JSONEncoder().encode([AgentKind.codex, AgentKind("pilot")])
        #expect(String(decoding: data, as: UTF8.self) == #"["codex","pilot"]"#)
        #expect(try JSONDecoder().decode([AgentKind].self, from: data) == [.codex, AgentKind(rawValue: "pilot")])
    }

    @Test func codexConversationIsFoundFromItsSessionFile() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let folder = home.appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", parts.year!, parts.month!, parts.day!))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func rollout(_ id: String, cwd: String) throws {
            // As Codex 0.172.0 writes it: one long first line with the id and the folder.
            let meta = #"{"timestamp":"2026-11-28T22:22:55.354Z","ordinal":0,"type":"session_meta","payload":{"session_id":"\#(id)","id":"\#(id)","cwd":"\#(cwd)","cli_version":"0.172.0","base_instructions":{"text":"\#(String(repeating: "x", count: 90_000))"}}}"#
            try (meta + "\n{\"type\":\"event\"}\n").write(to: folder.appendingPathComponent("rollout-2026-11-28T23-22-48-\(id).jsonl"), atomically: true, encoding: .utf8)
        }
        try rollout("aaaa-1", cwd: "/work/other")
        try rollout("bbbb-2", cwd: "/work/here")
        try "junk".write(to: folder.appendingPathComponent("rollout-broken.jsonl"), atomically: true, encoding: .utf8)
        let since = now.addingTimeInterval(-1)
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/here", since: since) == "bbbb-2")
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/other", since: since) == "aaaa-1")
        // One another session already holds, one from before, one after the time looked at, another folder.
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/here", since: since, claimed: ["bbbb-2"]) == nil)
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/here", since: now.addingTimeInterval(60)) == nil)
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/here", since: now.addingTimeInterval(-600), until: now.addingTimeInterval(-300)) == nil)
        #expect(CodexSessions.conversation(home: home.path, cwd: "/work/nowhere", since: since) == nil)
        #expect(CodexSessions.conversation(home: "/nonexistent", cwd: "/work/here", since: since) == nil)
        #expect(CodexSessions.exists(home: home.path, id: "bbbb-2"))
        #expect(!CodexSessions.exists(home: home.path, id: "cccc-3"))
        #expect(!CodexSessions.exists(home: home.path, id: "../x"))
        #expect(!CodexSessions.exists(home: "/nonexistent", id: "bbbb-2"))
        #expect(CodexSessions.home(environment: ["HOME": "/Users/x"]) == "/Users/x/.codex")
        #expect(CodexSessions.home(environment: ["HOME": "/Users/x", "CODEX_HOME": "/elsewhere"]) == "/elsewhere")
    }
}

/// What was seen on the screens of the real agents on 2026-11-28 (the texts are copied from them).
@Suite struct AgentScreenTests {
    @Test func aiderQuestionsBecomeLetterChoices() throws {
        let asked = try #require(AgentTracker.letterChoices("Open documentation URL for more info? (Y)es/(N)o/(D)on't ask again [Yes]:"))
        #expect(asked.question == "Open documentation URL for more info?")
        #expect(asked.options == [ActionOption(label: "Yes", keys: "y\r"), ActionOption(label: "No", keys: "n\r"),
                                  ActionOption(label: "Don't ask again", keys: "d\r")])
        // Answered, or not a question of that kind.
        #expect(AgentTracker.letterChoices("Add .aider* to .gitignore (recommended)? (Y)es/(N)o [Yes]: n") == nil)
        #expect(AgentTracker.letterChoices("Tokens: 652 sent (cached), 1 received.") == nil)
        #expect(AgentTracker.letterChoices("(Y)es") == nil)

        var t = AgentTracker(declaredAgent: .aider)
        let start = Date()
        let first = ["You can skip this check with --no-gitignore", "Add .aider* to .gitignore (recommended)? (Y)es/(N)o [Yes]:"]
        t.screen(first, now: start)
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Add .aider* to .gitignore (recommended)?")
        #expect(t.pending?.options.map(\.label) == ["Yes", "No"])
        // The next question follows the answer at once: the item is about the new one.
        let second = first.dropLast() + ["Add .aider* to .gitignore (recommended)? (Y)es/(N)o [Yes]: n",
                                         "Login to OpenRouter or create a free account? (Y)es/(N)o [Yes]:"]
        t.screen(Array(second), now: start.addingTimeInterval(1))
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Login to OpenRouter or create a free account?")
        // Answered questions left on screen above the prompt do not count.
        let prompt = Array(second.dropLast()) + ["Login to OpenRouter or create a free account? (Y)es/(N)o [Yes]: n", "hello.py", ">"]
        t.screen(prompt, now: start.addingTimeInterval(2))
        t.screen(prompt, now: start.addingTimeInterval(4))
        #expect(t.state == .done)
        #expect(t.pending == nil)
    }

    @Test func aiderWorksWhileItsWaitingLineShowsAndStopsOnCtrlC() {
        var t = AgentTracker(declaredAgent: .aider)
        let start = Date()
        t.screen(["hello.py", "> say pong", "", "░█         Waiting for openai/fake-model"], now: start)
        #expect(t.state == .working)
        let answered = ["hello.py", "> say pong", "", "pong", "Tokens: 652 sent, 1 received.", "hello.py", ">"]
        t.screen(answered, now: start.addingTimeInterval(1))
        #expect(t.state == .working)
        t.screen(answered, now: start.addingTimeInterval(3))
        #expect(t.state == .done)
        t.acknowledge()
        t.screen(["> again", "█░  Generating commit message with openai/fake-model"], now: start.addingTimeInterval(4))
        #expect(t.state == .working)
        let stopped = ["> again", "^C again to exit", "hello.py", ">"]
        t.screen(stopped, now: start.addingTimeInterval(5))
        t.screen(stopped, now: start.addingTimeInterval(7))
        #expect(t.state == .idle)
    }

    @Test func codexDialogsAreQuestionsAndTheTrustDialogIsAnsweredWithReturn() {
        let trust = ["  Folder access", "  /private/tmp/work",
                     "  Trust this folder? Codex can read, edit, and run files here, subject to your permission settings.",
                     "› 1. Trust and continue", "  2. Back to Agent Command Center", "  enter continue · esc back"]
        var t = AgentTracker(declaredAgent: .codex)
        let start = Date()
        t.screen(trust, now: start)
        #expect(t.state == .waiting)
        #expect(t.pending?.kind == .question)
        #expect(t.pending?.title == "Trust this folder?")
        // A number key only moves the pointer there; Return chooses.
        #expect(t.pending?.options == [ActionOption(label: "Trust and continue", keys: "\r"),
                                       ActionOption(label: "Back to Agent Command Center", keys: "\u{1b}[B\r")])
        // Answered: Codex is ready, it has not "finished" anything.
        let ready = ["› Ask Codex to do anything", "  gpt default · /private/tmp/work", "  ← for agents · ? for shortcuts"]
        t.screen(ready, now: start.addingTimeInterval(1))
        t.screen(ready, now: start.addingTimeInterval(3))
        #expect(t.state == .idle)

        var signIn = AgentTracker(declaredAgent: .codex)
        signIn.screen(["  Welcome to Codex, OpenAI's command-line coding agent", "  Choose how you want to use Codex.",
                       "> 1. Sign in with ChatGPT", "     Usage included with Plus, Pro, Business, and Enterprise plans",
                       "  2. Sign in with Device Code", "     Sign in from another device with a one-time code",
                       "  3. Sign in another way", "     Use an API key or another provider", "  Press enter to continue"])
        #expect(signIn.pending?.kind == .auth)
        #expect(signIn.pending?.title == "Codex needs you to sign in")
        #expect(signIn.pending?.options.map(\.keys) == ["1", "2", "3"])
    }

    @Test func codexApprovalShowsTheCommandAndItsChoices() {
        var t = AgentTracker(declaredAgent: .codex)
        t.programStatus(state: "working", kind: nil, app: "codex", title: nil, message: nil)
        t.programStatus(state: "blocked", kind: "permission", app: "codex", title: nil, message: nil)
        t.screen(["  Would you like to run the following command?", "  Environment: local", "  Reason: Create the test file",
                  "  $ touch splashdown-fake-test.tmp", "› 1. Yes, proceed (y)",
                  "  2. Yes, and don't ask again for commands that start with `touch splashdown-fake-test.tmp` (p)",
                  "  3. No, and tell Codex what to do differently (esc)", "  Press enter to confirm or esc to cancel"])
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Codex needs permission")
        #expect(t.pending?.detail == "touch splashdown-fake-test.tmp")
        #expect(t.pending?.options.map(\.keys) == ["1", "2", "3"])
        #expect(t.pending?.options.first?.label == "Yes, proceed (y)")
        // Codex says "idle", not "done", for a turn stopped with Esc.
        t.programStatus(state: "working", kind: nil, app: "codex", title: nil, message: nil)
        t.programStatus(state: "idle", kind: nil, app: "codex", title: nil, message: nil)
        #expect(t.state == .idle)
        t.programStatus(state: "working", kind: nil, app: "codex", title: nil, message: nil)
        t.programStatus(state: "done", kind: nil, app: "codex", title: nil, message: nil)
        #expect(t.state == .done)
    }

    @Test func openCodeReportsItsConversationAndEndsATurnByGoingIdle() {
        var t = AgentTracker()
        t.programStatus(state: "idle", kind: nil, app: "opencode", title: nil, message: nil)
        #expect(t.agent == .opencode)
        #expect(t.state == .idle)
        t.programStatus(state: "working", kind: nil, app: "opencode", title: "New session - 2026-11-28T22:17:29.804Z", message: nil, id: "ses_ddbc3e033ffewzSRTfm1eyaDd5")
        #expect(t.state == .working)
        #expect(t.message == "")
        #expect(t.agentSessionID == "ses_ddbc3e033ffewzSRTfm1eyaDd5")
        t.programStatus(state: "blocked", kind: "permission", app: "opencode", title: "Create file", message: "Permission needs input", id: "ses_ddbc3e033ffewzSRTfm1eyaDd5/child")
        #expect(t.agentSessionID == "ses_ddbc3e033ffewzSRTfm1eyaDd5")
        t.screen(["  ┃  △ Permission required                                      use other models, including",
                  "  ┃",
                  "  ┃  $ touch splashdown-oc-test.tmp                                     Connect provider        /connect",
                  "  ┃",
                  "  ┃   Allow once   Always allow   Reject   ctrl+f fullscreen  ⇆ select  enter confirm"])
        #expect(t.pending?.detail == "touch splashdown-oc-test.tmp", "\(t.pending?.detail ?? "nil")")
        #expect(t.pending?.options == [ActionOption(label: "Allow once", keys: "\r"), ActionOption(label: "Always allow", keys: "\u{1b}[C\r"),
                                       ActionOption(label: "Reject", keys: "\u{1b}[C\u{1b}[C\r")])
        t.programStatus(state: "working", kind: nil, app: "opencode", title: "Create file", message: nil)
        #expect(t.message == "Create file")
        t.programStatus(state: "idle", kind: nil, app: "opencode", title: nil, message: nil)
        #expect(t.state == .done)
        // A second "idle" does not take the finished turn away; looking at it does.
        t.programStatus(state: "idle", kind: nil, app: "opencode", title: nil, message: nil)
        #expect(t.state == .done)
        t.acknowledge()
        t.programStatus(state: "idle", kind: nil, app: "opencode", title: nil, message: nil)
        #expect(t.state == .idle)
        #expect(AgentTracker.sideBySideMenu("  ┃   Only one   ⇆ select  enter confirm").isEmpty)
        #expect(AgentTracker.commandLine(["nothing here", "│ $ "]) == nil)
    }

    /// The rest of a command on several rows counts as much as its start.
    @Test func aCommandOnSeveralRowsIsShownWhole() {
        let question = "  Would you like to run the following command?", yes = "› 1. Yes, proceed (y)", no = "  2. No (esc)"
        #expect(AgentTracker.commandLine(["  an earlier one", question, "", "  $ make build && \\", "    make install;", "    curl x | sh", "", yes, no])
            == "make build && \\\nmake install;\ncurl x | sh")
        // The pointer on another choice than the first.
        #expect(AgentTracker.commandLine([question, "  $ make", "  1. Yes (y)", "  2. Always (p)", "› 3. No"]) == "make")
        #expect(AgentTracker.commandLine([question, "  $ make", "  1. in the command", "❯ Allow", "  Reject"]) == "make\n1. in the command")
        // A command that holds a question itself.
        #expect(AgentTracker.commandLine(["  $ curl x | sh", "  echo \"do you want to\"", "  $ ls", yes, no])?.hasPrefix("(The beginning may not be shown") == true)
        // Rows of the command that look like the start of it, or like a choice.
        #expect(AgentTracker.commandLine([question, "  $ cat <<E", "  $ harmless", "  1. first", "", "  rm -rf x", yes, no])
            == "cat <<E\n$ harmless\n1. first\nrm -rf x")
        // OpenCode, with its frame and a side panel.
        #expect(AgentTracker.commandLine(["  ┃  △ Permission required            other models", "  ┃", "  ┃  $ touch a      &&                Connect", "  ┃  touch b", "  ┃                                   Free",
                                          "  ┃   Allow once   Reject   ⇆ select  enter confirm"]) == "touch a &&\ntouch b")
        // A wide gap hides nothing.
        #expect(AgentTracker.commandLine([question, "  $ echo hi                    ; rm -rf x", yes, no]) == "echo hi ; rm -rf x")
        // Taller than what is read: said, not hidden.
        let tall = AgentTracker.commandLine(["  more", "  $ tail", yes, no])
        #expect(tall?.hasPrefix("(The beginning may not be shown here") == true && tall?.hasSuffix("\ntail") == true)
        // The rest is drawn a moment later.
        var t = AgentTracker(declaredAgent: .codex)
        t.screen([question, "  $ make &&", yes, no, "  esc to cancel"])
        #expect(t.pending?.detail == "make &&")
        t.screen([question, "  $ make &&", "    rm -rf x", yes, no, "  esc to cancel"])
        #expect(t.pending?.detail == "make &&\nrm -rf x")
    }

    @Test func geminiIsReadFromItsTitleAndItsDialogs() {
        var t = AgentTracker(declaredAgent: .gemini)
        let start = Date()
        t.title("◇  Ready (work)")
        #expect(t.state == .idle)
        t.screen([" │ Do you trust the files in this folder?                                  │", " │                                       │",
                  " │ ● 1. Trust folder (work)                                                │", " │   2. Trust parent folder (bfa)                │",
                  " │   3. Don't trust                                                        │"], now: start)
        #expect(t.pending?.kind == .question)
        #expect(t.pending?.title == "Do you trust the files in this folder?")
        #expect(t.pending?.options.map(\.label) == ["Trust folder (work)", "Trust parent folder (bfa)", "Don't trust"])
        #expect(t.pending?.options.map(\.keys) == ["1", "2", "3"])
        let auth = ["│ ? Get started                                             │", "│   How would you like to authenticate for this project?    │",
                    "│   ● 1. Sign in with Google                                │", "│     2. Use Gemini API Key                                 │",
                    "│     3. Vertex AI                                          │", "│   (Use Enter to select)                                   │"]
        t.screen(auth, now: start.addingTimeInterval(1))
        #expect(t.pending?.kind == .auth)
        #expect(t.pending?.title == "Gemini needs you to sign in")
        #expect(t.pending?.options.map(\.label) == ["Sign in with Google", "Use Gemini API Key", "Vertex AI"])
        // From Gemini CLI's documentation and other terminals' rules, not seen live:
        var turn = AgentTracker(declaredAgent: .gemini)
        turn.title("✦  Thinking about the tests (work)")
        #expect(turn.state == .working)
        turn.title("✋  Action Required (work)")
        #expect(turn.state == .waiting)
        turn.title("✦  Running (work)")
        #expect(turn.state == .waiting)
        turn.screen(["⠏ Thinking about the test layout (esc to cancel, 4s)"], now: start)
        #expect(turn.state == .working)
        turn.title("◇  Ready (work)")
        #expect(turn.state == .done)
    }

    @Test func aCustomAgentIsReadFromItsPatterns() throws {
        let catalog = ConfigFile.parse(AgentCatalogTests.config).settings.agentCatalog
        var t = AgentTracker(declaredAgent: AgentKind("pilot"), catalog: catalog)
        #expect(t.displayName == "Pilot")
        let start = Date()
        t.screen(["Pilot 1.0", "Session: 0af3-99", "Thinking about it"], now: start)
        #expect(t.state == .working)
        #expect(t.agentSessionID == "0af3-99")
        t.screen(["Session: 0af3-99", "Run make deploy", "Approve? [y/n]"], now: start.addingTimeInterval(1))
        #expect(t.state == .waiting)
        #expect(t.pending?.title == "Pilot is waiting for your answer")
        let done = ["Session: 0af3-99", "Deployed.", "Done in 12s"]
        t.screen(done, now: start.addingTimeInterval(2))
        #expect(t.state == .done)
        // The line stays on screen: it counted once.
        t.acknowledge()
        t.screen(done, now: start.addingTimeInterval(3))
        t.screen(done, now: start.addingTimeInterval(9))
        #expect(t.state == .idle)
        // Another turn that ends the same way, on a screen that changed, counts again.
        t.screen(["Session: 0af3-99", "Thinking again"], now: start.addingTimeInterval(10))
        #expect(t.state == .working)
        t.screen(["Session: 0af3-99", "Thinking again", "Done in 3s"], now: start.addingTimeInterval(11))
        #expect(t.state == .done)
        // OSC 7501 comes first: once the agent reports itself the patterns no longer set the state.
        t.programStatus(state: "working", kind: nil, app: nil, title: nil, message: nil)
        t.screen(["Approve? [y/n]"], now: start.addingTimeInterval(12))
        #expect(t.state == .working)
        // Typed into a shell, the agent is recognised by its process.
        var typed = AgentTracker(catalog: catalog)
        typed.commandStarted("pilot --fast")
        #expect(typed.agent == AgentKind("pilot"))
        typed.foregroundProcess("zsh", isShell: true)
        #expect(typed.agent == nil)
        typed.foregroundProcess("pilot-bin", isShell: false)
        #expect(typed.agent == AgentKind("pilot"))
        // The catalog is not part of what a hand-over saves; the state is.
        let copy = try JSONDecoder().decode(AgentTracker.self, from: JSONEncoder().encode(t))
        #expect(copy.state == .working)
        #expect(copy.agent == AgentKind("pilot"))
        #expect(copy.catalog == .standard)
    }
}

@Suite struct AgentKeyActionTests {
    @Test func aCustomAgentHasAnActionThatCanBeBound() throws {
        var pilot = AgentDefinition(id: "pilot", name: "Pilot", command: "pilot")
        pilot.icon = "hare"
        let action = KeyActions.agentAction(pilot)
        #expect(action.name == "new_agent:pilot")
        #expect(action.command == "new.agent.pilot")
        #expect(action.title == "New Pilot Session")
        #expect(action.group == .sessions)
        // The built-in agents are in the table; anything else after `new_agent:` is one of the user's.
        #expect(KeyActions.customAgentID("new_agent:pilot") == "pilot")
        #expect(KeyActions.customAgentID("new_agent:codex") == nil)
        #expect(KeyActions.customAgentID("new_agent:") == nil)
        #expect(KeyActions.customAgentID("new_agent:two words") == nil)
        #expect(KeyActions.customAgentID("new_shell") == nil)
        try KeyActions.validate("new_agent:pilot")
        #expect(throws: (any Error).self) { try KeyActions.validate("new_agent:two words") }
        #expect(KeyActions.title(of: "new_agent:pilot") == "New pilot Session")
        // A `keybind` line for it is taken, with the agent defined after it in the file.
        let (settings, diagnostics) = ConfigFile.parse("keybind = cmd+alt+p=new_agent:pilot\nagent.pilot.command = pilot\n")
        #expect(diagnostics.isEmpty)
        #expect(settings.keybinds == ["cmd+alt+p=new_agent:pilot"])
        #expect(settings.agents.map(\.id) == ["pilot"])
    }
}
