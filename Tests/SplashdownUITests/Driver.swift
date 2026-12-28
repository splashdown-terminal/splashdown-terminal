import SplashdownCore
import SplashdownDaemonKit
import Darwin
import Foundation
import Testing

/// Launches the real app against a private home and drives it with synthetic
/// keyboard and mouse events through the app's automation socket.
final class AppDriver: @unchecked Sendable {
    let home: URL
    let socket: String
    /// Added to the clean environment the app starts with.
    let extraEnvironment: [String: String]
    private(set) var process: Process?
    private let lock = NSLock()

    static let productsDir: URL = Bundle(for: AppDriver.self).bundleURL.deletingLastPathComponent()
    static let repoRoot: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var demoAgent: String { repoRoot.appendingPathComponent("scripts/demo/agent.sh").path }

    var stateDir: URL { home.appendingPathComponent("state") }
    var userHome: URL { home.appendingPathComponent("userhome") }

    /// Starts an app instance, waiting for a free slot: each instance is a full app plus its
    /// background service, and running all tests' instances at once starves them of CPU.
    /// A couple of instances are launched ahead, while they wait for a slot: launching is mostly
    /// waiting for the app to come up, which then overlaps with other tests running.
    static func start(home: URL? = nil, environment: [String: String] = [:]) async throws -> AppDriver {
        await Slots.launched.acquire()
        let driver: AppDriver
        do {
            driver = try AppDriver(home: home, environment: environment)
        } catch {
            await Slots.launched.release()
            throw error
        }
        await Slots.shared.acquire()
        return driver
    }

