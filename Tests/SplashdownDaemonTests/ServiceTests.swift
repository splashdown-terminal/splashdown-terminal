import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

@Suite struct ServiceTests {
    @Test func failedServiceShowsExitCodeAndReturnRestartsIt() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let spec = SessionSpec(contextID: h.contextID, kind: .service, name: "api", command: "echo boot-$((1+1)); echo fatal: port in use; exit 3", cwd: "/usr/share")
        h.client.send(.putSession(spec, start: true))
        h.client.send(.attach(spec.id))
        let id = spec.id
        await h.wait("exited") { h.runtime(id)?.runState == .exited }
        #expect(h.runtime(id)?.exitCode == 3)
        #expect(h.runtime(id)?.cwd == "/usr/share")
        #expect(await h.screenContains(id, "boot-2"))
        #expect(await h.screenContains(id, "[Process exited with code 3 — press Return to restart]"))
        await h.wait("action") { h.actions(id).contains { $0.kind == .failed } }
        let action = try #require(h.actions(id).first)
        #expect(action.title == "api stopped (exit 3)")
        #expect(action.detail.contains("fatal: port in use"))
        #expect(action.options == [ActionOption(label: "Restart", keys: "\r")])
        #expect(h.events.contains { $0.0 == .serviceFailed && $0.1 == id && $0.3 == "Exit code 3" })
        // Looking at it does not clear a failure.
        h.client.send(.focus(id))
        h.client.send(.dismissAllActions)
        await h.wait("round trip") { h.runtime(id) != nil }
        #expect(h.actions(id).count == 1)

