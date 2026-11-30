import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Stand-in for Claude Code: accepts the same flags and reports through the real `splashdownctl hook`.
let fakeClaude = #"""
#!/bin/sh
echo "ARGS: $*"
sid=""
while [ $# -gt 0 ]; do
  case "$1" in --session-id|--resume) sid="$2"; shift;; esac
  shift
done
send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"cwd\":\"$PWD\",\"source\":\"startup\"}"
echo "ready"
while IFS= read -r line; do
  case "$line" in
    prompt) send "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"$sid\",\"cwd\":\"$PWD\",\"prompt\":\"fix the flaky login test\"}";;
    perm) printf 'Do you want to proceed?\n> 1. Yes\n  2. Yes, and do not ask again\n  3. No\n'
          send "{\"hook_event_name\":\"PermissionRequest\",\"session_id\":\"$sid\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf build\"}}";;
    1) send "{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"$sid\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf build\"}}";;
    stop) send "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"last_assistant_message\":\"Fixed the login test.\"}";;
    newid) sid="rotated-id"; send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"source\":\"clear\"}";;
    fail) send "{\"hook_event_name\":\"StopFailure\",\"session_id\":\"$sid\",\"message\":\"API overloaded\"}";;
    sleep) echo "API Error: Your computer went to sleep mid-response. The response above may be incomplete.";;
    quit) exit 0;;
  esac
  echo "did:$line"
