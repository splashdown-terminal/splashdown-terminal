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

    public init(pid: pid_t, executable: String?, lineage: [pid_t], sid: pid_t, claimedSession: ID?, signatureAccepted: Bool) {
        self.pid = pid
        self.executable = executable
        self.lineage = lineage
        self.sid = sid
        self.claimedSession = claimedSession
        self.signatureAccepted = signatureAccepted
    }

    /// Reads what the kernel knows about the process connected on `fd`.
    static func of(socket fd: Int32) -> PeerInfo? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        let haveToken = getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLength) == 0
        let executable = ProcInfo.executablePath(pid).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        return PeerInfo(pid: pid, executable: executable, lineage: ProcInfo.lineage(pid), sid: getsid(pid),
                        claimedSession: ProcInfo.environment(pid)["SPLASHDOWN_SESSION_ID"],
                        signatureAccepted: haveToken && CodeIdentity.accepts(auditToken: token))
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
        if url.lastPathComponent == "Splashdown", peer.signatureAccepted, trustedFolders.contains(url.deletingLastPathComponent().path) {
            return .owner
        }
        return .tool
    }

    /// Whether `role` may send `message`. Session reports are only ever about the sender's own session.
    func permits(_ message: ClientMessage, role: ClientRole, peer: PeerInfo?) -> Bool {
        if role == .owner { return true }
        switch message {
        case .hello, .ping:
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
            // `splashdownctl reload` hands over to itself; any other program needs the app.
            guard role == .tool, let own = peer?.executable else { return false }
            return URL(fileURLWithPath: ctlPath).resolvingSymlinksInPath().path == own
        default:
            return false
        }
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

    /// True when the process holds a valid signature and, once this service is signed with a
    /// Developer ID, one from the same team.
    static func accepts(auditToken: audit_token_t) -> Bool {
        var token = auditToken
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: data] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        if let team = ownTeam {
            let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
