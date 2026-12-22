import AppKit
import SplashdownCore
import SwiftUI

/// Claude Code's skills for the selected session: how much each is used there and in every
/// session, and switching them on or off, adding, removing and reloading them.
struct SkillsView: View {
    @ObservedObject var model: AppModel
    @State private var skills: [SkillInfo] = []
    @State private var states: [String: (state: SkillState, file: URL)] = [:]
    @State private var problem: String?

    var project: String? { model.focusedSession.flatMap { model.folder(of: $0) } }
    var claudeHome: URL { model.claudeHome }

    var here: [String: Int] { model.focusedSessionID.flatMap { model.runtime($0)?.usage?.skills } ?? [:] }
    var everywhere: [String: Int] {
        model.snapshot.runtimes.values.reduce(into: [:]) { total, runtime in
            total.merge(runtime.usage?.skills ?? [:], uniquingKeysWith: +)
        }
    }

    var body: some View {
        let here = here, everywhere = everywhere
        VStack(spacing: 0) {
            PanelHeader(title: "Skills", subtitle: model.focusedSession.map { "For \($0.name)" } ?? "No session selected",
                        close: { model.toggle(.skills) }) {
                IconButton(symbol: "plus", help: "Add a skill", size: 11) {
                    model.sheet = .addSkill(project: SkillCatalog.projectRoot(project, claudeHome: claudeHome))
                }.autoID("skills.add")
                IconButton(symbol: "arrow.clockwise", help: "Read the skills again from disk (Claude Code picks up changes by itself)", size: 11) { reload() }
                    .autoID("skills.reload")
            }
            Divider().overlay(Tok.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary(here: here, everywhere: everywhere)
                    if let problem {
                        Text(problem).font(.system(size: 11.5)).foregroundStyle(Tok.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    if skills.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No skills yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tok.text)
                            Text("A skill is a folder with a SKILL.md that tells Claude how to do something. Add one with +, or put one in ~/.claude/skills.")
                                .font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ForEach(groups, id: \.title) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            GroupLabel(text: group.title)
                            ForEach(sorted(group.skills, here: here, everywhere: everywhere)) { skill in
                                row(skill, here: SkillCatalog.uses(skill, in: here), everywhere: SkillCatalog.uses(skill, in: everywhere))
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Tok.bg1)
        .onAppear { reload() }
        .onChange(of: project) { _, _ in reload() }
        .onChange(of: model.skillsChanged) { _, _ in reload() }
        // The first snapshot says where Claude Code's folder is for the sessions.
        .onChange(of: model.snapshot.claudeHome) { _, _ in reload() }
        .onChange(of: claudeHome) { _, _ in reload() }
    }

    // MARK: Parts

    func summary(here: [String: Int], everywhere: [String: Int]) -> some View {
        // By name: two entries of the same name share their uses.
        let names = Set(skills.flatMap(\.callNames))
        let usedHere = names.filter { (here[$0] ?? 0) > 0 }
        let totalHere = names.reduce(0) { $0 + (here[$1] ?? 0) }
        let totalAll = names.reduce(0) { $0 + (everywhere[$1] ?? 0) }
        return HStack(spacing: 0) {
            stat("\(skills.count)", "skills")
            stat("\(totalHere)", usedHere.count == 1 ? "uses here, 1 skill" : "uses here, \(usedHere.count) skills")
            stat("\(totalAll)", "in all sessions")
        }
        .padding(10)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Tok.stroke))
    }

    func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 16, weight: .semibold).monospacedDigit()).foregroundStyle(Tok.text)
            Text(label).font(.system(size: 10.5)).foregroundStyle(Tok.text3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func row(_ skill: SkillInfo, here: Int, everywhere: Int) -> some View {
        let state = states[skill.name]?.state ?? .on
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("/" + (skill.callNames.first ?? skill.name)).font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(state == .off ? Tok.text3 : Tok.text).lineLimit(1)
                if skill.kind == .command {
                    Text("command").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Tok.text3)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Tok.bg3).clipShape(Capsule())
                }
                Spacer()
                stateMenu(skill, state: state)
                Menu {
                    Button("Open \(skill.kind == .skill ? "SKILL.md" : "the file")") { Self.open(URL(fileURLWithPath: skill.file)) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: skill.path)]) }
                    if skill.isOwn {
                        Divider()
                        Button("Remove…", role: .destructive) {
                            let shared = skills.contains { $0.isOwn && $0.path != skill.path && $0.name == skill.name }
                            // Its own file, and the project's local one (which /skills writes too).
                            var files = [SkillCatalog.settingsFile(for: skill, claudeHome: claudeHome, project: project)]
                            let all = SkillCatalog.settingsFiles(claudeHome: claudeHome, project: project)
                            if all.count == 3, let local = all.last, !files.contains(local) { files.append(local) }
                            model.sheet = .removeSkill(path: skill.path, name: skill.name, settings: shared ? [] : files.map(\.path))
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11)).foregroundStyle(Tok.text2)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Open, show or remove \(skill.name)")
                .autoID("skill.menu")
            }
            if !skill.description.isEmpty {
                Text(skill.description).font(.system(size: 11)).foregroundStyle(Tok.text2).lineLimit(2)
                    .help(skill.description)
            }
            HStack(spacing: 10) {
                Label("\(here) here", systemImage: "terminal").foregroundStyle(here > 0 ? Tok.accent : Tok.text3)
                Label("\(everywhere) in all sessions", systemImage: "rectangle.stack").foregroundStyle(Tok.text3)
            }
            .font(.system(size: 10.5))
            .labelStyle(CompactLabelStyle())
        }
        .padding(10)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Tok.stroke))
        .opacity(state == .off ? 0.65 : 1)
        .autoID("skill.row.\(skill.name)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(skill.name), \(state.title), used \(here) times here")
    }

    @ViewBuilder
    func stateMenu(_ skill: SkillInfo, state: SkillState) -> some View {
        if case .plugin = skill.source {
            Text("via /plugin").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                .help("A plugin's skills are switched on and off with its plugin, in Claude Code's /plugin")
        } else if skill.source == .synced {
            Text("from claude.ai").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                .help("Synced from claude.ai and read-only here; manage it in claude.ai or Claude Code's /skills")
        } else {
            Menu {
                ForEach(SkillState.allCases, id: \.self) { option in
                    Button { set(option, for: skill) } label: {
                        if option == state { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                    }
                    .help(option.detail)
                }
            } label: {
                Text(state.title).font(.system(size: 11)).foregroundStyle(state == .on ? Tok.ok : (state == .off ? Tok.text3 : Tok.warn))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(state.detail + (states[skill.name].map { " (set in \($0.file.path))" } ?? ""))
            .autoID("skill.state")
        }
    }

    struct Group { var title: String; var skills: [SkillInfo] }

    var groups: [Group] {
        var result: [Group] = []
        let project = skills.filter { if case .project = $0.source { return true } else { return false } }
        if !project.isEmpty { result.append(Group(title: "This project", skills: project)) }
        let personal = skills.filter { $0.source == .personal }
        if !personal.isEmpty { result.append(Group(title: "Personal", skills: personal)) }
        let synced = skills.filter { $0.source == .synced }
        if !synced.isEmpty { result.append(Group(title: "From claude.ai", skills: synced)) }
        var plugins: [String: [SkillInfo]] = [:]
        for skill in skills { if case .plugin(let name) = skill.source { plugins[name, default: []].append(skill) } }
        for name in plugins.keys.sorted() { result.append(Group(title: "Plugin: \(name)", skills: plugins[name]!)) }
        return result
    }

    /// Most used here first, then most used anywhere, then by name.
    func sorted(_ list: [SkillInfo], here: [String: Int], everywhere: [String: Int]) -> [SkillInfo] {
        list.sorted {
            let a = (SkillCatalog.uses($0, in: here), SkillCatalog.uses($0, in: everywhere))
            let b = (SkillCatalog.uses($1, in: here), SkillCatalog.uses($1, in: everywhere))
            if a != b { return a > b }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Changes

    /// Opens a skill's file in the app the user edits it with; not while a test drives Splashdown.
    static func open(_ file: URL) {
        guard ProcessInfo.processInfo.environment["SPLASHDOWN_AUTOMATION"] == nil else { return }
        guard let document = SessionBrief.document(at: file.path) else { return }
        NSWorkspace.shared.open(document)
    }

    func reload() {
        skills = SkillCatalog.scan(claudeHome: claudeHome, project: project)
        states = SkillCatalog.states(claudeHome: claudeHome, project: project)
    }

    func set(_ state: SkillState, for skill: SkillInfo) {
        do {
            let now = try SkillCatalog.change(skill, to: state, claudeHome: claudeHome, project: project)
            if now.state != state {
                // Only the project's shared settings, which Splashdown leaves to the team, can still say otherwise.
                problem = "\(skill.name) is still \(now.state.title.lowercased()): \(now.file?.path ?? "another settings file") says so and wins over the setting Splashdown writes."
            } else {
                problem = nil
                model.show("\(skill.name): \(state.title)")
            }
        } catch {
            problem = "\(skill.name) could not be changed: \(error)"
        }
        reload()
    }

    /// Moves a skill to the Trash. Its on/off setting, in the file Splashdown writes it to, goes too
    /// when no other skill of that name is left, so a new one of the name starts out on.
    static func remove(path: String, name: String, settings: [String], model: AppModel) {
        model.sheet = nil
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            var failed: [String] = []
            for file in settings {
                do { try SkillCatalog.setState(.on, for: name, in: URL(fileURLWithPath: file)) } catch { failed.append("\(error)") }
            }
            model.show(failed.isEmpty ? "\(name) moved to the Trash"
                       : "\(name) moved to the Trash, but its on/off setting stays: \(failed.joined(separator: "; "))", seconds: failed.isEmpty ? 2.5 : 6)
        } catch {
            model.show("\(name) could not be removed: \(error.localizedDescription)", seconds: 5)
        }
        model.skillsChanged += 1
    }
}

extension AppModel {
    /// Claude Code's folder for the selected session: a `CLAUDE_CONFIG_DIR` its context sets in
    /// Splashdown's variables (or the ~/.zshrc block), else the service's, else this app's guess.
    var claudeHome: URL {
        let env = AliasEnvFile.envDictionary(snapshot.zshrc.env + workspace.env, contextID: focusedSession?.contextID)
        if let dir = env["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: SkillCatalog.expandHome(dir, home: NSHomeDirectory()))
        }
        return snapshot.claudeHome.map { URL(fileURLWithPath: $0) } ?? SkillCatalog.claudeHome()
    }
}

struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9))
            configuration.title
        }
    }
}

