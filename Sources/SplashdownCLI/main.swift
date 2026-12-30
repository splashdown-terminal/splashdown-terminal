import SplashdownCore
import SplashdownDaemonKit
import Darwin
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment
let paths = SplashdownPaths(environment: environment)
var signalSources: [any DispatchSourceProtocol] = []

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func connect() -> DaemonClient {
    let socket = environment["SPLASHDOWN_SOCKET"] ?? paths.socket
    guard let client = DaemonClient(socketPath: socket, callbackQueue: DispatchQueue(label: "cli")) else {
        fail("Splashdown is not running. Open the Splashdown app first.")
    }
    return client
}

/// Fetches the current snapshot, waiting briefly for the service to answer.
func fetchSnapshot(_ client: DaemonClient) -> Snapshot {
    let done = DispatchSemaphore(value: 0)
    var result: Snapshot?
    client.onSnapshot = { snapshot in
        if result == nil {
            result = snapshot
            done.signal()
        }
    }
    client.start(clientName: "cli")
    guard done.wait(timeout: .now() + 3) == .success, let snapshot = result else { fail("Splashdown did not answer.") }
    return snapshot
}

/// Waits until the service has read everything sent so far. The service decides what a client may do
/// from the process on the other end, so the process must still be there when it looks.
@discardableResult
func settle(_ client: DaemonClient, timeout: TimeInterval = 2) -> Bool {
    let done = DispatchSemaphore(value: 0)
    client.ping { done.signal() }
    return done.wait(timeout: .now() + timeout) == .success
}

/// What the service refused, collected while waiting for it (set before `start`).
final class Refusals: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    func watch(_ client: DaemonClient) {
        client.onError = { [self] text in
            if text.hasPrefix("Not permitted") { lock.withLock { texts.append(text) } }
        }
    }
    var first: String? { lock.withLock { texts.first } }
}

let usage = """
splashdownctl \(SplashdownVersion.current) — control \(AppVariant.current.name) from a shell

  splashdownctl list                         List contexts (workspaces) and sessions
  splashdownctl new [--kind shell|agent|service|port-forward|tool] [--name N]
                 [--cwd DIR] [--agent claude|codex|gemini|grok|aider|opencode|NAME]
                 [--port P] [--auto-restart] [--context NAME] [-- COMMAND…]
                                          Create and start a session. A single argument
                                          after -- is a shell command line; several are
                                          kept as separate words. --agent also takes the id
                                          or name of an agent from Settings > Agents
  splashdownctl notify TITLE [BODY]          Add an item to the Inbox
  splashdownctl hook                         Report an agent hook (JSON on stdin)
  splashdownctl stop [--kill-sessions]       Stop the background service
  splashdownctl reload [PATH]                Restart the background service from the installed copy;
                                          sessions keep running
  splashdownctl daemon                       Run the background service
  splashdownctl version
"""

switch arguments.first {
case "daemon":
    signal(SIGPIPE, SIG_IGN)
    signal(SIGHUP, SIG_IGN)
    // Typed in a session of the other app, which names its own folder: that app could not use this service.
    if LaunchEnvironment.namesOtherAppsHome(environment) {
        fail("SPLASHDOWN_HOME is another app's folder; this is \(AppVariant.current.name)'s service.")
    }
    let ctl = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let resolved = ctl.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: ctl) ? ctl : (Bundle.main.executablePath ?? ctl)
    let host = SessionHost(paths: paths, ctlPath: resolved)
    let server = DaemonServer(host: host)
    host.onShutdown = {
        server.stop()
        // Give children a moment to receive their hangup before the PTYs close.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }
    // Started by an older service handing over: take its sessions instead of starting new ones.
    var handoff: Handoff?
    if let flag = arguments.firstIndex(of: "--adopt"), flag + 1 < arguments.count {
        let file = URL(fileURLWithPath: arguments[flag + 1])
        handoff = JSONStore.load(Handoff.self, from: file)
        try? FileManager.default.removeItem(at: file)
        // Unreadable: drop what was inherited and bring the sessions back the ordinary way.
        if handoff == nil { for fd in Int32(3)..<4096 { close(fd) } }
    }
    do {
        try server.start(adopting: handoff)
    } catch DaemonServer.StartError.alreadyRunning {
        fail("The Splashdown background service is already running.", code: 0)
    } catch {
        fail("Could not listen on \(paths.socket)")
    }
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: host.queue)
        source.setEventHandler { host.shutdown(killSessions: false) }
        source.resume()
        signalSources.append(source)
    }
    // A throwaway service (tests, screenshots) ends with the process that started it, so one that
    // was killed before it could clean up doesn't leave the service and its shells running forever.
    // The variable is inherited through a handover, so the watch survives it too.
    if let owner = environment["SPLASHDOWN_EXIT_WITH_PID"].flatMap({ pid_t($0) }), owner > 0 {
        let source = DispatchSource.makeProcessSource(identifier: owner, eventMask: .exit, queue: host.queue)
        source.setEventHandler { host.shutdown(killSessions: true) }
        source.resume()
        signalSources.append(source)
        // Already gone before the watch began: no exit event will come.
        if kill(owner, 0) != 0 && errno == ESRCH { host.queue.async { host.shutdown(killSessions: true) } }
    }
    print("splashdown service \(SplashdownVersion.current) listening on \(paths.socket) (pid \(getpid()))")
    fflush(stdout)
    dispatchMain()

