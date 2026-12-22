import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Updating the service in place: a real `splashdownctl daemon` process replaces itself and the
/// programs in its sessions never notice.
@Suite struct HandoffTests {
    /// A client of a service that runs as its own process.
    final class Remote: @unchecked Sendable {
        let paths: SplashdownPaths
        private let lock = NSLock()
        private var _snapshot = Snapshot()
        private var _text: [ID: Data] = [:]
        private var _builds: [String?] = []
        private var _errors = 0
        private(set) var client: DaemonClient!

        init(paths: SplashdownPaths) { self.paths = paths }

        var snapshot: Snapshot { lock.withLock { _snapshot } }
        var welcomes: Int { lock.withLock { _builds.count } }
        func seen(_ id: ID) -> String { lock.withLock { String(decoding: _text[id] ?? Data(), as: UTF8.self) } }

        func connect() throws {
            let c = try #require(DaemonClient(socketPath: paths.socket, callbackQueue: DispatchQueue(label: "handoff.client")))
            c.onSnapshot = { [weak self] s in self?.lock.withLock { self?._snapshot = s } }
            c.onOutput = { [weak self] id, data, _ in self?.lock.withLock { self?._text[id, default: Data()].append(data) } }
            c.onWelcomeBuild = { [weak self] _, build in self?.lock.withLock { self?._builds.append(build) } }
            client = c
            c.start(clientName: "test")
        }

        func wait(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            Issue.record("Timed out waiting for \(what)")
            return false
        }
    }

