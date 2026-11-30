import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// A real background service on a private socket with an isolated home, plus one connected client.
final class Harness: @unchecked Sendable {
    let home: URL
    let paths: SplashdownPaths
    let host: SessionHost
    let server: DaemonServer
    let shellPath: String
    let secrets = MemorySecretStore()
    /// Where the key that opens the workflow counts is put.
    let workflowKeys = MemorySecretStore()
    private(set) var client: DaemonClient!
    private let lock = NSLock()
    private var _snapshot = Snapshot()
    private var _output: [ID: Data] = [:]
    private var _replay: [ID: Data] = [:]
    private var _events: [(DaemonEvent, ID?, String, String)] = []
    private var stopped = false

    var snapshot: Snapshot { lock.withLock { _snapshot } }
    var events: [(DaemonEvent, ID?, String, String)] { lock.withLock { _events } }
    func output(_ id: ID) -> String { lock.withLock { String(decoding: _output[id] ?? Data(), as: UTF8.self) } }
    func replay(_ id: ID) -> String { lock.withLock { String(decoding: _replay[id] ?? Data(), as: UTF8.self) } }
    /// Everything this client received for a session: the replay at attach plus live output.
    func seen(_ id: ID) -> String { replay(id) + output(id) }
    func clearOutput(_ id: ID) { lock.withLock { _output[id] = nil; _replay[id] = nil } }
    var contextID: ID { host.queue.sync { host.workspace.contexts[0].id } }

