import SplashdownCore
import Darwin
import Foundation

public enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    public static func connect(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // Not for the programs this one starts: the connection is this process's alone.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard ok else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Listens at `path`, replacing a stale socket there. Refuses when something other than a socket is in the way.
    public static func listen(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else { return nil }
            unlink(path)
        } else if errno != ENOENT {
            return nil
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // Created owner-only, so the socket is never reachable by others, not even briefly before chmod.
        // (umask is process-wide; it is changed only for the bind.)
        let previousMask = umask(0o077)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        umask(previousMask)
        guard ok, Darwin.listen(fd, 64) == 0 else {
            close(fd)
            return nil
        }
        chmod(path, 0o600)
        return fd
    }

    /// Whether `fd` is the socket bound at `path` (macOS cannot be asked whether a socket is listening).
    public static func isBound(_ fd: Int32, to path: String) -> Bool {
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { return false }
        var addr = sockaddr_un()
        var length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) == 0 }
        }
        guard ok, addr.sun_family == sa_family_t(AF_UNIX) else { return false }
        let bound = withUnsafeBytes(of: &addr.sun_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return bound == path
    }

    /// Writes everything or reports failure. Blocks; call off the shared queues.
    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool { writeAll(fd, data, while: { true }) }

    /// Like `writeAll`, but gives up as soon as `alive` says the connection is finished.
    static func writeAll(_ fd: Int32, _ data: Data, while alive: () -> Bool) -> Bool {
        var offset = 0
        let count = data.count
        return data.withUnsafeBytes { raw -> Bool in
            while offset < count {
                guard alive() else { return false }
                let n = Darwin.write(fd, raw.baseAddress! + offset, count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

/// A connected socket whose number is released exactly once, and never while it may still be in use:
/// `close` runs on the connection's write queue, so no write is in flight, and `shutdown` (which only
/// ends the connection) is never applied to a number that has been released and may belong to something else.
final class SocketDescriptor: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var released = false

    init(_ fd: Int32) { self.fd = fd }

    var isReleased: Bool {
        lock.lock()
        defer { lock.unlock() }
        return released
    }

    /// Ends the connection, waking a blocked read or write. Safe from any thread.
    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if !released { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    }

    /// Releases the descriptor. Call on the write queue, after reading has stopped.
    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { return }
        released = true
        _ = Darwin.close(fd)
    }
}

/// One connected app or CLI.
final class SocketClient: HostClient {
    /// Output waiting for a client that has stopped reading. Beyond this it is disconnected (it reconnects
    /// and replays from the log). Generous: an attach replay alone can be several megabytes, and a client
    /// that is reading keeps this near zero even under output like `yes`.
    static let maxQueuedBytes = 64 * 1024 * 1024

    let descriptor: SocketDescriptor
    var fd: Int32 { descriptor.fd }
    let writeQueue = DispatchQueue(label: "io.github.splashdown-terminal.splashdown.client.write")
    var readSource: DispatchSourceRead?
    var decoder = FrameDecoder()
    /// Runs when the client falls too far behind (on the delivering thread); the server drops it.
    var onOverflow: (() -> Void)?
    private var closed = false
    private var queuedBytes = 0
    private let lock = NSLock()

    private let maxQueuedBytes: Int

    init(fd: Int32, maxQueuedBytes: Int = SocketClient.maxQueuedBytes) {
        descriptor = SocketDescriptor(fd)
        self.maxQueuedBytes = maxQueuedBytes
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func deliver(_ frame: Frame) {
        let data = frame.encoded()
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        queuedBytes += data.count
        let overflow = queuedBytes > maxQueuedBytes
        if overflow { closed = true }
        lock.unlock()
        if overflow {
            // Wakes a write blocked on the stalled client; the server then drops it.
            descriptor.shutdown()
            onOverflow?()
            return
        }
        writeQueue.async { [self] in
            defer {
                lock.lock()
                queuedBytes -= data.count
                lock.unlock()
            }
            guard !isClosed else { return }
            if !UnixSocket.writeAll(fd, data, while: { !isClosed }) {
                markClosed()
                descriptor.shutdown()
            }
        }
    }

    func markClosed() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    /// Releases the descriptor once every write already queued has finished or been skipped.
    func closeWhenIdle() {
        writeQueue.async { [descriptor] in descriptor.close() }
    }
}

/// Accepts connections on the unix socket and feeds them to the host.
public final class DaemonServer {
    public let host: SessionHost
    var listenFD: Int32 = -1
    var acceptSource: DispatchSourceRead?
    var clients: [Int32: SocketClient] = [:]

    public init(host: SessionHost) { self.host = host }

    public enum StartError: Error, Equatable { case alreadyRunning, cannotListen }

    /// Starts listening. Fails when another service already owns the socket.
    /// With a `handoff` from the service this process replaced, its socket and sessions are taken over.
    public func start(adopting handoff: Handoff? = nil) throws {
        let path = host.paths.socket
        // Read while the program on disk is still the one that runs.
        _ = CodeIdentity.ownTeam
        let fd: Int32
        if let inherited = handoff?.listenFD, UnixSocket.isBound(inherited, to: path) {
            fd = inherited
            _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC)
        } else {
            if let existing = UnixSocket.connect(path) {
                close(existing)
                throw StartError.alreadyRunning
            }
            guard let fresh = UnixSocket.listen(path) else { throw StartError.cannotListen }
            fd = fresh
        }
        // A client that has already hung up cannot be given SO_NOSIGPIPE (macOS refuses it), so a write
        // to it would end the whole process. Writes report the failure instead.
        signal(SIGPIPE, SIG_IGN)
        listenFD = fd
        host.listenFD = fd
        host.hangUp = { [weak self] client in
            // Not from within the handling of what was just read.
            self?.host.queue.async {
                guard let self, let client = client as? SocketClient, self.clients[client.fd] === client else { return }
                self.drop(client)
            }
        }
        try? AtomicFile.write("\(getpid())\n", to: host.paths.pidFile)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: host.queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        acceptSource = source
        host.queue.sync { host.start(adopting: handoff) }
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
            unlink(host.paths.socket)
            try? FileManager.default.removeItem(at: host.paths.pidFile)
        }
        for (_, client) in clients {
            client.markClosed()
            client.readSource?.cancel()
        }
        clients.removeAll()
    }

    func accept() {
        let fd = Darwin.accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // Who connected decides what it may do. A process that has already ended cannot be identified.
        let peer = PeerInfo.of(socket: fd) ?? PeerInfo(pid: -1, executable: nil, lineage: [], sid: -1, claimedSession: nil,
                                                      signatureAccepted: false)
        guard host.hasRoom(for: peer) else {
            SessionHost.note("too many connections from \(host.role(for: peer).label) (pid \(peer.pid)); refused one")
            close(fd)
            return
        }
        let client = SocketClient(fd: fd)
        clients[fd] = client
        host.addClient(client, peer: peer)
        client.onOverflow = { [weak self, weak client] in
            self?.host.queue.async {
                guard let self, let client, self.clients[client.fd] === client else { return }
                SessionHost.note("a client stopped reading; disconnected it")
                self.drop(client)
            }
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: host.queue)
        source.setEventHandler { [weak self, weak client] in
            guard let self, let client else { return }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 {
                self.drop(client)
                return
            }
            self.host.heard(PeerInfo.identity(of: fd), on: client) { PeerInfo.of(socket: fd) }
            for frame in client.decoder.append(Data(buffer[0..<n])) { self.host.handle(frame, from: client) }
            if client.decoder.failed { self.drop(client) }
        }
        // The read side is done; the number is released after any write in progress.
        source.setCancelHandler { client.closeWhenIdle() }
        source.resume()
        client.readSource = source
    }

    func drop(_ client: SocketClient) {
        client.markClosed()
        client.onOverflow = nil
        host.removeClient(client)
        client.readSource?.cancel()
        client.readSource = nil
        clients[client.fd] = nil
    }
}

/// Connection from the app (or CLI, or a test) to the background service.
public final class DaemonClient {
    public var onSnapshot: ((Snapshot) -> Void)?
    public var onOutput: ((ID, Data, _ isReplay: Bool) -> Void)?
    public var onEvent: ((DaemonEvent, ID?, String, String) -> Void)?
    public var onWelcome: ((Int, Int32) -> Void)?
    /// Protocol version and the identity of the program file the service runs from.
    public var onWelcomeBuild: ((Int, String?) -> Void)?
    public var onDisconnect: (() -> Void)?
    /// A request the service could not carry out or did not permit.
    public var onError: ((String) -> Void)?

    let descriptor: SocketDescriptor
    var fd: Int32 { descriptor.fd }
    let callbackQueue: DispatchQueue
    let readQueue = DispatchQueue(label: "io.github.splashdown-terminal.splashdown.client.read")
    let writeQueue = DispatchQueue(label: "io.github.splashdown-terminal.splashdown.client.send")
    var decoder = FrameDecoder()
    var source: DispatchSourceRead?
    private let lock = NSLock()
    private var nextRequest = 1
    private var screenCallbacks: [Int: ([String]) -> Void] = [:]
    private var searchCallbacks: [Int: ([OutputHit]) -> Void] = [:]
    private var pingCallbacks: [Int: () -> Void] = [:]
    private var secretCallbacks: [Int: (String?) -> Void] = [:]
    private var secretEnvCallbacks: [Int: ([String: String]) -> Void] = [:]
    private var workflowCallbacks: [Int: ([WorkflowSessionDay], String?) -> Void] = [:]
    private var closed = false
    /// The service's state as last received, which each `snapshotChange` is made on. Callback queue only.
    private var current: Snapshot?
    /// Set when a change did not fit `current`: the rest of that read is not handled. Callback queue only.
    private var outOfStep = false

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public init?(socketPath: String, callbackQueue: DispatchQueue = .main) {
        guard let fd = UnixSocket.connect(socketPath) else { return nil }
        descriptor = SocketDescriptor(fd)
        self.callbackQueue = callbackQueue
    }

    deinit { close() }

    /// Begins reading; set the callbacks first.
    public func start(clientName: String = "app") {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        // Released on the write queue, so it cannot be closed under a write in progress.
        let descriptor = self.descriptor, writeQueue = self.writeQueue
        source.setCancelHandler { writeQueue.async { descriptor.close() } }
        source.resume()
        self.source = source
        send(.hello(version: SplashdownProtocol.version, client: clientName, changes: true))
    }

    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        if let source {
            source.cancel()
        } else {
            writeQueue.async { [descriptor] in descriptor.close() }
        }
        source = nil
    }

    func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 262_144)
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 {
            source?.cancel()
            source = nil
            lock.lock()
            let wasClosed = closed
            closed = true
            lock.unlock()
            if !wasClosed { callbackQueue.async { [weak self] in self?.onDisconnect?() } }
            return
        }
        var frames = decoder.append(Data(buffer[0..<n]))
        // Answered here and at once: the callback queue may be busy (the app's main thread).
        frames.removeAll { frame in
            guard case .json(let data) = frame, data.starts(with: Data(#"{"challenge""#.utf8)),
                  case .challenge(let question)? = frame.decode(ServerMessage.self) else { return false }
            send(.proof(question))
            return true
        }
        guard !frames.isEmpty else { return }
        callbackQueue.async { [weak self] in
            guard let self else { return }
            // A client that gave up (out of step with the service) handles nothing more. Frames read
            // before the service hung up are still handled.
            for frame in frames where !self.outOfStep { self.dispatch(frame) }
        }
    }

    func dispatch(_ frame: Frame) {
        switch frame {
        case .output(let id, let data): onOutput?(id, data, false)
        case .replay(let id, let data): onOutput?(id, data, true)
        case .json:
            guard let message = frame.decode(ServerMessage.self) else { return }
            switch message {
            case .welcome(let version, let pid, _, let build):
                onWelcome?(version, pid)
                onWelcomeBuild?(version, build)
            case .snapshot(let snapshot):
                current = snapshot
                onSnapshot?(snapshot)
            case .snapshotChange(let change):
                guard let old = current, let snapshot = change.applied(to: old) else {
                    // Out of step with the service, which should never happen: connect again for a whole snapshot.
                    outOfStep = true
                    close()
                    onDisconnect?()
                    return
                }
                current = snapshot
                onSnapshot?(snapshot)
            case .event(let event, let id, let title, let body): onEvent?(event, id, title, body)
            case .screenText(let request, let lines): take(&screenCallbacks, request)?(lines)
            case .searchResults(let request, let hits): take(&searchCallbacks, request)?(hits)
            case .pong(let request): take(&pingCallbacks, request)?()
            case .secretValue(let request, let value): take(&secretCallbacks, request)?(value)
            case .secretEnv(let request, let values): take(&secretEnvCallbacks, request)?(values)
            case .workflowDays(let request, let days, let problem): take(&workflowCallbacks, request)?(days, problem)
            case .challenge: break // answered as it was read
            case .error(let text): onError?(text)
            }
        case .input: break
        }
    }

    private func take<T>(_ table: inout [Int: T], _ key: Int) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return table.removeValue(forKey: key)
    }

    private func register<T>(_ table: inout [Int: T], _ callback: T) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let id = nextRequest
        nextRequest += 1
        table[id] = callback
        return id
    }

    public func send(_ message: ClientMessage) { send(frame: .message(message)) }

    public func sendInput(_ session: ID, _ data: Data) { send(frame: .input(session: session, data: data)) }

    func send(frame: Frame) {
        let data = frame.encoded()
        writeQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            _ = UnixSocket.writeAll(self.fd, data, while: { !self.isClosed })
        }
    }

    public func screenText(_ session: ID, lines: Int = 30, _ completion: @escaping ([String]) -> Void) {
        send(.screenText(request: register(&screenCallbacks, completion), sessionID: session, lines: lines))
    }

    public func searchOutput(_ query: String, limit: Int = 60, _ completion: @escaping ([OutputHit]) -> Void) {
        send(.searchOutput(request: register(&searchCallbacks, completion), query: query, limit: limit))
    }

    /// What was counted for "Improve my workflow".
    public func workflowDays(_ completion: @escaping ([WorkflowSessionDay], String?) -> Void) {
        send(.workflowDays(request: register(&workflowCallbacks, completion)))
    }

    /// The stored value of a secret, for showing it in the editor.
    public func secretValue(_ id: ID, _ completion: @escaping (String?) -> Void) {
        send(.secretValue(request: register(&secretCallbacks, completion), id: id))
    }

    public func secretEnv(session: ID, _ completion: @escaping ([String: String]) -> Void) {
        send(.secretEnv(request: register(&secretEnvCallbacks, completion), sessionID: session))
    }

    public func ping(_ completion: @escaping () -> Void) {
        send(.ping(request: register(&pingCallbacks, completion)))
    }

    /// Blocks until queued messages have been written (used by the CLI before exiting).
    public func flush() { writeQueue.sync {} }
}

