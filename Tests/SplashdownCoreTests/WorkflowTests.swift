@testable import SplashdownCore
import Foundation
import Testing

@Suite struct WorkflowTallyTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func hook(_ json: [String: Any]) -> HookEvent { HookEvent(json: json)! }

    @Test func hooksAreCountedWithoutKeepingTheirText() throws {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", now: start)
        tally.hook(hook(["hook_event_name": "SessionStart", "source": "startup"]), now: start)
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "starta", "permission_mode": "auto"]), now: start)
        tally.hook(hook(["hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": ["command": "ls"]]), now: start)
        tally.hook(hook(["hook_event_name": "PostToolUse", "tool_name": "mcp__img__build"]), now: start)
        tally.hook(hook(["hook_event_name": "PermissionRequest", "tool_name": "Bash"]), now: start)
        tally.hook(hook(["hook_event_name": "PermissionDenied", "tool_name": "Bash"]), now: start)
        tally.hook(hook(["hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion"]), now: start)
        tally.hook(hook(["hook_event_name": "PreToolUse", "tool_name": "Bash"]), now: start)
        tally.hook(hook(["hook_event_name": "Stop"]), now: start)
        tally.hook(hook(["hook_event_name": "StopFailure"]), now: start)
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": String(repeating: "zebra", count: 100), "permission_mode": "plan"]), now: start)
        // What nobody typed is not a prompt of the user's.
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "<task-notification>\n<task-id>a1</task-id>\n</task-notification>"]), now: start)
        let record = tally.record
        #expect(record.prompts == 2)
        #expect(record.shortPrompts == 1)
        #expect(record.promptCharacters == 6 + 500)
        #expect(record.promptPrints == [WorkflowTally.print(of: "starta")!: 1])
        #expect(record.firstPromptPrint == WorkflowTally.print(of: "starta"))
        #expect(record.modes == ["auto": 1, "plan": 1])
        #expect(record.toolCalls == 2)
        #expect(record.tools == ["Bash": 1, "mcp__img__build": 1])
        #expect(record.permissionsAsked == 1)
        #expect(record.permissionsDenied == 1)
        #expect(record.questions == 1)
        #expect(record.starts == ["startup": 1])
        #expect(record.turns == 1)
        #expect(record.failures == 1)
        #expect(tally.dirty)
        // What is saved holds no word of either prompt.
        let saved = String(decoding: try JSONStore.encoder().encode(record), as: UTF8.self)
        #expect(!saved.contains("starta"))
        #expect(!saved.contains("zebra"))
    }

    @Test func theSamePromptHasTheSamePrintHoweverItIsSpacedOrCased() {
        #expect(WorkflowTally.print(of: "Push to  main\n") == WorkflowTally.print(of: "  push to main"))
        #expect(WorkflowTally.print(of: "push to main") != WorkflowTally.print(of: "merge to main"))
        #expect(WorkflowTally.print(of: "   ") == nil)
        #expect(WorkflowTally.print(of: String(repeating: "x", count: WorkflowTally.printLimit + 1)) == nil)
    }

    @Test func timeGoesToTheStateTheSessionWasIn() {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", now: start)
        tally.observe(.working, now: start)
        tally.observe(.working, now: start + 10)
        tally.observe(.waiting, now: start + 20)   // 20 s of work, then it asks
        tally.observe(.waiting, now: start + 25)
        tally.observe(.working, now: start + 50)   // answered after 30 s
        tally.observe(.waiting, now: start + 60)   // asks again
        tally.observe(.done, now: start + 65)      // answered after 5 s, and finished
        tally.observe(.idle, now: start + 75)
        tally.observe(.idle, now: start + 80)
        let record = tally.record
        #expect(record.seconds["working"] == 30)
        #expect(record.seconds["waiting"] == 35)
        #expect(record.seconds["done"] == 10)
        #expect(record.seconds["idle"] == 5)
        #expect(record.waits == 2)
        #expect(record.longestWait == 30)
    }

    @Test func aGapTooLongToBeOneLookIsNotCounted() {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", now: start)
        tally.observe(.waiting, now: start)
        tally.observe(.waiting, now: start + 5)
        tally.observe(.waiting, now: start + 3600) // the Mac slept
        tally.observe(.waiting, now: start + 3605)
        #expect(tally.record.seconds["waiting"] == 10)
    }

    @Test func workWithoutAPromptAndItsSummariesAreMeasured() {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", now: start)
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "starta"]), now: start)
        tally.observe(.working, now: start)
        for step in 1...6 { tally.observe(.working, now: start + Double(step) * 20) }
        tally.hook(hook(["hook_event_name": "SessionStart", "source": "compact"]), now: start + 120)
        tally.hook(hook(["hook_event_name": "SessionStart", "source": "compact"]), now: start + 120)
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "and now the tests"]), now: start + 120)
        tally.observe(.working, now: start + 130)
        tally.hook(hook(["hook_event_name": "SessionStart", "source": "compact"]), now: start + 130)
        #expect(tally.record.longestUnattended == 120)
        #expect(tally.record.compactions == 3)
        #expect(tally.record.mostCompactionsUnattended == 2)
        #expect(tally.record.starts == ["compact": 3])
    }

    @Test func aNewDayStartsTheCountsOverAndKeepsWhoTheSessionIs() {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", run: "r1", now: start)
        tally.identify(contextID: "c1", contextName: "Assets", kind: "agent", agent: "claude", conversation: "conv", folder: "/repo", workFolder: "/repo")
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "starta"]), now: start)
        tally.observe(.working, now: start)
        tally.roll(to: "2026-11-30", now: start + 10)
        tally.observe(.working, now: start + 20)
        tally.hook(hook(["hook_event_name": "UserPromptSubmit", "prompt": "next"]), now: start + 20)
        let record = tally.record
        #expect(record.day == "2026-11-30")
        #expect(record.run == "r1")
        #expect(record.prompts == 1)
        #expect(record.firstPromptPrint == nil) // the session's first prompt was yesterday
        #expect(record.contextName == "Assets")
        #expect(record.workFolder == nil)       // the same folder as the session's own
        #expect(record.seconds["working"] == 20)
    }

    @Test func agentsWorkingSideBySideAndTheFullestContextArePeaks() {
        var tally = WorkflowTally(sessionID: "s1", day: "2026-11-29", now: start)
        tally.together(inContext: 5, inFolder: 3) // not working: not counted
        tally.observe(.working, now: start)
        tally.together(inContext: 2, inFolder: 1)
        tally.together(inContext: 4, inFolder: 3)
        tally.together(inContext: 3, inFolder: 2)
        tally.context(percent: 41)
        tally.context(percent: 72.5)
        tally.context(percent: 12)
        tally.context(percent: nil)
        #expect(tally.record.peakWorkingInContext == 4)
        #expect(tally.record.peakWorkingInFolder == 3)
        #expect(tally.record.peakContextPercent == 72.5)
    }

    @Test func aRecordFromAnotherVersionIsStillRead() throws {
        let old = #"{"day":"2026-11-29","sessionID":"s1","prompts":3,"somethingNew":{"a":1},"tools":"not a table"}"#
        let record = try JSONStore.decoder().decode(WorkflowSessionDay.self, from: Data(old.utf8))
        #expect(record.prompts == 3)
        #expect(record.tools.isEmpty)
        #expect(record.version == 1)
    }

    @Test func measuringIsOnUntilTheSettingsFileSaysOtherwise() {
        #expect(Settings().workflowMeasure)
        #expect(ConfigFile.parse("font-size = 13\n").settings.workflowMeasure)
        #expect(!ConfigFile.parse("workflow-measure = false\n").settings.workflowMeasure)
        #expect(ConfigFile.parse("workflow-measure = perhaps\n").diagnostics.count == 1)
        var off = Settings()
        off.workflowMeasure = false
        #expect(!ConfigFile.parse(ConfigFile.patch("font-size = 13\n", with: off)).settings.workflowMeasure)
    }

    @Test func theDayIsTheLocalCalendarDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm")!
        // 23:30 UTC on 28 November is 00:30 on the 29th in Stockholm.
        let date = ISO8601DateFormatter().date(from: "2026-11-28T23:30:00Z")!
        #expect(WorkflowTally.day(date, calendar: calendar) == "2026-11-29")
    }
}

