import AppKit
import SplashdownCore
import SplashdownDaemonKit
import SwiftUI

/// Where "Improve my workflow" stands for the context in view.
public enum ImproveStage: String, Sendable {
    /// Measuring is switched off in Settings.
    case off
    /// Counting, with nothing to suggest yet.
    case collecting
    /// There are suggestions, or enough has been seen to say there are none.
    case ready

    var tip: String {
        switch self {
        case .off: return "measuring is switched off"
        case .collecting: return "not enough to go on yet"
        case .ready: return "suggestions from how you work"
        }
    }
}

/// An applied suggestion and what became of it.
public struct ImproveResult: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable { case better, same, tooEarly, done }
    public var id: String
    public var title: String
    public var text: String
    public var state: State
    public var canUndo: Bool
}

/// What the panel shows.
public struct ImproveState: Equatable, Sendable {
    public var contextID: ID?
    /// Fixes and habits, the most worthwhile first.
    public var suggestions: [Suggestion] = []
    public var ideas: [Suggestion] = []
    public var results: [ImproveResult] = []
    /// Why the counts could not be read, when they could not.
    public var problem: String?
    /// Suggestions whose change is shown in full.
    public var shown: Set<String> = []
    public var showAll = false
    public var showIdeas = false
    /// What would be sent to Claude, shown until the user says yes or no.
    public var consent: String?
    public var asking = false
    public var claudeNote: String?
}

extension AppModel {
    var improveFile: URL { paths.home.appendingPathComponent("improve.json") }

    /// How far the counting has come in the context in view.
    var improveProgress: WorkflowProgress.Context { (workflowProgress ?? WorkflowProgress()).context(workspace.activeContextID) }

    var improveStage: ImproveStage {
        if !settings.workflowMeasure { return .off }
        let here = improve.contextID == workspace.activeContextID
        if here, !improve.suggestions.isEmpty || !improve.results.isEmpty { return .ready }
        return improveProgress.isEnough ? .ready : .collecting
    }

    /// Reads what the service last wrote, when it has changed.
    func readWorkflowProgress() {
        let file = paths.workflowProgressFile
        let stamp = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard stamp != workflowProgressStamp else { return }
        workflowProgressStamp = stamp
        let read = stamp == nil ? nil : WorkflowProgress.load(file)
        if read != workflowProgress { workflowProgress = read }
    }

