import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

@Suite struct ShellSessionTests {
    @Test func runsCommandsTypedIntoARealShell() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo splashdown-$((6*7))\r")
        #expect(await h.screenContains(id, "splashdown-42"))
        #expect(h.output(id).contains("splashdown-42"))
    }

    @Test func setsTerminalEnvironmentAndHidesHostTerminalVariables() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo \"T=$TERM P=$TERM_PROGRAM C=${CLAUDECODE:-none} G=${GHOSTTY_RESOURCES_DIR:-none} S=$SPLASHDOWN_SESSION_ID\"\r")
        #expect(await h.screenContains(id, "T=xterm-256color P=Splashdown C=none G=none S=\(id)"))
        h.type(id, "clear; echo \"CT=$COLORTERM V=$TERM_PROGRAM_VERSION R=$SPLASHDOWN_CONTEXT OLD=$SPLASHDOWN_REALM SH=$SHELL\"\r")
        #expect(await h.screenContains(id, "CT=truecolor V=\(SplashdownVersion.current) R=Main OLD=Main SH=/bin/zsh"))
        h.type(id, "clear; [[ -S $SPLASHDOWN_SOCKET && -x $SPLASHDOWN_CTL && -r $SPLASHDOWN_CLAUDE_SETTINGS ]] && echo files-$((1+1))-ok; whence -w claude\r")
        #expect(await h.screenContains(id, "files-2-ok"))
        #expect(await h.screenContains(id, "claude: function"))
    }

    @Test func tracksDirectoryBranchCommandAndExitCode() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "cd /usr/share && false\r")
        await h.wait("cwd") { h.runtime(id)?.cwd == "/usr/share" }
        await h.wait("exit code") { h.runtime(id)?.exitCode == 1 && h.runtime(id)?.commandRunning == false }
        #expect(h.runtime(id)?.lastCommand == "cd /usr/share && false")
        #expect(h.runtime(id)?.gitBranch == nil)

        // A folder with spaces, inside a git repository.
        let repo = h.home.appendingPathComponent("my repo").path
        h.type(id, "mkdir -p '\(repo)' && cd '\(repo)' && git init -q -b trunk-7 . && true\r")
        await h.wait("cwd with space") { h.runtime(id)?.cwd.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == URL(fileURLWithPath: repo).resolvingSymlinksInPath().path }
        await h.wait("branch", timeout: 4) { h.runtime(id)?.gitBranch == "trunk-7" }
        // The branch follows a checkout made in the shell (picked up by the periodic check).
        h.type(id, "git checkout -q -b feature/next\r")
        await h.wait("new branch", timeout: 4) { h.runtime(id)?.gitBranch == "feature/next" }
    }

    @Test func showsRunningCommandAndForegroundProcess() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "sleep 30\r")
        await h.wait("running") { h.runtime(id)?.commandRunning == true && h.runtime(id)?.lastCommand == "sleep 30" }
        await h.wait("foreground", timeout: 4) { h.runtime(id)?.foregroundProcess == "sleep" }
        h.type(id, "\u{03}")
        await h.wait("interrupted") { h.runtime(id)?.commandRunning == false && h.runtime(id)?.exitCode == 130 }
        await h.wait("back to shell", timeout: 4) { h.runtime(id)?.foregroundProcess == "zsh" }
    }

    @Test func aNewPromptEndsACommandThatNeverReportedItsExit() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        // A nested shell prints its own prompt mark while the outer command is still "running".
        h.type(id, "printf '\\e]133;C\\a'; printf '\\e]133;A\\a'; sleep 30\r")
        await h.wait("sleeping", timeout: 4) { h.runtime(id)?.foregroundProcess == "sleep" }
        #expect(h.runtime(id)?.commandRunning == false)
        h.type(id, "\u{03}")
        await h.wait("interrupted") { h.runtime(id)?.exitCode == 130 }
    }

    @Test func aliasesAndVariablesApplyToAnOpenShell() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.client.send(.putAliases([AliasEntry(name: "bfgreet", value: "echo alias-says 'it''s $((40+2))'"),
                                   AliasEntry(name: "disabled", value: "echo nope", enabled: false)]))
        h.client.send(.putEnv([EnvEntry(name: "BF_LIVE", value: "live value with 'quotes' and $dollar")]))
        await h.wait("saved") { h.snapshot.workspace.aliases.count == 2 && h.snapshot.workspace.env.count == 1 }
        h.type(id, "\r")
        h.type(id, "bfgreet; echo \"[$BF_LIVE]\"; whence disabled || echo no-$((1+1))-disabled\r")
        #expect(await h.screenContains(id, "alias-says its $((40+2))"))
        #expect(await h.screenContains(id, "[live value with 'quotes' and $dollar]"))
        #expect(await h.screenContains(id, "no-2-disabled"))

        // Changing a value again, right away, is picked up too.
        h.client.send(.putAliases([AliasEntry(name: "bfgreet", value: "echo second-version")]))
        await h.wait("saved") { h.snapshot.workspace.aliases.first?.value == "echo second-version" }
        h.type(id, "clear\r")
        h.type(id, "bfgreet\r")
        #expect(await h.screenContains(id, "second-version"))

        // New shells get them from the start, including as real environment variables.
        let second = await h.shell(name: "second")
        h.type(second, "bfgreet; env | grep BF_LIVE\r")
        #expect(await h.screenContains(second, "second-version"))
        #expect(await h.screenContains(second, "BF_LIVE=live value with 'quotes' and $dollar"))
    }

    /// The prompt is already on screen and nothing is pressed first: the alias must work in
    /// the very next command typed, also when half of it was typed before the alias existed.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func aNewAliasWorksAtAPromptThatIsAlreadyShowing(shell: String) async throws {
        let h = try Harness(shell: shell)
        defer { h.cleanup() }
        let first = await h.shell(name: "first")
        let second = await h.shell(name: "second")
        h.type(first, "echo ready-$((1+1))\r")
        h.type(second, "echo ready-$((1+1))\r")
        #expect(await h.screenContains(first, "ready-2"))
        #expect(await h.screenContains(second, "ready-2"))
        await h.wait("both idle") { h.runtime(first)?.exitCode == 0 && h.runtime(second)?.exitCode == 0 }

        h.type(second, "bfn")
        h.client.send(.putAliases([AliasEntry(name: "bfnew", value: "echo new-alias-$((40+2))")]))
        h.client.send(.putEnv([EnvEntry(name: "BF_NOW", value: "now")]))
        await h.wait("saved") { h.snapshot.workspace.aliases.count == 1 && h.snapshot.workspace.env.count == 1 }
        h.type(first, "bfnew; echo \"[$BF_NOW]\"\r")
        h.type(second, "ew\r")
        #expect(await h.screenContains(first, "new-alias-42"))
        #expect(await h.screenContains(first, "[now]"))
        #expect(await h.screenContains(second, "new-alias-42"))

        // An edit to the alias reaches the idle prompts the same way.
        h.client.send(.putAliases([AliasEntry(name: "bfnew", value: "echo edited-$((40+3))")]))
        await h.wait("saved") { h.snapshot.workspace.aliases.first?.value.contains("edited") == true }
        h.type(first, "bfnew\r")
        #expect(await h.screenContains(first, "edited-43"))
    }

    @Test func contextScopedVariablesOnlyReachTheirContext() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let prod = WorkContext(name: "Hotfix prod")
        h.client.send(.putContext(prod))
        h.client.send(.putEnv([EnvEntry(name: "KUBECONFIG", value: "/k/dev"), EnvEntry(name: "KUBECONFIG", value: "/k/prod", contextID: prod.id),
                               EnvEntry(name: "ONLY_PROD", value: "yes", contextID: prod.id)]))
        h.client.send(.putAliases([AliasEntry(name: "where", value: "echo in-dev"), AliasEntry(name: "where", value: "echo in-prod", contextID: prod.id)]))
        await h.wait("context") { h.snapshot.workspace.contexts.count == 2 && h.snapshot.workspace.env.count == 3 }
        let dev = await h.shell(name: "dev")
        let hot = await h.shell(name: "hot", context: prod.id)
        h.type(dev, "where; echo \"K=$KUBECONFIG O=${ONLY_PROD:-unset} R=$SPLASHDOWN_CONTEXT\"\r")
        h.type(hot, "where; echo \"K=$KUBECONFIG O=${ONLY_PROD:-unset} R=$SPLASHDOWN_CONTEXT\"\r")
        #expect(await h.screenContains(dev, "in-dev"))
        #expect(await h.screenContains(dev, "K=/k/dev O=unset R=Main"))
        #expect(await h.screenContains(hot, "in-prod"))
        #expect(await h.screenContains(hot, "K=/k/prod O=yes R=Hotfix prod"))
    }

    @Test func resizeReachesTheProgram() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.client.send(.resize(id, cols: 91, rows: 27))
        h.type(id, "stty size\r")
        #expect(await h.screenContains(id, "27 91"))
        // Nonsense sizes are ignored.
        h.client.send(.resize(id, cols: 1, rows: 0))
        h.client.send(.resize(id, cols: 5000, rows: 10))
        h.client.send(.resize("no-such-session", cols: 91, rows: 27))
        h.type(id, "clear; stty size\r")
        #expect(await h.screenContains(id, "27 91"))
        // Sessions opened afterwards start at the last known size.
        let second = await h.shell(name: "second")
        h.type(second, "stty size\r")
        #expect(await h.screenContains(second, "27 91"))
    }

    @Test func largePasteArrivesComplete() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        let target = h.userHome + "/big.txt"
        // A raw-mode reader, like an editor, a shell line editor or an agent prompt.
        h.type(id, "stty -icanon -echo; head -c 200000 > \(target); stty sane; echo paste-$((1+1))-done\r")
        await h.wait("reader started", timeout: 10) { h.runtime(id)?.foregroundProcess == "head" }
        let line = String(repeating: "abcdefghij", count: 9) + "123456789\n" // 100 bytes
        let payload = String(repeating: line, count: 2000)                   // 200 kB
        h.type(id, payload)
        #expect(await h.screenContains(id, "paste-2-done", timeout: 15))
        let written = try Data(contentsOf: URL(fileURLWithPath: target))
        #expect(written.count == 200_000)
        #expect(written == Data(payload.utf8))
    }

    @Test func unicodeAndEmojiSurvive() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo 'héllo wörld 🚀 日本語 ✓' | sed 's/^/out:/'\r")
        #expect(await h.screenContains(id, "out:héllo wörld 🚀 日本語 ✓"))
        // Bytes reach programs intact, not just the screen.
        h.type(id, "clear; print -n 'ünï🚀' | wc -c | tr -d ' ' | sed 's/^/bytes=/'\r")
        #expect(await h.screenContains(id, "bytes=9"))
    }

    @Test func titleProgressAndBell() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "printf '\\e]0;deploy %s\\a' watch\r")
        await h.wait("title") { h.runtime(id)?.title == "deploy watch" }
        h.type(id, "printf '\\e]9;4;1;40\\a'\r")
        await h.wait("progress") { h.runtime(id)?.progress == 40 }
        h.type(id, "printf '\\e]9;4;0\\a'\r")
        await h.wait("progress cleared") { h.runtime(id)?.progress == nil }
        #expect(h.actions(id).isEmpty)

        h.type(id, "printf '\\a'\r")
        await h.wait("bell") { h.runtime(id)?.unread == true && h.events.contains { $0.0 == .bell && $0.1 == id } }
        h.client.send(.focus(id))
        await h.wait("seen") { h.runtime(id)?.unread == false }
        // While the user is looking at it a bell does not mark it unread.
        let before = h.events.filter { $0.0 == .bell }.count
        h.type(id, "printf '\\a'\r")
        await h.wait("second bell") { h.events.filter { $0.0 == .bell }.count > before }
        #expect(h.runtime(id)?.unread == false)
    }

    @Test func exitingAShellClosesItLikeATab() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let keep = await h.shell(name: "keep")
        let id = await h.shell(name: "bye")
        h.client.send(.putContext(WorkContext(id: h.contextID, name: "Main", layout: .split(axis: .horizontal, ratio: 0.5, first: .leaf(keep), second: .leaf(id)), focusedSessionID: id)))
        await h.wait("layout") { h.snapshot.workspace.contexts[0].layout?.sessionIDs == [keep, id] }
        // No need to wait out the 1.5 s in which a shell that dies stays visible: one the user exits
        // closes at once. (Staying visible: aShellThatFailsToStartStaysAndReturnRestartsIt.)
        h.type(id, "exit\r")
        await h.wait("removed") { h.snapshot.workspace.session(id) == nil && h.snapshot.runtimes[id] == nil }
        #expect(h.snapshot.workspace.contexts[0].layout == .leaf(keep))
        #expect(h.snapshot.workspace.contexts[0].focusedSessionID == keep)
        #expect(!FileManager.default.fileExists(atPath: h.paths.log(for: id).path))
        #expect(h.runtime(keep)?.runState == .running)
    }

    @Test func aShellThatFailsToStartStaysAndReturnRestartsIt() async throws {
        // A "shell" that fails the first time it is started and works the second time.
        let script = "/tmp/bf-shell-\(UUID().uuidString.prefix(8)).sh"
        try "#!/bin/sh\nif [ ! -f \"$HOME/started-once\" ]; then touch \"$HOME/started-once\"; echo boom-cannot-start; exit 3; fi\nexec /bin/sh\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        defer { try? FileManager.default.removeItem(atPath: script) }
        let h = try Harness(shell: script)
        defer { h.cleanup() }
        let spec = SessionSpec(contextID: h.contextID, kind: .shell, name: "quick")
        h.client.send(.putSession(spec, start: true))
        let id = spec.id
        h.client.send(.attach(id))
        // It is not closed like a shell the user exited: the error stays readable.
        await h.wait("exited") { h.runtime(id)?.runState == .exited && h.runtime(id)?.exitCode == 3 }
        #expect(await h.screenContains(id, "boom-cannot-start"))
        #expect(await h.screenContains(id, "[Process exited with code 3 — press Return to restart]"))
        h.type(id, "x")
        #expect(h.runtime(id)?.runState == .exited)
        h.type(id, "\r")
        await h.wait("restarted") { h.runtime(id)?.runState == .running && h.runtime(id)?.restartCount == 1 }
        #expect(await h.screenContains(id, "restarted"))
        h.type(id, "echo alive-$((1+1))-again\r")
        #expect(await h.screenContains(id, "alive-2-again"))
    }

    @Test func aShellTheUserExitsClosesWhateverItsStatus() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell(name: "leaving")
        h.type(id, "exit 3\r")
        await h.wait("closed") { h.snapshot.workspace.session(id) == nil }
        #expect(!FileManager.default.fileExists(atPath: h.paths.log(for: id).path))
    }

    @Test func bashGetsIntegrationToo() async throws {
        let h = try Harness(shell: "/bin/bash")
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo \"bash-${BASH_VERSION:+yes}-$((6*7))\"\r")
        #expect(await h.screenContains(id, "bash-yes-42"))
        h.type(id, "cd /usr/share && false\r")
        await h.wait("cwd") { h.runtime(id)?.cwd == "/usr/share" }
        await h.wait("exit code") { h.runtime(id)?.exitCode == 1 }
        h.client.send(.putAliases([AliasEntry(name: "bfb", value: "echo bash-alias-ok")]))
        await h.wait("saved") { h.snapshot.workspace.aliases.count == 1 }
        h.type(id, "true\r")
        await h.wait("prompt again") { h.runtime(id)?.exitCode == 0 }
        h.type(id, "bfb\r")
        #expect(await h.screenContains(id, "bash-alias-ok"))
        h.type(id, "clear; type claude | head -1\r")
        #expect(await h.screenContains(id, "claude is a function"))
        // A command session under bash.
        let svc = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "b", command: "echo from-bash-$0; sleep 30"))
        #expect(await h.screenContains(svc, "from-bash-/bin/bash"))
    }

    @Test func shellsWithoutIntegrationStillReportTheirDirectory() async throws {
        let h = try Harness(shell: "/bin/sh")
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .shell, name: "sh"))
        await h.prompt(id)
        h.type(id, "cd /usr/share; echo sh-$((1+1))\r")
        #expect(await h.screenContains(id, "sh-2"))
        await h.wait("cwd from the process", timeout: 4) { h.runtime(id)?.cwd == "/usr/share" }
    }

    @Test func usesTheShellFromSettings() async throws {
        let h = try Harness(shell: nil, config: "command = /bin/bash\n")
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo \"shell=$SHELL v=${BASH_VERSION:+bash}\"\r")
        #expect(await h.screenContains(id, "shell=/bin/bash v=bash"))
        #expect(h.on { $0.shellPath() } == "/bin/bash")
    }

    @Test func fallsBackToTheLoginShellWhenTheConfiguredOneIsMissing() async throws {
        let h = try Harness(shell: nil, config: "command = /no/such/shell\n")
        defer { h.cleanup() }
        #expect(h.on { $0.shellPath() } == ProcInfo.userShell())
    }

    @Test func reportsAShellThatCannotStart() async throws {
        let h = try Harness(shell: "/no/such/shell")
        defer { h.cleanup() }
        let spec = SessionSpec(contextID: h.contextID, kind: .shell, name: "broken")
        h.client.send(.putSession(spec, start: true))
        await h.wait("exit 127") { h.runtime(spec.id)?.runState == .exited && h.runtime(spec.id)?.exitCode == 127 }
        #expect(h.snapshot.workspace.session(spec.id) != nil)
    }
}
