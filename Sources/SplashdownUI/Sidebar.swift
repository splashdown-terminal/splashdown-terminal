import AppKit
import SplashdownCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @ObservedObject var model: AppModel
    /// The menu bar's height (taller with two rows), so the sidebar's top bar ends level with it.
    @Environment(\.toolbarHeight) private var toolbarHeight

    var body: some View {
        VStack(spacing: 0) {
            // Room for the window's traffic lights.
            HStack {
                Spacer()
                IconButton(symbol: "sidebar.left", help: "Hide sidebar" + model.keyTip("toggle_sidebar")) { model.sidebarVisible = false }
                    .autoID("sidebar.hide")
            }
            .padding(.trailing, 8)
            .frame(height: toolbarHeight)
            .background(WindowDragArea())

            WorkContextSwitcher(model: model)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            ArrangeBar(model: model)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if let context = model.activeContext {
                        let ordered = model.orderedSessions(in: context.id)
                        if model.settings.sidebarArrange == .recent {
                            ForEach(ordered) { session in
                                SessionRow(model: model, state: SessionRowState(model, session,
                                           number: ordered.firstIndex { $0.id == session.id }.map { $0 + 1 }))
                            }
                        } else if model.settings.sidebarArrange == .folder {
                            let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                            ForEach(Array(model.folderGroups(in: context.id).enumerated()), id: \.offset) { _, group in
                                FolderHeader(model: model, group: group)
                                ForEach(group.ids.compactMap { byID[$0] }) { session in
                                    SessionRow(model: model, state: SessionRowState(model, session,
                                               number: ordered.firstIndex { $0.id == session.id }.map { $0 + 1 },
                                               indent: CGFloat(group.depth) * 10))
                                }
                            }
                        } else {
                            ForEach(SessionKind.allCases, id: \.self) { kind in
                                let sessions = model.sessions(of: kind, in: context.id)
                                if !sessions.isEmpty {
                                    SectionHeader(model: model, kind: kind, count: sessions.count)
                                    ForEach(sessions) { session in
                                        SessionRow(model: model, state: SessionRowState(model, session,
                                                   number: ordered.firstIndex { $0.id == session.id }.map { $0 + 1 }))
                                    }
                                }
                            }
                        }
                        if ordered.isEmpty {
                            Text("No sessions yet")
                                .font(.system(size: 12)).foregroundStyle(Tok.text3)
                                .padding(.horizontal, 14).padding(.top, 12)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            Divider().overlay(Tok.stroke)
            if model.settings.sidebarGit { RepoSection(model: model) }
            NewSessionBar(model: model)
        }
        .background(Tok.bg1)
    }
}

/// Chooses how the sidebar groups sessions: by the folder they work in, or by what they are.
struct ArrangeBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            choice(.folder, symbol: "folder", title: "By folder", help: "Arrange by folder: sessions grouped by the folder structure they work in")
            choice(.type, symbol: "square.stack.3d.up", title: "By type", help: "Arrange by type: agents, services, port forwards, tools, shells")
            choice(.recent, symbol: "clock", title: "Recent", help: "Most recent first: a session moves to the top when its state changes (an agent finishes or waits for you, a command ends, a session exits), not on every line of output")
        }
        .padding(2)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke))
    }

    func choice(_ arrange: SidebarArrange, symbol: String, title: String, help: String) -> some View {
        let active = model.settings.sidebarArrange == arrange
        return Button { model.setArrange(arrange) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                Text(title).font(.system(size: 11.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Tok.text : Tok.text2)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .background(active ? Tok.selected : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(help)
        .accessibilityLabel("Arrange \(title.lowercased())")
        .accessibilityAddTraits(active ? .isSelected : [])
        .autoID("arrange.\(arrange.rawValue)")
    }
}

/// A folder heading in the sidebar when sessions are arranged by folder.
struct FolderHeader: View {
    @ObservedObject var model: AppModel
    var group: FolderGroup
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: group.path == nil ? "questionmark.folder" : "folder").font(.system(size: 10, weight: .medium)).foregroundStyle(Tok.text3)
            if model.settings.sessionProjectIcon { ProjectIconView(model: model, directory: group.ids.isEmpty ? nil : group.path, size: 13) }
            Text(group.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Tok.text2).lineLimit(1).truncationMode(.head)
            if group.ids.count > 1 { Text("\(group.ids.count)").font(.system(size: 10, weight: .medium)).foregroundStyle(Tok.text3.opacity(0.7)) }
            Spacer(minLength: 2)
            if hovering, let path = group.path {
                IconButton(symbol: "plus", help: "New shell in \(PathDisplay.short(path))", size: 10) { model.newShell(in: path) }
            }
        }
        .padding(.leading, 8 + CGFloat(group.depth) * 10).padding(.trailing, 2)
        .frame(height: 26)
        .padding(.top, group.depth == 0 ? 6 : 0)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .tip(group.path.map { PathDisplay.short($0) } ?? "Sessions whose folder is not known yet")
        .accessibilityLabel("Folder \(group.label)")
        .autoID("folder.\(group.label)")
    }
}

