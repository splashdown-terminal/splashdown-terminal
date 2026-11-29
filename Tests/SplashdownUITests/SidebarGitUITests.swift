import SplashdownCore
import Foundation
import Testing

/// Stand-in for Claude Code run without a terminal: writes the commit message, or resolves the conflict.
private let headlessClaude = #"""
#!/bin/sh
case "$*" in
  *--model*) cat > /dev/null; echo "Describe the change";;
  *) printf 'both\n' > notes.txt; git add notes.txt; echo resolved >> "$HOME/claude-was-asked";;
esac
"""#

@Suite struct SidebarGitUITests {
    @discardableResult
    func git(_ arguments: String..., in directory: URL) -> String {
        Repos.git(arguments, in: directory.path).out
    }

    func clone(_ remote: URL, to path: URL) {
        git("clone", remote.path, path.path, in: remote.deletingLastPathComponent())
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false")] {
            git("config", key, value, in: path)
        }
        git("checkout", "-B", "main", in: path)
    }

    func repos(_ app: AppDriver) -> [String] {
        (app.state["repos"] as? [[String: Any]] ?? []).map {
            "\($0["name"] ?? "") \($0["branch"] ?? "") changed:\($0["changed"] ?? "") ahead:\($0["ahead"] ?? "") behind:\($0["behind"] ?? "") conflicts:\($0["conflicts"] as? Bool ?? false)"
        }
    }

    /// A stand-in Claude, a local remote, and a clone of it called `proj`.
    func prepare(_ app: AppDriver) throws -> (remote: URL, proj: URL) {
        let home = app.userHome
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try headlessClaude.write(to: bin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("claude").path, 0o755)
        let remote = home.appendingPathComponent("origin.git"), proj = home.appendingPathComponent("proj")
        git("init", "--bare", "-b", "main", remote.path, in: home)
        clone(remote, to: proj)
        return (remote, proj)
    }

    func tasks(_ app: AppDriver) -> [String] { app.state["repoTasks"] as? [String] ?? [] }

    @Test func theFocusedSessionsRepositoryHasItsOwnGitButtons() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let home = app.userHome
        let (remote, proj) = try prepare(app)

        // No session works in a repository yet: no section.
        let shell = await app.newShell()
        #expect(repos(app).isEmpty)
        app.command("cd ~/proj")
        await app.wait("repository listed") { repos(app) == ["proj main changed:0 ahead:0 behind:0 conflicts:false"] }
        #expect(app.string("repoFocus") == "proj")
        #expect(app.string("repoChanges") == "Everything committed")
        // Nothing pushed yet, so nothing to pull; on main, so no Merge to main.
        #expect(tasks(app) == ["pull:false", "commit:false", "commitAndPush:false"])
        // The branch has its own line in the row, no longer in the description.
        #expect(app.session(shell)?["branch"] as? String == "main")
        #expect(app.session(shell)?["subtitle"] as? String == "proj")

        // An uncommitted file enables the button; one click commits (Claude words the message) and pushes.
        try "mine\n".write(to: proj.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        await app.wait("change seen") { repos(app) == ["proj main changed:1 ahead:0 behind:0 conflicts:false"] && tasks(app).contains("commitAndPush:true") }
        #expect(app.string("repoChanges") == "1 file not committed")
        await app.click("repos.commitAndPush") { !(app.state["repoResult"] as? [String] ?? []).isEmpty }
        #expect(app.state["repoResult"] as? [String] == ["proj: committed 1 file, pushed"])
        #expect(git("log", "-1", "--format=%s", "main", in: remote) == "Describe the change")
        await app.wait("clean again") { repos(app) == ["proj main changed:0 ahead:0 behind:0 conflicts:false"] && tasks(app) == ["pull:true", "commit:false", "commitAndPush:false"] }

        // Commit on its own does not push.
        try "more\n".write(to: proj.appendingPathComponent("more.txt"), atomically: true, encoding: .utf8)
        await app.wait("second change seen") { tasks(app).contains("commit:true") }
        await app.click("repos.commit") { (app.state["repoResult"] as? [String]) == ["proj: committed 1 file"] }
        await app.wait("ahead") { repos(app) == ["proj main changed:0 ahead:1 behind:0 conflicts:false"] && app.string("repoChanges") == "Committed, not pushed" }

        // On a branch, Merge to main appears; it commits what is left, merges and pushes main.
        git("checkout", "-b", "feature", in: proj)
        try "feature\n".write(to: proj.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
        await app.wait("branch seen") { tasks(app).contains("mergeToMain:true") && app.string("repoMain") == "main" }
        await app.click("repos.mergeToMain") { (app.state["repoResult"] as? [String])?.first?.contains("merged feature into main") == true }
        #expect(app.state["repoResult"] as? [String] == ["proj: committed, merged feature into main, pushed"])
        #expect(git("log", "-1", "--format=%s", "main", in: remote) == "Describe the change")
        #expect(git("ls-tree", "--name-only", "main", in: remote).contains("feature.txt"))

        // A failure stays in sight under the buttons: pulling while the remote cannot be reached.
        git("checkout", "main", in: proj)
        await app.wait("main again") { tasks(app) == ["pull:true", "commit:false", "commitAndPush:false"] }
        let away = home.appendingPathComponent("origin-away.git")
        try FileManager.default.moveItem(at: remote, to: away)
        await app.click("repos.pull") { app.string("repoError").contains("could not reach the remote of proj") }
        try FileManager.default.moveItem(at: away, to: remote)
        await app.click("repos.pull") { app.string("repoError").isEmpty && (app.state["repoResult"] as? [String])?.first?.hasPrefix("proj: ") == true }

        // A second repository in the context: the section follows the session that is selected.
        let second = home.appendingPathComponent("second")
        clone(remote, to: second)
        let other = await app.newShell()
        app.command("cd ~/second")
        await app.wait("two repositories") { repos(app).count == 2 && app.string("repoFocus") == "second" }
        #expect(app.string("repoError").isEmpty) // the error belongs to proj
        await app.select(shell)
        await app.wait("back on proj") { app.string("repoFocus") == "proj" }
        await app.select(other)
        await app.wait("on second") { app.string("repoFocus") == "second" }
    }

    @Test func conflictsAreResolvedByClaudeBeforeThePush() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let home = app.userHome
        let (remote, proj) = try prepare(app)
        try "mine\n".write(to: proj.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        git("add", "-A", in: proj)
        git("commit", "-m", "Start", in: proj)
        git("push", "-u", "origin", "main", in: proj)
        _ = await app.newShell()
        app.command("cd ~/proj")
        await app.wait("repository listed") { repos(app) == ["proj main changed:0 ahead:0 behind:0 conflicts:false"] }

        // Someone else changes the same line; here it is changed and committed too.
        let other = home.appendingPathComponent("elsewhere")
        clone(remote, to: other)
        git("pull", "origin", "main", in: other)
        try "theirs\n".write(to: other.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        git("commit", "-am", "Theirs", in: other)
        git("push", "origin", "main", in: other)
        try "mine again\n".write(to: proj.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        git("commit", "-am", "Mine", in: proj)
        await app.click("repos.refresh") { repos(app) == ["proj main changed:0 ahead:1 behind:1 conflicts:true"] }
        #expect(app.string("repoChanges") == "Pulling would conflict")
        #expect(tasks(app).contains("commitAndPush:true"))
        // Claude resolves, then the usual commit and push runs.
        await app.click("repos.commitAndPush") { (app.state["repoResult"] as? [String])?.first?.contains("merged") == true }
        #expect(app.state["repoResult"] as? [String] == ["proj: merged, pushed"])
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("claude-was-asked").path))
        git("pull", "origin", "main", in: other)
        #expect((try? String(contentsOf: other.appendingPathComponent("notes.txt"), encoding: .utf8)) == "both\n")
        await app.wait("in step") { repos(app) == ["proj main changed:0 ahead:0 behind:0 conflicts:false"] }
    }

    @Test func widthsAreDraggedAndRowsShowWhatASessionWaitsFor() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()

        // The sidebar's edge is dragged; the width is a setting.
        #expect(app.state["sidebarWidth"] as? Double == 248)
        await app.drag("sidebar.resize", by: 62) { app.state["sidebarWidth"] as? Double == 310 }
        #expect((try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)).contains("sidebar-width = 310"))
        await app.drag("sidebar.resize", by: -1000) { app.state["sidebarWidth"] as? Double == 180 }

        // The panel on the right likewise, from its left edge.
        app.run("panel.actions")
        await app.wait("panel") { app.string("panel") == "actions" }
        #expect(app.state["panelWidth"] as? Double == 380)
        try await Task.sleep(nanoseconds: 400_000_000) // the panel slides in
        await app.drag("panel.resize", by: -70) { app.state["panelWidth"] as? Double == 450 }
        #expect((try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)).contains("panel-width = 450"))
        app.run("panel.actions")
        // Clicking still selects after the rows grew and moved.
        await app.select(shell)

        // A shell at its prompt is idle; a command that asks something is waiting for the answer.
        await app.wait("idle") { app.session(shell)?["activity"] as? String == "idle" }
        #expect(app.session(shell)?["elapsed"] as? String == "")
        app.command("sh -c 'printf \"Delete everything? [y/N] \"; read a; echo answered-$a'")
        await app.wait("asking") { app.session(shell)?["activity"] as? String == "input" }
        #expect((app.session(shell)?["elapsed"] as? String)?.hasPrefix("running ") == true)
        app.command("n")
        #expect(await app.waitScreen("answered-n"))
        await app.wait("idle again") { app.session(shell)?["activity"] as? String == "idle" }
    }

    func bar(_ app: AppDriver) -> [String: Any] { app.state["statusBar"] as? [String: Any] ?? [:] }

    /// Stand-in for Claude Code that, asked once, writes a report into the repository and answers.
    static let analysingAgent = #"""
    #!/bin/sh
    send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
    send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"a1\",\"cwd\":\"$PWD\"}"
    echo agent-ready
    read -r _
    send "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"a1\",\"cwd\":\"$PWD\",\"prompt\":\"Find out why login is slow\"}"
    printf '# Login\n' > report.md
    send "{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"a1\",\"cwd\":\"$PWD\",\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"report.md\"}}"
    send "{\"hook_event_name\":\"Stop\",\"session_id\":\"a1\",\"last_assistant_message\":\"Token refresh runs twice. Details in report.md.\"}"
    echo agent-answered
    exec sleep 600
    """#

    @Test func theBarUnderAnAgentSaysWhereThingsStandAndTakesTheNextStep() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let (remote, proj) = try prepare(app)
        try "# proj\n".write(to: proj.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        git("add", ".", in: proj)
        git("commit", "-m", "Start", in: proj)
        git("push", "-u", "origin", "main", in: proj)
        git("checkout", "-b", "faster-login", in: proj)
        let script = app.userHome.appendingPathComponent("analyse")
        try SidebarGitUITests.analysingAgent.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        _ = app.ctl("new", "--kind", "agent", "--name", "improvements", "--cwd", proj.path, "--", script.path)
        await app.wait("agent started") { app.sessions.contains { $0["name"] as? String == "improvements" } }
        await app.select("improvements")
        #expect(await app.waitScreen("agent-ready"))
        // Before anything is asked: nothing to report yet, and no button.
        await app.wait("bar shown") { bar(app)["state"] as? String == "Ready" && bar(app)["git"] as? String == "faster-login is in main" }
        #expect(bar(app)["steps"] as? [String] == [])

        app.enter()
        #expect(await app.waitScreen("agent-answered"))
        // Coming back later: what was asked, the answer, the uncommitted report, and the next steps.
        await app.wait("summary") {
            bar(app)["state"] as? String == "Done" && bar(app)["git"] as? String == "1 file not committed on faster-login"
        }
        #expect(bar(app)["prompt"] as? String == "Find out why login is slow")
        #expect(bar(app)["detail"] as? String == "Token refresh runs twice. Details in report.md.")
        #expect(bar(app)["steps"] as? [String] == ["Commit", "Commit & Push", "report.md"])
        #expect(bar(app)["primary"] as? [String] == ["Commit & Push"])
        #expect(bar(app)["allDone"] as? Bool == false)

        // The document opens from the bar.
        await app.click("status.open") { app.string("openedDocument").hasSuffix("/proj/report.md") }

        // Commit & Push, then the branch is not in main yet: Merge to main is next.
        await app.click("status.git.commitAndPush") { (bar(app)["git"] as? String) == "1 commit on faster-login, not in main" }
        #expect(bar(app)["steps"] as? [String] == ["Merge to main", "report.md"])
        #expect(git("log", "-1", "--format=%s", "faster-login", in: remote) == "Describe the change")

        // Merged: everything is done, nothing left to press but the document.
        await app.click("status.git.mergeToMain") { bar(app)["allDone"] as? Bool == true }
        #expect(bar(app)["state"] as? String == "All done")
        #expect(bar(app)["git"] as? String == "faster-login is in main")
        #expect(bar(app)["steps"] as? [String] == ["report.md"])
        #expect(git("log", "-1", "--format=%s", "main", in: remote) != "")
        #expect(git("branch", "--contains", "faster-login", in: remote).contains("main"))

    }

    /// Stand-in for Claude Code that, asked once, makes a worktree on a new branch, as agents do to keep out of each other's way.
    static let branchingAgent = #"""
    #!/bin/sh
    send() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
    send "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"b1\",\"cwd\":\"$PWD\"}"
    echo agent-ready
    read -r _
    git worktree add -q -b feature ../proj-feature main
    send "{\"hook_event_name\":\"PostToolUse\",\"session_id\":\"b1\",\"cwd\":\"$PWD\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git worktree add -b feature ../proj-feature main\"}}"
    echo agent-branched
    exec sleep 600
    """#

    @Test func theGitSectionNamesTheBranchTheAgentWorksOn() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let (_, proj) = try prepare(app)
        try "# proj\n".write(to: proj.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        git("add", ".", in: proj)
        git("commit", "-m", "Start", in: proj)
        git("push", "-u", "origin", "main", in: proj)
        let script = app.userHome.appendingPathComponent("branch")
        try SidebarGitUITests.branchingAgent.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        _ = app.ctl("new", "--kind", "agent", "--name", "worker", "--cwd", proj.path, "--", script.path)
        await app.wait("agent started") { app.sessions.contains { $0["name"] as? String == "worker" } }
        await app.select("worker")
        #expect(await app.waitScreen("agent-ready"))
        await app.wait("its folder's repository") { app.string("repoFocus") == "proj" }

        // The agent moves to a worktree on its own branch. The session's row, the bar under it and the
        // git section at the foot of the sidebar all show that branch, not the one of the folder it started in.
        app.enter()
        #expect(await app.waitScreen("agent-branched"))
        await app.wait("row shows the branch") { app.session("worker")?["branch"] as? String == "feature" }
        await app.wait("git section follows") {
            let all = app.state["repos"] as? [[String: Any]] ?? []
            return app.string("repoFocus") == "proj-feature" && all.first { $0["name"] as? String == "proj-feature" }?["branch"] as? String == "feature"
        }
    }
}
