@testable import SplashdownCore
import Foundation
import Testing

@Suite struct ModelTests {
    @Test func sessionKindsHaveLabels() {
        for kind in SessionKind.allCases {
            #expect(!kind.title.isEmpty)
            #expect(!kind.singular.isEmpty)
            #expect(!kind.symbol.isEmpty)
        }
        #expect(SessionKind.portForward.title == "Port forwards")
        #expect(SessionKind.agent.singular == "Agent")
        #expect(SessionKind.service.title == "Services")
        #expect(SessionKind.tool.singular == "Tool")
        #expect(SessionKind.shell.symbol == "terminal")
    }

    @Test func agentLaunchAndResumeCommands() {
        #expect(AgentKind.claude.launchCommand(sessionID: "abc", settingsPath: "/tmp/my settings.json")
                == "claude --settings '/tmp/my settings.json' --session-id abc")
        #expect(AgentKind.claude.launchCommand(sessionID: nil, settingsPath: nil) == "claude")
        #expect(AgentKind.codex.launchCommand(sessionID: "x", settingsPath: "y") == "codex")
        #expect(AgentKind.claude.resumeCommand(sessionID: "abc", settingsPath: "/s.json") == "claude --settings /s.json --resume abc")
        #expect(AgentKind.claude.resumeCommand(sessionID: nil, settingsPath: nil) == "claude --continue")
        #expect(AgentKind.codex.resumeCommand(sessionID: "t1", settingsPath: nil) == "codex resume t1")
        #expect(AgentKind.codex.resumeCommand(sessionID: nil, settingsPath: nil) == "codex resume --last")
        #expect(AgentKind.gemini.resumeCommand(sessionID: "u", settingsPath: nil) == "gemini --resume u")
        #expect(AgentKind.gemini.resumeCommand(sessionID: nil, settingsPath: nil) == "gemini --resume latest")
        #expect(AgentKind.grok.resumeCommand(sessionID: "g", settingsPath: nil) == "grok -r g")
        #expect(AgentKind.grok.resumeCommand(sessionID: nil, settingsPath: nil) == "grok -c")
        #expect(AgentKind.aider.resumeCommand(sessionID: "ignored", settingsPath: nil) == "aider --restore-chat-history")
        #expect(AgentKind.opencode.resumeCommand(sessionID: "o", settingsPath: nil) == "opencode --session o")
        #expect(AgentKind.opencode.resumeCommand(sessionID: nil, settingsPath: nil) == "opencode --continue")
        for kind in AgentKind.allCases {
            #expect(!kind.displayName.isEmpty)
            #expect(kind.binary == kind.rawValue)
        }
        #expect(AgentKind.claude.displayName == "Claude Code")
    }

    @Test func agentDetection() {
        #expect(AgentKind.detect(processName: "/Users/x/.local/bin/claude") == .claude)
        #expect(AgentKind.detect(processName: "Claude-Code") == .claude)
        #expect(AgentKind.detect(processName: "CODEX") == .codex)
        #expect(AgentKind.detect(processName: "vim") == nil)
        #expect(AgentKind.detect(commandLine: "FOO=1 command claude --model opus") == .claude)
        #expect(AgentKind.detect(commandLine: "npx aider") == .aider)
        #expect(AgentKind.detect(commandLine: "sudo env gemini") == .gemini)
        #expect(AgentKind.detect(commandLine: "ls claude") == nil)
        #expect(AgentKind.detect(commandLine: "") == nil)
        #expect(AgentKind.detect(commandLine: "sudo env FOO=1") == nil)
        #expect(AgentKind.detect(commandLine: "/opt/bin/grok -c") == .grok)
    }

    @Test func agentStateLabels() {
        #expect(AgentState.none.label == "")
        #expect(AgentState.idle.label == "Idle")
        #expect(AgentState.working.label == "Working")
        #expect(AgentState.waiting.label == "Needs you")
        #expect(AgentState.done.label == "Finished")
        #expect(AgentState.error.label == "Error")
    }

    @Test func paneLayoutSplitRemoveReplace() {
        let single = PaneLayout.leaf("a")
        #expect(single.sessionIDs == ["a"])
        #expect(single.splitting("zzz", with: "b", axis: .vertical) == single)
        let two = single.splitting("a", with: "b", axis: .horizontal)
        #expect(two == .split(axis: .horizontal, ratio: 0.5, first: .leaf("a"), second: .leaf("b")))
        let three = two.splitting("b", with: "c", axis: .vertical)
        #expect(three.sessionIDs == ["a", "b", "c"])
        #expect(three.contains("c"))
        #expect(!three.contains("d"))
        #expect(three.removing("b")?.sessionIDs == ["a", "c"])
        #expect(three.removing("a")?.sessionIDs == ["b", "c"])
        #expect(three.removing("nope") == three)
        #expect(single.removing("a") == nil)
        #expect(two.removing("a")?.removing("b") == nil)
        #expect(three.replacing("c", with: "x").sessionIDs == ["a", "b", "x"])
        #expect(single.replacing("a", with: "q") == .leaf("q"))
        #expect(single.replacing("b", with: "q") == single)
        // Removing both children of a nested split collapses it away.
        let nested = PaneLayout.split(axis: .horizontal, ratio: 0.5, first: .leaf("a"),
                                      second: .split(axis: .vertical, ratio: 0.5, first: .leaf("b"), second: .leaf("b")))
        #expect(nested.removing("b") == .leaf("a"))
    }

    @Test func paneLayoutRatiosPruneAndNeighbors() {
        let layout = PaneLayout.leaf("a").splitting("a", with: "b", axis: .horizontal).splitting("b", with: "c", axis: .vertical)
        guard case .split(_, let ratio, _, _) = layout.settingRatio(0.7, at: []) else { Issue.record("not split"); return }
        #expect(ratio == 0.7)
        guard case .split(_, let low, _, _) = layout.settingRatio(0.0, at: []) else { return }
        #expect(low == 0.1)
        guard case .split(_, let high, _, _) = layout.settingRatio(5, at: []) else { return }
        #expect(high == 0.9)
        guard case .split(_, let outer, _, .split(_, let inner, _, _)) = layout.settingRatio(0.3, at: [true]) else { Issue.record("shape"); return }
        #expect(outer == 0.5)
        #expect(inner == 0.3)
        // Path into a leaf leaves things alone.
        #expect(layout.settingRatio(0.3, at: [false]) == layout)
        #expect(PaneLayout.leaf("a").settingRatio(0.3, at: []) == .leaf("a"))
        let left = PaneLayout.split(axis: .horizontal, ratio: 0.5,
                                    first: .split(axis: .vertical, ratio: 0.5, first: .leaf("x"), second: .leaf("y")), second: .leaf("z"))
        guard case .split(_, _, .split(_, let li, _, _), _) = left.settingRatio(0.25, at: [false]) else { Issue.record("shape"); return }
        #expect(li == 0.25)

        #expect(layout.pruned(keeping: ["a", "c"])?.sessionIDs == ["a", "c"])
        #expect(layout.pruned(keeping: []) == nil)
        #expect(layout.neighbor(of: "a", offset: 1) == "b")
        #expect(layout.neighbor(of: "a", offset: -1) == "c")
        #expect(layout.neighbor(of: "c", offset: 1) == "a")
        #expect(layout.neighbor(of: "missing", offset: 1) == "a")
    }

    @Test func layoutCodableRoundTrip() throws {
        let layout = PaneLayout.leaf("a").splitting("a", with: "b", axis: .vertical)
        let data = try JSONStore.encoder().encode(layout)
        #expect(try JSONStore.decoder().decode(PaneLayout.self, from: data) == layout)
    }

    @Test func todoPriorityAndActionKinds() {
        #expect(TodoPriority.low < TodoPriority.high)
        #expect(TodoPriority.normal.label == "Normal")
        #expect(TodoPriority.allCases.map(\.label) == ["Low", "Normal", "High"])
        let all: [ActionKind] = [.permission, .question, .auth, .failed, .finished, .commandFinished, .notification]
        #expect(all.map(\.rank) == [0, 1, 2, 3, 4, 5, 6])
        #expect(all.map(\.blocking) == [true, true, true, true, false, false, false])
        #expect(all.map(\.label) == ["Permission", "Question", "Sign-in", "Failed", "Finished", "Command finished", "Notice"])
    }

    @Test func workspaceStarterAndLookups() {
        var ws = Workspace.starter()
        #expect(ws.contexts.count == 1)
        #expect(ws.activeContext?.name == "Main")
        let context = ws.contexts[0].id
        ws.sessions.append(SessionSpec(contextID: context, name: "Shell"))
        ws.sessions.append(SessionSpec(contextID: context, name: "Shell 2"))
        #expect(ws.uniqueName("Shell", in: context) == "Shell 3")
        #expect(ws.uniqueName("Agent", in: context) == "Agent")
        #expect(ws.session(ws.sessions[0].id)?.name == "Shell")
        #expect(ws.session("nope") == nil)
        #expect(ws.context(nil) == nil)
        #expect(ws.sessions(in: context).count == 2)
        ws.activeContextID = "gone"
        #expect(ws.activeContext?.id == context)
    }

    @Test func normalizeRepairsDanglingReferences() {
        var ws = Workspace()
        ws.normalize()
        #expect(ws.contexts.count == 1)
        #expect(ws.activeContextID == ws.contexts[0].id)

        let context = WorkContext(name: "A", layout: .split(axis: .horizontal, ratio: 0.5, first: .leaf("s1"), second: .leaf("ghost")),
                          focusedSessionID: "ghost")
        ws = Workspace(contexts: [context],
                       sessions: [SessionSpec(id: "s1", contextID: context.id), SessionSpec(id: "orphan", contextID: "no-context")],
                       aliases: [AliasEntry(name: "a", value: "b", contextID: "no-context"), AliasEntry(name: "g", value: "h")],
                       env: [EnvEntry(name: "X", value: "1", contextID: "no-context"), EnvEntry(name: "Y", value: "2", contextID: context.id)],
                       todos: [TodoItem(title: "t", contextID: "no-context", sessionID: "orphan"), TodoItem(title: "u", contextID: context.id, sessionID: "s1")],
                       activeContextID: "no-context")
        ws.normalize()
        #expect(ws.sessions.map(\.id) == ["s1"])
        #expect(ws.activeContextID == context.id)
        #expect(ws.contexts[0].layout == .leaf("s1"))
        #expect(ws.contexts[0].focusedSessionID == "s1")
        #expect(ws.aliases.map(\.name) == ["g"])
        #expect(ws.env.map(\.name) == ["Y"])
        #expect(ws.todos[0].contextID == nil)
        #expect(ws.todos[0].sessionID == nil)
        #expect(ws.todos[1].contextID == context.id)
        #expect(ws.todos[1].sessionID == "s1")
    }

    @Test func snapshotSortsActionsByUrgencyThenAge() {
        let old = Date(timeIntervalSince1970: 10), new = Date(timeIntervalSince1970: 20)
        let snapshot = Snapshot(actions: [
            ActionItem(id: "n", sessionID: "s", kind: .notification, title: "n", createdAt: old),
            ActionItem(id: "p2", sessionID: "s", kind: .permission, title: "p2", createdAt: new),
            ActionItem(id: "f", sessionID: "s", kind: .failed, title: "f", createdAt: old),
            ActionItem(id: "p1", sessionID: "s", kind: .permission, title: "p1", createdAt: old),
        ])
        #expect(snapshot.sortedActions.map(\.id) == ["p1", "p2", "f", "n"])
    }

    @Test func idsAreUnique() {
        #expect(newID() != newID())
        #expect(SessionRuntime(id: "x").runState == .starting)
        #expect(ActionOption(label: "Yes", keys: "1").keys == "1")
    }
}

