@testable import SplashdownCore
import Foundation
import Testing

/// Splashdown looks at repositories by itself. No program the repository's own settings name may start
/// because of that, and none on the press of a button before the user has allowed it.
@Suite struct GitGuardTests {
    /// A repository with a remote, and a program that leaves a mark when it runs.
    private struct Place {
        let dir = tempDir("guard")
        var remote: String { dir.path + "/origin.git" }
        var repo: String { dir.path + "/work" }
        var trap: String { dir.path + "/trap" }
        var mark: String { dir.path + "/ran" }
        var ran: Bool { FileManager.default.fileExists(atPath: mark) }

        init() throws {
            try program(trap, "echo \"$0 $*\" >> '\(mark)'\nexit 1")
            Repos.git(["init", "--bare", "-b", "main", remote], in: dir.path)
            Repos.git(["clone", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", remote, repo], in: dir.path)
            Repos.git(["checkout", "-B", "main"], in: repo)
            write("one\n", "a.txt")
            Repos.git(["add", "a.txt"], in: repo)
            Repos.git(["commit", "-qm", "One"], in: repo)
            Repos.git(["push", "-qu", "origin", "main"], in: repo)
        }

        func program(_ path: String, _ body: String) throws {
            try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
            chmod(path, 0o755)
        }

        func write(_ text: String, _ file: String, in root: String? = nil) {
            try? text.write(toFile: (root ?? repo) + "/" + file, atomically: true, encoding: .utf8)
        }

        /// Everything the app does with a repository without being asked.
        func look(at root: String? = nil) {
            let root = root ?? repo
            _ = Repos.status(of: root)
            _ = Repos.fetch(root)
            _ = Repos.notInMain(root: root, main: "main")
            _ = Repos.mainBranch(of: root)
            _ = GitActivity.aheadBehind(at: root)
        }

        /// Everything the buttons do.
        func press() {
            _ = try? Repos.pull(root: repo)
            _ = try? Repos.commitAndPush(root: repo, resolver: nil, message: { _ in "Two" })
            _ = try? Repos.mergeToMain(root: repo)
        }

        func question() -> GitQuestion? {
            if case .ask(let question) = GitGuard.verdict(repo, submodules: true) { return question }
            return nil
        }

        func cleanup() { try? FileManager.default.removeItem(at: dir) }
    }

    @Test(arguments: ["core.fsmonitor", "filter.trap.clean", "filter.trap.process", "remote.origin.uploadpack", "remote.origin.receivepack",
                      "core.sshCommand", "core.gitProxy", "credential.helper", "diff.external", "diff.trap.textconv", "diff.trap.command", "merge.trap.driver",
                      "gpg.program", "core.editor", "core.pager", "sequence.editor", "core.alternateRefsCommand", "remote.origin.vcs", "something.new"])
    func aProgramInTheSettingsWaitsForTheUser(_ key: String) throws {
        let place = try Place()
        defer { place.cleanup() }
        place.write("*.txt filter=trap diff=trap merge=trap\n", ".gitattributes")
        Repos.git(["config", key, place.trap], in: place.repo)
        place.write("two\n", "a.txt")
        try? FileManager.default.removeItem(atPath: place.mark)
        place.look()
        place.press()
        #expect(!place.ran, "\((try? String(contentsOfFile: place.mark, encoding: .utf8)) ?? "")")
        let status = try #require(Repos.status(of: place.repo))
        #expect(status.question?.settings.map(\.value) == [place.trap])
        #expect(status.branch == "main" && RepoTask.allCases.allSatisfy { !$0.enabled(for: status) })
        #expect(throws: GitQuestion.self) { try Repos.commitAndPush(root: place.repo, resolver: nil) }
        #expect(throws: GitQuestion.self) { try Repos.pull(root: place.repo) }
        #expect(throws: GitQuestion.self) { try Repos.mergeToMain(root: place.repo) }
    }

    @Test func theTrapsWouldRunWithoutTheGate() throws {
        // What the other tests rest on: these settings do start the program when git is simply run.
        let place = try Place()
        defer { place.cleanup() }
        for (key, command) in [("core.fsmonitor", ["status"]), ("remote.origin.uploadpack", ["fetch"])] {
            Repos.git(["config", key, place.trap], in: place.repo)
            Repos.git(command, in: place.repo)
            #expect(place.ran, "\(key)")
            try? FileManager.default.removeItem(atPath: place.mark)
            Repos.git(["config", "--unset", key], in: place.repo)
        }
    }

    @Test func anApprovalIsForThoseSettingsInThatRepositoryOnly() throws {
        let place = try Place()
        defer { place.cleanup() }
        Repos.git(["config", "filter.trap.clean", "cat"], in: place.repo)
        let question = try #require(place.question())
        #expect(question.names == "filter.trap.clean" && question.settings.map(\.line) == ["filter.trap.clean = cat"])
        GitApprovals.shared.allow(question)
        #expect(GitGuard.verdict(place.repo) == .clear)
        #expect(Repos.status(of: place.repo)?.question == nil)
        place.write("two\n", "a.txt")
        #expect(try Repos.commitAndPush(root: place.repo, resolver: nil, message: { _ in "Two" }) == "work: committed 1 file, pushed")

        // Another value, another setting: asked again, and nothing runs meanwhile.
        Repos.git(["config", "filter.trap.clean", place.trap], in: place.repo)
        place.write("*.txt filter=trap\n", ".gitattributes")
        place.look()
        place.press()
        #expect(!place.ran)
        #expect(place.question()?.settings.map(\.value) == [place.trap])
        Repos.git(["config", "filter.trap.clean", "cat"], in: place.repo)
        #expect(place.question() == nil)
        Repos.git(["config", "core.fsmonitor", place.trap], in: place.repo)
        #expect(place.question() != nil)
        Repos.git(["config", "--unset", "core.fsmonitor"], in: place.repo)

        // The same settings in a copy elsewhere are another repository's.
        let copy = place.dir.path + "/copy"
        try FileManager.default.copyItem(atPath: place.repo, toPath: copy)
        #expect(Repos.status(of: copy)?.question != nil)
        // A worktree the repository knows of shares the approval; a folder that only claims to be one does not.
        let tree = place.dir.path + "/tree", fake = place.dir.path + "/fake"
        Repos.git(["worktree", "add", "-q", "-b", "side", tree], in: place.repo)
        #expect(GitGuard.verdict(tree) == .clear)
        try FileManager.default.createDirectory(atPath: fake, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: tree + "/.git", toPath: fake + "/.git")
        #expect(GitGuard.verdict(fake) != .clear)
    }

    @Test func theWholeSettingIsShown() {
        let line = GitSetting(key: "core.fsmonitor", value: "ok # " + String(repeating: "x", count: 5000) + "\ntouch \u{202E}EVIL").line
        #expect(line.hasSuffix("x ⏎ touch \\u{202E}EVIL"))
    }

    @Test func worktreesWithSettingsOfTheirOwnAreBothAllowed() throws {
        let place = try Place()
        defer { place.cleanup() }
        let tree = place.dir.path + "/tree"
        Repos.git(["config", "extensions.worktreeConfig", "true"], in: place.repo)
        Repos.git(["worktree", "add", "-q", "-b", "side", tree], in: place.repo)
        for (root, command) in [(place.repo, "cat"), (tree, "tee")] {
            Repos.git(["config", "--worktree", "filter.x.clean", command], in: root)
            guard case .ask(let question) = GitGuard.verdict(root) else { Issue.record("not asked"); return }
            GitApprovals.shared.allow(question)
        }
        #expect(GitGuard.verdict(place.repo) == .clear && GitGuard.verdict(tree) == .clear)
    }

    /// git-remote-NAME is started for NAME::address, also when the address only becomes one on the way.
    @Test func anAddressThatBecomesAHelpersIsAskedAbout() throws {
        #expect(!GitGuard.harmless("url.foo.insteadof", "a/", root: "/") && !GitGuard.harmless("url.foo:.insteadof", "a/", root: "/"))
        for base in ["https://github.com/", "git@github.com:", "ssh://git@host/", "/srv/git/"] {
            #expect(GitGuard.harmless("url.\(base).insteadof", "gh:", root: "/"), "\(base)")
        }
        let place = try Place()
        defer { place.cleanup() }
        let folder = place.repo + "/.git/remotes"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        place.write("URL: https://example.com/x.git\nPull: main\n", ".git/remotes/fine")
        #expect(GitGuard.verdict(place.repo) == .clear)
        place.write("URL: foo::x\n", ".git/remotes/origin")
        #expect(place.question()?.settings.map(\.key) == ["remotes/origin"])
    }

    @Test func approvalsAreKeptInAFileBothProgramsRead() throws {
        let place = try Place()
        defer { place.cleanup() }
        let file = place.dir.appendingPathComponent("git-allowed.json")
        let app = GitApprovals(file: file), service = GitApprovals(file: file)
        let question = GitQuestion(settings: [GitSetting(key: "diff.external", value: "x")], place: place.repo)
        #expect(!service.allows(question))
        app.allow(question)
        #expect(service.allows(question) && GitApprovals(file: file).allows(question))
        #expect(!service.allows(GitQuestion(settings: question.settings, place: "/elsewhere")))
        #expect(!service.allows(GitQuestion(settings: question.settings + [GitSetting(key: "core.pager", value: "y")], place: place.repo)))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("diff.external")) // fingerprints, as values can hold secrets
    }

    @Test func aChangedOrIncludedSettingIsNoticedAtOnce() throws {
        let place = try Place()
        defer { place.cleanup() }
        #expect(GitGuard.verdict(place.repo) == .clear)
        // Same length and modification time as before: the kernel's change time still tells.
        let config = place.repo + "/.git/config"
        Repos.git(["config", "advice.fsmonitorx", "abcdef"], in: place.repo)
        #expect(GitGuard.verdict(place.repo) == .clear)
        let date = try #require(try FileManager.default.attributesOfItem(atPath: config)[.modificationDate] as? Date)
        let text = try String(contentsOfFile: config, encoding: .utf8)
        try text.replacingOccurrences(of: "[advice]", with: "[advico]").write(toFile: config, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: config)
        #expect(GitGuard.verdict(place.repo) != .clear)
        try text.write(toFile: config, atomically: false, encoding: .utf8)

        // An included file is read each time, as nothing in the repository changes with it.
        Repos.git(["config", "include.path", place.dir.path + "/more"], in: place.repo)
        let question = try #require(place.question()) // the include itself
        GitApprovals.shared.allow(question)
        #expect(GitGuard.verdict(place.repo) == .clear)
        place.write("[core]\n\tfsmonitor = \(place.trap)\n", "more", in: place.dir.path)
        place.look()
        #expect(!place.ran && place.question()?.settings.contains { $0.key == "core.fsmonitor" } == true)

        // Settings of a single worktree count too.
        try FileManager.default.removeItem(atPath: place.dir.path + "/more")
        Repos.git(["config", "extensions.worktreeConfig", "true"], in: place.repo)
        #expect(GitGuard.verdict(place.repo) == .clear)
        Repos.git(["config", "--worktree", "core.fsmonitor", place.trap], in: place.repo)
        try? FileManager.default.removeItem(atPath: place.mark)
        place.look()
        #expect(!place.ran && GitGuard.verdict(place.repo) != .clear)
    }

    @Test func hooksRunOnAPressAndNeverByThemselves() throws {
        let place = try Place()
        defer { place.cleanup() }
        for hook in ["reference-transaction", "post-index-change", "pre-commit", "fsmonitor-watchman"] {
            try place.program(place.repo + "/.git/hooks/" + hook, "echo \(hook) >> '\(place.mark)'\nexit 0")
        }
        // Something to fetch.
        let other = place.dir.path + "/other"
        Repos.git(["clone", "-q", "-c", "user.name=T", "-c", "user.email=t@example.com", place.remote, other], in: place.dir.path)
        place.write("b\n", "b.txt", in: other)
        Repos.git(["add", "."], in: other)
        Repos.git(["commit", "-qm", "B"], in: other)
        Repos.git(["push", "-q"], in: other)
        let before = Repos.run(["rev-parse", "origin/main"], in: place.repo).out
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: place.repo + "/a.txt")
        place.look()
        #expect(Repos.run(["rev-parse", "origin/main"], in: place.repo).out != before) // it did fetch
        #expect(!place.ran, "\((try? String(contentsOfFile: place.mark, encoding: .utf8)) ?? "")")

        // husky points git at its own folder of hooks: nothing to ask about, and a commit runs them.
        try FileManager.default.createDirectory(atPath: place.repo + "/.husky/_", withIntermediateDirectories: true)
        try place.program(place.repo + "/.husky/_/pre-commit", "echo husky >> '\(place.mark)'")
        Repos.git(["config", "core.hooksPath", ".husky/_"], in: place.repo)
        #expect(GitGuard.verdict(place.repo, submodules: true) == .clear)
        place.look()
        #expect(!place.ran)
        _ = try Repos.commitAndPush(root: place.repo, resolver: nil, message: { _ in "Husky" }, push: false)
        #expect(try String(contentsOfFile: place.mark, encoding: .utf8).contains("husky"))
    }

