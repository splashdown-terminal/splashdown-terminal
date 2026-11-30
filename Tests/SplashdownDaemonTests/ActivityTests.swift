import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Stand-in for Claude Code that reports its permission mode the two ways the real one does.
private let modeAgent = #"""
#!/bin/sh
send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"m1\",\"permission_mode\":\"plan\",\"source\":\"startup\"}"
echo ready
while IFS= read -r line; do
  case "$line" in
    cycle) printf '\033[2J\033[H> \n  \342\217\265\342\217\265 auto mode on (shift+tab to cycle)\n';;
    prompt) send "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"m1\",\"prompt\":\"go\"}";;
    stop) send "{\"hook_event_name\":\"Stop\",\"session_id\":\"m1\"}";;
    quit) exit 0;;
  esac
done
"""#

@Suite struct ActivityTests {
    @Test func modeAndThinkingTimeFollowTheAgent() async throws {
        let h = try Harness(prepare: { Harness.script($0, "fakeclaude", modeAgent) })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "Claude", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        await h.wait("plan mode from the hook") { h.runtime(id)?.agentMode == .plan }
        #expect(h.runtime(id)?.since != nil)
        #expect(Elapsed.label(for: h.runtime(id))?.hasPrefix("idle ") == true)

        // Shift+Tab: no hook fires, the line under the prompt changes.
        h.type(id, "cycle\r")
        await h.wait("auto mode from the screen") { h.runtime(id)?.agentMode == .auto }

        let idleSince = try #require(h.runtime(id)?.since)
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        let workingSince = try #require(h.runtime(id)?.since)
        #expect(workingSince > idleSince)
        #expect(Elapsed.label(for: h.runtime(id))?.hasPrefix("thinking ") == true)

        // Finished and not looked at, then looked at: the idle time counts from when it finished.
        h.type(id, "stop\r")
        await h.wait("finished") { h.runtime(id)?.agentState == .done || h.runtime(id)?.agentState == .idle }
        let finishedSince = try #require(h.runtime(id)?.since)
        #expect(finishedSince > workingSince)
        h.client.send(.focus(id))
        await h.wait("idle") { h.runtime(id)?.agentState == .idle }
        #expect(h.runtime(id)?.since == finishedSince)

        h.type(id, "quit\r")
        await h.wait("gone") { h.runtime(id)?.runState == .exited }
        #expect(h.runtime(id)?.agentMode == nil && h.runtime(id)?.since == nil)
    }

    @Test func aCommandThatAsksIsSeenWaitingForTheAnswer() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        #expect(h.runtime(id)?.since == nil && h.runtime(id)?.awaitingInput == nil)

        h.type(id, "sh -c 'printf \"Overwrite config.yml? [y/N] \"; read answer; echo got-$answer'\r")
        await h.wait("asking") { h.runtime(id)?.awaitingInput == true }
        #expect(h.runtime(id)?.commandRunning == true)
        #expect(Elapsed.label(for: h.runtime(id))?.hasPrefix("running ") == true)

        h.type(id, "y\r")
        #expect(await h.screenContains(id, "got-y"))
        await h.wait("answered") { h.runtime(id)?.awaitingInput == nil && h.runtime(id)?.commandRunning == false }
        #expect(h.runtime(id)?.since == nil)

        // A command that is merely busy is not asking.
        h.type(id, "sh -c 'echo working on it; sleep 2'\r")
        await h.wait("running") { h.runtime(id)?.commandRunning == true }
        // Past the half second of quiet (and the round after it) that would make it count as asking.
        try await Task.sleep(nanoseconds: 900_000_000)
        #expect(h.runtime(id)?.awaitingInput == nil)
    }
}