    /// Looks every few seconds while the app is in front: the button in the toolbar follows by itself.
    func startWorkflowWatch() {
        ledger = JSONStore.load(SuggestionLedger.self, from: improveFile) ?? SuggestionLedger()
        workflowTimer?.invalidate()
        let test = ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1"
        let interval = test ? 0.3 : 5.0
        var rounds = 0
        workflowTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.appIsActive || self.panel == .improve else { return }
                self.readWorkflowProgress()
                rounds += 1
                // While the panel is open the suggestions follow what happens; otherwise they are made when it opens.
                if self.panel == .improve, rounds % (test ? 2 : 12) == 0 || self.improve.contextID != self.workspace.activeContextID { self.refreshImprove() }
            }
        }
        workflowTimer?.tolerance = interval / 2
        readWorkflowProgress()
    }

    func saveLedger() { try? JSONStore.save(ledger, to: improveFile) }

    // MARK: Facts

    /// Asks the service for what it has counted, then makes the suggestions for the context in view.
    func refreshImprove() {
        guard settings.workflowMeasure, let client else {
            improveDays = []
            rebuildImprove(problem: nil)
            return
        }
        // What is set up and typed is known at once; the counts follow when the service has opened them.
        rebuildImprove(problem: improve.problem)
        client.workflowDays { [weak self] days, problem in
            DispatchQueue.main.async {
                guard let self else { return }
                self.improveDays = days
                self.rebuildImprove(problem: problem)
            }
        }
    }

    /// Everything known about the context in view.
    func improveFacts() -> WorkflowFacts? {
        guard let context = activeContext else { return nil }
        var facts = WorkflowFacts(contextID: context.id, contextName: context.name, startPrompt: context.startPrompt ?? "")
        facts.days = improveDays.filter { $0.contextID == context.id }
        let sessions = workspace.sessions.filter { $0.contextID == context.id }
        facts.sessions = sessions.map { spec in
            let rt = runtime(spec.id)
            return WorkflowFacts.Session(id: spec.id, name: spec.name, isAgent: spec.kind == .agent || rt?.detectedAgent != nil,
                                         agent: (rt?.detectedAgent ?? spec.agent)?.rawValue, folder: (rt?.cwd ?? spec.cwd).map(WorkflowFiles.projectRoot),
                                         contextPercent: rt?.usage?.contextPercent, working: rt?.agentState == .working, startOver: spec.startOver == true)
        }
        var ids = Set(sessions.map(\.id))
        ids.formUnion(facts.days.map(\.sessionID))
        let attributes = try? FileManager.default.attributesOfItem(atPath: paths.promptsFile.path)
        let stamp: [AnyHashable] = [attributes?[.modificationDate] as? Date ?? Date.distantPast, (attributes?[.size] as? NSNumber)?.intValue ?? 0]
        if improvePrompts.stamp != stamp { improvePrompts = (stamp, PromptHistory.loadOwn(paths.promptsFile)) }
        facts.prompts = improvePrompts.prompts.filter { $0.sessionID.map(ids.contains) ?? false }
        let home = claudeHome
        facts.userMemoryPath = home.appendingPathComponent("CLAUDE.md").path
        facts.userMemoryExists = FileManager.default.fileExists(atPath: facts.userMemoryPath)
        let roots = Array(Set(facts.sessions.filter(\.isAgent).compactMap(\.folder))).sorted()
        for root in roots { facts.projectMemory[root] = WorkflowFiles.hasMemory(project: root) }
        // A day's folders are as the agent reported them; a project's root is what a CLAUDE.md belongs to.
        facts.days = facts.days.map { day in
            var day = day
            day.folder = day.folder.map(WorkflowFiles.projectRoot)
            day.workFolder = day.workFolder.map(WorkflowFiles.projectRoot)
            return day
        }
        let standard = home.standardizedFileURL.path == SkillCatalog.claudeHome().standardizedFileURL.path
        let userConfig = standard ? home.deletingLastPathComponent().appendingPathComponent(".claude.json") : home.appendingPathComponent(".claude.json")
        facts.mcpServers = WorkflowFiles.mcpServers(roots: roots, userConfig: userConfig)
        facts.allowRules = WorkflowFiles.allowRules(claudeHome: home, roots: roots)
        facts.userSettingsFile = home.appendingPathComponent("settings.json").path
        facts.skillsFolder = home.appendingPathComponent("skills").path
        facts.skillNames = Set(SkillCatalog.scan(claudeHome: home, project: roots.first).flatMap(\.callNames))
        let saved = library.prompts.filter { $0.deletedAt == nil }
        facts.savedPrompts = Set(saved.map { WorkflowAdvisor.print($0.body) })
        facts.promptFooter = library.footer.trimmingCharacters(in: .whitespacesAndNewlines)
        facts.promptManagerUses = saved.reduce(0) { $0 + $1.useCount }
        facts.notifyOnAgent = settings.notifyOnAgent
        facts.inboxShown = settings.shows(.actions)
        return facts
    }

    /// Makes the suggestions and results from the facts and the ledger.
    func rebuildImprove(problem: String?) {
        var state = ImproveState()
        state.shown = improve.shown
        state.showAll = improve.showAll
        state.showIdeas = improve.showIdeas
        state.consent = improve.consent
        state.asking = improve.asking
        state.claudeNote = improve.claudeNote
        state.problem = problem
        guard settings.workflowMeasure, let facts = improveFacts() else {
            if improve != state { improve = state }
            return
        }
        state.contextID = facts.contextID
        if improve.contextID != facts.contextID {
            state.shown = []
            state.consent = nil
            state.claudeNote = nil
        }
        let all = WorkflowAdvisor.suggestions(facts) + (ledger.fromClaude[facts.contextID] ?? [])
        let open = ledger.open(all, now: facts.now)
        state.suggestions = open.filter { $0.kind != .idea }
        state.ideas = open.filter { $0.kind == .idea }
        state.results = ledger.applied.filter { $0.contextID == facts.contextID && !$0.undone }.suffix(6).reversed().map { applied in
            var text = "Applied \(PromptUse.when(applied.at, now: facts.now))", result = ImproveResult.State.done
            if let baseline = applied.suggestion.metric {
                switch WorkflowAdvisor.outcome(baseline, facts: facts, since: applied.at) {
                case .tooEarly(let have, let need):
                    result = .tooEarly
                    text = "Too little has happened since to tell (\(have) of \(need))"
                case .better(let now):
                    result = .better
                    text = "Now \(WorkflowAdvisor.describe(now)); it was \(WorkflowAdvisor.describe(baseline))"
                case .same(let now):
                    result = .same
                    text = "No better: \(WorkflowAdvisor.describe(now)); it was \(WorkflowAdvisor.describe(baseline))"
                }
            }
            return ImproveResult(id: applied.suggestion.id, title: applied.suggestion.title, text: text, state: result, canUndo: applied.undo != nil)
        }
        if improve != state { improve = state }
    }

    // MARK: Acting on a suggestion

    func putOff(_ suggestion: Suggestion) {
        ledger.putOff(suggestion)
        saveLedger()
        rebuildImprove(problem: improve.problem)
    }

    func turnDown(_ suggestion: Suggestion) {
        ledger.turnDown(suggestion)
        saveLedger()
        rebuildImprove(problem: improve.problem)
    }

    func toggleShown(_ suggestion: Suggestion) {
        if improve.shown.contains(suggestion.id) { improve.shown.remove(suggestion.id) } else { improve.shown.insert(suggestion.id) }
    }

    /// Carries out a suggestion and notes how to take it back.
    func apply(_ suggestion: Suggestion) {
        guard let contextID = activeContext?.id else { return }
        guard let action = suggestion.action else {
            // A habit: taken on, and measured from now.
            ledger.record(suggestion, contextID: contextID, undo: nil)
            saveLedger()
            rebuildImprove(problem: improve.problem)
            return
        }
        do {
            let undo = try perform(action)
            ledger.record(suggestion, contextID: contextID, undo: undo)
            saveLedger()
            improve.shown.remove(suggestion.id)
            rebuildImprove(problem: improve.problem)
        } catch {
            show("Could not apply: \(error)", seconds: 6)
        }
    }

    func perform(_ action: SuggestionAction) throws -> SuggestionLedger.Undo? {
        switch action {
        case .savePrompt(let title, let body):
            var id: ID = ""
            mutateLibrary { id = $0.addPrompt(title: title, body: body).id }
            return .removePrompt(id)
        case .startPrompt(let contextID, let text):
            guard var context = workspace.context(contextID) else { throw WorkflowFiles.Problem.gone("The context") }
            let previous = context.startPrompt
            context.startPrompt = text
            putContext(context)
            return .startPrompt(contextID: contextID, previous: previous)
        case .startOver(let sessionID, let contextID, let prompt):
            guard var context = workspace.context(contextID), var spec = workspace.session(sessionID) else { throw WorkflowFiles.Problem.gone("The session") }
            let previous = context.startPrompt
            if (context.startPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                context.startPrompt = prompt
                putContext(context)
            }
            spec.startOver = true
            updateSession(spec)
            return .startOver(sessionID: sessionID, contextID: contextID, previousPrompt: previous)
        case .renameSessions(let names):
            var before: [ID: String] = [:]
            for (id, name) in names {
                guard var spec = workspace.session(id) else { continue }
                before[id] = spec.name
                spec.name = String(name.prefix(80))
                updateSession(spec)
            }
            guard !before.isEmpty else { throw WorkflowFiles.Problem.gone("Those sessions") }
            return .sessionNames(before)
        case .typeInSession(let sessionID, let text):
            guard workspace.session(sessionID) != nil else { throw WorkflowFiles.Problem.gone("The session") }
            select(sessionID)
            sendText(sessionID, text)
            return nil
        case .appendMemory(let path, let lines):
            let added = try WorkflowFiles.appendMemory(lines, to: URL(fileURLWithPath: path))
            return added.isEmpty ? nil : .removeMemory(path: path, lines: added)
        case .createSkill(let name, let description, let body, let folder):
            let dir = try WorkflowFiles.createSkill(name: name, description: description, body: body, in: URL(fileURLWithPath: folder))
            skillsChanged += 1
            return .removeSkill(path: dir.path)
        case .allowRules(let file, let rules):
            let added = try WorkflowFiles.add(rules, to: ["permissions", "allow"], in: URL(fileURLWithPath: file))
            return added.isEmpty ? nil : .removeRules(file: file, rules: added)
        case .disableMCP(let file, let servers):
            let added = try WorkflowFiles.add(servers, to: ["disabledMcpjsonServers"], in: URL(fileURLWithPath: file))
            return added.isEmpty ? nil : .enableMCP(file: file, servers: added)
        case .splashdownSetting(let key, let value):
            switch key {
            case "notify-on-agent":
                let before = settings.notifyOnAgent
                updateSettings { $0.notifyOnAgent = value == "true" }
                return .splashdownSetting(key: key, value: String(before))
            case "toolbar-show":
                guard let item = ToolbarItem(configName: value) else { return nil }
                let was = settings.shows(item)
                updateSettings { $0.toolbarItems.insert(item) }
                return was ? nil : .splashdownSetting(key: "toolbar-hide", value: value)
            default:
                return nil
            }
        case .promptFooter(let text):
            let before = (library.footer, library.footerOn)
            mutateLibrary {
                $0.footer = text
                $0.footerOn = true
            }
            return .promptFooter(text: before.0, on: before.1)
        case .addTodo(let title, let notes):
            guard var todo = addTodo(title, contextID: activeContext?.id) else { return nil }
            todo.notes = notes
            updateTodo(todo)
            show("Added to Todos")
            return .removeTodo(todo.id)
        case .openURL(let text):
            if let url = URL(string: text) { openedURL = text; if !isTestMode { NSWorkspace.shared.open(url) } }
            return nil
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            show("Copied")
            return nil
        }
    }

    /// Takes an applied suggestion back.
    func undoSuggestion(_ id: String) {
        guard let index = ledger.applied.lastIndex(where: { $0.suggestion.id == id && !$0.undone }) else { return }
        do {
            if let undo = ledger.applied[index].undo {
                // What was changed by hand since is the user's now, and is not put back to what it was before.
                if changedSince(ledger.applied[index].suggestion.action) {
                    show("Changed since it was applied, so it is left as it is")
                } else {
                    try perform(undo)
                }
            }
            ledger.applied[index].undone = true
            // Taken back is not turned down: it may be suggested again, but not this week.
            ledger.putOff(ledger.applied[index].suggestion)
            saveLedger()
            rebuildImprove(problem: improve.problem)
        } catch {
            show("Could not undo: \(error)", seconds: 6)
        }
    }

    /// Whether what an action set has been set to something else since.
    func changedSince(_ action: SuggestionAction?) -> Bool {
        switch action {
        case .startPrompt(let contextID, let text): return workspace.context(contextID)?.startPrompt != text
        case .promptFooter(let text): return library.footer != text
        default: return false
        }
    }

    func perform(_ undo: SuggestionLedger.Undo) throws {
        switch undo {
        case .removePrompt(let id):
            trashPrompt(id)
        case .startPrompt(let contextID, let previous):
            guard var context = workspace.context(contextID) else { return }
            context.startPrompt = previous
            putContext(context)
        case .startOver(let sessionID, let contextID, let previousPrompt):
            if var spec = workspace.session(sessionID) {
                spec.startOver = nil
                updateSession(spec)
            }
            if var context = workspace.context(contextID), context.startPrompt != previousPrompt {
                context.startPrompt = previousPrompt
                putContext(context)
            }
        case .sessionNames(let names):
            for (id, name) in names {
                guard var spec = workspace.session(id) else { continue }
                spec.name = name
                updateSession(spec)
            }
        case .removeMemory(let path, let lines):
            try WorkflowFiles.removeMemory(lines, from: URL(fileURLWithPath: path))
        case .removeSkill(let path):
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) }
            skillsChanged += 1
        case .removeRules(let file, let rules):
            try WorkflowFiles.remove(rules, from: ["permissions", "allow"], in: URL(fileURLWithPath: file))
        case .enableMCP(let file, let servers):
            try WorkflowFiles.remove(servers, from: ["disabledMcpjsonServers"], in: URL(fileURLWithPath: file))
        case .splashdownSetting(let key, let value):
            switch key {
            case "notify-on-agent": updateSettings { $0.notifyOnAgent = value == "true" }
            case "toolbar-hide": if let item = ToolbarItem(configName: value) { updateSettings { $0.toolbarItems.remove(item) } }
            default: break
            }
        case .promptFooter(let text, let on):
            mutateLibrary {
                $0.footer = text
                $0.footerOn = on
            }
        case .removeTodo(let id):
            putTodos(workspace.todos.filter { $0.id != id })
        }
    }

    var isTestMode: Bool { ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1" }

    // MARK: Asking Claude

    /// Shows what would be sent, the first time; after a yes it is sent without asking again.
    func askClaude() {
        guard !improve.asking, !improvePreparing, improve.consent == nil, let facts = improveFacts() else { return }
        let findings = WorkflowAdvisor.suggestions(facts)
        improvePreparing = true
        secretValues { [weak self] secrets in
            guard let self else { return }
            self.improvePreparing = false
            guard let secrets else {
                self.improve.claudeNote = "The secrets could not be read to take them out, so nothing was sent. Try again."
                return
            }
            // Another context is in view by now: what was gathered is not this one's.
            guard self.workspace.activeContextID == facts.contextID else { return }
            let digest = WorkflowAdvisor.digest(facts, findings: findings, secrets: secrets)
            if self.settings.workflowClaude {
                self.sendToClaude(digest, facts: facts)
            } else {
                self.improveConsentContext = facts.contextID
                self.improve.consent = digest
            }
        }
    }

    /// The values of the secrets, so they can be taken out of what is sent.
    /// nil when the service did not answer: then nothing may be sent, since a secret could still be in it.
    func secretValues(_ completion: @escaping ([String]?) -> Void) {
        let ids = workspace.secrets.map(\.id)
        guard let client, !ids.isEmpty else { return completion([]) }
        var values: [String] = [], left = ids.count, done = false
        func finish(_ answered: Bool = true) {
            guard !done else { return }
            done = true
            completion(answered ? values : nil)
        }
        for id in ids {
            client.secretValue(id) { value in
                DispatchQueue.main.async {
                    if let value, !value.isEmpty { values.append(value) }
                    left -= 1
                    if left == 0 { finish() }
                }
            }
        }
        // A service that went away never answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(false) }
    }

    func declineClaude() { improve.consent = nil }

    func allowClaude() {
        guard let digest = improve.consent, let facts = improveFacts() else { return }
        improve.consent = nil
        // What was shown was made for another context: it is not sent as this one's.
        guard improveConsentContext == facts.contextID else { return }
        updateSettings { $0.workflowClaude = true }
        sendToClaude(digest, facts: facts)
    }

    func sendToClaude(_ digest: String, facts: WorkflowFacts) {
        improve.asking = true
        improve.claudeNote = nil
        let contextID = facts.contextID
        let arguments = ["--model", "sonnet", "--tools", "", "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands",
                         "--output-format", "json", "--json-schema", WorkflowAdvisor.claudeSchema]
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = ClaudeCLI.run(WorkflowAdvisor.claudeInstructions, input: digest, in: NSTemporaryDirectory(), arguments: arguments, timeout: 180)
            DispatchQueue.main.async {
                guard let self else { return }
                self.improve.asking = false
                switch result {
                case .success(let answer):
                    let found = WorkflowAdvisor.claudeSuggestions(from: Data(answer.utf8), digest: digest, facts: facts)
                    self.ledger.fromClaude[contextID] = found
                    self.ledger.askedClaude[contextID] = Date()
                    self.saveLedger()
                    self.improve.claudeNote = found.isEmpty ? "Claude found nothing further that the numbers support." : nil
                case .failure(let failure):
                    switch failure {
                    case .notFound: self.improve.claudeNote = "Claude Code was not found on this Mac."
                    case .timedOut: self.improve.claudeNote = "Claude took too long to answer. Try again."
                    default: self.improve.claudeNote = "Claude could not be asked. Try again."
                    }
                }
                self.rebuildImprove(problem: self.improve.problem)
            }
        }
    }
}

