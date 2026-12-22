@testable import SplashdownCore
import Foundation
import Testing

/// A remote and clones of it, all local.
private struct Sandbox {
    let dir = tempDir("repo")
    var remote: String { dir.appendingPathComponent("origin.git").path }

    init() {
        Repos.git(["init", "--bare", "-b", "main", remote], in: dir.path)
    }

    func clone(_ name: String) -> String {
        let path = dir.appendingPathComponent(name).path
        // The settings go in with the clone: one git command, not four.
        Repos.git(["clone", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", remote, path], in: dir.path)
        Repos.git(["checkout", "-B", "main"], in: path)
        return path
    }

    func write(_ text: String, _ file: String, in repo: String) {
        try? text.write(toFile: repo + "/" + file, atomically: true, encoding: .utf8)
    }

    func read(_ file: String, in repo: String) -> String { (try? String(contentsOfFile: repo + "/" + file, encoding: .utf8)) ?? "" }
    func subject(_ repo: String, _ ref: String = "HEAD") -> String { Repos.git(["log", "-1", "--format=%s", ref], in: repo).out }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

@Suite struct RepoTests {
    @Test func readsGitsStatusReport() {
        var status = RepoStatus(root: "/code/app")
        status.read(porcelain: """
        # branch.oid 1234
        # branch.head feature/login
        # branch.upstream origin/feature/login
        # branch.ab +2 -3
        1 .M N... 100644 100644 100644 aaa bbb src/a.swift
        2 R. N... 100644 100644 100644 aaa bbb R100 new.swift\told.swift
        u UU N... 100644 100644 100644 100644 a b c both.swift
        ? notes.txt
        """)
        #expect(status.branch == "feature/login")
        #expect(status.upstream == "origin/feature/login")
        let counts = [status.ahead, status.behind, status.changed, status.conflicted]
        #expect(counts == [2, 3, 4, 1])
        #expect(status.hasConflicts && status.needsSync)
        #expect(status.summary == "1 file in conflict, 4 uncommitted, 2 to push, 3 to pull")
        #expect(status.name == "app")

        var detached = RepoStatus(root: "/x")
        detached.read(porcelain: "# branch.oid abc\n# branch.head (detached)\n")
        #expect(detached.branch == nil && !detached.needsSync && detached.summary == "up to date")
    }

    @Test func theButtonSaysWhatItWillDo() {
        var clean = RepoStatus(root: "/a"), dirty = RepoStatus(root: "/b"), broken = RepoStatus(root: "/c")
        dirty.changed = 2
        broken.conflicted = 1
        #expect(RepoButton(for: [clean]) == RepoButton(title: "Commit & push", enabled: false, resolves: false))
        #expect(RepoButton(for: [dirty]) == RepoButton(title: "Commit & push", enabled: true, resolves: false))
        #expect(RepoButton(for: [clean, dirty]) == RepoButton(title: "Commit and push all", enabled: true, resolves: false))
        #expect(RepoButton(for: [clean, clean]) == RepoButton(title: "Commit and push all", enabled: false, resolves: false))
        #expect(RepoButton(for: [dirty, broken]) == RepoButton(title: "Resolve & commit", enabled: true, resolves: true))
        clean.ahead = 1
        #expect(RepoButton(for: [clean]).enabled)
        clean.ahead = 0
        clean.upstreamConflicts = true
        #expect(RepoButton(for: [clean]).title == "Resolve & commit")
        #expect(Repos.plainMessage(files: []) == "Update")
        #expect(Repos.plainMessage(files: ["src/a.swift"]) == "Update a.swift")
        #expect(Repos.plainMessage(files: ["a", "b"]) == "Update a and b")
        #expect(Repos.plainMessage(files: ["a", "b", "c"]) == "Update a, b and 1 more file")
        #expect(Repos.plainMessage(files: ["a", "b", "c", "d"]) == "Update a, b and 2 more files")
    }

    @Test func findsTheRepositoriesBehindFolders() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let one = box.clone("one"), two = box.clone("two")
        try FileManager.default.createDirectory(atPath: one + "/src/deep", withIntermediateDirectories: true)
        #expect(Repos.root(of: one + "/src/deep") == one)
        #expect(Repos.root(of: "/usr/share") == nil)
        // The repository with the most sessions comes first; folders outside any repository are left out.
        #expect(Repos.roots(of: [two, "/usr/share", one + "/src", one, one + "/src/deep"]) == [one, two])
        #expect(Repos.roots(of: [two, one], limit: 1) == [two])
        #expect(Repos.status(of: "/usr/share") == nil)
    }

    @Test func commitsAndPushesEverything() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("work")
        // A new repository that has never been pushed.
        box.write("one\n", "a.txt", in: repo)
        var status = try #require(Repos.status(of: repo))
        #expect(status.branch == "main" && !status.tracked && status.hasRemote)
        #expect(status.changed == 1 && status.needsSync && !status.hasConflicts)
        var said: [String] = []
        var line = try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Add the first file" }, progress: { said.append($0) })
        #expect(line == "work: committed 1 file, pushed")
        #expect(said == ["Committing work…", "Pushing work…"], "\(said)")
        #expect(box.subject(repo, "origin/main") == "Add the first file")
        status = try #require(Repos.status(of: repo))
        #expect(status.upstream == "origin/main" && status.tracked && !status.needsSync && status.summary == "up to date")
        #expect(try Repos.commitAndPush(root: repo, resolver: nil) == "work: nothing to push")

        // Edited, deleted and new files all go; without a message writer the message names the files.
        box.write("two\n", "a.txt", in: repo)
        box.write("new\n", "b.txt", in: repo)
        line = try Repos.commitAndPush(root: repo, resolver: nil)
        #expect(line == "work: committed 2 files, pushed")
        #expect(box.subject(repo, "origin/main") == "Update a.txt and b.txt")

        // Committed but not pushed.
        box.write("three\n", "a.txt", in: repo)
        Repos.git(["commit", "-am", "Local only"], in: repo)
        status = try #require(Repos.status(of: repo))
        #expect(status.ahead == 1 && status.changed == 0 && status.unpushed && status.summary == "1 to push")
        #expect(try Repos.commitAndPush(root: repo, resolver: nil) == "work: pushed")

        // The remote moved on without touching the same lines: its commits are merged in first.
        let other = box.clone("other")
        box.write("theirs\n", "c.txt", in: other)
        #expect(try Repos.commitAndPush(root: other, resolver: nil, message: { _ in "Theirs" }) == "other: committed 1 file, pushed")
        box.write("mine\n", "d.txt", in: repo)
        line = try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Mine" })
        #expect(line == "work: committed 1 file, merged the remote's changes, pushed")
        #expect(box.read("c.txt", in: repo) == "theirs\n")
        #expect(Repos.git(["rev-parse", "HEAD"], in: repo).out == Repos.git(["rev-parse", "origin/main"], in: repo).out)
    }

    @Test func whatClaudeResolvesIsCommittedAndPushedOnlyOnTheNextPress() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("work")
        box.write("start\n", "a.txt", in: repo)
        _ = try Repos.commitAndPush(root: repo, resolver: nil)
        let other = box.clone("other")
        box.write("theirs\n", "a.txt", in: other)
        _ = try Repos.commitAndPush(root: other, resolver: nil, message: { _ in "Theirs" })

        // The same line was changed here. Nothing says so until the remote is asked.
        box.write("mine\n", "a.txt", in: repo)
        #expect(Repos.status(of: repo)?.hasConflicts == false)
        // Without Claude the push stops, and the repository is left as it was with the change committed.
        #expect(throws: Repos.Failure("work has conflicts")) { try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Mine" }) }
        var status = try #require(Repos.status(of: repo))
        #expect(status.operation == nil && status.conflicted == 0 && status.changed == 0)
        #expect(status.ahead == 1 && status.behind == 1)
        #expect(status.upstreamConflicts && status.hasConflicts && status.summary == "conflicts with the remote, 1 to push, 1 to pull")
        #expect(RepoButton(for: [status]).title == "Resolve & commit")
        #expect(box.read("a.txt", in: repo) == "mine\n")

        // A resolver that leaves the markers in has not resolved anything.
        #expect(throws: Repos.Failure("conflicts remain in work")) {
            try Repos.commitAndPush(root: repo, resolver: { _ in })
        }
        status = try #require(Repos.status(of: repo))
        #expect(status.operation == "merge" && status.conflicted == 1 && status.hasConflicts)
        #expect(Repos.resolvePrompt(status, files: ["a.txt"]).contains("merge under way"))

