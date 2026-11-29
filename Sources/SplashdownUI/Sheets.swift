import AppKit
import SplashdownCore
import SwiftUI

struct SheetRouter: View {
    @ObservedObject var model: AppModel
    var sheet: Sheet

    var body: some View {
        switch sheet {
        case .newSession(let kind, let agent):
            SessionEditor(model: model, existing: nil, kind: kind, agent: agent)
        case .editSession(let id):
            SessionEditor(model: model, existing: model.workspace.session(id), kind: model.workspace.session(id)?.kind ?? .shell, agent: nil)
        case .context(let id):
            WorkContextEditor(model: model, existing: id.flatMap { model.workspace.context($0) })
        case .confirmClose(let id):
            ConfirmSheet(title: "Close “\(model.workspace.session(id)?.name ?? "session")”?",
                         message: "Something is still running there. Closing ends it.",
                         confirm: "Close Session", destructive: true,
                         onConfirm: { model.confirmSheet() }, onCancel: { model.sheet = nil })
        case .confirmDeleteContext(let id):
            let count = model.workspace.sessions(in: id).count
            ConfirmSheet(title: "Delete context “\(model.workspace.context(id)?.name ?? "")”?",
                         message: count == 0 ? "The context is empty." : "Its \(count) session\(count == 1 ? "" : "s") will be closed. Files and git worktrees on disk are not touched.",
                         confirm: "Delete Context", destructive: true,
                         onConfirm: { model.confirmSheet() }, onCancel: { model.sheet = nil })
        case .fillPrompt(let prompt, let session, let submit, let reveal):
            PromptFillSheet(model: model, promptID: prompt, sessionID: session, submit: submit, reveal: reveal)
        case .promptFooter:
            AfterEachPromptEditor(model: model)
        case .addSkill(let project):
            AddSkillSheet(project: project, claudeHome: model.claudeHome) { file in
                model.sheet = nil
                model.skillsChanged += 1
                if let file { SkillsView.open(file) }
            }
        case .removeSkill(let path, let name, let settings):
            ConfirmSheet(title: "Remove “\(name)”?", message: "\(path) goes to the Trash, so it can be put back from there.",
                         confirm: "Move to Trash", destructive: true,
                         onConfirm: { SkillsView.remove(path: path, name: name, settings: settings, model: model) }, onCancel: { model.sheet = nil })
        }
    }
}

struct ConfirmSheet: View {
    var title: String
    var message: String
    var confirm: String
    var destructive: Bool
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(message).font(.system(size: 12.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(QuietButtonStyle())
                // Return and Escape are also handled by the window's key monitor, so they work
                // whether or not a control inside the dialog has the keyboard.
                Button(confirm, action: onConfirm)
                    .buttonStyle(PrimaryButtonStyle())
                .autoID("dialog.confirm")
            }
            .padding(.top, 6)
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct FieldRow<Content: View>: View {
    var label: String
    var hint: String = ""
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).font(.system(size: 12.5)).foregroundStyle(Tok.text2).frame(width: 96, alignment: .trailing)
                content()
            }
            if !hint.isEmpty {
                Text(hint).font(.system(size: 11)).foregroundStyle(Tok.text3).padding(.leading, 106).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct DirectoryField: View {
    @Binding var path: String
    var placeholder = "Folder"

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $path).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = false
                if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
                if panel.runModal() == .OK, let url = panel.url { path = url.path }
            }
        }
    }
}

struct SessionEditor: View {
    @ObservedObject var model: AppModel
    var existing: SessionSpec?
    @State var kind: SessionKind
    @State var agent: AgentKind?
    @State private var name = ""
    @State private var command = ""
    @State private var cwd = ""
    @State private var port = ""
    @State private var autoStart = true
    @State private var autoRestart = false
    @State private var startOver = false
    @State private var loaded = false
    @FocusState private var commandFocused: Bool

    var commandRequired: Bool { kind == .service || kind == .portForward || kind == .tool }

