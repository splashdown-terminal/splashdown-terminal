import SplashdownCore
import Darwin
import Foundation
import Security

/// Who is on the other end of a connection, as the kernel reports it when the connection is accepted.
public struct PeerInfo: Equatable, Sendable {
    public var pid: pid_t
    /// The program file, resolved. nil when the process had already ended.
    public var executable: String?
    /// The process and its parents, nearest first, up to (not including) launchd.
    public var lineage: [pid_t]
    /// The process's session (`getsid`).
    public var sid: pid_t
    /// `SPLASHDOWN_SESSION_ID` from the environment the process was started with.
    public var claimedSession: ID?
    /// Whether the running code has a valid signature that satisfies this service's own signer.
    public var signatureAccepted: Bool
    /// Which run of a program in that process this is: a process that starts another program (exec)
    /// keeps its pid and gets a new version.
    public var version: Int32
    /// Its standard input, output or error is a socket, which whoever started it may hold too.
    public var socketStandardIO: Bool

    public init(pid: pid_t, executable: String?, lineage: [pid_t], sid: pid_t, claimedSession: ID?, signatureAccepted: Bool,
                version: Int32 = 0, socketStandardIO: Bool = false) {
        self.pid = pid
        self.executable = executable
        self.lineage = lineage
        self.sid = sid
        self.claimedSession = claimedSession
        self.signatureAccepted = signatureAccepted
        self.version = version
        self.socketStandardIO = socketStandardIO
    }

    /// A process and the program run in it.
    struct Identity: Equatable {
        var pid: pid_t
        var version: Int32
    }
    var identity: Identity { Identity(pid: pid, version: version) }

    /// The process that last used the other end of the connection, which need not be the one that
    /// connected: a descriptor can be shared. nil once the other end is closed.
    static func token(of fd: Int32) -> audit_token_t? {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 ? token : nil
    }

    static func identity(of fd: Int32) -> Identity? {
        token(of: fd).map { Identity(pid: audit_token_to_pid($0), version: audit_token_to_pidversion($0)) }
    }

    /// Reads what the kernel knows about the process connected on `fd`.
    static func of(socket fd: Int32) -> PeerInfo? {
        guard let token = token(of: fd) else { return nil }
        let pid = audit_token_to_pid(token)
        guard pid > 0 else { return nil }
        let executable = ProcInfo.executablePath(pid).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        // The signature last: it holds only for this very run of the program, so what was read before
        // it by pid alone was about the same one.
        return PeerInfo(pid: pid, executable: executable, lineage: ProcInfo.lineage(pid), sid: getsid(pid),
                        claimedSession: ProcInfo.environment(pid)["SPLASHDOWN_SESSION_ID"],
                        signatureAccepted: CodeIdentity.accepts(auditToken: token, program: executable.map { ($0 as NSString).lastPathComponent }),
                        version: audit_token_to_pidversion(token), socketStandardIO: ProcInfo.hasSocketStandardIO(pid))
    }
}

/// What a connected client may do.
public enum ClientRole: Equatable, Sendable {
    /// The Splashdown app next to this service, or this process itself: everything.
    case owner
    /// A program outside every session (`splashdownctl` in another terminal, a script): list, create
    /// sessions, notify, stop and reload the service. No input, screens, secrets or settings.
    case tool
    /// A program running inside session `id` (an agent, its hooks, a shell): reports about its own
    /// session and that session's secrets, nothing about any other.
    case session(ID)
    /// A process that could not be identified (it had already ended): status reports only.
    case restricted

    var label: String {
        switch self {
        case .owner: return "the app"
        case .tool: return "a program outside Splashdown"
        case .session(let id): return "a program in session \(id)"
        case .restricted: return "an unidentified program"
        }
    }
}

extension SessionHost {
    /// The process that started this service, trusted with everything only when the service keeps
    /// its files somewhere other than the user's own Splashdown folder (tests, development). Such a home
    /// has its own Keychain item and none of the user's sessions, so nothing is given away.
    static func trustedParent(paths: SplashdownPaths) -> pid_t? {
        let parent = getppid()
        return !paths.isStandardHome && parent > 1 ? parent : nil
    }

