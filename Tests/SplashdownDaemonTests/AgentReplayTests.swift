import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Plays a recording of a real agent's terminal output, one part per line of input, so the service
/// reads exactly the bytes the agent wrote. The recordings are in Tests/Fixtures/agents (see the
/// README there for the versions and how they were made).
let replayScript = #"""
#!/bin/sh
stty -echo -opost 2>/dev/null
printf '\033]2;replay\007'
for part in "$1"/*.bin; do
  read -r _ || exit 0
  cat "$part"
done
read -r _
"""#

/// A stand-in for an agent the user defined: it prints what its patterns look for.
let pilotScript = #"""
#!/bin/sh
echo "pilot ARGS:[$*] MODE=[$PILOT_MODE]"
echo "Session: 0af3-99"
while IFS= read -r line; do
  case "$line" in
    work) echo "Thinking about it";;
    ask) echo "Approve? [y/n]";;
    y) echo "Deployed."; echo "Done in 12s";;
    quit) exit 0;;
  esac
done
"""#

@Suite struct AgentReplayTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/agents")

    /// A session that plays `name`, sized as the terminal the recording was made in.
    func play(_ name: String, as agent: AgentKind, in h: Harness, cols: Int = 132, rows: Int = 49) async -> ID {
        let folder = Self.fixtures.appendingPathComponent(name).path
        #expect(FileManager.default.fileExists(atPath: folder + "/01.bin"))
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: name, command: "replay \(ShellQuote.quote(folder))", agent: agent))
        h.client.send(.resize(id, cols: cols, rows: rows))
        // Ready: the script has set up its terminal and waits for the first line.
        await h.wait("sized and ready") { h.runtime(id)?.cols == cols && h.runtime(id)?.rows == rows && h.runtime(id)?.title == "replay" }
        return id
    }

    func harness(config: String? = nil) throws -> Harness {
        try Harness(config: config, prepare: { dir in
            Harness.script(dir, "replay", replayScript)
            Harness.script(dir, "pilot", pilotScript)
        })
    }

    func step(_ h: Harness, _ id: ID) { h.type(id, "\n") }

    @Test func codexIsFollowedThroughATurnFromItsOwnReports() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let other = await h.shell(name: "elsewhere")
        let id = await play("codex-turn", as: .codex, in: h)
        h.client.send(.focus(other))

        step(h, id) // Codex 0.172.0 has started and says it is idle
        #expect(await h.screenContains(id, "OpenAI Codex (v0.172.0)"))
        await h.wait("idle") { h.runtime(id)?.agentState == .idle }
        #expect(h.runtime(id)?.detectedAgent == .codex)
        step(h, id) // a prompt was sent
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        step(h, id) // Codex asks before running a command
        await h.wait("approval") { h.actions(id).first?.options.count == 3 && h.actions(id).first?.detail == "touch splashdown-fake-test.tmp" }
        let asked = try #require(h.actions(id).first)
        #expect(asked.kind == .permission)
        #expect(asked.title == "Codex needs permission")
        #expect(asked.options.map(\.keys) == ["1", "2", "3"])
        #expect(asked.options.first?.label == "Yes, proceed (y)")
        #expect(asked.options.last?.label == "No, and tell Codex what to do differently (esc)")
        #expect(h.runtime(id)?.agentState == .waiting)
        step(h, id) // answered: it runs the command
        await h.wait("working again") { h.runtime(id)?.agentState == .working && h.actions(id).isEmpty }
        step(h, id) // the turn is done
        await h.wait("done") { h.runtime(id)?.agentState == .done }
        #expect(h.actions(id).map(\.kind) == [.finished])
        #expect(h.actions(id).first?.title == "Codex finished")
        #expect(h.runtime(id)?.unread == true)
        step(h, id) // Codex itself goes back to idle when its terminal gets the keyboard
        await h.wait("idle after a look") { h.runtime(id)?.agentState == .idle }
        step(h, id) // the next prompt
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        step(h, id) // stopped with Esc: idle, and nothing "finished"
        await h.wait("interrupted") { h.runtime(id)?.agentState == .idle }
        #expect(!h.actions(id).contains { $0.kind == .finished })
        step(h, id) // a prompt the API fails on
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        step(h, id)
        await h.wait("error") { h.runtime(id)?.agentState == .error }
        #expect(h.actions(id).contains { $0.kind == .failed && $0.title == "Codex hit an error in codex-turn" })
    }

    @Test func codexStartUpDialogsAreInTheInbox() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let trust = await play("codex-trust", as: .codex, in: h)
        step(h, trust)
        await h.wait("trust question") { h.actions(trust).first?.options.count == 2 }
        let asked = try #require(h.actions(trust).first)
        #expect(asked.kind == .question)
        #expect(asked.title == "Trust this folder?")
        // The dialog takes Return, not the number.
        #expect(asked.options == [ActionOption(label: "Trust and continue", keys: "\r"),
                                  ActionOption(label: "Back to Agent Command Center", keys: "\u{1b}[B\r")])
        #expect(h.runtime(trust)?.agentState == .waiting)

        let signIn = await play("codex-signin", as: .codex, in: h)
        step(h, signIn)
        await h.wait("sign-in") { h.actions(signIn).first?.options.count == 3 }
        #expect(h.actions(signIn).first?.kind == .auth)
        #expect(h.actions(signIn).first?.title == "Codex needs you to sign in")
        #expect(h.actions(signIn).first?.options.map(\.label) == ["Sign in with ChatGPT", "Sign in with Device Code", "Sign in another way"])
    }

    @Test func openCodeFinishesATurnAndSaysWhichConversationItHolds() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let other = await h.shell(name: "elsewhere")
        let id = await play("opencode-turn", as: .opencode, in: h)
        h.client.send(.focus(other))
        step(h, id) // OpenCode 2.4.1 has started
        await h.wait("idle") { h.runtime(id)?.agentState == .idle }
        step(h, id) // a prompt was sent
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        await h.wait("conversation") { h.runtime(id)?.agentSessionID == "ses_ddbc3e033ffewzSRTfm1eyaDd5" }
        // …and it is saved with the session, for `opencode --session` after a restart.
        #expect(h.snapshot.workspace.session(id)?.agentSessionID == "ses_ddbc3e033ffewzSRTfm1eyaDd5")
        #expect(h.runtime(id)?.agentMessage == "")
        step(h, id) // OpenCode reports "idle" when the answer is there: that is a finished turn
        await h.wait("finished") { h.runtime(id)?.agentState == .done }
        #expect(h.actions(id).map(\.title) == ["OpenCode finished"])
        #expect(await h.screenContains(id, "pong"))
    }

    @Test func openCodePermissionCanBeAnsweredFromTheInbox() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await play("opencode-permission", as: .opencode, in: h)
        step(h, id)
        await h.wait("idle") { h.runtime(id)?.agentState == .idle }
        step(h, id)
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        step(h, id) // "△ Permission required"
        await h.wait("permission") { h.actions(id).first?.options.count == 3 && h.actions(id).first?.detail == "touch splashdown-oc-test.tmp" }
        let asked = try #require(h.actions(id).first)
        #expect(asked.kind == .permission)
        #expect(asked.title == "OpenCode needs permission")
        #expect(asked.options == [ActionOption(label: "Allow once", keys: "\r"), ActionOption(label: "Always allow", keys: "\u{1b}[C\r"),
                                  ActionOption(label: "Reject", keys: "\u{1b}[C\u{1b}[C\r")])
        #expect(h.runtime(id)?.agentSessionID == "ses_ddbc2b7ccffe8dqTpD9eqwhLu0")
    }

    @Test func geminiStartUpDialogsAreInTheInbox() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await play("gemini-start", as: .gemini, in: h)
        step(h, id) // Gemini CLI 0.71.1 in a folder it has not seen
        await h.wait("trust question") { h.actions(id).first?.options.count == 3 }
        #expect(h.actions(id).first?.kind == .question)
        #expect(h.actions(id).first?.title == "Do you trust the files in this folder?")
        #expect(h.actions(id).first?.options.map(\.label) == ["Trust folder (work)", "Trust parent folder (bfa)", "Don't trust"])
        #expect(h.actions(id).first?.options.map(\.keys) == ["1", "2", "3"])
        #expect(h.runtime(id)?.title.hasPrefix("◇") == true)
        step(h, id) // trusted: Gemini starts again and asks how to sign in
        await h.wait("sign-in") { h.actions(id).first?.kind == .auth }
        await h.wait("choices") { h.actions(id).first?.options.map(\.label) == ["Sign in with Google", "Use Gemini API Key", "Vertex AI"] }
        #expect(h.actions(id).first?.title == "Gemini needs you to sign in")
        #expect(h.actions(id).count == 1)
    }

    @Test func aiderQuestionsAndTurnsAreReadFromItsScreen() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let other = await h.shell(name: "elsewhere")
        let asks = await play("aider-questions", as: .aider, in: h)
        step(h, asks) // aider 0.86.2 without a model or a key
        await h.wait("first question") { h.actions(asks).first?.title == "Add .aider* to .gitignore (recommended)?" }
        #expect(h.actions(asks).first?.options == [ActionOption(label: "Yes", keys: "y\r"), ActionOption(label: "No", keys: "n\r")])
        step(h, asks)
        await h.wait("second question") { h.actions(asks).first?.title == "Login to OpenRouter or create a free account?" }
        step(h, asks)
        await h.wait("third question") { h.actions(asks).first?.title == "Open documentation URL for more info?" }
        await h.wait("three choices") { h.actions(asks).first?.options.map(\.label) == ["Yes", "No", "Don't ask again"] }
        #expect(h.actions(asks).count == 1)

        let turn = await play("aider-turn", as: .aider, in: h)
        h.client.send(.focus(other))
        step(h, turn) // started, at its prompt
        #expect(await h.screenContains(turn, "Aider v0.86.2"))
        await h.wait("idle") { h.runtime(turn)?.agentState == .idle }
        step(h, turn) // "Waiting for openai/fake-model"
        await h.wait("working") { h.runtime(turn)?.agentState == .working }
        step(h, turn) // the answer and the prompt again
        await h.wait("finished") { h.runtime(turn)?.agentState == .done }
        #expect(h.actions(turn).map(\.title) == ["aider finished"])
    }

    // MARK: Agents the user defined

    static let pilotConfig = """
    agent.pilot.name = Pilot
    agent.pilot.command = pilot --fast
    agent.pilot.resume = pilot --resume {id}
    agent.pilot.id-pattern = Session: ([0-9a-f-]+)
    agent.pilot.env = PILOT_MODE=terminal
    agent.pilot.working = ^Thinking
    agent.pilot.waiting = Approve\\? \\[y/n\\]
    agent.pilot.finished = ^Done in \\d+s
    """

    @Test func aCustomAgentIsStartedFollowedAndResumed() async throws {
        let h = try harness(config: Self.pilotConfig)
        defer { h.cleanup() }
        let other = await h.shell(name: "elsewhere")
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "p", agent: AgentKind("pilot")))
        h.client.send(.focus(other))
        // Its command and its environment.
        #expect(await h.screenContains(id, "pilot ARGS:[--fast] MODE=[terminal]"))
        #expect(h.runtime(id)?.detectedAgent == AgentKind("pilot"))
        // The conversation id is read where the definition says it is.
        #expect(await h.conversation(id) == "0af3-99")
        h.type(id, "work\n")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "ask\n")
        await h.wait("waiting") { h.runtime(id)?.agentState == .waiting }
        #expect(h.actions(id).first?.kind == .permission)
        #expect(h.actions(id).first?.title == "Pilot is waiting for your answer")
        h.type(id, "y\n")
        await h.wait("finished") { h.runtime(id)?.agentState == .done }
        #expect(h.actions(id).map(\.title) == ["Pilot finished"])
        // A restart takes the conversation up again with the resume command.
        h.client.send(.restartSession(id))
        await h.wait("restarted") { h.runtime(id)?.restartCount == 1 && h.runtime(id)?.runState == .running }
        #expect(await h.screenContains(id, "pilot ARGS:[--resume 0af3-99] MODE=[terminal]"))

        // Typed into a shell it is recognised as well.
        h.type(other, "pilot\r")
        await h.wait("recognised") { h.runtime(other)?.detectedAgent == AgentKind("pilot") }
        h.type(other, "ask\n")
        await h.wait("waiting in the shell") { h.runtime(other)?.agentState == .waiting }
        h.type(other, "quit\n")
        await h.wait("agent gone", timeout: 4) { h.runtime(other)?.detectedAgent == nil }
    }

    @Test func anAgentAddedToTheSettingsWorksWithoutARestart() async throws {
        let h = try harness()
        defer { h.cleanup() }
        _ = await h.shell(name: "elsewhere")
        // The app writes the config; the service reads it again before it starts the session.
        try Self.pilotConfig.write(to: h.paths.configFile, atomically: true, encoding: .utf8)
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "late", agent: AgentKind("pilot")))
        #expect(await h.screenContains(id, "pilot ARGS:[--fast] MODE=[terminal]"))
        h.type(id, "ask\n")
        await h.wait("waiting") { h.actions(id).first?.title == "Pilot is waiting for your answer" }
        // An agent whose definition is gone runs its id as the command, and says so when that is nothing.
        let gone = newID()
        h.client.send(.putSession(SessionSpec(id: gone, contextID: h.contextID, kind: .agent, name: "gone", agent: AgentKind("no-such-agent-here")), start: true))
        await h.wait("ended") { h.runtime(gone)?.runState == .exited }
        #expect(h.runtime(gone)?.exitCode == 127)
    }

    @Test func splashdownctlStartsACustomAgentByIdOrName() async throws {
        let h = try harness(config: Self.pilotConfig)
        defer { h.cleanup() }
        _ = await h.shell(name: "elsewhere")
        func ctl(_ args: [String]) throws -> (status: Int32, out: String, err: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: Harness.ctlPath)
            p.arguments = args
            p.environment = ["SPLASHDOWN_HOME": h.paths.home.path, "HOME": h.userHome, "PATH": "/usr/bin:/bin"]
            p.currentDirectoryURL = URL(fileURLWithPath: h.userHome)
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.standardInput = FileHandle.nullDevice
            try p.run()
            let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
        }
        let made = try ctl(["new", "--agent", "Pilot"])
        #expect(made.status == 0, "\(made.err)")
        let id = made.out.trimmingCharacters(in: .whitespacesAndNewlines)
        await h.wait("session") { h.snapshot.workspace.session(id) != nil }
        #expect(h.snapshot.workspace.session(id)?.agent == AgentKind("pilot"))
        #expect(h.snapshot.workspace.session(id)?.name == "Pilot")
        h.client.send(.attach(id))
        #expect(await h.screenContains(id, "pilot ARGS:[--fast]"))
        let unknown = try ctl(["new", "--agent", "nobody"])
        #expect(unknown.status != 0)
        #expect(unknown.err.contains("Unknown agent nobody"))
        #expect(unknown.err.contains("pilot"))
    }

    @Test func codexConversationIsTakenFromItsSessionFileAndResumed() async throws {
        // A stand-in that writes the session file the way Codex 0.172.0 does, when the first prompt is sent.
        let fakeCodex = #"""
        #!/bin/sh
        echo "codex ARGS:[$*]"
        report() { printf '\033]7501;%s\033\\' "$1"; }
        report "state=idle:app=codex"
        while IFS= read -r line; do
          case "$line" in
            prompt) report "state=working:app=codex"
                    d="$HOME/.codex/sessions/$(date +%Y/%m/%d)"; mkdir -p "$d"
                    printf '{"type":"session_meta","payload":{"id":"01a2-thread","cwd":"%s"}}\n' "$PWD" > "$d/rollout-2026-11-28T23-22-48-01a2-thread.jsonl"
                    echo asked;;
            done) report "state=done:app=codex";;
          esac
        done
        """#
        let h = try Harness(prepare: { dir in Harness.script(dir, "codex", fakeCodex) })
        defer { h.cleanup() }
        _ = await h.shell(name: "elsewhere")
        let idle = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "idle", cwd: h.userHome, agent: .codex))
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "cx", cwd: h.userHome, agent: .codex))
        #expect(await h.screenContains(id, "codex ARGS:[]"))
        h.type(id, "prompt\n")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        #expect(await h.conversation(id) == "01a2-thread")
        #expect(h.runtime(id)?.agentSessionID == "01a2-thread")
        // The other Codex session in the same folder sent no prompt: the file is not its.
        #expect(h.snapshot.workspace.session(idle)?.agentSessionID == nil)
        h.type(id, "done\n")
        await h.wait("done") { h.runtime(id)?.agentState == .done }
        h.client.send(.restartSession(id))
        await h.wait("restarted") { h.runtime(id)?.restartCount == 1 && h.runtime(id)?.runState == .running }
        #expect(await h.screenContains(id, "codex ARGS:[resume 01a2-thread]"))
        // A conversation Codex no longer has is not resumed.
        try FileManager.default.removeItem(atPath: h.userHome + "/.codex/sessions")
        h.client.send(.restartSession(id))
        await h.wait("restarted again") { h.runtime(id)?.restartCount == 2 && h.runtime(id)?.runState == .running }
        await h.wait("forgotten") { h.snapshot.workspace.session(id)?.agentSessionID == nil }
        #expect(h.runtime(id)?.lastCommand == "codex")
    }
}