    var problem: String? {
        if commandRequired && command.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the command to run" }
        if !port.isEmpty, Int(port).map({ !(1...65_535).contains($0) }) ?? true { return "Port must be a number from 1 to 65535" }
        let folder = (cwd as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if !cwd.isEmpty, !FileManager.default.fileExists(atPath: folder, isDirectory: &isDir) || !isDir.boolValue { return "That folder does not exist" }
        return nil
    }

    var examples: String {
        switch kind {
        case .service: return "For example: npm run dev · ./gradlew bootRun · docker compose up"
        case .portForward: return "For example: kubectl port-forward svc/api 8080:80 · ssh -N -L 5432:db:5432 bastion"
        case .tool: return "For example: k9s · lazygit · htop"
        case .agent: return "Leave empty to start the agent normally, or add flags, e.g. claude --model opus"
        case .shell: return "Leave empty for your login shell"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "New Session" : "Edit Session").font(.system(size: 16, weight: .semibold))
            if existing == nil {
                Picker("", selection: $kind) {
                    ForEach([SessionKind.service, .portForward, .tool, .agent, .shell], id: \.self) { Text($0.singular).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if kind == .agent {
                FieldRow(label: "Agent") {
                    Picker("", selection: Binding(get: { agent ?? .claude }, set: { agent = $0 })) {
                        ForEach(model.agents.kinds, id: \.self) { Text(model.agents.name(of: $0)).tag($0) }
                    }
                    .labelsHidden().frame(width: 180)
                    Spacer()
                }
            }
            FieldRow(label: "Name") {
                TextField(kind == .agent ? model.agents.name(of: agent ?? .claude) : kind.singular, text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
                    .onSubmit(submit)
            }
            FieldRow(label: "Command", hint: examples) {
                TextField(commandRequired ? "Command to run" : "Optional", text: $command)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
                    .focused($commandFocused)
                    .autoID("session.command")
                    .onSubmit(submit)
            }
            FieldRow(label: "Folder") { DirectoryField(path: $cwd, placeholder: "Start in this folder") }
            if kind == .agent, existing != nil {
                FieldRow(label: "", hint: "For a job that runs alone: when the agent finishes, a new conversation starts in this tab and gets the context's start prompt, so each item begins with an empty context. Stops when the agent finishes twice within a minute.") {
                    Toggle("Start a new conversation each time the agent finishes", isOn: $startOver).font(.system(size: 12.5))
                        .autoID("session.startOver")
                    Spacer()
                }
            }
            if kind == .service || kind == .portForward {
                FieldRow(label: "Port", hint: "Splashdown checks this port and shows whether it answers. Leave empty to detect it from the output.") {
                    TextField("e.g. 8080", text: $port).textFieldStyle(.roundedBorder).font(.system(size: 12.5)).frame(width: 110)
                        .onSubmit(submit)
                    Spacer()
                }
                FieldRow(label: "") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Start when Splashdown starts", isOn: $autoStart)
                        Toggle("Restart automatically when it stops", isOn: $autoRestart)
                    }
                    .font(.system(size: 12.5))
                    Spacer()
                }
            }
            if let problem, loaded, !(commandRequired && command.isEmpty && existing == nil && !commandFocused) {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(Tok.bad).padding(.leading, 106)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(QuietButtonStyle())
                Button(existing == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButtonStyle())
                    .disabled(problem != nil)
                    .autoID("session.save")
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: load)
    }

    func submit() {
        if problem == nil { save() }
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        if let spec = existing {
            name = spec.name
            command = spec.command ?? ""
            cwd = spec.cwd ?? model.runtime(spec.id)?.cwd ?? ""
            port = spec.port.map(String.init) ?? ""
            autoStart = spec.autoStart
            autoRestart = spec.autoRestart
            startOver = spec.startOver ?? false
            agent = spec.agent
        } else {
            cwd = model.defaultDirectory() ?? ""
            if kind == .agent && agent == nil { agent = .claude }
            // Now, and once more after the terminal has given up keyboard focus.
            commandFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { commandFocused = true }
        }
    }

    func save() {
        guard let context = model.activeContext else { return }
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = cwd.isEmpty ? nil : (cwd as NSString).expandingTildeInPath
        if var spec = existing {
            let restartNeeded = spec.command != (trimmedCommand.isEmpty ? nil : trimmedCommand) || spec.cwd != folder
            spec.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? spec.name : name
            spec.command = trimmedCommand.isEmpty ? nil : trimmedCommand
            spec.cwd = folder
            spec.port = Int(port)
            spec.autoStart = autoStart
            spec.autoRestart = autoRestart
            if spec.kind == .agent {
                spec.agent = agent
                spec.startOver = startOver ? true : nil
            }
            model.updateSession(spec)
            model.sheet = nil
            if restartNeeded && spec.kind != .shell { model.show("Restart the session to apply the new command") }
        } else {
            var derived = name.trimmingCharacters(in: .whitespaces)
            if derived.isEmpty, commandRequired {
                // "npm run dev" → "npm run dev"; long commands are shortened to the first words.
                derived = trimmedCommand.split(separator: " ").prefix(3).joined(separator: " ")
            }
            let spec = SessionSpec(contextID: context.id, kind: kind, name: derived,
                                   command: trimmedCommand.isEmpty ? nil : trimmedCommand, cwd: folder,
                                   agent: kind == .agent ? (agent ?? .claude) : nil,
                                   autoStart: autoStart, autoRestart: kind == .service || kind == .portForward ? autoRestart : false,
                                   port: Int(port))
            model.sheet = nil
            model.createSession(spec)
        }
    }
}

struct WorkContextEditor: View {
    @ObservedObject var model: AppModel
    var existing: WorkContext?
    @State private var name = ""
    @State private var color = "aurora"
    @State private var root = ""
    @State private var notes = ""
    @State private var startPrompt = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(existing == nil ? "New Context (Workspace)" : "Edit Context (Workspace)").font(.system(size: 16, weight: .semibold))
                Text("A context is a workspace of its own: its own sessions, services, agents and environment variables. Everything keeps running when you switch away.")
                    .font(.system(size: 12)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
            }
            FieldRow(label: "Name") {
                TextField("e.g. Feature work, Hotfix, Staging", text: $name).textFieldStyle(.roundedBorder).focused($nameFocused)
                    .autoID("context.name")
                    .onSubmit {
                        save()
                        model.sheet = nil
                    }
            }
            FieldRow(label: "Colour") {
                HStack(spacing: 8) {
                    ForEach(Tok.contextColors, id: \.tag) { item in
                        Circle().fill(item.color).frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: color == item.tag ? 2 : 0))
                            .onTapGesture { color = item.tag }
                            .accessibilityLabel(item.tag)
                    }
                    Spacer()
                }
            }
            FieldRow(label: "Folder", hint: "New sessions in this context start here.") { DirectoryField(path: $root, placeholder: "Optional") }
            FieldRow(label: "Start prompt", hint: "Typed for you when an agent in this context starts a new conversation. Leave empty for none.") {
                TextField("e.g. Read STATUS.md and say where things stand", text: $startPrompt, axis: .vertical).lineLimit(1...4)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12.5)).autoID("context.startPrompt")
            }
            FieldRow(label: "Environment", hint: "Give this context its own KUBECONFIG, DOCKER_CONTEXT or COMPOSE_PROJECT_NAME so its tools talk to a different cluster and containers.") {
                Button("Edit Environment Variables…") {
                    save()
                    model.openSettings(.environment)
                }
                Spacer()
            }
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(QuietButtonStyle())
                Button(existing == nil ? "Create Context" : "Save") {
                    save()
                    model.sheet = nil
                }
                .keyboardShortcut(.defaultAction).buttonStyle(PrimaryButtonStyle())
                .autoID("context.save")
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            if let context = existing {
                name = context.name
                color = context.colorTag
                root = context.rootDirectory ?? ""
                notes = context.notes
                startPrompt = context.startPrompt ?? ""
            }
            nameFocused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { nameFocused = true }
        }
    }

    func save() {
        let folder = root.isEmpty ? nil : (root as NSString).expandingTildeInPath
        if var context = existing {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            context.name = trimmed.isEmpty ? context.name : trimmed
            context.colorTag = color
            context.rootDirectory = folder
            let prompt = startPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            context.startPrompt = prompt.isEmpty ? nil : prompt
            model.putContext(context)
        } else {
            model.createContext(name: name, colorTag: color, rootDirectory: folder)
            let prompt = startPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty, var created = model.activeContext {
                created.startPrompt = prompt
                model.putContext(created)
            }
        }
    }
}

