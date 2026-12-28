import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// The service tells windows where the Claude Code in a session keeps its conversation, which is
/// what the compact view reads.
@Suite struct CompactViewServiceTests {
    @Test func theConversationFileOfARunningClaudeIsPublished() async throws {
        let h = try Harness(prepare: { dir in Harness.script(dir, "claude", fakeClaudeWithUsage) })
        defer { h.cleanup() }
        let id = await h.shell()
        #expect(h.runtime(id)?.transcriptPath == nil)
        h.type(id, "claude\r")
        #expect(await h.screenContains(id, "ready"))
        await h.wait("conversation file known") { h.runtime(id)?.transcriptPath?.hasSuffix("/transcript-conv-1.jsonl") == true }
        #expect(h.runtime(id)?.detectedAgent == .claude)

        // A Claude that this one starts through its shell tool reports to the same session. Its
        // conversation is not the one to show, neither when it starts nor when it reports later.
        func report(_ json: String) { h.host.queue.sync { h.host.hook(id, Data(json.utf8)) } }
        report(#"{"hook_event_name":"UserPromptSubmit","session_id":"conv-1","prompt":"go"}"#)
        await h.wait("at work") { h.runtime(id)?.agentState == .working }
        report(#"{"hook_event_name":"SessionStart","session_id":"nested","transcript_path":"/tmp/nested.jsonl","source":"startup"}"#)
        report(#"{"hook_event_name":"Stop","session_id":"nested","transcript_path":"/tmp/nested.jsonl"}"#)
        h.host.queue.sync { h.host.statusLine(id, Data(#"{"session_id":"nested","transcript_path":"/tmp/nested.jsonl"}"#.utf8)) }
        let shown = h.host.queue.sync { h.host.live[id]?.liveTranscript }
        #expect(shown?.hasSuffix("/transcript-conv-1.jsonl") == true)
        #expect(h.runtime(id)?.transcriptPath?.hasSuffix("/transcript-conv-1.jsonl") == true)
        report(#"{"hook_event_name":"Stop","session_id":"conv-1"}"#)

        // /clear starts another file.
        h.type(id, "clear\r")
        await h.wait("the new file") { h.runtime(id)?.transcriptPath?.hasSuffix("/transcript-conv-2.jsonl") == true }

        // It survives being written to disk and read back, as a window that reconnects gets it.
        let runtime = try #require(h.runtime(id))
        let decoded = try JSONDecoder().decode(SessionRuntime.self, from: JSONEncoder().encode(runtime))
        #expect(decoded.transcriptPath == runtime.transcriptPath)

        // Back at the shell there is no conversation to show.
        h.type(id, "quit\r")
        await h.wait("no agent, no file") { h.runtime(id)?.detectedAgent == nil && h.runtime(id)?.transcriptPath == nil }
        // The file is still known for token use, but not as the conversation of whichever Claude starts next.
        let (kept, live) = h.host.queue.sync { (h.host.live[id]?.currentTranscript, h.host.live[id]?.liveTranscript) }
        #expect(kept?.hasSuffix("/transcript-conv-2.jsonl") == true)
        #expect(live == nil)
        h.type(id, "claude\r")
        await h.wait("the next one reports its own") { h.runtime(id)?.transcriptPath?.hasSuffix("/transcript-conv-1.jsonl") == true }
    }

    /// Stand-in for Claude Code that also keeps the record Claude Code keeps of each process: which conversation it holds.
    static let recordedClaude = #"""
    #!/bin/sh
    mkdir -p "$HOME/.claude/sessions"
    printf '{"pid":%s,"sessionId":"own","kind":"interactive"}' "$$" > "$HOME/.claude/sessions/$$.json"
    printf '{"pid":99999,"sessionId":"nested"}' > "$HOME/.claude/sessions/99999.json"
    hook() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
    hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"own\",\"transcript_path\":\"$HOME/own.jsonl\",\"source\":\"startup\"}"
    echo ready
    while IFS= read -r line; do echo "did:$line"; done
    """#

    @Test func aClaudeStartedByClaudeIsNotTheSessionsAgent() async throws {
        let h = try Harness(prepare: { dir in Harness.script(dir, "claude", CompactViewServiceTests.recordedClaude) })
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "claude\r")
        #expect(await h.screenContains(id, "ready"))
        await h.wait("own conversation shown") { h.runtime(id)?.transcriptPath?.hasSuffix("/own.jsonl") == true }
        // Whatever the last periodic look saw: a Claude can start and report before the next one.
        h.host.queue.sync { h.host.live[id]?.foregroundPID = h.host.live[id]?.pid ?? 0 }
        func report(_ json: String) { h.host.queue.sync { h.host.hook(id, Data(json.utf8)) } }
        // Asked of the service itself: what it sends to clients comes a moment later.
        func now() -> SessionRuntime? { h.on { $0.runtimes[id] } }
        func shown() -> String? { now()?.transcriptPath }

        // Whatever state the session's own Claude is in (idle, waiting for a go-ahead, at work), what
        // another process's conversation reports changes nothing here: not the view, not the state, not the id.
        for own in [nil, #"{"hook_event_name":"PermissionRequest","session_id":"own","tool_name":"Bash"}"#,
                    #"{"hook_event_name":"UserPromptSubmit","session_id":"own","prompt":"go"}"#] {
            if let own { report(own) }
            let before = now()?.agentState
            for source in ["startup", "resume"] {
                report(#"{"hook_event_name":"SessionStart","session_id":"nested","transcript_path":"/tmp/nested.jsonl","source":"\#(source)"}"#)
            }
            report(#"{"hook_event_name":"Stop","session_id":"nested","transcript_path":"/tmp/nested.jsonl","last_assistant_message":"nested answer"}"#)
            report(#"{"hook_event_name":"SessionEnd","session_id":"nested","transcript_path":"/tmp/nested.jsonl"}"#)
            h.host.queue.sync { h.host.statusLine(id, Data(#"{"session_id":"nested","transcript_path":"/tmp/nested.jsonl"}"#.utf8)) }
            #expect(shown()?.hasSuffix("/own.jsonl") == true)
            #expect(now()?.agentState == before)
            #expect(now()?.detectedAgent == .claude)
            #expect(now()?.agentSessionID == "own")
            #expect(now()?.brief?.reply != "nested answer")
        }
        // Its tokens are still counted with the session's.
        #expect(h.host.queue.sync { h.host.live[id]?.transcripts["/tmp/nested.jsonl"] != nil })

        // A conversation no record places elsewhere is the session's own: /clear starts a new one.
        report(#"{"hook_event_name":"SessionStart","session_id":"own-2","transcript_path":"/tmp/own-2.jsonl","source":"clear"}"#)
        await h.wait("the new conversation") { shown() == "/tmp/own-2.jsonl" }
    }
}
