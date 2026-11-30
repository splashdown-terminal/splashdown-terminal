@testable import SplashdownCore
import Foundation
import Testing

@Suite struct WorkflowAdvisorTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func facts() -> WorkflowFacts {
        var facts = WorkflowFacts(contextID: "c1", contextName: "Assets", now: now)
        facts.userMemoryPath = "/tmp/none/CLAUDE.md"
        facts.userSettingsFile = "/tmp/none/settings.json"
        facts.skillsFolder = "/tmp/none/skills"
        return facts
    }

    func prompt(_ text: String, session: String, talk: String, daysAgo: Double = 1, auto: Bool? = nil) -> PromptRecord {
        PromptRecord(text: text, sessionID: session, agentSessionID: talk, date: now.addingTimeInterval(-daysAgo * 86_400), auto: auto)
    }

    func day(_ session: String = "s1", daysAgo: Int = 1, _ change: (inout WorkflowSessionDay) -> Void) -> WorkflowSessionDay {
        var day = WorkflowSessionDay(day: WorkflowTally.day(now.addingTimeInterval(-Double(daysAgo) * 86_400)), sessionID: session, updatedAt: now)
        day.contextID = "c1"
        change(&day)
        return day
    }

    func only(_ detector: String, _ facts: WorkflowFacts) -> [Suggestion] {
        WorkflowAdvisor.suggestions(facts).filter { $0.detector == detector }
    }

    @Test func nothingKnownGivesNothingToSuggest() {
        #expect(WorkflowAdvisor.suggestions(facts()).isEmpty)
    }

    @Test func aPromptThatOpensEveryConversationBecomesTheStartPrompt() throws {
        var f = facts()
        for index in 0..<5 {
            f.prompts.append(prompt(index == 3 ? "Starta " : "starta", session: "s\(index % 2)", talk: "t\(index)", daysAgo: Double(index) + 1))
            f.prompts.append(prompt("fix the bug in file \(index)", session: "s\(index % 2)", talk: "t\(index)", daysAgo: Double(index) + 0.9))
        }
        f.prompts.append(prompt("something else first", session: "s0", talk: "t9"))
        let found = try #require(only("start-prompt", f).first)
        #expect(found.kind == .fix)
        #expect(found.title == "Start sessions with “starta” by themselves")
        #expect(found.why == "It opened 5 of your last 6 conversations in this context.")
        #expect(found.action == .startPrompt(contextID: "c1", text: "starta"))
        #expect(found.metric?.sample == 6)
        // Once it is the start prompt, it is not suggested again.
        f.startPrompt = "starta"
        #expect(only("start-prompt", f).isEmpty)
        // Prompts older than the window do not count.
        var old = facts()
        for index in 0..<5 { old.prompts.append(prompt("starta", session: "s\(index % 2)", talk: "t\(index)", daysAgo: 40 + Double(index))) }
        #expect(WorkflowAdvisor.suggestions(old).isEmpty)
    }

    @Test func aLongerPromptTypedAgainAndAgainIsKeptOrMadeASkill() throws {
        var f = facts()
        let text = "review the diff and say what is risky"
        for index in 0..<3 {
            f.prompts.append(prompt("do this first \(index)", session: "s\(index)", talk: "t\(index)", daysAgo: 2))
            f.prompts.append(prompt(text, session: "s\(index)", talk: "t\(index)", daysAgo: 1))
        }
        let keep = try #require(only("repeated-prompt", f).first)
        #expect(keep.action == .savePrompt(title: "review the diff and say", body: text))
        #expect(keep.why == "You typed it 3 times in 3 sessions.")
        // Already in the Prompt Manager: nothing to suggest.
        f.savedPrompts = [WorkflowAdvisor.print("Review the diff  and say what is risky")]
        #expect(only("repeated-prompt", f).isEmpty)

        // A procedure of several lines becomes a skill.
        var g = facts()
        let steps = "Release checklist for the app\n1. run every test and wait for green\n2. bump the version in Package.swift and the changelog\n3. tag it, push the tag and watch the release workflow until it has passed\n4. write three lines about what changed for the users"
        for index in 0..<3 {
            g.prompts.append(prompt("hello \(index)", session: "s\(index)", talk: "t\(index)", daysAgo: 2))
            g.prompts.append(prompt(steps, session: "s\(index)", talk: "t\(index)", daysAgo: 1))
        }
        let skill = try #require(only("repeated-skill", g).first)
        guard case .createSkill(let name, _, let body, let folder) = skill.action else { Issue.record("not a skill"); return }
        #expect(name == "release-checklist-for")
        #expect(body == steps)
        #expect(folder == "/tmp/none/skills")
        g.skillNames = ["release-checklist-for"]
        #expect(only("repeated-skill", g).isEmpty)
        // A short one typed often is left alone: typing it is quicker than fetching it.
        var h = facts()
        for index in 0..<6 { h.prompts.append(prompt("continue", session: "s\(index % 3)", talk: "t\(index % 2)")) }
        #expect(WorkflowAdvisor.suggestions(h).isEmpty)
    }

    @Test func aLineThatRidesAlongInManyPromptsGoesToClaudeMdOrAfterEachPrompt() throws {
        var f = facts()
        for index in 0..<4 {
            f.prompts.append(prompt("do task number \(index) now\nRun the tests before you say it is done.", session: "s\(index % 2)", talk: "t\(index)"))
        }
        let memory = try #require(only("repeated-line", f).first)
        #expect(memory.action == .appendMemory(path: "/tmp/none/CLAUDE.md", lines: ["Run the tests before you say it is done."]))
        #expect(memory.why.contains("4 different prompts"))
        #expect(memory.title == "Say it once, in CLAUDE.md")
        // Typed in the sessions of one project only: that project's own personal file.
        var local = f
        local.sessions = [WorkflowFacts.Session(id: "s0", name: "a", folder: "/repo/api"), WorkflowFacts.Session(id: "s1", name: "b", folder: "/repo/api")]
        #expect(only("repeated-line", local).first?.action == .appendMemory(path: "/repo/api/CLAUDE.local.md", lines: ["Run the tests before you say it is done."]))
        // Markup, data and code that came along in a paste are not instructions; nor is what nobody typed.
        for line in ["</task-notification>", "<status>completed</status>", "\"severity\": \"important\"", "file\": \"Sources/SplashdownCore/Shell.swift",
                     "let x = compute(value: 42);", "see https://example.com/a/b for more", "too short"] {
            #expect(!WorkflowAdvisor.isInstruction(line), "\(line)")
        }
        #expect(WorkflowAdvisor.isInstruction("When completed and reviews passed: push to main"))
        var noise = facts()
        for index in 0..<6 {
            noise.prompts.append(prompt("<task-notification>\n<task-id>a\(index)</task-id>\nThe background task has finished its work now\n</task-notification>", session: "s\(index % 2)", talk: "t\(index)"))
            noise.prompts.append(prompt("look at number \(index)\n<status>completed</status>\n\"severity\": \"important\"", session: "s\(index % 2)", talk: "t\(index)"))
        }
        #expect(WorkflowAdvisor.suggestions(noise).isEmpty)
        #expect(!WorkflowTally.isTyped("<task-notification>\n<task-id>x</task-id>"))
        #expect(!WorkflowTally.isTyped("This session is being continued from a previous conversation that ran out of context."))
        #expect(!WorkflowTally.isTyped("  \n"))
        #expect(WorkflowTally.isTyped("<pasted_content id=\"a1\">do this</pasted_content>"))
        #expect(WorkflowTally.isTyped("< 5 items please"))
        #expect(WorkflowTally.isTyped("push to main"))
        // Someone who sends prompts from the Prompt Manager gets it added there instead.
        f.promptManagerUses = 5
        #expect(only("repeated-line", f).first?.action == .promptFooter("Run the tests before you say it is done."))
        f.promptFooter = "something already"
        #expect(only("repeated-line", f).first?.action == .appendMemory(path: "/tmp/none/CLAUDE.md", lines: ["Run the tests before you say it is done."]))
    }

    @Test func conversationsThatRunOutOfRoomGetAHabitAndAJobRunningAloneStartsOver() throws {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "worker")]
        f.days = [day { $0.compactions = 2; $0.prompts = 3 }, day("s2") { $0.compactions = 2; $0.prompts = 1 }, day("s3") { $0.prompts = 4 }]
        let habit = try #require(only("out-of-room", f).first)
        #expect(habit.kind == .habit)
        #expect(habit.why == "2 sessions ran out of room 4 times in two weeks; each summary drops detail.")
        #expect(habit.metric == SuggestionMetric(name: "compactions", value: 4.0 / 3.0, sample: 3))
        // One summary is no pattern.
        var calm = facts()
        calm.days = [day { $0.compactions = 1; $0.prompts = 3 }]
        #expect(WorkflowAdvisor.suggestions(calm).isEmpty)

        // Summarised again and again with nobody typing: a job that runs alone.
        let first = WorkflowTally.print(of: "starta")!
        f.days = [day { $0.compactions = 7; $0.mostCompactionsUnattended = 6; $0.prompts = 1; $0.firstPromptPrint = first }]
        f.prompts = [prompt("starta", session: "s1", talk: "t1")]
        let over = try #require(only("start-over", f).first)
        #expect(over.action == .startOver(sessionID: "s1", contextID: "c1", prompt: "starta"))
        #expect(over.title == "A fresh conversation for each job in “worker”")
        #expect(only("out-of-room", f).isEmpty)
        // Already starting over: back to the habit.
        f.sessions[0].startOver = true
        #expect(only("start-over", f).isEmpty)
        #expect(only("out-of-room", f).count == 1)
    }

    @Test func aNearlyFullConversationOffersASummaryOnTheUsersTerms() throws {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "api", contextPercent: 62), WorkflowFacts.Session(id: "s2", name: "web", contextPercent: 83.4),
                      WorkflowFacts.Session(id: "s3", name: "busy", contextPercent: 95, working: true)]
        let full = try #require(only("full-context", f).first)
        #expect(full.title == "“web” is 83 % full")
        guard case .typeInSession(let id, let text) = full.action else { Issue.record("not typed"); return }
        #expect(id == "s2")
        #expect(text.hasPrefix("/compact "))
        f.sessions[1].contextPercent = 40
        #expect(only("full-context", f).isEmpty)
    }

    @Test func sessionsStillCalledClaudeAreNamedAfterTheirFirstPrompt() throws {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "Claude"), WorkflowFacts.Session(id: "s2", name: "Claude 2"), WorkflowFacts.Session(id: "s3", name: "performance"),
                      WorkflowFacts.Session(id: "s4", name: "Claude 3")]
        f.prompts = [prompt("Fix the login flow, it loses the session.", session: "s1", talk: "t1", daysAgo: 2), prompt("and then this", session: "s1", talk: "t1"),
                     prompt("speed up the tests", session: "s2", talk: "t2"), prompt("make it faster", session: "s3", talk: "t3")]
        let names = try #require(only("names", f).first)
        #expect(names.action == .renameSessions(["s1": "Fix the login flow", "s2": "speed up the tests"]))
        #expect(names.title == "Name 2 sessions after what they do")
        #expect(WorkflowAdvisor.isDefaultName("Claude Code 12", agent: "claude"))
        #expect(!WorkflowAdvisor.isDefaultName("Claude api", agent: "claude"))
        // One unnamed session is not worth a suggestion.
        f.sessions.remove(at: 1)
        #expect(only("names", f).isEmpty)
    }

    @Test func aProjectWithoutClaudeMdGetsInit() throws {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "api", folder: "/repo/api")]
        f.projectMemory = ["/repo/api": false, "/repo/web": true]
        f.days = [day { $0.prompts = 6; $0.folder = "/repo/api" }]
        let found = try #require(only("project-memory", f).first)
        #expect(found.action == .typeInSession(sessionID: "s1", text: "/init"))
        #expect(found.why.hasPrefix("6 prompts in api, which has none"))
        f.days[0].prompts = 2
        #expect(only("project-memory", f).isEmpty)
    }

    @Test func serversNobodyCallsAreSwitchedOffWhereThatCanBeDone() throws {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "api")]
        f.mcpServers = [WorkflowFacts.MCPServer(name: "unity", settingsFile: "/repo/.claude/settings.local.json"),
                        WorkflowFacts.MCPServer(name: "img2fbx", settingsFile: "/repo/.claude/settings.local.json"),
                        WorkflowFacts.MCPServer(name: "claude.ai Notion")]
        f.days = (1...3).map { ago in day(daysAgo: ago) { $0.toolCalls = 50; $0.tools = ["Bash": 40, "mcp__img2fbx__build": 10] } }
        let found = try #require(only("unused-mcp", f).first)
        #expect(found.action == .disableMCP(file: "/repo/.claude/settings.local.json", servers: ["unity"]))
        #expect(found.why == "unity, claude.ai Notion were not called once in 150 tool calls.")
        // A server only /mcp can switch off: the menu is opened instead.
        f.mcpServers = [WorkflowFacts.MCPServer(name: "claude.ai Notion")]
        #expect(only("unused-mcp", f).first?.action == .typeInSession(sessionID: "s1", text: "/mcp"))
        f.days[0].tools["mcp__claude_ai_Notion__search"] = 1
        #expect(only("unused-mcp", f).isEmpty)
        // Too little use to tell.
        f.days = [day { $0.toolCalls = 20 }]
        f.mcpServers = [WorkflowFacts.MCPServer(name: "unity", settingsFile: "/x")]
        #expect(only("unused-mcp", f).isEmpty)
    }

    @Test func beingAskedAboutCommandsThatOnlyReadBecomesAllowRules() throws {
        #expect(WorkflowAdvisor.allowRule(for: "Bash(git status)") == "Bash(git status *)")
        #expect(WorkflowAdvisor.allowRule(for: "Bash(ls)") == "Bash(ls *)")
        #expect(WorkflowAdvisor.allowRule(for: "Bash(git log)") == "Bash(git log *)")
        // Nothing that can delete, write elsewhere, run something else or read a file's contents with the right argument.
        for unsafe in ["Bash(cat notes.txt)", "Bash(grep x)", "Bash(rg x)", "Bash(swift test)", "Bash(npm test)", "Bash(pytest)", "Bash(tree)", "Bash(git fetch)", "Bash(find .)", "Bash(make)", "Bash(npm run)", "Bash(uv run)", "Bash(gh pr)", "Bash(git branch)", "Bash(git checkout)", "Bash(sort a)",
                       "Bash(xcodebuild)", "Bash(git)", "Bash(swift run)", "Bash(swift)", "Bash(curl x)", "Bash(sh x)", "Bash"] {
            #expect(WorkflowAdvisor.allowRule(for: unsafe) == nil, "\(unsafe)")
        }
        #expect(WorkflowAdvisor.allowRule(for: "Bash(rm build)") == nil)
        #expect(WorkflowAdvisor.allowRule(for: "Bash(git push)") == nil)
        #expect(WorkflowAdvisor.allowRule(for: "Write") == nil)
        #expect(WorkflowTally.permissionKey(tool: "Bash", command: "git status --short") == "Bash(git status)")
        #expect(WorkflowTally.permissionKey(tool: "Bash", command: "ls -la /tmp") == "Bash(ls)")
        #expect(WorkflowTally.permissionKey(tool: "Bash", command: "FOO=1 ./run.sh") == "Bash")
        #expect(WorkflowTally.permissionKey(tool: "Edit", command: nil) == "Edit")

        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "api")]
        f.days = [day { $0.permissionsAsked = 14; $0.toolCalls = 200; $0.asked = ["Bash(git status)": 6, "Bash(git diff)": 4, "Bash(swift test)": 9, "Bash(rm build)": 3, "Bash(ls)": 1] }]
        let found = try #require(only("permissions", f).first)
        #expect(found.action == .allowRules(file: "/tmp/none/settings.json", rules: ["Bash(git diff *)", "Bash(git status *)"]))
        #expect(found.why == "You were asked 10 times in two weeks for commands that only look and change nothing.")
        #expect(found.metric == SuggestionMetric(name: "asks", value: 7, sample: 200))
        // Rules that are already there are not suggested again.
        f.allowRules = ["Bash(git status *)", "Bash(git diff *)"]
        #expect(only("permissions", f).isEmpty)
        // Asked often about other things: Claude's own command for it.
        f.days[0].permissionsAsked = 30
        #expect(only("permissions", f).first?.action == .typeInSession(sessionID: "s1", text: "/fewer-permission-prompts"))
    }

    @Test func agentsLeftWaitingLeadToNotificationsThenTheInboxThenAHabit() throws {
        var f = facts()
        f.days = [day { $0.waits = 4; $0.seconds = ["waiting": 1500]; $0.longestWait = 1000 }, day(daysAgo: 2) { $0.waits = 2; $0.seconds = ["waiting": 300]; $0.longestWait = 200 }]
        f.notifyOnAgent = false
        f.inboxShown = false
        var found = try #require(only("waiting", f).first)
        #expect(found.action == .splashdownSetting(key: "notify-on-agent", value: "true"))
        #expect(found.why == "Agents waited 30 min for you this week over 6 questions; the longest 17 min.")
        f.notifyOnAgent = true
        found = try #require(only("waiting", f).first)
        #expect(found.action == .splashdownSetting(key: "toolbar-show", value: "inbox"))
        f.inboxShown = true
        found = try #require(only("waiting", f).first)
        #expect(found.kind == .habit)
        #expect(found.metric == SuggestionMetric(name: "wait", value: 300, sample: 6))
        // Quick answers: nothing to say.
        f.days = [day { $0.waits = 8; $0.seconds = ["waiting": 200]; $0.longestWait = 60 }]
        #expect(only("waiting", f).isEmpty)
    }

    @Test func agentsInOneFolderGetAWorktreeHabitAndAnIdeaForSplashdown() throws {
        var f = facts()
        f.days = [day { $0.peakWorkingInFolder = 3 }, day(daysAgo: 2) { $0.peakWorkingInFolder = 2 }, day(daysAgo: 3) { $0.peakWorkingInFolder = 1 }]
        let found = only("same-folder", f)
        #expect(found.map(\.kind) == [.habit, .idea])
        #expect(found[0].why == "On 2 days up to 3 agents worked in the same folder at once, where their edits can collide.")
        #expect(found[0].action == .copy("claude --worktree "))
        guard case .addTodo(let title, _) = found[1].action else { Issue.record("not a todo"); return }
        #expect(title == "Splashdown: new agent session in its own worktree")
        f.days.removeFirst()
        #expect(only("same-folder", f).isEmpty)
    }

    @Test func typingWhatAButtonDoesAndSearchingTheWebALotAreNoticed() throws {
        var f = facts()
        for (index, text) in ["push to main", "Push", "main", "merge to main"].enumerated() { f.prompts.append(prompt(text, session: "s1", talk: "t\(index)")) }
        #expect(only("git-buttons", f).first?.why == "You typed “push to main” and the like 4 times; each is a turn for the agent.")
        f.days = [day { $0.tools = ["WebFetch": 20, "WebSearch": 12] }]
        let docs = try #require(only("documentation", f).first)
        #expect(docs.action == .openURL("https://github.com/upstash/context7"))
        f.mcpServers = [WorkflowFacts.MCPServer(name: "context7")]
        #expect(only("documentation", f).isEmpty)
    }

    @Test func theMostWorthwhileComesFirstAndEveryTitleIsShort() {
        var f = facts()
        f.sessions = [WorkflowFacts.Session(id: "s1", name: "worker", contextPercent: 91)]
        f.notifyOnAgent = false
        f.days = [day { $0.compactions = 5; $0.prompts = 2; $0.waits = 6; $0.seconds = ["waiting": 4000]; $0.longestWait = 2000; $0.peakWorkingInFolder = 2 },
                  day(daysAgo: 2) { $0.peakWorkingInFolder = 2 }]
        for index in 0..<4 { f.prompts.append(prompt("push", session: "s1", talk: "t\(index)")) }
        let all = WorkflowAdvisor.suggestions(f)
        #expect(all.count >= 5)
        #expect(all.map(\.weight) == all.map(\.weight).sorted(by: >))
        #expect(all.last?.kind == .idea)
        for suggestion in all {
            #expect(suggestion.title.split(separator: " ").count <= 10, "\(suggestion.title)")
            #expect(suggestion.why.count <= 160, "\(suggestion.why)")
            #expect(Set(all.map(\.id)).count == all.count)
        }
    }

    // MARK: Did it help

    @Test func anAppliedChangeIsMeasuredAgainOnLikeForLike() {
        var f = facts()
        let applied = now.addingTimeInterval(-10 * 86_400)
        let print = WorkflowAdvisor.print("starta")
        let baseline = SuggestionMetric(name: "opener", subject: print, value: 0.9, sample: 10)
        // One conversation since: too early to tell.
        f.prompts = [prompt("starta", session: "s1", talk: "new1", daysAgo: 2, auto: true), prompt("old", session: "s1", talk: "old", daysAgo: 20)]
        #expect(WorkflowAdvisor.outcome(baseline, facts: f, since: applied) == .tooEarly(have: 1, need: 5))
        // Five since, all opened by Splashdown itself: better.
        f.prompts = (0..<5).map { prompt("starta", session: "s1", talk: "n\($0)", daysAgo: Double($0) + 1, auto: true) }
        #expect(WorkflowAdvisor.outcome(baseline, facts: f, since: applied) == .better(now: SuggestionMetric(name: "opener", subject: print, value: 0, sample: 5)))
        // Still typed by hand in four of five: no better.
        f.prompts = (0..<5).map { prompt("starta", session: "s1", talk: "n\($0)", daysAgo: Double($0) + 1, auto: $0 == 0 ? true : nil) }
        #expect(WorkflowAdvisor.outcome(baseline, facts: f, since: applied) == .same(now: SuggestionMetric(name: "opener", subject: print, value: 0.8, sample: 5)))
        #expect(WorkflowAdvisor.describe(SuggestionMetric(name: "opener", subject: print, value: 0.8, sample: 5)) == "typed first in 4 of 5 conversations")

        // Counts from before the change are left out.
        let asks = SuggestionMetric(name: "asks", value: 8, sample: 300)
        f.days = [day(daysAgo: 20) { $0.permissionsAsked = 90; $0.toolCalls = 500 }, day(daysAgo: 3) { $0.permissionsAsked = 2; $0.toolCalls = 100 }]
        #expect(WorkflowAdvisor.outcome(asks, facts: f, since: applied) == .tooEarly(have: 100, need: 150))
        f.days.append(day(daysAgo: 2) { $0.permissionsAsked = 2; $0.toolCalls = 100 })
        #expect(WorkflowAdvisor.outcome(asks, facts: f, since: applied) == .better(now: SuggestionMetric(name: "asks", value: 2, sample: 200)))
        #expect(WorkflowAdvisor.describe(SuggestionMetric(name: "wait", value: 300, sample: 6)) == "5 min per question")
    }

    // MARK: The ledger

    @Test func whatWasAppliedPutOffOrTurnedDownIsNotShownAgain() throws {
        let a = Suggestion(id: "a", detector: "names", kind: .fix, title: "A", why: "")
        let b = Suggestion(id: "b", detector: "waiting", kind: .habit, title: "B", why: "")
        let c = Suggestion(id: "c", detector: "waiting", kind: .fix, title: "C", why: "")
        let d = Suggestion(id: "d", detector: "start-prompt", kind: .fix, title: "D", why: "")
        var ledger = SuggestionLedger()
        #expect(ledger.open([a, b, c, d], now: now).map(\.id) == ["a", "b", "c", "d"])
        ledger.record(a, contextID: "c1", undo: .sessionNames(["s1": "Claude"]), now: now)
        ledger.putOff(d, now: now)
        ledger.turnDown(b)
        // b is gone, and c with it: the same kind of suggestion.
        #expect(ledger.open([a, b, c, d], now: now).isEmpty)
        // A week later what was put off is back.
        #expect(ledger.open([a, b, c, d], now: now.addingTimeInterval(8 * 86_400)).map(\.id) == ["d"])
        // Undone, a suggestion may come back.
        ledger.applied[0].undone = true
        #expect(ledger.open([a], now: now).map(\.id) == ["a"])
        // It survives being saved, and a file from another version.
        let data = try JSONStore.encoder().encode(ledger)
        #expect(try JSONStore.decoder().decode(SuggestionLedger.self, from: data) == ledger)
        let other = try JSONStore.decoder().decode(SuggestionLedger.self, from: Data(#"{"dismissed":["x"],"applied":"?","new":1}"#.utf8))
        #expect(other.dismissed == ["x"])
        #expect(other.applied.isEmpty)
    }

    // MARK: Claude

    @Test func secretsKeysAndAddressesAreTakenOutBeforeAnythingIsSent() {
        let key = "sk-" + "ant-" + String(repeating: "a1B2", count: 6)
        let text = "deploy with token \(key) and ghp_abcdefghijklmnopqrstuvwxyz0123 for someone@example.com, password: hunter2secret, in /Users/someone/Projects/api using my-own-secret-value"
        let clean = WorkflowAdvisor.redact(text, secrets: ["my-own-secret-value", "abc"], home: "/Users/someone")
        for leaked in ["sk-ant", "ghp_", "someone@example.com", "hunter2secret", "/Users/someone", "my-own-secret-value"] { #expect(!clean.contains(leaked), "\(leaked) in \(clean)") }
        #expect(clean.contains("~/Projects/api"))
        #expect(clean.contains("deploy with"))
        #expect(WorkflowAdvisor.redact("commit 0123456789abcdef0123456789abcdef01234567 is fine to read", home: "/x").contains("[redacted]"))
        #expect(WorkflowAdvisor.redact("plain words stay as they are", home: "/x") == "plain words stay as they are")
        // The shapes a review found passing through.
        let more = ["export GITHUB_TOKEN=abc123def456ghi", "DB_PASSWORD: s3cretvalue99", "OPENAI_API_KEY = zzzzyyyyxxxx1111", "Authorization: Bearer abc.def-ghi_jkl123456",
                    "stripe sk_" + "live_" + "abcdefghij1234567890", "gitlab glpat-" + "abcdefghij1234567890", "postgres://admin:hunter2pass@localhost:5432/app",
                    "id 123e4567-e89b-12d3-a456-426614174000 here"]
        for (line, secret) in zip(more, ["abc123def456ghi", "s3cretvalue99", "zzzzyyyyxxxx1111", "abc.def-ghi_jkl123456", "abcdefghij1234567890", "abcdefghij1234567890", "hunter2pass", "426614174000"]) {
            #expect(!WorkflowAdvisor.redact(line, home: "/x").contains(secret), "\(line) → \(WorkflowAdvisor.redact(line, home: "/x"))")
        }
        // A megabyte of pasted data is cut before it is searched, and takes no time. Counted in this
        // thread's own CPU time: on a Mac busy with the other tests the clock on the wall runs on regardless.
        let input = String(repeating: "aB3_", count: 300_000)
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = WorkflowAdvisor.redact(input, home: "/x")
        let took = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e9
        #expect(took < 0.2, "took \(took) s")
    }

    @Test func whatIsSentHoldsNumbersFindingsAndCleanedPrompts() throws {
        var f = facts()
        f.days = [day { $0.prompts = 12; $0.toolCalls = 340; $0.compactions = 3; $0.tools = ["Bash": 300]; $0.modes = ["auto": 12] }]
        f.prompts = [prompt("starta", session: "s1", talk: "t1"), prompt("starta", session: "s1", talk: "t2"),
                     prompt("use key sk-" + "ant-" + String(repeating: "a1B2", count: 6) + " please", session: "s1", talk: "t2")]
        let finding = Suggestion(id: "x", detector: "names", kind: .fix, title: "Name 2 sessions", why: "2 are unnamed, one in /Users/someone/secret-project.")
        let digest = WorkflowAdvisor.digest(f, findings: [finding], home: "/Users/someone")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(digest.utf8)) as? [String: Any])
        #expect(object["context"] as? String == "Assets")
        #expect((object["numbers"] as? [String: Any])?["tool_calls"] as? Int == 340)
        #expect((object["repeated_prompts"] as? [[String: Any]])?.first?["times"] as? Int == 2)
        #expect((object["already_suggested"] as? [[String: Any]])?.first?["title"] as? String == "Name 2 sessions")
        #expect(!digest.contains("sk-ant"))
        // What is already suggested quotes prompts and folders too, and is cleaned like the rest.
        #expect(!digest.contains("/Users/someone"))
    }

    @Test func claudesAnswerIsKeptOnlyWhereItHolds() {
        var f = facts()
        f.skillNames = ["taken"]
        let digest = #"{"numbers":{"tool_calls":340,"prompts":12}}"#
        let answer = """
        {"structured_output":{"suggestions":[
          {"kind":"memory","title":"Say the test rule once","why":"12 prompts repeat it.","text":"- Run the tests before saying done.\\n- Answer in Swedish when I write Swedish."},
          {"kind":"memory","title":"Made up","why":"You did this 77 times.","text":"Never mind."},
          {"kind":"skill","title":"Make the release a skill","why":"It is typed often.","name":"release-app","description":"Releases the app.","text":"1. test\\n2. tag"},
          {"kind":"skill","title":"A skill with a taken name","why":"Often.","name":"taken","text":"x"},
          {"kind":"skill","title":"A skill with a bad name","why":"Often.","name":"Bad Name","text":"x"},
          {"kind":"habit","title":"Say what done looks like","why":"340 tool calls followed 12 prompts.","text":"End each prompt with how you will check the result."},
          {"kind":"other","title":"Unknown kind","why":"x","text":"x"}
        ]}}
        """
        let found = WorkflowAdvisor.claudeSuggestions(from: Data(answer.utf8), digest: digest, facts: f)
        // At most three are read, and of those the one citing a number that was never sent is dropped.
        #expect(found.map(\.title) == ["Say the test rule once", "Make the release a skill"])
        #expect(found[0].action == .appendMemory(path: "/tmp/none/CLAUDE.md", lines: ["Run the tests before saying done.", "Answer in Swedish when I write Swedish."]))
        #expect(found[1].action == .createSkill(name: "release-app", description: "Releases the app.", body: "1. test\n2. tag", folder: "/tmp/none/skills"))
        #expect(found.filter { !$0.fromClaude }.isEmpty)
        // The plain object, and what `claude -p` puts in `result`, are read too; nonsense gives nothing.
        let plain = #"{"suggestions":[{"kind":"habit","title":"Say what done looks like","why":"340 tool calls.","text":"End each prompt with a check."}]}"#
        #expect(WorkflowAdvisor.claudeSuggestions(from: Data(plain.utf8), digest: digest, facts: f).first?.kind == .habit)
        let wrapped = try! JSONSerialization.data(withJSONObject: ["result": plain])
        #expect(WorkflowAdvisor.claudeSuggestions(from: wrapped, digest: digest, facts: f).count == 1)
        #expect(WorkflowAdvisor.claudeSuggestions(from: Data("not json".utf8), digest: digest, facts: f).isEmpty)
        #expect(JSONSerialization.isValidJSONObject(try! JSONSerialization.jsonObject(with: Data(WorkflowAdvisor.claudeSchema.utf8))))
    }

    @Test func everyActionSaysWhatItWillChange() {
        let actions: [SuggestionAction] = [
            .savePrompt(title: "t", body: "b"), .startPrompt(contextID: "c", text: "starta"), .startOver(sessionID: "s", contextID: "c", prompt: "starta"),
            .renameSessions(["s": "api"]), .typeInSession(sessionID: "s", text: "/init"), .appendMemory(path: "/p/CLAUDE.md", lines: ["x"]),
            .createSkill(name: "n", description: "d", body: "b", folder: "/f"), .allowRules(file: "/f.json", rules: ["Bash(ls *)"]),
            .disableMCP(file: "/f.json", servers: ["unity"]), .splashdownSetting(key: "toolbar-show", value: "inbox"), .promptFooter("x"),
            .addTodo(title: "t", notes: "n"), .openURL("https://example.com"), .copy("x"),
        ]
        for action in actions {
            #expect(!action.preview.isEmpty)
            #expect(!action.verb.isEmpty)
            let data = try! JSONStore.encoder().encode(action)
            #expect(try! JSONStore.decoder().decode(SuggestionAction.self, from: data) == action)
        }
        #expect(SuggestionAction.splashdownSetting(key: "toolbar-show", value: "inbox").preview == "The Inbox button is shown in the toolbar.")
        #expect(!SuggestionAction.copy("x").canUndo)
        #expect(SuggestionAction.promptFooter("x").canUndo)
    }
}