@Suite struct WorkflowProgressTests {
    @Test func enoughIsTwentyPromptsInFiveSessionsOnThreeDays() {
        var progress = WorkflowProgress()
        #expect(progress.context("c1").steps.map(\.have) == [0, 0, 0])
        #expect(progress.context(nil).fraction == 0)
        for index in 0..<19 { progress.prompt(context: "c1", session: "s\(index % 4)", day: "2026-11-2\(index % 2)") }
        var c1 = progress.context("c1")
        #expect(c1.steps == [WorkflowProgress.Step(name: "prompts", have: 19, need: 20), WorkflowProgress.Step(name: "sessions", have: 4, need: 5),
                             WorkflowProgress.Step(name: "days", have: 2, need: 3)])
        #expect(!c1.isEnough)
        #expect(c1.fraction > 0.7 && c1.fraction < 1)
        // The twentieth prompt, in a fifth session, on a third day.
        progress.prompt(context: "c1", session: "s4", day: "2026-11-22")
        c1 = progress.context("c1")
        #expect(c1.isEnough)
        #expect(c1.fraction == 1)
        // Each context is counted for itself.
        progress.prompt(context: "c2", session: "s9", day: "2026-11-22")
        #expect(progress.context("c2").steps.map(\.have) == [1, 1, 1])
        #expect(!progress.context("c2").isEnough)
        progress.keep(only: ["c2"])
        #expect(progress.context("c1").prompts == 0)
    }

    @Test func progressSurvivesBeingSavedAndAFileFromAnotherVersion() throws {
        var progress = WorkflowProgress(since: Date(timeIntervalSince1970: 1_800_000_000))
        progress.prompt(context: "c1", session: "s1", day: "2026-11-29")
        let data = try JSONStore.encoder().encode(progress)
        #expect(try JSONStore.decoder().decode(WorkflowProgress.self, from: data) == progress)
        let other = #"{"contexts":{"c1":{"prompts":7,"sessions":"?","extra":1}},"new":true}"#
        let read = try JSONStore.decoder().decode(WorkflowProgress.self, from: Data(other.utf8))
        #expect(read.context("c1").prompts == 7)
        #expect(read.context("c1").sessions.isEmpty)
    }

    @Test func theButtonIsShownUntilSwitchedOff() {
        #expect(Settings().shows(.improve))
        #expect(ToolbarItem.improve.title == "Improve")
        #expect(ToolbarItem(configName: "improve") == .improve)
        #expect(!ConfigFile.parse("toolbar-hidden = improve\n").settings.shows(.improve))
        #expect(KeyActions.all.contains { $0.name == "toggle_improve" && $0.command == "panel.improve" })
    }
}

