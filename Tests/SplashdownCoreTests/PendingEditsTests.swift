import SplashdownCore
import Foundation
import Testing

@Suite struct PendingEditsTests {
    let t0 = Date(timeIntervalSince1970: 1000)

    func base() -> (Snapshot, WorkContext, SessionSpec) {
        let context = WorkContext(name: "Main")
        let session = SessionSpec(contextID: context.id, name: "one")
        var ws = Workspace(contexts: [context], sessions: [session], activeContextID: context.id)
        ws.contexts[0].layout = .leaf(session.id)
        ws.contexts[0].focusedSessionID = session.id
        return (Snapshot(workspace: ws, runtimes: [session.id: SessionRuntime(id: session.id)]), ws.contexts[0], session)
    }

    @Test func aStaleSnapshotDoesNotUndoANewSessionOrItsFocus() {
        let (stale, context, one) = base()
        var edits = PendingEdits()
        let two = SessionSpec(contextID: context.id, name: "two")
        var changed = context
        changed.layout = .split(axis: .horizontal, ratio: 0.5, first: .leaf(one.id), second: .leaf(two.id))
        changed.focusedSessionID = two.id
        edits.note(session: two, isNew: true, now: t0)
        edits.note(context: changed, now: t0)

        // The service's snapshot from just before it heard about the change.
        let shown = edits.apply(to: stale, now: t0.addingTimeInterval(0.05))
        #expect(shown.workspace.sessions.map(\.name) == ["one", "two"])
        #expect(shown.workspace.contexts[0].focusedSessionID == two.id)
        #expect(shown.workspace.contexts[0].layout?.sessionIDs == [one.id, two.id])
        #expect(shown.runtimes[two.id] != nil)
        #expect(!edits.isEmpty)

        // The service confirms: nothing is pending any more and its word is final again.
        var confirmed = stale
        confirmed.workspace.sessions.append(two)
        confirmed.workspace.contexts[0] = changed
        #expect(edits.apply(to: confirmed, now: t0.addingTimeInterval(0.1)) == confirmed)
        #expect(edits.isEmpty)
    }

    @Test func aDeletedSessionStaysGoneUntilTheServiceAgrees() {
        let (stale, context, one) = base()
        var edits = PendingEdits()
        var emptied = context
        emptied.layout = nil
        emptied.focusedSessionID = nil
        edits.note(deletedSession: one.id, now: t0)
        edits.note(context: emptied, now: t0)
        var withAction = stale
        withAction.actions = [ActionItem(sessionID: one.id, kind: .finished, title: "x")]
        let shown = edits.apply(to: withAction, now: t0.addingTimeInterval(0.05))
        #expect(shown.workspace.sessions.isEmpty)
        #expect(shown.runtimes.isEmpty)
        #expect(shown.actions.isEmpty)
        var confirmed = stale
        confirmed.workspace.sessions = []
        confirmed.runtimes = [:]
        confirmed.workspace.contexts[0] = emptied
        _ = edits.apply(to: confirmed, now: t0.addingTimeInterval(0.1))
        #expect(edits.isEmpty)
        // Re-creating a session with the same id cancels the pending deletion.
        edits.note(deletedSession: one.id, now: t0)
        edits.note(session: one, now: t0)
        #expect(edits.apply(to: stale, now: t0).workspace.sessions.count == 1)
    }

    /// A snapshot from before the first of two quick todos took it off the list, and the second then deleted it for good.
    @Test func aStaleSnapshotDoesNotLoseANewTodo() {
        let (stale, _, _) = base()
        var edits = PendingEdits()
        let one = TodoItem(title: "one", createdAt: t0), two = TodoItem(title: "two", createdAt: t0)
        edits.note(todos: [one], now: t0)
        let shown = edits.apply(to: stale, now: t0.addingTimeInterval(0.05))
        #expect(shown.workspace.todos.map(\.title) == ["one"])
        edits.note(todos: shown.workspace.todos + [two], now: t0.addingTimeInterval(0.06))
        var confirmed = stale
        confirmed.workspace.todos = [one, two]
        confirmed.workspace.todos[0].createdAt = t0.addingTimeInterval(0.0004) // rounded on the way
        #expect(edits.apply(to: confirmed, now: t0.addingTimeInterval(0.1)) == confirmed)
        #expect(edits.isEmpty)
        // Never confirmed: the service's word is final in the end, but not while it may only be slow.
        edits.note(todos: [], now: t0)
        #expect(edits.apply(to: confirmed, now: t0.addingTimeInterval(5)).workspace.todos.isEmpty)
        #expect(edits.apply(to: confirmed, now: t0.addingTimeInterval(16)).workspace.todos.count == 2)
        #expect(edits.isEmpty)
    }

    @Test func contextSwitchAndNewContextSurviveAStaleSnapshot() {
        let (stale, _, _) = base()
        var edits = PendingEdits()
        let other = WorkContext(name: "Hotfix")
        let inOther = SessionSpec(contextID: other.id, name: "fix")
        edits.note(context: other, isNew: true, now: t0)
        edits.note(session: inOther, isNew: true, now: t0)
        edits.note(activeContext: other.id, now: t0)
        let shown = edits.apply(to: stale, now: t0.addingTimeInterval(0.02))
        #expect(shown.workspace.contexts.map(\.name) == ["Main", "Hotfix"])
        #expect(shown.workspace.activeContextID == other.id)
        #expect(shown.workspace.sessions(in: other.id).map(\.name) == ["fix"])
        // A switch to a context the service does not have (it was deleted elsewhere) is not forced.
        var gone = PendingEdits()
        gone.note(activeContext: "missing", now: t0)
        #expect(gone.apply(to: stale, now: t0).workspace.activeContextID == stale.workspace.activeContextID)
        // A session whose context exists nowhere is not invented.
        var orphan = PendingEdits()
        orphan.note(session: SessionSpec(contextID: "nowhere", name: "lost"), now: t0)
        #expect(orphan.apply(to: stale, now: t0).workspace.sessions.count == 1)
    }