    @Test func sessionsKeepRunningWhileTheServiceReplacesItself() async throws {
        let home = URL(fileURLWithPath: "/tmp/bfh-\(UUID().uuidString.prefix(8))")
        let userHome = home.appendingPathComponent("userhome")
        try FileManager.default.createDirectory(at: userHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = SplashdownPaths(home: home.appendingPathComponent("state"))
        // The service runs from a copy of the CLI, so the test can put a "new version" in its place.
        let ctl = home.appendingPathComponent("splashdownctl")
        try FileManager.default.copyItem(atPath: Harness.ctlPath, toPath: ctl.path)

        let service = Process()
        service.executableURL = ctl
        service.arguments = ["daemon"]
        service.environment = ["HOME": userHome.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "SHELL": "/bin/zsh",
                               "USER": NSUserName(), "SPLASHDOWN_HOME": paths.home.path,
                               "SPLASHDOWN_SECRETS_FILE": home.appendingPathComponent("secrets.json").path,
                               // Ends with the test run even if the runner is killed before the defers run.
                               "SPLASHDOWN_EXIT_WITH_PID": String(getpid())]
        service.standardOutput = FileHandle.nullDevice
        service.standardError = FileHandle.nullDevice
        try service.run()
        let servicePID = service.processIdentifier
        defer { kill(servicePID, SIGTERM) }

        let remote = Remote(paths: paths)
        var up = false
        for _ in 0..<500 where !up {
            if let fd = UnixSocket.connect(paths.socket) { close(fd); up = true } else { usleep(20_000) }
        }
        try #require(up)
        try remote.connect()
        _ = await remote.wait("first snapshot") { !remote.snapshot.workspace.contexts.isEmpty }
        let context = remote.snapshot.workspace.contexts[0].id

        let shell = SessionSpec(contextID: context, kind: .shell, name: "keep")
        remote.client.send(.putSession(shell, start: true))
        _ = await remote.wait("shell running") { remote.snapshot.runtimes[shell.id]?.runState == .running }
        remote.client.send(.attach(shell.id))
        _ = await remote.wait("prompt") { remote.seen(shell.id).contains("133;A") }
        // Something only this very shell process knows: a variable that was never exported or saved.
        remote.client.sendInput(shell.id, Data("MARK=still-$((20+3)); cd /usr/share; echo pid-$$-set\r".utf8))
        _ = await remote.wait("shell answered") { remote.seen(shell.id).range(of: "pid-[0-9]+-set", options: .regularExpression) != nil }
        let shellPID = try #require(remote.snapshot.runtimes[shell.id]?.pid)
        #expect(remote.seen(shell.id).contains("pid-\(shellPID)-set"))
        _ = await remote.wait("cwd") { remote.snapshot.runtimes[shell.id]?.cwd == "/usr/share" }
        // A full-screen program, as an editor or agent would be, and a service that has already ended.
        let tui = SessionSpec(contextID: context, kind: .service, name: "tui", command: "printf '\\033[?1049hFULL%sSCREEN' ok; exec sleep 300")
        remote.client.send(.putSession(tui, start: true))
        let done = SessionSpec(contextID: context, kind: .service, name: "done", command: "exit 3")
        remote.client.send(.putSession(done, start: true))
        _ = await remote.wait("services settled") {
            remote.snapshot.runtimes[tui.id]?.runState == .running && remote.snapshot.runtimes[done.id]?.exitCode == 3
        }
        let tuiPID = try #require(remote.snapshot.runtimes[tui.id]?.pid)
        let before = try #require(BuildIdentity.of(path: ctl.path))

        // "Install" a new version (same program, new file) and tell the service to hand over to it.
        try FileManager.default.removeItem(at: ctl)
        try FileManager.default.copyItem(atPath: Harness.ctlPath, toPath: ctl.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: ctl.path)
        let after = try #require(BuildIdentity.of(path: ctl.path))
        #expect(before != after)
        var dropped = false
        remote.client.onDisconnect = { dropped = true }
        remote.client.send(.handoff(ctlPath: ctl.path))
        _ = await remote.wait("old service gone") { dropped }

        // The same process is now the new service, on the same socket, with the same sessions.
        let again = Remote(paths: paths)
        try again.connect()
        _ = await again.wait("snapshot from the new service") { again.snapshot.runtimes[shell.id]?.runState == .running }
        #expect(kill(servicePID, 0) == 0)
        #expect(again.snapshot.runtimes[shell.id]?.pid == shellPID)
        #expect(again.snapshot.runtimes[shell.id]?.cwd == "/usr/share")
        #expect(again.snapshot.runtimes[tui.id]?.pid == tuiPID)
        #expect(again.snapshot.runtimes[tui.id]?.runState == .running)
        #expect(again.snapshot.runtimes[done.id]?.runState == .exited)
        #expect(again.snapshot.runtimes[done.id]?.exitCode == 3)
        #expect(kill(shellPID, 0) == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.handoffFile.path))

        // Scrollback is there, nothing says "restored", and the shell still holds its variable.
        again.client.send(.attach(shell.id))
        _ = await again.wait("scrollback") { again.seen(shell.id).contains("pid-\(shellPID)-set") }
        #expect(!again.seen(shell.id).contains("restored"))
        again.client.sendInput(shell.id, Data("echo $MARK-$$-$PWD\r".utf8))
        _ = await again.wait("same shell answers") { again.seen(shell.id).contains("still-23-\(shellPID)-/usr/share") }
        again.client.send(.attach(tui.id))
        _ = await again.wait("full screen kept") { again.seen(tui.id).contains("FULLokSCREEN") }

        // A session that ends after the handover is noticed by the new service.
        again.client.sendInput(shell.id, Data("exit\r".utf8))
        _ = await again.wait("shell closed") { again.snapshot.workspace.sessions.contains { $0.id == tui.id } && !again.snapshot.workspace.sessions.contains { $0.id == shell.id } }
        // And a second handover works from a service that was itself handed over.
        var droppedAgain = false
        again.client.onDisconnect = { droppedAgain = true }
        again.client.send(.handoff(ctlPath: ctl.path))
        _ = await again.wait("second handover") { droppedAgain }
        let third = Remote(paths: paths)
        try third.connect()
        _ = await third.wait("third snapshot") { third.snapshot.runtimes[tui.id]?.runState == .running }
        #expect(third.snapshot.runtimes[tui.id]?.pid == tuiPID)

        third.client.send(.shutdown(killSessions: true))
        third.client.flush()
        _ = await third.wait("service stopped") { kill(servicePID, 0) != 0 || waitpid(servicePID, nil, WNOHANG) == servicePID }
    }

    /// What install.sh, Homebrew and update-local.sh do: the whole folder is swapped under the running service,
    /// then the new `splashdownctl` is asked to reload.
    @Test func theInstalledToolReloadsTheServiceAfterItsFolderWasReplaced() async throws {
        let home = URL(fileURLWithPath: "/tmp/bfr-\(UUID().uuidString.prefix(8))"), fm = FileManager.default
        let bin = home.appendingPathComponent("bin"), other = home.appendingPathComponent("other")
        let ctl = bin.appendingPathComponent("splashdownctl"), stranger = other.appendingPathComponent("splashdownctl")
        for folder in [bin, other, home.appendingPathComponent("userhome")] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: home) }
        for file in [ctl, stranger] { try fm.copyItem(atPath: Harness.ctlPath, toPath: file.path) }
        let paths = SplashdownPaths(home: home.appendingPathComponent("state"))
        let environment = ["HOME": home.appendingPathComponent("userhome").path, "PATH": "/usr/bin:/bin", "SPLASHDOWN_HOME": paths.home.path,
                           "SPLASHDOWN_SECRETS_FILE": home.appendingPathComponent("secrets.json").path, "SPLASHDOWN_EXIT_WITH_PID": String(getpid())]
        let service = Process()
        service.executableURL = ctl
        service.arguments = ["daemon"]
        service.environment = environment
        service.standardOutput = FileHandle.nullDevice
        service.standardError = FileHandle.nullDevice
        try service.run()
        let pid = service.processIdentifier
        defer { kill(pid, SIGTERM) }
        for _ in 0..<500 { if let fd = UnixSocket.connect(paths.socket) { close(fd); break } else { usleep(20_000) } }

