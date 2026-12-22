import Foundation

/// What the app must not keep from the program that started it.
///
/// A session's terminal gives every program in it `SPLASHDOWN_SESSION_ID` and `SPLASHDOWN_SOCKET`, and
/// `open` passes the caller's environment on. So an app started from inside a session (an agent
/// "restarting Splashdown", say) claims to be that session. The service limits a process that claims a
/// session but is not running under it to status reports, which leaves the app connected with every
/// terminal empty. The app therefore starts itself again without these before doing anything else.
public enum LaunchEnvironment {
    /// Standard input, output and error that are sockets are replaced with /dev/null: whoever started
    /// the app can hold the other half, or the same one, and the service trusts no program like that.
    public static func dropSocketStandardIO() {
        for fd in Int32(0)...2 {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { continue }
            let null = open("/dev/null", O_RDWR)
            guard null >= 0 else { continue }
            dup2(null, fd)
            close(null)
        }
    }

    public static let sessionKeys = ["SPLASHDOWN_SESSION_ID", "SPLASHDOWN_SOCKET"]

    /// The environment to start again with, or nil when this one is fine as it is.
    public static func withoutSession(_ environment: [String: String]) -> [String: String]? {
        guard sessionKeys.contains(where: { environment[$0] != nil }) else { return nil }
        var cleaned = environment
        for key in sessionKeys { cleaned[key] = nil }
        return cleaned
    }

    /// The message to show for an error the service sent, when it means the app is not trusted.
    public static func refusalNotice(forServiceError text: String) -> String? {
        guard text.hasPrefix("Not permitted") else { return nil }
        return "The background service did not recognise this copy of Splashdown, so terminals stay empty. "
            + "Quit it (⌘Q, sessions keep running) and open Splashdown from the Dock or Finder."
    }
}