        h.type(id, "\r")
        await h.wait("ran again") { h.runtime(id)?.restartCount == 1 && h.runtime(id)?.runState == .exited }
        #expect(h.output(id).contains("restarted"))
        h.client.send(.dismissAction(h.actions(id)[0].id))
        await h.wait("dismissed") { h.actions(id).isEmpty }
    }

    @Test func cleanExitIsNotAFailure() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let spec = SessionSpec(contextID: h.contextID, kind: .service, name: "migrate", command: "echo migrated")
        h.client.send(.putSession(spec, start: true))
        await h.wait("exited") { h.runtime(spec.id)?.runState == .exited && h.runtime(spec.id)?.exitCode == 0 }
        #expect(h.actions(spec.id).isEmpty)
        #expect(h.runtime(spec.id)?.commandRunning == false)
    }

    @Test func autoRestartBringsACrashedServiceBack() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let counter = h.userHome + "/runs"
        let spec = SessionSpec(contextID: h.contextID, kind: .service, name: "flaky", command: "echo run >> \(counter); exit 1", autoRestart: true)
        h.client.send(.putSession(spec, start: true))
        h.client.send(.attach(spec.id))
        let id = spec.id
        await h.wait("first crash") { h.output(id).contains("Restarting in 1s") }
        await h.wait("second run", timeout: 6) { (h.runtime(id)?.restartCount ?? 0) >= 1 }
        await h.wait("backoff grows", timeout: 6) { h.output(id).contains("Restarting in 2s") }
        // Stopping cancels the pending restart.
        h.client.send(.stopSession(id))
        await h.wait("stopped") { h.runtime(id)?.runState == .stopped }
        let runs = try String(contentsOfFile: counter, encoding: .utf8).split(separator: "\n").count
        #expect(runs == 2)
        #expect(h.on { $0.live[id]?.restartWork?.isCancelled } == true)
    }

    @Test func stopRestartAndDelete() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "worker", command: "echo up; sleep 100"))
        #expect(await h.screenContains(id, "up"))
        let firstPid = try #require(h.runtime(id)?.pid)
        #expect(ProcInfo.isAlive(firstPid))
        #expect(h.runtime(id)?.commandRunning == true)
        #expect(h.runtime(id)?.lastCommand == "echo up; sleep 100")

        h.client.send(.restartSession(id))
        await h.wait("new process") { h.runtime(id)?.runState == .running && h.runtime(id)?.pid != firstPid && h.runtime(id)?.restartCount == 1 }
        await h.wait("old one gone") { !ProcInfo.isAlive(firstPid) }
        let secondPid = try #require(h.runtime(id)?.pid)

        h.client.send(.stopSession(id))
        await h.wait("stopped") { h.runtime(id)?.runState == .stopped }
        #expect(await h.screenContains(id, "[Stopped]"))
        #expect(h.actions(id).isEmpty)
        await h.wait("killed") { !ProcInfo.isAlive(secondPid) }
        // Stopping something already stopped is harmless; unknown ids are ignored.
        h.client.send(.stopSession(id))
        h.client.send(.stopSession("nope"))
        h.client.send(.restartSession("nope"))
        h.client.send(.restartSession(id))
        await h.wait("running again") { h.runtime(id)?.runState == .running }
        let thirdPid = try #require(h.runtime(id)?.pid)

        h.client.send(.deleteSession(id))
        await h.wait("deleted") { h.snapshot.workspace.session(id) == nil }
        await h.wait("process gone") { !ProcInfo.isAlive(thirdPid) }
        #expect(!FileManager.default.fileExists(atPath: h.paths.log(for: id).path))
    }

    @Test func aProcessThatIgnoresHangupIsKilled() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "stubborn", command: "trap '' HUP; echo armed; exec sleep 100"))
        #expect(await h.screenContains(id, "armed"))
        let pid = try #require(h.runtime(id)?.pid)
        h.client.send(.stopSession(id))
        await h.wait("force killed", timeout: 5) { h.runtime(id)?.runState == .stopped && !ProcInfo.isAlive(pid) }
    }

    @Test func deletingAStubbornSessionStillEndsItsProcess() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "stubborn", command: "trap '' HUP; echo armed; exec sleep 100"))
        #expect(await h.screenContains(id, "armed"))
        let pid = try #require(h.runtime(id)?.pid)
        h.client.send(.deleteSession(id))
        await h.wait("deleted") { h.snapshot.workspace.session(id) == nil }
        await h.wait("killed and collected", timeout: 5) { !ProcInfo.isAlive(pid) }
    }

    @Test func detectsAnnouncedPortAndChecksHealth() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let port = Harness.freePort()
        let closed = Harness.freePort()
        let web = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "web",
                                           command: "echo Local: http://localhost:\(port)/; exec /usr/bin/nc -lk 127.0.0.1 \(port)"))
        let forward = await h.open(SessionSpec(contextID: h.contextID, kind: .portForward, name: "pf", command: "sleep 100", port: closed))
        await h.wait("port found", timeout: 5) { h.runtime(web)?.detectedPort == port }
        await h.wait("healthy", timeout: 5) { h.runtime(web)?.portOpen == true }
        await h.wait("unhealthy", timeout: 5) { h.runtime(forward)?.portOpen == false }
        #expect(h.runtime(forward)?.detectedPort == nil)
        h.client.send(.stopSession(web))
        await h.wait("down") { h.runtime(web)?.runState == .stopped }
        #expect(h.runtime(web)?.portOpen == nil)
        h.client.send(.stopSession(forward))
        await h.wait("down") { h.runtime(forward)?.runState == .stopped && h.runtime(forward)?.portOpen == false }
    }

    @Test func portPatterns() {
        #expect(SessionHost.detectPort(["nothing here", "➜  Local:   http://localhost:5173/"]) == 5173)
        #expect(SessionHost.detectPort(["Forwarding from 127.0.0.1:8080 -> 80"]) == 8080)
        #expect(SessionHost.detectPort(["Listening on 0.0.0.0:3000", "and [::1]:4000"]) == 3000)
        #expect(SessionHost.detectPort(["listening on [::]:9229"]) == 9229)
        #expect(SessionHost.detectPort(["localhost:99999", "localhost:7"]) == nil)
        #expect(SessionHost.detectPort([]) == nil)
    }

    @Test func aReportedFolderIsCheckedAgainstTheRealOne() {
        func folder(_ reported: String, _ real: String?) -> String? { SessionHost.folder(reported: reported, real: real) }
        // The report says through which link the user went there.
        #expect(folder("file://any-name/tmp", "/private/tmp") == "/tmp")
        #expect(folder("file://any-name/usr/lib", "/usr/share") == "/usr/share")
        #expect(folder("file:///usr/lib", "/usr/share") == "/usr/share" && folder("nonsense", "/usr/share") == "/usr/share")
        // Without the real one, only a report in this Mac's name counts.
        #expect(folder("file://\(TerminalLinks.localHostName())/Users/me/my%20repo", nil) == "/Users/me/my repo")
        #expect(folder("file://some-other-computer/Users/me", nil) == nil && folder("file:///Users/me", nil) == nil)
        #expect(folder("/plain/path", nil) == nil && folder("file://hostonly", nil) == nil)
    }

    @Test func commandFinishedShowsUpForUnwatchedSessions() async throws {
        let h = try Harness(config: "notify-on-command-finish-after = 0\n")
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "true\r")
        await h.wait("finished item") { h.actions(id).contains { $0.kind == .commandFinished && $0.title == "Finished: true" } }
        #expect(h.actions(id).first?.detail == "Took 0s")
        #expect(h.runtime(id)?.unread == true)
        #expect(h.events.contains { $0.0 == .commandFinished && $0.1 == id })
        h.type(id, "sh -c 'exit 2'\r")
        await h.wait("failed item") { h.actions(id).contains { $0.title == "Failed (exit 2): sh -c 'exit 2'" } }
        #expect(h.actions(id).count == 1)
        // Looking at the session clears it, and nothing is added while it is watched.
        h.client.send(.focus(id))
        await h.wait("cleared") { h.actions(id).isEmpty && h.runtime(id)?.unread == false }
        h.type(id, "false\r")
        await h.wait("ran") { h.runtime(id)?.lastCommand == "false" && h.runtime(id)?.commandRunning == false }
        #expect(h.actions(id).isEmpty)
        // Looking away again.
        h.client.send(.focus(nil))
        h.type(id, "echo again\r")
        await h.wait("item") { h.actions(id).contains { $0.title == "Finished: echo again" } }
    }

    @Test func commandFinishedModes() async throws {
        let always = try Harness(config: "notify-on-command-finish = always\nnotify-on-command-finish-after = 0\n")
        defer { always.cleanup() }
        let a = await always.shell()
        always.client.send(.focus(a))
        always.type(a, "true\r")
        await always.wait("item even when watched") { always.actions(a).contains { $0.kind == .commandFinished } }

        let never = try Harness(config: "notify-on-command-finish = never\nnotify-on-command-finish-after = 0\n")
        defer { never.cleanup() }
        let n = await never.shell()
        never.type(n, "true\r")
        await never.wait("ran") { never.runtime(n)?.lastCommand == "true" && never.runtime(n)?.commandRunning == false }
        #expect(never.actions(n).isEmpty)

        // Default threshold is 10 s, so quick commands stay quiet.
        let normal = try Harness()
        defer { normal.cleanup() }
        let q = await normal.shell()
        normal.type(q, "true\r")
        await normal.wait("ran") { normal.runtime(q)?.lastCommand == "true" && normal.runtime(q)?.commandRunning == false }
        #expect(normal.actions(q).isEmpty)
        // Settings edited while running are picked up.
        try "notify-on-command-finish-after = 0\n".write(to: normal.paths.configFile, atomically: true, encoding: .utf8)
        await normal.wait("reloaded", timeout: 4) { normal.on { $0.settings.notifyAfterSeconds } == 0 }
        normal.type(q, "true\r")
        await normal.wait("item") { normal.actions(q).contains { $0.kind == .commandFinished } }
    }

    @Test func notificationsFromPrograms() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "printf '\\e]9;Build done\\a'\r")
        await h.wait("osc 9") { h.actions(id).contains { $0.kind == .notification && $0.title == "Build done" && $0.detail.isEmpty } }
        #expect(h.runtime(id)?.unread == true)
        h.type(id, "printf '\\e]777;notify;Deploy;All pods ready\\a'\r")
        await h.wait("osc 777") { h.actions(id).contains { $0.title == "Deploy" && $0.detail == "All pods ready" } }
        #expect(h.actions(id).count == 1)
        #expect(h.events.filter { $0.0 == .notification && $0.2 == "Deploy" }.count == 1)
        h.type(id, "printf '\\e]99;i=1:d=0;Kitty says hi\\e\\\\'\r")
        await h.wait("osc 99") { h.actions(id).contains { $0.title == "Kitty says hi" } }
        h.type(id, "\"$SPLASHDOWN_CTL\" notify 'From the CLI' tests passed\r")
        await h.wait("cli") { h.actions(id).contains { $0.title == "From the CLI" && $0.detail == "tests passed" } }

        // While watched, the event still goes out but nothing piles up in the list.
        h.client.send(.focus(id))
        await h.wait("cleared") { h.actions(id).isEmpty }
        h.type(id, "printf '\\e]9;Watched\\a'\r")
        await h.wait("event") { h.events.contains { $0.0 == .notification && $0.3 == "Watched" } }
        #expect(h.actions(id).isEmpty)

        // Without a session, and with nothing to say.
        h.client.send(.notify(sessionID: nil, title: "Global\u{07}", body: "note"))
        h.client.send(.notify(sessionID: "unknown", title: "", body: ""))
        await h.wait("global") { h.events.contains { $0.0 == .notification && $0.1 == nil && $0.2 == "Global" } }
        #expect(!h.events.contains { $0.1 == "unknown" })
    }
}
