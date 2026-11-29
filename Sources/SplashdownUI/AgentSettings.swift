import AppKit
import SplashdownCore
import SwiftUI

/// One of the user's agents while it is being edited: the definition plus the fields that are
/// typed as several lines of text.
struct AgentDraft: Identifiable, Equatable {
    var definition: AgentDefinition
    var envText: String
    var workingText: String
    var waitingText: String
    var finishedText: String

    var id: String { definition.id }

    init(_ definition: AgentDefinition) {
        self.definition = definition
        envText = definition.env.keys.sorted().map { "\($0)=\(definition.env[$0] ?? "")" }.joined(separator: "\n")
        workingText = definition.patterns(.working).joined(separator: "\n")
        waitingText = definition.patterns(.waiting).joined(separator: "\n")
        finishedText = definition.patterns(.finished).joined(separator: "\n")
    }

    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The definition as the fields now say, and what is wrong with it, if anything.
    func resolved(others: [String]) -> (definition: AgentDefinition, problem: String?) {
        var result = definition
        result.name = result.name.trimmingCharacters(in: .whitespaces)
        result.command = result.command.trimmingCharacters(in: .whitespaces)
        result.resume = result.resume.trimmingCharacters(in: .whitespaces)
        result.idPattern = result.idPattern.trimmingCharacters(in: .whitespaces)
        result.icon = result.icon.trimmingCharacters(in: .whitespaces)
        result.color = result.color.trimmingCharacters(in: .whitespaces)
        var env: [String: String] = [:]
        var problem: String?
        for line in AgentDraft.lines(envText) {
            guard let eq = line.firstIndex(of: "="), eq != line.startIndex else {
                problem = "Environment: “\(line)” is not NAME=value"
                continue
            }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        result.env = env
        result.rules = []
        result.setPatterns(AgentDraft.lines(workingText), .working)
        result.rules += AgentDraft.lines(waitingText).map { ScreenRule($0, .waiting) }
        result.rules += AgentDraft.lines(finishedText).map { ScreenRule($0, .finished) }
        if !result.color.isEmpty, !AgentDraft.isHexColor(result.color) { problem = problem ?? "The colour is written #RRGGBB" }
        if !result.icon.isEmpty, NSImage(systemSymbolName: result.icon, accessibilityDescription: nil) == nil {
            problem = problem ?? "“\(result.icon)” is not the name of an SF Symbol"
        }
        return (result, result.problem(others: others) ?? problem)
    }

    static func isHexColor(_ text: String) -> Bool {
        text.count == 7 && text.hasPrefix("#") && text.dropFirst().allSatisfy(\.isHexDigit)
    }
}

/// Settings > Agents: the built-in agents with how their status is read and what was verified, and
/// the user's own agents, which can be added, changed and removed.
struct AgentSettings: View {
    @ObservedObject var model: AppModel
    @State private var drafts: [AgentDraft] = []
    @State private var loaded = false
    @State private var open: String?
    @State private var pendingDelete: PendingDelete?
    @FocusState private var focus: String?

    var body: some View {
        SettingsPage(title: "Agents",
                     subtitle: "The AI coding agents Splashdown can start. Add your own below: it then appears in the New menu, in search and for splashdownctl new --agent.") {
            SettingGroup(title: "Your agents") {
                if drafts.isEmpty {
                    Text("None yet. An agent needs a name and the command that starts it; everything else is optional.")
                        .font(.system(size: 12)).foregroundStyle(Tok.text3).padding(.vertical, 6)
                }
                ForEach(drafts) { draft in
                    editor(draft)
                    Divider().overlay(Tok.stroke)
                }
                HStack {
                    Button { add() } label: { Label("Add Agent", systemImage: "plus") }
                        .autoID("agents.add")
                    Spacer()
                    Text("Status always comes from OSC 7501 and the bell when the agent sends them; the patterns are for agents that send neither.")
                        .font(.system(size: 11)).foregroundStyle(Tok.text3).multilineTextAlignment(.trailing)
                }
                .padding(.top, 8)
            }
            SettingGroup(title: "Built in") {
                ForEach(Array(AgentCatalog.builtIn.enumerated()), id: \.element.id) { index, agent in
                    if index > 0 { Divider().overlay(Tok.stroke) }
                    builtIn(agent)
                }
            }
        }
        .modifier(ConfirmDelete(pending: $pendingDelete) { id in
            drafts.removeAll { $0.id == id }
        })
        .onAppear {
            if !loaded {
                drafts = model.settings.agents.map(AgentDraft.init)
                loaded = true
            }
        }
        .onChange(of: drafts) { _, value in save(value) }
    }

    /// Saves every agent that can be used as written; one that cannot (while it is being typed)
    /// keeps what was saved for it before.
    func save(_ drafts: [AgentDraft]) {
        var saved: [AgentDefinition] = []
        for draft in drafts {
            let resolved = draft.resolved(others: AgentCatalog.builtIn.map(\.id) + saved.map(\.id))
            if resolved.problem == nil {
                saved.append(resolved.definition)
            } else if let before = model.settings.agents.first(where: { $0.id == draft.id }), !saved.contains(where: { $0.id == before.id }) {
                saved.append(before)
            }
        }
        model.updateSettings { $0.agents = saved }
    }