    /// `config` becomes Splashdown's settings file; `prepare` runs before the service loads anything.
    init(home existing: URL? = nil, shell: String? = "/bin/zsh", config: String? = nil,
         secrets stored: [ID: String] = [:], configure: ((SessionHost) -> Void)? = nil, prepare: ((URL) -> Void)? = nil) throws {
        secrets.values = stored
        let dir = existing ?? URL(fileURLWithPath: "/tmp/bf-\(UUID().uuidString.prefix(8))")
        home = dir
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("userhome"), withIntermediateDirectories: true)
        // Scripts in ~/bin are on PATH inside sessions.
        let zshenv = dir.appendingPathComponent("userhome/.zshenv")
        if !FileManager.default.fileExists(atPath: zshenv.path) {
            try "export PATH=\"$HOME/bin:$PATH\"\n".write(to: zshenv, atomically: true, encoding: .utf8)
        }
        // A login shell adds the Mac's own folders (/etc/paths.d: Homebrew and others) to PATH, ahead of
        // ~/bin. Tests must behave the same whatever is installed there (a real `codex`, say), so the
        // login files of the isolated home set PATH again: the stand-ins in ~/bin and the system's own.
        for name in [".zprofile", ".profile"] {
            let file = dir.appendingPathComponent("userhome/\(name)")
            if !FileManager.default.fileExists(atPath: file.path) {
                try "export PATH=\"$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\n".write(to: file, atomically: true, encoding: .utf8)
            }
        }
        prepare?(dir)
        paths = SplashdownPaths(home: dir.appendingPathComponent("state"))
        if let config {
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            try config.write(to: paths.configFile, atomically: true, encoding: .utf8)
        }
        var env: [String: String] = [
            "HOME": dir.appendingPathComponent("userhome").path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "CLAUDECODE": "1",
            "GHOSTTY_RESOURCES_DIR": "/x",
        ]
        env["USER"] = NSUserName()
        // Under scripts/coverage.sh the CLI processes started inside sessions report coverage too.
        if let profiles = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_PROFILE_DIR"] {
            env["LLVM_PROFILE_FILE"] = profiles + "/hook-%p-%m.profraw"
        }
        // Secrets stay in memory: tests never touch the real Keychain.
        host = SessionHost(paths: paths, ctlPath: Harness.ctlPath, environment: env, secretStore: secrets, workflowKeys: workflowKeys)
        host.shellOverride = shell
        host.tickInterval = 0.2
        host.cpuTicks = 2 // CPU measured every 0.4 s, so tests about it wait less
        // Turns read off the screen end, and hung-up processes are killed, sooner than for users:
        // tests wait for both, and a stand-in redraws in one go, never mid-turn.
        host.screenSettle = 0.6
        host.killGrace = 0.5
        // Tests run alike on battery and on the charger.
        host.onBattery = { false }
        self.shellPath = shell ?? "/bin/zsh"
        configure?(host)
        server = DaemonServer(host: host)
        try server.start()
        client = try connect()
    }

    static var ctlPath: String {
        // Tests run from .build/<config>/…xctest; the CLI sits beside it.
        var url = Bundle(for: Harness.self).bundleURL
        url.deleteLastPathComponent()
        return url.appendingPathComponent("splashdownctl").path
    }

    func connect() throws -> DaemonClient {
        let c = try #require(DaemonClient(socketPath: paths.socket, callbackQueue: DispatchQueue(label: "test.client")))
        c.onSnapshot = { [weak self] s in self?.lock.withLock { self?._snapshot = s } }
        c.onOutput = { [weak self] id, data, isReplay in
            self?.lock.withLock {
                if isReplay { self?._replay[id, default: Data()].append(data) } else { self?._output[id, default: Data()].append(data) }
            }
        }
        c.onEvent = { [weak self] e, id, t, b in self?.lock.withLock { self?._events.append((e, id, t, b)) } }
        c.start(clientName: "test")
        return c
    }

    var userHome: String { home.appendingPathComponent("userhome").path }

    /// Writes an executable script into the isolated home's `bin` folder.
    static func script(_ dir: URL, _ name: String, _ body: String) {
        let bin = dir.appendingPathComponent("userhome/bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let url = bin.appendingPathComponent(name)
        try? body.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
    }

    /// Stops the service; sessions die as they would at shutdown or reboot.
    func stop(killSessions: Bool = false) {
        guard !stopped else { return }
        stopped = true
        client.close()
        host.queue.sync { host.shutdown(killSessions: killSessions) }
        // Let the hung-up processes be reaped so nothing writes after "power off".
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, host.queue.sync(execute: { host.live.values.contains { $0.isRunning } }) { usleep(5_000) }
        server.stop()
    }

    func on<T>(_ body: (SessionHost) -> T) -> T { host.queue.sync { body(host) } }

    /// The conversation id saved with a session, once there is one.
    func conversation(_ id: ID) async -> String? {
        await wait("conversation id") { snapshot.workspace.session(id)?.agentSessionID != nil }
        return snapshot.workspace.session(id)?.agentSessionID
    }

    func actions(_ id: ID) -> [ActionItem] { snapshot.actions.filter { $0.sessionID == id } }
    func runtime(_ id: ID) -> SessionRuntime? { snapshot.runtimes[id] }

    func cleanup() {
        stop()
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 8, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("Timed out waiting for \(what)")
        return false
    }

    /// Creates a session, attaches and waits until it runs.
    @discardableResult
    func open(_ spec: SessionSpec, attach: Bool = true) async -> ID {
        client.send(.putSession(spec, start: true))
        await wait("session \(spec.name) running") { snapshot.runtimes[spec.id]?.runState == .running }
        if attach { client.send(.attach(spec.id)) }
        return spec.id
    }

    func shell(name: String = "sh", cwd: String? = nil, context: ID? = nil, attach: Bool = true) async -> ID {
        let id = await open(SessionSpec(contextID: context ?? contextID, kind: .shell, name: name, cwd: cwd), attach: attach)
        await prompt(id)
        return id
    }

    /// Waits until the shell has drawn its first prompt (it printed something and nothing is running).
    func prompt(_ id: ID) async {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if output(id).contains("\u{1b}]133;A") || replay(id).contains("\u{1b}]133;A") { return }
            if await screen(id).contains(where: { !$0.isEmpty }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("Shell never showed a prompt")
    }

    /// A recording client that talks to the host directly, without a socket.
    final class Probe: HostClient, @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [Frame] = []
        func deliver(_ frame: Frame) { lock.withLock { frames.append(frame) } }
        var messages: [ServerMessage] { lock.withLock { frames.compactMap { $0.decode(ServerMessage.self) } } }
        var all: [Frame] { lock.withLock { frames } }
    }

    static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    func type(_ id: ID, _ text: String) {
        client.sendInput(id, Data(text.utf8))
    }

    func screen(_ id: ID, lines: Int = 30) async -> [String] {
        await withCheckedContinuation { continuation in
            client.screenText(id, lines: lines) { continuation.resume(returning: $0) }
        }
    }

    func screenContains(_ id: ID, _ text: String, timeout: TimeInterval = 8) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await screen(id, lines: 200).contains(where: { $0.contains(text) }) { return true }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        Issue.record("Screen never showed “\(text)”")
        return false
    }
}
