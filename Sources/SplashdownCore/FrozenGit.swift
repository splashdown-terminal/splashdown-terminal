import Foundation

/// A repository as git is shown it when Splashdown looks at it by itself: its own files, but with the settings
/// file replaced by a copy. The copy is what was checked (`GitGuard`), so settings that change between the
/// check and the run, or while git runs, are not read.
///
/// Git takes what its worktrees share from the folder GIT_COMMON_DIR names. That is a private folder with
/// the copy and a link to each of the other things.
public struct FrozenGit: Equatable, Sendable {
    var gitDir: String
    var folder: String
    var root: String

    var environment: [String: String] { ["GIT_DIR": gitDir, "GIT_COMMON_DIR": folder, "GIT_WORK_TREE": root] }

    /// What is in the shared folder of a repository, other than the settings. A link to what is not there does no harm.
    private static let shared = ["objects", "refs", "packed-refs", "info", "logs", "hooks", "shallow", "worktrees", "modules",
                                 "reftable", "rr-cache", "lfs", "remotes", "branches", "common"]

    /// Commands that read only. What writes (a fetch) or tells where the repository is has to see the real one.
    static let commands: Set<String> = ["status", "rev-list", "rev-parse", "merge-tree", "merge-base", "symbolic-ref", "show-ref", "ls-tree", "remote"]

    init?(root: String, gitDir: String, common: String) {
        guard let home = FrozenGit.home() else { return nil }
        let config = common + "/config"
        let text: Data
        if let data = PlainFile.data(config, limit: 4 << 20) { text = data } else {
            guard !FileManager.default.fileExists(atPath: config) else { return nil }
            text = Data()
        }
        let folder = home + "/" + UUID().uuidString
        // Also what else is there: a program the user has allowed may keep its own things in the shared folder.
        let present = (try? FileManager.default.contentsOfDirectory(atPath: common)) ?? []
        let names = Set(FrozenGit.shared).union(present.filter { $0 != "config" })
        guard mkdir(folder, 0o700) == 0 else { return nil }
        self.init(gitDir: gitDir, folder: folder, root: root)
        // Readable by the user alone: an address in it can hold a password.
        guard FileManager.default.createFile(atPath: folder + "/config", contents: text, attributes: [.posixPermissions: 0o600]),
              names.allSatisfy({ symlink(common + "/" + $0, folder + "/" + $0) == 0 }) else {
            remove(after: 0)
            return nil
        }
    }

    private init(gitDir: String, folder: String, root: String) {
        self.gitDir = gitDir
        self.folder = folder
        self.root = root
    }

    /// False when the system has tidied its temporary folder.
    var isWhole: Bool {
        FileManager.default.fileExists(atPath: folder + "/config") && FrozenGit.shared.allSatisfy {
            var info = stat()
            return lstat(folder + "/" + $0, &info) == 0
        }
    }

    /// A git that has just started may still be about to read it.
    func remove(after seconds: TimeInterval = 120) {
        let folder = folder
        func now() { try? FileManager.default.removeItem(atPath: folder) }
        if seconds == 0 { now() } else { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { now() } }
    }

    /// This process's folder for the copies, removed when it ends. The system may tidy it away before that: it is then made again.
    private static func home() -> String? {
        lock.withLock {
            guard let path = place else { return nil }
            return mkdir(path, 0o700) == 0 || errno == EEXIST && isOwnFolder(path) ? path : nil
        }
    }

    private static let lock = NSLock()

    private static func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o077 == 0
    }

    /// Its name. A folder left by a process that was killed goes now, and so does one from before this process
    /// took over from the last version of the service (it keeps the number).
    static let place: String? = {
        let base = NSTemporaryDirectory(), prefix = "splashdown-git-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] where name.hasPrefix(prefix) {
            guard let pid = Int32(name.dropFirst(prefix.count).prefix { $0 != "-" }), pid == getpid() || kill(pid, 0) != 0 && errno == ESRCH else { continue }
            try? FileManager.default.removeItem(atPath: base + "/" + name)
        }
        let path = (base as NSString).appendingPathComponent("\(prefix)\(getpid())-\(UUID().uuidString.prefix(8))")
        atexit { FrozenGit.tidy() }
        return path
    }()

    /// Removes this process's copies; they are made again when needed.
    public static func tidy() { if let place { try? FileManager.default.removeItem(atPath: place) } }
}