public enum DaemonLauncher {
    /// Makes sure the background service is running, starting it detached when needed.
    public static func ensureRunning(paths: SplashdownPaths, ctlPath: String, timeout: TimeInterval = 6) -> Bool {
        if let fd = UnixSocket.connect(paths.socket) {
            close(fd)
            return true
        }
        try? paths.ensure()
        guard spawnDetached(ctlPath, ["daemon"], logFile: paths.daemonLog.path,
                            extraEnvironment: ["SPLASHDOWN_HOME": paths.home.path]) else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let fd = UnixSocket.connect(paths.socket) {
                close(fd)
                return true
            }
            usleep(20_000)
        }
        return false
    }

    /// Starts a process in its own session so it outlives the caller.
    @discardableResult
    public static func spawnDetached(_ path: String, _ arguments: [String], logFile: String, extraEnvironment: [String: String]) -> Bool {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, logFile, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var env = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { env[key] = value }
        var cArgs: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) }
        cArgs.append(nil)
        var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        cEnv.append(nil)
        defer {
            for p in cArgs { free(p) }
            for p in cEnv { free(p) }
        }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attr, cArgs, cEnv) == 0 else { return false }
        // Collect the child when it eventually exits so it does not linger as a zombie of this process.
        let child = pid
        let reaper = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .global(qos: .utility))
        reaper.setEventHandler {
            var status: Int32 = 0
            waitpid(child, &status, WNOHANG)
            reaper.cancel()
        }
        reaper.resume()
        return true
    }
}