@Suite struct WorkflowLogTests {
    func folder() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/bf-wf-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func record(_ session: String, day: String = "2026-11-29", run: String, prompts: Int, at seconds: Double) -> Data {
        var record = WorkflowSessionDay(day: day, sessionID: session, run: run, updatedAt: Date(timeIntervalSince1970: seconds))
        record.prompts = prompts
        record.longestWait = Double(prompts)
        record.contextName = "context of \(run)"
        return try! JSONStore.encoder().encode(record)
    }

    @Test func whatIsWrittenOpensOnlyWithThePrivateKey() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = WorkflowLog.newKeyPair()
        #expect(WorkflowLog.publicKey(of: pair.privateKey) == pair.publicKey)
        let file = dir.appendingPathComponent("2026-11.log")
        let writer = try WorkflowLog.Writer(publicKey: pair.publicKey)
        try writer.append([Data("the first record".utf8), Data("the second".utf8)], to: file)
        try writer.append([Data("the third".utf8)], to: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("record"))
        #expect(text.split(separator: "\n").filter { $0.hasPrefix("K ") }.count == 2)
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(WorkflowLog.read(file, privateKey: pair.privateKey).map { String(decoding: $0, as: UTF8.self) } == ["the first record", "the second", "the third"])
        #expect(WorkflowLog.read(file, privateKey: WorkflowLog.newKeyPair().privateKey).isEmpty)
        #expect(WorkflowLog.read(file, privateKey: "not a key").isEmpty)
        // The public key beside the file does not open it.
        #expect(WorkflowLog.read(file, privateKey: pair.publicKey).isEmpty)
        #expect(throws: WorkflowLog.Problem.badKey) { _ = try WorkflowLog.Writer(publicKey: "nonsense") }
    }

    @Test func twoWritersShareAFileAndDamageCostsOnlyItsLine() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = WorkflowLog.newKeyPair()
        let file = dir.appendingPathComponent("2026-11.log")
        let first = try WorkflowLog.Writer(publicKey: pair.publicKey)
        try first.append([Data("one".utf8)], to: file)
        let second = try WorkflowLog.Writer(publicKey: pair.publicKey)
        try second.append([Data("two".utf8)], to: file)
        let handle = try FileHandle(forWritingTo: file)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("R AAAA\nsomething else\nR !!!\n".utf8))
        try handle.close()
        try first.append([Data("three".utf8)], to: file)
        try second.append([Data("four".utf8)], to: file)
        #expect(WorkflowLog.read(file, privateKey: pair.privateKey).map { String(decoding: $0, as: UTF8.self) } == ["one", "two", "three", "four"])
        try FileManager.default.removeItem(at: file)
        try first.append([Data("five".utf8)], to: file)
        #expect(WorkflowLog.read(file, privateKey: pair.privateKey).map { String(decoding: $0, as: UTF8.self) } == ["five"])
    }

    @Test func aSessionsDayIsItsLastRecordPerRunWithTheRunsAddedUp() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = WorkflowLog.newKeyPair()
        let writer = try WorkflowLog.Writer(publicKey: pair.publicKey)
        let november = dir.appendingPathComponent("2026-11.log"), december = dir.appendingPathComponent("2026-12.log")
        try writer.append([record("s1", run: "a", prompts: 1, at: 10), record("s2", run: "a", prompts: 7, at: 11),
                           record("s1", run: "a", prompts: 4, at: 20)], to: november)
        // The service was replaced: the same session is counted on in a new run.
        try writer.append([record("s1", run: "b", prompts: 2, at: 30), record("s1", run: "b", prompts: 5, at: 40)], to: november)
        try writer.append([record("s1", day: "2026-12-01", run: "b", prompts: 9, at: 50)], to: december)
        let days = WorkflowLog.days(in: dir, privateKey: pair.privateKey)
        #expect(days.count == 3)
        let first = try #require(days.first { $0.sessionID == "s1" && $0.day == "2026-11-29" })
        #expect(first.prompts == 9)
        #expect(first.longestWait == 5)
        #expect(first.contextName == "context of b")
        #expect(days.first { $0.sessionID == "s2" }?.prompts == 7)
        #expect(days.first { $0.day == "2026-12-01" }?.prompts == 9)
        #expect(WorkflowLog.days(in: dir, privateKey: WorkflowLog.newKeyPair().privateKey).isEmpty)
    }

    @Test func monthsLongPastAreRemoved() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["2025-09.log", "2025-10.log", "2026-11.log", "public.key", "notes.log"] {
            try Data().write(to: dir.appendingPathComponent(name))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z")!
        WorkflowLog.prune(dir, keepingMonths: 13, now: now, calendar: calendar)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["2025-10.log", "2026-11.log", "notes.log", "public.key"])
        #expect(WorkflowLog.file(in: dir, for: now, calendar: calendar).lastPathComponent == "2026-11.log")
    }
}
