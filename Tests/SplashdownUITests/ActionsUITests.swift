import SplashdownCore
import Foundation
import Testing

/// Stand-in for the GitHub CLI: answers `gh run list` with whatever `~/runs.json` holds, `gh run view`
/// (a run's jobs) with `~/jobs.json` and `gh api` (GitHub's notes on a job) with `~/notes.json`.
private let standInGh = #"""
#!/bin/sh
echo "$*" >> "$HOME/gh-was-asked"
case "$1 $2" in
  "run view") cat "$HOME/jobs.json" ;;
  api*) cat "$HOME/notes.json" 2>/dev/null || echo "[]" ;;
  *) cat "$HOME/runs.json" ;;
esac
"""#

@Suite struct ActionsUITests {
    func runs(_ items: [(id: Int, workflow: String, status: String, conclusion: String, minutesAgo: Int)]) -> String {
        let now = Date()
        let format = ISO8601DateFormatter()
        let list = items.map { item -> String in
            let at = format.string(from: now.addingTimeInterval(TimeInterval(-60 * item.minutesAgo)))
            return """
            {"databaseId":\(item.id),"attempt":1,"workflowName":"\(item.workflow)","displayTitle":"Change \(item.id)","headBranch":"main",\
            "status":"\(item.status)","conclusion":"\(item.conclusion)","createdAt":"\(at)","startedAt":"\(at)",\
            "updatedAt":"\(at)","url":"https://github.com/o/proj/actions/runs/\(item.id)"}
            """
        }
        return "[" + list.joined(separator: ",") + "]"
    }

    @Test func theLineUnderARepositoryFollowsGitHubActions() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let home = app.userHome
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try standInGh.write(to: bin.appendingPathComponent("gh"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("gh").path, 0o755)
        let file = home.appendingPathComponent("runs.json")
        try runs([(1, "Release", "completed", "success", 90)]).write(to: file, atomically: true, encoding: .utf8)

        let proj = home.appendingPathComponent("proj")
        Repos.git(["init", "-b", "main", proj.path], in: home.path)
        Repos.git(["remote", "add", "origin", "git@github.com:o/proj.git"], in: proj.path)

        _ = await app.newShell()
        app.command("cd ~/proj")
        func line() -> String { (app.state["repoActions"] as? [String: String])?["proj"] ?? "" }
        #expect(await app.wait("last run passed") { line() == "Release passed" })
        let asked = (try? String(contentsOf: home.appendingPathComponent("gh-was-asked"), encoding: .utf8)) ?? ""
        #expect(asked.contains("run list -R github.com/o/proj"))

        // The failed run's jobs, for when it is asked why.
        try #"{"jobs":[{"databaseId":71,"name":"build-and-test","conclusion":"failure","steps":[{"name":"Set up job","conclusion":"success"},{"name":"Run tests","conclusion":"failure"},{"name":"Upload","conclusion":"skipped"}]}]}"#
            .write(to: home.appendingPathComponent("jobs.json"), atomically: true, encoding: .utf8)
        try runs([(2, "Release", "in_progress", "", 2), (1, "Release", "completed", "failure", 30)]).write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("one building") { line() == "Building Release" })

        // The last run failed in its test step: while the next one builds, that stays in sight on a
        // line of its own, with the reason.
        func now() -> String { (app.state["repoActionsNow"] as? [String: String])?["proj"] ?? "" }
        func last() -> String { (app.state["repoActionsLast"] as? [String: String])?["proj"] ?? "" }
        #expect(await app.wait("reason found") { now() == "Building Release" && last() == "Release failed · tests failed" })
        let lines = try app.call(["cmd": "tree"])
        func flat(_ list: [[String: Any]]) -> [[String: Any]] { list.flatMap { [$0] + flat($0["children"] as? [[String: Any]] ?? []) } }
        let ids = flat(lines["nodes"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        #expect(ids.contains("actions.proj.now") && ids.contains("actions.proj.last"))
        let log = (try? String(contentsOf: home.appendingPathComponent("gh-was-asked"), encoding: .utf8)) ?? ""
        #expect(log.contains("run view 1 -R github.com/o/proj --json jobs"))
        #expect(log.contains("api --hostname github.com repos/o/proj/check-runs/71/annotations"))
        // A finished run does not change: its jobs are asked about once.
        try runs([(3, "Release", "in_progress", "", 1), (1, "Release", "completed", "failure", 30)]).write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("next check") {
            ((try? String(contentsOf: home.appendingPathComponent("gh-was-asked"), encoding: .utf8)) ?? "").components(separatedBy: "run list").count > log.components(separatedBy: "run list").count + 1
        })
        let later = (try? String(contentsOf: home.appendingPathComponent("gh-was-asked"), encoding: .utf8)) ?? ""
        #expect(later.components(separatedBy: "run view").count == 2, "\(later)")

        // How several runs at once and a failed one are put into words is checked without the app:
        // ActionsTests.twoAndThreeBuilding and ActionsTests.lastPassedAndFailed.

        // gh gives nothing (signed out, no Actions): no line.
        try "".write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("line gone") { line() == "" })
    }
}
