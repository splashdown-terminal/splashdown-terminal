import SplashdownCore
@testable import SplashdownDaemonKit
import Darwin
import Foundation
import Testing

@Suite struct AttachTests {
    @Test func attachReplaysEarlierOutputWithoutQueries() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "printf 'replay-marker-%s\\033[6n\\033[c\\033]11;?\\007\\033[31mred\\033[0m\\n' ok\r")
        await h.wait("live output") { h.output(id).contains("replay-marker-ok") }
        // The live stream is untouched: the attached window's terminal answers queries.
        #expect(h.output(id).contains("\u{1b}[6n"))
        #expect(h.output(id).contains("\u{1b}]11;?"))

        let late = try h.connect()
        defer { late.close() }
        let lock = NSLock()
        var replayed = Data(), live = Data()
        late.onOutput = { _, data, isReplay in lock.withLock { if isReplay { replayed.append(data) } else { live.append(data) } } }
        late.send(.attach(id))
        await h.wait("replay") { lock.withLock { String(decoding: replayed, as: UTF8.self).contains("replay-marker-ok") } }
        let text = lock.withLock { String(decoding: replayed, as: UTF8.self) }
        #expect(!text.contains("\u{1b}[6n"))
        #expect(!text.contains("\u{1b}[c"))
        #expect(!text.contains("\u{1b}]11;?"))
        #expect(text.contains("\u{1b}[31mred\u{1b}[0m"))
        // Both windows now receive live output; a detached one stops receiving.
        h.type(id, "echo both-see-this\r")
        await h.wait("second client live") { lock.withLock { String(decoding: live, as: UTF8.self).contains("both-see-this") } }
        late.send(.detach(id))
        await withCheckedContinuation { c in late.ping { c.resume() } }
        h.type(id, "echo only-first-sees\r")
        await h.wait("first") { h.output(id).contains("only-first-sees\r\n") }
        #expect(!lock.withLock { String(decoding: live, as: UTF8.self).contains("only-first-sees\r\n") })
        // Attaching to something that never existed gives an empty replay, not a hang.
        h.client.send(.attach("ghost"))
        h.client.send(.detach("ghost"))
    }

    @Test func theServiceAnswersTerminalQueriesOnlyWhenNoWindowIsAttached() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let alone = await h.shell(name: "alone", attach: false)
        h.type(alone, "printf '\\033[6n'; read -s -t 3 -d R pos; echo \"GOT<${pos#*\\[}>\"\r")
        // Cursor position report: row;col.
        let deadline = Date().addingTimeInterval(8)
        var answered = false
        while Date() < deadline, !answered {
            answered = await h.screen(alone).contains { $0.range(of: #"GOT<\d+;\d+>"#, options: .regularExpression) != nil }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(answered)

        let watched = await h.shell(name: "watched")
        h.type(watched, "printf '\\033[6n'; read -s -t 0.4 -d R pos; echo \"GOT<${pos}>\"\r")
        #expect(await h.screenContains(watched, "GOT<>"))
    }

    @Test func scrollbackLogIsCompactedPastItsCap() async throws {
        // A tenth of the real cap: the same cut, with a tenth of the output to push through.
        let h = try Harness(configure: { $0.logCap = 400_000; $0.logKeep = 200_000 })
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "echo first-line-$((1+1))-marker; printf '\\033[?2004h'; head -c 460000 /dev/zero | tr '\\0' 'x' | fold -w 99; echo; echo tail-$((1+1))-marker\r")
        #expect(await h.screenContains(id, "tail-2-marker", timeout: 30))
        // The file and the service's count of it are read together, on the service's queue: the shell's
        // prompt may still be arriving, and would land in the log between two separate reads.
        let (size, counted) = h.on { host in
            ((try? FileManager.default.attributesOfItem(atPath: h.paths.log(for: id).path)[.size] as? Int) ?? -1, host.live[id]!.logSize)
        }
        #expect(size < h.on { $0.logCap })
        #expect(size >= h.on { $0.logKeep } - 200)
        #expect(counted == size)
        let log = try String(decoding: Data(contentsOf: h.paths.log(for: id)), as: UTF8.self)
        #expect(!log.contains("first-line-2-marker"))
        #expect(log.contains("tail-2-marker"))
        // The modes in force at the cut are restored at the top of the shortened log.
        #expect(log.hasPrefix("\u{1b}[?2004h"))
        // The session keeps working and keeps logging.
        h.type(id, "echo still-logging\r")
        #expect(await h.screenContains(id, "still-logging"))
        await h.wait("logged") { (try? String(decoding: Data(contentsOf: h.paths.log(for: id)), as: UTF8.self).contains("still-logging")) == true }
    }
}