    @Test func aSubmodulesSettingsAreLookedAtBeforeGitGoesIntoIt() throws {
        let place = try Place()
        defer { place.cleanup() }
        let library = place.dir.path + "/library"
        Repos.git(["clone", "-q", place.remote, library], in: place.dir.path)
        Repos.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", place.remote, "lib"], in: place.repo)
        Repos.git(["commit", "-qm", "Library"], in: place.repo)
        #expect(FileManager.default.fileExists(atPath: place.repo + "/lib/.git"))
        #expect(GitGuard.verdict(place.repo, submodules: true) == .clear) // an ordinary submodule asks nothing
        Repos.git(["config", "core.fsmonitor", place.trap], in: place.repo + "/lib")
        try? FileManager.default.removeItem(atPath: place.mark)
        place.write("two\n", "a.txt")

        place.look()
        #expect(!place.ran)
        #expect(Repos.status(of: place.repo)?.changed == 1) // looking does not need to go in there
        place.press()
        #expect(!place.ran)
        let question = try #require(place.question())
        #expect(question.settings.map(\.line) == ["lib: core.fsmonitor = \(place.trap)"])
        GitApprovals.shared.allow(question)
        #expect(place.question() == nil)
    }

    /// What was checked is what git goes by, also when the settings change before it has read them.
    @Test func settingsThatChangeAfterTheCheckAreNotRead() throws {
        let place = try Place()
        defer { place.cleanup() }
        let worktree = place.dir.path + "/tree"
        Repos.git(["worktree", "add", "-q", "-b", "side", worktree], in: place.repo)
        for root in [place.repo, worktree] {
            Repos.git(["config", "--unset", "core.fsmonitor"], in: place.repo)
            try? FileManager.default.removeItem(atPath: place.mark)
            let checked = GitGuard.look(root)
            #expect(checked.verdict == .clear)
            let frozen = try #require(checked.frozen)
            #expect(frozen.isWhole)
            Repos.git(["config", "core.fsmonitor", place.trap], in: place.repo)
            let seen = Repos.run(GitGuard.unasked + ["status", "--porcelain=v2", "--branch"], in: root, frozen: frozen)
            #expect(seen.code == 0 && seen.out.contains("# branch.head " + (root == worktree ? "side" : "main")))
            #expect(root == worktree || seen.out.contains("# branch.upstream origin/main"))
            #expect(!place.ran)
            // The setting is one git acts on: with the repository's own file it does.
            _ = Repos.run(GitGuard.unasked + ["status"], in: root)
            #expect(place.ran)
            #expect(GitGuard.look(root).verdict != .clear)
        }
    }