@Suite struct WorkflowFilesTests {
    func folder() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/bf-wfiles-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func rulesAreAddedToASettingsFileAndTakenOutAgainLeavingTheRest() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(".claude/settings.json")
        // A file that is not there is made.
        #expect(try WorkflowFiles.add(["Bash(ls *)"], to: ["permissions", "allow"], in: file) == ["Bash(ls *)"])
        #expect(WorkflowFiles.list(["permissions", "allow"], in: file) == ["Bash(ls *)"])
        try WorkflowFiles.remove(["Bash(ls *)"], from: ["permissions", "allow"], in: file)
        #expect(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "{\n\n}")

        try #"{"model":"fable","permissions":{"allow":["Bash(git status *)"],"deny":["Read(./.env)"]},"hooks":{"Stop":[]}}"#.write(to: file, atomically: true, encoding: .utf8)
        let added = try WorkflowFiles.add(["Bash(git status *)", "Bash(swift test *)"], to: ["permissions", "allow"], in: file)
        #expect(added == ["Bash(swift test *)"])
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["model"] as? String == "fable")
        #expect((object["permissions"] as? [String: Any])?["deny"] as? [String] == ["Read(./.env)"])
        #expect((object["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(git status *)", "Bash(swift test *)"])
        #expect(object["hooks"] != nil)
        try WorkflowFiles.remove(added, from: ["permissions", "allow"], in: file)
        object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((object["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(git status *)"])
        #expect(try WorkflowFiles.add(["unity"], to: ["disabledMcpjsonServers"], in: file) == ["unity"])
        #expect(WorkflowFiles.list(["disabledMcpjsonServers"], in: file) == ["unity"])
        try WorkflowFiles.remove(["unity"], from: ["disabledMcpjsonServers"], in: file)
        #expect(WorkflowFiles.list(["disabledMcpjsonServers"], in: file).isEmpty)

        // What is there and is not a list of strings is the user's, and is not replaced.
        for odd in [#"{"permissions":{"allow":"Bash(ls *)"}}"#, #"{"permissions":"all"}"#, #"{"permissions":{"allow":["a",1]}}"#] {
            try odd.write(to: file, atomically: true, encoding: .utf8)
            #expect(throws: WorkflowFiles.Problem.notAList(file.path)) { try WorkflowFiles.add(["x"], to: ["permissions", "allow"], in: file) }
            #expect(try String(contentsOf: file, encoding: .utf8) == odd)
        }
        // Taking out of a file that has gone since does not make it again.
        try FileManager.default.removeItem(at: file)
        try WorkflowFiles.remove(["x"], from: ["permissions", "allow"], in: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // A file that is not a JSON object is left as it is.
        try "[1, 2]".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: WorkflowFiles.Problem.notAnObject(file.path)) { try WorkflowFiles.add(["x"], to: ["permissions", "allow"], in: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "[1, 2]")
    }

    @Test func instructionsGoUnderSplashdownsHeadingInClaudeMdAndComeOutAgain() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("CLAUDE.md")
        #expect(try WorkflowFiles.appendMemory(["Run the tests first."], to: file) == ["Run the tests first."])
        #expect(try String(contentsOf: file, encoding: .utf8) == "\(WorkflowAdvisor.memoryHeading)\n\n- Run the tests first.\n")
        try WorkflowFiles.removeMemory(["Run the tests first."], from: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let own = "# My rules\n\nUse tabs.\n"
        try own.write(to: file, atomically: true, encoding: .utf8)
        try WorkflowFiles.appendMemory(["Run the tests first."], to: file)
        // A second time adds to the same section, and what is there already is not added twice.
        #expect(try WorkflowFiles.appendMemory(["Run the tests first.", "Answer in Swedish."], to: file) == ["Answer in Swedish."])
        #expect(try String(contentsOf: file, encoding: .utf8) == "# My rules\n\nUse tabs.\n\n\(WorkflowAdvisor.memoryHeading)\n\n- Run the tests first.\n- Answer in Swedish.\n")
        try WorkflowFiles.removeMemory(["Answer in Swedish."], from: file)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("- Run the tests first."))
        try WorkflowFiles.removeMemory(["Run the tests first."], from: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# My rules\n\nUse tabs.\n")
        // A file in another encoding would read as empty; it is refused, not replaced by the new line.
        let latin = Data([0x43, 0x61, 0x66, 0xe9, 0x0a])
        try latin.write(to: file)
        #expect(throws: WorkflowFiles.Problem.unreadable(file.path)) { try WorkflowFiles.appendMemory(["x y z"], to: file) }
        #expect(try Data(contentsOf: file) == latin)
        // A file reached through a link is someone's own: emptied of our lines, it stays.
        let real = dir.appendingPathComponent("dotfiles-CLAUDE.md"), link = dir.appendingPathComponent("linked.md")
        try "".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try WorkflowFiles.appendMemory(["Run the tests first."], to: link)
        #expect(try String(contentsOf: real, encoding: .utf8).contains("- Run the tests first."))
        try WorkflowFiles.removeMemory(["Run the tests first."], from: link)
        #expect(FileManager.default.fileExists(atPath: real.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func aSkillIsMadeWithItsInstructionsAndNeverOverAnother() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let made = try WorkflowFiles.createSkill(name: "release-app", description: "Releases the app: it's careful", body: "1. test\n2. tag\n", in: dir)
        let text = try String(contentsOf: made.appendingPathComponent("SKILL.md"), encoding: .utf8)
        #expect(text == "---\nname: release-app\ndescription: 'Releases the app: it''s careful'\n---\n\n1. test\n2. tag\n")
        #expect(SkillCatalog.skills(in: dir, source: .personal).map(\.name) == ["release-app"])
        #expect(throws: WorkflowFiles.Problem.exists(made.path)) { _ = try WorkflowFiles.createSkill(name: "release-app", description: "", body: "x", in: dir) }
        #expect(throws: (any Error).self) { _ = try WorkflowFiles.createSkill(name: "Bad Name", description: "", body: "x", in: dir) }
    }

    @Test func theSetupOfAProjectIsReadFromItsFiles() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        #expect(WorkflowFiles.projectRoot(of: root.appendingPathComponent("src/deep").path) == root.path)
        #expect(WorkflowFiles.projectRoot(of: dir.path) == dir.path)
        #expect(!WorkflowFiles.hasMemory(project: root.path))
        try "x".write(to: root.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        #expect(WorkflowFiles.hasMemory(project: root.path))

        try #"{"mcpServers":{"unity":{},"img2fbx":{},"off-already":{}}}"#.write(to: root.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        try #"{"disabledMcpjsonServers":["off-already"],"permissions":{"allow":["Bash(ls *)"]}}"#.write(to: root.appendingPathComponent(".claude/settings.local.json"), atomically: true, encoding: .utf8)
        let config = dir.appendingPathComponent(".claude.json")
        try #"{"mcpServers":{"image-runner":{}},"projects":{"\#(root.path)":{"mcpServers":{"local-one":{},"switched-off":{}},"disabledMcpServers":["switched-off"]}}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let servers = WorkflowFiles.mcpServers(roots: [root.path], userConfig: config)
        let local = root.appendingPathComponent(".claude/settings.local.json").path
        #expect(servers == [WorkflowFacts.MCPServer(name: "img2fbx", settingsFile: local), WorkflowFacts.MCPServer(name: "unity", settingsFile: local),
                            WorkflowFacts.MCPServer(name: "local-one"), WorkflowFacts.MCPServer(name: "image-runner")])
        try #"{"permissions":{"allow":["Bash(git status *)"]}}"#.write(to: dir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        #expect(WorkflowFiles.allowRules(claudeHome: dir, roots: [root.path]) == ["Bash(git status *)", "Bash(ls *)"])
    }
}
