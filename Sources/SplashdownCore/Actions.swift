import Foundation

/// One GitHub Actions run, as `gh run list --json` gives it.
public struct ActionRun: Codable, Equatable, Sendable {
    public var databaseId: Int
    public var workflowName: String
    public var displayTitle: String
    public var headBranch: String
    /// queued, in_progress, waiting, requested, pending or completed.
    public var status: String
    /// success, failure, cancelled, skipped, timed_out, action_required, neutral, stale or "" while running.
    public var conclusion: String
    public var createdAt: Date
    public var startedAt: Date?
    public var updatedAt: Date
    public var url: String

    public init(id: Int, workflow: String, title: String = "", branch: String = "main", status: String,
                conclusion: String = "", created: Date, started: Date? = nil, updated: Date? = nil, url: String = "") {
        databaseId = id
        workflowName = workflow
        displayTitle = title
        headBranch = branch
        self.status = status
        self.conclusion = conclusion
        createdAt = created
        startedAt = started
        updatedAt = updated ?? created
        self.url = url
    }

    public var active: Bool { status != "completed" }
    /// Started on a runner, as opposed to waiting for one.
    public var running: Bool { status == "in_progress" }
    public var since: Date { startedAt ?? createdAt }

    public static let fields = "databaseId,workflowName,displayTitle,headBranch,status,conclusion,createdAt,startedAt,updatedAt,url"

    public static func decode(_ json: String) -> [ActionRun]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // gh prints "0001-01-01T00:00:00Z" for a run that has not started.
            guard let date = ISO8601DateFormatter().date(from: text), date.timeIntervalSince1970 > 0 else {
                return Date.distantPast
            }
            return date
        }
        guard var runs = try? decoder.decode([ActionRun].self, from: Data(json.utf8)) else { return nil }
        for i in runs.indices where runs[i].startedAt == .distantPast { runs[i].startedAt = nil }
        return runs
    }
}

/// What the line under a repository says about GitHub Actions.
public struct ActionsStatus: Equatable, Sendable {
    public enum Outcome: String, Equatable, Sendable {
        case passed, failed, cancelled
    }

    /// Runs not finished yet, the oldest first.
    public var active: [ActionRun]
    /// The newest finished run on the repository's branch (or on any branch when none has run there).
    public var last: ActionRun?

    public init(runs: [ActionRun], branch: String?) {
        active = runs.filter(\.active).sorted { $0.since < $1.since }
        let done = runs.filter { !$0.active && $0.conclusion != "skipped" }.sorted { $0.updatedAt > $1.updatedAt }
        last = done.first { $0.headBranch == branch } ?? done.first
    }

    public var isEmpty: Bool { active.isEmpty && last == nil }
    public var building: Bool { !active.isEmpty }

    public var outcome: Outcome? {
        switch last?.conclusion {
        case nil: return nil
        case "success", "neutral": return .passed
        case "cancelled", "stale": return .cancelled
        default: return .failed
        }
    }

    /// Where a click goes: the one run being built, or else the last finished one.
    public var link: String? {
        active.count == 1 ? active[0].url : (active.isEmpty ? last?.url : nil)
    }

    /// The left part of the line.
    ///
    ///     Release passed            nothing running, the last run went well
    ///     Release failed            nothing running, the last run failed
    ///     Building Release          one run
    ///     Building Release, CI      two or three runs of different workflows
    ///     Building 2 × Release      several runs of one workflow
    ///     Building 4: Release +1    more than three
    ///     Queued Release            waiting for a runner
    public var title: String {
        guard building else {
            guard let last, let outcome else { return "" }
            return "\(last.workflowName) \(outcome.rawValue)"
        }
        let verb = active.contains(where: \.running) ? "Building" : "Queued"
        var names: [String] = []
        for run in active where !names.contains(run.workflowName) { names.append(run.workflowName) }
        if active.count == 1 { return "\(verb) \(names[0])" }
        if names.count == 1 { return "\(verb) \(active.count) × \(names[0])" }
        if active.count <= 3 { return "\(verb) " + names.joined(separator: ", ") }
        return "\(verb) \(active.count): \(names[0]) +\(names.count - 1)"
    }

    /// The right part: how long the oldest run has been going, or how long ago the last one finished.
    public func age(now: Date = Date()) -> String {
        if let first = active.first {
            return Elapsed.text(now.timeIntervalSince(first.since), precise: true)
        }
        guard let last else { return "" }
        let span = now.timeIntervalSince(last.updatedAt)
        return span < 60 ? "just now" : Elapsed.text(span, precise: false) + " ago"
    }

    /// The tooltip: every run being built, and how the last one ended.
    public func detail(now: Date = Date()) -> String {
        var lines = active.map { run in
            "\(run.workflowName) on \(run.headBranch): \(run.running ? "building" : "queued") \(Elapsed.text(now.timeIntervalSince(run.since), precise: true)) — \(run.displayTitle)"
        }
        if let last, let outcome {
            lines.append("Last: \(last.workflowName) on \(last.headBranch) \(outcome.rawValue) \(age(now: now)) — \(last.displayTitle)")
        }
        return lines.joined(separator: "\n")
    }
}

public enum Actions {
    /// "owner/name" when the repository's remote is on GitHub.
    public static func slug(remoteURL url: String) -> String? {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/", "git://github.com/"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            if text.hasSuffix("/") { text.removeLast() }
            if text.hasSuffix(".git") { text.removeLast(4) }
            let parts = text.split(separator: "/")
            return parts.count == 2 ? text : nil
        }
        return nil
    }

    /// The GitHub repository a checkout pushes to: origin first, then any other remote.
    public static func slug(of root: String) -> String? {
        let remotes = Repos.look(["remote"], in: root).out.split(separator: "\n").map(String.init)
        for remote in (remotes.contains("origin") ? ["origin"] : []) + remotes.filter({ $0 != "origin" }) {
            if let slug = slug(remoteURL: Repos.look(["remote", "get-url", remote], in: root).out) { return slug }
        }
        return nil
    }

    /// The GitHub CLI. Tests never reach the real GitHub: they get only a stand-in at `~/.local/bin/gh`.
    public static func ghPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let fm = FileManager.default
        if environment["SPLASHDOWN_TEST_MODE"] == "1" {
            let standIn = (environment["HOME"] ?? NSHomeDirectory()) + "/.local/bin/gh"
            return fm.isExecutableFile(atPath: standIn) ? standIn : nil
        }
        var places = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        places += (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/gh" }
        return places.first { fm.isExecutableFile(atPath: $0) }
    }

    /// The latest runs of a repository; nil when gh is missing, not signed in, or does not answer in time.
    /// Blocks; call off the main thread.
    public static func runs(slug: String, limit: Int = 20, timeout: TimeInterval = 20,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> [ActionRun]? {
        guard let gh = ghPath(environment: environment) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = ["run", "list", "-R", slug, "--limit", "\(limit)", "--json", ActionRun.fields]
        var env = environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["NO_COLOR"] = "1"
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        var data = Data()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        let deadline = DispatchTime.now() + timeout
        guard exited.wait(timeout: deadline) == .success, read.wait(timeout: deadline) == .success else {
            if process.isRunning { process.terminate() }
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return ActionRun.decode(String(decoding: data, as: UTF8.self))
    }
}