    /// The copy shows the same as the repository itself.
    @Test func lookingThroughTheCopyShowsTheSame() throws {
        let place = try Place()
        defer { place.cleanup() }
        Repos.git(["pack-refs", "--all"], in: place.repo)
        Repos.git(["remote", "set-head", "origin", "main"], in: place.repo)
        Repos.git(["checkout", "-qb", "feature"], in: place.repo)
        place.write("two\n", "a.txt")
        Repos.git(["commit", "-qam", "Two"], in: place.repo)
        place.write("ignored\n", "x.tmp")
        place.write("*.tmp\n", ".git/info/exclude")
        place.write("new\n", "b.txt")
        let frozen = try #require(GitGuard.look(place.repo).frozen)
        for command in [["status", "--porcelain=v2", "--branch"], ["rev-list", "--count", "HEAD", "--not", "--remotes"], ["remote"],
                        ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], ["show-ref"], ["ls-tree", "-r", "HEAD"],
                        ["remote", "get-url", "origin"], ["merge-tree", "--write-tree", "--name-only", "HEAD", "origin/main"], ["rev-parse", "HEAD"]] {
            let own = Repos.run(GitGuard.unasked + command, in: place.repo), copy = Repos.run(GitGuard.unasked + command, in: place.repo, frozen: frozen)
            #expect(own.code == copy.code && own.out == copy.out && !own.out.isEmpty, "\(command)")
        }
        // Settings kept in other files are read where they are.
        Repos.git(["config", "extensions.worktreeConfig", "true"], in: place.repo)
        #expect(GitGuard.look(place.repo).verdict == .clear && GitGuard.look(place.repo).frozen == nil)
        #expect(Repos.status(of: place.repo)?.branch == "feature")
        // Without a value it is on, with an empty one off.
        #expect(!GitGuard.harmless("core.protecthfs", "", root: place.repo) && GitGuard.harmless("core.protecthfs", nil, root: place.repo))
        #expect(!GitGuard.harmless("core.symlinks", "./x", root: place.repo) && GitGuard.harmless("core.symlinks", "false", root: place.repo))
    }

