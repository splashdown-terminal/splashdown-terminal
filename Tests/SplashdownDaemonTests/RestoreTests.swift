import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

@Suite struct RestoreTests {
    @Test func sessionsComeBackAfterTheServiceDies() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let shell = await first.shell(name: "work")
        first.type(shell, "cd /usr/share && echo before-reboot-$((40+2))\r")
        #expect(await first.screenContains(shell, "before-reboot-42"))
        await first.wait("cwd") { first.runtime(shell)?.cwd == "/usr/share" }
        let service = await first.open(SessionSpec(contextID: first.contextID, kind: .service, name: "api", command: "echo api-up; sleep 100", cwd: "/usr/lib"))
        #expect(await first.screenContains(service, "api-up"))
        let manual = await first.open(SessionSpec(contextID: first.contextID, kind: .service, name: "manual", command: "echo manual-up; sleep 100", autoStart: false))
        let halted = await first.open(SessionSpec(contextID: first.contextID, kind: .service, name: "halted", command: "sleep 100"))
        first.client.send(.stopSession(halted))
        await first.wait("halted") { first.runtime(halted)?.runState == .stopped }
        let never = SessionSpec(contextID: first.contextID, kind: .service, name: "never", command: "sleep 100", autoStart: false)
        first.client.send(.putSession(never, start: false))
        await first.wait("added") { first.runtime(never.id)?.runState == .stopped }
        // Leave a full-screen program running, as an editor or agent would be.
        let tui = await first.shell(name: "tui")
        first.type(tui, "printf '\\e[?1049h\\e[?1000h\\e[?2004hFULL%sSCREEN' ok; sleep 100\r")
        #expect(await first.screenContains(tui, "FULLokSCREEN"))
        first.stop()

        let second = try Harness(home: home)
        defer { second.cleanup() }
        await second.wait("shell back") { second.runtime(shell)?.runState == .running }
        #expect(second.runtime(shell)?.restored == true)
        #expect(second.runtime(shell)?.cwd == "/usr/share")
        second.client.send(.attach(shell))
        await second.wait("scrollback") { second.replay(shell).contains("before-reboot-42") }
        #expect(second.replay(shell).contains("restored"))
        second.type(shell, "pwd; echo after-$((1+1))\r")
        #expect(await second.screenContains(shell, "/usr/share"))
        #expect(await second.screenContains(shell, "after-2"))
        // Old output is still on screen above the divider.
        #expect(await second.screen(shell, lines: 200).contains { $0.contains("before-reboot-42") })

        await second.wait("service back") { second.runtime(service)?.runState == .running }
        #expect(second.runtime(service)?.cwd == "/usr/lib")
        second.client.send(.attach(service))
        await second.wait("service output") { second.output(service).contains("api-up") || second.replay(service).components(separatedBy: "api-up").count > 2 }
        // Not auto-started, and explicitly stopped, both stay down.
        #expect(second.runtime(manual)?.runState == .stopped)
        #expect(second.runtime(halted)?.runState == .stopped)
        #expect(second.runtime(never.id)?.runState == .stopped)
        // Stopped sessions still show their old output, and Return starts them.
        second.client.send(.attach(manual))
        await second.wait("saved log") { second.replay(manual).contains("manual-up") }
        second.type(manual, "x")
        second.type(manual, "\r")
        await second.wait("started by Return") { second.runtime(manual)?.runState == .running }

