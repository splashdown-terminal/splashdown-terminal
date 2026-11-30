import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// A stand-in for Claude Code that reports the hooks a working day is made of, one per line of input.
let workflowAgent = #"""
#!/bin/sh
send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"conv-1\",\"cwd\":\"$PWD\",\"source\":\"startup\"}"
echo "ready"
while IFS= read -r line; do
  case "$line" in
    prompt) send "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"conv-1\",\"permission_mode\":\"auto\",\"prompt\":\"fix the flaky login test\"}";;
    perm) printf 'Do you want to proceed?\n> 1. Yes\n  2. No\n'
          send "{\"hook_event_name\":\"PermissionRequest\",\"session_id\":\"conv-1\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf build\"}}";;
    1) send "{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"conv-1\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf build\"}}";;
    compact) send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"conv-1\",\"source\":\"compact\"}";;
    stop) send "{\"hook_event_name\":\"Stop\",\"session_id\":\"conv-1\",\"last_assistant_message\":\"Fixed.\"}";;
    quit) exit 0;;
  esac
  echo "did:$line"
done
"""#

/// A stand-in for Claude Code that takes whatever is typed as a prompt, and finishes on "stop".
let startPromptAgent = #"""
#!/bin/sh
echo "ARGS: $*"
sid=""; source="startup"
while [ $# -gt 0 ]; do
  case "$1" in --session-id) sid="$2"; shift;; --resume) sid="$2"; source="resume"; shift;; esac
  shift
done
# As Claude Code does, it keeps a transcript of the conversation, which is what makes it one that can be resumed.
mkdir -p "$HOME/.claude/projects/p"; : >> "$HOME/.claude/projects/p/$sid.jsonl"
send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"cwd\":\"$PWD\",\"source\":\"$source\"}"
echo "ready"
while IFS= read -r line; do
  case "$line" in
    stop) send "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"last_assistant_message\":\"Done.\"}";;
    quit) exit 0;;
    "") ;;
    *) send "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"$sid\",\"prompt\":\"$line\"}"; echo "got:$line";;
  esac