@Suite struct PanePlacingTests {
    let name: (ID) -> String = { $0 }

    @Test func aSessionDroppedOnEachSideOfAPaneGoesBesideItThere() {
        let one = PaneLayout.leaf("a")
        #expect(one.placing("b", at: .left, of: "a").describe(name) == "h(b,a)")
        #expect(one.placing("b", at: .right, of: "a").describe(name) == "h(a,b)")
        #expect(one.placing("b", at: .top, of: "a").describe(name) == "v(b,a)")
        #expect(one.placing("b", at: .bottom, of: "a").describe(name) == "v(a,b)")
        #expect(one.placing("b", at: .center, of: "a").describe(name) == "b")
        // Inside a split only the pane dropped on is split; the rest keeps its place and size.
        let two = PaneLayout.split(axis: .horizontal, ratio: 0.3, first: .leaf("a"), second: .leaf("c"))
        let placed = two.placing("b", at: .bottom, of: "c")
        #expect(placed.describe(name) == "h(a,v(c,b))")
        guard case .split(_, let ratio, _, _) = placed else { Issue.record("not a split"); return }
        #expect(ratio == 0.3)
    }

    @Test func aPaneDraggedElsewhereMovesAndOntoTheMiddleChangesPlaces() {
        let three = PaneLayout.leaf("a").placing("b", at: .right, of: "a").placing("c", at: .bottom, of: "b")
        #expect(three.describe(name) == "h(a,v(b,c))")
        // Moved: its old pane closes, so it is not shown twice.
        #expect(three.placing("c", at: .left, of: "a").describe(name) == "h(h(c,a),b)")
        #expect(three.placing("a", at: .top, of: "c").describe(name) == "v(b,v(a,c))")
        // Onto the middle of another pane: the two change places.
        #expect(three.placing("a", at: .center, of: "c").describe(name) == "h(c,v(b,a))")
        // Onto itself, or onto a pane that is not there: nothing changes.
        #expect(three.placing("a", at: .right, of: "a") == three)
        #expect(three.placing("a", at: .right, of: "zz") == three)
        #expect(three.placing("a", at: .center, of: "a") == three)
    }

    @Test func theMiddleOfAPaneReplacesAndItsSidesSplit() {
        #expect(PaneEdge.at(x: 50, y: 50, width: 100, height: 100) == .center)
        #expect(PaneEdge.at(x: 5, y: 50, width: 100, height: 100) == .left)
        #expect(PaneEdge.at(x: 95, y: 40, width: 100, height: 100) == .right)
        #expect(PaneEdge.at(x: 50, y: 3, width: 100, height: 100) == .top)
        #expect(PaneEdge.at(x: 60, y: 97, width: 100, height: 100) == .bottom)
        // In a wide pane the sides are measured each against its own length.
        #expect(PaneEdge.at(x: 300, y: 10, width: 1000, height: 100) == .top)
        #expect(PaneEdge.at(x: 0, y: 0, width: 0, height: 0) == .center)
    }
}