/// A new skill: a folder with a SKILL.md, personal or in the session's project, opened to be written.
struct AddSkillSheet: View {
    var project: String?
    var claudeHome: URL
    var done: (URL?) -> Void
    @State private var name = ""
    @State private var description = ""
    @State private var inProject = false
    @State private var problem: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        let nameProblem = name.isEmpty ? nil : SkillCatalog.nameProblem(name)
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Skill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
            VStack(alignment: .leading, spacing: 4) {
                Text("Name").font(.system(size: 12)).foregroundStyle(Tok.text2)
                TextField("my-skill", text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                    .focused($nameFocused)
                    .autoID("skills.new.name")
                Text(nameProblem ?? "Typed as /\(name.isEmpty ? "my-skill" : name). Lower-case letters, digits and hyphens.")
                    .font(.system(size: 10.5)).foregroundStyle(nameProblem == nil ? Tok.text3 : Tok.warn)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("What it does, and when Claude should use it").font(.system(size: 12)).foregroundStyle(Tok.text2)
                TextField("Reviews a pull request for…", text: $description, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
                    .autoID("skills.new.description")
            }
            if let project {
                Picker("", selection: $inProject) {
                    Text("Personal (every project)").tag(false)
                    Text("This project only").tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                .help(inProject ? "\(project)/.claude/skills" : claudeHome.appendingPathComponent("skills").path)
            }
            if let problem { Text(problem).font(.system(size: 11)).foregroundStyle(Tok.warn).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction).buttonStyle(QuietButtonStyle())
                Button("Add and Open") { create() }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButtonStyle())
                    .disabled(SkillCatalog.nameProblem(name) != nil)
                    .autoID("skills.new.create")
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear { nameFocused = true }
    }

    func create() {
        let folder = inProject && project != nil
            ? URL(fileURLWithPath: project!).appendingPathComponent(".claude/skills")
            : claudeHome.appendingPathComponent("skills")
        do {
            done(try SkillCatalog.create(name: name, description: description, in: folder))
        } catch {
            problem = "Could not add it: \(error.localizedDescription)"
        }
    }
}
