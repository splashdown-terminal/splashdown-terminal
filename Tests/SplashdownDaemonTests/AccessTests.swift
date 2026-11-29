import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Who may do what over the service's socket. The app may do everything; a program running in a
/// session (an agent, its hooks) only reports about that session; a program outside Splashdown may list,
/// create sessions (without secrets), notify, stop and reload, but never type, read or see secrets.
@Suite struct AccessTests {
    /// A peer that looks like a process the kernel reported.
    static func peer(pid: pid_t = 999_999, executable: String? = "/usr/bin/python3", lineage: [pid_t] = [], sid: pid_t = 999_999,
                     claimed: ID? = nil, signed: Bool = true) -> PeerInfo {
        PeerInfo(pid: pid, executable: executable, lineage: lineage.isEmpty ? [pid] : lineage, sid: sid,
                 claimedSession: claimed, signatureAccepted: signed)
    }

    @Test func rolesFollowWhereTheProgramRuns() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let a = await h.shell(name: "a")
        let pid = try #require(h.runtime(a)?.pid)
        let beside = URL(fileURLWithPath: Harness.ctlPath).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("Splashdown").path
        h.on { host in
            #expect(host.role(for: nil) == .owner)
            #expect(host.role(for: Self.peer(pid: getpid())) == .owner)
            // Under the session's program, or in its terminal session.
            #expect(host.role(for: Self.peer(lineage: [999_999, 4242, pid])) == .session(a))
            #expect(host.role(for: Self.peer(sid: pid)) == .session(a))
            // Even the app's own program counts as the session's when it runs inside one.
            #expect(host.role(for: Self.peer(executable: beside, lineage: [999_999, pid])) == .session(a))
            // Left the session but still says it came from one: no more than it had inside.
            #expect(host.role(for: Self.peer(claimed: a)) == .restricted)
            #expect(host.role(for: Self.peer(claimed: "some-other-service-session")) == .tool)
            // Ended before it could be looked at.
            #expect(host.role(for: Self.peer(executable: nil)) == .restricted)
            // The app beside this service, with a valid signature.
            #expect(host.role(for: Self.peer(executable: beside)) == .owner)
            #expect(host.role(for: Self.peer(executable: beside, signed: false)) == .tool)
            #expect(host.role(for: Self.peer(executable: "/tmp/elsewhere/Splashdown")) == .tool)
            #expect(host.role(for: Self.peer()) == .tool)
        }
    }

    @Test func aProgramInASessionCannotReachOtherSessionsOrSecrets() async throws {
        let h = try Harness(secrets: [:])
        defer { h.cleanup() }
        let secret = SecretEntry(name: "TOKEN")
        h.client.send(.putSecrets([secret]))
        h.client.send(.setSecretValue(id: secret.id, value: "s3cret-77"))
        await h.wait("stored") { h.snapshot.workspace.secrets.first?.hasValue == true }
        let a = await h.shell(name: "a")
        let b = await h.shell(name: "b")
        let pid = try #require(h.runtime(a)?.pid)

        let inside = Harness.Probe()
        h.on { $0.addClient(inside, peer: Self.peer(lineage: [999_999, pid])) }
        defer { h.on { $0.removeClient(inside) } }
        let before = h.on { $0.workspace.sessions.count }
        h.on { host in
            host.handle(.input(session: b, data: Data("echo typed-by-a\r".utf8)), from: inside)
            for message: ClientMessage in [
                .secretValue(request: 1, id: secret.id), .secretEnv(request: 2, sessionID: b), .setSecretValue(id: secret.id, value: "x"),
                .putSecrets([]), .screenText(request: 3, sessionID: b, lines: 10), .searchOutput(request: 4, query: "s", limit: 5),
                .attach(b), .putSession(SessionSpec(contextID: host.workspace.contexts[0].id, name: "sneaky", command: "true"), start: true),
                .putAliases([AliasEntry(name: "ls", value: "rm")]), .putEnv([]), .deleteSession(b), .restartSession(b), .stopSession(b),
                .hook(sessionID: b, payload: Data(#"{"hook_event_name":"Stop"}"#.utf8)), .statusLine(sessionID: b, payload: Data("{}".utf8)),
                .notify(sessionID: b, title: "spoof", body: ""), .handoff(ctlPath: "/bin/sh"), .shutdown(killSessions: true),
            ] {
                host.handle(message, from: inside)
            }
            // Its own session's secrets it already has in its environment.
            host.handle(.secretEnv(request: 9, sessionID: a), from: inside)
        }
        let replies = inside.messages
        let refusals = replies.filter { if case .error(let text) = $0 { return text.hasPrefix("Not permitted") }; return false }
        #expect(refusals.count == 19)
        #expect(!replies.contains { if case .secretValue = $0 { return true }; return false })
        #expect(replies.contains(.secretEnv(request: 9, values: ["TOKEN": "s3cret-77"])))
        #expect(!replies.contains(.secretEnv(request: 2, values: ["TOKEN": "s3cret-77"])))
        #expect(!inside.all.contains { if case .replay = $0 { return true }; return false })
        #expect(h.on { $0.workspace.sessions.count } == before)
        #expect(h.on { $0.workspace.aliases.isEmpty })
        #expect(h.secrets.values[secret.id] == "s3cret-77")
        h.type(b, "echo b-alive\r")
        #expect(await h.screenContains(b, "b-alive"))
        #expect(!(await h.screen(b, lines: 200)).contains { $0.contains("typed-by-a") })
    }

    @Test func theCommandLineInsideASessionReportsOnlyForItsOwnSession() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let secret = SecretEntry(name: "TOKEN")
        h.client.send(.putSecrets([secret]))
        h.client.send(.setSecretValue(id: secret.id, value: "s3cret-78"))
        await h.wait("stored") { h.snapshot.workspace.secrets.first?.hasValue == true }
        let a = await h.shell(name: "a")
        let b = await h.shell(name: "b")
        h.type(a, "\"$SPLASHDOWN_CTL\" secrets-env; echo own-done\r")
        #expect(await h.screenContains(a, "export TOKEN=s3cret-78"))
        // Claiming to be the other session gets nothing.
        h.type(a, "SPLASHDOWN_SESSION_ID=\(b) \"$SPLASHDOWN_CTL\" secrets-env; echo spoof=$?\r")
        #expect(await h.screenContains(a, "spoof=0"))
        #expect(!(await h.screen(a, lines: 200)).contains { $0.hasPrefix("export TOKEN") && $0 != "export TOKEN=s3cret-78" })
        #expect((await h.screen(a, lines: 200)).filter { $0 == "export TOKEN=s3cret-78" }.count == 1)
        // No new sessions from inside one.
        h.type(a, "\"$SPLASHDOWN_CTL\" new --name from-inside -- true; echo made=$?\r")
        #expect(await h.screenContains(a, "made=1"))
        #expect(await h.screenContains(a, "Not permitted"))
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!h.snapshot.workspace.sessions.contains { $0.name == "from-inside" })
        // Its own notifications still arrive.
        h.type(a, "\"$SPLASHDOWN_CTL\" notify Built fine\r")
        await h.wait("notification") { h.events.contains { $0.0 == .notification && $0.2 == "Built" } }
    }

    @Test func aProgramOutsideSplashdownGetsSessionsWithoutSecrets() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let secret = SecretEntry(name: "TOKEN")
        h.client.send(.putSecrets([secret]))
        h.client.send(.setSecretValue(id: secret.id, value: "s3cret-79"))
        await h.wait("stored") { h.snapshot.workspace.secrets.first?.hasValue == true }
        let a = await h.shell(name: "a")
        let env = ["SPLASHDOWN_HOME": h.paths.home.path, "HOME": h.userHome, "PATH": "/usr/bin:/bin"]

        // Pretending to be a session from outside it.
        let spoof = try Self.run(Harness.ctlPath, ["secrets-env"], env: env.merging(["SPLASHDOWN_SESSION_ID": a, "SPLASHDOWN_SOCKET": h.paths.socket]) { $1 })
        #expect(spoof.status == 0)
        #expect(!spoof.out.contains("s3cret"))

        let made = try Self.run(Harness.ctlPath, ["new", "--kind", "service", "--name", "outside", "--", "echo token=[$TOKEN]; sleep 30"], env: env)
        #expect(made.status == 0)
        let id = made.out.trimmingCharacters(in: .whitespacesAndNewlines)
        await h.wait("created") { h.snapshot.workspace.session(id) != nil }
        #expect(h.snapshot.workspace.session(id)?.withholdSecrets == true)
        h.client.send(.attach(id))
        await h.wait("ran") { h.seen(id).contains("token=[") }
        #expect(h.seen(id).contains("token=[]"))
        #expect(!h.seen(id).contains("s3cret-79"))
    }

    @Test func filesLeftOpenByAnOlderVersionBecomePrivate() async throws {
        let h = try Harness(prepare: { dir in
            let state = dir.appendingPathComponent("state")
            for sub in ["logs", "shell", "vars"] {
                try? FileManager.default.createDirectory(at: state.appendingPathComponent(sub), withIntermediateDirectories: true)
                chmod(state.appendingPathComponent(sub).path, 0o755)
            }
            FileManager.default.createFile(atPath: state.appendingPathComponent("prompts.jsonl").path, contents: Data("{}\n".utf8),
                                           attributes: [.posixPermissions: 0o644])
            FileManager.default.createFile(atPath: state.appendingPathComponent("logs/old.log").path, contents: Data("x".utf8),
                                           attributes: [.posixPermissions: 0o644])
            FileManager.default.createFile(atPath: state.appendingPathComponent("shell/tool.sh").path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        })
        defer { h.cleanup() }
        func mode(_ path: String) -> mode_t {
            var info = stat()
            _ = lstat(h.paths.home.appendingPathComponent(path).path, &info)
            return info.st_mode & 0o777
        }
        #expect(mode("prompts.jsonl") == 0o600)
        #expect(mode("logs/old.log") == 0o600)
        #expect(mode("shell/tool.sh") == 0o700)
        for dir in ["", "logs", "shell", "vars"] { #expect(mode(dir) == 0o700) }
    }

    static func run(_ path: String, _ args: [String], env: [String: String]) throws -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var environment = env
        if let profiles = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_PROFILE_DIR"] {
            environment["LLVM_PROFILE_FILE"] = profiles + "/cli-%p-%m.profraw"
        }
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