        // Swapped as the installer does it, and the old one gone.
        let new = home.appendingPathComponent("bin.new"), old = home.appendingPathComponent("bin.old")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try fm.copyItem(atPath: Harness.ctlPath, toPath: new.appendingPathComponent("splashdownctl").path)
        try fm.moveItem(at: bin, to: old)
        try fm.moveItem(at: new, to: bin)
        try fm.removeItem(at: old)
        let build = try #require(BuildIdentity.of(path: ctl.path))

        // The same tool from another folder may not have the sessions handed to it.
        #expect(try AccessTests.run(stranger.path, ["reload"], env: environment).status != 0)
        #expect(try AccessTests.run(stranger.path, ["reload", ctl.path], env: environment).status != 0)
        let link = home.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: ctl)
        #expect(try AccessTests.run(link.path, ["reload"], env: environment).status == 0)

        final class Seen: @unchecked Sendable { let lock = NSLock(); var build: String? }
        let seen = Seen()
        let client = try #require(DaemonClient(socketPath: paths.socket, callbackQueue: DispatchQueue(label: "reload.client")))
        client.onWelcomeBuild = { _, running in seen.lock.withLock { seen.build = running } }
        client.start(clientName: "test")
        for _ in 0..<500 where seen.lock.withLock({ seen.build == nil }) { usleep(20_000) }
        #expect(seen.lock.withLock { seen.build } == build)
        #expect(kill(pid, 0) == 0) // the same process, now the new program
        client.send(.shutdown(killSessions: true))
        client.flush()
        service.waitForExit()
    }

    @Test func aHandoverToNothingLeavesTheServiceRunning() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let shell = await h.shell(name: "stay")
        h.client.send(.handoff(ctlPath: "/nonexistent/splashdownctl"))
        var answered = false
        h.client.ping { answered = true }
        await h.wait("still answering") { answered }
        h.type(shell, "echo alive-$((3+4))\r")
        #expect(await h.screenContains(shell, "alive-7"))
        #expect(!FileManager.default.fileExists(atPath: h.paths.handoffFile.path))
    }
}
