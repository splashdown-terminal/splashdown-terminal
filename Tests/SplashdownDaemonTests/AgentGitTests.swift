@testable import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

@Suite struct AgentGitTests {
    func git(_ arguments: String..., in dir: String) { Repos.git(arguments, in: dir) }

    /// A repository with one commit, pushed to a local remote.
    func repository() -> (root: String, repo: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agit-\(UUID().uuidString.prefix(6))").path
        let repo = root + "/app"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        git("init", "--bare", "-b", "main", root + "/origin.git", in: root)
        git("clone", root + "/origin.git", repo, in: root)
        for (k, v) in [("user.name", "T"), ("user.email", "t@example.com"), ("commit.gpgsign", "false")] { git("config", k, v, in: repo) }
        git("checkout", "-B", "main", in: repo)
        git("commit", "--allow-empty", "-m", "one", in: repo)
        git("push", "-u", "origin", "main", in: repo)
        return (root, repo)
    }

    func hook(_ h: Harness, _ id: ID, _ json: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: json)
        h.on { $0.hook(id, data) }
    }

    @Test func theBranchFollowsWhereTheAgentCommits() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let (root, repo) = repository()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = await h.shell(cwd: repo)
        await h.wait("branch") { h.runtime(id)?.gitBranch == "main" }
        #expect(await h.wait("in step") { h.runtime(id)?.gitAhead == 0 && h.runtime(id)?.gitBehind == 0 })

        // The agent adds a worktree on a new branch and commits there; its own folder stays put.
        let tree = root + "/app-feature"
        git("worktree", "add", "-b", "feature", tree, in: repo)
        hook(h, id, ["hook_event_name": "PostToolUse", "cwd": repo, "tool_name": "Bash",
                     "tool_input": ["command": "git worktree add -b feature ../app-feature main"]])
        #expect(await h.wait("worktree branch") { h.runtime(id)?.gitBranch == "feature" })
        #expect(h.runtime(id)?.agentGitDir == tree)
        git("commit", "--allow-empty", "-m", "two", in: tree)
        hook(h, id, ["hook_event_name": "PostToolUse", "cwd": repo, "tool_name": "Bash",
                     "tool_input": ["command": "cd ../app-feature && git commit --allow-empty -m two"]])
        #expect(await h.wait("one to push") { h.runtime(id)?.gitAhead == 1 }, "never pushed: what no remote has")

        // Reading files elsewhere changes nothing; committing in the session's own repository goes back to it.
        hook(h, id, ["hook_event_name": "PostToolUse", "cwd": repo, "tool_name": "Bash", "tool_input": ["command": "git -C ../app-feature log"]])
        #expect(h.runtime(id)?.gitBranch == "feature")
        git("commit", "--allow-empty", "-m", "three", in: repo)
        hook(h, id, ["hook_event_name": "PostToolUse", "cwd": repo, "tool_name": "Bash", "tool_input": ["command": "git commit -m three"]])
        #expect(await h.wait("back on main") { h.runtime(id)?.gitBranch == "main" && h.runtime(id)?.agentGitDir == nil })
        #expect(await h.wait("one ahead") { h.runtime(id)?.gitAhead == 1 })
    }

    @Test func renameInClaudeRenamesTheSession() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rn-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let transcript = dir.appendingPathComponent("t.jsonl")
        try Data("{\"type\":\"user\"}\n".utf8).write(to: transcript)
        let id = await h.shell(name: "Claude Code")
        hook(h, id, ["hook_event_name": "SessionStart", "session_id": "s1", "transcript_path": transcript.path, "cwd": dir.path])

        let handle = try FileHandle(forWritingTo: transcript)
        handle.seekToEndOfFile()
        handle.write(Data("{\"type\":\"custom-title\",\"customTitle\":\"bug hunt\",\"sessionId\":\"s1\"}\n".utf8))
        try handle.close()
        h.on { $0.live[id]?.usageDirty = true }
        #expect(await h.wait("renamed") { h.snapshot.workspace.session(id)?.name == "bug hunt" })

        // Renamed in Splashdown afterwards: reading the same transcript again does not undo it.
        h.on { host in
            if let i = host.workspace.sessions.firstIndex(where: { $0.id == id }) { host.workspace.sessions[i].name = "mine" }
            host.live[id]?.transcripts[transcript.path] = TranscriptScanner()
            host.live[id]?.usageDirty = true
        }
        try await Task.sleep(for: .milliseconds(800))
        #expect(h.on { $0.workspace.session(id)?.name } == "mine")

        // A service that took the session over knows the transcript but has read none of it: a new
        // name is still taken at the next sign of life.
        h.on { $0.live[id]?.transcripts = [:] }
        let again = try FileHandle(forWritingTo: transcript)
        again.seekToEndOfFile()
        again.write(Data("{\"type\":\"custom-title\",\"customTitle\":\"after update\",\"sessionId\":\"s1\"}\n".utf8))
        try again.close()
        hook(h, id, ["hook_event_name": "Stop", "session_id": "s1", "transcript_path": transcript.path, "cwd": dir.path])
        #expect(await h.wait("renamed after a takeover") { h.snapshot.workspace.session(id)?.name == "after update" })
    }

    @Test func renameIsFollowedForAClaudeThatReportsNothing() async throws {
        // Started past the shell integration, so no hook ever fires: only the note Claude Code keeps
        // about its own process says which conversation this is.
        let claude = """
        #!/bin/bash
        mkdir -p "$HOME/.claude/sessions" "$HOME/.claude/projects/-work"
        echo '{"type":"user"}' > "$HOME/.claude/projects/-work/c0ffee-1.jsonl"
        echo "{\\"pid\\":$$,\\"sessionId\\":\\"c0ffee-1\\",\\"cwd\\":\\"/work\\"}" > "$HOME/.claude/sessions/$$.json"
        exec -a claude sleep 60
        """
        let h = try Harness(prepare: { Harness.script($0, "claude", claude) })
        defer { h.cleanup() }
        let id = await h.shell(name: "Shell")
        h.type(id, "command claude\r")
        let transcript = h.home.appendingPathComponent("userhome/.claude/projects/-work/c0ffee-1.jsonl")
        #expect(await h.wait("transcript found") { h.on { $0.live[id]?.currentTranscript } == transcript.path })

        let handle = try FileHandle(forWritingTo: transcript)
        handle.seekToEndOfFile()
        handle.write(Data("{\"type\":\"custom-title\",\"customTitle\":\"by hand\",\"sessionId\":\"c0ffee-1\"}\n".utf8))
        try handle.close()
        #expect(await h.wait("renamed") { h.snapshot.workspace.session(id)?.name == "by hand" })
    }
}