        // Claude resolves (here: a stand-in), then the merge is concluded here, and nothing is pushed.
        var asked: [RepoStatus] = [], said: [String] = []
        let line = try Repos.commitAndPush(root: repo, resolver: { conflict in
            asked.append(conflict)
            box.write("mine and theirs\n", "a.txt", in: repo)
        }, progress: { said.append($0) })
        #expect(asked.count == 1 && asked[0].conflicted == 1 && asked[0].root == repo)
        #expect(said.first == "Claude is resolving conflicts in work…")
        #expect(line == "work: conflicts resolved, merged; nothing is pushed yet: look through how the conflicts were resolved, then press again to push")
        status = try #require(Repos.status(of: repo))
        #expect(status.ahead == 2 && status.behind == 0 && status.changed == 0 && status.operation == nil)
        #expect(box.subject(repo, "origin/main") == "Theirs")
        #expect(Repos.git(["ls-remote", box.remote, "refs/heads/main"], in: repo).out.hasPrefix(Repos.git(["rev-parse", "origin/main"], in: repo).out))
        // The next press pushes it, without Claude.
        #expect(try Repos.commitAndPush(root: repo, resolver: { _ in Issue.record("asked again") }) == "work: pushed")
        #expect(Repos.status(of: repo)?.needsSync == false)
        Repos.git(["pull"], in: other)
        #expect(box.read("a.txt", in: other) == "mine and theirs\n")
    }

    /// A repository whose branch and remote changed the same things: a line of a.txt, and gone.txt (edited there, deleted here).
    private func conflicting(_ box: Sandbox) throws -> String {
        let repo = box.clone("work")
        box.write("start\n", "a.txt", in: repo)
        box.write("start\n", "gone.txt", in: repo)
        _ = try Repos.commitAndPush(root: repo, resolver: nil)
        let other = box.clone("other")
        box.write("theirs\n", "a.txt", in: other)
        box.write("theirs\n", "gone.txt", in: other)
        _ = try Repos.commitAndPush(root: other, resolver: nil, message: { _ in "Theirs" })
        box.write("mine\n", "a.txt", in: repo)
        try FileManager.default.removeItem(atPath: repo + "/gone.txt")
        Repos.git(["commit", "-qam", "Mine"], in: repo)
        return repo
    }

    @Test func aPushThatMeetsConflictsStopsAfterResolvingThem() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box)
        // The conflict only shows once the push has fetched.
        let line = try Repos.commitAndPush(root: repo, resolver: { conflict in
            #expect(Repos.conflictedFiles(conflict.root).sorted() == ["a.txt", "gone.txt"])
            box.write("both\n", "a.txt", in: repo)
            Repos.git(["rm", "--quiet", "--force", "gone.txt"], in: repo)
        })
        #expect(line.hasPrefix("work: conflicts resolved, merged; nothing is pushed yet"), "\(line)")
        #expect(box.subject(repo, "origin/main") == "Theirs")
    }

    @Test func aFailedCommitAfterAResolutionSaysToLookBeforeTheNextPress() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box)
        let hook = repo + "/.git/hooks/commit-msg"
        try "#!/bin/sh\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8)
        chmod(hook, 0o755)
        do {
            _ = try Repos.commitAndPush(root: repo, resolver: { _ in
                box.write("both\n", "a.txt", in: repo)
                Repos.git(["rm", "--quiet", "--force", "gone.txt"], in: repo)
            })
            Issue.record("the commit went through")
        } catch let failure as Repos.Failure {
            #expect(failure.message.hasSuffix("Claude resolved the conflicts: look through that before you press again"), "\(failure.message)")
        }
    }

    @Test func aRebaseIsContinuedHereButNeverItsCommands() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box)
        let resolver: (RepoStatus) throws -> Void = { _ in
            box.write("both\n", "a.txt", in: repo)
            Repos.git(["rm", "--quiet", "--force", "gone.txt"], in: repo)
        }
        Repos.git(["fetch"], in: repo)
        Repos.git(["rebase", "--exec", "touch \(box.dir.path)/ran", "origin/main"], in: repo)
        #expect(Repos.status(of: repo)?.operation == "rebase")
        #expect(throws: Repos.Failure.self) { try Repos.commitAndPush(root: repo, resolver: resolver) }
        #expect(!FileManager.default.fileExists(atPath: box.dir.path + "/ran"))
        Repos.git(["rebase", "--abort"], in: repo)

        Repos.git(["rebase", "origin/main"], in: repo)
        let line = try Repos.commitAndPush(root: repo, resolver: resolver)
        #expect(line.hasPrefix("work: conflicts resolved; nothing is pushed yet"), "\(line)")
        let status = try #require(Repos.status(of: repo))
        #expect(status.operation == nil && status.branch == "main" && status.ahead == 1 && status.behind == 0)
        #expect(box.subject(repo) == "Mine" && box.subject(repo, "origin/main") == "Theirs")
    }

    @Test func claudeIsAskedAboutConflictsWithoutAShellAndSaysWhatIsToGo() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box)
        Repos.git(["fetch"], in: repo)
        Repos.git(["merge", "origin/main"], in: repo)
        let status = try #require(Repos.status(of: repo))
        #expect(status.conflicted == 2)
        let unmarked = Repos.conflictedFiles(repo).filter { !Repos.hasMarkers(repo + "/" + $0) }
        #expect(unmarked == ["gone.txt"])
        let prompt = Repos.resolvePrompt(status, files: ["a.txt", "gone.txt"], unmarked: unmarked)
        #expect(prompt.contains("- a.txt") && prompt.contains("DELETE path"))
        #expect(!Repos.resolvePrompt(status, files: ["a.txt"]).contains("DELETE"))
    }

    /// A stand-in for Claude Code: `help` is what it says it can do, `body` what it does when asked.
    fileprivate static func claude(_ box: Sandbox, help: String = "--restricted", _ body: String) throws -> [String: String] {
        let program = box.dir.path + "/claude"
        try "#!/bin/sh\nif [ \"$1\" = --help ]; then echo '\(help)'; exit 0; fi\n\(body)\n".write(toFile: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program)
        return ["SPLASHDOWN_CLAUDE": program, "HOME": box.dir.path, "PATH": "/usr/bin:/bin"]
    }

    /// Reading a pipe nobody writes to never ends, and the repository would stay busy.
    @Test(.timeLimit(.minutes(1))) func aPipeAmongTheConflictsHoldsNothingUp() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box)
        Repos.git(["fetch"], in: repo)
        Repos.git(["merge", "origin/main"], in: repo)
        let status = try #require(Repos.status(of: repo))
        try? FileManager.default.removeItem(atPath: repo + "/gone.txt")
        try #require(mkfifo(repo + "/gone.txt", 0o600) == 0)
        let environment = try Self.claude(box, "cat >/dev/null; echo done")
        #expect(throws: Repos.Failure.self) { try ClaudeCLI.resolveConflicts(status, environment: environment) }
    }

    @Test func aClaudeThatCannotBeConfinedIsNotAskedToResolve() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = try conflicting(box), mark = box.dir.path + "/asked"
        Repos.git(["fetch"], in: repo)
        Repos.git(["merge", "origin/main"], in: repo)
        let status = try #require(Repos.status(of: repo)), before = box.read("a.txt", in: repo)
        do {
            try ClaudeCLI.resolveConflicts(status, environment: Self.claude(box, help: "--model", "touch '\(mark)'"))
            Issue.record("it was asked")
        } catch let failure as Repos.Failure {
            #expect(failure.message.contains("update it (claude update)"), "\(failure.message)")
        }
        #expect(!FileManager.default.fileExists(atPath: mark) && box.read("a.txt", in: repo) == before)
        // One that can is asked, and confined.
        try ClaudeCLI.resolveConflicts(status, environment: Self.claude(box, "echo \"$@\" > '\(mark)'; cat >/dev/null; echo 'KEEP gone.txt'"))
        #expect(try String(contentsOfFile: mark, encoding: .utf8).contains("--restricted"))
    }

    @Test func eachGitButtonDoesItsOwnPart() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let mine = box.clone("mine"), theirs = box.clone("theirs")
        box.write("one\n", "a.txt", in: mine)
        _ = try Repos.commitAndPush(root: mine, resolver: nil, message: { _ in "Start" })
        Repos.git(["pull", "origin", "main"], in: theirs)
        Repos.git(["branch", "--set-upstream-to=origin/main"], in: theirs)

        var status = try #require(Repos.status(of: mine))
        #expect(status.mainBranch == "main" && !status.canMergeToMain && status.changesLine == "Everything committed")
        #expect(RepoTask.pull.enabled(for: status) && !RepoTask.commit.enabled(for: status) && !RepoTask.commitAndPush.enabled(for: status))

        // Commit commits, and pushes nothing.
        box.write("two\n", "b.txt", in: mine)
        box.write("three\n", "c.txt", in: mine)
        status = try #require(Repos.status(of: mine))
        #expect(status.changesLine == "2 files not committed" && RepoTask.commit.enabled(for: status))
        #expect(try Repos.commitAndPush(root: mine, resolver: nil, message: { _ in "Two files" }, push: false) == "mine: committed 2 files")
        status = try #require(Repos.status(of: mine))
        #expect(status.ahead == 1 && status.changed == 0 && status.changesLine == "Committed, not pushed")
        #expect(try Repos.commitAndPush(root: mine, resolver: nil, push: false) == "mine: nothing to commit")
        _ = try Repos.commitAndPush(root: mine, resolver: nil)

        // Pull brings it in elsewhere; a second pull has nothing to do.
        #expect(try Repos.pull(root: theirs) == "theirs: pulled 1 commit")
        #expect(box.read("b.txt", in: theirs) == "two\n")
        #expect(try Repos.pull(root: theirs) == "theirs: already up to date")

        // A pull that conflicts leaves the merge for Commit & push (with Claude) and says so.
        box.write("mine\n", "a.txt", in: mine)
        _ = try Repos.commitAndPush(root: mine, resolver: nil, message: { _ in "Mine" })
        box.write("theirs\n", "a.txt", in: theirs)
        Repos.git(["commit", "-am", "Theirs"], in: theirs)
        #expect(throws: Repos.Failure.self) { try Repos.pull(root: theirs) }
        status = try #require(Repos.status(of: theirs))
        #expect(status.conflicted == 1 && status.changesLine == "1 file in conflict" && !RepoTask.pull.enabled(for: status))
        #expect(RepoTask.commitAndPush.enabled(for: status))
        Repos.git(["merge", "--abort"], in: theirs)

        // A branch that was never pushed has nothing to pull.
        Repos.git(["checkout", "-b", "local-only"], in: mine)
        #expect(throws: Repos.Failure.self) { try Repos.pull(root: mine) }
    }

    @Test func mergesABranchIntoMainWhetherOrNotMainIsCheckedOut() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("repo")
        box.write("base\n", "a.txt", in: repo)
        _ = try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Base" })

        // Main is not checked out anywhere: the branch goes in (fast-forward), uncommitted work first.
        Repos.git(["checkout", "-b", "feature"], in: repo)
        box.write("feature\n", "f.txt", in: repo)
        var status = try #require(Repos.status(of: repo))
        #expect(status.canMergeToMain && status.mainBranch == "main" && RepoTask.mergeToMain.enabled(for: status))
        #expect(try Repos.mergeToMain(root: repo, message: { _ in "Feature" }) == "repo: committed, merged feature into main, pushed")
        #expect(box.subject(repo, "main") == "Feature")
        #expect(box.subject(repo, "origin/main") == "Feature")
        #expect(Repos.git(["ls-remote", box.remote, "refs/heads/main"], in: repo).out.hasPrefix(Repos.git(["rev-parse", "feature"], in: repo).out))
        #expect(try Repos.mergeToMain(root: repo) == "repo: feature is already in main")

        // Main moved on meanwhile (pushed from elsewhere): a real merge commit, made without checking main out.
        let other = box.clone("other")
        box.write("other\n", "o.txt", in: other)
        _ = try Repos.commitAndPush(root: other, resolver: nil, message: { _ in "Other" })
        box.write("more\n", "g.txt", in: repo)
        Repos.git(["commit", "-qam", "x"], in: repo)
        Repos.git(["add", "g.txt"], in: repo)
        Repos.git(["commit", "-qm", "More"], in: repo)
        #expect(try Repos.mergeToMain(root: repo) == "repo: merged feature into main, pushed")
        #expect(box.subject(repo, "main") == "Merge branch 'feature'")
        #expect(Repos.git(["rev-parse", "--abbrev-ref", "HEAD"], in: repo).out == "feature") // still on the branch
        Repos.git(["pull", "origin", "main"], in: other)
        #expect(box.read("g.txt", in: other) == "more\n" && box.read("o.txt", in: other) == "other\n")
        // Main checked out in another worktree: mergesABranchIntoMainCheckedOutInAnotherWorktree, a test of
        // its own so the two halves' few hundred git commands run side by side.
    }

    @Test func mergesABranchIntoMainCheckedOutInAnotherWorktree() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let other = box.clone("other")
        box.write("base\n", "a.txt", in: other)
        box.write("other\n", "o.txt", in: other)
        _ = try Repos.commitAndPush(root: other, resolver: nil, message: { _ in "Base" })

        // Main checked out in another worktree: the merge happens there, and its files follow.
        let tree = box.dir.appendingPathComponent("wt").path
        Repos.git(["worktree", "add", "-b", "second", tree, "main"], in: other)
        box.write("second\n", "s.txt", in: tree)
        #expect(try Repos.mergeToMain(root: tree, message: { _ in "Second" }) == "wt: committed, merged second into main, pushed")
        #expect(box.read("s.txt", in: other) == "second\n")
        #expect(Repos.status(of: other)?.changed == 0)

        // Uncommitted work in that main checkout stops it, with nothing changed.
        box.write("dirty\n", "o.txt", in: other)
        box.write("again\n", "s.txt", in: tree)
        Repos.git(["commit", "-qam", "Again"], in: tree)
        let before = Repos.git(["rev-parse", "main"], in: tree).out
        #expect(throws: Repos.Failure.self) { try Repos.mergeToMain(root: tree) }
        #expect(Repos.git(["rev-parse", "main"], in: tree).out == before)
        Repos.git(["checkout", "o.txt"], in: other)

        // A branch that conflicts with main is refused, and main is left as it was.
        box.write("theirs\n", "a.txt", in: other)
        Repos.git(["commit", "-qam", "Main side"], in: other)
        box.write("ours\n", "a.txt", in: tree)
        Repos.git(["commit", "-qam", "Branch side"], in: tree)
        let mainBefore = Repos.git(["rev-parse", "main"], in: tree).out
        do {
            _ = try Repos.mergeToMain(root: tree)
            Issue.record("a conflicting merge went through")
        } catch let failure as Repos.Failure {
            #expect(failure.message.contains("conflicts with main"))
        }
        #expect(Repos.git(["rev-parse", "main"], in: tree).out == mainBefore)
        #expect(Repos.status(of: other)?.operation == nil && Repos.status(of: other)?.changed == 0)

        // On main itself there is nothing to merge.
        #expect(throws: Repos.Failure.self) { try Repos.mergeToMain(root: other) }
        #expect(Repos.status(of: other)?.canMergeToMain == false)
    }

    @Test func runsClaudeWithoutATerminal() throws {
        let dir = tempDir("claude")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("claude").path
        try "#!/bin/sh\necho \"args:$*\"\necho \"session:${SPLASHDOWN_SESSION_ID:-none}\"\necho \"in:$(cat)\"\necho \"pwd:$PWD\"\n[ \"$2\" = fail ] && exit 3\nexit 0\n"
            .write(toFile: fake, atomically: true, encoding: .utf8)
        chmod(fake, 0o755)
        let env = ["SPLASHDOWN_CLAUDE": fake, "SPLASHDOWN_SESSION_ID": "s1", "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        #expect(ClaudeCLI.path(environment: env) == fake)
        #expect(ClaudeCLI.path(environment: ["SPLASHDOWN_CLAUDE": dir.path + "/missing"]) == nil)
        let answer = try #require(ClaudeCLI.ask("hello", input: "the diff", in: "/usr/share", arguments: ["--model", "haiku"], timeout: 10, environment: env))
        #expect(answer == "args:-p hello --model haiku\nsession:none\nin:the diff\npwd:/usr/share")
        #expect(ClaudeCLI.ask("fail", in: "/usr/share", timeout: 10, environment: env) == nil)
        // One that never answers is given up on.
        try "#!/bin/sh\nexec sleep 30\n".write(toFile: fake, atomically: true, encoding: .utf8)
        let started = Date()
        #expect(ClaudeCLI.ask("hello", in: "/usr/share", timeout: 0.5, environment: env) == nil)
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test func givesUpOnClaudeEvenWhenItIgnoresBeingAskedToStop() throws {
        let dir = tempDir("claude")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appendingPathComponent("claude").path
        // Ignores SIGTERM, and leaves a program behind that keeps standard output open.
        try "#!/bin/sh\ntrap '' TERM\necho partial\nsleep 30 &\nwait\n".write(toFile: fake, atomically: true, encoding: .utf8)
        chmod(fake, 0o755)
        let env = ["SPLASHDOWN_CLAUDE": fake, "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let started = Date()
        let result = ClaudeCLI.run("hello", in: "/usr/share", timeout: 0.5, grace: 0.3, environment: env)
        #expect(result == .failure(.timedOut))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(ClaudeCLI.run("hello", in: "/", timeout: 1, environment: ["SPLASHDOWN_CLAUDE": dir.path + "/missing"]) == .failure(.notFound))
        try "#!/bin/sh\nexit 4\n".write(toFile: fake, atomically: true, encoding: .utf8)
        #expect(ClaudeCLI.run("hello", in: "/usr/share", timeout: 10, environment: env) == .failure(.failed(status: 4)))
    }

    @Test func claudeGetsNoShellAndNothingFromTheRepositorysSettings() throws {
        let args = ClaudeCLI.resolverArguments(root: "/work", home: "/Users/me")
        func values(_ flag: String) -> [String] {
            guard let at = args.firstIndex(of: flag) else { return [] }
            return args[(at + 1)...].prefix { !$0.hasPrefix("--") }.map { $0 }
        }
        #expect(values("--permission-mode") == ["dontAsk"]) // what is not allowed is refused, not asked
        #expect(values("--tools") == ["Read,Edit,Write,Glob,Grep"])
        #expect(values("--allowedTools") == ["Edit(./**)"])
        #expect(values("--disallowedTools").contains("Bash") && values("--disallowedTools").contains("Edit(./.git/**)"))
        #expect(values("--setting-sources") == ["user"]) // not the project's, with its hooks
        #expect(args.contains("--strict-mcp-config"))

        // The commit message is written with no tools at all.
        let message = ClaudeCLI.messageArguments
        let tools = try #require(message.firstIndex(of: "--tools"))
        #expect(message[tools + 1] == "" && message.contains("--strict-mcp-config") && message.contains("--setting-sources"))
    }

    @Test func aRepositoryInAFolderOfSettingsCanBeResolvedToo() throws {
        func rules(_ root: String) -> [String] { ClaudeCLI.resolverArguments(root: root, home: "/Users/me").filter { $0.hasPrefix("Read(~") } }
        #expect(rules("/work").count == 4)
        #expect(!rules("/Users/me/.config/nvim").contains("Read(~/.config/**)") && rules("/Users/me/.config/nvim").count == 3)
        #expect(rules("/Users/me/.configs").count == 4)
    }

    @Test func onlyTheWayToSignInIsTakenFromTheUsersSettings() throws {
        let dir = tempDir("signin")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = ["CLAUDE_CONFIG_DIR": dir.path]
        #expect(ClaudeCLI.signInSettings(env) == nil)
        try #"{"apiKeyHelper":"/k","env":{"A":"b"},"hooks":{"Stop":[]},"permissions":{"allow":["Bash"]}}"#
            .write(toFile: dir.path + "/settings.json", atomically: true, encoding: .utf8)
        let file = try #require(ClaudeCLI.signInSettings(env))
        defer { try? FileManager.default.removeItem(at: file) }
        let kept = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(Set(kept.keys) == ["apiKeyHelper", "env"])
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aPickedCommitKeepsItsMessage() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("work")
        box.write("start\n", "a.txt", in: repo)
        _ = try Repos.commitAndPush(root: repo, resolver: nil)
        Repos.git(["checkout", "-qb", "side"], in: repo)
        box.write("side\n", "a.txt", in: repo)
        Repos.git(["commit", "-qam", "Original subject", "-m", "Trailer: keep"], in: repo)
        Repos.git(["checkout", "-q", "main"], in: repo)
        box.write("main\n", "a.txt", in: repo)
        Repos.git(["commit", "-qam", "Main"], in: repo)
        Repos.git(["cherry-pick", "side"], in: repo)
        _ = try Repos.commitAndPush(root: repo, resolver: { _ in box.write("both\n", "a.txt", in: repo) }, message: { _ in "Generated" }, push: false)
        let message = Repos.git(["log", "-1", "--format=%B"], in: repo).out
        #expect(message.hasPrefix("Original subject") && message.contains("Trailer: keep"), "\(message)")
        #expect(!Repos.picking(repo))
    }

    /// Hooks see what they see in a terminal, and a change to one is noticed.
    @Test func aHookMayUseABareRepository() throws {
        let box = try Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("work"), hook = repo + "/.git/hooks/pre-commit"
        let before = Repos.programFiles(repo)
        try FileManager.default.createDirectory(atPath: repo + "/.git/hooks", withIntermediateDirectories: true)
        try "#!/bin/sh\nunset GIT_DIR GIT_INDEX_FILE\ncd '\(box.remote)' && git rev-parse --git-dir\n".write(toFile: hook, atomically: true, encoding: .utf8)
        chmod(hook, 0o755)
        #expect(Repos.programFiles(repo) != before)
        box.write("x\n", "a.txt", in: repo)
        #expect(try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "One" }, push: false) == "work: committed 1 file")
        // Hooks kept among the files (husky) are watched as well.
        try FileManager.default.createDirectory(atPath: repo + "/.husky", withIntermediateDirectories: true)
        Repos.git(["config", "core.hooksPath", ".husky"], in: repo)
        let quiet = Repos.programFiles(repo)
        box.write("#!/bin/sh\n", ".husky/pre-commit", in: repo)
        #expect(Repos.programFiles(repo) != quiet)
    }

    @Test func recognisesFilesThatHoldSecrets() {
        for name in [".env", "app/.env", ".env.local", ".env.production", "server.pem", "tls.key", "cert.P12", "me.pfx", "id_rsa", "id_rsa.pub",
                     "keys/id_ed25519", "aws-credentials.json", "credentials", "release.keystore", ".npmrc", "sub/.netrc"] {
            #expect(Repos.looksSensitive(name), "\(name)")
        }
        for name in ["a.txt", ".env.example", ".env.sample", "environment.swift", "keyboard.swift", "monkey.txt", "README.md", ".envrc", "Key.swift"] {
            #expect(!Repos.looksSensitive(name), "\(name)")
        }
    }

    @Test func leavesNewSecretFilesOutOfTheCommit() throws {
        let box = Sandbox()
        defer { box.cleanup() }
        let repo = box.clone("work")
        box.write("one\n", "a.txt", in: repo)
        box.write("TOKEN=hunter2\n", ".env", in: repo)
        box.write("-----BEGIN PRIVATE KEY-----\n", "server.pem", in: repo)
        box.write("EXAMPLE=1\n", ".env.example", in: repo)
        let line = try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "First" })
        #expect(line == "work: committed 2 files, pushed; left out .env, server.pem, which look like secrets (commit by hand if meant)", "\(line)")
        let pushed = Repos.git(["ls-tree", "-r", "--name-only", "origin/main"], in: repo).out.split(separator: "\n").map(String.init)
        #expect(pushed.sorted() == [".env.example", "a.txt"])
        // A tracked file is committed as usual, even with a name like that.
        Repos.git(["add", "-f", ".env"], in: repo)
        Repos.git(["commit", "-m", "Track it on purpose"], in: repo)
        box.write("TOKEN=changed\n", ".env", in: repo)
        let again = try Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Change" })
        #expect(again == "work: committed 1 file, pushed; left out server.pem, which looks like a secret (commit by hand if meant)", "\(again)")
    }
}

