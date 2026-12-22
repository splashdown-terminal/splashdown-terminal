import Foundation

public enum SplashdownProtocol {
    /// Bumped whenever the wire format changes; app and daemon must agree.
    public static let version = 2
}

/// Requests the app or CLI sends to the background service.
public enum ClientMessage: Codable, Equatable, Sendable {
    /// `changes`: the client takes `snapshotChange` after its first snapshot (older clients leave it out).
    case hello(version: Int, client: String, changes: Bool? = nil)
    case reorder(sessions: [ID], contexts: [ID])
    case putContext(WorkContext)
    case deleteContext(ID)
    case setActiveContext(ID)
    case putSession(SessionSpec, start: Bool)
    case deleteSession(ID)
    case restartSession(ID)
    case stopSession(ID)
    case attach(ID)
    case detach(ID)
    case resize(ID, cols: Int, rows: Int)
    case focus(ID?)
    /// The entries marked `system` are the lines of the ~/.zshrc block, written only when `zshrc` is
    /// the generation they were made from (`ZshrcState.generation`); without it they are left alone.
    case putAliases([AliasEntry], zshrc: Int? = nil)
    case putEnv([EnvEntry], zshrc: Int? = nil)
    case putTodos([TodoItem])
    /// Names, scopes and switches of the secrets; values travel separately and are never part of a snapshot.
    case putSecrets([SecretEntry])
    case setSecretValue(id: ID, value: String)
    case secretValue(request: Int, id: ID)
    /// The secrets that apply to a session, for a shell that is already open.
    case secretEnv(request: Int, sessionID: ID)
    /// What Claude Code hands its status line command (JSON), reported from inside a session.
    case statusLine(sessionID: ID, payload: Data)
    case dismissAction(ID)
    case dismissAllActions
    case hook(sessionID: ID, payload: Data)
    case notify(sessionID: ID?, title: String, body: String)
    case screenText(request: Int, sessionID: ID, lines: Int)
    case searchOutput(request: Int, query: String, limit: Int)
    case shutdown(killSessions: Bool)
    /// Replace the service with the copy at `ctlPath` in the same process; running sessions carry on untouched.
    case handoff(ctlPath: String)
    case ping(request: Int)
    /// What was counted for "Improve my workflow", opened with the key in the Keychain. For the app alone.
    case workflowDays(request: Int)
    /// The answer to `ServerMessage.challenge`: the same text.
    case proof(String)

    // A context was called a realm when this format was set; the old names stay on the wire so an
    // app and a service from either side of the rename still understand each other.
    enum CodingKeys: String, CodingKey {
        case hello, reorder, putContext = "putRealm", deleteContext = "deleteRealm", setActiveContext = "setActiveRealm"
        case putSession, deleteSession, restartSession, stopSession, attach, detach, resize, focus
        case putAliases, putEnv, putTodos, putSecrets, setSecretValue, secretValue, secretEnv, statusLine
        case dismissAction, dismissAllActions, hook, notify, screenText, searchOutput, shutdown, handoff, ping, workflowDays, proof
    }

    enum ReorderCodingKeys: String, CodingKey { case sessions, contexts = "realms" }
}

public struct OutputHit: Codable, Equatable, Sendable {
    public var sessionID: ID
    public var row: Int
    public var text: String
    public init(sessionID: ID, row: Int, text: String) {
        self.sessionID = sessionID
        self.row = row
        self.text = text
    }
}

public enum DaemonEvent: String, Codable, Sendable {
    case bell, commandFinished, agentWaiting, agentFinished, serviceFailed, notification
}