/// The "Improve my workflow" panel: at most three suggestions for the context in view, each with the
/// number it rests on and one button; then what became of the ones applied.
struct ImproveView: View {
    @ObservedObject var model: AppModel
    static let shownAtOnce = 3

    var body: some View {
        let stage = model.improveStage, state = model.improve
        VStack(spacing: 0) {
            PanelHeader(title: "Improve my workflow", subtitle: model.activeContext.map { "Context: \($0.name)" } ?? "No context",
                        close: { model.toggle(.improve) }) {
                IconButton(symbol: "arrow.clockwise", help: "Look again", size: 11) { model.refreshImprove() }.autoID("improve.refresh")
            }
            Divider().overlay(Tok.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if stage == .off {
                        off
                    } else {
                        if let problem = state.problem {
                            Text("The counts could not be opened: \(problem)").font(.system(size: 11.5)).foregroundStyle(Tok.warn).fixedSize(horizontal: false, vertical: true)
                        }
                        if state.suggestions.isEmpty {
                            if model.improveProgress.isEnough { nothing } else { collecting }
                        } else {
                            cards(state)
                        }
                        claude(state)
                        if !state.results.isEmpty { results(state) }
                        if !state.ideas.isEmpty { ideas(state) }
                        if !state.suggestions.isEmpty, !model.improveProgress.isEnough { learning }
                    }
                    counted
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Tok.bg1)
        .onAppear {
            model.readWorkflowProgress()
            model.refreshImprove()
        }
        .onChange(of: model.workspace.activeContextID) { _, _ in model.refreshImprove() }
    }

    // MARK: Suggestions

    func cards(_ state: ImproveState) -> some View {
        let list = state.showAll ? state.suggestions : Array(state.suggestions.prefix(ImproveView.shownAtOnce))
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, suggestion in
                card(suggestion, number: index + 1, shown: state.shown.contains(suggestion.id))
            }
            if state.suggestions.count > ImproveView.shownAtOnce {
                Button(state.showAll ? "Show the first three" : "\(state.suggestions.count - ImproveView.shownAtOnce) more waiting") { model.improve.showAll.toggle() }
                    .buttonStyle(.link).font(.system(size: 11.5)).autoID("improve.more")
            }
        }
    }

    func card(_ suggestion: Suggestion, number: Int, shown: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("\(number)").font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(Tok.bg1)
                    .frame(width: 17, height: 17).background(Circle().fill(Tok.accent))
                Text(suggestion.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tok.text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if suggestion.fromClaude { Pill(text: "Claude", color: Tok.text3, filled: false) }
            }
            Text(suggestion.why).font(.system(size: 12)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
            if !suggestion.gain.isEmpty {
                Text(suggestion.gain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tok.ok).fixedSize(horizontal: false, vertical: true)
            }
            if shown, let action = suggestion.action {
                Text(action.preview).font(.system(size: 11, design: .monospaced)).foregroundStyle(Tok.text2).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Tok.bg1).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .autoID("improve.preview.\(number)")
            }
            HStack(spacing: 8) {
                Button(suggestion.action?.verb ?? "Try for a week") { model.apply(suggestion) }
                    .buttonStyle(PrimaryButtonStyle()).autoID("improve.apply.\(number)")
                if suggestion.action != nil {
                    Button(shown ? "Hide change" : "Show change") { model.toggleShown(suggestion) }
                        .buttonStyle(QuietButtonStyle()).autoID("improve.show.\(number)")
                }
                Spacer(minLength: 4)
                Button("Later") { model.putOff(suggestion) }.buttonStyle(.link).autoID("improve.later.\(number)")
                Button("Not for me") { model.turnDown(suggestion) }.buttonStyle(.link).autoID("improve.dismiss.\(number)")
                    .help("Not this, and nothing more of its kind")
            }
            .font(.system(size: 11.5)).controlSize(.small)
        }
        .padding(12)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Tok.stroke))
        .autoID("improve.card.\(number)")
    }

    // MARK: Claude

    @ViewBuilder func claude(_ state: ImproveState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let consent = state.consent {
                GroupLabel(text: "This would be sent to Claude")
                Text("To your own Claude account, through Claude Code on this Mac. Keys, tokens and e-mail addresses are taken out. It counts against your plan like any prompt.")
                    .font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(consent).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Tok.text2).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 220).background(Tok.bg2).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .autoID("improve.consent")
                HStack(spacing: 8) {
                    Button("Send, and Don't Ask Again") { model.allowClaude() }.buttonStyle(PrimaryButtonStyle()).autoID("improve.send")
                    Button("Don't Send") { model.declineClaude() }.buttonStyle(QuietButtonStyle()).autoID("improve.nosend")
                }
                .font(.system(size: 11.5)).controlSize(.small)
            } else if state.asking {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Claude is reading the numbers…").font(.system(size: 12)).foregroundStyle(Tok.text2)
                }
                .autoID("improve.asking")
            } else {
                HStack(spacing: 8) {
                    Button { model.askClaude() } label: { Label("Ask Claude for more", systemImage: "sparkles") }
                        .buttonStyle(QuietButtonStyle()).font(.system(size: 11.5)).controlSize(.small).autoID("improve.ask")
                        .help("Claude reads the numbers and your repeated prompts and proposes lines for CLAUDE.md, skills and habits")
                    if let asked = model.activeContext.flatMap({ model.ledger.askedClaude[$0.id] }) {
                        Text("Asked \(PromptUse.when(asked))").font(.system(size: 11)).foregroundStyle(Tok.text3)
                    }
                }
                if let note = state.claudeNote {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true).autoID("improve.claudeNote")
                }
            }
        }
    }

    // MARK: Results and ideas

    func results(_ state: ImproveState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupLabel(text: "Applied")
            ForEach(Array(state.results.enumerated()), id: \.element.id) { index, result in
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: result.state == .better ? "checkmark.circle.fill" : result.state == .same ? "exclamationmark.circle" : "circle.dotted")
                        .font(.system(size: 11.5)).foregroundStyle(result.state == .better ? Tok.ok : result.state == .same ? Tok.warn : Tok.text3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text).fixedSize(horizontal: false, vertical: true)
                        Text(result.text).font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if result.canUndo {
                        Button("Undo") { model.undoSuggestion(result.id) }.buttonStyle(.link).font(.system(size: 11.5)).autoID("improve.undo.\(index + 1)")
                    }
                }
                .autoID("improve.result.\(index + 1)")
            }
        }
    }

    func ideas(_ state: ImproveState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.improve.showIdeas.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: state.showIdeas ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text("IDEAS FOR SPLASHDOWN (\(state.ideas.count))").font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                }
                .foregroundStyle(Tok.text3)
            }
            .buttonStyle(.plain).autoID("improve.ideas")
            if state.showIdeas {
                ForEach(Array(state.ideas.enumerated()), id: \.element.id) { index, idea in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(idea.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text)
                        Text(idea.why).font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button(idea.action?.verb ?? "Note") { model.apply(idea) }.buttonStyle(.link).autoID("improve.idea.\(index + 1)")
                            Button("Not for me") { model.turnDown(idea) }.buttonStyle(.link)
                        }
                        .font(.system(size: 11.5))
                    }
                }
            }
        }
    }

    // MARK: Stages

    var collecting: some View {
        VStack(alignment: .leading, spacing: 12) {
            message("Not enough to go on yet",
                    "Splashdown is learning how you work in this context. Suggestions appear here as soon as a pattern shows; come back in a few days.")
                .autoID("improve.collecting")
            steps
        }
    }

    /// Enough has been seen, and nothing stands out.
    var nothing: some View {
        message("Nothing to suggest right now",
                "Splashdown has seen enough of how you work in this context and found nothing that stands out. It keeps looking.")
            .autoID("improve.ready")
    }

    /// Under the first suggestions, while the counting is still young.
    var learning: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupLabel(text: "Still learning")
            Text("These come from what is set up and typed so far. Patterns over time need more to go on:")
                .font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true)
            steps
        }
    }

    var off: some View {
        VStack(alignment: .leading, spacing: 10) {
            message("Measuring is switched off", "Nothing is counted, so there is nothing to base a suggestion on.")
                .autoID("improve.off")
            HStack(spacing: 8) {
                Button("Switch On") { model.updateSettings { $0.workflowMeasure = true } }
                    .autoID("improve.on")
                Button("Open Settings") { model.openSettings(.general) }
            }
            .controlSize(.small)
        }
    }

    // MARK: Parts

    func message(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
            Text(text).font(.system(size: 12)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var steps: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(model.improveProgress.steps, id: \.name) { step in
                let done = step.have >= step.need
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: 11))
                            .foregroundStyle(done ? Tok.ok : Tok.text3)
                        Text(label(step)).font(.system(size: 12)).foregroundStyle(Tok.text)
                        Spacer()
                        Text("\(min(step.have, step.need)) of \(step.need)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Tok.text3)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Tok.stroke)
                            Capsule().fill(done ? Tok.ok : Tok.accent)
                                .frame(width: geo.size.width * min(1, CGFloat(step.have) / CGFloat(max(1, step.need))))
                        }
                    }
                    .frame(height: 4)
                }
            }
        }
        .padding(12)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Tok.stroke))
    }

    func label(_ step: WorkflowProgress.Step) -> String {
        switch step.name {
        case "prompts": return "Prompts typed to an agent"
        case "sessions": return "Sessions they were typed in"
        default: return "Days with a prompt"
        }
    }

    /// What is counted and what is not, with the way to switch it off.
    var counted: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupLabel(text: "What is counted")
            Text("How many prompts and tool calls, how long agents work and wait for you, and conversations that ran out of room. Per session and context, sealed on this Mac.")
            Text("Suggestions also read the prompts Splashdown has logged and Claude Code's settings. Nothing is sent anywhere unless you ask Claude, and you see it first.")
            if model.improveStage != .off {
                Button("Switch off in Settings…") { model.openSettings(.general) }
                    .buttonStyle(.link).font(.system(size: 11.5))
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(Tok.text3)
        .fixedSize(horizontal: false, vertical: true)
    }
}