struct WorkContextSwitcher: View {
    @ObservedObject var model: AppModel
    @State private var hovering = false

    var body: some View {
        let context = model.activeContext
        let open = model.dropdown == .contexts
        let elsewhere = model.workspace.contexts.filter { $0.id != context?.id }.map { model.attentionCount(context: $0.id) }.reduce(0, +)
        Button { model.dropdown = open ? nil : .contexts } label: {
            HStack(spacing: 8) {
                WorkContextBadge(context: context, size: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(context?.name ?? "Context").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                    Text("Context (Workspace)").font(.system(size: 10)).foregroundStyle(Tok.text3)
                }
                Spacer(minLength: 4)
                if elsewhere > 0 {
                    Pill(text: "\(elsewhere)", color: Tok.warn, filled: true)
                        .tip("\(elsewhere) session\(elsewhere == 1 ? "" : "s") waiting in other contexts")
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tok.text3)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(hovering || open ? Tok.hover : Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Tok.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .tip("Switch context — a workspace with its own sessions, services and environment")
        .accessibilityLabel("Context (Workspace): \(context?.name ?? "")")
        .autoID("context.switcher")
    }
}

/// The list behind the context switcher: switch, create, edit, delete.
struct WorkContextMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let context = model.activeContext
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.workspace.contexts.enumerated()), id: \.element.id) { index, item in
                let count = model.attentionCount(context: item.id)
                MenuRow(id: "context.row.\(item.name)", action: {
                    model.dropdown = nil
                    model.switchContext(item.id)
                }) {
                    WorkContextBadge(context: item, size: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.name).font(.system(size: 13, weight: item.id == context?.id ? .semibold : .regular)).foregroundStyle(Tok.text).lineLimit(1)
                        Text(model.workspace.sessions(in: item.id).count == 1 ? "1 session" : "\(model.workspace.sessions(in: item.id).count) sessions").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                    }
                    Spacer(minLength: 8)
                    if count > 0 { Pill(text: "\(count) waiting", color: Tok.warn, filled: true) }
                    if item.id == context?.id { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Tok.accent) }
                    if index < 9 { Text(model.keyLabel("goto_context:\(index + 1)")).font(.system(size: 10.5)).foregroundStyle(Tok.text3) }
                }
            }
            Divider().padding(.vertical, 4)
            MenuRow(id: "context.new", action: { model.dropdown = nil; model.sheet = .context(nil) }) {
                Image(systemName: "plus").frame(width: 18).foregroundStyle(Tok.text2)
                Text("New Context…").font(.system(size: 13)).foregroundStyle(Tok.text)
                Spacer()
                Text(model.keyLabel("new_context")).font(.system(size: 10.5)).foregroundStyle(Tok.text3)
            }
            Divider().padding(.vertical, 4)
            MenuRow(id: "context.edit", action: { model.dropdown = nil; model.sheet = .context(context?.id) }) {
                Image(systemName: "pencil").frame(width: 18).foregroundStyle(Tok.text2)
                Text("Edit “\(context?.name ?? "")”…").font(.system(size: 13)).foregroundStyle(Tok.text)
                Spacer()
            }
            if model.workspace.contexts.count > 1 {
                MenuRow(id: "context.delete", action: { model.dropdown = nil; if let id = context?.id { model.sheet = .confirmDeleteContext(id) } }) {
                    Image(systemName: "trash").frame(width: 18).foregroundStyle(Tok.bad)
                    Text("Delete “\(context?.name ?? "")”…").font(.system(size: 13)).foregroundStyle(Tok.bad)
                    Spacer()
                }
            }
        }
        .padding(6)
        .frame(width: 300)
    }
}