    /// Folders the Splashdown app must run from to be trusted with everything: the one this service's
    /// own program is in (and the one `ctlPath` names, should it be a link).
    var trustedFolders: Set<String> {
        var folders = Set<String>()
        for path in [ProcInfo.executablePath(getpid()), ctlPath].compactMap({ $0 }) where path.hasPrefix("/") {
            folders.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent().path)
        }
        return folders
    }

    /// Decides what a client may do from who it is. Call on `queue`.
    func role(for peer: PeerInfo?) -> ClientRole {
        // Clients made inside this process (tests, embedding) are this process.
        guard let peer else { return .owner }
        if peer.pid == getpid() { return .owner }
        if let trustedParent, peer.pid == trustedParent { return .owner }
        // Inside a session: a descendant of the program the session started, or in its terminal session.
        // Neither can be claimed: a process cannot choose its parent or join another session.
        for (id, session) in live where session.isRunning && session.pid > 0 {
            if peer.lineage.contains(session.pid) || peer.sid == session.pid { return .session(id) }
        }
        // Started from a session but no longer under it (detached, `nohup`, double fork): it gets no more
        // than it would have had inside. Only a known session counts, so a stale value elsewhere is ignored.
        if let claimed = peer.claimedSession, live[claimed] != nil { return .restricted }
        guard let executable = peer.executable else { return .restricted }
        let url = URL(fileURLWithPath: executable)
        if url.lastPathComponent == "Splashdown", peer.signatureAccepted, !peer.socketStandardIO, trustedFolders.contains(url.deletingLastPathComponent().path) {
            return .owner
        }
        return .tool
    }

    /// Whether `role` may send `message`. Session reports are only ever about the sender's own session.
    func permits(_ message: ClientMessage, role: ClientRole, peer: PeerInfo?) -> Bool {
        if role == .owner { return true }
        switch message {
        case .hello, .ping, .proof:
            return true
        case .notify(let sessionID, _, _):
            guard let sessionID else { return true }
            if case .session(let own) = role { return own == sessionID }
            return false
        case .hook(let sessionID, _), .statusLine(let sessionID, _), .secretEnv(_, let sessionID):
            if case .session(let own) = role { return own == sessionID }
            return false
        case .putSession(let spec, _):
            // A new session only; an existing one keeps the command the user gave it.
            return role == .tool && workspace.session(spec.id) == nil
        case .shutdown:
            return role == .tool
        case .handoff(let ctlPath):
            // `splashdownctl reload` hands over to itself, and only the one installed with this service:
            // the program named here gets every session and secret.
            guard role == .tool, let peer, peer.signatureAccepted, let own = peer.executable else { return false }
            let program = URL(fileURLWithPath: own)
            guard program.lastPathComponent == "splashdownctl", trustedFolders.contains(program.deletingLastPathComponent().path) else { return false }
            return URL(fileURLWithPath: ctlPath).resolvingSymlinksInPath().path == own
        default:
            return false
        }
    }
}

/// The app's place on a connection has to be proven, not only looked up. A process can connect, share
/// the connection with another and then become the Splashdown program (exec): what the kernel reports is
/// then Splashdown, while the other process writes. So a connection that looks like the app's gets a random
/// question. Only after the answer, last touched by that same run of the program, may it do more than
/// other programs; Splashdown itself never answers on a connection it did not open.
struct UnprovenOwner {
    var question: String
    /// What it asked for in the meantime, handled in order once it is settled what it may do.
    var held: [Frame] = []
}

extension SessionHost {
    static let maxHeld = 2_000

    /// Owners known only from what the kernel says about their program have to prove it.
    func mustProve(_ peer: PeerInfo?) -> Bool {
        guard let peer else { return false }
        return peer.pid != getpid() && (trustedParent == nil || peer.pid != trustedParent)
    }

