import Foundation

/// Dotted version numbers as used in release tags ("v1.2.0", "1.10", "1.2.0-beta.1").
///
/// Ordered like semantic versions: the numbers first, then a pre-release ("-beta.1") comes
/// before the release itself, and pre-release labels compare part by part (numbers as
/// numbers). Build metadata ("+build.5") takes no part in the comparison.
public enum VersionNumber {
    static func split(_ text: String) -> (numbers: [Int], prerelease: [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var bare = Substring(trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed)
        if let plus = bare.firstIndex(of: "+") { bare = bare[..<plus] }
        let numeric = bare.prefix { $0.isNumber || $0 == "." }
        var rest = bare.dropFirst(numeric.count)
        if rest.first == "-" || rest.first == "." { rest = rest.dropFirst() }
        let numbers = numeric.split(separator: ".").map { Int($0) ?? 0 }
        let prerelease = rest.split(separator: ".", omittingEmptySubsequences: true).map(String.init)
        return (numbers, numbers.isEmpty ? [] : prerelease)
    }

    public static func parts(_ text: String) -> [Int] { split(text).numbers }

    /// The pre-release labels: ["beta", "1"] for "1.2.0-beta.1", empty for a release.
    public static func prerelease(_ text: String) -> [String] { split(text).prerelease }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = split(candidate), b = split(current)
        guard !a.numbers.isEmpty else { return false }
        for index in 0..<max(a.numbers.count, b.numbers.count) {
            let x = index < a.numbers.count ? a.numbers[index] : 0, y = index < b.numbers.count ? b.numbers[index] : 0
            if x != y { return x > y }
        }
        return comparePrerelease(a.prerelease, b.prerelease) > 0
    }

    /// -1, 0 or 1. A release (no labels) is newer than any of its pre-releases.
    static func comparePrerelease(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty || b.isEmpty { return a.isEmpty == b.isEmpty ? 0 : (a.isEmpty ? 1 : -1) }
        for index in 0..<min(a.count, b.count) {
            let x = a[index], y = b[index]
            switch (Int(x), Int(y)) {
            case let (m?, n?): if m != n { return m > n ? 1 : -1 }
            case (.some, nil): return -1 // numbers come before words
            case (nil, .some): return 1
            case (nil, nil): if x != y { return x > y ? 1 : -1 }
            }
        }
        return a.count == b.count ? 0 : (a.count > b.count ? 1 : -1)
    }

    public static func display(_ text: String) -> String {
        let (numbers, prerelease) = split(text)
        let base = numbers.map(String.init).joined(separator: ".")
        return prerelease.isEmpty ? base : base + "-" + prerelease.joined(separator: ".")
    }
}

/// The parts of a GitHub release that the updater needs.
public struct ReleaseInfo: Equatable, Sendable {
    public var tag: String
    public var version: String
    public var diskImageName: String
    public var diskImageURL: String
    /// Address of the published SHA-256 of the disk image, when the release has one.
    public var checksumURL: String?

    /// Reads the JSON GitHub returns for `releases/latest`. nil when it holds no disk image.
    public static func parse(_ data: Data) -> ReleaseInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = root["tag_name"] as? String, !VersionNumber.parts(tag).isEmpty,
              let assets = root["assets"] as? [[String: Any]] else { return nil }
        func address(_ asset: [String: Any]) -> String? { asset["browser_download_url"] as? String }
        guard let image = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
              let name = image["name"] as? String, let url = address(image) else { return nil }
        let checksum = assets.first { $0["name"] as? String == name + ".sha256" }.flatMap(address)
        return ReleaseInfo(tag: tag, version: VersionNumber.display(tag), diskImageName: name, diskImageURL: url, checksumURL: checksum)
    }
}

/// Tells one build of a program file from another, so the app can see that the
/// background service was started from an older copy than the one now on disk.
public enum BuildIdentity {
    public static func of(path: String) -> String? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              let size = attributes[.size] as? NSNumber, let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(size.intValue)-\(Int(modified.timeIntervalSince1970 * 1000))"
    }
}

