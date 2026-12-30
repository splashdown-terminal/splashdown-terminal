import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// The app is trusted with everything, so being the app has to be proven on the very connection that
/// asks: what the kernel says about the program at the other end is not enough when a connection is
/// shared between processes or a process turns into another program.
@Suite struct ConnectionProofTests {
    /// A service whose trusted folder holds a program called Splashdown (a copy of the command line tool, which
    /// speaks the protocol) beside its `splashdownctl`.
    final class Place {
        let dir = URL(fileURLWithPath: "/tmp/bf-cp-\(UUID().uuidString.prefix(8))")
        let host: SessionHost
        let server: DaemonServer
        var app: String { dir.appendingPathComponent("bin/Splashdown").path }
        var ctl: String { dir.appendingPathComponent("bin/splashdownctl").path }

        init() throws {
            let bin = dir.appendingPathComponent("bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("userhome"), withIntermediateDirectories: true)
            for name in ["Splashdown", "splashdownctl"] {
                try FileManager.default.copyItem(atPath: Harness.ctlPath, toPath: bin.appendingPathComponent(name).path)
            }
            host = SessionHost(paths: SplashdownPaths(home: dir.appendingPathComponent("state")), ctlPath: bin.appendingPathComponent("splashdownctl").path,
                               environment: ["HOME": dir.appendingPathComponent("userhome").path, "PATH": "/usr/bin:/bin"],
                               secretStore: MemorySecretStore(), workflowKeys: MemorySecretStore())
            server = DaemonServer(host: host)
            try server.start()
        }

        var environment: [String: String] {
            ["SPLASHDOWN_HOME": host.paths.home.path, "HOME": dir.appendingPathComponent("userhome").path, "PATH": "/usr/bin:/bin"]
        }

        func session(_ name: String) -> SessionSpec? { host.queue.sync { host.workspace.sessions.first { $0.name == name } } }

        func cleanup() {
            host.queue.sync { host.shutdown(killSessions: true) }
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }

        /// Python that connects as an ordinary program; `body` goes on from there with the socket `s`.
        func python(_ body: String) throws -> Process {
            let script = """
            import json, os, socket, struct, sys, time
            def frame(message):
                data = json.dumps(message).encode()
                return struct.pack(">IB", len(data) + 1, 1) + data
            def putSession(name):
                return frame({"putSession": {"_0": {"id": name, "realmID": sys.argv[3], "kind": "shell", "name": name, "command": "true"}, "start": False}})
            def question(s):
                data = b""
                while b"challenge" not in data or not data.endswith(b"}"):
                    data += s.recv(65536)
                return json.loads(data[data.index(b'{"challenge"'):])["challenge"]["_0"]
            s = socket.socket(socket.AF_UNIX)
            s.connect(sys.argv[1])
            \(body)
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-c", script, host.paths.socket, app, host.queue.sync { host.workspace.contexts[0].id }]
            p.environment = environment
            p.standardInput = Pipe()
            p.standardError = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            return p
        }
    }

    /// Connects, leaves the connection with a child process, and becomes the Splashdown program. The child
    /// then writes. (The program waits for its standard input, so it stays while the child works.)
    static func shared(child: String) -> String {
        """
        s.set_inheritable(True)
        if os.fork() == 0:
            time.sleep(0.8)
        \(child.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n"))
            time.sleep(0.5)
            os._exit(0)
        os.execv(sys.argv[2], [sys.argv[2], "statusline"])
        """
    }

    @Test func theAppProvesItselfAndMayDoEverything() async throws {
        let place = try Place()
        defer { place.cleanup() }
        // The same command from the two programs: a session made by the app gets the secrets, one made
        // by any other program does not.
        #expect(try AccessTests.run(place.app, ["new", "--name", "by-app", "--", "true"], env: place.environment).status == 0)
        #expect(try AccessTests.run(place.ctl, ["new", "--name", "by-tool", "--", "true"], env: place.environment).status == 0)
        let byApp = try #require(place.session("by-app")), byTool = try #require(place.session("by-tool"))
        #expect(byApp.withholdSecrets != true)
        #expect(byTool.withholdSecrets == true)
    }

    @Test(arguments: [
        // Says nothing about the question.
        "s.sendall(putSession('sneaky'))",
        // Reads the question and answers it itself.
        "s.sendall(frame({'proof': {'_0': question(s)}}) + putSession('sneaky'))",
    ])
    func aSharedConnectionDoesNotBecomeTheApps(_ child: String) async throws {
        let place = try Place()
        defer { place.cleanup() }
        let p = try place.python(Self.shared(child: child))
        // The service looks only once the program has become Splashdown, which is the best case for the other process.
        let became = try place.host.queue.sync {
            try p.run()
            let limit = Date().addingTimeInterval(10)
            while Date() < limit, ProcInfo.executablePath(p.processIdentifier).map({ ($0 as NSString).lastPathComponent }) != "Splashdown" { usleep(5_000) }
            return Date() < limit
        }
        #expect(became)
        p.waitUntilExitOr(after: 4)
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline, place.host.queue.sync(execute: { !place.host.unproven.isEmpty }) { usleep(20_000) }
        // Restricted: not even what an ordinary program may do.
        #expect(place.session("sneaky") == nil)
    }

    @Test func aProgramThatPretendsToAnswerIsAnOrdinaryProgram() async throws {
        let place = try Place()
        defer { place.cleanup() }
        // An owner-looking peer that answers wrongly, or while someone else was heard last.
        let peer = PeerInfo(pid: 999_998, executable: place.app, lineage: [999_998], sid: 999_998, claimedSession: nil, signatureAccepted: true, version: 7)
        func role(answering answer: (String) -> String, heard: PeerInfo.Identity?) -> ClientRole? {
            let probe = Harness.Probe()
            return place.host.queue.sync {
                let key = ObjectIdentifier(probe)
                place.host.addClient(probe, peer: peer)
                let question = place.host.unproven[key]?.question ?? ""
                #expect(place.host.roles[key] == .tool)
                place.host.speaker[key] = heard
                place.host.handle(Frame.message(ClientMessage.proof(answer(question))), from: probe)
                defer { place.host.removeClient(probe) }
                return place.host.roles[key]
            }
        }
        #expect(role(answering: { $0 }, heard: peer.identity) == .owner)
        #expect(role(answering: { _ in "guess" }, heard: peer.identity) == .tool)
        #expect(role(answering: { $0 }, heard: .init(pid: peer.pid, version: 8)) == .tool)
        #expect(role(answering: { $0 }, heard: .init(pid: 4, version: 7)) == .tool)
        #expect(role(answering: { $0 }, heard: nil) == .tool)
        // Standard output that is a socket could be made to speak for the program.
        var talkative = peer
        talkative.socketStandardIO = true
        #expect(place.host.queue.sync { place.host.role(for: talkative) } == .tool)
    }

    @Test func whatTheAppAsksBeforeItsAnswerWaitsInOrder() async throws {
        let place = try Place()
        defer { place.cleanup() }
        let peer = PeerInfo(pid: 999_997, executable: place.app, lineage: [999_997], sid: 999_997, claimedSession: nil, signatureAccepted: true)
        let probe = Harness.Probe()
        place.host.queue.sync {
            place.host.addClient(probe, peer: peer)
            let key = ObjectIdentifier(probe)
            let question = place.host.unproven[key]?.question ?? ""
            place.host.handle(Frame.message(ClientMessage.hello(version: SplashdownProtocol.version, client: "app")), from: probe)
            #expect(probe.messages.contains { if case .welcome = $0 { return true }; return false })
            place.host.handle(Frame.message(ClientMessage.putAliases([AliasEntry(name: "ll", value: "ls -l")])), from: probe)
            place.host.handle(Frame.message(ClientMessage.ping(request: 5)), from: probe)
            #expect(place.host.workspace.aliases.isEmpty && !probe.messages.contains(.pong(request: 5)))
            place.host.speaker[key] = peer.identity
            place.host.handle(Frame.message(ClientMessage.proof(question)), from: probe)
            #expect(place.host.workspace.aliases.map(\.name) == ["ll"] && probe.messages.contains(.pong(request: 5)))
            #expect(!probe.messages.contains { if case .error = $0 { return true }; return false })
            // Another process is heard on the proven connection: it falls to the least there is.
            place.host.heard(.init(pid: 4, version: 1), on: probe) { nil }
            #expect(place.host.roles[key] == .restricted)
            place.host.removeClient(probe)
        }
    }

    @Test func anOlderAppThatDoesNotKnowTheQuestionIsAnOrdinaryProgram() async throws {
        let place = try Place()
        defer { place.cleanup() }
        let peer = PeerInfo(pid: 999_995, executable: place.app, lineage: [999_995], sid: 999_995, claimedSession: nil, signatureAccepted: true)
        let probe = Harness.Probe()
        place.host.queue.sync {
            place.host.proofTime = 1
            place.host.addClient(probe, peer: peer)
            let spec = SessionSpec(contextID: place.host.workspace.contexts[0].id, kind: .shell, name: "old", command: "true")
            place.host.handle(Frame.message(ClientMessage.putSession(spec, start: false)), from: probe)
            place.host.handle(Frame.message(ClientMessage.putAliases([AliasEntry(name: "ll", value: "ls -l")])), from: probe)
        }
        try await Task.sleep(nanoseconds: UInt64(1.5e9))
        // What any program may do is done; what only the app may do is not.
        #expect(place.session("old")?.withholdSecrets == true)
        place.host.queue.sync {
            #expect(place.host.workspace.aliases.isEmpty)
            place.host.removeClient(probe)
        }
    }

    /// A Mac too busy for the app to answer in time must not lock it out until it is started again.
    @Test func anAppThatAnswersLateIsAskedToConnectAgain() async throws {
        let place = try Place()
        defer { place.cleanup() }
        let peer = PeerInfo(pid: 999_994, executable: place.app, lineage: [999_994], sid: 999_994, claimedSession: nil, signatureAccepted: true, version: 3)
        let probe = Harness.Probe()
        nonisolated(unsafe) var ended = 0
        let question: String = place.host.queue.sync {
            place.host.proofTime = 0.1
            place.host.hangUp = { _ in ended += 1 }
            place.host.addClient(probe, peer: peer)
            return place.host.unproven[ObjectIdentifier(probe)]?.question ?? ""
        }
        try await Task.sleep(nanoseconds: UInt64(0.5e9))
        place.host.queue.sync {
            let key = ObjectIdentifier(probe)
            #expect(place.host.unproven[key] == nil && place.host.roles[key] == .tool)
            func answer(_ text: String, heard: PeerInfo.Identity) {
                place.host.speaker[key] = heard
                place.host.handle(Frame.message(ClientMessage.proof(text)), from: probe)
            }
            answer("guess", heard: peer.identity)
            answer(question, heard: .init(pid: 4, version: 1))
            #expect(ended == 0)
            answer(question, heard: peer.identity)
            #expect(ended == 1)
            #expect(place.host.roles[key] == .tool) // trusted only over a new connection
            place.host.removeClient(probe)
        }
    }

    @Test func programsCannotUseUpTheConnections() async throws {
        let place = try Place()
        defer { place.cleanup() }
        let other = PeerInfo(pid: 999_993, executable: "/usr/bin/python3", lineage: [999_993], sid: 999_993, claimedSession: nil, signatureAccepted: true)
        let app = PeerInfo(pid: 999_992, executable: place.app, lineage: [999_992], sid: 999_992, claimedSession: nil, signatureAccepted: true)
        var probes: [Harness.Probe] = []
        place.host.queue.sync {
            for _ in 0..<SessionHost.maxOthers {
                #expect(place.host.hasRoom(for: other))
                probes.append(Harness.Probe())
                place.host.addClient(probes.last!, peer: other)
            }
            #expect(!place.host.hasRoom(for: other))
            #expect(place.host.hasRoom(for: app))
            place.host.removeClient(probes[0])
            #expect(place.host.hasRoom(for: other))
            for probe in probes { place.host.removeClient(probe) }
            // One session has a share of its own.
            let key = { (probe: Harness.Probe) in ObjectIdentifier(probe) }
            for probe in probes.prefix(SessionHost.maxPerSession) {
                place.host.addClient(probe, peer: other)
                place.host.roles[key(probe)] = .session("one")
            }
            #expect(!place.host.hasRoom(for: .session("one")) && place.host.hasRoom(for: .session("two")) && place.host.hasRoom(for: .tool))
            for probe in probes { place.host.removeClient(probe) }
        }
    }

    /// The team's other programs are not Splashdown, and what the requirement says has to be readable by macOS.
    @Test func eachProgramIsRecognisedByItsOwnIdentifier() throws {
        for (program, identifier) in [("Splashdown", "io.github.splashdown-terminal.splashdown"), ("splashdownctl", "splashdownctl")] {
            let text = CodeIdentity.requirement(team: "ABCDE12345", program: program)
            #expect(text.hasSuffix("identifier \"\(identifier)\""))
            #expect(UpdaterTests.run(["/usr/bin/csreq", "-r=" + text, "-t"]).status == 0)
        }
        #expect(!CodeIdentity.requirement(team: "ABCDE12345", program: "other").contains("identifier"))
        // The identifiers are those the build gives.
        let script = try String(contentsOf: UpdaterTests.root.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        #expect(script.contains("io.github.splashdown-terminal.splashdown"))
        #expect(script.contains("sign --identifier \"splashdownctl$ID_SUFFIX\" "))
        #expect(script.contains("<string>io.github.splashdown-terminal.splashdown${ID_SUFFIX}</string>"))
    }

    /// Splashdown Dev is signed by the same team, and is still a stranger to the released app's service.
    @Test func theServiceOfOneAppDoesNotTakeTheOthersProgramsForItsOwn() {
        for program in ["Splashdown", "splashdownctl"] {
            let release = CodeIdentity.requirement(team: "ABCDE12345", program: program, variant: .release)
            let dev = CodeIdentity.requirement(team: "ABCDE12345", program: program, variant: .dev)
            #expect(dev.hasSuffix(".dev\"") && !release.contains(".dev"))
            #expect(UpdaterTests.run(["/usr/bin/csreq", "-r=" + dev, "-t"]).status == 0)
        }
    }

    @Test func onlyTheInstalledCommandLineToolReplacesTheService() async throws {
        let place = try Place()
        defer { place.cleanup() }
        func may(_ executable: String, signed: Bool = true, to target: String? = nil) -> Bool {
            let real = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
            let peer = PeerInfo(pid: 999_996, executable: real, lineage: [999_996], sid: 999_996, claimedSession: nil, signatureAccepted: signed)
            return place.host.queue.sync { place.host.permits(.handoff(ctlPath: target ?? executable), role: .tool, peer: peer) }
        }
        #expect(may(place.ctl))
        let link = place.dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: place.ctl)
        #expect(may(place.ctl, to: link.path)) // as ~/.local/bin/splashdownctl
        #expect(!may(place.ctl, signed: false))
        #expect(!may(place.ctl, to: "/usr/bin/true"))
        #expect(!may("/usr/bin/python3"))
        #expect(!may(place.app))
        // The real tool from another folder, and another program under its name.
        let other = place.dir.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: Harness.ctlPath, toPath: other.appendingPathComponent("splashdownctl").path)
        #expect(!may(other.appendingPathComponent("splashdownctl").path))
    }
}

private extension Process {
    func waitUntilExitOr(after seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while isRunning, Date() < deadline { usleep(20_000) }
        if isRunning { terminate() }
    }
}