    func askForProof(_ client: HostClient) {
        let key = ObjectIdentifier(client)
        let question = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 16) }.joined(separator: "-")
        unproven[key] = UnprovenOwner(question: question)
        client.deliver(.message(ServerMessage.challenge(question)))
        queue.asyncAfter(deadline: .now() + proofTime) { [weak self, weak client] in
            guard let self, let client, self.unproven[ObjectIdentifier(client)]?.question == question else { return }
            self.settle(client, as: .tool)
            self.overdue[ObjectIdentifier(client)] = question
        }
    }

    /// The right answer after the time was up: the app was only slow (a very busy Mac). What it asked for
    /// has been refused by then, so the connection is ended and the app makes a new one, with a new question.
    func answeredLate(_ answer: String, on client: HostClient) {
        let key = ObjectIdentifier(client)
        guard overdue[key] == answer, let peer = peers[key], speaker[key] == peer.identity else { return }
        overdue[key] = nil
        SessionHost.note("the app answered late; it is asked to connect again")
        hangUp?(client)
    }

    /// Connections programs other than the app may have open at once: in one session, and in all.
    static let maxPerSession = 48, maxOthers = 160

    /// Whether one more connection is taken. The app always gets one, so nothing else can shut it out.
    func hasRoom(for peer: PeerInfo?) -> Bool {
        hasRoom(for: role(for: peer))
    }

    func hasRoom(for role: ClientRole) -> Bool {
        guard role != .owner else { return true }
        let others = clients.keys.filter { roles[$0] != .owner && unproven[$0] == nil }
        if case .session = role, others.filter({ roles[$0] == role }).count >= SessionHost.maxPerSession { return false }
        return others.count < SessionHost.maxOthers
    }

    /// Who was last heard on the client's connection, told right after each read and before what was
    /// read is handled. nil when the other end has closed.
    func heard(_ identity: PeerInfo.Identity?, on client: HostClient, look: () -> PeerInfo?) {
        let key = ObjectIdentifier(client)
        speaker[key] = identity
        guard let identity, let peer = peers[key], peer.identity != identity else { return }
        // Another process, or another program in the same one, uses the connection now. It keeps what
        // it could do only when it could have had the same by connecting itself.
        let now = look()
        peers[key] = now
        let before = roles[key] ?? .restricted
        let same = before != .owner && unproven[key] == nil && now.map { role(for: $0) } == before
        if !same {
            SessionHost.note("a connection of \(before.label) (pid \(peer.pid)) was used by another program (pid \(identity.pid)); it may only report from now on")
            settle(client, as: .restricted)
        }
    }

    /// Takes care of a frame from a client that has not proven to be the app yet. False: handle it as usual.
    func holdUntilProven(_ frame: Frame, from client: HostClient) -> Bool {
        let key = ObjectIdentifier(client)
        guard let waiting = unproven[key] else { return false }
        let message = frame.decode(ClientMessage.self)
        if case .proof(let answer) = message {
            let peer = peers[key]
            settle(client, as: answer == waiting.question && peer != nil && speaker[key] == peer?.identity ? .owner : .tool)
            return true
        }
        if waiting.held.isEmpty {
            // Anyone may say hello, and an answer to it must not wait.
            if case .hello = message { return false }
            if case .ping = message { return false }
        }
        unproven[key]?.held.append(frame)
        if waiting.held.count >= SessionHost.maxHeld { settle(client, as: .tool) }
        return true
    }

    private func settle(_ client: HostClient, as role: ClientRole) {
        let key = ObjectIdentifier(client)
        overdue[key] = nil
        let held = unproven.removeValue(forKey: key)?.held ?? []
        roles[key] = role
        for frame in held { handle(frame, from: client) }
    }
}

/// Checks the code signature of a connected process.
enum CodeIdentity {
    /// The Developer ID team this service is signed by; nil for ad-hoc and unsigned builds.
    static let ownTeam: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// What the two programs are signed as (scripts/build-app.sh), in Splashdown and in Splashdown Dev.
    static func identifiers(_ variant: AppVariant) -> [String: String] {
        ["Splashdown": variant.appIdentifier, "splashdownctl": variant.ctlIdentifier]
    }

    /// A service knows only the programs of its own app; the other app's are strangers to it.
    static func requirement(team: String, program: String?, variant: AppVariant = .current) -> String {
        let signer = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        return signer + (program.flatMap { identifiers(variant)[$0] }.map { " and identifier \"\($0)\"" } ?? "")
    }

    /// True when the process holds a valid signature and, once this service is signed with a
    /// Developer ID, one from the same team and for that very program.
    static func accepts(auditToken: audit_token_t, program: String?) -> Bool {
        var token = auditToken
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: data] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        if let team = ownTeam {
            guard SecRequirementCreateWithString(self.requirement(team: team, program: program) as CFString, [], &requirement) == errSecSuccess else { return false }
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