    func add() {
        let taken = AgentCatalog.builtIn.map(\.id) + drafts.map(\.id)
        var number = drafts.count + 1
        var name = "My agent"
        while drafts.contains(where: { $0.definition.name == name }) { number += 1; name = "My agent \(number)" }
        let definition = AgentDefinition(id: AgentDefinition.id(fromName: name, taken: taken), name: name, command: "")
        drafts.append(AgentDraft(definition))
        open = definition.id
        focus = "\(definition.id).name"
    }

    @ViewBuilder func builtIn(_ agent: AgentDefinition) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AgentMark(agent: agent.kind).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(agent.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Tok.text)
                    Text(agent.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tok.text2)
                    if !agent.resume.isEmpty {
                        Text("resumes with  \(agent.resume)").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tok.text3).lineLimit(1)
                    }
                }
                Text("Status: \(agent.statusSource)").font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                Text(AgentSettings.verifiedLine(agent)).font(.system(size: 11.5))
                    .foregroundStyle(agent.verifiedVersion.isEmpty ? Tok.warn : Tok.text3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    static func verifiedLine(_ agent: AgentDefinition) -> String {
        agent.verifiedVersion.isEmpty ? "Not verified. \(agent.verifiedNote)" : "Verified with \(agent.verifiedVersion). \(agent.verifiedNote)"
    }

    @ViewBuilder func editor(_ draft: AgentDraft) -> some View {
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
            let others = AgentCatalog.builtIn.map(\.id) + drafts.filter { $0.id != draft.id }.map(\.id)
            let resolved = drafts[index].resolved(others: others)
            let id = draft.id
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentMark(agent: resolved.definition.kind, definition: resolved.definition).frame(width: 18)
                    TextField("Name", text: $drafts[index].definition.name)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12.5)).frame(width: 170)
                        .focused($focus, equals: "\(id).name")
                        .autoID("agent.name")
                    TextField("Command that starts it, for example  myagent --fast", text: $drafts[index].definition.command)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                        .autoID("agent.command")
                    Button(open == id ? "Less" : "More") { open = open == id ? nil : id }
                        .autoID("agent.more")
                    IconButton(symbol: "trash", help: "Delete agent", size: 10.5) {
                        pendingDelete = PendingDelete(id: id, noun: "agent", name: drafts[index].definition.name,
                                                      detail: "Sessions made with it stay, and run its id as their command until it is defined again.")
                    }
                    .autoID("agent.delete")
                }
                if open == id {
                    field("Resume command", "Run instead when a session is restarted and the conversation is known. {id} stands for the conversation id.") {
                        TextField("myagent --resume {id}", text: $drafts[index].definition.resume)
                            .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                            .autoID("agent.resume")
                    }
                    field("Conversation id", "Where the id is on the agent's screen: a regular expression whose first group is the id. An id the agent reports with OSC 7501 is used without this.") {
                        TextField(#"Session: ([0-9a-f-]+)"#, text: $drafts[index].definition.idPattern)
                            .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                            .autoID("agent.idPattern")
                    }
                    HStack(alignment: .top, spacing: 12) {
                        field("Icon", "An SF Symbol name.") {
                            TextField("sparkles", text: $drafts[index].definition.icon)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced)).frame(width: 170)
                                .autoID("agent.icon")
                        }
                        field("Colour", "#RRGGBB") {
                            TextField("#8B5CF6", text: $drafts[index].definition.color)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced)).frame(width: 110)
                                .autoID("agent.color")
                        }
                        Spacer()
                    }
                    field("Environment", "One NAME=value per line, set for sessions that run this agent.") {
                        lines($drafts[index].envText, "agent.env")
                    }
                    field("Working", "Regular expressions, one per line. While one matches the last rows of the screen, the agent is working.") {
                        lines($drafts[index].workingText, "agent.working")
                    }
                    field("Waiting for you", "While one matches, the agent is waiting for an answer and is put in the Inbox.") {
                        lines($drafts[index].waitingText, "agent.waiting")
                    }
                    field("Finished", "When one starts to match, the agent's turn has finished.") {
                        lines($drafts[index].finishedText, "agent.finished")
                    }
                    Text("Id: \(id)   ·   splashdownctl new --agent \(id)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Tok.text3)
                        .textSelection(.enabled)
                }
                if let problem = resolved.problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(Tok.warn).autoID("agent.problem")
                }
            }
            .padding(.vertical, 8)
        }
    }

    func field<Control: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text)
            control()
            Text(detail).font(.system(size: 11)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    func lines(_ text: Binding<String>, _ id: String) -> some View {
        TextEditor(text: text)
            .font(.system(size: 12.5, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(4)
            .frame(height: 46)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke).allowsHitTesting(false))
            .autoID(id)
    }
}
