@testable import SplashdownCore
import Foundation
import Testing

@Suite struct SkillsTests {
    func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func skillsAndCommandsAreFoundWhereClaudeCodeLooks() throws {
        let root = tempDir("skills")
        let home = root.appendingPathComponent("claude")
        let repo = root.appendingPathComponent("repo")
        let project = repo.appendingPathComponent("app/sub")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try write("---\nname: review\ndescription: 'Reviews it''s code'\n---\nBody", home.appendingPathComponent("skills/review/SKILL.md"))
        try write("---\ndescription: >\n  Folded over\n  two lines\n---\n", home.appendingPathComponent("skills/folded/SKILL.md"))
        try write("# Starts the day\nDo things", home.appendingPathComponent("commands/starta.md"))
        try write("---\nname: deploy\n---\n", repo.appendingPathComponent(".claude/skills/deploy/SKILL.md"))
        try write("---\nname: near\n---\n", project.appendingPathComponent(".claude/skills/near/SKILL.md"))
        try write("---\nname: docs\ndescription: d\n---\n", home.appendingPathComponent("skills/synced/abc/docs/SKILL.md"))
        let plugin = root.appendingPathComponent("plugincache/tool/1.0")
        try write("---\nname: lint\n---\n", plugin.appendingPathComponent("skills/lint/SKILL.md"))
        try write(#"{"version":2,"plugins":{"tool@market":[{"scope":"user","installPath":"\#(plugin.path)"}]}}"#,
                  home.appendingPathComponent("plugins/installed_plugins.json"))
        // Not a skill: no SKILL.md.
        try FileManager.default.createDirectory(at: home.appendingPathComponent("skills/empty"), withIntermediateDirectories: true)

        let found = SkillCatalog.scan(claudeHome: home, project: project.path)
        let byName = Dictionary(found.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(Set(byName.keys) == ["review", "folded", "starta", "deploy", "near", "docs", "lint"])
        #expect(byName["review"]?.description == "Reviews it's code" && byName["review"]?.source == .personal)
        #expect(byName["folded"]?.description == "Folded over two lines")
        #expect(byName["starta"]?.kind == .command && byName["starta"]?.description == "Starts the day")
        #expect(byName["deploy"]?.source == .project(repo.standardizedFileURL.path))
        #expect(byName["near"]?.source == .project(project.standardizedFileURL.path))
        #expect(byName["docs"]?.source == .synced && byName["docs"]?.isOwn == false)
        #expect(byName["lint"]?.source == .plugin("tool") && byName["lint"]?.callNames == ["tool:lint"])
        // Without a project, only the ones found everywhere.
        #expect(!SkillCatalog.scan(claudeHome: home, project: nil).contains { $0.name == "deploy" })
    }

    @Test func onAndOffAreWrittenWhereClaudeCodeReadsThem() throws {
        let root = tempDir("overrides")
        let home = root.appendingPathComponent("claude")
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try write(#"{"theme": "dark", "permissions": {"allow": ["Bash(ls)"]}}"#, home.appendingPathComponent("settings.json"))
        let personal = SkillInfo(name: "review", description: "", source: .personal, kind: .skill, path: "/x", file: "/x/SKILL.md")
        let local = SkillInfo(name: "deploy", description: "", source: .project(repo.path), kind: .skill, path: "/y", file: "/y/SKILL.md")

        let userFile = SkillCatalog.settingsFile(for: personal, claudeHome: home, project: repo.path)
        try SkillCatalog.setState(.off, for: "review", in: userFile)
        let projectFile = SkillCatalog.settingsFile(for: local, claudeHome: home, project: repo.path)
        #expect(projectFile.path.hasSuffix("repo/.claude/settings.local.json"))
        try SkillCatalog.setState(.nameOnly, for: "deploy", in: projectFile)

        let states = SkillCatalog.states(claudeHome: home, project: repo.path)
        #expect(states["review"]?.state == .off && states["deploy"]?.state == .nameOnly)
        // Everything else in the user's settings is kept.
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: userFile)) as? [String: Any]
        #expect(object?["theme"] as? String == "dark" && (object?["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(ls)"])
        // On is the default: the entry goes, and so does an empty skillOverrides.
        try SkillCatalog.setState(.on, for: "review", in: userFile)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: userFile)) as? [String: Any]
        #expect(after?["skillOverrides"] == nil && after?["theme"] as? String == "dark")
        // A file that is not a JSON object is left alone.
        let broken = root.appendingPathComponent("broken.json")
        try write("[1, 2", broken)
        #expect(throws: SkillCatalog.SettingsError.self) { try SkillCatalog.setState(.off, for: "x", in: broken) }
        #expect(try String(contentsOf: broken, encoding: .utf8) == "[1, 2")
    }

    @Test func aNewSkillIsAFolderWithASkillFile() throws {
        let folder = tempDir("newskill").appendingPathComponent("skills")
        let file = try SkillCatalog.create(name: "my-skill", description: "Does it's thing", in: folder)
        let found = SkillCatalog.skills(in: folder, source: .personal)
        #expect(found.map(\.name) == ["my-skill"] && found.first?.description == "Does it's thing" && found.first?.file == file.path)
        #expect(throws: (any Error).self) { try SkillCatalog.create(name: "my-skill", description: "", in: folder) }
        #expect(SkillCatalog.nameProblem("My Skill") != nil && SkillCatalog.nameProblem("synced") != nil && SkillCatalog.nameProblem("ok-1") == nil)
    }

    @Test func skillUsesAreCountedFromTheTranscriptOnce() {
        var scanner = TranscriptScanner()
        let call = #"{"type":"assistant","uuid":"a1","message":{"id":"m1","model":"claude-x","usage":{"input_tokens":1,"output_tokens":1},"content":[{"type":"tool_use","id":"toolu_1","name":"Skill","input":{"skill":"code-review"}}]}}"#
        let blob = #"{"type":"api-request-blob","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"Skill","input":{"skill":"code-review"}}]}}"#
        let typed = #"{"type":"user","uuid":"u1","message":{"role":"user","content":"<command-name>/starta</command-name>\n<command-args></command-args>"}}"#
        let mention = #"{"type":"user","uuid":"u2","message":{"content":[{"type":"tool_result","content":"the \"Skill\" tool"}]}}"#
        scanner.ingest(Data((call + "\n" + blob + "\n" + call + "\n" + typed + "\n" + mention + "\n").utf8))
        #expect(scanner.usage.skills == ["code-review": 1, "starta": 1])
        #expect(scanner.usage.messages == 1)
        let plugin = SkillInfo(name: "lint", description: "", source: .plugin("tool"), kind: .skill, path: "", file: "")
        #expect(SkillCatalog.uses(plugin, in: ["tool:lint": 2, "lint": 5]) == 2)
    }
}