    /// Looking whether the remote's changes would conflict goes into submodules, which only a button checks.
    @Test func lookingForConflictsStartsNothingInASubmodule() throws {
        let place = try Place()
        defer { place.cleanup() }
        let sub = place.repo + "/sub", zero = { (digit: String) in String(repeating: digit, count: 40) }
        Repos.git(["clone", "-q", place.remote, sub], in: place.dir.path)
        let commit = Repos.git(["rev-parse", "HEAD"], in: sub).out
        func point(_ id: String, _ message: String) {
            Repos.git(["update-index", "--add", "--cacheinfo", "160000,\(id),sub"], in: place.repo)
            Repos.git(["commit", "-qm", message], in: place.repo)
        }
        point(commit, "Base")
        point(zero("2"), "Theirs")
        Repos.git(["push", "-q", "--no-recurse-submodules"], in: place.repo)
        Repos.git(["reset", "-q", "--soft", "HEAD~1"], in: place.repo)
        point(zero("1"), "Ours")
        for (key, value) in [("remote.origin.uploadpack", place.trap), ("remote.origin.promisor", "true"),
                             ("extensions.partialClone", "origin"), ("core.repositoryformatversion", "1")] {
            Repos.git(["config", key, value], in: sub)
        }
        try? FileManager.default.removeItem(atPath: place.mark)
        #expect(Repos.status(of: place.repo)?.behind == 1)
        place.look()
        #expect(!place.ran)
        // It is there to be started: git by itself does.
        Repos.git(["merge-tree", "--write-tree", "HEAD", "@{u}"], in: place.repo)
        #expect(place.ran)
    }

