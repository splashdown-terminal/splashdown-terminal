@testable import SplashdownCore
import Foundation
import Testing

@Suite struct PromptHistoryTests {
    @Test func appendsAndLoadsOwnLog() {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("prompts.jsonl")
        #expect(PromptHistory.loadOwn(url).isEmpty)
        for i in 0..<5 {
            PromptHistory.append(PromptRecord(text: "prompt \(i)\nsecond line", sessionID: "s", agentSessionID: "a", project: "/p",
                                              date: Date(timeIntervalSince1970: Double(i))), to: url)
        }
        let all = PromptHistory.loadOwn(url)
        #expect(all.map(\.text) == (0..<5).map { "prompt \($0)\nsecond line" })
        #expect(all[0].sessionID == "s")
        #expect(PromptHistory.loadOwn(url, limit: 2).map(\.text) == ["prompt 3\nsecond line", "prompt 4\nsecond line"])
    }

    @Test func readsClaudeAndCodexHistory() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let claude = dir.appendingPathComponent("history.jsonl")
        try """
        {"display":"fix the login bug","pastedContents":{},"project":"/Users/me/code/app","sessionId":"abc","timestamp":1700000000000}
        not json
        {"display":"","project":"/x","timestamp":1}
        {"display":"no timestamp"}
        """.write(to: claude, atomically: true, encoding: .utf8)
        let c = PromptHistory.loadClaude(claude)
        #expect(c.map(\.text) == ["fix the login bug", "no timestamp"])
        #expect(c[0].date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(c[0].project == "/Users/me/code/app")
        #expect(c[0].agentSessionID == "abc")
        #expect(PromptHistory.loadClaude(dir.appendingPathComponent("missing")).isEmpty)

        let codex = dir.appendingPathComponent("codex.jsonl")
        try """
        {"session_id":"t1","ts":1700000100,"text":"add tests"}
        {"text":""}
        garbage
        """.write(to: codex, atomically: true, encoding: .utf8)
        let x = PromptHistory.loadCodex(codex)
        #expect(x.count == 1)
        #expect(x[0].agent == "codex")
        #expect(x[0].agentSessionID == "t1")
        #expect(x[0].date == Date(timeIntervalSince1970: 1_700_000_100))
        #expect(PromptHistory.loadCodex(dir.appendingPathComponent("missing")).isEmpty)
    }

    @Test func mergesNewestFirstWithoutRepeats() {
        let a = [PromptRecord(text: "one", agentSessionID: "x", date: Date(timeIntervalSince1970: 1)),
                 PromptRecord(text: "two", agentSessionID: "x", date: Date(timeIntervalSince1970: 3))]
        let b = [PromptRecord(text: "one", sessionID: "s", agentSessionID: "x", date: Date(timeIntervalSince1970: 2)),
                 PromptRecord(text: "one", agentSessionID: "y", date: Date(timeIntervalSince1970: 0))]
        let merged = PromptHistory.merged([a, b])
        #expect(merged.map(\.text) == ["two", "one", "one"])
        #expect(merged[1].sessionID == "s")
        #expect(PromptHistory.merged([a, b], limit: 1).count == 1)
    }

    @Test func buildsSearchItems() {
        let now = Date()
        let records = [PromptRecord(text: "refactor   the\nparser", sessionID: "s1", project: "/Users/me/code/parser", date: now),
                       PromptRecord(text: "hello", agentSessionID: "agent-9", agent: "codex", date: now.addingTimeInterval(-120))]
        let items = PromptHistory.searchItems(records, sessionForAgentID: ["agent-9": "s2"])
        #expect(items[0].title == "refactor the parser")
        #expect(items[0].subtitle == "Claude · parser · now ago")
        #expect(items[0].target == .prompt(sessionID: "s1", text: "refactor   the\nparser", project: "/Users/me/code/parser"))
        #expect(items[1].subtitle == "Codex · 2m ago")
        #expect(items[1].target == .prompt(sessionID: "s2", text: "hello", project: nil))
        #expect(items.allSatisfy { $0.category == .prompts })
    }
}

@Suite struct GitTests {
    /// A repository with one commit on `main`.
    func makeRepo() throws -> (root: URL, repo: String) {
        let root = tempDir("git")
        let repo = root.appendingPathComponent("app").path
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try Git.run(["init", "-q", "-b", "main"], in: repo)
        try Git.run(["config", "user.email", "t@example.com"], in: repo)
        try Git.run(["config", "user.name", "T"], in: repo)
        try Git.run(["config", "commit.gpgsign", "false"], in: repo)
        try "hello".write(toFile: repo + "/README", atomically: true, encoding: .utf8)
        try Git.run(["add", "."], in: repo)
        try Git.run(["commit", "-q", "-m", "first"], in: repo)
        return (root, repo)
    }

    @Test func branchLookupWithoutRunningGit() throws {
        let (root, repo) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Git.currentBranch(at: repo) == "main")
        try FileManager.default.createDirectory(atPath: repo + "/src/deep", withIntermediateDirectories: true)
        #expect(Git.currentBranch(at: repo + "/src/deep") == "main")
        try Git.run(["checkout", "-q", "-b", "feature/x-1"], in: repo)
        #expect(Git.currentBranch(at: repo) == "feature/x-1")
        let sha = try Git.run(["rev-parse", "HEAD"], in: repo)
        try Git.run(["checkout", "-q", "--detach"], in: repo)
        #expect(Git.currentBranch(at: repo) == String(sha.prefix(7)))
        #expect(Git.currentBranch(at: "/") == nil)
        #expect(Git.currentBranch(at: root.path) == nil)
    }

    @Test func brokenGitPointersGiveNoBranch() throws {
        let root = tempDir("git")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a").path, b = root.appendingPathComponent("b").path, c = root.appendingPathComponent("c").path
        for d in [a, b, c] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try "garbage".write(toFile: a + "/.git", atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(at: a) == nil)
        try "gitdir: nowhere".write(toFile: b + "/.git", atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(at: b) == nil)
        // Relative gitdir pointer.
        try FileManager.default.createDirectory(atPath: c + "/real", withIntermediateDirectories: true)
        try "ref: refs/heads/rel\n".write(toFile: c + "/real/HEAD", atomically: true, encoding: .utf8)
        try "gitdir: real\n".write(toFile: c + "/.git", atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(at: c) == "rel")
    }

    @Test func failuresCarryGitsMessage() throws {
        let (root, repo) = try makeRepo()
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try Git.run(["checkout", "-q", "no-such-ref"], in: repo)
            Issue.record("expected failure")
        } catch let failure as Git.Failure {
            #expect(failure.message.contains("no-such-ref"))
            #expect(failure.description == failure.message)
        }
        #expect(throws: Git.Failure.self) { try Git.run(["rev-parse", "--verify", "--quiet", "nope"], in: repo) }
        #expect((try? Git.run(["rev-parse", "--verify", "--quiet", "nope"], in: repo)) == nil)
        do {
            try Git.run(["rev-parse", "--verify", "--quiet", "nope"], in: repo)
        } catch let failure as Git.Failure {
            #expect(failure.message == "git rev-parse failed")
        }
    }
}
