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
    /// 1 for a run's first go; a re-run keeps the run's id and counts up.
    public var attempt: Int?

    public init(id: Int, workflow: String, title: String = "", branch: String = "main", status: String,
                conclusion: String = "", created: Date, started: Date? = nil, updated: Date? = nil, url: String = "", attempt: Int? = nil) {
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
        self.attempt = attempt
    }

    /// One go of a run: what a reason why it failed is remembered under.
    public var attemptKey: String { "\(databaseId).\(attempt ?? 1)" }

    public var active: Bool { status != "completed" }
    /// Started on a runner, as opposed to waiting for one.
    public var running: Bool { status == "in_progress" }
    public var since: Date { startedAt ?? createdAt }

    public static let fields = "databaseId,workflowName,displayTitle,headBranch,status,conclusion,createdAt,startedAt,updatedAt,url,attempt"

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

/// One job of a run, as `gh run view --json jobs` gives it: only what says why a run failed.
public struct ActionJob: Codable, Equatable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public var name: String
        public var conclusion: String?

        public init(name: String, conclusion: String?) {
            self.name = name
            self.conclusion = conclusion
        }
    }

    public var databaseId: Int
    public var name: String
    public var conclusion: String?
    public var steps: [Step]

    public init(id: Int, name: String, conclusion: String?, steps: [Step] = []) {
        databaseId = id
        self.name = name
        self.conclusion = conclusion
        self.steps = steps
    }

    /// No step ever ran: no runner took the job, or it was stopped before one did.
    public var neverStarted: Bool { steps.allSatisfy { $0.conclusion == nil || $0.conclusion == "" || $0.conclusion == "skipped" } }

    /// The job a failed run is blamed on: the first that failed by itself, else the first cancelled
    /// (in a fail-fast matrix the others are cancelled and may be listed before it).
    public static func culprit(in jobs: [ActionJob]) -> ActionJob? {
        let failed = jobs.filter { ["failure", "timed_out", "cancelled", "startup_failure"].contains($0.conclusion ?? "") }
        return failed.first { $0.conclusion != "cancelled" } ?? failed.first
    }

    static func decode(_ json: String) -> [ActionJob]? {
        struct Wrapper: Decodable { var jobs: [ActionJob] }
        return (try? JSONDecoder().decode(Wrapper.self, from: Data(json.utf8)))?.jobs
    }
}

