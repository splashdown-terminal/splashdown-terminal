import CoreServices
import Foundation

/// Tells whether anything in a repository changed since it was last looked at, so the app runs
/// `git status` only when there can be something new to show. Watches the working tree and the git
/// folders with FSEvents; a repository is also looked at once in a while in case an event was missed.
public final class RepoWatch: @unchecked Sendable {
    public static let shared = RepoWatch()

    private final class Watched {
        var stream: FSEventStreamRef?
        var dirty = true
        var lookedAt = Date.distantPast
    }

    private let lock = NSLock()
    private var watched: [String: Watched] = [:]
    private let queue = DispatchQueue(label: "splashdown.repowatch", qos: .utility)
    /// The longest a repository goes without a look, events or not.
    public var maxQuiet: TimeInterval = 30
    /// How long FSEvents gathers events before reporting them (shorter in tests, which wait for them).
    var latency: CFTimeInterval = 1.0

    public init() {}

    /// True when the repository may have changed since the last time this returned true for it.
    /// The first question about a repository always answers true and starts watching it.
    public func needsLook(_ root: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let entry: Watched
        if let existing = watched[root] {
            entry = existing
        } else {
            entry = Watched()
            watched[root] = entry
            entry.stream = start(root)
        }
        // Without a stream nothing tells us about changes: every question gets a look.
        guard entry.dirty || entry.stream == nil || now.timeIntervalSince(entry.lookedAt) >= maxQuiet else { return false }
        entry.dirty = false
        entry.lookedAt = now
        return true
    }

    /// The next question about the repository answers true (after a commit, pull or fetch).
    public func touch(_ root: String) {
        lock.lock()
        watched[root]?.dirty = true
        lock.unlock()
    }

    /// Stops watching every repository not in `roots`.
    public func keep(_ roots: [String]) {
        lock.lock()
        let gone = watched.keys.filter { !roots.contains($0) }
        let streams = gone.compactMap { watched[$0]?.stream }
        for root in gone { watched[root] = nil }
        lock.unlock()
        // Outside the lock: a callback that is running may be waiting for it.
        for stream in streams { stop(stream) }
    }

    private func start(_ root: String) -> FSEventStreamRef? {
        var paths = [root]
        if let (gitDir, common) = Repos.gitDirs(of: root) {
            // A worktree keeps its index and HEAD outside the working tree.
            for dir in [gitDir, common] where !dir.hasPrefix(root + "/") && !paths.contains(dir) { paths.append(dir) }
        }
        // The stream owns the box and releases it when the stream is released.
        let info = Unmanaged.passRetained(RootBox(root: root, watch: self)).toOpaque()
        var context = FSEventStreamContext(version: 0, info: info, retain: nil, release: { pointer in
            guard let pointer else { return }
            Unmanaged<RootBox>.fromOpaque(pointer).release()
        }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let box = Unmanaged<RootBox>.fromOpaque(info).takeUnretainedValue()
            box.watch?.touch(box.root)
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return stream
    }

    private func stop(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class RootBox {
        let root: String
        weak var watch: RepoWatch?
        init(root: String, watch: RepoWatch) {
            self.root = root
            self.watch = watch
        }
    }
}
