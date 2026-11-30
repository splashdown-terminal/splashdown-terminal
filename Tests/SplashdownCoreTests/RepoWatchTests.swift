@testable import SplashdownCore
import Foundation
import Testing

@Suite struct RepoWatchTests {
    private func makeRepo() -> String {
        let dir = tempDir("watch").path
        Repos.git(["init", "-b", "main"], in: dir)
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false")] {
            Repos.git(["config", key, value], in: dir)
        }
        try? "one\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        Repos.git(["add", "."], in: dir)
        Repos.git(["commit", "-qm", "First"], in: dir)
        return (dir as NSString).resolvingSymlinksInPath
    }

    @Test func aLookAsksGitForTheRarelyChangingFactsOnlyOnce() throws {
        let repo = makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo) }
        let facts = RepoFacts()
        let first = facts.facts(of: repo)
        #expect(first.remote == nil && first.mainBranch == "main" && first.gitDir.hasSuffix("/.git"))
        _ = facts.facts(of: repo)
        _ = facts.facts(of: repo)
        #expect(facts.lookups == 1)
        // A new remote is noticed at once: it changes the config.
        Thread.sleep(forTimeInterval: 0.02)
        Repos.git(["remote", "add", "origin", "/nowhere"], in: repo)
        #expect(facts.facts(of: repo).remote == "origin")
        #expect(facts.lookups == 2)
    }

    @Test func refStampMovesWithACommitAndNotWithALook() throws {
        let repo = makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo) }
        let before = try #require(Repos.refStamp(of: repo))
        _ = Repos.status(of: repo)
        #expect(Repos.refStamp(of: repo) == before)
        Thread.sleep(forTimeInterval: 0.02)
        try "two\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        Repos.git(["commit", "-qam", "Second"], in: repo)
        #expect(Repos.refStamp(of: repo) != before)
    }

    @Test func refStampFollowsAWorktreeToItsGitFolders() throws {
        let repo = makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo) }
        let tree = repo + "-tree"
        defer { try? FileManager.default.removeItem(atPath: tree) }
        Repos.git(["worktree", "add", "-q", "-b", "side", tree], in: repo)
        let dirs = try #require(Repos.gitDirs(of: tree + "/"))
        #expect(dirs.commonDir == repo + "/.git")
        #expect(dirs.gitDir.hasPrefix(repo + "/.git/worktrees/"))
        let before = try #require(Repos.refStamp(of: tree))
        Thread.sleep(forTimeInterval: 0.02)
        try "side\n".write(toFile: tree + "/a.txt", atomically: true, encoding: .utf8)
        Repos.git(["commit", "-qam", "Side"], in: tree)
        #expect(Repos.refStamp(of: tree) != before)
    }

    @Test func aRepositoryIsLookedAtAgainOnlyAfterSomethingChanged() async throws {
        let repo = makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo) }
        let watch = RepoWatch()
        watch.latency = 0.1
        #expect(watch.needsLook(repo))
        // FSEvents reports what happened before the stream started for a moment; let that pass: until
        // nothing has come for half a second (a fixed wait of 2.5 s did the same, more slowly).
        var quietSince = Date()
        let deadline = Date().addingTimeInterval(6)
        while Date().timeIntervalSince(quietSince) < 0.5, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if watch.needsLook(repo) { quietSince = Date() }
        }
        #expect(!watch.needsLook(repo))
        try "edited\n".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        var seen = false
        for _ in 0..<40 where !seen {
            try await Task.sleep(for: .milliseconds(100))
            seen = watch.needsLook(repo)
        }
        #expect(seen)
        // Without changes a look still comes once `maxQuiet` has passed.
        watch.maxQuiet = 0
        #expect(watch.needsLook(repo))
        watch.keep([])
    }

    @Test func snapshotsThatDifferOnlyInRevisionAndLastOutputLookTheSame() {
        let id = newID()
        var runtime = SessionRuntime(id: id)
        runtime.title = "zsh"
        let a = Snapshot(runtimes: [id: runtime], revision: 1)
        var b = a
        b.revision = 2
        b.runtimes[id]?.lastActivity = Date().addingTimeInterval(5)
        #expect(a.looksTheSame(as: b))
        b.runtimes[id]?.title = "vim"
        #expect(!a.looksTheSame(as: b))
        var c = a
        let other = newID()
        c.runtimes[other] = SessionRuntime(id: other)
        #expect(!a.looksTheSame(as: c))
    }
}

@Suite struct RoutineChangeTests {
    @Test func activityTokensAndCPUAreRoutineButStateAndSessionsAreNot() {
        let id = newID()
        var runtime = SessionRuntime(id: id)
        runtime.runState = .running
        runtime.agentState = .working
        let a = Snapshot(runtimes: [id: runtime], revision: 1)
        var b = a
        b.revision = 2
        b.runtimes[id]?.lastActivity = Date().addingTimeInterval(5)
        b.runtimes[id]?.cpu = 150
        b.runtimes[id]?.title = "claude"
        b.runtimes[id]?.usage = TokenUsage()
        #expect(a.onlyRoutineChange(to: b))
        for change in [{ (s: inout Snapshot) in s.runtimes[id]?.agentState = .waiting },
                       { $0.runtimes[id]?.awaitingInput = true },
                       { $0.runtimes[id]?.runState = .exited },
                       { $0.runtimes[id]?.unread = true },
                       { $0.runtimes[id]?.gitBranch = "main" },
                       { $0.runtimes[id]?.commandRunning = true },
                       { $0.runtimes[id]?.cols = 132 },
                       { $0.runtimes[id]?.foregroundProcess = "ssh" },
                       { $0.runtimes[id]?.agentGitDir = "/tmp/worktree" },
                       { $0.runtimes[id]?.brief = { var b = SessionBrief(); b.prompt = "go"; return b }() },
                       { $0.runtimes[id]?.agentMode = .plan },
                       { $0.runtimes[newID()] = SessionRuntime(id: newID()) }] {
            var c = b
            change(&c)
            #expect(!a.onlyRoutineChange(to: c))
        }
    }
}
