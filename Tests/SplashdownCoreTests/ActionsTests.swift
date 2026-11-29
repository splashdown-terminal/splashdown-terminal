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
    }
}