/// Why a finished run did not pass, in a few words for the Git panel ("tests failed",
/// "no runner available") and in a sentence for its tooltip.
public struct RunFailure: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case tests, build, lint, signing, step, noRunner, timedOut, cancelled, billing, invalidWorkflow, approval, unknown
    }

    public var kind: Kind
    /// The job that failed, and the step in it.
    public var job: String?
    public var step: String?
    /// What GitHub said about it, when it said something.
    public var message: String?

    public init(kind: Kind, job: String? = nil, step: String? = nil, message: String? = nil) {
        self.kind = kind
        self.job = job
        self.step = step
        self.message = message
    }

    /// A few words, after "Release failed · ".
    public var short: String {
        switch kind {
        case .tests: return "tests failed"
        case .build: return "build failed"
        case .lint: return "lint failed"
        case .signing: return "signing failed"
        case .step: return "“\(step ?? job ?? "a step")” failed"
        case .noRunner: return "no runner available"
        case .timedOut: return "timed out"
        case .cancelled: return "cancelled"
        case .billing: return "billing problem"
        case .invalidWorkflow: return "workflow file error"
        case .approval: return "needs approval"
        case .unknown: return "reason unknown"
        }
    }

    /// A sentence for the tooltip.
    public var explanation: String {
        var place = ""
        if let job { place = " in job “\(job)”" + (step.map { ", step “\($0)”" } ?? "") }
        let said = message.map { "\nGitHub said: \($0)" } ?? ""
        switch kind {
        case .tests: return "A test step failed\(place)." + said
        case .build: return "The build failed\(place)." + said
        case .lint: return "A lint or format check failed\(place)." + said
        case .signing: return "Signing or notarizing failed\(place)." + said
        case .step: return "A step failed\(place)." + said
        case .noRunner: return "No runner picked up the job\(job.map { " “\($0)”" } ?? ""), so it never started. A self-hosted runner may be offline or busy." + said
        case .timedOut: return "It ran longer than allowed and was stopped\(place)." + said
        case .cancelled: return "Someone or something cancelled it\(place)." + said
        case .billing: return "GitHub did not start it because of the account's billing or spending limit." + said
        case .invalidWorkflow: return "GitHub could not start it: the workflow file has an error." + said
        case .approval: return "It waits for someone to approve it on GitHub." + said
        case .unknown: return "GitHub did not say which step failed." + said
        }
    }

    /// Works out why from the run's jobs and what GitHub noted on the failed one. Steps are matched
    /// by name, so "Run tests" and "swift test" both count as tests.
    public static func classify(run: ActionRun, jobs: [ActionJob], annotations: [String] = []) -> RunFailure {
        let note = annotations.first { !$0.isEmpty }.map(Self.firstSentence)
        let lowered = annotations.joined(separator: " ").lowercased()
        if lowered.contains("billing issue") || lowered.contains("spending limit") || lowered.contains("payment") && lowered.contains("not started") {
            return RunFailure(kind: .billing, message: note)
        }
        switch run.conclusion {
        case "startup_failure": return RunFailure(kind: .invalidWorkflow, message: note)
        case "action_required": return RunFailure(kind: .approval, message: note)
        default: break
        }
        let job = ActionJob.culprit(in: jobs)
        // A job that never ran a step: no runner took it. GitHub's note says so ("not acquired by
        // Runner", "No runner matching"); without one, a failed job that never started means the same.
        if let job, job.neverStarted, job.conclusion != "cancelled" || lowered.contains("runner") {
            if job.conclusion == "timed_out" && !lowered.contains("runner") { return RunFailure(kind: .timedOut, job: job.name, message: note) }
            return RunFailure(kind: .noRunner, job: job.name, message: note)
        }
        if lowered.contains("runner") && (lowered.contains("not acquired") || lowered.contains("no runner")) {
            return RunFailure(kind: .noRunner, job: job?.name, message: note)
        }
        let step = job?.steps.first { ["failure", "timed_out", "cancelled"].contains($0.conclusion ?? "") }
        if run.conclusion == "timed_out" || job?.conclusion == "timed_out" || step?.conclusion == "timed_out" || lowered.contains("maximum execution time") {
            return RunFailure(kind: .timedOut, job: job?.name, step: step?.name, message: note)
        }
        if run.conclusion == "cancelled" || job?.conclusion == "cancelled" {
            return RunFailure(kind: .cancelled, job: job?.name, step: step?.name, message: note)
        }
        guard let job else { return RunFailure(kind: .unknown, message: note) }
        let kind = step.map { kind(ofStep: $0.name) } ?? kind(ofStep: job.name)
        return RunFailure(kind: kind == .step && step == nil ? .unknown : kind, job: job.name, step: step?.name, message: note)
    }

    /// By whole words, so "Inspect" is no spec and "Deploy design" no signing. A step that both
    /// builds and tests ("Build and test") is named as it is: which half failed is not known.
    static func kind(ofStep name: String) -> Kind {
        let words = Set(name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func any(_ list: [String]) -> Bool { !words.isDisjoint(with: list) }
        let tests = any(["test", "tests", "testing", "xctest", "spec", "specs", "pytest", "jest"])
        let build = any(["build", "builds", "xcodebuild", "compile", "archive"])
        if tests && build { return .step }
        if tests { return .tests }
        if any(["lint", "swiftlint", "eslint", "format", "fmt", "clippy", "swiftformat"]) { return .lint }
        if any(["sign", "signing", "codesign", "notarize", "notarise", "notarization", "notary"]) { return .signing }
        if build { return .build }
        return .step
    }

    static func firstSentence(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 160 ? String(line.prefix(157)) + "…" : line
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
    /// Why `last` did not pass, once its jobs have been looked at.
    public var lastFailure: RunFailure?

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

    /// The current state alone, nil when nothing builds: "Building Release", "Queued Release".
    public var currentTitle: String? { building ? title : nil }

    /// How the last finished run ended, with why when it did not pass: "Release failed · tests failed".
    public var lastTitle: String? {
        guard let last, let outcome else { return nil }
        let head = "\(last.workflowName) \(outcome.rawValue)"
        guard outcome != .passed, let lastFailure else { return head }
        // It waits for someone rather than failed.
        if lastFailure.kind == .approval { return "\(last.workflowName) needs approval" }
        // "Release cancelled · cancelled" says nothing twice.
        return lastFailure.kind == .cancelled && outcome == .cancelled ? head : head + " · " + lastFailure.short
    }

    /// The last run did not pass, so its jobs are worth asking about.
    public var lastNeedsReason: Bool { last != nil && outcome != .passed }

    /// How long ago the last finished run ended: "2h 00m ago", "just now".
    public func lastAge(now: Date = Date()) -> String {
        guard let last else { return "" }
        let span = now.timeIntervalSince(last.updatedAt)
        return span < 60 ? "just now" : Elapsed.text(span, precise: false) + " ago"
    }

    /// The right part: how long the oldest run has been going, or how long ago the last one finished.
    public func age(now: Date = Date()) -> String {
        if let first = active.first {
            return Elapsed.text(now.timeIntervalSince(first.since), precise: true)
        }
        return lastAge(now: now)
    }

    /// The tooltip of the current line: every run being built or waiting.
    public func currentDetail(now: Date = Date()) -> String {
        active.map { run in
            let span = Elapsed.text(now.timeIntervalSince(run.since), precise: true)
            let what = run.running ? "building for \(span)" : "queued for \(span), waiting for a runner to pick it up"
            return "\(run.workflowName) on \(run.headBranch): \(what) — \(run.displayTitle)"
        }.joined(separator: "\n")
    }

    /// The tooltip of the last line: which run, when, and why it did not pass.
    public func lastDetail(now: Date = Date()) -> String {
        guard let last, let outcome else { return "" }
        var lines = ["\(last.workflowName) on \(last.headBranch) \(outcome.rawValue) \(lastAge(now: now)) — \(last.displayTitle)"]
        if outcome != .passed { lines.append(lastFailure?.explanation ?? "Why is not known yet.") }
        return lines.joined(separator: "\n")
    }

    /// Both, for one tooltip.
    public func detail(now: Date = Date()) -> String {
        [currentDetail(now: now), lastDetail(now: now).isEmpty ? "" : "Last: " + lastDetail(now: now)].filter { !$0.isEmpty }.joined(separator: "\n")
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
        let remotes = Repos.remotes(of: root)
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
        gh(["run", "list", "-R", slug, "--limit", "\(limit)", "--json", ActionRun.fields], timeout: timeout, environment: environment)
            .flatMap(ActionRun.decode)
    }

    /// Why a finished run did not pass: its jobs, and GitHub's notes on the first failed one (which say
    /// "no runner", "billing" and the like). Nil when gh gives nothing. Blocks; call off the main thread.
    public static func failure(slug: String, run: ActionRun, timeout: TimeInterval = 20,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> RunFailure? {
        guard let text = gh(["run", "view", "\(run.databaseId)", "-R", slug, "--json", "jobs"], timeout: timeout, environment: environment),
              let jobs = ActionJob.decode(text) else { return nil }
        var notes: [String] = []
        if let failed = ActionJob.culprit(in: jobs) {
            // Only failures: warnings ("Node.js 20 actions are deprecated") say nothing about why.
            struct Note: Decodable {
                var message: String?
                var annotation_level: String?
            }
            if let text = gh(["api", "repos/\(slug)/check-runs/\(failed.databaseId)/annotations"], timeout: timeout, environment: environment),
               let list = try? JSONDecoder().decode([Note].self, from: Data(text.utf8)) {
                notes = list.filter { ($0.annotation_level ?? "failure") == "failure" }.compactMap(\.message)
            }
        }
        return RunFailure.classify(run: run, jobs: jobs, annotations: notes)
    }

    /// Runs gh and gives what it printed, or nil when it is missing, fails or takes too long.
    static func gh(_ arguments: [String], timeout: TimeInterval, environment: [String: String]) -> String? {
        guard let gh = ghPath(environment: environment) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gh)
        process.arguments = arguments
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
        return String(decoding: data, as: UTF8.self)
    }
}