@Suite struct WorkspaceMessageTests {
    @Test func contextsCanBeAddedSwitchedAndDeleted() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let main = h.contextID
        let hotfix = WorkContext(name: "Hotfix", layout: .leaf("ghost"))
        h.client.send(.putContext(hotfix))
        await h.wait("added") { h.snapshot.workspace.contexts.count == 2 }
        // The layout cannot point at sessions that do not exist.
        #expect(h.snapshot.workspace.context(hotfix.id)?.layout == nil)
        #expect(FileManager.default.fileExists(atPath: h.paths.varsFile(context: hotfix.id).path))
        #expect(FileManager.default.fileExists(atPath: h.paths.varsFile(context: hotfix.id).path + ".fish"))

        let inHotfix = await h.open(SessionSpec(contextID: hotfix.id, kind: .service, name: "svc", command: "sleep 100"))
        let pid = try #require(h.runtime(inHotfix)?.pid)
        var updated = hotfix
        updated.name = "Hotfix 2"
        updated.layout = .leaf(inHotfix)
        h.client.send(.putContext(updated))
        h.client.send(.setActiveContext(hotfix.id))
        h.client.send(.setActiveContext("nope"))
        await h.wait("updated") { h.snapshot.workspace.context(hotfix.id)?.name == "Hotfix 2" && h.snapshot.workspace.activeContextID == hotfix.id }
        #expect(h.snapshot.workspace.context(hotfix.id)?.layout == .leaf(inHotfix))

        h.client.send(.deleteContext(hotfix.id))
        await h.wait("deleted") { h.snapshot.workspace.contexts.map(\.id) == [main] }
        #expect(h.snapshot.workspace.sessions.isEmpty)
        #expect(h.snapshot.workspace.activeContextID == main)
        await h.wait("process ended") { !ProcInfo.isAlive(pid) }
        // The last context stays, and unknown ids are ignored.
        h.client.send(.deleteContext(main))
        h.client.send(.deleteContext("nope"))
        h.client.send(.putTodos([TodoItem(title: "marker")]))
        await h.wait("processed") { h.snapshot.workspace.todos.count == 1 }
        #expect(h.snapshot.workspace.contexts.map(\.id) == [main])
    }

    @Test func sessionsGetNamesAndCanBeReordered() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let context = h.contextID
        let specs = (0..<3).map { _ in SessionSpec(contextID: context, kind: .service, command: "sleep 100", autoStart: false) }
        for spec in specs { h.client.send(.putSession(spec, start: false)) }
        h.client.send(.putSession(SessionSpec(contextID: "no-such-context", name: "orphan"), start: true))
        await h.wait("added") { h.snapshot.workspace.sessions.count == 3 }
        #expect(h.snapshot.workspace.sessions.map(\.name) == ["Service", "Service 2", "Service 3"])
        #expect(h.snapshot.runtimes.values.allSatisfy { $0.runState == .stopped })

        h.client.send(.reorder(sessions: [specs[2].id, specs[0].id], contexts: []))
        await h.wait("reordered") { h.snapshot.workspace.sessions.map(\.id) == [specs[2].id, specs[0].id, specs[1].id] }
        h.client.send(.reorder(sessions: [], contexts: []))
        h.client.send(.putTodos([TodoItem(title: "one"), TodoItem(title: "two", done: true)]))
        await h.wait("todos") { h.snapshot.workspace.todos.map(\.title) == ["one", "two"] }
        #expect(h.snapshot.workspace.sessions.map(\.id) == [specs[2].id, specs[0].id, specs[1].id])
        // Saved to disk.
        await h.wait("saved") { JSONStore.load(Workspace.self, from: h.paths.workspaceFile)?.todos.count == 2 }
        #expect(h.snapshot.revision > 0)
    }

    @Test func searchesOutputAcrossSessionsAndReadsScreens() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let a = await h.shell(name: "a")
        let b = await h.shell(name: "b")
        h.type(a, "echo 'Needle-In-Haystack alpha'\r")
        h.type(b, "for i in 1 2 3 4 5 6 7 8 9 10; do echo \"needle-in-haystack row $i\"; done\r")
        #expect(await h.screenContains(a, "Needle-In-Haystack alpha"))
        #expect(await h.screenContains(b, "row 10"))
        let hits = await withCheckedContinuation { c in h.client.searchOutput("needle-in-HAYSTACK") { c.resume(returning: $0) } }
        #expect(hits.contains { $0.sessionID == a && $0.text.contains("alpha") })
        // At most eight per session, newest first.
        let fromB = hits.filter { $0.sessionID == b }
        #expect(fromB.count == 8)
        #expect(fromB.first?.text.contains("row 10") == true)
        let limited = await withCheckedContinuation { c in h.client.searchOutput("needle-in-haystack", limit: 3) { c.resume(returning: $0) } }
        #expect(limited.count == 3)
        let short = await withCheckedContinuation { c in h.client.searchOutput(" n ") { c.resume(returning: $0) } }
        #expect(short.isEmpty)
        let nothing = await withCheckedContinuation { c in h.client.searchOutput("zzz-not-there-zzz") { c.resume(returning: $0) } }
        #expect(nothing.isEmpty)

        let two = await h.screen(a, lines: 2)
        #expect(two.count == 2)
        let none = await h.screen("ghost")
        #expect(none.isEmpty)
        await withCheckedContinuation { c in h.client.ping { c.resume() } }
    }
}

