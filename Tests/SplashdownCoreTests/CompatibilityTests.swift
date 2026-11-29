@testable import SplashdownCore
import Foundation
import Testing

/// Files written by older or newer versions: workspace.json, prompt-library.json and the
/// hand-over between background services must still be read.
@Suite struct CompatibilityTests {
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONStore.decoder().decode(type, from: Data(json.utf8))
    }

    func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONStore.decoder().decode(T.self, from: JSONStore.encoder().encode(value))
    }

    let when = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func sessionSpecWithOnlyItsIDs() throws {
        let spec = try decode(SessionSpec.self, #"{"id":"s1","realmID":"r1"}"#)
        let expected = SessionSpec(id: "s1", contextID: "r1", createdAt: spec.createdAt)
        #expect(spec == expected)
        #expect(spec.kind == .shell && spec.autoStart && !spec.autoRestart && spec.name.isEmpty)
        // Ids are not optional.
        #expect(throws: (any Error).self) { try decode(SessionSpec.self, #"{"id":"s1"}"#) }
    }

    @Test func sessionSpecFromANewerVersion() throws {
        let spec = try decode(SessionSpec.self, #"{"id":"s1","realmID":"r1","kind":"hologram","agent":"newbot","name":"x","futureField":[1,2]}"#)
        #expect(spec.kind == .shell)
        // An agent this version has no definition for is kept by its id: it may be one of the user's own.
        #expect(spec.agent == AgentKind("newbot"))
        #expect(spec.name == "x")
    }

    @Test func runtimeKeepsWhenItsStateLastChanged() throws {
        var runtime = SessionRuntime(id: "s1")
        #expect(runtime.stateChangedAt == nil)
        runtime.stateChangedAt = when
        #expect(try roundTrip(runtime).stateChangedAt == when)
        // From a service that does not send it yet, or sends something unreadable.
        #expect(try decode(SessionRuntime.self, #"{"id":"s1","stateChangedAt":"soon"}"#).stateChangedAt == nil)
    }

    @Test func runtimeWithOnlyItsID() throws {
        let runtime = try decode(SessionRuntime.self, #"{"id":"s1"}"#)
        var expected = SessionRuntime(id: "s1")
        expected.lastActivity = runtime.lastActivity
        #expect(runtime == expected)
        let odd = try decode(SessionRuntime.self, #"{"id":"s1","runState":"hibernating","agentState":"dreaming","detectedAgent":"newbot","agentMode":"yolo","usage":{"input":5}}"#)
        #expect(odd.runState == .exited)
        #expect(odd.agentState == AgentState.none)
        #expect(odd.detectedAgent == AgentKind("newbot") && odd.agentMode == nil)
        #expect(odd.usage?.input == 5 && odd.usage?.output == 0)
    }

    @Test func agentTrackerWithNothingInIt() throws {
        #expect(try decode(AgentTracker.self, "{}") == AgentTracker())
        let odd = try decode(AgentTracker.self, #"{"agent":"newbot","declaredAgent":"claude","state":"dreaming","mode":"yolo","message":"hi","pending":{"kind":"bribe"}}"#)
        #expect(odd.agent == AgentKind("newbot"))
        #expect(odd.declaredAgent == .claude)
        #expect(odd.state == AgentState.none)
        #expect(odd.mode == nil)
        #expect(odd.message == "hi")
        #expect(odd.pending?.kind == .notification && odd.pending?.title == "")
    }

    @Test func handoffWithMissingKeys() throws {
        let empty = try decode(Handoff.self, "{}")
        #expect(empty.sessions.isEmpty && empty.runtimes.isEmpty && empty.actions.isEmpty && empty.listenFD == nil)
        let json = #"""
        {"listenFD":3,"sessions":[{"id":"a","fd":7,"pid":100},{"id":"broken"},{"id":"b","fd":8,"pid":101,"cols":120,"rows":40,
         "tracker":{"agent":"newbot","state":"working"},"somethingNew":true}],
         "runtimes":{"a":{"id":"a","runState":"running"},"bad":{"runState":"running"}},
         "actions":[{"id":"x","sessionID":"a","kind":"telepathy","title":"T"},{"title":"no ids"}]}
        """#
        let handoff = try decode(Handoff.self, json)
        #expect(handoff.listenFD == 3)
        // The session that cannot be taken over is the only one dropped.
        #expect(handoff.sessions.map(\.id) == ["a", "b"])
        #expect(handoff.sessions[0].cols == 80 && handoff.sessions[0].rows == 24 && !handoff.sessions[0].sawOSC7)
        #expect(handoff.sessions[1].cols == 120 && handoff.sessions[1].tracker?.agent == AgentKind("newbot") && handoff.sessions[1].tracker?.state == .working)
        #expect(Array(handoff.runtimes.keys) == ["a"] && handoff.runtimes["a"]?.runState == .running)
        #expect(handoff.actions.map(\.id) == ["x"] && handoff.actions[0].kind == .notification)
    }

    @Test func handoffRoundTrips() throws {
        var tracker = AgentTracker(declaredAgent: .claude)
        tracker.programStatus(state: "blocked", kind: "question", app: "claude", title: nil, message: "Which one?")
        var runtime = SessionRuntime(id: "a")
        runtime.lastActivity = when
        runtime.agentMode = .plan
        runtime.usage = { var u = TokenUsage(); u.input = 3; u.updatedAt = when; return u }()
        let handoff = Handoff(listenFD: 4, sessions: [Handoff.Session(id: "a", fd: 9, pid: 10, cols: 100, rows: 30, startedAt: when,
                                                                        sawOSC7: true, tracker: tracker, pendingWrite: Data("ls\r".utf8))],
                              runtimes: ["a": runtime],
                              actions: [ActionItem(sessionID: "a", kind: .question, title: "Q", options: [ActionOption(label: "Yes", keys: "y")], createdAt: when)],
                              lastSize: [100, 30], deletedIDs: ["z"])
        let data = try JSONStore.encoder().encode(handoff)
        let back = try JSONStore.decoder().decode(Handoff.self, from: data)
        #expect(try JSONStore.encoder().encode(back) == data)
        #expect(back.sessions[0].tracker == tracker)
        #expect(back.runtimes["a"] == runtime)
    }

    /// The decoder is written by hand, so a field added to the struct must be added to it too.
    @Test func tokenUsageRoundTripsEveryField() throws {
        var u = TokenUsage()
        u.input = 1; u.output = 2; u.cacheWrite = 3; u.cacheRead = 4; u.messages = 5; u.model = "m"
        u.contextTokens = 6; u.contextWindow = 7; u.contextPercent = 8; u.costUSD = 9; u.apiSeconds = 10
        u.weekPercent = 11; u.updatedAt = when
        #expect(try roundTrip(u) == u)
    }

    @Test func workspaceFromANewerVersion() throws {
        let json = #"""
        {"activeRealmID":"r1","realms":[{"id":"r1","name":"Main","layout":{"hexagon":{}}},{"name":"no id"}],
         "sessions":[{"id":"s1","realmID":"r1","kind":"hologram"},{"id":"s2","realmID":"r1","kind":"agent","agent":"newbot"}],
         "aliases":[{"id":"a1","name":"ll"}],"env":[{"id":"e1"}],"secrets":[{"id":"k1","name":"TOKEN"}],
         "todos":[{"id":"t1","title":"Do","priority":7},{"title":"no id"}]}
        """#
        let ws = try decode(Workspace.self, json)
        #expect(ws.contexts.map(\.id) == ["r1"])
        #expect(ws.contexts[0].layout == nil && ws.contexts[0].colorTag == "aurora" && ws.contexts[0].notes.isEmpty)
        #expect(ws.sessions.map(\.kind) == [.shell, .agent])
        #expect(ws.sessions[1].agent != nil)
        #expect(ws.aliases[0].enabled && ws.aliases[0].value.isEmpty)
        #expect(ws.env[0].enabled && !ws.env[0].secret)
        #expect(ws.secrets[0].enabled && !ws.secrets[0].hasValue)
        #expect(ws.todos.map(\.id) == ["t1"] && ws.todos[0].priority == .normal && !ws.todos[0].done)
    }

    @Test func workspaceThroughTheStoreKeepsWhatItCanRead() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"realms":[{"id":"r1","name":"Kept"}],"sessions":[{"id":"s1","realmID":"r1","kind":"hologram","name":"one"}]}"#
            .write(to: paths.workspaceFile, atomically: true, encoding: .utf8)
        let ws = JSONStore.loadWorkspace(paths: paths)
        #expect(ws.contexts.map(\.name) == ["Kept"])
        #expect(ws.sessions.map(\.name) == ["one"])
        // Not mistaken for a broken file.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("corrupt") }.isEmpty)
    }

    @Test func contextsAreSavedAndSentUnderTheirOldRealmNames() throws {
        let ws = Workspace(contexts: [WorkContext(id: "r1", name: "Main")],
                           sessions: [SessionSpec(id: "s1", contextID: "r1", createdAt: when)],
                           aliases: [AliasEntry(id: "a", name: "ll", contextID: "r1")], env: [EnvEntry(id: "e", contextID: "r1")],
                           secrets: [SecretEntry(id: "k", contextID: "r1")], todos: [TodoItem(id: "t", title: "T", contextID: "r1", createdAt: when)],
                           activeContextID: "r1")
        let saved = String(decoding: try JSONStore.encoder().encode(ws), as: UTF8.self)
        #expect(saved.contains(#""realms":"#) && saved.contains(#""activeRealmID":"r1""#))
        #expect(saved.components(separatedBy: #""realmID":"r1""#).count - 1 == 5) // session, alias, env, secret, todo
        #expect(!saved.contains("context"))
        #expect(try roundTrip(ws) == ws)

        // The service and the app may be from either side of the rename during an update.
        let messages: [ClientMessage] = [.putContext(WorkContext(id: "r1", name: "Main")), .deleteContext("r1"),
                                         .setActiveContext("r1"), .reorder(sessions: ["s1"], contexts: ["r1"])]
        for message in messages {
            let wire = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
            #expect(!wire.contains("context") && !wire.contains("Context"), "\(wire)")
            #expect(try JSONDecoder().decode(ClientMessage.self, from: Data(wire.utf8)) == message)
        }
        let old = try JSONDecoder().decode(ClientMessage.self, from: Data(#"{"reorder":{"sessions":["s1"],"realms":["r1"]}}"#.utf8))
        #expect(old == .reorder(sessions: ["s1"], contexts: ["r1"]))
        #expect(PromptContext.builtIn.contains("context") && PromptContext.builtIn.contains("realm"))
    }

    @Test func workspaceRoundTrips() throws {
        let context = WorkContext(id: "r1", name: "Main", colorTag: "ember", rootDirectory: "/src",
                          layout: .split(axis: .vertical, ratio: 0.3, first: .leaf("s1"), second: .leaf("s2")), focusedSessionID: "s2", notes: "n")
        let ws = Workspace(contexts: [context],
                           sessions: [SessionSpec(id: "s1", contextID: "r1", kind: .agent, name: "A", command: "claude", cwd: "/src", agent: .codex,
                                                  agentSessionID: "c", autoStart: false, autoRestart: true, port: 80, colorTag: "x", createdAt: when),
                                      SessionSpec(id: "s2", contextID: "r1", createdAt: when)],
                           aliases: [AliasEntry(id: "a", name: "ll", value: "ls -l", enabled: false, contextID: "r1", note: "n")],
                           env: [EnvEntry(id: "e", name: "A", value: "1", secret: true)],
                           secrets: [SecretEntry(id: "k", name: "T", hasValue: true)],
                           todos: [TodoItem(id: "t", title: "T", notes: "n", done: true, contextID: "r1", sessionID: "s1", priority: .high,
                                            createdAt: when, completedAt: when)],
                           activeContextID: "r1")
        #expect(try roundTrip(ws) == ws)
        let snapshot = Snapshot(workspace: ws, runtimes: ["s1": { var r = SessionRuntime(id: "s1"); r.lastActivity = when; return r }()],
                                actions: [ActionItem(id: "x", sessionID: "s1", kind: .failed, title: "F", createdAt: when)], revision: 5,
                                plan: PlanUsage(fiveHour: UsageWindow(usedPercent: 40, resetsAt: when), updatedAt: when), secretsProblem: "p")
        #expect(try roundTrip(snapshot) == snapshot)
    }

    @Test func promptLibraryFromANewerVersion() throws {
        let json = #"""
        {"folders":[{"id":"f1","name":"Work"},{"name":"no id"}],
         "prompts":[{"id":"p1","body":"Hi","createdAt":1700000000000},{"id":"p2"},{"title":"no id"}],"tags":["new"]}
        """#
        let library = try decode(PromptLibrary.self, json)
        #expect(library.folders.map(\.id) == ["f1"])
        #expect(library.prompts.map(\.id) == ["p1", "p2"])
        #expect(library.prompts[0].updatedAt == when && library.prompts[0].useCount == 0)
        let full = PromptLibrary(folders: [PromptFolder(id: "f", name: "F", parentID: "g", createdAt: when)],
                                 prompts: [SavedPrompt(id: "p", title: "T", body: "B", folderID: "f", createdAt: when,
                                                       updatedAt: when, usedAt: when, useCount: 3, usedIn: "api", usedSubmitted: false,
                                                       usedText: "1-ab", deletedAt: when)])
        #expect(try roundTrip(full) == full)
    }

    @Test func promptRecordWithoutAgentOrDate() throws {
        let record = try decode(PromptRecord.self, #"{"text":"fix it"}"#)
        #expect(record.text == "fix it" && record.agent == "claude")
        let full = PromptRecord(text: "t", sessionID: "s", agentSessionID: "a", project: "p", agent: "codex", date: when)
        #expect(try roundTrip(full) == full)
    }
}