    private init(home existing: URL? = nil, environment: [String: String] = [:]) throws {
        home = existing ?? URL(fileURLWithPath: "/tmp/bfui-\(UUID().uuidString.prefix(8))")
        extraEnvironment = environment
        socket = home.appendingPathComponent("auto.sock").path
        try FileManager.default.createDirectory(at: userHome, withIntermediateDirectories: true)
        // A login shell adds the Mac's own folders (/etc/paths.d: Homebrew and others) to PATH. Tests
        // must behave the same whatever is installed there (a real `aider`, say), so the login files
        // of the private home set PATH again: ~/bin and the system's own folders.
        for name in [".zprofile", ".profile"] {
            let file = userHome.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: file.path) {
                try "export PATH=\"$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\n".write(to: file, atomically: true, encoding: .utf8)
            }
        }
        // Every button in the bar, so tests can click the ones hidden by default (Inbox,
        // Todos); a test that brings its own config gets the defaults.
        let config = stateDir.appendingPathComponent("config")
        if !FileManager.default.fileExists(atPath: config.path) {
            try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            try "toolbar-hidden =\n".write(to: config, atomically: true, encoding: .utf8)
        }
        try launch()
    }

    func launch() throws {
        unlink(socket)
        let p = Process()
        p.executableURL = AppDriver.productsDir.appendingPathComponent("Splashdown")
        // A clean environment: nothing from the test runner or the developer's terminal leaks in.
        let parent = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in ["USER", "LOGNAME", "TMPDIR", "LANG"] { env[key] = parent[key] }
        env["SPLASHDOWN_HOME"] = stateDir.path
        env["SPLASHDOWN_AUTOMATION"] = socket
        env["SPLASHDOWN_TEST_MODE"] = "1"
        env["SPLASHDOWN_TICK"] = "0.2" // the service's periodic work, five times as often
        env["SPLASHDOWN_ON_BATTERY"] = "0" // tests run alike on battery and on the charger
        // The service the app starts ends with the test run, even one killed before it could clean up.
        env["SPLASHDOWN_EXIT_WITH_PID"] = String(getpid())
        // A file instead of the real Keychain, which tests must never touch.
        env["SPLASHDOWN_SECRETS_FILE"] = home.appendingPathComponent("secrets.json").path
        env["HOME"] = userHome.path
        env["CFFIXED_USER_HOME"] = userHome.path // so the app itself also sees the private home
        env["SHELL"] = "/bin/zsh"
        // The private home's own ~/.zshrc, so the alias editor has a file to edit (never the real one).
        env["SPLASHDOWN_ZSHRC"] = userHome.appendingPathComponent(".zshrc").path
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        if let profiles = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_PROFILE_DIR"] {
            env["LLVM_PROFILE_FILE"] = profiles + "/ui-%p-%m.profraw"
        }
        for (key, value) in extraEnvironment { env[key] = value }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let state = try? call(["cmd": "state"]), state["connected"] as? Bool == true { return }
            usleep(30_000)
        }
        // Never leave an instance behind that nothing will stop.
        kill(p.processIdentifier, SIGKILL)
        AppDriver.waitForExit(p)
        process = nil
        let service = daemonPID
        if service > 0 { kill(service, SIGKILL) }
        throw DriverError.message("The app did not start")
    }

    enum DriverError: Error { case message(String) }

    /// One request/response over the automation socket.
    @discardableResult
    func call(_ request: [String: Any]) throws -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        guard let fd = UnixSocket.connect(socket) else { throw DriverError.message("no automation socket") }
        defer { close(fd) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = try JSONSerialization.data(withJSONObject: request)
        data.append(0x0a)
        guard UnixSocket.writeAll(fd, data) else { throw DriverError.message("write failed") }
        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while !response.contains(0x0a) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            response.append(contentsOf: chunk[0..<n])
        }
        return (try JSONSerialization.jsonObject(with: response) as? [String: Any]) ?? [:]
    }

    // MARK: Input

    func key(_ key: String, _ mods: String...) { _ = try? call(["cmd": "key", "key": key, "mods": mods]) }
    func type(_ text: String) { _ = try? call(["cmd": "type", "text": text]) }
    func enter() { key("return") }
    func run(_ command: String) { _ = try? call(["cmd": "run", "id": command]) }
    func doubleShift() { _ = try? call(["cmd": "doubleShift"]) }
    func useWindow(_ name: String) { _ = try? call(["cmd": "window", "name": name]) }

    @discardableResult
    func press(_ id: String) -> Bool { (try? call(["cmd": "press", "id": id])["ok"] as? Bool) ?? false }

    private func position(_ id: String) -> [Double]? {
        ((try? call(["cmd": "ids"]))?["ids"] as? [String: [Double]])?[id]
    }

    /// Presses on a named control, moves by `dx` (and `dy`, downwards) and lets go.
    /// Repeats until `done`: like a click, a press in a window that is not key yet can be spent on
    /// making it key, and a control that is still settling is not where it was a moment ago.
    func drag(_ id: String, by dx: Double, dy: Double = 0, steps: Int = 0, until done: () -> Bool) async {
        for _ in 0..<5 {
            var last: [Double]?, point: [Double]?
            await wait("control \(id)") {
                let now = position(id)
                if let now, now == last { point = now }
                last = now
                return point != nil
            }
            guard let point else { return }
            _ = try? call(["cmd": "drag", "x": point[0], "y": point[1], "toX": point[0] + dx, "toY": point[1] + dy, "steps": steps])
            let deadline = Date().addingTimeInterval(1)
            while Date() < deadline {
                if done() { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        Issue.record("Dragging “\(id)” had no effect — widths \(state["sidebarWidth"] ?? "") \(state["panelWidth"] ?? "") at \(position(id) ?? []) — \(diagnosis)")
    }

    /// Clicks a named control once it is on screen and has stopped moving (panels slide in).
    func click(_ id: String, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        var last: [Double]?
        while Date() < deadline {
            let now = position(id)
            if let now, now == last, press(id) { return }
            last = now
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        Issue.record("Control “\(id)” never appeared — \(diagnosis)")
    }

    /// Clicks a control until the click has taken effect. AppKit spends the first click in a
    /// window that is not key on making it key; a person's window is key when it opens, a
    /// background test instance's is not.
    func click(_ id: String, until done: () -> Bool) async {
        for _ in 0..<5 {
            await click(id)
            let deadline = Date().addingTimeInterval(0.8)
            while Date() < deadline {
                if done() { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        Issue.record("Clicking “\(id)” had no effect — \(diagnosis)")
    }

    /// Selects a session by clicking its row in the sidebar.
    func select(_ name: String) async {
        // Right after launch the sidebar may still be settling; click again if the first click missed.
        for _ in 0..<5 {
            await click("session.\(name)")
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline {
                if string("focusedName") == name && string("keyboardSession") == name { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
        Issue.record("Could not select \(name) — \(diagnosis)")
    }

    // MARK: Observation

    var state: [String: Any] { (try? call(["cmd": "state"])) ?? [:] }
    var sessions: [[String: Any]] { state["sessions"] as? [[String: Any]] ?? [] }
    var actions: [[String: Any]] { state["actions"] as? [[String: Any]] ?? [] }
    func string(_ key: String) -> String { state[key] as? String ?? "" }
    func bool(_ key: String) -> Bool { state[key] as? Bool ?? false }
    /// A session by name; names are unique per context, so the active context wins.
    func session(_ name: String) -> [String: Any]? {
        let current = state
        let all = current["sessions"] as? [[String: Any]] ?? []
        let active = current["activeContextID"] as? String ?? ""
        return all.first { $0["name"] as? String == name && $0["context"] as? String == active } ?? all.first { $0["name"] as? String == name }
    }
    func sessionID(_ name: String) -> String { session(name)?["id"] as? String ?? "" }
    var sessionNames: [String] { sessions.compactMap { $0["name"] as? String } }

    /// Text the terminal view of a session is showing (the rendering path the user sees).
    func screen(_ name: String? = nil) -> [String] {
        var request: [String: Any] = ["cmd": "screen"]
        if let name { request["session"] = sessionID(name) }
        return (try? call(request)["rows"] as? [String]) ?? []
    }

    /// Text of a session's screen as the background service sees it (works for sessions not on screen).
    func serviceScreen(_ name: String) -> [String] {
        (try? call(["cmd": "daemonScreen", "session": sessionID(name)])["rows"] as? [String]) ?? []
    }

    /// What the app looked like, for failure messages.
    var diagnosis: String {
        let s = state
        let responder = (try? call(["cmd": "focusedText"])) ?? [:]
        let sessions = (s["sessions"] as? [[String: Any]] ?? []).map { "\($0["name"] ?? "")[\($0["runState"] ?? "")]" }.joined(separator: ",")
        let contexts = (s["contexts"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ",")
        return "context=\(s["activeContext"] ?? "") contexts=\(contexts) sessions=\(sessions) focused=\(s["focusedName"] ?? "") keyboard=\(s["keyboardSession"] ?? "") " +
            "sheet=\(s["sheet"] ?? "") panel=\(s["panel"] ?? "") search=\(s["showSearch"] ?? "") settings=\(s["settingsTab"] ?? "")/\(s["settingsWindow"] ?? "") " +
            "responder=\(responder["class"] ?? "")" + picture(settingsOpen: (s["settingsWindow"] as? Int ?? 0) != 0)
    }

    /// Where pictures of failed tests are kept: the test's own folder is deleted when it ends.
    /// `SPLASHDOWN_FAIL_DIR` names another place.
    static let failuresDir: String = ProcessInfo.processInfo.environment["SPLASHDOWN_FAIL_DIR"] ?? "/tmp/splashdown-test-failures-\(getuid())"
    private static let picturesTaken = NSLock()
    nonisolated(unsafe) private static var pictureCount = 0

    /// Saves what the app looked like at a failure and says where, so whoever reads the failure
    /// (a person or an agent) can look instead of guessing. At most 40 a run: a broken build fails everywhere.
    private func picture(settingsOpen: Bool) -> String {
        let number: Int = AppDriver.picturesTaken.withLock {
            AppDriver.pictureCount += 1
            return AppDriver.pictureCount
        }
        guard number <= 40 else { return "" }
        try? FileManager.default.createDirectory(atPath: AppDriver.failuresDir, withIntermediateDirectories: true)
        let base = "\(AppDriver.failuresDir)/\(home.lastPathComponent)-\(number)"
        var saved: [String] = []
        for window in settingsOpen ? ["main", "settings"] : ["main"] {
            let path = "\(base)-\(window).png"
            if (try? call(["cmd": "snapshot", "path": path, "window": window])["ok"] as? Bool) == true { saved.append(path) }
        }
        return saved.isEmpty ? "" : " — picture: " + saved.joined(separator: " ")
    }

    /// True when a text field in the settings window has the keyboard.
    var settingsTyping: Bool { (try? call(["cmd": "focusedText"])["isTextField"] as? Bool) ?? false }

    /// Waits until a dialog is up and the terminal behind it no longer has the keyboard.
    func waitDialog(_ prefix: String) async {
        // Shown, drawn (its button is on screen), and holding the keyboard instead of the terminal.
        await wait("dialog \(prefix)") {
            string("sheet").hasPrefix(prefix) && !bool("firstResponderIsTerminal") && position("dialog.confirm") != nil
        }
    }

    /// Waits until a text field (not a terminal) has the keyboard, as after opening a dialog.
    func waitTextField() async {
        await wait("a text field to take the keyboard") { bool("typingInTextField") }
    }

    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        Issue.record("Timed out waiting for \(what) — \(diagnosis)")
        return false
    }

    @discardableResult
    func waitScreen(_ text: String, in name: String? = nil, timeout: TimeInterval = 10) async -> Bool {
        await wait("“\(text)” on screen" + (name.map { " of \($0)" } ?? ""), timeout: timeout) {
            screen(name).contains { $0.contains(text) }
        }
    }

    /// Waits until the focused session is a shell showing a prompt.
    func waitPrompt(_ name: String? = nil) async {
        await wait("shell prompt") { screen(name).contains { $0.contains("%") } }
    }

    /// Opens a shell with ⌘T and waits for its prompt.
    @discardableResult
    func newShell() async -> String {
        let before = Set(sessions.compactMap { $0["id"] as? String })
        key("t", "cmd")
        var name = ""
        await wait("new shell") {
            guard let added = sessions.first(where: { !before.contains($0["id"] as? String ?? "") }) else { return false }
            name = added["name"] as? String ?? ""
            return true
        }
        await wait("focus") { string("focusedName") == name && string("keyboardSession") == name }
        await waitPrompt(name)
        return name
    }

    /// Types a command into the focused terminal and presses Return.
    func command(_ text: String) {
        type(text)
        enter()
    }

    // MARK: Lifecycle

    func ctl(_ arguments: String...) -> String {
        let p = Process()
        p.executableURL = AppDriver.productsDir.appendingPathComponent("splashdownctl")
        p.arguments = arguments
        var env = ["SPLASHDOWN_HOME": stateDir.path, "PATH": "/usr/bin:/bin", "HOME": userHome.path]
        if let profiles = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_PROFILE_DIR"] {
            env["LLVM_PROFILE_FILE"] = profiles + "/ctl-%p-%m.profraw"
        }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        AppDriver.waitForExit(p)
        return String(decoding: data, as: UTF8.self)
    }

    /// Waits for a child to end by polling. `Process.waitUntilExit` needs a run loop
    /// and can wait forever on the threads tests run on.
    static func waitForExit(_ process: Process, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(5_000) }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            while process.isRunning { usleep(5_000) }
        }
    }

    var daemonPID: Int32 {
        Int32((try? String(contentsOf: stateDir.appendingPathComponent("daemon.pid"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    }

    /// Quits the app the way ⌘Q does; the background service keeps running.
    func quitApp() {
        _ = try? call(["cmd": "quit"])
        if let process { AppDriver.waitForExit(process) }
        process = nil
    }

    /// Kills app and service without warning, as a crash or power loss would.
    func crash() {
        let pid = daemonPID
        if let process {
            kill(process.processIdentifier, SIGKILL)
            AppDriver.waitForExit(process)
        }
        process = nil
        if pid > 0 {
            kill(pid, SIGKILL)
            for _ in 0..<100 where kill(pid, 0) == 0 { usleep(10_000) }
        }
    }

    /// Work still going on after tests returned: services winding down, folders to delete.
    private static let tidying = DispatchGroup()
    private static let waitForTidyingAtExit: Void = { atexit { _ = AppDriver.tidying.wait(timeout: .now() + 10) } }()

    func cleanup() {
        // Quitting, stopping the service and deleting the folder happen in the background: the test
        // is done, and the next one need not wait for this instance to wind down (it has its own folder).
        _ = AppDriver.waitForTidyingAtExit
        AppDriver.tidying.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            Task {
                await Slots.shared.release()
                await Slots.launched.release()
            }
            if process != nil { quitApp() }
            _ = ctl("stop", "--kill-sessions")
            let pid = daemonPID
            for _ in 0..<100 where pid > 0 && kill(pid, 0) == 0 { usleep(10_000) }
            try? FileManager.default.removeItem(at: home)
            AppDriver.tidying.leave()
        }
    }
}

/// Limits how many app instances run at the same time.
actor Slots {
    /// `SPLASHDOWN_UI_SLOTS` overrides the number (a slower or busier Mac may want fewer).
    static let shared = Slots(limit: running)
    /// Instances alive at once: those running a test, and two launched ahead that wait for a slot.
    static let launched = Slots(limit: running + 2)
    private static let running = ProcessInfo.processInfo.environment["SPLASHDOWN_UI_SLOTS"].flatMap(Int.init)
        ?? max(2, min(8, ProcessInfo.processInfo.activeProcessorCount / 2))
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { free = limit }

    func acquire() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            free += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