@Suite struct ConnectionTests {
    @Test func versionMismatchGetsAWelcomeButNoData() throws {
        let h = try Harness()
        defer { h.cleanup() }
        let old = Harness.Probe(), current = Harness.Probe()
        h.on { host in
            host.addClient(old)
            host.addClient(current)
            host.handle(.hello(version: 999, client: "old-app"), from: old)
            host.handle(.hello(version: SplashdownProtocol.version, client: "app"), from: current)
            host.handle(Frame.json(Data("{broken".utf8)), from: old)
            host.handle(Frame.output(session: "x", data: Data()), from: old)
        }
        guard case .welcome(let version, let pid, _, _)? = old.messages.first else { Issue.record("no welcome"); return }
        #expect(version == SplashdownProtocol.version)
        #expect(pid == getpid())
        #expect(old.messages.count == 2)
        #expect(old.messages[1] == .error("Unreadable message"))
        #expect(current.messages.count == 2)
        guard case .snapshot(let snap)? = current.messages.last else { Issue.record("no snapshot"); return }
        #expect(snap.workspace.contexts.count == 1)
        h.on { $0.removeClient(old); $0.removeClient(current) }
    }

    @Test func clientsThatAskGetChangesInsteadOfWholeSnapshots() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let old = Harness.Probe(), current = Harness.Probe()
        h.on { host in
            host.addClient(old)
            host.addClient(current)
            host.handle(.hello(version: SplashdownProtocol.version, client: "old-app"), from: old)
            host.handle(.hello(version: SplashdownProtocol.version, client: "app", changes: true), from: current)
        }
        func snapshots(_ probe: Harness.Probe) -> Int { probe.messages.filter { if case .snapshot = $0 { true } else { false } }.count }
        func changes(_ probe: Harness.Probe) -> [SnapshotChange] { probe.messages.compactMap { if case .snapshotChange(let c) = $0 { c } else { nil } } }
        // What the client holds: the last snapshot with every change after it applied in order.
        func held(_ probe: Harness.Probe) -> Snapshot? {
            var state: Snapshot?
            for message in probe.messages {
                switch message {
                case .snapshot(let s): state = s
                case .snapshotChange(let c): state = state.flatMap { c.applied(to: $0) }
                default: break
                }
            }
            return state
        }
        // The first broadcast after hello is whole for everyone: the hello snapshot may be newer than the last broadcast.
        h.on { $0.changed() }
        #expect(await h.wait("first broadcast") { snapshots(current) == 2 })
        #expect(changes(current).isEmpty)
        let id = "probe-session"
        h.on { $0.runtimes[id] = SessionRuntime(id: id) }
        for name in ["one", "two"] {
            h.on { host in
                host.runtimes[id]?.foregroundProcess = name
                host.changed()
            }
            #expect(await h.wait("change \(name)") { held(current)?.runtimes[id]?.foregroundProcess == name })
        }
        // The service's own rounds may broadcast too, so counts are at least, not exactly.
        #expect(snapshots(current) == 2)
        #expect(changes(current).count >= 2)
        #expect(changes(current).contains { Array($0.runtimes.keys) == [id] && $0.rest == nil })
        #expect(await h.wait("old client") { snapshots(old) >= 4 })
        #expect(changes(old).isEmpty)
        // Read on the service's queue, so no broadcast slips in between; compared as the clients
        // decode it, since the wire rounds times.
        let (truth, fromChanges, whole) = h.on { host in
            (host.lastBroadcast.flatMap { Frame.message(ServerMessage.snapshot($0)).decode(ServerMessage.self) }, held(current), held(old))
        }
        #expect(fromChanges != nil)
        #expect(truth.map { ServerMessage.snapshot(fromChanges!) == $0 } == true)
        #expect(fromChanges == whole)
        h.on { $0.removeClient(old); $0.removeClient(current) }
        #expect(h.on { $0.takesChanges[ObjectIdentifier(current)] } == nil)
    }

    @Test func welcomeReachesSocketClients() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let client = try #require(DaemonClient(socketPath: h.paths.socket, callbackQueue: DispatchQueue(label: "t")))
        let lock = NSLock()
        var welcome: (Int, Int32)?
        var disconnected = false
        client.onWelcome = { v, p in lock.withLock { welcome = (v, p) } }
        client.onDisconnect = { lock.withLock { disconnected = true } }
        client.start()
        await h.wait("welcome") { lock.withLock { welcome != nil } }
        #expect(lock.withLock { welcome?.0 } == SplashdownProtocol.version)
        #expect(lock.withLock { welcome?.1 } == getpid())
        client.flush()
        // The service going away is reported once.
        h.stop()
        await h.wait("disconnect") { lock.withLock { disconnected } }
        client.close()
        client.close()
        client.send(.ping(request: 1))
        client.flush()
        #expect(DaemonClient(socketPath: h.home.path + "/nope.sock") == nil)
    }

    @Test func aClientThatNeverStartedClosesCleanly() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let idle = try #require(DaemonClient(socketPath: h.paths.socket))
        await h.wait("second connection seen") { h.host.queue.sync { h.host.clients.count } == 2 }
        idle.close()
        idle.close() // closing twice is harmless
        // The connection is really gone: the service sees it drop.
        await h.wait("connection dropped") { h.host.queue.sync { h.host.clients.count } == 1 }
    }

    @Test func garbageOnTheSocketDropsOnlyThatConnection() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let fd = try #require(UnixSocket.connect(h.paths.socket))
        #expect(UnixSocket.writeAll(fd, Data([0xff, 0xff, 0xff, 0xff, 0x01, 0x02])))
        var byte: UInt8 = 0
        // The server hangs up on us.
        #expect(read(fd, &byte, 1) == 0)
        close(fd)
        // A closed peer makes writes fail instead of raising SIGPIPE.
        var pair: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &pair)
        var one: Int32 = 1
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        close(pair[1])
        #expect(!UnixSocket.writeAll(pair[0], Data(repeating: 1, count: 100_000)))
        close(pair[0])
        // Everyone else is unaffected.
        let id = await h.shell()
        h.type(id, "echo still-serving\r")
        #expect(await h.screenContains(id, "still-serving"))
        await h.wait("client table") { h.on { _ in h.server.clients.count } == 1 }
    }

    @Test func aClientThatVanishesIsCleanedUp() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        let extra = try h.connect()
        extra.send(.attach(id))
        extra.send(.focus(id))
        await h.wait("attached") { h.on { $0.live[id]!.subscribers.count } == 2 && h.on { $0.isFocused(id) } }
        extra.close()
        await h.wait("removed") { h.on { $0.live[id]!.subscribers.count } == 1 && !h.on { $0.isFocused(id) } }
        // A dead socket client is skipped when broadcasting.
        let dead = SocketClient(fd: -1)
        dead.deliver(.json(Data()))
        dead.writeQueue.sync {}
        #expect(dead.isClosed)
        dead.deliver(.json(Data()))
        dead.writeQueue.sync {}
    }

    @Test func onlyOneServiceOwnsASocket() throws {
        let h = try Harness()
        defer { h.cleanup() }
        let rival = DaemonServer(host: SessionHost(paths: h.paths, ctlPath: Harness.ctlPath))
        #expect(throws: DaemonServer.StartError.alreadyRunning) { try rival.start() }
        #expect(FileManager.default.fileExists(atPath: h.paths.pidFile.path))
        #expect(try String(contentsOf: h.paths.pidFile, encoding: .utf8) == "\(getpid())\n")
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: h.paths.socket)[.posixPermissions] as? Int)
        #expect(mode == 0o600)

        let long = URL(fileURLWithPath: "/tmp/bf-" + String(repeating: "x", count: 120))
        defer { try? FileManager.default.removeItem(at: long) }
        let unreachable = DaemonServer(host: SessionHost(paths: SplashdownPaths(home: long), ctlPath: Harness.ctlPath))
        #expect(throws: DaemonServer.StartError.cannotListen) { try unreachable.start() }
        unreachable.stop()
        #expect(UnixSocket.address(long.path + "/daemon.sock") == nil)
        #expect(UnixSocket.listen(long.path + "/daemon.sock") == nil)
        #expect(UnixSocket.listen("/no/such/dir/x.sock") == nil)
        // Stopping removes the socket and pid file.
        h.stop()
        #expect(!FileManager.default.fileExists(atPath: h.paths.socket))
        #expect(!FileManager.default.fileExists(atPath: h.paths.pidFile.path))
    }
}