case "hook":
    // Never block or fail the agent: any problem exits quietly with success.
    guard let session = environment["SPLASHDOWN_SESSION_ID"], let socket = environment["SPLASHDOWN_SOCKET"],
          let client = DaemonClient(socketPath: socket, callbackQueue: DispatchQueue(label: "cli")) else { exit(0) }
    let payload = FileHandle.standardInput.readDataToEndOfFile()
    guard !payload.isEmpty else { exit(0) }
    client.start(clientName: "cli")
    client.send(.hook(sessionID: session, payload: payload))
    settle(client)
    exit(0)

case "statusline":
    // Claude Code's status line command. Reports the numbers to Splashdown, then shows the user's own status line.
    let payload = FileHandle.standardInput.readDataToEndOfFile()
    if !payload.isEmpty, let session = environment["SPLASHDOWN_SESSION_ID"], let socket = environment["SPLASHDOWN_SOCKET"],
       let client = DaemonClient(socketPath: socket, callbackQueue: DispatchQueue(label: "cli")) {
        client.start(clientName: "cli")
        client.send(.statusLine(sessionID: session, payload: payload))
        settle(client)
    }
    if let command = UserStatusLine.command(payload: payload, environment: environment) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe()
        process.standardInput = input
        if (try? process.run()) != nil {
            input.fileHandleForWriting.write(payload)
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }
    exit(0)

case "secrets-env":
    // Prints the session's secrets as shell assignments for `eval`. Values come from the Keychain via the service.
    guard let session = environment["SPLASHDOWN_SESSION_ID"], let socket = environment["SPLASHDOWN_SOCKET"],
          let client = DaemonClient(socketPath: socket, callbackQueue: DispatchQueue(label: "cli")) else { exit(0) }
    let done = DispatchSemaphore(value: 0)
    var values: [String: String] = [:]
    // A refusal is the whole answer: no values will follow, so there is nothing to wait for.
    client.onError = { text in if text.hasPrefix("Not permitted") { done.signal() } }
    client.start(clientName: "cli")
    client.secretEnv(session: session) { result in
        values = result
        done.signal()
    }
    _ = done.wait(timeout: .now() + 3)
    let text = AliasEnvFile.secretExports(values, fish: arguments.contains("--fish"))
    if !text.isEmpty { print(text) }
    exit(0)

case "notify":
    guard arguments.count >= 2 else { fail("usage: splashdownctl notify TITLE [BODY]") }
    let client = connect()
    client.start(clientName: "cli")
    client.send(.notify(sessionID: environment["SPLASHDOWN_SESSION_ID"], title: arguments[1],
                        body: arguments.dropFirst(2).joined(separator: " ")))
    settle(client)

case "list":
    let client = connect()
    let snapshot = fetchSnapshot(client)
    for context in snapshot.workspace.contexts {
        let active = context.id == snapshot.workspace.activeContextID ? " (active)" : ""
        print("\(context.name)\(active)")
        for session in snapshot.workspace.sessions(in: context.id) {
            let rt = snapshot.runtimes[session.id]
            var status = rt?.runState.rawValue ?? "stopped"
            if let agent = rt?.agentState, agent != .none { status += ", \(agent.label.lowercased())" }
            let cwd = rt?.cwd.map { PathDisplay.short($0) } ?? ""
            print("  \(session.kind.singular.padding(toLength: 13, withPad: " ", startingAt: 0)) \(session.name.padding(toLength: 24, withPad: " ", startingAt: 0)) \(status.padding(toLength: 22, withPad: " ", startingAt: 0)) \(cwd)")
        }
    }