@Suite struct ModeAndPromptTests {
    @Test func modeComesFromHooksAndFromTheScreen() {
        #expect(AgentMode(reported: "default") == .manual)
        #expect(AgentMode(reported: "manual") == .manual)
        #expect(AgentMode(reported: "bypassPermissions") == .bypass)
        #expect(AgentMode(reported: "acceptEdits") == .acceptEdits)
        #expect(AgentMode(reported: "dontAsk") == .dontAsk)
        #expect(AgentMode(reported: "something new") == nil)
        #expect(AgentMode.onScreen(["> ", "  ⏸ plan mode on (shift+tab to cycle)"]) == .plan)
        #expect(AgentMode.onScreen(["  ⏵⏵ accept edits on (shift+tab to cycle)"]) == .acceptEdits)
        #expect(AgentMode.onScreen(["  ⏵⏵ auto mode on (shift+tab to cycle)"]) == .auto)
        #expect(AgentMode.onScreen(["  ⏵⏵ bypass permissions on"]) == .bypass)
        #expect(AgentMode.onScreen(["  ? for shortcuts"]) == .manual)
        #expect(AgentMode.onScreen(["compiling…", ""]) == nil)
        for mode in AgentMode.allCases { #expect(!mode.label.isEmpty && !mode.explanation.isEmpty) }

        var tracker = AgentTracker(declaredAgent: .claude)
        #expect(tracker.mode == nil)
        tracker.hook(HookEvent(json: ["hook_event_name": "UserPromptSubmit", "permission_mode": "plan", "prompt": "x"])!)
        #expect(tracker.mode == .plan)
        // Shift+Tab changes the mode with no hook; the line under the prompt shows it.
        tracker.screen(["╭────╮", "│ >  │", "╰────╯", "  ⏵⏵ auto mode on (shift+tab to cycle)"])
        #expect(tracker.mode == .auto)
        tracker.screen(["some output without the footer"])
        #expect(tracker.mode == .auto)
        tracker.hook(HookEvent(json: ["hook_event_name": "PreToolUse", "tool_name": "Read"])!)
        #expect(tracker.mode == .auto)
        tracker.hook(HookEvent(json: ["hook_event_name": "SessionEnd"])!)
        #expect(tracker.mode == nil)
        // Other agents' screens are not read for Claude's footer.
        var codex = AgentTracker(declaredAgent: .codex)
        codex.screen(["plan mode on"])
        #expect(codex.mode == nil)
    }

    @Test func tellsAQuestionFromOrdinaryOutput() {
        for line in ["Overwrite config.yml? [y/N] ", "Proceed (y/n)?", "Password:", "[sudo] password for alex: ",
                     "Enter passphrase for key '/Users/me/.ssh/id_ed25519': ", "Are you sure you want to continue connecting (yes/no/[fingerprint])? ",
                     "Do you want to continue? [Y/n] ", "? Project name: (my-app) ", "Press any key to continue", "Username for 'https://github.com': ",
                     "Is this OK? (yes) ", "Enter a value: ", "Ok to proceed? (y) "] {
            #expect(InputPrompt.isQuestion(line), "\(line)")
        }
        for line in ["", "$", "Compiling SplashdownCore", "ready - started server on 0.0.0.0:3000, url: http://localhost:3000",
                     "alex@mac ~ %", "error: something failed:", "Building for debugging...", "  12 passing (4s)",
                     "GET /health?full=1 200 4ms", String(repeating: "what? ", count: 80)] {
            #expect(!InputPrompt.isQuestion(line), "\(line)")
        }
    }

    @Test func saysHowLongInFewCharacters() {
        #expect(Elapsed.text(0, precise: true) == "0s")
        #expect(Elapsed.text(59, precise: true) == "59s")
        #expect(Elapsed.text(59, precise: false) == "now")
        #expect(Elapsed.text(61, precise: true) == "1m 01s")
        #expect(Elapsed.text(754, precise: false) == "12m")
        #expect(Elapsed.text(3 * 3600 + 5 * 60 + 9, precise: true) == "3h 05m")
        #expect(Elapsed.text(2 * 86_400 + 5, precise: false) == "2d")
        #expect(Elapsed.text(-5, precise: true) == "0s")

        let now = Date()
        var rt = SessionRuntime(id: "s")
        rt.runState = .running
        #expect(Elapsed.label(for: nil) == nil)
        #expect(Elapsed.label(for: rt, now: now) == nil)
        rt.since = now.addingTimeInterval(-75)
        #expect(Elapsed.label(for: rt, now: now) == nil) // a shell at its prompt
        rt.commandRunning = true
        #expect(Elapsed.label(for: rt, now: now) == "running 1m 15s")
        rt.agentState = .working
        #expect(Elapsed.label(for: rt, now: now) == "thinking 1m 15s")
        rt.agentState = .idle
        #expect(Elapsed.label(for: rt, now: now) == "idle 1m")
        rt.agentState = .done
        #expect(Elapsed.label(for: rt, now: now) == "idle 1m")
        rt.agentState = .waiting
        #expect(Elapsed.label(for: rt, now: now) == "waiting 1m")
        rt.runState = .exited
        #expect(Elapsed.label(for: rt, now: now) == nil)
    }

    @Test func olderServicesSnapshotsStillDecode() throws {
        // A runtime as a 1.0 service sends it: without the fields added since.
        var rt = SessionRuntime(id: "s")
        rt.agentMode = .plan
        rt.awaitingInput = true
        rt.since = Date()
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(rt)) as? [String: Any])
        for key in ["agentMode", "awaitingInput", "since"] { #expect(object.removeValue(forKey: key) != nil) }
        let old = try JSONDecoder().decode(SessionRuntime.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.agentMode == nil && old.awaitingInput == nil && old.since == nil)
        // And the width settings round-trip through the config file.
        var settings = Settings()
        settings.sidebarWidth = 312
        settings.panelWidth = 455
        let parsed = ConfigFile.parse(ConfigFile.serialize(settings))
        #expect(parsed.settings.sidebarWidth == 312 && parsed.settings.panelWidth == 455 && parsed.diagnostics.isEmpty)
        #expect(ConfigFile.parse("sidebar-width = 3\npanel-width = wide\n").diagnostics.count == 2)
    }
}
