import Foundation

/// Changes the window has made but the background service has not yet confirmed.
///
/// The window applies a change at once and tells the service. A snapshot the
/// service sent just before it heard about the change would undo it for a
/// moment; laying the pending changes over each incoming snapshot prevents that.
public struct PendingEdits: Sendable {
    /// How long an unconfirmed change keeps overriding the service.
    public var window: TimeInterval
    /// Longer for todos: when a change to the list is lost, the next one saves the list without it.
    static let todoWindow: TimeInterval = 15

    var contexts: [ID: (value: WorkContext, at: Date, isNew: Bool)] = [:]
    var deletedContexts: [ID: Date] = [:]
    var sessions: [ID: (value: SessionSpec, at: Date, isNew: Bool)] = [:]
    var deleted: [ID: Date] = [:]
    var activeContext: (id: ID, at: Date)?
    /// The whole list, which is also how it is sent.
    var todos: (value: [TodoItem], at: Date)?

    public init(window: TimeInterval = 1.0) { self.window = window }

    public var isEmpty: Bool { contexts.isEmpty && sessions.isEmpty && deleted.isEmpty && deletedContexts.isEmpty && activeContext == nil && todos == nil }

    /// `isNew` marks a context the window just created; an edit to a context the service no longer has is dropped.
    public mutating func note(context: WorkContext, isNew: Bool = false, now: Date = Date()) {
        guard deletedContexts[context.id] == nil else { return }
        contexts[context.id] = (context, now, isNew || contexts[context.id]?.isNew == true)
    }

    /// The window deleted a context: it and its sessions stay gone, and nothing pending may bring it back.
    public mutating func note(deletedContext id: ID, sessions sessionIDs: [ID], now: Date = Date()) {
        deletedContexts[id] = now
        contexts[id] = nil
        if activeContext?.id == id { activeContext = nil }
        for session in sessionIDs { note(deletedSession: session, now: now) }
        for (key, entry) in sessions where entry.value.contextID == id { sessions[key] = nil }
    }

    /// `isNew` marks a session the window just created: the service confirms it simply by listing it.
    public mutating func note(session: SessionSpec, isNew: Bool = false, now: Date = Date()) {
        sessions[session.id] = (session, now, isNew)
        deleted[session.id] = nil
    }

    public mutating func note(deletedSession id: ID, now: Date = Date()) {
        deleted[id] = now
        sessions[id] = nil
    }

    /// Without this, a snapshot sent before the service heard of a new todo took it off the list again, and
    /// the next change to the list, made from what was shown, then deleted it for good.
    public mutating func note(todos: [TodoItem], now: Date = Date()) { self.todos = (todos, now) }

    public mutating func note(activeContext id: ID, now: Date = Date()) { activeContext = (id, now) }

    /// Lays pending changes over a snapshot and forgets the ones that are confirmed or too old.
    public mutating func apply(to snapshot: Snapshot, now: Date = Date()) -> Snapshot {
        var result = snapshot
        for (id, entry) in sessions {
            if now.timeIntervalSince(entry.at) > window {
                sessions[id] = nil
            } else if let index = result.workspace.sessions.firstIndex(where: { $0.id == id }) {
                // The service knows the session. Keep an edit until it shows the same thing;
                // fields only the service sets (and the rounded creation time) are taken from it.
                let known = result.workspace.sessions[index]
                var ours = entry.value
                ours.agentSessionID = known.agentSessionID
                ours.createdAt = known.createdAt
                if entry.isNew || known == ours { sessions[id] = nil } else { result.workspace.sessions[index] = ours }
            } else if result.workspace.context(entry.value.contextID) != nil || contexts[entry.value.contextID] != nil {
                result.workspace.sessions.append(entry.value)
                if result.runtimes[id] == nil { result.runtimes[id] = SessionRuntime(id: id) }
            }
        }
        for (id, at) in deleted {
            if now.timeIntervalSince(at) > window || result.workspace.session(id) == nil {
                deleted[id] = nil
            } else {
                result.workspace.sessions.removeAll { $0.id == id }
                result.runtimes[id] = nil
                result.actions.removeAll { $0.sessionID == id }
            }
        }
        for (id, at) in deletedContexts {
            if now.timeIntervalSince(at) > window || result.workspace.context(id) == nil {
                deletedContexts[id] = nil
            } else if result.workspace.contexts.count > 1 {
                result.workspace.contexts.removeAll { $0.id == id }
                result.workspace.sessions.removeAll { $0.contextID == id }
                if result.workspace.activeContextID == id { result.workspace.activeContextID = result.workspace.contexts.first?.id }
            }
        }
        for (id, entry) in contexts {
            if now.timeIntervalSince(entry.at) > window {
                contexts[id] = nil
                continue
            }
            var ours = entry.value
            ours.layout = ours.layout?.pruned(keeping: Set(result.workspace.sessions(in: id).map(\.id)))
            if let focused = ours.focusedSessionID, ours.layout?.contains(focused) != true { ours.focusedSessionID = ours.layout?.sessionIDs.first }
            if let index = result.workspace.contexts.firstIndex(where: { $0.id == id }) {
                // Listed by the service: a new context is thereby confirmed, an edit once it reads the same.
                if result.workspace.contexts[index] == entry.value {
                    contexts[id] = nil
                } else {
                    contexts[id]?.isNew = false
                    result.workspace.contexts[index] = ours
                }
            } else if entry.isNew {
                result.workspace.contexts.append(ours)
            } else {
                contexts[id] = nil // the service deleted it; our edit dies with it
            }
        }
        if let pending = todos {
            if now.timeIntervalSince(pending.at) > PendingEdits.todoWindow || PendingEdits.same(result.workspace.todos, pending.value) {
                todos = nil
            } else {
                result.workspace.todos = pending.value
            }
        }
        if let pending = activeContext {
            if now.timeIntervalSince(pending.at) > window || result.workspace.activeContextID == pending.id {
                activeContext = nil
            } else if result.workspace.context(pending.id) != nil {
                result.workspace.activeContextID = pending.id
            }
        }
        return result
    }

    /// Dates come back from the service rounded, so they do not tell one list from another.
    private static func same(_ a: [TodoItem], _ b: [TodoItem]) -> Bool {
        func bare(_ items: [TodoItem]) -> [TodoItem] {
            items.map { item in
                var item = item
                item.createdAt = .distantPast
                if item.completedAt != nil { item.completedAt = .distantPast }
                return item
            }
        }
        return bare(a) == bare(b)
    }
}