case "new":
    // Read every option before talking to the service, so a typo is reported even when it is not running.
    var kind = SessionKind.shell
    var name = "", cwd: String? = FileManager.default.currentDirectoryPath
    var agent: AgentKind?, port: Int?, autoRestart = false
    let catalog = ConfigFile.load(paths: paths).agentCatalog
    var contextName: String?
    var command: String?
    var index = 1
    func value() -> String {
        index += 1
        guard index < arguments.count else { fail("Missing value for \(arguments[index - 1])") }
        return arguments[index]
    }
    while index < arguments.count {
        switch arguments[index] {
        case "--kind":
            let raw = value()
            guard let k = SessionKind(rawValue: raw == "port-forward" ? "portForward" : raw) else { fail("Unknown kind \(raw)") }
            kind = k
        case "--name": name = value()
        case "--cwd":
            // Relative to where splashdownctl runs, not to wherever the service happens to be.
            let raw = (value() as NSString).expandingTildeInPath
            let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            cwd = URL(fileURLWithPath: raw, relativeTo: base).standardizedFileURL.path
        case "--agent":
            let raw = value()
            // A built-in agent or one of the user's own (Settings > Agents), by id or by name.
            guard let a = catalog.find(raw) else {
                fail("Unknown agent \(raw). Known: \(catalog.definitions.map(\.id).joined(separator: ", "))")
            }
            agent = a
            kind = .agent
        case "--port":
            let raw = value()
            guard let p = Int(raw), (1...65535).contains(p) else { fail("Invalid port \(raw): expected a number from 1 to 65535") }
            port = p
        case "--auto-restart": autoRestart = true
        case "--context", "--realm": contextName = value() // --realm: the name before the rename
        case "--":
            // One argument is a whole shell command line (`-- "npm run dev"`) and is used as written.
            // Several are separate words: each is quoted so it keeps its boundaries in the shell.
            let words = Array(arguments[(index + 1)...])
            command = words.count == 1 ? words[0] : words.map(ShellQuote.quote).joined(separator: " ")
            index = arguments.count
        default:
            fail("Unknown option \(arguments[index])\n\n\(usage)")
        }
        index += 1
    }
    let client = connect()
    let refusals = Refusals()
    refusals.watch(client)
    let snapshot = fetchSnapshot(client)
    var context = snapshot.workspace.activeContext
    if let wanted = contextName {
        guard let found = snapshot.workspace.contexts.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else { fail("No context named \(wanted)") }
        context = found
    }
    guard let context else { fail("No context available") }
    if kind == .agent && agent == nil { agent = catalog.detect(commandLine: command ?? "") ?? .claude }
    if name.isEmpty { name = snapshot.workspace.uniqueName(agent.map(catalog.name(of:)) ?? kind.singular, in: context.id) }
    let spec = SessionSpec(contextID: context.id, kind: kind, name: name, command: command, cwd: cwd, agent: agent,
                           autoRestart: autoRestart, port: port)
    client.send(.putSession(spec, start: true))
    settle(client)
    if let refused = refusals.first {
        fail("\(refused). Sessions can be created from the app, or from a terminal outside Splashdown.")
    }
    print(spec.id)

case "stop":
    let client = connect()
    client.start(clientName: "cli")
    settle(client)
    client.send(.shutdown(killSessions: arguments.contains("--kill-sessions")))
    client.flush()
    usleep(200_000)

case "reload":
    // Replace the running service with the installed copy; sessions keep running.
    let ctl = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    let target: String
    if arguments.count > 2 {
        fail("usage: splashdownctl reload [/absolute/path/to/splashdownctl]")
    } else if arguments.count == 2 {
        // Only an explicit program to hand over to; anything else is a mistake, not a path.
        let wanted = arguments[1]
        var isDirectory: ObjCBool = false
        guard wanted.hasPrefix("/"), FileManager.default.fileExists(atPath: wanted, isDirectory: &isDirectory),
              !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: wanted) else {
            fail("splashdownctl reload: \(wanted) is not an absolute path to an executable splashdownctl")
        }
        target = wanted
    } else {
        target = ctl.hasPrefix("/") ? ctl : (Bundle.main.executablePath ?? ctl)
    }
    let client = connect()
    let refused = DispatchSemaphore(value: 0)
    client.start(clientName: "cli")
    client.send(.handoff(ctlPath: target))
    client.ping { refused.signal() } // only a service that did not hand over still answers
    if refused.wait(timeout: .now() + 1.5) == .success { fail("The background service could not hand over to \(target).") }

case "version", "--version", "-v":
    print(SplashdownVersion.current)

case "help", "--help", "-h", nil:
    print(usage)

default:
    fail("Unknown command \(arguments[0])\n\n\(usage)")
}