struct WorkContextBadge: View {
    var context: WorkContext?
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(Tok.contextColor(context?.colorTag))
            .frame(width: size, height: size)
            .overlay(Text(String((context?.name ?? "?").prefix(1)).uppercased())
                .font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(Color.black.opacity(0.75)))
    }
}

/// A row in a popover menu.
struct MenuRow<Content: View>: View {
    var id = ""
    var action: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { content() }
                .padding(.horizontal, 8)
                .frame(minHeight: 32)
                .background(hovering ? Tok.selected : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .autoID(id.isEmpty ? "menu.row" : id)
    }
}

struct SectionHeader: View {
    @ObservedObject var model: AppModel
    var kind: SessionKind
    var count: Int
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Text(kind.title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(Tok.text3)
            Text("\(count)").font(.system(size: 10, weight: .medium)).foregroundStyle(Tok.text3.opacity(0.7))
            Spacer()
            if kind == .service || kind == .portForward {
                let ids = model.sessions(of: kind).map(\.id)
                let anyRunning = ids.contains { model.runtime($0)?.runState == .running }
                if hovering {
                    IconButton(symbol: anyRunning ? "stop.fill" : "play.fill", help: anyRunning ? "Stop all \(kind.title.lowercased())" : "Start all \(kind.title.lowercased())", size: 9) {
                        for id in ids { anyRunning ? model.stop(id) : model.restart(id) }
                    }
                }
            }
            if hovering {
                IconButton(symbol: "plus", help: "New \(kind.singular.lowercased())", size: 10) {
                    switch kind {
                    case .shell: model.newShell()
                    case .agent: model.newAgent(.claude)
                    default: model.sheet = .newSession(kind, nil)
                    }
                }
            }
        }
        .padding(.leading, 8).padding(.trailing, 2)
        .frame(height: 26)
        .padding(.top, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Everything a session row shows, worked out by the sidebar: a row whose state is the same as last
/// time is not evaluated again when something elsewhere in the model changed.
struct SessionRowState: Equatable {
    struct ContextChoice: Equatable {
        var id: ID
        var name: String
    }

    var session: SessionSpec
    var number: Int?
    /// The shortcut that goes to the session, as shown at the end of the row.
    var keyLabel: String
    var indent: CGFloat
    /// Without what no row shows: the time of the last output, which moves with every byte, token
    /// use, which moves with every answer, and the process's id, title, size and progress.
    var runtime: SessionRuntime?
    var selected: Bool
    var visible: Bool
    var actions: [ActionItem]
    var style: SessionRowStyle
    var kindIcon: Bool
    /// The project's icon is shown, and the folder it is looked up for.
    var projectIcon: Bool
    var folder: String?
    var renaming: Bool
    /// The contexts the session can be moved to.
    var otherContexts: [ContextChoice]

    @MainActor init(_ model: AppModel, _ session: SessionSpec, number: Int?, indent: CGFloat = 0) {
        self.session = session
        self.number = number
        keyLabel = number.map { model.keyLabel("goto_session:\($0)") } ?? ""
        self.indent = indent
        var rt = model.runtime(session.id)
        rt?.lastActivity = .distantPast
        rt?.usage = nil
        rt?.pid = 0
        rt?.title = ""
        rt?.restartCount = 0
        rt?.progress = nil
        rt?.cols = nil
        rt?.rows = nil
        rt?.restored = false
        runtime = rt
        selected = model.focusedSessionID == session.id
        visible = model.activeContext?.layout?.contains(session.id) == true
        actions = model.actions(for: session.id)
        style = model.settings.sessionRowStyle
        kindIcon = model.settings.sessionKindIcon
        projectIcon = model.settings.sessionProjectIcon && model.settings.sidebarArrange != .folder
        folder = projectIcon ? model.folder(of: session) : nil
        renaming = model.renamingSessionID == session.id
        otherContexts = model.workspace.contexts.count > 1
            ? model.workspace.contexts.filter { $0.id != session.contextID }.map { ContextChoice(id: $0.id, name: $0.name) }
            : []
    }
}

/// SwiftUI compares the old and the new row with `==` and skips the body of a row whose state is
/// unchanged. Do not also wrap the row in `.equatable()`: inside the lazy list that left rows
/// with their old state (the selected row and the numbers did not follow in By type and Recent).
struct SessionRow: View, Equatable {
    /// Not observed: the row draws from `state`, and the sidebar makes a new one when the model changes.
    let model: AppModel
    var state: SessionRowState
    var session: SessionSpec { state.session }
    var number: Int? { state.number }
    var indent: CGFloat { state.indent }
    @State private var hovering = false
    @State private var draft = ""
    @State private var dropTarget = false
    @FocusState private var renameFocused: Bool

    nonisolated static func == (a: SessionRow, b: SessionRow) -> Bool { a.state == b.state }

    /// A prompt, not a session, is being dragged. Read when the row's own drop state changes, so live.
    var promptDrag: Bool { model.showPrompts && model.draggingPromptID != nil }

    /// The agent's name, for tooltips ("Claude Code"), nil for a shell or a service.
    var agentName: String? { StatusDot.agent(state.runtime, spec: session).map { model.agents.name(of: $0) } }

    var body: some View {
        let rt = state.runtime
        let selected = state.selected
        let visible = state.visible
        let actions = state.actions
        let blocking = actions.filter { $0.kind.blocking }.count
        let style = state.style
        let footline = style == .standard && SessionFootline.shows(rt?.gitBranch, rt)
        let _ = AutomationRegistry.shared.enabled
            ? AutomationRegistry.shared.noteDrawn(session.id, ["selected": "\(selected)", "number": number.map(String.init) ?? ""]) : ()
        HStack(spacing: 6) {
            if state.kindIcon { SessionKindIcon(session: session) }
            StatusDot(model: model, session: session, activity: true)
                .tip(SessionTips.status(session, rt, agent: agentName), more: SessionActivity(rt).detail)
            // Under a folder heading the heading already carries the project's icon.
            if state.projectIcon {
                ProjectIconView(model: model, directory: state.folder)
                    .tip(state.folder.map { "Project: " + PathDisplay.leaf($0) } ?? "", more: state.folder.map { PathDisplay.short($0) })
            }
            VStack(alignment: .leading, spacing: 1) {
                if state.renaming {
                    TextField("Name", text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .focused($renameFocused)
                        .onSubmit { model.rename(session.id, to: draft) }
                        .onExitCommand {
                            model.renamingSessionID = nil
                            model.focusTerminal()
                        }
                        .onAppear {
                            draft = session.name
                            renameFocused = true
                        }
                        .onChange(of: renameFocused) { _, focused in
                            if !focused, model.renamingSessionID == session.id { model.rename(session.id, to: draft) }
                        }
                } else {
                    HStack(spacing: 5) {
                        Text(session.name)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected || visible ? Tok.text : Tok.text.opacity(0.86))
                            .lineLimit(1)
                            .tip(SessionTips.name(session, rt, agent: agentName), more: SessionTips.nameMore)
                        if let mode = rt?.agentMode, rt?.runState == .running { ModeIcon(mode: mode) }
                        if let cpu = rt?.cpu, rt?.runState == .running {
                            Text("\(cpu) % CPU")
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(cpu >= 100 ? Tok.warn : Tok.text3)
                                .lineLimit(1)
                                .fixedSize()
                                .tip("What the programs in this session use together, in percent of one core")
                        }
                    }
                }
                if style != .compact {
                    Text(SessionRow.subtitle(session, rt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(rt?.agentState == .waiting ? Tok.warn : Tok.text3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .tip(SessionTips.subtitle(session, rt), more: SessionTips.subtitleMore(session, rt))
                }
                if footline { SessionFootline(branch: rt?.gitBranch, ahead: rt?.gitAhead, behind: rt?.gitBehind, runtime: rt) }
            }
            Spacer(minLength: 2)
            if hovering && !state.renaming {
                IconButton(symbol: "xmark", help: "Close session", size: 9.5) { model.requestClose(session.id) }
            } else if blocking > 0 {
                Pill(text: "\(blocking)", color: Tok.warn, filled: true)
                    .tip("\(blocking) question\(blocking == 1 ? "" : "s") waiting for your answer here",
                         more: "Go to the session to answer, or open the Inbox, which lists everything that needs you.")
            } else if rt?.unread == true || !actions.isEmpty {
                Circle().fill(Tok.accent).frame(width: 7, height: 7).padding(.trailing, 5)
                    .tip(actions.isEmpty ? "New since you last looked" : "\(actions.count) thing\(actions.count == 1 ? "" : "s") for you here",
                         more: actions.isEmpty ? "The session printed something while you were elsewhere." : actions.map(\.title).joined(separator: "\n"))
            } else if let number, number <= 9 {
                Text(state.keyLabel).font(.system(size: 10)).foregroundStyle(Tok.text3.opacity(0.7)).padding(.trailing, 3)
                    .tip("Press \(state.keyLabel) to go to this session", more: "The first nine sessions in the sidebar have a shortcut each, in the order shown.")
            }
        }
        .padding(.leading, 6 + indent).padding(.trailing, 4)
        .frame(height: SessionRow.height(style, footline: footline))
        .background(selected ? Tok.selected : (hovering ? Tok.hover : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: .leading) {
            if let tag = session.colorTag {
                RoundedRectangle(cornerRadius: 1.5).fill(Tok.contextColor(tag)).frame(width: 3, height: 22).offset(x: -1)
            }
        }
        .overlay(alignment: .top) {
            if dropTarget, !promptDrag { Rectangle().fill(Tok.accent).frame(height: 2) }
        }
        .overlay(alignment: .trailing) {
            // A prompt from the Prompt Manager is over this session.
            if dropTarget, promptDrag {
                Pill(text: NSEvent.modifierFlags.contains(.option) ? "Send" : "Insert", color: Tok.accent, filled: true).padding(.trailing, 6)
            }
        }
        .overlay {
            if dropTarget, promptDrag { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.accent, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Select at once on the first click; a second click also starts renaming.
        .onTapGesture { model.select(session.id) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.renamingSessionID = session.id })
        .onDrag {
            // Onto another row it reorders the sidebar; in Multi, onto a pane it is placed there.
            model.beginSessionDrag(session.id)
            return NSItemProvider(object: session.id as NSString)
        }
        .onDrop(of: [UTType.text], isTargeted: $dropTarget) { providers in
            // A prompt dragged from the Prompt Manager is typed into this session; Option also sends it.
            // Whether it really is that prompt is decided by what the drop carries (see `dropPrompt`).
            let asPrompt = promptDrag
            let submit = NSEvent.modifierFlags.contains(.option)
            guard let provider = providers.first else {
                PromptDrag.forget(model)
                return false
            }
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                let text = value as? String
                DispatchQueue.main.async {
                    if asPrompt, model.dropPrompt(on: session.id, payload: text, submit: submit) { return }
                    PromptDrag.forget(model)
                    model.endSessionDrag()
                    // In Recent the order is the sessions' own, so a drag does not rearrange them.
                    if let id = text, model.settings.sidebarArrange != .recent { model.reorder(id, before: session.id) }
                }
            }
            return true
        }
        .contextMenu { menu(rt) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.name), \(StatusDot.describe(rt, spec: session))")
        .autoID("session.\(session.name)")
    }

    @ViewBuilder func menu(_ rt: SessionRuntime?) -> some View {
        Button("Rename") { model.renamingSessionID = session.id }
        Button("Edit…") { model.sheet = .editSession(session.id) }
        Divider()
        Button("Open in Split Right") { openInSplit(.horizontal) }
        Button("Open in Split Down") { openInSplit(.vertical) }
        Divider()
        if rt?.runState == .running {
            Button("Restart") { model.restart(session.id) }
            Button("Stop") { model.stop(session.id) }
        } else {
            Button("Start") { model.restart(session.id) }
        }
        if !state.otherContexts.isEmpty {
            Menu("Move to Context") {
                ForEach(state.otherContexts, id: \.id) { context in
                    Button(context.name) { model.move(session.id, toContext: context.id) }
                }
            }
        }
        Menu("Colour") {
            Button("None") { setColor(nil) }
            ForEach(Tok.contextColors, id: \.tag) { item in
                Button(item.tag.capitalized) { setColor(item.tag) }
            }
        }
        if let cwd = rt?.cwd {
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cwd, forType: .string)
            }
            Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: cwd) }
        }
        Divider()
        Button("Add Todo for This Session") {
            model.panel = .todos
            model.addTodo("Follow up: \(session.name)", contextID: session.contextID, sessionID: session.id)
        }
        Divider()
        Button("Close Session", role: .destructive) { model.requestClose(session.id) }
    }

    func setColor(_ tag: String?) {
        var spec = session
        spec.colorTag = tag
        model.updateSession(spec)
    }

    func openInSplit(_ axis: SplitAxis) {
        guard var context = model.workspace.context(session.contextID), let layout = context.layout,
              let focused = model.focusedSessionID, focused != session.id else {
            model.select(session.id)
            return
        }
        context.layout = (layout.removing(session.id) ?? layout).splitting(focused, with: session.id, axis: axis)
        context.focusedSessionID = session.id
        model.putContext(context)
        model.showSplits()
        model.focusTerminal()
    }

    static func height(_ style: SessionRowStyle, footline: Bool) -> CGFloat {
        switch style {
        case .compact: return 26
        case .medium: return 38
        case .standard: return footline ? 52 : 38
        }
    }

    /// One line that says what is going on in the session right now.
    static func subtitle(_ session: SessionSpec, _ rt: SessionRuntime?) -> String {
        guard let rt else { return "Stopped" }
        switch rt.runState {
        case .starting: return "Starting…"
        case .stopped: return "Stopped"
        case .exited: return "Exited (\(rt.exitCode ?? 0)) — Return restarts"
        case .running: break
        }
        var parts: [String] = []
        if rt.agentState != .none {
            // Working, idle and finished are on the third line ("thinking 2m", "idle 5m") and in the
            // activity symbol; only what the agent asks, and an error, are said here.
            switch rt.agentState {
            case .waiting: parts.append(rt.agentMessage.isEmpty ? "Needs you" : rt.agentMessage)
            case .error: parts.append("Error" + (rt.agentMessage.isEmpty ? "" : " · \(rt.agentMessage)"))
            default: break
            }
            if let cwd = rt.cwd { parts.append(PathDisplay.leaf(cwd)) }
            return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
        }
        switch session.kind {
        case .service, .portForward:
            if let port = session.port ?? rt.detectedPort {
                parts.append(":\(port) " + (rt.portOpen == true ? "up" : (rt.portOpen == false ? "not answering" : "…")))
            }
            if let command = session.command { parts.append(command) }
        default:
            if rt.commandRunning, !rt.lastCommand.isEmpty {
                parts.append(rt.lastCommand)
            } else if !rt.foregroundProcess.isEmpty, session.command != nil {
                parts.append(rt.foregroundProcess)
            }
            if let cwd = rt.cwd { parts.append(PathDisplay.leaf(cwd)) }
        }
        return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
    }
}

/// The tooltips of the parts of a session row. Kept apart from the view so they can be tested.
enum SessionTips {
    /// On the activity mark: what runs and what it is doing.
    static func status(_ session: SessionSpec, _ rt: SessionRuntime?, agent: String?) -> String {
        let what = agent ?? session.kind.singular
        let state = StatusDot.describe(rt, spec: session)
        return "\(what): " + state.prefix(1).lowercased() + state.dropFirst()
    }

    /// On the name.
    static func name(_ session: SessionSpec, _ rt: SessionRuntime?, agent: String?) -> String {
        let what = agent.map { "\($0) agent" } ?? session.kind.singular.lowercased()
        return "\(session.name) — \(what)"
    }

    static let nameMore = "Click to show it, double-click to rename, drag to move it. Right-click for more."

    /// On the second line, which says in a few words what is going on.
    static func subtitle(_ session: SessionSpec, _ rt: SessionRuntime?) -> String {
        guard let rt else { return "Stopped" }
        switch rt.runState {
        case .starting: return "Starting…"
        case .stopped: return "Stopped"
        case .exited: return rt.exitCode.map { "Ended with exit code \($0)" } ?? "Ended"
        case .running: break
        }
        if rt.agentState == .waiting { return "Needs you" + (rt.agentMessage.isEmpty ? "" : ": \(rt.agentMessage)") }
        if rt.agentState == .error { return "Error" + (rt.agentMessage.isEmpty ? "" : ": \(rt.agentMessage)") }
        if rt.agentState == .none, rt.commandRunning, !rt.lastCommand.isEmpty { return "Running: \(rt.lastCommand)" }
        if let port = session.port ?? rt.detectedPort, session.kind == .service || session.kind == .portForward {
            return "Port \(port): " + (rt.portOpen == true ? "answering" : (rt.portOpen == false ? "not answering" : "being checked"))
        }
        return rt.cwd.map { "In " + PathDisplay.short($0) } ?? "Ready"
    }

    static func subtitleMore(_ session: SessionSpec, _ rt: SessionRuntime?) -> String? {
        guard let rt, rt.runState == .running else {
            return rt?.runState == .exited ? "Press Return in the session, or right-click ▸ Start, to run it again." : "Right-click ▸ Start to run it."
        }
        var lines: [String] = []
        if let cwd = rt.cwd { lines.append("Folder: " + PathDisplay.short(cwd)) }
        if let command = session.command, !command.isEmpty { lines.append("Command: " + command) }
        if rt.agentState == .none, !rt.commandRunning, !rt.lastCommand.isEmpty { lines.append("Last command: " + rt.lastCommand) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// On the branch of the third line.
    static func branch(_ branch: String, ahead: Int, behind: Int) -> String { "Branch \(branch)" }

    static func branchMore(_ branch: String, ahead: Int, behind: Int) -> String {
        var lines = ["The git branch checked out in this session's folder."]
        lines.append(SessionFootline.isMain(branch) ? "It is the main branch." : "Not the main branch, so it is shown in colour.")
        if ahead > 0 { lines.append("\(ahead) commit\(ahead == 1 ? "" : "s") not pushed yet.") }
        if behind > 0 { lines.append("\(behind) commit\(behind == 1 ? "" : "s") on the remote not pulled yet.") }
        return lines.joined(separator: " ")
    }

    /// On "thinking 12s", "idle 7m": what the time counts, without the time, which moves.
    static func elapsed(_ rt: SessionRuntime?) -> (String, String) {
        switch rt?.agentState {
        case .working?: return ("Thinking", "How long the agent has been working on your prompt.")
        case .waiting?: return ("Waiting for you", "How long the agent has been waiting for your answer.")
        case .idle?, .done?, .error?: return ("Idle", "How long since the agent finished. It waits for your next prompt.")
        default: return ("Running", "How long the command has been running.")
        }
    }
}

/// What a session is (shell, agent, service, port forward, tool), at the start of its row. Which
/// agent it is the status mark beside it already says.
struct SessionKindIcon: View {
    var session: SessionSpec

    var body: some View {
        Image(systemName: session.kind.symbol).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.text3)
            .frame(width: 14, height: 14)
            .tip(session.kind.singular)
            .accessibilityLabel(session.kind.singular)
    }
}

struct NewSessionBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.newShell() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text("Shell").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Tok.text)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Tok.bg3)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .tip("New shell" + model.keyTip("new_shell"))
            .autoID("new.shell")

