@testable import SplashdownCore
import Foundation
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func run(_ id: Int, _ workflow: String = "Release", status: String = "completed", conclusion: String = "",
                 branch: String = "main", startedAgo: TimeInterval = 600, finishedAgo: TimeInterval? = nil) -> ActionRun {
    ActionRun(id: id, workflow: workflow, title: "Run \(id)", branch: branch, status: status, conclusion: conclusion,
              created: now - startedAgo, started: now - startedAgo, updated: now - (finishedAgo ?? 0), url: "https://github.com/o/r/actions/runs/\(id)")
}

@Suite struct ActionsTests {
    @Test func nothingAtAll() {
        let status = ActionsStatus(runs: [], branch: "main")
        #expect(status.isEmpty)
        #expect(status.title == "")
    }

    @Test func lastPassedAndFailed() {
        let passed = ActionsStatus(runs: [run(2, conclusion: "success", finishedAgo: 7200), run(1, conclusion: "failure", finishedAgo: 9000)], branch: "main")
        #expect(!passed.building)
        #expect(passed.outcome == .passed)
        #expect(passed.title == "Release passed")
        #expect(passed.age(now: now) == "2h 00m ago")
        #expect(passed.link == "https://github.com/o/r/actions/runs/2")

        let failed = ActionsStatus(runs: [run(3, conclusion: "failure", finishedAgo: 30)], branch: "main")
        #expect(failed.outcome == .failed)
        #expect(failed.title == "Release failed")
        #expect(failed.age(now: now) == "just now")

        let cancelled = ActionsStatus(runs: [run(4, conclusion: "cancelled", finishedAgo: 300)], branch: "main")
        #expect(cancelled.title == "Release cancelled")
        #expect(cancelled.age(now: now) == "5m ago")
    }

    @Test func lastResultPrefersTheBranch() {
        let runs = [run(5, conclusion: "failure", branch: "feature", finishedAgo: 60), run(4, conclusion: "success", finishedAgo: 600)]
        #expect(ActionsStatus(runs: runs, branch: "main").outcome == .passed)
        #expect(ActionsStatus(runs: runs, branch: "other").outcome == .failed)
    }

    @Test func oneBuilding() {
        let status = ActionsStatus(runs: [run(6, status: "in_progress", startedAgo: 134), run(5, conclusion: "failure", finishedAgo: 900)], branch: "main")
        #expect(status.building)
        #expect(status.title == "Building Release")
        #expect(status.age(now: now) == "2m 14s")
        #expect(status.outcome == .failed)
        #expect(status.link == "https://github.com/o/r/actions/runs/6")
    }

    @Test func queuedOnly() {
        let status = ActionsStatus(runs: [run(7, status: "queued", startedAgo: 5)], branch: "main")
        #expect(status.title == "Queued Release")
    }

    @Test func twoAndThreeBuilding() {
        let two = ActionsStatus(runs: [run(8, "CI", status: "in_progress", startedAgo: 60), run(9, status: "in_progress", startedAgo: 200)], branch: "main")
        #expect(two.title == "Building Release, CI")
        #expect(two.age(now: now) == "3m 20s", "the oldest run's time")
        #expect(two.link == nil)

        let same = ActionsStatus(runs: [run(10, status: "in_progress"), run(11, status: "queued")], branch: "main")
        #expect(same.title == "Building 2 × Release")

        let three = ActionsStatus(runs: [run(12, "CI", status: "in_progress"), run(13, "Lint", status: "in_progress"), run(14, status: "queued")], branch: "main")
        #expect(three.title.hasPrefix("Building "))
        #expect(three.title.split(separator: ",").count == 3)

        let four = ActionsStatus(runs: [run(15, "CI", status: "in_progress", startedAgo: 900), run(16, "Lint", status: "in_progress"),
                                        run(17, status: "queued"), run(18, status: "queued")], branch: "main")
        #expect(four.title == "Building 4: CI +2")
        #expect(four.detail(now: now).split(separator: "\n").count == 4)
    }