@Suite struct SkillsPrecedenceTests {
    func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aFolderOutsideARepositoryIsItsOwnProject() throws {
        let root = tempDir("norepo")
        let project = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let home = root.appendingPathComponent("claude")
        let resolved = project.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(SkillCatalog.projectRoots(project.path, claudeHome: home) == [resolved])
        #expect(SkillCatalog.projectRoot(project.path, claudeHome: home) == resolved)
    }

    @Test func turningAProjectSkillBackOnOverridesTheUsersOff() throws {
        let root = tempDir("precedence")
        let home = root.appendingPathComponent("claude")
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try write(#"{"skillOverrides": {"deploy": "off"}}"#, home.appendingPathComponent("settings.json"))
        let skill = SkillInfo(name: "deploy", description: "", source: .project(repo.path), kind: .skill, path: "/y", file: "/y/SKILL.md")
        let now = try SkillCatalog.change(skill, to: .on, claudeHome: home, project: repo.path)
        #expect(now.state == .on)
        // Off again, then on: back to no entry at all in the project's file (the user's still says off, so "on" stays).
        #expect(try SkillCatalog.change(skill, to: .off, claudeHome: home, project: repo.path).state == .off)
        #expect(try SkillCatalog.change(skill, to: .on, claudeHome: home, project: repo.path).state == .on)
        // A personal skill set off while the project's local settings say on: that local entry goes.
        let personal = SkillInfo(name: "deploy", description: "", source: .personal, kind: .skill, path: "/x", file: "/x/SKILL.md")
        #expect(try SkillCatalog.change(personal, to: .off, claudeHome: home, project: repo.path).state == .off)
    }

    @Test func plainValuesGoOnOverIndentedLinesAndLongCommandsCount() {
        #expect(SkillCatalog.frontmatter("---\ndescription: Reviews code\n  for style issues\nname: r\n---\n")["description"] == "Reviews code for style issues")
        var scanner = TranscriptScanner()
        // A meta entry is not a typed command; one with long pasted arguments still is.
        let meta = #"{"type":"user","isMeta":true,"uuid":"u8","message":{"content":"<command-name>/meta</command-name>"}}"#
        let long = #"{"type":"user","uuid":"u9","message":{"content":"<command-name>/review</command-name><command-args>"# + String(repeating: "x", count: 100_000) + #"</command-args>"}}"#
        let summary = #"{"type":"user","isCompactSummary":true,"uuid":"u7","message":{"content":"<command-name>/review</command-name>"}}"#
        let quoted = #"{"type":"user","uuid":"u6","message":{"content":"Earlier: <command-name>/review</command-name>"}}"#
        scanner.ingest(Data((meta + "\n" + long + "\n" + summary + "\n" + quoted + "\n").utf8))
        #expect(scanner.usage.skills == ["review": 1])
        #expect(SkillCatalog.nameProblem("my-claude-tool") != nil)
    }

    @Test func theWeekScanKeepsSkillCountingOffAndSymlinksStayLinks() throws {
        var week = TranscriptScanner(countsSkills: false)
        week.setWindow(Date())
        let call = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"x"}}]}}"#
        week.ingest(Data((call + "\n").utf8))
        #expect(week.skillUses.isEmpty)

        let root = tempDir("link")
        let real = root.appendingPathComponent("dotfiles/settings.json"), link = root.appendingPathComponent("claude/settings.json")
        try write(#"{"theme": "dark"}"#, real)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try SkillCatalog.setState(.off, for: "x", in: link)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(try String(contentsOf: real, encoding: .utf8).contains("\"x\" : \"off\""))
    }

    @Test func theProjectsLocalSettingFollowsTheChange() throws {
        let root = tempDir("local")
        let home = root.appendingPathComponent("claude"), repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try write(#"{"skillOverrides": {"foo": "off"}}"#, repo.appendingPathComponent(".claude/settings.json"))
        try write(#"{"skillOverrides": {"foo": "on"}}"#, repo.appendingPathComponent(".claude/settings.local.json"))
        let foo = SkillInfo(name: "foo", description: "", source: .personal, kind: .skill, path: "/f", file: "/f/SKILL.md")
        #expect(try SkillCatalog.change(foo, to: .nameOnly, claudeHome: home, project: repo.path).state == .nameOnly)
    }

    @Test func aProjectWhoseClaudeFolderIsClaudesOwnIsNotReadTwice() throws {
        let repo = tempDir("ownclaude").appendingPathComponent("work")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try write("---\nname: one\n---\n", repo.appendingPathComponent(".claude/skills/one/SKILL.md"))
        let found = SkillCatalog.scan(claudeHome: repo.appendingPathComponent(".claude"), project: repo.path)
        #expect(found.map(\.name) == ["one"] && found.first?.source == .personal)
    }

    @Test func homeIsExpandedOnlyAtTheStart() {
        #expect(SkillCatalog.expandHome("~/.c", home: "/h") == "/h/.c")
        #expect(SkillCatalog.expandHome("${HOME}/.c", home: "/h") == "/h/.c")
        #expect(SkillCatalog.expandHome("$HOME", home: "/h") == "/h")
        #expect(SkillCatalog.expandHome("$HOMEBREW/x", home: "/h") == "$HOMEBREW/x")
        #expect(SkillCatalog.claudeHome(environment: ["HOME": "/h", "CLAUDE_CONFIG_DIR": ""]).path == "/h/.claude")
    }

    @Test func namespacedCommandsAreNamedByTheirFolder() throws {
        let folder = tempDir("cmds")
        try write("Commit it", folder.appendingPathComponent("git/commit.md"))
        let found = SkillCatalog.commands(in: folder, source: .personal)
        #expect(found.map(\.name) == ["commit"] && found.first?.description == "(git) Commit it")
        // Back on with nothing set: no settings file appears.
        let none = folder.appendingPathComponent("nothing/settings.local.json")
        try SkillCatalog.setState(.on, for: "commit", in: none)
        #expect(!FileManager.default.fileExists(atPath: none.path))
    }

    @Test func disabledAndOtherProjectsPluginsAreLeftOut() throws {
        let root = tempDir("plugins")
        let home = root.appendingPathComponent("claude")
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b"), c = root.appendingPathComponent("c")
        try write(#"{"plugins":{"one@m":[{"scope":"user","installPath":"\#(a.path)"},{"scope":"project","projectPath":"/elsewhere","installPath":"\#(b.path)"}],"two@m":[{"scope":"project","projectPath":"/elsewhere","installPath":"\#(c.path)"}],"off@m":[{"installPath":"/z"}]}}"#,
                  home.appendingPathComponent("plugins/installed_plugins.json"))
        try write(#"{"enabledPlugins": {"off@m": false}}"#, home.appendingPathComponent("settings.json"))
        let found = SkillCatalog.pluginFolders(claudeHome: home, root: nil, project: nil)
        #expect(found.map(\.0) == ["one"] && found.first?.1.path == a.path)
    }
}