    @Test func unconfirmedChangesExpireSoTheServiceWinsEventually() {
        let (stale, context, one) = base()
        var edits = PendingEdits(window: 1)
        var renamed = one
        renamed.name = "renamed"
        var changed = context
        changed.name = "Other name"
        edits.note(session: renamed, now: t0)
        edits.note(context: changed, now: t0)
        edits.note(deletedSession: "ghost", now: t0)
        edits.note(activeContext: context.id, now: t0)
        #expect(edits.apply(to: stale, now: t0.addingTimeInterval(0.5)).workspace.sessions[0].name == "renamed")
        #expect(edits.apply(to: stale, now: t0.addingTimeInterval(0.5)).workspace.contexts[0].name == "Other name")
        let late = edits.apply(to: stale, now: t0.addingTimeInterval(2))
        #expect(late == stale)
        #expect(edits.isEmpty)
    }

    @Test func aNewSessionIsConfirmedByBeingListedAndDoesNotComeBackAsAGhost() {
        let (stale, context, _) = base()
        var edits = PendingEdits()
        // Dates lose sub-millisecond precision on their way through the service.
        let two = SessionSpec(contextID: context.id, name: "two", createdAt: Date(timeIntervalSince1970: 1000.000_123))
        edits.note(session: two, isNew: true, now: t0)
        var listed = stale
        var rounded = two
        rounded.createdAt = Date(timeIntervalSince1970: 1000)
        listed.workspace.sessions.append(rounded)
        #expect(edits.apply(to: listed, now: t0.addingTimeInterval(0.1)).workspace.sessions.count == 2)
        #expect(edits.isEmpty)
        // The user types `exit` right away and the service drops the session: it must stay gone.
        #expect(edits.apply(to: stale, now: t0.addingTimeInterval(0.2)).workspace.sessions.count == 1)
        // A rename is likewise confirmed despite the rounded date.
        var renamed = rounded
        renamed.name = "renamed"
        var precise = renamed
        precise.createdAt = two.createdAt
        edits.note(session: precise, now: t0)
        var confirmed = listed
        confirmed.workspace.sessions[1] = renamed
        _ = edits.apply(to: confirmed, now: t0.addingTimeInterval(0.3))
        #expect(edits.isEmpty)
    }

    @Test func aDeletedContextIsNotBroughtBackByAnOlderEdit() {
        let (base, context, one) = base()
        let other = WorkContext(name: "Hotfix")
        let fix = SessionSpec(contextID: other.id, name: "fix")
        var both = base
        both.workspace.contexts.append(other)
        both.workspace.sessions.append(fix)
        both.workspace.activeContextID = other.id

        // The window changed the context's layout a moment ago, then the user deleted the context.
        var edits = PendingEdits()
        var edited = other
        edited.layout = .leaf(fix.id)
        edits.note(context: edited, now: t0)
        edits.note(activeContext: other.id, now: t0)
        edits.note(deletedContext: other.id, sessions: [fix.id], now: t0.addingTimeInterval(0.1))
        edits.note(context: edited, now: t0.addingTimeInterval(0.15)) // a late edit is ignored too

        // A snapshot from before the service handled the deletion: the context is hidden already.
        let hidden = edits.apply(to: both, now: t0.addingTimeInterval(0.2))
        #expect(hidden.workspace.contexts.map(\.id) == [context.id])
        #expect(hidden.workspace.sessions.map(\.id) == [one.id])
        #expect(hidden.workspace.activeContextID == context.id)
        // The service confirms; nothing is left pending and the context stays gone.
        let confirmed = edits.apply(to: base, now: t0.addingTimeInterval(0.3))
        #expect(confirmed.workspace.contexts.count == 1)
        #expect(edits.isEmpty)

        // An edit to a context that another window deleted is dropped rather than re-creating it.
        var stale = PendingEdits()
        stale.note(context: edited, now: t0)
        #expect(stale.apply(to: base, now: t0.addingTimeInterval(0.1)).workspace.contexts.count == 1)
        #expect(stale.isEmpty)
        // The last context is never hidden, whatever is pending.
        var last = PendingEdits()
        last.note(deletedContext: context.id, sessions: [], now: t0)
        #expect(last.apply(to: base, now: t0).workspace.contexts.count == 1)
    }

    @Test func theServicesAgentConversationIdIsKept() {
        let (stale, _, one) = base()
        var fromService = stale
        fromService.workspace.sessions[0].agentSessionID = "abc"
        var edits = PendingEdits()
        var renamed = one
        renamed.name = "renamed"
        edits.note(session: renamed, now: t0)
        let shown = edits.apply(to: fromService, now: t0)
        #expect(shown.workspace.sessions[0].name == "renamed")
        #expect(shown.workspace.sessions[0].agentSessionID == "abc")
        // A layout that mentions a session the service has dropped is trimmed, focus included.
        var layoutEdit = PendingEdits()
        var context = stale.workspace.contexts[0]
        context.layout = .split(axis: .vertical, ratio: 0.5, first: .leaf(one.id), second: .leaf("gone"))
        context.focusedSessionID = "gone"
        layoutEdit.note(context: context, now: t0)
        let trimmed = layoutEdit.apply(to: stale, now: t0)
        #expect(trimmed.workspace.contexts[0].layout == .leaf(one.id))
        #expect(trimmed.workspace.contexts[0].focusedSessionID == one.id)
    }
}