    @Test func decodesGh() throws {
        let json = """
        [{"conclusion":"","createdAt":"2026-11-22T15:47:00Z","databaseId":1,"displayTitle":"Merge","headBranch":"main","startedAt":"0001-01-01T00:00:00Z",\
        "status":"queued","updatedAt":"2026-11-22T15:47:01Z","url":"https://github.com/o/r/actions/runs/1","workflowName":"Release"},
         {"conclusion":"success","createdAt":"2026-11-22T14:44:53Z","databaseId":2,"displayTitle":"Fix","headBranch":"main","startedAt":"2026-11-22T14:44:53Z",\
        "status":"completed","updatedAt":"2026-11-22T14:48:16Z","url":"https://github.com/o/r/actions/runs/2","workflowName":"Release"}]
        """
        let runs = try #require(ActionRun.decode(json))
        #expect(runs.count == 2)
        #expect(runs[0].startedAt == nil)
        #expect(runs[0].active)
        #expect(runs[1].conclusion == "success")
        #expect(ActionRun.decode("not json") == nil)
    }

    @Test func githubSlugs() {
        #expect(Actions.slug(remoteURL: "git@github.com:splashdown-terminal/splashdown-terminal.git") == "splashdown-terminal/splashdown-terminal")
        #expect(Actions.slug(remoteURL: "https://github.com/o/r") == "o/r")
        #expect(Actions.slug(remoteURL: "https://github.com/o/r.git/") == "o/r")
        #expect(Actions.slug(remoteURL: "ssh://git@github.com/o/r.git") == "o/r")
        #expect(Actions.slug(remoteURL: "https://gitlab.com/o/r.git") == nil)
        #expect(Actions.slug(remoteURL: "/tmp/origin.git") == nil)
        #expect(Actions.slug(remoteURL: "https://github.com/o/.github") == "o/.github")
        // What gh would take for another host, another path or an option.
        for name in ["git@other.invalid:o/r", "../user", "o/..", "o/r?x=1", "-x/y", "o/r#z", "o/r x", "o/r\nx"] {
            #expect(Actions.slug(remoteURL: "https://github.com/" + name) == nil, "\(name)")
        }
    }

    @Test func onlyPagesOnGitHubAreOpened() {
        #expect(Actions.page("https://github.com/o/r/actions/runs/1") != nil)
        for link in [nil, "", "file:///Applications/Calculator.app", "http://github.com/o/r", "https://github.com.other.invalid/", "https://x@github.com/", "ssh://github.com/"] {
            #expect(Actions.page(link) == nil, "\(link ?? "nil")")
        }
    }

    @Test func aForksPullRequestDoesNotStandInForMain() {
        var fork = run(2, conclusion: "action_required", finishedAgo: 10)
        fork.event = "pull_request"
        #expect(ActionsStatus(runs: [fork, run(1, conclusion: "success", finishedAgo: 600)], branch: "main").outcome == .passed)
        fork.headBranch = "feature"
        #expect(ActionsStatus(runs: [fork], branch: "feature").last?.databaseId == 2)
    }