/// Messages from the background service.
public enum ServerMessage: Codable, Equatable, Sendable {
    /// `build` identifies the program file the service was started from (absent in older services).
    case welcome(version: Int, pid: Int32, startedAt: Date, build: String? = nil)
    case snapshot(Snapshot)
    /// What changed since the last snapshot or change this client got; only to clients that asked for it.
    case snapshotChange(SnapshotChange)
    case screenText(request: Int, lines: [String])
    case searchResults(request: Int, hits: [OutputHit])
    case event(DaemonEvent, sessionID: ID?, title: String, body: String)
    case pong(request: Int)
    case secretValue(request: Int, value: String?)
    case secretEnv(request: Int, values: [String: String])
    /// `problem` says why there are none when the counts could not be opened.
    case workflowDays(request: Int, days: [WorkflowSessionDay], problem: String?)
    /// To a client that looks like the app: it has to answer with `proof` before it is treated as the
    /// app. Clients from before this do not know the message and skip it.
    case challenge(String)
    case error(String)
}

/// Wire frame: 4-byte big-endian length, 1-byte type, payload.
public enum Frame: Equatable, Sendable {
    case json(Data)
    case output(session: ID, data: Data)
    case replay(session: ID, data: Data)
    case input(session: ID, data: Data)

    static let maxLength = 64 * 1024 * 1024

    public func encoded() -> Data {
        var body = Data()
        let type: UInt8
        switch self {
        case .json(let data):
            type = 1
            body = data
        case .output(let session, let data):
            type = 2
            body = Frame.pack(session, data)
        case .replay(let session, let data):
            type = 3
            body = Frame.pack(session, data)
        case .input(let session, let data):
            type = 4
            body = Frame.pack(session, data)
        }
        var out = Data(capacity: body.count + 5)
        let length = UInt32(body.count + 1).bigEndian
        withUnsafeBytes(of: length) { out.append(contentsOf: $0) }
        out.append(type)
        out.append(body)
        return out
    }

    static func pack(_ session: ID, _ data: Data) -> Data {
        let idBytes = Data(session.utf8)
        var out = Data(capacity: idBytes.count + data.count + 1)
        out.append(UInt8(min(255, idBytes.count)))
        out.append(idBytes.prefix(255))
        out.append(data)
        return out
    }

    static func unpack(_ body: Data) -> (ID, Data)? {
        guard let count = body.first.map(Int.init), body.count >= 1 + count else { return nil }
        let start = body.startIndex + 1
        let id = String(decoding: body[start..<(start + count)], as: UTF8.self)
        return (id, Data(body[(start + count)...]))
    }

    public static func message<T: Encodable>(_ message: T) -> Frame {
        .json((try? JSONStore.encoder().encode(message)) ?? Data())
    }

    public func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard case .json(let data) = self else { return nil }
        return try? JSONStore.decoder().decode(type, from: data)
    }
}

/// Splits a byte stream into frames; tolerates frames arriving in pieces.
public struct FrameDecoder: Sendable {
    private var buffer = Data()
    public private(set) var failed = false

    public init() {}

    public mutating func append(_ data: Data) -> [Frame] {
        guard !failed else { return [] }
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= 5 {
            let base = buffer.startIndex
            let length = Int(buffer[base]) << 24 | Int(buffer[base + 1]) << 16 | Int(buffer[base + 2]) << 8 | Int(buffer[base + 3])
            guard length >= 1, length <= Frame.maxLength else {
                failed = true
                buffer.removeAll()
                return frames
            }
            guard buffer.count >= 4 + length else { break }
            let type = buffer[base + 4]
            let body = Data(buffer[(base + 5)..<(base + 4 + length)])
            buffer = Data(buffer[(base + 4 + length)...])
            switch type {
            case 1: frames.append(.json(body))
            case 2: if let (id, data) = Frame.unpack(body) { frames.append(.output(session: id, data: data)) }
            case 3: if let (id, data) = Frame.unpack(body) { frames.append(.replay(session: id, data: data)) }
            case 4: if let (id, data) = Frame.unpack(body) { frames.append(.input(session: id, data: data)) }
            default: break // unknown frame types are skipped for forward compatibility
            }
        }
        return frames
    }
}
