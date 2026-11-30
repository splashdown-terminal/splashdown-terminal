@testable import SplashdownCore
import Foundation
import Testing

@Suite struct GitActivityTests {
    let home = "/Users/me"
    func dir(_ command: String, cwd: String = "/Users/me/Projects/App") -> String? {
        GitActivity.directory(command: command, cwd: cwd, home: home)
    }

    @Test func commitsAndBranchChanges() {
        #expect(dir("git status") == nil)
        #expect(dir("git log --oneline -3 && git diff") == nil)
        #expect(dir("git commit -m 'x'") == "/Users/me/Projects/App")
        #expect(dir("git checkout -b feature") == "/Users/me/Projects/App")
        #expect(dir("git -c user.name=x commit -qm y") == "/Users/me/Projects/App")
    }

    @Test func followsCdAndDashC() {
        #expect(dir("cd ../app-wt && git add -A && git commit -m 'Fix'") == "/Users/me/Projects/app-wt")
        #expect(dir("cd \"/Users/me/Projects/My App\"; git merge --no-ff topic") == "/Users/me/Projects/My App")
        #expect(dir("git -C ~/Projects/other commit -m x") == "/Users/me/Projects/other")
        #expect(dir("cd $HOME/x && git switch main") == "/Users/me/x")
        // The last command that commits decides.
        #expect(dir("cd /a && git commit -m 1 && cd /b && git commit -m 2") == "/b")
        #expect(dir("cd /a && git commit -m 1 && cd /b && git status") == "/a")
    }

    @Test func worktreeAdd() {
        #expect(dir("git worktree add -b improvements/x ../app-x main") == "/Users/me/Projects/app-x")
        #expect(dir("git worktree add -q -b fix ../My\\ Tree main 2>&1 | tail -1") == "/Users/me/Projects/My Tree")
        #expect(dir("git worktree add --detach /tmp/base HEAD") == "/tmp/base")
        #expect(dir("git worktree list") == nil)
    }

    @Test func tokens() {
        #expect(GitActivity.tokens("a 'b c' \"d\\\"e\" f\\ g") == ["a", "b c", "d\"e", "f g"])
        #expect(GitActivity.tokens("a&&b||c;d|e\nf") == ["a", ";", "b", ";", "c", ";", "d", ";", "e", ";", "f"])
    }

    @Test func aheadAndBehind() throws {
        _ = realGit
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ab-\(UUID().uuidString.prefix(6))").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let remote = root + "/origin.git", a = root + "/a", b = root + "/b"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        Repos.git(["init", "--bare", "-b", "main", remote], in: root)
        for path in [a, b] {
            Repos.git(["clone", remote, path], in: root)
            for (k, v) in [("user.name", "T"), ("user.email", "t@example.com"), ("commit.gpgsign", "false")] { Repos.git(["config", k, v], in: path) }
            Repos.git(["checkout", "-B", "main"], in: path)
        }
        Repos.git(["commit", "--allow-empty", "-m", "1"], in: a)
        Repos.git(["push", "-u", "origin", "main"], in: a)
        #expect(GitActivity.aheadBehind(at: a) == (0, 0))
        Repos.git(["commit", "--allow-empty", "-m", "2"], in: a)
        Repos.git(["commit", "--allow-empty", "-m", "3"], in: a)
        #expect(GitActivity.aheadBehind(at: a) == (2, 0))
        Repos.git(["push"], in: a)
        Repos.git(["fetch"], in: b)
        Repos.git(["checkout", "-B", "main", "--track", "origin/main"], in: b)
        Repos.git(["reset", "--hard", "HEAD~2"], in: b)
        #expect(GitActivity.aheadBehind(at: b) == (0, 2))
        // A branch never pushed: what no remote has, nothing to pull.
        Repos.git(["checkout", "-b", "new"], in: a)
        Repos.git(["commit", "--allow-empty", "-m", "4"], in: a)
        #expect(GitActivity.aheadBehind(at: a) == (1, nil))
        #expect(GitActivity.aheadBehind(at: root) == (nil, nil))
    }

    @Test func renameIsReadFromTheTranscript() {
        var scanner = TranscriptScanner()
        scanner.ingest(Data("{\"type\":\"user\",\"message\":{\"content\":\"hi\"}}\n".utf8))
        #expect(scanner.customTitle == nil)
        scanner.ingest(Data("{\"type\":\"custom-title\",\"customTitle\":\"first\",\"sessionId\":\"s\"}\n".utf8))
        scanner.ingest(Data("{\"type\":\"custom-title\",\"customTitle\":\" bug hunt \",\"sessionId\":\"s\"}\n".utf8))
        #expect(scanner.customTitle == "bug hunt")
    }
}