/// What a background service passes to the newer copy that replaces it in the same
/// process, so every session keeps its running program and its terminal.
public struct Handoff: Codable, Sendable {
    public struct Session: Codable, Sendable {
        public var id: ID
        /// The terminal's descriptor, left open across the replacement.
        public var fd: Int32
        public var pid: Int32
        public var cols: Int
        public var rows: Int
        public var startedAt: Date
        public var commandStartedAt: Date?
        public var sawOSC7: Bool
        public var tracker: AgentTracker?
        /// Typed input that had not reached the program yet.
        public var pendingWrite: Data?
        public var currentTranscript: String?
        /// The conversation shown in the compact view, and its id; nil from a service that had none.
        public var liveTranscript: String?
        public var liveConversation: String?

        public init(id: ID, fd: Int32, pid: Int32, cols: Int, rows: Int, startedAt: Date, commandStartedAt: Date? = nil,
                    sawOSC7: Bool = false, tracker: AgentTracker? = nil, pendingWrite: Data? = nil, currentTranscript: String? = nil) {
            self.id = id
            self.fd = fd
            self.pid = pid
            self.cols = cols
            self.rows = rows
            self.startedAt = startedAt
            self.commandStartedAt = commandStartedAt
            self.sawOSC7 = sawOSC7
            self.tracker = tracker
            self.pendingWrite = pendingWrite
            self.currentTranscript = currentTranscript
        }
    }

    /// The listening socket, kept open so windows that connect in between simply wait.
    public var listenFD: Int32?
    public var sessions: [Session]
    public var runtimes: [ID: SessionRuntime]
    public var actions: [ActionItem]
    public var lastSize: [Int]?
    public var deletedIDs: [ID]?

    public init(listenFD: Int32? = nil, sessions: [Session] = [], runtimes: [ID: SessionRuntime] = [:], actions: [ActionItem] = [],
                lastSize: [Int]? = nil, deletedIDs: [ID]? = nil) {
        self.listenFD = listenFD
        self.sessions = sessions
        self.runtimes = runtimes
        self.actions = actions
        self.lastSize = lastSize
        self.deletedIDs = deletedIDs
    }
}

// MARK: - Decoding a hand-over from another version

// The service that writes the hand-over may be older or newer than the one reading it. A
// hand-over that does not decode makes the new service close every inherited terminal, so
// every key that can be missing is optional here and one unreadable entry drops only itself.

extension Handoff.Session {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ID.self, forKey: .id)
        fd = try c.decode(Int32.self, forKey: .fd)
        pid = try c.decode(Int32.self, forKey: .pid)
        cols = try c.value(.cols, default: 80)
        rows = try c.value(.rows, default: 24)
        startedAt = try c.value(.startedAt, default: Date())
        commandStartedAt = try c.decodeIfPresent(Date.self, forKey: .commandStartedAt)
        sawOSC7 = try c.value(.sawOSC7, default: false)
        tracker = c.lenient(AgentTracker.self, forKey: .tracker)
        pendingWrite = try c.decodeIfPresent(Data.self, forKey: .pendingWrite)
        currentTranscript = try c.decodeIfPresent(String.self, forKey: .currentTranscript)
        liveTranscript = try? c.decodeIfPresent(String.self, forKey: .liveTranscript)
        liveConversation = try? c.decodeIfPresent(String.self, forKey: .liveConversation)
    }
}

extension Handoff {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listenFD = try c.decodeIfPresent(Int32.self, forKey: .listenFD)
        sessions = try c.lossyArray(Session.self, forKey: .sessions)
        runtimes = try c.lossyDictionary(SessionRuntime.self, forKey: .runtimes)
        actions = try c.lossyArray(ActionItem.self, forKey: .actions)
        lastSize = try c.decodeIfPresent([Int].self, forKey: .lastSize)
        deletedIDs = try c.decodeIfPresent([ID].self, forKey: .deletedIDs)
    }
}
