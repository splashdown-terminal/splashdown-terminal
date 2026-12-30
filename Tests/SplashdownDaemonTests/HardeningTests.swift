import SplashdownCore
@testable import SplashdownDaemonKit
import Darwin
import Foundation
import Testing

/// What a client sends cannot take the service down or reach outside its own files.
@Suite struct HardeningTests {
    @Test func negativeOrHugeCountsFromAClientAreHarmless() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo hardening-marker\r")
        #expect(await h.screenContains(id, "hardening-marker"))
        #expect(await h.screen(id, lines: -5).isEmpty)
        #expect(await h.screen(id, lines: Int.min).isEmpty)
        #expect(await h.screen(id, lines: Int.max).contains { $0.contains("hardening-marker") })
        let none = await withCheckedContinuation { c in h.client.searchOutput("hardening-marker", limit: -1) { c.resume(returning: $0) } }
        #expect(none.isEmpty)
        let some = await withCheckedContinuation { c in h.client.searchOutput("hardening-marker", limit: Int.max) { c.resume(returning: $0) } }
        #expect(!some.isEmpty)
        // Still serving.
        await withCheckedContinuation { c in h.client.ping { c.resume() } }

        let engine = TermEngine(cols: 20, rows: 5, scrollback: 10)
        _ = engine.feed(Array("one\r\ntwo\r\n".utf8))
        #expect(engine.screenRows(last: -1).isEmpty)
        #expect(engine.screenRows(last: 1) == ["two"])
        #expect(!engine.rows(scrollback: -3).isEmpty)
    }

    @Test func idsThatAreNotPlainNamesAreRefused() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        #expect(SessionHost.isSafeID(UUID().uuidString))
        #expect(SessionHost.isSafeID("abc_DEF-123"))
        for bad in ["", "../evil", "a/b", "a.b", "x y", "é", String(repeating: "a", count: 129)] {
            #expect(!SessionHost.isSafeID(bad), "\(bad)")
        }
        let context = h.contextID
        let probe = Harness.Probe()
        let badSession = SessionSpec(id: "../../escaped", contextID: context, kind: .shell, name: "bad")
        let badContext = WorkContext(id: "../outside", name: "Bad")
        h.on { host in
            host.handle(.putSession(badSession, start: true), from: probe)
            host.handle(.putContext(badContext), from: probe)
            host.handle(.deleteSession("../../victim"), from: probe)
        }
        let errors = probe.messages.compactMap { message -> String? in
            if case .error(let text) = message { return text }
            return nil
        }
        #expect(errors == ["Invalid session id", "Invalid context id"])
        h.on { host in
            #expect(host.workspace.session(badSession.id) == nil)
            #expect(host.workspace.context(badContext.id) == nil)
            #expect(host.live[badSession.id] == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: h.paths.log(for: badSession.id).path))
        #expect(!FileManager.default.fileExists(atPath: h.paths.varsFile(context: badContext.id).path))
        // Reading a log by a crafted id gives nothing.
        #expect(h.on { $0.savedLog("../workspace") }.isEmpty)
    }

    @Test func stateAndScrollbackArePrivate() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        func mode(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int }
        #expect(mode(h.paths.home.path) == 0o700)
        #expect(mode(h.paths.logsDir.path) == 0o700)
        #expect(mode(h.paths.log(for: id).path) == 0o600)
    }

    @Test func listeningRefusesToReplaceSomethingThatIsNotASocket() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-l-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("file.sock")
        try "keep me".write(to: file, atomically: true, encoding: .utf8)
        #expect(UnixSocket.listen(file.path) == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep me")
        // A stale socket is replaced.
        let path = dir.appendingPathComponent("s.sock").path
        let first = try #require(UnixSocket.listen(path))
        close(first)
        let second = try #require(UnixSocket.listen(path))
        defer { close(second) }
        #expect((try FileManager.default.attributesOfItem(atPath: path))[.posixPermissions] as? Int == 0o600)
    }

    @Test func aClientThatStopsReadingIsCutOffInsteadOfQueuingForever() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { close(pair[1]) }
        var one: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let client = SocketClient(fd: pair[0], maxQueuedBytes: 1 << 20)
        let overflowed = NSLock()
        var called = 0
        client.onOverflow = { overflowed.withLock { called += 1 } }
        let chunk = Frame.output(session: "s", data: Data(repeating: 0x41, count: 300_000))
        for _ in 0..<20 { client.deliver(chunk) }
        #expect(client.isClosed)
        #expect(overflowed.withLock { called } == 1)
        // The blocked write is woken, and the descriptor is released only after it.
        client.writeQueue.sync {}
        client.closeWhenIdle()
        client.writeQueue.sync {}
        #expect(client.descriptor.isReleased)
        // The peer sees the connection end (after whatever made it into the buffer).
        _ = fcntl(pair[1], F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var n = 0
        repeat { n = read(pair[1], &buffer, buffer.count) } while n > 0
        #expect(n == 0)
    }

    @Test func anUpdateWithoutAPublishedChecksumIsRefused() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-u-\(UUID().uuidString.prefix(8))")
        let macOS = dir.appendingPathComponent("Apps/Splashdown.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let feed = dir.appendingPathComponent("release.json")
        try #"{"tag_name":"v99.0.0","assets":[{"name":"Splashdown-99.0.0.dmg","browser_download_url":"file:///nonexistent/Splashdown-99.0.0.dmg"}]}"#
            .write(to: feed, atomically: true, encoding: .utf8)
        let outcome = Updater.run(executable: macOS.appendingPathComponent("Splashdown"), currentVersion: "1.0.0",
                                  environment: ["SPLASHDOWN_UPDATE_FEED": feed.path, "PATH": "/usr/bin:/bin",
                                                "SPLASHDOWN_HOME": dir.appendingPathComponent("state").path]) { _ in }
        guard case .failed(let message) = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        #expect(message.contains("checksum"))
    }

    /// Variables meant for tests never redirect the user's own updates or secrets.
    @Test func testOverridesNeedAHomeOfTheirOwn() {
        let real = SplashdownPaths(environment: ["HOME": NSHomeDirectory()])
        #expect(Updater.feedOverride(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json"]) == nil)
        #expect(Updater.feedOverride(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json", "SPLASHDOWN_HOME": real.home.path]) == nil)
        #expect(Updater.feedOverride(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json", "SPLASHDOWN_HOME": "/tmp/bf-own"]) == "/tmp/feed.json")
        #expect(SessionHost.secretStore(paths: real, environment: ["SPLASHDOWN_SECRETS_FILE": "/tmp/s.json"]) is KeychainSecretStore)
        #expect(SessionHost.secretStore(paths: SplashdownPaths(home: URL(fileURLWithPath: "/tmp/bf-own")),
                                        environment: ["SPLASHDOWN_SECRETS_FILE": "/tmp/s.json"]) is FileSecretStore)
    }

    /// Splashdown Dev's folder is the user's own as well, and a build being tried out leaves ~/.zshrc alone.
    @Test func splashdownDevHasNoStandInsAndLeavesTheZshrcAlone() {
        let dev = SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .dev)
        let release = SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .release)
        let own = SplashdownPaths(home: URL(fileURLWithPath: "/tmp/bf-own"))
        let env = ["SPLASHDOWN_ZSHRC": "/tmp/zshrc", "SPLASHDOWN_SECRETS_FILE": "/tmp/s.json"]
        #expect(Updater.feedOverride(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json", "SPLASHDOWN_HOME": dev.home.path]) == nil)
        #expect(SessionHost.secretStore(paths: dev, environment: env) is KeychainSecretStore)
        #expect(SessionHost.standInZshrc(paths: dev, environment: env) == nil)
        #expect(SessionHost.standInZshrc(paths: release, environment: env) == nil)
        #expect(SessionHost.standInZshrc(paths: own, environment: env)?.path == "/tmp/zshrc")
        #expect(SessionHost.zshrcRefusal(paths: dev) != nil)
        #expect(SessionHost.zshrcRefusal(paths: release) == nil && SessionHost.zshrcRefusal(paths: own) == nil)
    }

    @Test func runtimeStateFromAnotherVersionStillLoads() throws {
        let old = #"{"cwd":{"a":"/tmp"},"stopped":["b"]}"#
        let state = try JSONDecoder().decode(RuntimeState.self, from: Data(old.utf8))
        #expect(state.cwd["a"] == "/tmp")
        #expect(state.stopped == ["b"])
        #expect(state.suppressRestore == false)
        let newer = #"{"cwd":{},"stopped":[],"suppressRestore":true,"plan":{"unknown":1},"later":2}"#
        #expect(try JSONDecoder().decode(RuntimeState.self, from: Data(newer.utf8)).suppressRestore)
    }
}
