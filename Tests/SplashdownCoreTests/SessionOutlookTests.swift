@testable import SplashdownCore
import Foundation
import Testing

@Suite struct SessionOutlookTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func event(_ json: String) -> HookEvent { HookEvent(data: Data(json.utf8))! }

    func runtime(_ state: AgentState, message: String = "", brief: SessionBrief? = nil) -> SessionRuntime {
        var rt = SessionRuntime(id: "s")
        rt.agentState = state
        rt.agentMessage = message
        rt.brief = brief
        return rt
    }

    func repo(branch: String = "main", changed: Int = 0, ahead: Int = 0, behind: Int = 0, notInMain: Int = 0,
              remote: Bool = true) -> RepoStatus {
        var r = RepoStatus(root: "/r")
        r.branch = branch
        r.mainBranch = "main"
        r.hasRemote = remote
        r.tracked = remote
        r.changed = changed
        r.ahead = ahead
        r.behind = behind
        r.notInMain = notInMain
        return r
    }

    @Test func theBriefKeepsTheLastPromptAnswerAndDocument() {
        var brief = SessionBrief()
        do { let changed = brief.note(event(#"{"hook_event_name":"UserPromptSubmit","prompt":"Analyse\nthe login"}"#), now: t0); #expect(changed) }
        #expect(brief.prompt == "Analyse the login" && brief.promptAt == t0)
        #expect(brief.currentReply == nil)
        // A tool writing code is not a document; a report is, given relative to the agent's folder.
        do { let changed = brief.note(event(#"{"hook_event_name":"PostToolUse","tool_name":"Write","cwd":"/p","tool_input":{"file_path":"a.swift"}}"#)); #expect(!changed) }
        do { let changed = brief.note(event(#"{"hook_event_name":"PostToolUse","tool_name":"Read","cwd":"/p","tool_input":{"file_path":"x.md"}}"#)); #expect(!changed) }
        do { let changed = brief.note(event(#"{"hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/h/.claude/projects/p/memory/n.md"}}"#)); #expect(!changed) }
        do { let changed = brief.note(event(#"{"hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/p/CLAUDE.md"}}"#)); #expect(!changed) }
        do { let changed = brief.note(event(#"{"hook_event_name":"PostToolUse","tool_name":"Write","cwd":"/p","tool_input":{"file_path":"docs/report.md"}}"#), now: t0); #expect(changed) }
        #expect(brief.document == "/p/docs/report.md")
        do { let changed = brief.note(event(#"{"hook_event_name":"Stop","last_assistant_message":"Done.\nIt was slow."}"#), now: t0.addingTimeInterval(5)); #expect(changed) }
        #expect(brief.currentReply == "Done. It was slow.")
        // A new prompt: the old answer is not the answer to it.
        _ = brief.note(event(#"{"hook_event_name":"UserPromptSubmit","prompt":"And now?"}"#), now: t0.addingTimeInterval(10))
        #expect(brief.currentReply == nil && brief.reply == "Done. It was slow.")
        // Saved and read back, also from a file with something odd in it.
        let data = try! JSONStore.encoder().encode(brief)
        #expect(try! JSONStore.decoder().decode(SessionBrief.self, from: data) == brief)
        #expect(try! JSONStore.decoder().decode(SessionBrief.self, from: Data(#"{"prompt":5,"reply":"x"}"#.utf8)).reply == "x")
    }

    @Test func eachGitSituationOffersItsNextStep() {
        let done = runtime(.done, brief: SessionBrief(prompt: "p", promptAt: t0, reply: "r", replyAt: t0))
        func outlook(_ r: RepoStatus?) -> SessionOutlook { SessionOutlook(runtime: done, repo: r, inRepository: r != nil) }

        var o = outlook(repo(branch: "feature", changed: 3))
        #expect(o.git == "3 files not committed on feature")
        #expect(o.steps.map(\.title) == ["Commit", "Commit & Push"])
        #expect(o.steps.filter(\.primary).map(\.title) == ["Commit & Push"])
        #expect(!o.allDone && o.state == "Done")

        o = outlook(repo(changed: 1, remote: false))
        #expect(o.git == "1 file not committed")
        #expect(o.steps.map(\.title) == ["Commit"] && o.steps[0].primary)

        o = outlook(repo(branch: "feature", ahead: 2, notInMain: 2))
        #expect(o.git == "2 commits not pushed on feature")
        #expect(o.steps.map(\.title) == ["Push"])

        o = outlook(repo(branch: "feature", notInMain: 1))
        #expect(o.git == "1 commit on feature, not in main")
        #expect(o.steps.map(\.title) == ["Merge to main"])

        o = outlook(repo(behind: 4))
        #expect(o.git == "4 commits to pull" && o.steps.map(\.title) == ["Pull"])

        o = outlook(repo())
        #expect(o.git == "Everything pushed to main" && o.steps.isEmpty)
        #expect(o.allDone && o.state == "All done")

        o = outlook(repo(branch: "feature"))
        #expect(o.git == "feature is in main" && o.allDone)

        // Not in a repository: no git line, and done means all done.
        o = outlook(nil)
        #expect(o.git == nil && o.allDone)
        // In one whose status is not read yet: not called done.
        o = SessionOutlook(runtime: done, repo: nil, inRepository: true)
        #expect(!o.allDone && o.state == "Done")
        // While git is busy, no buttons.
        o = SessionOutlook(runtime: done, repo: repo(changed: 1), inRepository: true, gitBusy: true)
        #expect(o.steps.isEmpty)
    }

    @Test func theAgentsStateComesFirst() {
        let brief = SessionBrief(prompt: "Fix it", promptAt: t0, document: "/p/r.md", documentAt: t0)
        var o = SessionOutlook(runtime: runtime(.waiting, message: "Allow Bash?", brief: brief), repo: repo(changed: 1), inRepository: true,
                               fileExists: { _ in true })
        #expect(o.state == "Waiting for you" && o.detail == "Allow Bash?" && o.tone == .attention)
        // Git steps are there but none is pressed for while the agent is not finished.
        #expect(o.steps.map(\.title) == ["Commit", "Commit & Push", "r.md"] && o.steps.allSatisfy { !$0.primary })
        #expect(!o.allDone)

        o = SessionOutlook(runtime: runtime(.working, message: "Fix it", brief: brief), repo: nil)
        #expect(o.state == "Working" && o.detail == nil) // the prompt is not repeated as what it is doing
        o = SessionOutlook(runtime: runtime(.working, message: "Running tests", brief: brief), repo: nil)
        #expect(o.detail == "Running tests")

        o = SessionOutlook(runtime: runtime(.error, message: "API overloaded", brief: brief), repo: nil)
        #expect(o.state == "Stopped" && o.tone == .problem && !o.allDone)

        o = SessionOutlook(runtime: runtime(.idle), repo: nil)
        #expect(o.state == "Ready" && o.prompt == nil && o.steps.isEmpty)

        // A document from an earlier prompt, or one no longer there, is not offered.
        var later = brief
        later.prompt = "Something else"
        later.promptAt = t0.addingTimeInterval(60)
        #expect(SessionOutlook(runtime: runtime(.done, brief: later), repo: nil, fileExists: { _ in true }).steps.isEmpty)
        #expect(SessionOutlook(runtime: runtime(.done, brief: brief), repo: nil, fileExists: { _ in false }).steps.isEmpty)
        #expect(SessionOutlook(runtime: runtime(.done, brief: brief), repo: nil, fileExists: { _ in true }).steps.map(\.title) == ["r.md"])

        // Never more than four buttons.
        #expect(SessionOutlook.maxSteps == 4)
    }
}
