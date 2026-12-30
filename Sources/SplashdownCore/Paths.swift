import CryptoKit
import Foundation

/// Where Splashdown keeps its files. `SPLASHDOWN_HOME` relocates everything (used by tests).
public struct SplashdownPaths: Equatable, Sendable {
    public var home: URL

    public init(home: URL) { self.home = home }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, variant: AppVariant = .current) {
        if let custom = environment["SPLASHDOWN_HOME"], !custom.isEmpty {
            home = URL(fileURLWithPath: custom)
        } else {
            let base = environment["HOME"] ?? NSHomeDirectory()
            home = URL(fileURLWithPath: base).appendingPathComponent("Library/Application Support/\(variant.name)")
        }
    }

    /// True when this is the user's own folder of Splashdown or Splashdown Dev, however it is named (through a link,
    /// with `..`), whichever of the two asks. Anything else (tests, `scripts/bf`, demos) holds none of the
    /// user's sessions or secrets.
    public var isStandardHome: Bool { AppVariant.allCases.contains { isStandardHome(of: $0) } }

    /// True when this is the user's own folder of that app.
    public func isStandardHome(of variant: AppVariant) -> Bool {
        // The home folder as the system's user record has it, and as this process sees it. The two
        // differ when the process was started with `CFFIXED_USER_HOME` (which moves `NSHomeDirectory`
        // but not where `HOME` points): asking only the second would let such a start pass the user's
        // own folder off as someone else's.
        var homes = [NSHomeDirectory()]
        if let record = getpwuid(getuid()), let dir = record.pointee.pw_dir { homes.append(String(cString: dir)) }
        let mine = home.standardizedFileURL.resolvingSymlinksInPath().path
        return homes.contains { SplashdownPaths(environment: ["HOME": $0], variant: variant).home.standardizedFileURL.resolvingSymlinksInPath().path == mine }
    }

    public var socket: String { home.appendingPathComponent("daemon.sock").path }
    public var workspaceFile: URL { home.appendingPathComponent("workspace.json") }
    public var runtimeFile: URL { home.appendingPathComponent("runtime.json") }
    public var promptsFile: URL { home.appendingPathComponent("prompts.jsonl") }
    /// The prompts kept in the Prompt Manager.
    public var promptLibraryFile: URL { home.appendingPathComponent("prompt-library.json") }
    public var logsDir: URL { home.appendingPathComponent("logs") }
    public var integrationDir: URL { home.appendingPathComponent("shell") }
    public var varsDir: URL { home.appendingPathComponent("vars") }
    public var claudeSettingsFile: URL { home.appendingPathComponent("claude-hooks.json") }
    public var daemonLog: URL { home.appendingPathComponent("daemon.log") }
    public var configFile: URL { home.appendingPathComponent("config") }
    /// What "Improve my workflow" has counted, sealed (see `WorkflowLog`), and the public key it is sealed with.
    public var workflowDir: URL { home.appendingPathComponent("workflow") }
    public var workflowPublicKeyFile: URL { workflowDir.appendingPathComponent("public.key") }
    /// How far the counting has come per context (see `WorkflowProgress`); read by the app.
    public var workflowProgressFile: URL { workflowDir.appendingPathComponent("progress.json") }
    /// The programs in repositories' git settings the user has allowed (see `GitGuard`).
    public var gitApprovalsFile: URL { home.appendingPathComponent("git-allowed.json") }
    /// Names the session whose old output is being read, while it is.
    public var replayingFile: URL { home.appendingPathComponent("replaying") }
    public var usageFile: URL { home.appendingPathComponent("usage.json") }
    public var pidFile: URL { home.appendingPathComponent("daemon.pid") }
    public var handoffFile: URL { home.appendingPathComponent("handoff.json") }
    /// Present while the app restarts itself after installing an update.
    public var updatePendingFile: URL { home.appendingPathComponent("update-pending") }

    public func log(for session: ID) -> URL { logsDir.appendingPathComponent("\(SplashdownPaths.fileName(for: session)).log") }
    public func varsFile(context: ID) -> URL { varsDir.appendingPathComponent("\(SplashdownPaths.fileName(for: context)).sh") }

    /// A file name for an id that can never leave its folder: the id itself when it is plain
    /// (letters, digits, `-`, `_`; every id Splashdown makes), else the SHA-256 of it in hex.
    public static func fileName(for id: ID) -> String {
        let plain = !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || byte == 0x2d || byte == 0x5f
        }
        if plain { return id }
        return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func ensure() throws {
        let fm = FileManager.default
        for dir in [home, logsDir, integrationDir, varsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

public enum JSONStore {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder().decode(type, from: data)
    }

    public static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try AtomicFile.write(try encoder().encode(value), to: url)
    }

    /// Loads the workspace, keeping a copy of an unreadable file instead of silently discarding it.
    public static func loadWorkspace(paths: SplashdownPaths) -> Workspace {
        let url = paths.workspaceFile
        if FileManager.default.fileExists(atPath: url.path) {
            if var ws = load(Workspace.self, from: url) {
                ws.normalize()
                return ws
            }
            let backup = url.deletingLastPathComponent().appendingPathComponent("workspace.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
        }
        return Workspace.starter()
    }
}