    @Test func textFromGitHubIsMadeFitToShow() throws {
        let nasty = "Re\\u202Elease\\u001b[31m\\n" + String(repeating: "x", count: 5000)
        let runs = try #require(ActionRun.decode("""
        [{"conclusion":"failure","createdAt":"2026-11-22T15:47:00Z","databaseId":1,"displayTitle":"\(nasty)","headBranch":"\(nasty)","startedAt":"2026-11-22T15:47:00Z",\
        "status":"completed","updatedAt":"2026-11-22T15:47:01Z","url":"https://github.com/o/r/actions/runs/1","workflowName":"\(nasty)"}]
        """))
        let jobs = try #require(ActionJob.decode("{\"jobs\":[{\"databaseId\":1,\"name\":\"\(nasty)\",\"conclusion\":\"failure\",\"steps\":[{\"name\":\"\(nasty)\",\"conclusion\":\"failure\"}]}]}"))
        let reason = RunFailure.classify(run: runs[0], jobs: jobs, annotations: ["a\u{202E}b\u{1b}c" + String(repeating: "y", count: 500)])
        for text in [runs[0].workflowName, runs[0].displayTitle, runs[0].headBranch, reason.short, reason.message ?? ""] {
            #expect(text.count <= 210 && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E }, "\(text)")
        }
    }
}

@Suite struct RunFailureTests {
    func job(_ name: String = "build", _ conclusion: String = "failure", steps: [(String, String?)] = []) -> ActionJob {
        ActionJob(id: 1, name: name, conclusion: conclusion, steps: steps.map { ActionJob.Step(name: $0.0, conclusion: $0.1) })
    }

    func failed(_ conclusion: String = "failure") -> ActionRun { run(20, conclusion: conclusion, finishedAgo: 60) }

    @Test func aFailedStepIsNamedByWhatItDoes() {
        let tests = RunFailure.classify(run: failed(), jobs: [job(steps: [("Set up job", "success"), ("Run swift test", "failure"), ("Upload", "skipped")])])
        #expect(tests.kind == .tests && tests.short == "tests failed")
        #expect(tests.explanation.contains("“Run swift test”"))
        #expect(RunFailure.classify(run: failed(), jobs: [job(steps: [("Compile", "failure")])]).short == "build failed")
        #expect(RunFailure.classify(run: failed(), jobs: [job(steps: [("SwiftLint", "failure")])]).short == "lint failed")
        #expect(RunFailure.classify(run: failed(), jobs: [job(steps: [("Notarize", "failure")])]).short == "signing failed")
        #expect(RunFailure.classify(run: failed(), jobs: [job(steps: [("Deploy", "failure")])]).short == "“Deploy” failed")
        // No failed step: the job's own name says what it was.
        #expect(RunFailure.classify(run: failed(), jobs: [job("unit-tests", steps: [("Set up job", "success")])]).kind == .tests)
        #expect(RunFailure.classify(run: failed(), jobs: []).short == "reason unknown")
    }

    @Test func aJobNoRunnerTookIsSaidSo() {
        // GitHub's note says so…
        let noted = RunFailure.classify(run: failed(), jobs: [job("release", steps: [])],
                                        annotations: ["The job was not acquired by Runner of type self-hosted even after multiple attempts"])
        #expect(noted.kind == .noRunner && noted.short == "no runner available")
        #expect(noted.explanation.contains("not acquired by Runner"))
        // …and a failed job that never ran a step means the same without one.
        #expect(RunFailure.classify(run: failed(), jobs: [job("release", steps: [("Set up job", nil)])]).kind == .noRunner)
        // Cancelled while it waited, with a note about the runner: no runner too.
        #expect(RunFailure.classify(run: failed("cancelled"), jobs: [job("release", "cancelled")],
                                    annotations: ["No runner matching the specified labels was found: macos-26"]).kind == .noRunner)
    }

    @Test func timeoutsCancelsBillingAndBrokenWorkflows() {
        #expect(RunFailure.classify(run: failed("timed_out"), jobs: [job("test", "timed_out", steps: [("Run tests", "cancelled")])]).short == "timed out")
        let cancelled = RunFailure.classify(run: failed("cancelled"), jobs: [job("test", "cancelled", steps: [("Run tests", "cancelled")])])
        #expect(cancelled.kind == .cancelled)
        #expect(RunFailure.classify(run: failed("cancelled"), jobs: [job("test", "cancelled")]).kind == .cancelled)
        #expect(RunFailure.classify(run: failed(), jobs: [job()], annotations: ["The job was not started because your account is locked due to a billing issue."]).kind == .billing)
        #expect(RunFailure.classify(run: failed("startup_failure"), jobs: []).short == "workflow file error")
    }

    @Test func gitHubsJobsAreRead() {
        let json = #"{"jobs":[{"completedAt":"2026-12-01T10:00:00Z","conclusion":"failure","databaseId":42,"name":"build","startedAt":"2026-12-01T09:50:00Z","status":"completed","steps":[{"conclusion":"success","name":"Set up job","number":1,"status":"completed"},{"conclusion":"failure","name":"Test","number":2,"status":"completed"}],"url":"https://github.com/o/r/actions/runs/1/job/42"}]}"#
        let jobs = ActionJob.decode(json)
        #expect(jobs?.first?.databaseId == 42)
        #expect(jobs?.first?.steps.map(\.name) == ["Set up job", "Test"])
        #expect(ActionJob.decode("nonsense") == nil)
    }

    @Test func nowAndTheLastRunAreTwoLines() {
        var status = ActionsStatus(runs: [run(21, status: "in_progress", startedAgo: 30), run(20, conclusion: "failure", finishedAgo: 600)], branch: "main")
        #expect(status.currentTitle == "Building Release")
        #expect(status.lastTitle == "Release failed")
        #expect(status.lastNeedsReason)
        status.lastFailure = RunFailure(kind: .tests, job: "build", step: "Run tests")
        #expect(status.lastTitle == "Release failed · tests failed")
        #expect(status.lastDetail(now: now).contains("A test step failed in job “build”, step “Run tests”."))
        #expect(status.lastAge(now: now) == "10m ago")
        // Queued runs are said to wait for a runner.
        let queued = ActionsStatus(runs: [run(22, status: "queued", startedAgo: 598)], branch: "main")
        #expect(queued.currentTitle == "Queued Release")
        #expect(queued.lastTitle == nil)
        #expect(queued.currentDetail(now: now).contains("queued for 9m 58s, waiting for a runner"))
        // Nothing building: no current line; a passed run asks nothing more.
        let passed = ActionsStatus(runs: [run(23, conclusion: "success", finishedAgo: 60)], branch: "main")
        #expect(passed.currentTitle == nil && passed.lastTitle == "Release passed" && !passed.lastNeedsReason)
        // A cancelled run whose reason is only that it was cancelled does not say it twice.
        var cancelled = ActionsStatus(runs: [run(24, conclusion: "cancelled", finishedAgo: 60)], branch: "main")
        cancelled.lastFailure = RunFailure(kind: .cancelled)
        #expect(cancelled.lastTitle == "Release cancelled")
    }
}

@Suite struct TooltipSettingsTests {
    @Test func tooltipSettingsRoundTripThroughTheFile() {
        let plain = Settings()
        #expect(plain.tooltips && plain.tooltipDetail && plain.tooltipShortcuts && plain.tooltipDelay == .veryShort)
        var s = Settings()
        s.tooltips = false
        s.tooltipDetail = false
        s.tooltipShortcuts = false
        s.tooltipDelay = .system
        let text = ConfigFile.serialize(s)
        #expect(text.contains("tooltips = false") && text.contains("tooltip-delay = macos"))
        let (back, diags) = ConfigFile.parse(text)
        #expect(diags.isEmpty)
        #expect(back == s)
        #expect(ConfigFile.parse("tooltip-delay = soon").diagnostics.count == 1)
        #expect(TooltipDelay.allCases.map(\.milliseconds) == [0, 100, 500, nil])
        #expect(ConfigFile.parse("tooltip-delay = very-short").settings.tooltipDelay == .veryShort)
        // The names of the first version still read.
        #expect(ConfigFile.parse("tooltip-delay = short").settings.tooltipDelay == .veryShort)
        #expect(ConfigFile.parse("tooltip-delay = normal").settings.tooltipDelay == .medium)
        #expect(ConfigFile.parse("tooltip-delay = long").settings.tooltipDelay == .system)
    }

    @Test func repositoriesExplainTheirState() {
        var repo = RepoStatus(root: "/p/proj")
        repo.hasRemote = true
        repo.tracked = true
        repo.upstream = "origin/main"
        repo.branch = "main"
        repo.mainBranch = "main"
        #expect(repo.changesExplanation == "No changes, and the same as origin/main.")
        #expect(repo.branchExplanation == "Follows origin/main. This is the main branch.")
        repo.changed = 2
        #expect(repo.changesExplanation.hasPrefix("Changed, new or deleted files"))
        repo.changed = 0
        repo.behind = 1
        #expect(repo.changesExplanation == "origin/main has 1 commit this checkout does not. Pull brings it in.")
        repo.branch = "feature"
        repo.tracked = false
        repo.notInMain = 3
        #expect(repo.branchExplanation == "Not on the remote yet: Commit & Push creates it there. 3 commits not in main yet: Merge to main brings them in.")
    }
}

@Suite struct RunFailureReviewTests {
    func job(_ id: Int, _ name: String, _ conclusion: String, steps: [(String, String?)] = [("Set up job", "success")]) -> ActionJob {
        ActionJob(id: id, name: name, conclusion: conclusion, steps: steps.map { ActionJob.Step(name: $0.0, conclusion: $0.1) })
    }

    @Test func inAFailFastMatrixTheJobThatFailedIsBlamedNotItsCancelledSiblings() {
        let jobs = [job(1, "test (macos-14)", "cancelled", steps: [("Run tests", "cancelled")]),
                    job(2, "test (macos-15)", "failure", steps: [("Set up job", "success"), ("Run tests", "failure")])]
        #expect(ActionJob.culprit(in: jobs)?.databaseId == 2)
        let reason = RunFailure.classify(run: run(30, conclusion: "failure", finishedAgo: 60), jobs: jobs)
        #expect(reason.kind == .tests && reason.job == "test (macos-15)")
    }

    @Test func stepsAreMatchedByWholeWords() {
        #expect(RunFailure.kind(ofStep: "Inspect bundle") == .step)
        #expect(RunFailure.kind(ofStep: "Deploy design system") == .step)
        #expect(RunFailure.kind(ofStep: "Build and test") == .step)
        #expect(RunFailure.kind(ofStep: "Run unit-tests") == .tests)
        #expect(RunFailure.kind(ofStep: "Codesign app") == .signing)
        #expect(RunFailure.kind(ofStep: "xcodebuild") == .build)
    }

    @Test func aTestAboutBillingIsNoBillingProblem() {
        let jobs = [job(3, "test", "failure", steps: [("Run tests", "failure")])]
        let reason = RunFailure.classify(run: run(31, conclusion: "failure", finishedAgo: 60), jobs: jobs,
                                         annotations: ["BillingTests.swift:12: XCTAssertEqual failed"])
        #expect(reason.kind == .tests)
    }

    @Test func whatStoppedAJobIsNotMistakenForSomethingElse() {
        func reason(_ job: ActionJob, _ notes: [String] = [], _ conclusion: String = "failure") -> RunFailure {
            RunFailure.classify(run: run(40, conclusion: conclusion, finishedAgo: 60), jobs: [job], annotations: notes)
        }
        let protected = reason(job(1, "release", "failure", steps: []), ["Branch \"x\" is not allowed to deploy to release due to environment protection rules."])
        #expect(protected.kind == .notStarted && protected.explanation.contains("not allowed to deploy"))
        #expect(reason(job(1, "test", "failure", steps: [("Run tests", "failure")]), ["LimitTests.swift:3: spending limit was not applied"]).kind == .tests)
        #expect(reason(job(1, "test", "failure"), ["The self-hosted runner: mac1 lost communication with the server."]).kind == .runnerLost)
        #expect(reason(job(1, "test", "stale"), [], "stale").kind == .cancelled)
        for step in ["Sign in to Docker Hub", "Install test dependencies", "Upload build artifact", "Set up job"] {
            #expect(RunFailure.kind(ofStep: step) == .step, "\(step)")
        }
        #expect(RunFailure.kind(ofStep: "Sign the app") == .signing)
    }

    /// A stand-in gh: an old one that does not know a field, and one whose notes cannot be read.
    @Test func anOlderGhStillAnswersAndUnreadNotesAreAskedForAgain() throws {
        let home = tempDir("gh")
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try #"""
        #!/bin/sh
        case "$*" in
          *attempt*) exit 1 ;;
          "run list"*) echo '[]' ;;
          "run view"*) echo '{"jobs":[{"databaseId":7,"name":"test","conclusion":"failure","steps":[]}]}' ;;
          *) [ -f "$HOME/notes" ] && cat "$HOME/notes" ;;
        esac
        """#.write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("gh").path, 0o755)
        let env = ["SPLASHDOWN_TEST_MODE": "1", "HOME": home.path, "PATH": "/usr/bin:/bin"]
        #expect(Actions.runs(slug: "o/r", environment: env) == [])
        let failed = run(41, conclusion: "failure", finishedAgo: 60)
        let unread = Actions.failure(slug: "o/r", run: failed, environment: env)
        #expect(unread?.certain == false && unread?.kind == .notStarted)
        try #"[{"message":"The job was not started because of a billing issue","annotation_level":"failure"}]"#
            .write(to: home.appendingPathComponent("notes"), atomically: true, encoding: .utf8)
        let known = Actions.failure(slug: "o/r", run: failed, environment: env)
        #expect(known?.certain == true && known?.kind == .billing)
    }

    @Test func aRerunIsRememberedApartAndACancelledRunSaysItOnce() {
        #expect(ActionRun(id: 5, workflow: "R", status: "completed", created: now, attempt: 2).attemptKey == "5.2")
        #expect(ActionRun(id: 5, workflow: "R", status: "completed", created: now).attemptKey == "5.1")
        // An older gh does not number them; one that waited for approval carries on under the same number.
        #expect(run(5, conclusion: "failure", startedAgo: 60).attemptKey != run(5, conclusion: "failure", startedAgo: 600).attemptKey)
        #expect(run(5, conclusion: "action_required").attemptKey != run(5, conclusion: "failure").attemptKey)
        var cancelled = ActionsStatus(runs: [run(32, conclusion: "cancelled", finishedAgo: 60)], branch: "main")
        cancelled.lastFailure = RunFailure(kind: .cancelled, job: "test", step: "Run tests")
        #expect(cancelled.lastTitle == "Release cancelled")
        var approval = ActionsStatus(runs: [run(33, conclusion: "action_required", finishedAgo: 60)], branch: "main")
        approval.lastFailure = RunFailure(kind: .approval)
        #expect(approval.lastTitle == "Release needs approval")
    }
}