done
"""#

@Suite struct WorkflowServiceTests {
    func days(_ h: Harness) -> [WorkflowSessionDay] {
        let key = h.host.queue.sync { h.workflowKeys.values[WorkflowRecorder.keyID] ?? "" }
        return WorkflowLog.days(in: h.paths.workflowDir, privateKey: key)
    }

    func work(_ h: Harness, _ id: ID) async {
        #expect(await h.screenContains(id, "ready"))
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "perm\r")
        await h.wait("asking") { h.runtime(id)?.agentState == .waiting }
        h.type(id, "1\r")
        await h.wait("working again") { h.runtime(id)?.agentState == .working }
        h.type(id, "compact\r")
        #expect(await h.screenContains(id, "did:compact"))
        h.type(id, "stop\r")
        await h.wait("finished") { h.runtime(id)?.agentState == .done || h.runtime(id)?.agentState == .idle }
    }

    @Test func whatAnAgentDoesIsCountedForItsContextAndKeptSealed() async throws {
        let h = try Harness(configure: { $0.workflowSaveTicks = 2 }, prepare: { dir in Harness.script(dir, "fakeclaude", workflowAgent) })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "api", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        await work(h, id)
        await h.wait("the turn is saved") { self.days(h).first?.turns == 1 }
        let day = try #require(days(h).first)
        #expect(day.sessionID == id)
        #expect(day.day == WorkflowTally.day(Date()))
        #expect(day.contextID == h.contextID)
        #expect(day.contextName == h.snapshot.workspace.context(h.contextID)?.name)
        #expect(day.kind == "agent")
        #expect(day.agent == "claude")
        #expect(day.conversation == "conv-1")
        #expect(day.folder == "/usr/share")
        #expect(day.prompts == 1)
        #expect(day.shortPrompts == 1)
        #expect(day.firstPromptPrint == WorkflowTally.print(of: "fix the flaky login test"))
        #expect(day.modes == ["auto": 1])
        #expect(day.permissionsAsked == 1)
        #expect(day.toolCalls == 1)
        #expect(day.tools == ["Bash": 1])
        #expect(day.compactions == 1)
        #expect(day.starts == ["startup": 1, "compact": 1])
        #expect(day.waits == 1)
        #expect((day.seconds["working"] ?? 0) > 0)
        #expect(day.peakWorkingInContext == 1)

        // How far the counting has come is written in the open for the panel: numbers, sessions and days only.
        await h.wait("progress written") { WorkflowProgress.load(h.paths.workflowProgressFile)?.context(h.contextID).prompts == 1 }
        let progress = try #require(WorkflowProgress.load(h.paths.workflowProgressFile))
        #expect(progress.context(h.contextID).sessions == [id])
        #expect(progress.context(h.contextID).days == [WorkflowTally.day(Date())])
        #expect(progress.contexts.count == 1)

        // Nothing in Splashdown's folder for this says what was typed, and what is there does not open without the key.
        let folder = h.paths.workflowDir
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let text = String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
            #expect(!text.contains("flaky"))
            #expect(!text.contains("conv-1"))
        }
        #expect(WorkflowLog.days(in: folder, privateKey: WorkflowLog.newKeyPair().privateKey).isEmpty)
        #expect((try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // The session ends: what it counted last is saved without waiting for the next round of saving.
        h.host.queue.sync { h.host.workflowSaveTicks = 1_000_000 }
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "quit\r")
        await h.wait("the second prompt is saved") { self.days(h).first?.prompts == 2 }
    }

    @Test func switchingItOffDeletesWhatWasCountedAndItsKey() async throws {
        let h = try Harness(configure: { $0.workflowSaveTicks = 2 }, prepare: { dir in Harness.script(dir, "fakeclaude", workflowAgent) })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "api", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        await work(h, id)
        await h.wait("saved") { self.days(h).first?.turns == 1 }
        #expect(h.host.queue.sync { h.workflowKeys.values[WorkflowRecorder.keyID] } != nil)

        try "workflow-measure = false\n".write(to: h.paths.configFile, atomically: true, encoding: .utf8)
        await h.wait("deleted") { !FileManager.default.fileExists(atPath: h.paths.workflowDir.path) }
        #expect(h.host.queue.sync { h.workflowKeys.values.isEmpty })
        // And nothing is counted while it is off.
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "stop\r")
        await h.wait("finished") { h.runtime(id)?.agentState != .working }
        // Longer than the 0.4 s between saves here.
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(!FileManager.default.fileExists(atPath: h.paths.workflowDir.path))

        // Switched on again it starts from nothing, with a new key.
        try "workflow-measure = true\n".write(to: h.paths.configFile, atomically: true, encoding: .utf8)
        await h.wait("on again") { h.host.queue.sync { h.host.workflow.enabled } }
        h.type(id, "prompt\r")
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        h.type(id, "stop\r")
        await h.wait("counted anew") { self.days(h).first?.turns == 1 }
        #expect(days(h).first?.prompts == 1)
        await h.wait("progress from nothing") { WorkflowProgress.load(h.paths.workflowProgressFile)?.context(h.contextID).prompts == 1 }
    }

    @Test func aSessionWithoutAnAgentLeavesNothingBehind() async throws {
        let h = try Harness(configure: { $0.workflowSaveTicks = 1 })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, name: "shell", cwd: "/usr/share"))
        h.type(id, "echo he''llo\r")
        #expect(await h.screenContains(id, "hello"))
        // A few of the 0.2 s save rounds here.
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(!FileManager.default.fileExists(atPath: h.paths.workflowDir.path))
        #expect(h.host.queue.sync { h.workflowKeys.values.isEmpty })
    }

    @Test func theKeyGoesToTheRealKeychainAndIsRemovedWithTheCounts() throws {
        // A throwaway item in the login Keychain, removed again whatever happens.
        let keys = KeychainSecretStore(service: "io.github.splashdown-terminal.splashdown.test.\(UUID().uuidString)", label: "Splashdown test", purpose: "A test")
        defer { try? keys.save([:]) }
        guard (try? keys.load()) != nil else { return } // no usable Keychain here
        let home = URL(fileURLWithPath: "/tmp/bf-wfk-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        var notes: [String] = []
        let recorder = WorkflowRecorder(paths: SplashdownPaths(home: home), keys: keys, note: { notes.append($0) })
        recorder.setEnabled(true)
        recorder.hook("s1", HookEvent(json: ["hook_event_name": "UserPromptSubmit", "prompt": "starta"])!)
        recorder.flush(identity: { _ in WorkflowRecorder.Identity(contextID: "c1", contextName: "Assets", kind: "agent") })
        #expect(notes.isEmpty)
        let key = try #require(try keys.load()[WorkflowRecorder.keyID])
        let days = WorkflowLog.days(in: home.appendingPathComponent("workflow"), privateKey: key)
        #expect(days.map(\.prompts) == [1])
        #expect(days.first?.contextName == "Assets")
        recorder.setEnabled(false)
        #expect(try keys.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("workflow").path))
    }

    @Test func aStoreThatCannotKeepItsKeyCountsNothingAndSaysSoOnce() throws {
        let keys = MemorySecretStore()
        keys.failure = SecretStoreError("locked")
        let home = URL(fileURLWithPath: "/tmp/bf-wff-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        var notes: [String] = []
        let recorder = WorkflowRecorder(paths: SplashdownPaths(home: home), keys: keys, note: { notes.append($0) })
        recorder.setEnabled(true)
        for _ in 1...3 {
            recorder.hook("s1", HookEvent(json: ["hook_event_name": "UserPromptSubmit", "prompt": "starta"])!)
            recorder.flush(identity: { _ in nil })
        }
        #expect(notes.count == 1)
        // Nothing sealed with a key that was never kept.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("workflow").path)) ?? []
        #expect(left.isEmpty)
    }

    @Test func theAppIsGivenTheCountsAndASessionIsNot() async throws {
        let h = try Harness(configure: { $0.workflowSaveTicks = 1_000_000 }, prepare: { dir in Harness.script(dir, "fakeclaude", workflowAgent) })
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "api", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        await work(h, id)
        // Asked for by the app: what is counted so far is saved first, so nothing is five minutes old.
        let answer = await withCheckedContinuation { (done: CheckedContinuation<([WorkflowSessionDay], String?), Never>) in
            h.client.workflowDays { days, problem in done.resume(returning: (days, problem)) }
        }
        #expect(answer.1 == nil)
        #expect(answer.0.map(\.sessionID) == [id])
        #expect(answer.0.first?.prompts == 1)
        #expect(answer.0.first?.asked == ["Bash(rm)": 1])
        #expect(answer.0.first?.contextID == h.contextID)
        // A program inside a session may not read them.
        #expect(!h.host.queue.sync { h.host.permits(.workflowDays(request: 1), role: .session(id), peer: nil) })
        #expect(!h.host.queue.sync { h.host.permits(.workflowDays(request: 1), role: .tool, peer: nil) })
        // Without its key the counts cannot be opened, and the answer says so.
        h.host.queue.sync { h.workflowKeys.values = [:] }
        let locked = await withCheckedContinuation { (done: CheckedContinuation<([WorkflowSessionDay], String?), Never>) in
            h.client.workflowDays { days, problem in done.resume(returning: (days, problem)) }
        }
        #expect(locked.0.isEmpty)
        #expect(locked.1?.contains("Keychain") == true)
    }

    @Test func theContextsStartPromptIsTypedForANewConversationAndNotCountedAsTyped() async throws {
        let h = try Harness(configure: { $0.workflowSaveTicks = 2; $0.startPromptDelay = 0.2 }, prepare: { dir in Harness.script(dir, "fakeclaude", startPromptAgent) })
        defer { h.cleanup() }
        let contextID = h.contextID
        var context = try #require(h.host.queue.sync { h.host.workspace.context(contextID) })
        context.startPrompt = "starta"
        h.client.send(.putContext(context))
        await h.wait("context saved") { h.snapshot.workspace.context(h.contextID)?.startPrompt == "starta" }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .agent, name: "worker", command: "fakeclaude", cwd: "/usr/share", agent: .claude))
        // Splashdown types it and sends it; the agent takes it as a prompt.
        #expect(await h.screenContains(id, "got:starta"))
        await h.wait("working") { h.runtime(id)?.agentState == .working }
        await h.wait("counted") { self.days(h).first?.typedBySplashdown == 1 }
        let day = try #require(days(h).first)
        #expect(day.prompts == 1)
        #expect(day.promptPrints.isEmpty)
        #expect(day.firstPromptPrint == nil)
        // In Splashdown's prompt log it is marked as not typed by the user.
        let logged = PromptHistory.loadOwn(h.paths.promptsFile)
        #expect(logged.map(\.text) == ["starta"])
        #expect(logged.first?.auto == true)
        // What the user types after it counts as typed.
        h.type(id, "more\r")
        await h.wait("second prompt") { PromptHistory.loadOwn(h.paths.promptsFile).count == 2 }
        #expect(PromptHistory.loadOwn(h.paths.promptsFile).last?.auto == nil)
    }

    @Test func aSessionSetToStartOverBeginsANewConversationWhenItsAgentFinishesAndStopsWhenThereIsNothingLeft() async throws {
        let h = try Harness(configure: { $0.startPromptDelay = 0.2; $0.startOverPause = 20; $0.startOverDelay = 0.2 }, prepare: { dir in Harness.script(dir, "fakeclaude", startPromptAgent) })
        defer { h.cleanup() }
        let contextID = h.contextID
        var context = try #require(h.host.queue.sync { h.host.workspace.context(contextID) })
        context.startPrompt = "starta"
        h.client.send(.putContext(context))
        await h.wait("context saved") { h.snapshot.workspace.context(h.contextID)?.startPrompt == "starta" }
        var spec = SessionSpec(contextID: h.contextID, kind: .agent, name: "worker", command: "fakeclaude", cwd: "/usr/share", agent: .claude)
        spec.startOver = true
        let id = await h.open(spec)
        #expect(await h.screenContains(id, "got:starta"))
        let first = try #require(h.snapshot.workspace.session(id)?.agentSessionID)
        // When the agent finishes, a new conversation begins and gets the prompt again. Even a quick
        // first job: only finishing again soon after starting over means there is nothing left.
        h.clearOutput(id)
        h.type(id, "stop\r")
        await h.wait("a new conversation", timeout: 12) { (h.snapshot.workspace.session(id)?.agentSessionID).map { $0 != first } ?? false }
        #expect(await h.screenContains(id, "got:starta", timeout: 12))
        #expect(h.snapshot.workspace.session(id)?.startOver == true)
        #expect((h.runtime(id)?.restartCount ?? 0) >= 1)
        // A new conversation, although the old one has a transcript and could have been resumed.
        #expect(!h.seen(id).contains("--resume"))
        // It finishes again at once: nothing left to do, so it no longer starts over, and says so.
        let second = h.snapshot.workspace.session(id)?.agentSessionID
        h.type(id, "stop\r")
        await h.wait("no longer starting over") { h.snapshot.workspace.session(id)?.startOver == false }
        #expect(h.actions(id).contains { $0.title == "worker has nothing left to do" })
        // Well past the 0.2 s a new start would take.
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(h.snapshot.workspace.session(id)?.agentSessionID == second)
    }

    @Test func theUsersOwnFolderKeepsItsKeyInTheKeychainAndAnyOtherInAFile() {
        let own = SplashdownPaths(environment: ["HOME": NSHomeDirectory()])
        #expect((WorkflowRecorder.keyStore(paths: own, environment: [:]) as? KeychainSecretStore)?.service == "io.github.splashdown-terminal.splashdown.workflow")
        // Also when a file is named: the user's own counts never get a key that lies in a file.
        #expect(WorkflowRecorder.keyStore(paths: own, environment: ["SPLASHDOWN_SECRETS_FILE": "/tmp/x"]) is KeychainSecretStore)
        let other = SplashdownPaths(home: URL(fileURLWithPath: "/tmp/bf-elsewhere"))
        #expect(WorkflowRecorder.keyStore(paths: other, environment: [:]).location.contains("/tmp/bf-elsewhere/workflow-key.json"))
        #expect(WorkflowRecorder.keyStore(paths: other, environment: ["SPLASHDOWN_SECRETS_FILE": "/tmp/s.json"]).location.contains("/tmp/s.json.workflow-key"))
    }
}
