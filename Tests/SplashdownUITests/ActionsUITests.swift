import SplashdownCore
import Foundation
import Testing

/// Stand-in for the GitHub CLI: answers `gh run list` with whatever `~/runs.json` holds.
private let standInGh = #"""
#!/bin/sh
echo "$*" >> "$HOME/gh-was-asked"
cat "$HOME/runs.json"
"""#

@Suite struct ActionsUITests {
    func runs(_ items: [(id: Int, workflow: String, status: String, conclusion: String, minutesAgo: Int)]) -> String {
        let now = Date()
        let format = ISO8601DateFormatter()
        let list = items.map { item -> String in
            let at = format.string(from: now.addingTimeInterval(TimeInterval(-60 * item.minutesAgo)))
            return """
            {"databaseId":\(item.id),"workflowName":"\(item.workflow)","displayTitle":"Change \(item.id)","headBranch":"main",\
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
        #expect(asked.contains("run list -R o/proj"))

        try runs([(2, "Release", "in_progress", "", 2), (1, "Release", "completed", "failure", 30)]).write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("one building") { line() == "Building Release" })

        try runs([(3, "CI", "in_progress", "", 1), (2, "Release", "in_progress", "", 2), (4, "Lint", "queued", "", 0)])
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("three building") { line() == "Building Release, CI, Lint" })

        try runs([(2, "Release", "completed", "failure", 0)]).write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("last run failed") { line() == "Release failed" })

        // gh gives nothing (signed out, no Actions): no line.
        try "".write(to: file, atomically: true, encoding: .utf8)
        #expect(await app.wait("line gone") { line() == "" })
    }
}