@Suite struct LauncherTests {
    func ctl(_ home: URL, _ args: [String], extra: [String: String] = [:]) throws -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Harness.ctlPath)
        p.arguments = args
        var env = ["SPLASHDOWN_HOME": home.path, "HOME": home.path, "PATH": "/usr/bin:/bin"]
        if let profiles = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_PROFILE_DIR"] {
            env["LLVM_PROFILE_FILE"] = profiles + "/cli-%p-%m.profraw"
        }
        for (k, v) in extra { env[k] = v }
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: "/usr/share")
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        while p.isRunning { usleep(2_000) }
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }

    @Test func startsTheRealServiceAndDrivesItFromTheCommandLine() async throws {
        let home = URL(fileURLWithPath: "/tmp/bf-l-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = SplashdownPaths(home: home)
        // Nothing running yet.
        let offline = try ctl(home, ["list"])
        #expect(offline.status == 1)
        #expect(offline.err.contains("Splashdown is not running"))
        // Options are checked before the service is needed.
        #expect(try ctl(home, ["new", "--bogus"]).err.contains("Unknown option"))
        for bad in ["abc", "0", "65536", "-1"] {
            let refused = try ctl(home, ["new", "--port", bad])
            #expect(refused.status == 1)
            #expect(refused.err.contains("Invalid port \(bad)"))
        }
        // reload only hands over to an absolute path to a program.
        for bad in ["splashdownctl", "--now", "/no/such/splashdownctl", "/usr/lib"] {
            let refused = try ctl(home, ["reload", bad])
            #expect(refused.status == 1)
            #expect(refused.err.contains("not an absolute path to an executable"))
        }

        #expect(DaemonLauncher.ensureRunning(paths: paths, ctlPath: Harness.ctlPath))
        #expect(DaemonLauncher.ensureRunning(paths: paths, ctlPath: Harness.ctlPath, timeout: 0.1))
        // The service listens a moment before it writes its pid file; a client can get in between.
        for _ in 0..<300 where !FileManager.default.fileExists(atPath: paths.pidFile.path) { try await Task.sleep(nanoseconds: 10_000_000) }
        let pidText = try String(contentsOf: paths.pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(pidText))
        #expect(pid != getpid())
        #expect(ProcInfo.isAlive(pid))
        defer { kill(pid, SIGKILL) }
        // A second service refuses to start beside the first.
        let rival = try ctl(home, ["daemon"])
        #expect(rival.status == 0)
        #expect(rival.err.contains("already running"))

        let created = try ctl(home, ["new", "--kind", "service", "--name", "sleeper", "--cwd", "/usr/lib", "--port", "9", "--auto-restart", "--", "sleep", "100"])
        #expect(created.status == 0)
        #expect(UUID(uuidString: created.out.trimmingCharacters(in: .whitespacesAndNewlines)) != nil)
        let agent = try ctl(home, ["new", "--agent", "codex", "--context", "main", "--", "sleep", "100"])
        #expect(agent.status == 0)
        _ = try ctl(home, ["new", "--kind", "port-forward", "--", "sleep", "100"])
        // Words keep their boundaries, and a relative --cwd is read from where splashdownctl runs (/usr/share).
        let quoted = try ctl(home, ["new", "--name", "quoted", "--cwd", "../lib/./", "--", "sh", "-c", "sleep 100 # it's"])
        #expect(quoted.status == 0)
        // A single argument is a command line, as written.
        #expect(try ctl(home, ["new", "--name", "line", "--", "sleep 100 && echo 'done'"]).status == 0)

        var listing = ""
        for _ in 0..<300 {
            listing = try ctl(home, ["list"]).out
            if listing.contains("sleeper") && listing.contains("running") && listing.contains("Codex") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(listing.hasPrefix("Main (active)\n"))
        #expect(listing.contains("Service"))
        #expect(listing.contains("sleeper"))
        #expect(listing.contains("/usr/lib"))
        #expect(listing.contains("Port forward"))

        #expect(try ctl(home, ["notify", "Hello", "from", "cli"]).status == 0)
        #expect(try ctl(home, ["notify"]).status == 1)
        #expect(try ctl(home, ["new", "--kind", "nonsense"]).err.contains("Unknown kind"))
        #expect(try ctl(home, ["new", "--agent", "nonsense"]).err.contains("Unknown agent"))
        #expect(try ctl(home, ["new", "--context", "Nowhere"]).err.contains("No context named"))
        #expect(try ctl(home, ["new", "--frobnicate"]).err.contains("Unknown option"))
        #expect(try ctl(home, ["new", "--name"]).err.contains("Missing value"))
        #expect(try ctl(home, ["version"]).out == SplashdownVersion.current + "\n")
        #expect(try ctl(home, ["help"]).out.contains("splashdownctl list"))
        #expect(try ctl(home, []).out.contains("splashdownctl list"))
        #expect(try ctl(home, ["bogus"]).status == 1)
        #expect(try ctl(home, ["hook"]).status == 0)

        #expect(try ctl(home, ["stop", "--kill-sessions"]).status == 0)
        for _ in 0..<300 where ProcInfo.isAlive(pid) { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!ProcInfo.isAlive(pid))
        #expect(!FileManager.default.fileExists(atPath: paths.socket))
        let saved = try #require(JSONStore.load(Workspace.self, from: paths.workspaceFile))
        #expect(saved.sessions.count == 5)
        #expect(saved.sessions.first { $0.name == "line" }?.command == "sleep 100 && echo 'done'")
        let quotedSpec = try #require(saved.sessions.first { $0.name == "quoted" })
        #expect(quotedSpec.command == "sh -c 'sleep 100 # it'\\''s'")
        #expect(quotedSpec.cwd == "/usr/lib")
        #expect(saved.sessions.first { $0.name == "sleeper" }?.command == "sleep 100")
        let log = try String(contentsOf: paths.daemonLog, encoding: .utf8)
        #expect(log.contains("listening on \(paths.socket)"))
    }

    @Test func reportsWhenTheServiceCannotBeStarted() throws {
        let home = URL(fileURLWithPath: "/tmp/bf-l-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = SplashdownPaths(home: home)
        #expect(!DaemonLauncher.ensureRunning(paths: paths, ctlPath: "/no/such/splashdownctl", timeout: 0.2))
        // Starts, but never listens.
        #expect(!DaemonLauncher.ensureRunning(paths: paths, ctlPath: "/usr/bin/true", timeout: 0.15))
    }
}

@Suite struct TermEngineTests {
    @Test func tracksScreenModesAndEvents() {
        let engine = TermEngine(cols: 40, rows: 5, scrollback: 100)
        var titles: [String] = [], replies: [[UInt8]] = [], bells = 0, notes: [(String, String)] = [], cwd: [String?] = []
        func feed(_ text: String) {
            for event in engine.feed(Array(text.utf8)) {
                switch event {
                case .title(let t): titles.append(t)
                case .reply(let b): replies.append(b)
                case .bell: bells += 1
                case .notify(let t, let b): notes.append((t, b))
                case .cwd(let c): cwd.append(c)
                case .programStatus, .progress: break
                }
            }
        }
        feed("line one\r\nline two\r\n\u{1b}]2;my title\u{07}\u{07}\u{1b}]777;notify;T;B\u{07}\u{1b}]7;file://h/tmp/x\u{07}")
        #expect(titles == ["my title"])
        #expect(bells == 1)
        #expect(notes.first?.0 == "T" && notes.first?.1 == "B")
        #expect(cwd == ["file://h/tmp/x"])
        // Empty rows below the text are not reported.
        #expect(engine.screenRows(last: 5) == ["line one", "line two"])
        #expect(engine.screenRows(last: 1) == ["line two"])
        // Queries are answered through events, never written anywhere by the engine itself.
        feed("\u{1b}[6n\u{1b}]7501;?\u{1b}\\")
        #expect(replies.contains(Array("\u{1b}[3;1R".utf8)))
        #expect(replies.contains { String(decoding: $0, as: UTF8.self).hasPrefix("\u{1b}]7501;?") })
        // Cursor, colour, window and selection callbacks are accepted quietly.
        feed("\u{1b}[?25l\u{1b}[?25h\u{1b}[4 q\u{1b}]4;1;#ff0000\u{07}\u{1b}[14t\u{1b}[18t\u{1b}[8;5;40t\u{1b}[2t\u{1b}]10;#ffffff\u{07}")
        for i in 0..<20 { feed("scroll \(i)\r\n") }
        #expect(engine.rows(scrollback: 100).contains { $0.text == "line one" })
        #expect(engine.rows(scrollback: 100).count > 5)
        #expect(engine.rows(scrollback: 0).count == 5)

        #expect(engine.modePreamble().isEmpty)
        feed("\u{1b}[?1049h\u{1b}[?1h\u{1b}[?2004h\u{1b}[?1003h\u{1b}[?1004h")
        #expect(String(decoding: engine.modePreamble(), as: UTF8.self) == "\u{1b}[?1049h\u{1b}[?1h\u{1b}[?2004h\u{1b}[?1003h\u{1b}[?1006h\u{1b}[?1004h")
        feed("\u{1b}[?1003l\u{1b}[?9h")
        #expect(String(decoding: engine.modePreamble(), as: UTF8.self).contains("\u{1b}[?9h"))
        feed("\u{1b}[?9l\u{1b}[?1000h")
        #expect(String(decoding: engine.modePreamble(), as: UTF8.self).contains("\u{1b}[?1000h"))
        feed("\u{1b}[?1000l\u{1b}[?1002h")
        #expect(String(decoding: engine.modePreamble(), as: UTF8.self).contains("\u{1b}[?1002h"))

        engine.resize(cols: 20, rows: 3)
        #expect(engine.terminal.cols == 20 && engine.terminal.rows == 3)
        feed("\u{1b}]7501;state=working\u{1b}\\")
        #expect(engine.terminal.programStatus()?.state == .working)
        _ = engine.processExited()
        #expect(engine.terminal.programStatus() == nil)
    }

    @Test func screenTextIsReadAgainOnlyWhenTheScreenChanged() {
        let engine = TermEngine(cols: 20, rows: 4, scrollback: 10)
        _ = engine.feed(Array("first\r\n".utf8))
        let revision = engine.revision
        #expect(engine.screenRows(last: 4) == ["first"])
        // Reading changes nothing; the same text comes back without the screen being turned into text again.
        #expect(engine.screenRows(last: 4) == ["first"])
        #expect(engine.revision == revision)
        _ = engine.feed(Array("second".utf8))
        #expect(engine.revision != revision)
        #expect(engine.screenRows(last: 4) == ["first", "second"])
        #expect(engine.screenRows(last: 1) == ["second"])
        let beforeResize = engine.revision
        engine.resize(cols: 3, rows: 4)
        #expect(engine.revision != beforeResize)
        #expect(engine.screenRows(last: 4) != ["first", "second"])
        let beforeExit = engine.revision
        _ = engine.processExited()
        #expect(engine.revision != beforeExit)
    }
}

@Suite struct ProcInfoTests {
    @Test func describesThisProcess() {
        let me = getpid()
        #expect(ProcInfo.executablePath(me)?.isEmpty == false)
        #expect(ProcInfo.workingDirectory(me) == FileManager.default.currentDirectoryPath)
        #expect(ProcInfo.arguments(me).first == CommandLine.arguments.first)
        #expect(ProcInfo.arguments(me).count == CommandLine.arguments.count)
        #expect(ProcInfo.isAlive(me))
        #expect(!ProcInfo.displayName(me).isEmpty)
        #expect(ProcInfo.userShell().hasPrefix("/"))
    }

    @Test func handlesProcessesThatDoNotExist() {
        #expect(ProcInfo.executablePath(-5) == nil)
        #expect(ProcInfo.workingDirectory(999_999) == nil)
        #expect(ProcInfo.arguments(999_999).isEmpty)
        #expect(ProcInfo.displayName(999_999) == "")
        #expect(!ProcInfo.isAlive(0))
        #expect(!ProcInfo.isAlive(999_999))
    }

    /// Starts a program with a chosen argv[0], as login shells and interpreters do.
    func spawn(_ path: String, _ argv: [String]) -> pid_t {
        var cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
        cArgs.append(nil)
        defer { for p in cArgs { free(p) } }
        var pid: pid_t = 0
        posix_spawn(&pid, path, nil, nil, cArgs, nil)
        return pid
    }

    @Test func namesInterpretersByTheirScriptAndLoginShellsWithoutTheDash() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-p-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = spawn("/bin/sleep", ["-sleep", "20"])
        // The kernel reports argv as given; "node …/my-agent.js" should read as "my-agent".
        let js = dir.appendingPathComponent("my-agent.js").path, mjs = dir.appendingPathComponent("tool.mjs").path
        for f in [js, mjs] { FileManager.default.createFile(atPath: f, contents: nil) }
        let script = spawn("/usr/bin/tail", ["node", "-f", js])
        let module = spawn("/usr/bin/tail", ["bun", "-f", mjs])
        let flagsOnly = spawn("/usr/bin/caffeinate", ["deno", "-u", "-t20"])
        let all = [login, script, module, flagsOnly]
        defer { for p in all { kill(p, SIGKILL); var s: Int32 = 0; waitpid(p, &s, 0) } }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, all.contains(where: { ProcInfo.arguments($0).isEmpty }) { usleep(2_000) }
        #expect(ProcInfo.displayName(login) == "sleep")
        #expect(ProcInfo.arguments(login) == ["-sleep", "20"])
        #expect(ProcInfo.displayName(script) == "my-agent")
        #expect(ProcInfo.executablePath(script) == "/usr/bin/tail")
        #expect(ProcInfo.displayName(module) == "tool")
        #expect(ProcInfo.displayName(flagsOnly) == "deno")
    }

    @Test func probesLocalPortsOnBothAddressFamilies() throws {
        // IPv4 listener.
        let v4 = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(v4) }
        var a4 = sockaddr_in()
        a4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a4.sin_family = sa_family_t(AF_INET)
        a4.sin_addr.s_addr = inet_addr("127.0.0.1")
        #expect(withUnsafePointer(to: &a4) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(v4, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0)
        listen(v4, 4)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a4) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(v4, $0, &len) } }
        #expect(ProcInfo.portOpen(Int(UInt16(bigEndian: a4.sin_port))))

        // IPv6-only listener.
        let v6 = socket(AF_INET6, SOCK_STREAM, 0)
        defer { close(v6) }
        var only: Int32 = 1
        setsockopt(v6, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
        var a6 = sockaddr_in6()
        a6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        a6.sin6_family = sa_family_t(AF_INET6)
        a6.sin6_addr = in6addr_loopback
        #expect(withUnsafePointer(to: &a6) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(v6, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } == 0)
        listen(v6, 4)
        var len6 = socklen_t(MemoryLayout<sockaddr_in6>.size)
        _ = withUnsafeMutablePointer(to: &a6) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(v6, $0, &len6) } }
        #expect(ProcInfo.portOpen(Int(UInt16(bigEndian: a6.sin6_port))))

        #expect(!ProcInfo.portOpen(Harness.freePort()))
    }
}