        // The full-screen program is gone; its modes must not leak into the fresh shell.
        await second.wait("tui shell back") { second.runtime(tui)?.runState == .running }
        second.type(tui, "echo normal-again\r")
        #expect(await second.screenContains(tui, "normal-again"))
        let rows = await second.screen(tui, lines: 200)
        #expect(!rows.contains { $0.contains("FULLokSCREEN") })
        let modes = second.on { $0.live[tui]!.engine.terminal.inputStateSnapshot() }
        #expect(!modes.isAlternateBuffer)
        #expect(modes.mouseMode == .off)
    }

    @Test func theLastPromptAndAnswerSurviveTheServiceDying() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let agent = await first.shell(name: "improvements")
        first.client.send(.hook(sessionID: agent, payload: Data(#"{"hook_event_name":"UserPromptSubmit","prompt":"Speed up login"}"#.utf8)))
        first.client.send(.hook(sessionID: agent, payload: Data(#"{"hook_event_name":"Stop","last_assistant_message":"Login is 300 ms faster."}"#.utf8)))
        await first.wait("brief") { first.runtime(agent)?.brief?.currentReply == "Login is 300 ms faster." }
        first.stop()

        let second = try Harness(home: home)
        defer { second.cleanup() }
        await second.wait("session back") { second.runtime(agent)?.runState == .running }
        #expect(second.runtime(agent)?.brief?.prompt == "Speed up login")
        #expect(second.runtime(agent)?.brief?.currentReply == "Login is 300 ms faster.")
    }

    @Test func restoredAndNewSessionsStartAtTheRightSize() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        // A window announces the size of a pane before the session exists.
        let spec = SessionSpec(contextID: first.contextID, kind: .shell, name: "sized")
        first.client.send(.resize(spec.id, cols: 71, rows: 19))
        let shell = await first.open(spec)
        first.type(shell, "stty size\r")
        #expect(await first.screenContains(shell, "19 71"))
        first.client.send(.resize(shell, cols: 65, rows: 21))
        await first.wait("size saved") {
            guard let data = try? Data(contentsOf: first.paths.runtimeFile),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sizes = object["size"] as? [String: [Int]] else { return false }
            return sizes[shell] == [65, 21]
        }
        first.stop()

        let second = try Harness(home: home)
        defer { second.cleanup() }
        await second.wait("shell back") { second.runtime(shell)?.runState == .running }
        // Nothing has resized it yet: the shell itself must already see the old size.
        second.type(shell, "stty size\r")
        #expect(await second.screenContains(shell, "21 65"))
    }

    @Test func stoppingEverythingKeepsSessionsDownNextTime() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let shell = await first.shell()
        first.type(shell, "echo kept-$((1+1))-output\r")
        #expect(await first.screenContains(shell, "kept-2-output"))
        first.stop(killSessions: true)

        let second = try Harness(home: home)
        #expect(second.on { $0.runtimes[shell]?.runState } == .stopped)
        #expect(second.on { $0.live[shell] == nil })
        second.client.send(.attach(shell))
        await second.wait("log") { second.replay(shell).contains("kept-2-output") }
        // One-shot: the flag is cleared, so the following start restores normally.
        second.client.send(.restartSession(shell))
        await second.wait("started") { second.runtime(shell)?.runState == .running }
        second.stop()
        let third = try Harness(home: home)
        defer { third.cleanup() }
        await third.wait("restored") { third.runtime(shell)?.runState == .running }
    }

    @Test func restoreCanBeSwitchedOff() async throws {
        let first = try Harness(config: "restore-sessions = false\n")
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let shell = await first.shell()
        first.stop()
        let second = try Harness(home: home)
        defer { second.cleanup() }
        #expect(second.on { $0.runtimes[shell]?.runState } == .stopped)
    }

    @Test func aDeletedFolderFallsBackToHome() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent("gone-soon").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let shell = await first.shell(cwd: folder)
        first.type(shell, "pwd\r")
        #expect(await first.screenContains(shell, "gone-soon"))
        first.stop()
        try FileManager.default.removeItem(atPath: folder)

        let second = try Harness(home: home)
        defer { second.cleanup() }
        await second.wait("back") { second.runtime(shell)?.runState == .running }
        #expect(await second.screenContains(shell, "no longer exists; starting in"))
        second.type(shell, "echo here-${PWD:t}-$((1+1))\r")
        #expect(await second.screenContains(shell, "here-userhome-2"))
        let expected = URL(fileURLWithPath: second.userHome).resolvingSymlinksInPath().path
        await second.wait("cwd") { second.runtime(shell)?.cwd.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == expected }
    }

    @Test func workspaceSurvivesWithOrderContextsTodosAndAliases() async throws {
        let first = try Harness()
        let home = first.home
        defer { try? FileManager.default.removeItem(at: home) }
        let a = SessionSpec(contextID: first.contextID, kind: .service, name: "a", command: "sleep 100", autoStart: false)
        let b = SessionSpec(contextID: first.contextID, kind: .service, name: "b", command: "sleep 100", autoStart: false)
        let extra = WorkContext(name: "Hotfix", colorTag: "ember", rootDirectory: "/usr/share")
        first.client.send(.putSession(a, start: false))
        first.client.send(.putSession(b, start: false))
        first.client.send(.putContext(extra))
        first.client.send(.reorder(sessions: [b.id, a.id], contexts: [extra.id]))
        first.client.send(.setActiveContext(extra.id))
        first.client.send(.putTodos([TodoItem(title: "ship it", priority: .high)]))
        first.client.send(.putAliases([AliasEntry(name: "k", value: "kubectl")]))
        first.client.send(.putEnv([EnvEntry(name: "REGION", value: "eu-north-1", contextID: extra.id)]))
        await first.wait("applied") { first.snapshot.workspace.env.count == 1 }
        first.stop()

        let second = try Harness(home: home)
        defer { second.cleanup() }
        await second.wait("loaded") { second.snapshot.workspace.sessions.count == 2 }
        let ws = second.snapshot.workspace
        #expect(ws.sessions.map(\.name) == ["b", "a"])
        #expect(ws.contexts.map(\.name) == ["Hotfix", "Main"])
        #expect(ws.activeContextID == extra.id)
        #expect(ws.todos.map(\.title) == ["ship it"])
        #expect(ws.aliases.map(\.name) == ["k"])
        // A shell in the restored context starts in its folder with its variables.
        let id = await second.shell(context: extra.id)
        second.type(id, "echo \"$PWD $REGION\"\r")
        #expect(await second.screenContains(id, "/usr/share eu-north-1"))
    }
}