            Button { model.dropdown = model.dropdown == .newSession ? nil : .newSession } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold))
                    Text("New…").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Tok.text)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Tok.bg3)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .tip("New agent, service, port forward or tool" + model.keyTip("new_session"))
            .autoID("new.menu")
        }
        .padding(8)
    }
}

/// The list behind the New… button: agents and long-running sessions.
struct NewSessionMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            GroupLabel(text: "AI agents").padding(.horizontal, 8).padding(.top, 4)
            let catalog = model.agents
            ForEach(catalog.kinds, id: \.self) { agent in
                MenuRow(id: "new.agent.\(agent.rawValue)", action: { model.dropdown = nil; model.newAgent(agent) }) {
                    AgentMark(agent: agent, definition: catalog.definition(agent)).frame(width: 18)
                    Text(catalog.name(of: agent)).font(.system(size: 13)).foregroundStyle(Tok.text)
                    Spacer()
                    Text(model.keyLabel("new_agent:\(agent.rawValue)")).font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                }
            }
            GroupLabel(text: "Long-running").padding(.horizontal, 8).padding(.top, 8)
            ForEach([SessionKind.service, .portForward, .tool], id: \.self) { kind in
                MenuRow(id: "new.kind.\(kind.rawValue)", action: { model.dropdown = nil; model.sheet = .newSession(kind, nil) }) {
                    Image(systemName: kind.symbol).frame(width: 18).foregroundStyle(Tok.text2)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(kind.singular)…").font(.system(size: 13)).foregroundStyle(Tok.text)
                        Text(kind == .service ? "npm run dev, docker compose up" : kind == .portForward ? "kubectl port-forward, ssh -L" : "k9s, lazygit, htop")
                            .font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                    }
                    Spacer()
                }
            }
        }
        .padding(6)
        .frame(width: 260)
    }
}