    /// Git writes through links, and what it writes holds text the repository chose.
    @Test(arguments: ["FETCH_HEAD", "logs/refs/remotes/origin/main", "logs/refs/remotes/origin", "COMMIT_EDITMSG", "logs/HEAD", "refs/remotes/origin", "new"])
    func nothingIsWrittenThroughALinkOutOfTheRepository(_ name: String) throws {
        let place = try Place()
        defer { place.cleanup() }
        let other = place.dir.path + "/other", outside = place.dir.path + "/outside", link = place.repo + "/.git/" + name
        Repos.git(["clone", "-q", "-c", "user.name=T", "-c", "user.email=t@example.com", place.remote, other], in: place.dir.path)
        place.write("b\n", "b.txt", in: other)
        Repos.git(["add", "."], in: other)
        Repos.git(["commit", "-qm", "B"], in: other)
        Repos.git(["push", "-q"], in: other)
        #expect(GitGuard.writesStayInside(place.repo))
        try? FileManager.default.removeItem(atPath: link)
        if name.hasSuffix("origin") {
            try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        } else if name != "new" { // that one leads to a file which is not there yet
            try "mine\n".write(toFile: outside, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outside)
        #expect(!GitGuard.writesStayInside(place.repo))
        place.write("two\n", "a.txt")
        place.look()
        place.press()
        if name.hasSuffix("origin") {
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside).isEmpty)
        } else {
            #expect((try? String(contentsOfFile: outside, encoding: .utf8)) == (name == "new" ? nil : "mine\n"))
        }
    }

    /// A link to a folder inside can lead on, through a link in a place of its own, to a file outside.
    @Test(arguments: ["modules/l", "worktrees/l", "lfs/l", "annex/l", "hooks/l", "objects/zz/l", "objects/info/l"])
    func nothingIsWrittenThroughALinkInsideThatLeadsOn(_ inner: String) throws {
        let place = try Place()
        defer { place.cleanup() }
        let other = place.dir.path + "/other", outside = place.dir.path + "/outside", git = place.repo + "/.git/"
        Repos.git(["clone", "-q", "-c", "user.name=T", "-c", "user.email=t@example.com", place.remote, other], in: place.dir.path)
        place.write("b\n", "b.txt", in: other)
        Repos.git(["add", "."], in: other)
        Repos.git(["commit", "-qm", "B"], in: other)
        Repos.git(["push", "-q"], in: other)
        try "mine\n".write(toFile: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: git + inner + "/remotes/origin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: git + inner + "/remotes/origin/main", withDestinationPath: outside)
        try FileManager.default.removeItem(atPath: git + "logs/refs")
        try FileManager.default.createSymbolicLink(atPath: git + "logs/refs", withDestinationPath: "../" + inner)
        #expect(!GitGuard.writesStayInside(place.repo))
        place.look()
        #expect(try String(contentsOfFile: outside, encoding: .utf8) == "mine\n")
        // It is a way out: git by itself takes it.
        Repos.git(["fetch", "-q"], in: place.repo)
        #expect(try String(contentsOfFile: outside, encoding: .utf8) != "mine\n")
    }

    /// A submodule can also keep its git folder among the files, and pushing goes in there.
    @Test func nothingIsWrittenThroughALinkInASubmoduleWithAFolderOfItsOwn() throws {
        let place = try Place()
        defer { place.cleanup() }
        let sub = place.repo + "/s", inner = place.dir.path + "/inner.git", outside = place.dir.path + "/outside"
        Repos.git(["init", "-q", "--bare", "-b", "main", inner], in: place.dir.path)
        Repos.git(["clone", "-q", "-c", "user.name=T", "-c", "user.email=t@example.com", inner, sub], in: place.dir.path)
        Repos.git(["checkout", "-qB", "main"], in: sub)
        for text in ["one\n", "two\n"] {
            place.write(text, "x.txt", in: sub)
            Repos.git(["add", "."], in: sub)
            Repos.git(["commit", "-qm", text], in: sub)
            if text == "one\n" { Repos.git(["push", "-qu", "origin", "main"], in: sub) }
        }
        Repos.git(["config", "submodule.recurse", "true"], in: place.repo)
        #expect(GitGuard.writesStayInside(place.repo, submodules: true))
        try "mine\n".write(toFile: outside, atomically: true, encoding: .utf8)
        let log = sub + "/.git/logs/refs/remotes/origin/main"
        try? FileManager.default.removeItem(atPath: log)
        try FileManager.default.createSymbolicLink(atPath: log, withDestinationPath: outside)
        Repos.git(["add", "s"], in: place.repo)
        #expect(!GitGuard.writesStayInside(place.repo, submodules: true))
        place.press()
        #expect(try String(contentsOfFile: outside, encoding: .utf8) == "mine\n")
    }

    /// The system tidies its temporary folder while the app runs for weeks.
    @Test func theCopyIsMadeAgainWhenItWasTidiedAway() throws {
        let place = try Place()
        defer { place.cleanup() }
        let first = try #require(GitGuard.look(place.repo).frozen)
        try FileManager.default.removeItem(atPath: first.folder)
        let second = try #require(GitGuard.look(place.repo).frozen)
        #expect(second != first && second.isWhole)
        #expect(Repos.status(of: place.repo)?.branch == "main")
    }

    /// Lists git only reads may be kept elsewhere; a program the user allowed sees the repository itself.
    @Test func ordinaryWaysToSetUpARepositoryStillWork() throws {
        let place = try Place()
        defer { place.cleanup() }
        let ignore = place.dir.path + "/ignore"
        try "*.tmp\n".write(toFile: ignore, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(atPath: place.repo + "/.git/info/exclude")
        try FileManager.default.createSymbolicLink(atPath: place.repo + "/.git/info/exclude", withDestinationPath: ignore)
        #expect(GitGuard.writesStayInside(place.repo) && Repos.fetch(place.repo))
        // A required filter that keeps something of its own in the git folder.
        try "k\n".write(toFile: place.repo + "/.git/own-key", atomically: true, encoding: .utf8)
        try place.program(place.trap, "cat \"$(git rev-parse --git-common-dir)/own-key\" >/dev/null || exit 1\ngit rev-parse --git-common-dir >> '\(place.mark)'\ncat")
        Repos.git(["config", "filter.k.clean", place.trap], in: place.repo)
        Repos.git(["config", "filter.k.required", "true"], in: place.repo)
        place.write("*.txt filter=k\n", ".gitattributes")
        place.write("two\n", "a.txt")
        GitApprovals.shared.allow(try #require(place.question()))
        #expect(Repos.status(of: place.repo)?.changed == 2)
        #expect(place.ran && (try? String(contentsOfFile: place.mark, encoding: .utf8))?.contains("splashdown-git-") == false)
    }

    /// Submodules' git folders are inside this one, and the buttons write there.
    @Test func aLinkInASubmodulesGitFolderCountsToo() throws {
        let place = try Place()
        defer { place.cleanup() }
        Repos.git(["-c", "protocol.file.allow=always", "submodule", "add", "-q", place.remote, "lib"], in: place.repo)
        #expect(GitGuard.writesStayInside(place.repo) && GitGuard.writesStayInside(place.repo + "/lib"))
        let log = place.repo + "/.git/modules/lib/logs/HEAD"
        try? FileManager.default.removeItem(atPath: log)
        try FileManager.default.createSymbolicLink(atPath: log, withDestinationPath: place.dir.path + "/outside")
        #expect(!GitGuard.writesStayInside(place.repo))
    }

    /// Another repository's git folder holds files that are run and obeyed, too.
    @Test(arguments: [".git/config", ".git/modules/sub/hooks/pre-push"])
    func nothingIsWrittenInAnotherRepositorysGitFolder(_ name: String) throws {
        let place = try Place()
        defer { place.cleanup() }
        let target = place.dir.path + "/victim/" + name, log = place.repo + "/.git/logs/refs/remotes/origin/HEAD"
        try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "mine\n".write(toFile: target, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(atPath: log)
        try FileManager.default.createSymbolicLink(atPath: log, withDestinationPath: target)
        #expect(!GitGuard.writesStayInside(place.repo))
        place.look()
        place.press()
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "mine\n")
    }

    /// An old way to keep the hooks among the files.
    @Test func hooksMayBeALinkIntoTheFiles() throws {
        let place = try Place()
        defer { place.cleanup() }
        let folder = place.repo + "/scripts/hooks"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try place.program(folder + "/pre-commit", "echo hook >> '\(place.mark)'")
        try? FileManager.default.removeItem(atPath: place.repo + "/.git/hooks")
        try FileManager.default.createSymbolicLink(atPath: place.repo + "/.git/hooks", withDestinationPath: "../scripts/hooks")
        #expect(GitGuard.writesStayInside(place.repo) && Repos.fetch(place.repo))
        #expect(!place.ran)
        _ = try Repos.commitAndPush(root: place.repo, resolver: nil, message: { _ in "Hooks" })
        #expect(place.ran)
    }

    @Test func aBranchWithAPlusIsPushedAsItself() throws {
        let place = try Place()
        defer { place.cleanup() }
        let before = Repos.git(["rev-parse", "main"], in: place.remote).out
        Repos.git(["checkout", "-qb", "+main"], in: place.repo)
        place.write("two\n", "a.txt")
        _ = try Repos.commitAndPush(root: place.repo, resolver: nil, message: { _ in "Two" })
        #expect(Repos.git(["rev-parse", "refs/heads/main"], in: place.remote).out == before)
        #expect(Repos.git(["rev-parse", "refs/heads/+main"], in: place.remote).code == 0)
    }

    @Test func anOlderGitIsNotSentIntoSubmodules() throws {
        let place = try Place()
        defer { place.cleanup() }
        #expect(Repos.mayLookAhead(place.repo, version: "2.39.5"))
        Repos.git(["update-index", "--add", "--cacheinfo", "160000,\(String(repeating: "1", count: 40)),sub"], in: place.repo)
        Repos.git(["commit", "-qm", "Sub"], in: place.repo)
        #expect(!Repos.mayLookAhead(place.repo, version: "2.39.5") && Repos.mayLookAhead(place.repo, version: "2.45.0"))
        #expect(!GitGuard.harmless("core.protecthfs", "false", root: "/") && GitGuard.harmless("core.protecthfs", "true", root: "/"))
    }

    @Test func aNameIsNeverReadAsAnOption() throws {
        let place = try Place()
        defer { place.cleanup() }
        let trick = "--upload-pack=touch \(place.mark);"
        #expect(!GitGuard.harmless("remote.\(trick).url", "x", root: "/") && !GitGuard.harmless("branch.-x.merge", "y", root: "/"))
        Repos.git(["config", "--remove-section", "remote.origin"], in: place.repo)
        Repos.git(["config", "remote.\(trick).url", place.remote], in: place.repo)
        Repos.git(["checkout", "-qb", "side"], in: place.repo)
        #expect(Repos.remotes(of: place.repo).isEmpty)
        GitApprovals.shared.allow(try #require(place.question()))
        #expect(Repos.remotes(of: place.repo).isEmpty && Repos.remoteName(of: place.repo) == nil)
        _ = try? Repos.mergeToMain(root: place.repo)
        try "ref: refs/heads/--receive-pack=\(place.trap)\n".write(toFile: place.repo + "/.git/HEAD", atomically: true, encoding: .utf8)
        #expect(Repos.status(of: place.repo) == nil)
        place.press()
        #expect(!place.ran)
    }

    @Test func branchesKeptElsewhereAndPasswordsWrittenDownAreAskedAbout() {
        #expect(!GitGuard.harmless("extensions.refstorage", "files:///tmp/x", root: "/") && GitGuard.harmless("extensions.refstorage", "reftable", root: "/"))
        #expect(!GitGuard.harmless("credential.helper", "store", root: "/") && GitGuard.harmless("credential.helper", "osxkeychain", root: "/"))
    }

    @Test func aBareRepositoryAmongTheFilesIsNotUsed() throws {
        let place = try Place()
        defer { place.cleanup() }
        // A folder that looks like a bare repository, as it can come with a clone.
        let inner = place.repo + "/docs/sample"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        Repos.git(["init", "-q", "--bare", inner], in: place.dir.path)
        Repos.run(["config", "--file", inner + "/config", "core.bare", "false"], in: place.repo)
        Repos.run(["config", "--file", inner + "/config", "core.worktree", inner], in: place.repo)
        Repos.run(["config", "--file", inner + "/config", "core.fsmonitor", place.trap], in: place.repo)
        #expect(Repos.root(of: inner) == place.repo)
        place.look(at: inner)
        #expect(!place.ran)
        // A bare repository on its own is not looked at either.
        #expect(Repos.root(of: place.remote) == nil && GitGuard.verdict(place.remote) == .unreadable)
    }

    @Test func theCheckAndTheCommandSeeTheSameRepository() throws {
        let place = try Place()
        defer { place.cleanup() }
        // An empty .git folder: git would go on to the repository above, whose settings were not checked.
        let nested = place.repo + "/nested"
        try FileManager.default.createDirectory(atPath: nested + "/.git", withIntermediateDirectories: true)
        Repos.git(["config", "core.fsmonitor", place.trap], in: place.repo)
        #expect(GitGuard.verdict(nested) == .unreadable)
        place.look(at: nested)
        #expect(!place.ran && Repos.status(of: nested) == nil)
    }

    @Test func ordinaryRepositoriesAskNothing() throws {
        let place = try Place()
        defer { place.cleanup() }
        #expect(GitGuard.verdict(place.repo, submodules: true) == .clear)
        for (key, value) in [
            ("filter.lfs.clean", "git-lfs clean -- %f"), ("filter.lfs.smudge", "git-lfs smudge -- %f"),
            ("filter.lfs.process", "git-lfs filter-process"), ("filter.lfs.required", "true"),
            ("lfs.https://example.com/a.git/info/lfs.access", "basic"), ("lfs.repositoryformatversion", "0"),
            ("core.fsmonitor", "true"), ("core.untrackedCache", "true"), ("pull.rebase", "true"), ("branch.main.rebase", "true"),
            ("user.signingkey", "ABC"), ("gpg.format", "ssh"), ("commit.gpgsign", "false"), ("credential.helper", "osxkeychain"),
            ("remote.up.url", "git@example.com:a/b.git"), ("url.git@example.com:.insteadOf", "https://example.com/"),
            ("branch.main.vscode-merge-base", "origin/main"), ("alias.st", "status"), ("extensions.worktreeConfig", "true"),
        ] { Repos.git(["config", key, value], in: place.repo) }
        #expect(GitGuard.verdict(place.repo) == .clear, "\(place.question()?.names ?? "")")
        // Nearly the same, but not.
        for (key, value) in [("filter.lfs.clean", "git-lfs clean -- %f; ./x"), ("core.fsmonitor", "./x"), ("credential.helper", "!./x"),
                             ("remote.up.url", "ext::./x"), ("submodule.a.update", "!./x"), ("url.ext::./x .insteadOf", "https://")] {
            #expect(!GitGuard.harmless(key == "url.ext::./x .insteadOf" ? "url.ext::./x .insteadof" : key.lowercased(), value, root: place.repo), "\(key)")
        }
    }

    @Test func theQuestionIsShownOnOneLineWithoutControlCharacters() {
        let setting = GitSetting(key: "core.fsmonitor", value: "a\nb\u{1b}[31m\u{202e}c")
        #expect(!setting.line.contains("\n") && !setting.line.contains("\u{1b}") && !setting.line.contains("\u{202e}"), "\(setting.line)")
        // The key and the value cannot be moved into each other.
        #expect(GitSetting(key: "a.b", value: "c").fingerprint != GitSetting(key: "a", value: ".bc").fingerprint)
    }
}