done
"""#

/// Prints OSC 7501 program-status reports, one stage per line of input.
let statusAgent = #"""
#!/bin/sh
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
report() { printf '\033]7501;%s\033\\' "$1"; }
report "state=working:app=claude-code:msg=$(b64 'Reading the code')"
echo stage-working
read -r _
printf 'Do you want to proceed?\n> 1. Yes\n  2. No, keep it\n'
report "state=blocked:kind=permission:msg=$(b64 'Bash: make deploy')"
echo stage-blocked
read -r _
report "state=blocked:kind=question:title=$(b64 'Which region?')"
echo stage-question
read -r _
report "state=done:msg=$(b64 'Deployed.')"
echo stage-done
read -r _
report "state=error:msg=$(b64 'Rate limited')"
echo stage-error
read -r _
report "state=clear"
echo stage-clear
read -r _
"""#

/// An agent with no hooks and no status protocol: only its screen says what it is doing.
let screenAgent = #"""
#!/bin/sh
printf '\033[2J\033[HThinking... (3s - 1.2k tokens - esc to interrupt)\n'
read -r _
printf '\033[2J\033[HApply this change to main.py?\n> 1. Yes, allow once\n  2. No\n'
read -r _
printf '\033[2J\033[Hcodex> \n'
read -r _
"""#

@Suite struct AgentSessionTests {
    func harness() throws -> Harness {
        try Harness(prepare: { dir in
            Harness.script(dir, "fakeclaude", fakeClaude)
            Harness.script(dir, "status-agent", statusAgent)
            Harness.script(dir, "codex", screenAgent)
        })
    }

    @Test func hooksDriveStateActionsPromptsAndResume() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "Claude api", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        #expect(await h.screenContains(id, "ready"))
        // Launched with Splashdown's hook settings and a pre-assigned conversation id.
        let sid = try #require(h.snapshot.workspace.session(id)?.agentSessionID)
        // (The line is wider than the screen, so it is checked in the raw output.)
        #expect(h.seen(id).contains("ARGS: --settings \(h.paths.claudeSettingsFile.path) --session-id \(sid)\r\n"))
        #expect(UUID(uuidString: sid) != nil)
        await h.wait("idle") { h.runtime(id)?.agentState == .idle && h.runtime(id)?.detectedAgent == .claude }

        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        #expect(h.runtime(id)?.agentMessage == "fix the flaky login test")
        await h.wait("prompt recorded") { PromptHistory.loadOwn(h.paths.promptsFile).count == 1 }
        let record = PromptHistory.loadOwn(h.paths.promptsFile)[0]
        #expect(record.text == "fix the flaky login test")
        #expect(record.sessionID == id)
        #expect(record.agentSessionID == sid)
        #expect(record.project == "/usr/share")
        #expect(record.agent == "claude")

        h.type(id, "perm\r")
        await h.wait("needs you") { h.runtime(id)?.agentState == .waiting && h.actions(id).contains { $0.kind == .permission } }
        #expect(h.actions(id)[0].title == "Allow Bash?")
        #expect(h.actions(id)[0].detail == "rm -rf build")
        #expect(h.events.contains { $0.0 == .agentWaiting && $0.1 == id && $0.2 == "Claude api" && $0.3 == "Allow Bash?" })
        // The real choices on screen become buttons.
        await h.wait("options", timeout: 4) { h.actions(id).first?.options.map(\.label) == ["Yes", "Yes, and do not ask again", "No"] }
        #expect(h.actions(id)[0].options.map(\.keys) == ["1", "2", "3"])
        // Looking at the session does not dismiss a question that still needs an answer.
        h.client.send(.focus(id))
        h.client.send(.dismissAllActions)
        h.client.send(.focus(nil))
        h.type(id, "1\r")
        await h.wait("answered") { h.runtime(id)?.agentState == .working && h.actions(id).isEmpty }

        h.type(id, "stop\r")
        await h.wait("finished") { h.runtime(id)?.agentState == .done && h.actions(id).contains { $0.kind == .finished } }
        #expect(h.actions(id)[0].title.hasPrefix("Claude Code finished"))
        #expect(h.actions(id)[0].detail == "Fixed the login test.")
        #expect(h.runtime(id)?.unread == true)
        #expect(h.events.contains { $0.0 == .agentFinished && $0.3 == "Fixed the login test." })
        // The bar under the session: the last prompt and its answer, kept on disk for after a restart.
        #expect(h.runtime(id)?.brief?.prompt == "fix the flaky login test")
        #expect(h.runtime(id)?.brief?.currentReply == "Fixed the login test.")
        await h.wait("brief saved") {
            JSONStore.load(RuntimeState.self, from: h.paths.runtimeFile)?.briefs?[id]?.reply == "Fixed the login test."
        }
        h.client.send(.focus(id))
        await h.wait("seen") { h.actions(id).isEmpty && h.runtime(id)?.agentState == .idle && h.runtime(id)?.unread == false }

        // Finishing while the user watches does not nag.
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "stop\r")
        await h.wait("idle again") { h.runtime(id)?.agentState == .idle }
        #expect(h.actions(id).isEmpty)
        h.client.send(.focus(nil))

        h.type(id, "fail\r")
        await h.wait("error") { h.runtime(id)?.agentState == .error && h.actions(id).contains { $0.kind == .failed } }
        #expect(h.actions(id)[0].title.hasPrefix("Claude Code hit an error"))
        #expect(h.actions(id)[0].detail == "API overloaded")

        // Going on after the error takes the error off the list; a new error puts it back.
        h.type(id, "prompt\r")
        await h.wait("working after the error") { h.runtime(id)?.agentState == .working }
        #expect(!h.actions(id).contains { $0.kind == .failed })
        h.type(id, "fail\r")
        await h.wait("error again") { h.runtime(id)?.agentState == .error && h.actions(id).contains { $0.kind == .failed } }

        // /clear gives the conversation a new id; that is what a later resume must use.
        h.type(id, "newid\r")
        await h.wait("id follows") { h.snapshot.workspace.session(id)?.agentSessionID == "rotated-id" }

        // Restart: resumes only when the transcript exists.
        let transcripts = h.userHome + "/.claude/projects/-usr-share"
        try FileManager.default.createDirectory(atPath: transcripts, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: transcripts + "/rotated-id.jsonl", contents: Data("{}\n".utf8))
        h.client.send(.restartSession(id))
        await h.wait("restarted") { h.runtime(id)?.restartCount == 1 && h.runtime(id)?.runState == .running }
        await h.wait("resumed") { h.seen(id).contains("ARGS: --settings \(h.paths.claudeSettingsFile.path) --resume rotated-id\r\n") }
        #expect(h.actions(id).isEmpty)

        // Quitting the agent ends the session; a rename keeps the conversation id.
        var renamed = try #require(h.snapshot.workspace.session(id))
        renamed.name = "Claude renamed"
        renamed.agentSessionID = nil
        h.client.send(.putSession(renamed, start: false))
        await h.wait("renamed") { h.snapshot.workspace.session(id)?.name == "Claude renamed" }
        #expect(h.snapshot.workspace.session(id)?.agentSessionID == "rotated-id")
        h.type(id, "quit\r")
        await h.wait("exited") { h.runtime(id)?.runState == .exited && h.runtime(id)?.agentState == AgentState.none }
        #expect(h.runtime(id)?.exitCode == 0)
    }

    @Test func anAnswerCutOffBySleepIsContinued() async throws {
        let h = try Harness(configure: { host in
            host.sleepWarmUp = 0.3
            host.sleepSettle = 0.4
        }, prepare: { dir in Harness.script(dir, "fakeclaude", fakeClaude) })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "Claude api", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        #expect(await h.screenContains(id, "ready"))
        await h.wait("claude seen") { h.runtime(id)?.detectedAgent == .claude }
        try await Task.sleep(nanoseconds: 400_000_000) // past the warm-up
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "sleep\r")
        // Once the screen has been quiet a moment, "continue" is typed and sent.
        #expect(await h.screenContains(id, "did:continue"))
        #expect(h.actions(id).contains { $0.title == "Resumed after sleep" })
        // Only once for that notice: well past the settle time in which a second "continue" would come.
        try await Task.sleep(nanoseconds: 700_000_000)
        #expect(h.seen(id).components(separatedBy: "did:continue").count == 2)
    }

    @Test func aMissingTranscriptStartsAFreshConversation() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "c", command: "fakeclaude", agent: .claude, agentSessionID: "never-saved"))
        #expect(await h.screenContains(id, "ready"))
        let sid = try #require(h.snapshot.workspace.session(id)?.agentSessionID)
        #expect(sid != "never-saved")
        #expect(h.seen(id).contains("--session-id \(sid)\r\n"))
    }

    @Test func otherAgentsLaunchAndResumeWithTheirOwnCommands() async throws {
        let h = try Harness(prepare: { dir in
            for name in ["gemini", "claude", "opencode"] { Harness.script(dir, name, "#!/bin/sh\necho \"\(name) ARGS:[$*]\"\nread -r _\n") }
        })
        defer { h.cleanup() }
        let gem = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "g", agent: .gemini))
        // Gemini CLI is given the conversation id, as Claude Code is.
        let first = try #require(await h.conversation(gem))
        #expect(await h.screenContains(gem, "gemini ARGS:[--session-id \(first)]"))
        #expect(h.runtime(gem)?.detectedAgent == .gemini)
        // Gemini has no file for that conversation (nothing was said), so a restart starts a new one
        // instead of resuming an id Gemini would refuse.
        h.client.send(.restartSession(gem))
        await h.wait("restarted") { h.runtime(gem)?.restartCount == 1 && h.runtime(gem)?.runState == .running }
        await h.wait("new conversation") { h.snapshot.workspace.session(gem)?.agentSessionID != first }
        let second = try #require(h.snapshot.workspace.session(gem)?.agentSessionID)
        #expect(await h.screenContains(gem, "gemini ARGS:[--session-id \(second)]"))
        // Once Gemini has saved the conversation, a restart resumes it.
        let chats = URL(fileURLWithPath: h.userHome).appendingPathComponent(".gemini/tmp/project/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        try "{}".write(to: chats.appendingPathComponent("session-2026-11-28T10-00-\(second.prefix(8)).jsonl"), atomically: true, encoding: .utf8)
        h.client.send(.restartSession(gem))
        await h.wait("restarted again") { h.runtime(gem)?.restartCount == 2 && h.runtime(gem)?.runState == .running }
        #expect(await h.screenContains(gem, "gemini ARGS:[--resume \(second)]"))

        // No conversation is known for this one: a restart starts anew, it does not take "the latest"
        // of the folder, which may be another session's.
        let open = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "o", agent: .opencode))
        #expect(await h.screenContains(open, "opencode ARGS:[]"))
        h.client.send(.restartSession(open))
        await h.wait("restarted") { h.runtime(open)?.restartCount == 1 && h.runtime(open)?.runState == .running }
        h.clearOutput(open)
        h.client.send(.attach(open))
        await h.wait("started anew") { h.seen(open).components(separatedBy: "opencode ARGS:[]").count == 3 }
        #expect(!h.seen(open).contains("--continue"))

        // A custom command line is kept as typed; the agent is recognised from it.
        let custom = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "custom", command: "gemini --model pro"))
        #expect(await h.screenContains(custom, "gemini ARGS:[--model pro]"))
        #expect(h.runtime(custom)?.detectedAgent == .gemini)
        // Claude without a custom command.
        let claude = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "plain", agent: .claude))
        #expect(await h.screenContains(claude, "claude ARGS:[--settings"))
    }

    @Test func programStatusProtocolNeedsNoSetup() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await h.shell(name: "work")
        h.type(id, "status-agent\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        #expect(h.runtime(id)?.detectedAgent == .claude)
        #expect(h.runtime(id)?.agentMessage == "Reading the code")

        h.type(id, "\r")
        await h.wait("blocked") { h.actions(id).contains { $0.kind == .permission } }
        #expect(h.actions(id)[0].title == "Claude Code needs permission")
        #expect(h.actions(id)[0].detail == "Bash: make deploy")
        await h.wait("options", timeout: 4) { h.actions(id).first?.options == [ActionOption(label: "Yes", keys: "1"), ActionOption(label: "No, keep it", keys: "2")] }

        h.type(id, "\r")
        await h.wait("question") { h.actions(id).first?.kind == .question }
        #expect(h.actions(id).count == 1)
        #expect(h.runtime(id)?.agentMessage == "Which region?")

        h.type(id, "\r")
        await h.wait("done") { h.runtime(id)?.agentState == .done && h.actions(id).map(\.kind) == [.finished] }
        #expect(h.actions(id)[0].detail == "Deployed.")

        h.type(id, "\r")
        await h.wait("error") { h.runtime(id)?.agentState == .error }
        #expect(h.actions(id).contains { $0.kind == .failed && $0.detail == "Rate limited" })

        h.type(id, "\r")
        await h.wait("cleared") { h.runtime(id)?.agentState == .idle }
        // Back at the shell prompt the session is an ordinary shell again.
        h.type(id, "\r")
        await h.wait("agent gone", timeout: 4) { h.runtime(id)?.detectedAgent == nil && h.runtime(id)?.agentState == AgentState.none }
    }

    @Test func screenReadingCoversAgentsWithoutHooks() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await h.shell(name: "cx")
        h.type(id, "codex\r")
        await h.wait("recognised") { h.runtime(id)?.detectedAgent == .codex }
        await h.wait("working", timeout: 4) { h.runtime(id)?.agentState == .working }
        h.type(id, "\r")
        await h.wait("waiting", timeout: 4) { h.runtime(id)?.agentState == .waiting && !h.actions(id).isEmpty }
        #expect(h.actions(id)[0].title == "Apply this change to main.py?")
        #expect(h.actions(id)[0].options == [ActionOption(label: "Yes, allow once", keys: "1"), ActionOption(label: "No", keys: "2")])
        // An OSC notification from an agent without structured status lands in the list too.
        h.type(id, "\r")
        await h.wait("finished", timeout: 6) { h.runtime(id)?.agentState == .done }
        #expect(h.actions(id).map(\.kind) == [.finished])
        #expect(h.actions(id)[0].title.hasPrefix("Codex finished"))
        h.type(id, "\r")
        await h.wait("agent gone", timeout: 4) { h.runtime(id)?.detectedAgent == nil }
        #expect(h.actions(id).isEmpty || h.actions(id).allSatisfy { !$0.kind.blocking })
    }

    @Test func hooksFromUnknownSessionsAreIgnored() async throws {
        let h = try harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.client.send(.hook(sessionID: "nope", payload: Data(#"{"hook_event_name":"Stop"}"#.utf8)))
        h.client.send(.hook(sessionID: id, payload: Data("not json".utf8)))
        // The CLI never disturbs the agent: bad input and missing service both exit 0.
        h.type(id, "printf '' | \"$SPLASHDOWN_CTL\" hook; echo empty=$?; echo '{}' | SPLASHDOWN_SOCKET=/nope \"$SPLASHDOWN_CTL\" hook; echo nosock=$?\r")
        #expect(await h.screenContains(id, "empty=0"))
        #expect(await h.screenContains(id, "nosock=0"))
        #expect(h.runtime(id)?.agentState == AgentState.none)
        #expect(h.snapshot.actions.isEmpty)
    }
}
