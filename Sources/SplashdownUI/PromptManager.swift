import AppKit
import SplashdownCore
import SwiftUI
import UniformTypeIdentifiers

/// A text field of the Prompt Manager that can be asked to take the keyboard.
enum PromptFocus: Hashable { case title, body, search }

// MARK: - Model

extension AppModel {
    // MARK: Showing

    public func togglePrompts() { showPrompts ? closePrompts() : openPrompts() }

    public func openPrompts(select id: ID? = nil) {
        if mainWindow?.firstResponder is SplashdownTerminalView { mainWindow?.makeFirstResponder(nil) }
        showOverview = false
        if let id, let prompt = library.prompt(id) {
            promptQuery = ""
            promptScope = prompt.deletedAt != nil ? .trash : .all
            selectedPromptID = id
        }
        showPrompts = true
        fixPromptSelection()
    }

    public func closePrompts() {
        guard showPrompts else { return }
        leavePrompts()
        focusTerminal()
    }

    /// Hides the manager without deciding where the keyboard goes next.
    func leavePrompts() {
        guard showPrompts else { return }
        if mainWindow?.firstResponder is NSText { mainWindow?.makeFirstResponder(nil) }
        showPrompts = false
        renamingPromptFolderID = nil
        draggingPromptID = nil
        draggingPromptFolderID = nil
        saveLibraryNow()
    }

    // MARK: Saving

    /// Changes the library and writes it to disk shortly after.
    func mutateLibrary(_ change: (inout PromptLibrary) -> Void) {
        var copy = library
        change(&copy)
        guard copy != library else { return }
        library = copy
        librarySaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveLibraryNow() }
        librarySaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    public func saveLibraryNow() {
        guard librarySaveWork != nil else { return }
        librarySaveWork?.cancel()
        librarySaveWork = nil
        do {
            try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
            try library.save(to: paths.promptLibraryFile)
        } catch {
            show("The prompts could not be saved: \(error.localizedDescription)", seconds: 6)
        }
    }

    // MARK: What is shown

    public var visiblePrompts: [SavedPrompt] { library.list(promptScope, sort: promptSort, query: promptQuery) }
    public var selectedPrompt: SavedPrompt? { library.prompt(selectedPromptID) }

    /// Keeps a prompt selected that is actually in the list.
    func fixPromptSelection() {
        let visible = visiblePrompts
        if let id = selectedPromptID, visible.contains(where: { $0.id == id }) { return }
        selectedPromptID = visible.first?.id
    }

    public func showPromptScope(_ scope: PromptScope) {
        if case .folder(let id) = scope, library.folder(id) == nil { return }
        promptScope = scope
        fixPromptSelection()
    }

    public func setPromptQuery(_ query: String) {
        promptQuery = query
        fixPromptSelection()
    }

    public func selectPrompt(offset: Int) {
        let visible = visiblePrompts
        guard !visible.isEmpty else { return }
        let index = visible.firstIndex { $0.id == selectedPromptID } ?? -1
        selectedPromptID = visible[min(visible.count - 1, max(0, index + offset))].id
    }

    // MARK: Folders

    @discardableResult
    public func addPromptFolder(name: String = "New Folder", parent: ID? = nil) -> PromptFolder {
        var created = PromptFolder(name: name)
        mutateLibrary { created = $0.addFolder(name: name, parentID: parent) }
        if let parent { collapsedPromptFolders.remove(parent) }
        return created
    }

    /// Makes a folder (inside the one being shown) and starts naming it.
    public func newPromptFolder(inside parent: ID? = nil) {
        let folder = addPromptFolder(parent: parent)
        promptScope = .folder(folder.id)
        fixPromptSelection()
        renamingPromptFolderID = folder.id
    }

    public func renamePromptFolder(_ id: ID, to name: String) {
        renamingPromptFolderID = nil
        mutateLibrary { $0.renameFolder(id, to: name) }
    }

    public func deletePromptFolder(_ id: ID) {
        let moved = library.count(in: .folder(id))
        let name = library.folder(id)?.name ?? ""
        if case .folder(let shown) = promptScope, shown == id || library.descendants(of: id).contains(shown) { promptScope = .all }
        mutateLibrary { $0.deleteFolder(id) }
        fixPromptSelection()
        show(moved == 0 ? "Deleted “\(name)”" : "Deleted “\(name)” — its \(moved) prompt\(moved == 1 ? " is" : "s are") in Recently Deleted")
    }

    public func togglePromptFolder(_ id: ID) {
        if collapsedPromptFolders.contains(id) { collapsedPromptFolders.remove(id) } else { collapsedPromptFolders.insert(id) }
    }

    /// A dragged prompt or folder is dropped on a folder (`nil`: on All Prompts, out of every folder).
    @discardableResult
    public func dropOnPromptFolder(_ target: ID?) -> Bool {
        defer {
            draggingPromptID = nil
            draggingPromptFolderID = nil
        }
        if let prompt = draggingPromptID, library.prompt(prompt) != nil {
            mutateLibrary { $0.movePrompt(prompt, to: target) }
            fixPromptSelection()
            return true
        }
        if let folder = draggingPromptFolderID {
            var moved = false
            mutateLibrary { moved = $0.moveFolder(folder, into: target) }
            if moved, let target { collapsedPromptFolders.remove(target) }
            return moved
        }
        return false
    }

    // MARK: Prompts

    @discardableResult
    public func addPrompt(title: String = "", body: String = "", folderID: ID? = nil) -> SavedPrompt {
        var created = SavedPrompt()
        mutateLibrary { created = $0.addPrompt(title: title, body: body, folderID: folderID) }
        return created
    }

    /// Starts a new prompt in the folder being shown and puts the cursor in its title.
    @discardableResult
    public func newPrompt() -> SavedPrompt {
        var folder: ID?
        if case .folder(let id) = promptScope { folder = id }
        if promptScope == .trash { promptScope = .all }
        promptQuery = ""
        let prompt = addPrompt(folderID: folder)
        selectedPromptID = prompt.id
        promptFocusRequest = .title
        return prompt
    }

    public func editPrompt(_ id: ID, title: String? = nil, body: String? = nil) {
        mutateLibrary { $0.edit(id, title: title, body: body) }
    }

    public func movePrompt(_ id: ID, to folder: ID?) {
        mutateLibrary { $0.movePrompt(id, to: folder) }
        fixPromptSelection()
    }

    public func duplicatePrompt(_ id: ID) {
        var copy: SavedPrompt?
        mutateLibrary { copy = $0.duplicate(id) }
        if let copy { selectedPromptID = copy.id }
        fixPromptSelection()
    }

    /// Moves a prompt to Recently Deleted and selects its neighbour.
    public func trashPrompt(_ id: ID) {
        let visible = visiblePrompts
        let index = visible.firstIndex { $0.id == id }
        mutateLibrary { $0.trash(id) }
        if selectedPromptID == id, let index {
            let rest = visible.filter { $0.id != id }
            selectedPromptID = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
        }
        fixPromptSelection()
    }

    public func restorePrompt(_ id: ID) {
        mutateLibrary { $0.restore(id) }
        fixPromptSelection()
    }

    public func deletePromptForever(_ id: ID) {
        mutateLibrary { $0.deleteForever(id) }
        fixPromptSelection()
    }

    public func emptyPromptTrash() {
        mutateLibrary { $0.emptyTrash() }
        fixPromptSelection()
    }

    public func copyPrompt(_ id: ID) {
        guard let prompt = library.prompt(id) else { return }
        NSPasteboard.general.clearContents()
        let text = library.composed(prompt.body)
        NSPasteboard.general.setString(text, forType: .string)
        // An empty prompt gets nothing added, so it is not said to have.
        show(text != prompt.body.trimmingCharacters(in: .newlines) ? "Prompt copied, with the “After each prompt” text" : "Prompt copied")
    }

    /// Sets the "After each prompt" text, or switches it on or off.
    public func setPromptFooter(_ text: String? = nil, on: Bool? = nil) {
        mutateLibrary { library in
            if let text {
                // Writing into an empty one switches it on: a switch left off from before would hide the new text.
                func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if blank(library.footer), !blank(text) { library.footerOn = true }
                library.footer = text
            }
            if let on { library.footerOn = on }
        }
    }

    /// Opens the sheet where the "After each prompt" text is written.
    func editPromptFooter() {
        if mainWindow?.firstResponder is NSText { mainWindow?.makeFirstResponder(nil) }
        sheet = .promptFooter
    }

    // MARK: Sending

    /// What a prompt's built-in variables stand for when it is sent to a session.
    func promptContext(for sessionID: ID) -> PromptContext {
        var values: [String: String] = ["clipboard": NSPasteboard.general.string(forType: .string) ?? ""]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        values["date"] = formatter.string(from: Date())
        if let session = workspace.session(sessionID) {
            values["session_name"] = session.name
            values["context"] = workspace.context(session.contextID)?.name
            values["realm"] = values["context"]
            values["cwd"] = folder(of: session).map { PathDisplay.short($0) }
            values["git_branch"] = runtime(sessionID)?.gitBranch
        }
        return PromptContext(values)
    }

    /// Types a prompt into a session. `submit` also presses Return; `reveal` shows the session afterwards.
    /// A prompt with variables asks for them first.
    public func sendPrompt(_ id: ID, to sessionID: ID, submit: Bool = false, reveal: Bool = false) {
        guard let prompt = library.prompt(id), workspace.session(sessionID) != nil else { return }
        if let problem = promptTargetProblem(sessionID) {
            show(problem)
            return
        }
        guard !prompt.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            show("This prompt is empty")
            return
        }
        let context = promptContext(for: sessionID)
        let text = library.composed(prompt.body)
        if PromptTemplate.questions(in: text, context: context).isEmpty {
            typePrompt(PromptTemplate.render(text, context: context), promptID: id, sessionID: sessionID, submit: submit, reveal: reveal)
        } else {
            if mainWindow?.firstResponder is NSText { mainWindow?.makeFirstResponder(nil) }
            sheet = .fillPrompt(prompt: id, session: sessionID, submit: submit, reveal: reveal)
        }
    }

    /// Why a prompt cannot be typed into a session now, or nil when it can.
    func promptTargetProblem(_ sessionID: ID) -> String? {
        guard let session = workspace.session(sessionID) else { return "That session no longer exists" }
        guard runtime(sessionID)?.runState == .running else { return "“\(session.name)” is not running — start it first" }
        return nil
    }

    func typePrompt(_ text: String, promptID: ID, sessionID: ID, submit: Bool, reveal: Bool) {
        // Checked again here: the session may have stopped or gone while the prompt's questions were open.
        // (Asking for its terminal first would make one for a session that no longer exists.)
        if let problem = promptTargetProblem(sessionID) {
            show(problem)
            return
        }
        let name = workspace.session(sessionID)?.name ?? "session"
        guard controller(for: sessionID).paste(text) else { return }
        // Return goes as a separate write, so the agent reads it as the key and not as pasted text.
        if submit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.sendText(sessionID, "\r") } }
        mutateLibrary { $0.noteUsed(promptID, in: name, submitted: submit) }
        if reveal { select(sessionID) }
        show(submit ? "Sent to “\(name)”" : (reveal ? "Typed into “\(name)” — Return sends it" : "Typed into “\(name)” — not sent yet"), seconds: 3.2)
    }

    /// The prompt being dragged is dropped on a session in the sidebar: it is typed there and that
    /// session is shown, with the keyboard in it. `payload` is the text the
    /// drop carried: it only counts as that prompt when it is the prompt's text, so a drag that ended
    /// somewhere else earlier cannot make a later drop of other text type an old prompt.
    @discardableResult
    public func dropPrompt(on sessionID: ID, payload: String?, submit: Bool) -> Bool {
        guard let id = draggingPromptID else { return false }
        draggingPromptID = nil
        guard let prompt = library.prompt(id), prompt.deletedAt == nil, prompt.body == payload else { return false }
        // The session it went to comes to the front with the keyboard in it, ready for Return or more typing.
        sendPrompt(id, to: sessionID, submit: submit, reveal: true)
        return true
    }
}

// MARK: - The manager

struct PromptManagerView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            // With little room the columns narrow, and below that the folders make way for the editor.
            let wide = geo.size.width >= 900
            let folders = geo.size.width >= 700
            let list: CGFloat = wide ? 286 : (folders ? 224 : 204)
            let tree: CGFloat = folders ? (wide ? 214 : 172) : 0
            HStack(spacing: 0) {
                if folders {
                    PromptFolderColumn(model: model).frame(width: tree)
                    Divider().overlay(Tok.stroke)
                }
                PromptListColumn(model: model).frame(width: list)
                Divider().overlay(Tok.stroke)
                PromptEditor(model: model, compact: geo.size.width - list - tree < 520)
                    .frame(width: max(120, geo.size.width - list - tree - 2))
                    .clipped()
            }
        }
        .background(Tok.bg0)
        .accessibilityLabel("Prompt Manager")
    }
}

// MARK: Folders

struct PromptFolderColumn: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Prompts").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
                Spacer()
                // Always at the top level: a folder inside another comes from that folder's own + or menu.
                IconButton(symbol: "folder.badge.plus", help: "New folder", size: 12.5) { model.newPromptFolder(inside: nil) }
                .autoID("prompts.newfolder")
            }
            .padding(.leading, 14).padding(.trailing, 8)
            .frame(height: 46)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    PromptScopeRow(model: model, scope: .all, title: "All Prompts", symbol: "tray.full", id: "all")
                    // Not a list of prompts but a setting for all of them, so it stands a little apart.
                    AfterEachPromptRow(model: model).padding(.top, 8)
                    GroupLabel(text: "Folders").padding(.leading, 8).padding(.top, 14).padding(.bottom, 4)
                    let rows = model.library.rows(collapsed: model.collapsedPromptFolders)
                    if rows.isEmpty {
                        Text("No folders yet. Folders can hold folders, as deep as you like.")
                            .font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                            .padding(.horizontal, 8).padding(.top, 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(rows) { row in PromptFolderRowView(model: model, row: row) }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            Divider().overlay(Tok.stroke)
            VStack(spacing: 1) {
                PromptScopeRow(model: model, scope: .trash, title: "Recently Deleted", symbol: "trash", id: "trash")
            }
            .padding(6)
        }
        .background(Tok.bg1)
    }
}

/// One of the fixed lists: All Prompts and Recently Deleted.
struct PromptScopeRow: View {
    @ObservedObject var model: AppModel
    var scope: PromptScope
    var title: String
    var symbol: String
    var id: String
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        let selected = model.promptScope == scope
        let count = model.library.count(in: scope)
        let accepts = scope == .all || scope == .trash
        Button { model.showPromptScope(scope) } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(selected ? Tok.accent : Tok.text2).frame(width: 16)
                Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).foregroundStyle(Tok.text).lineLimit(1)
                Spacer(minLength: 2)
                if count > 0 { Text("\(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Tok.text3) }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? Tok.selected : (hovering ? Tok.hover : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { if dropTarget, accepts { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.accent, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDrop(of: [UTType.text], isTargeted: $dropTarget) { providers in
            guard accepts else {
                PromptDrag.forget(model)
                return false
            }
            return PromptDrag.verify(providers, model) { ours in
                guard ours else { return }
                if scope == .trash {
                    guard let prompt = model.draggingPromptID else { return }
                    model.draggingPromptID = nil
                    model.trashPrompt(prompt)
                } else {
                    model.dropOnPromptFolder(nil)
                }
            }
        }
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .autoID("prompts.scope.\(id)")
    }
}

struct PromptFolderRowView: View {
    @ObservedObject var model: AppModel
    var row: PromptFolderRow
    @State private var hovering = false
    @State private var dropTarget = false
    @State private var draft = ""
    @FocusState private var renameFocused: Bool

    var body: some View {
        let folder = row.folder
        let selected = model.promptScope == .folder(folder.id)
        let collapsed = model.collapsedPromptFolders.contains(folder.id)
        let count = model.library.count(in: .folder(folder.id))
        HStack(spacing: 4) {
            Button { model.togglePromptFolder(folder.id) } label: {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold)).foregroundStyle(Tok.text3)
                    .frame(width: 14, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(row.hasChildren ? 1 : 0)
            .disabled(!row.hasChildren)
            .accessibilityLabel(collapsed ? "Show folders inside \(folder.name)" : "Hide folders inside \(folder.name)")
            .autoID("prompts.folder.toggle.\(folder.name)")
            Image(systemName: selected ? "folder.fill" : "folder").font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(selected ? Tok.accent : Tok.text2).frame(width: 16)
            if model.renamingPromptFolderID == folder.id {
                TextField("Folder name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .focused($renameFocused)
                    .onSubmit { model.renamePromptFolder(folder.id, to: draft) }
                    .onAppear {
                        draft = folder.name
                        renameFocused = true
                    }
                    .onChange(of: renameFocused) { _, focused in
                        if !focused, model.renamingPromptFolderID == folder.id { model.renamePromptFolder(folder.id, to: draft) }
                    }
                    .autoID("prompts.folder.rename")
            } else {
                Text(folder.name).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).foregroundStyle(Tok.text).lineLimit(1)
            }
            Spacer(minLength: 2)
            if hovering, model.renamingPromptFolderID != folder.id {
                IconButton(symbol: "plus", help: "New folder inside “\(folder.name)”", size: 9.5) { model.newPromptFolder(inside: folder.id) }
                    .frame(width: 20, height: 20)
            } else if count > 0 {
                Text("\(count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Tok.text3).padding(.trailing, 4)
            }
        }
        .padding(.leading, 2 + CGFloat(row.depth) * 14).padding(.trailing, 4)
        .frame(height: 28)
        .background(selected ? Tok.selected : (hovering ? Tok.hover : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay { if dropTarget { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.accent, lineWidth: 1.5) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.showPromptScope(.folder(folder.id)) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.renamingPromptFolderID = folder.id })
        .onDrag {
            model.draggingPromptID = nil
            model.draggingPromptFolderID = folder.id
            return NSItemProvider(object: folder.name as NSString)
        }
        .onDrop(of: [UTType.text], isTargeted: $dropTarget) { providers in
            PromptDrag.verify(providers, model) { ours in if ours { model.dropOnPromptFolder(folder.id) } }
        }
        .contextMenu {
            Button("New Prompt Here") {
                model.showPromptScope(.folder(folder.id))
                model.newPrompt()
            }
            Button("New Folder Inside") { model.newPromptFolder(inside: folder.id) }
            Divider()
            Button("Rename") { model.renamingPromptFolderID = folder.id }
            if folder.parentID != nil {
                Button("Move to Top Level") {
                    model.draggingPromptFolderID = folder.id
                    model.dropOnPromptFolder(nil)
                }
            }
            Divider()
            Button("Delete Folder", role: .destructive) { model.deletePromptFolder(folder.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Folder \(folder.name), \(count)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .autoID("prompts.folder.\(folder.name)")
    }
}

/// "After each prompt": the text that goes after every prompt. Click to write it; the switch turns it on or off.
struct AfterEachPromptRow: View {
    @ObservedObject var model: AppModel
    @State private var hovering = false

    var body: some View {
        let library = model.library
        let text = library.footer.trimmingCharacters(in: .whitespacesAndNewlines)
        let on = library.footerOn
        HStack(spacing: 6) {
            Button { model.editPromptFooter() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "text.append")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(on && !text.isEmpty ? Tok.accent : Tok.text2).frame(width: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("After each prompt").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tok.text).lineLimit(1)
                        Text(text.isEmpty ? "Click to write it" : text.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 10.5)).foregroundStyle(on && !text.isEmpty ? Tok.text2 : Tok.text3).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .autoID("prompts.footer")
            // Without a text nothing is added, so the switch shows off whatever is stored for later.
            Toggle("", isOn: Binding(get: { on && !text.isEmpty }, set: { model.setPromptFooter(on: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .disabled(text.isEmpty)
                .tip(text.isEmpty ? "Write the text first" : (on ? "On: added after every prompt. Click to switch off" : "Off: the text is kept but not added"))
                .autoID("prompts.footer.toggle")
        }
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 34)
        .background(model.sheet == .promptFooter ? Tok.selected : (hovering ? Tok.hover : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovering = $0 }
        .tip("Text added after every prompt you send, drop or copy")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("After each prompt, \(text.isEmpty ? "not set" : (on ? "on" : "off"))")
    }
}

/// The sheet where the "After each prompt" text is written; empty or switched off, nothing is added.
struct AfterEachPromptEditor: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        let text = Binding(get: { model.library.footer }, set: { model.setPromptFooter($0) })
        let empty = model.library.footer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Without a text nothing is added, so the switch shows off whatever is stored for later.
        let on = Binding(get: { model.library.footerOn && !empty }, set: { model.setPromptFooter(on: $0) })
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("After Each Prompt").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
                Spacer()
                if !empty {
                    Text(on.wrappedValue ? "On" : "Off").font(.system(size: 11)).foregroundStyle(on.wrappedValue ? Tok.accent : Tok.text3)
                }
                Toggle("", isOn: on).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .disabled(empty)
                    .tip(empty ? "Write the text first" : (on.wrappedValue ? "On: added after every prompt" : "Off: the text is kept but not added"))
                    .autoID("prompts.after.toggle")
            }
            Text("This text is added after every prompt you send, drop or copy, with a blank line before it. Switch it off to keep the text without adding it. Variables like {{git_branch}} work here too.")
                .font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
            TextField("Before you finish, review the code changes and make sure they are tested. When done, merge to main.", text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(3...8)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Tok.bg0.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused ? Tok.accent : Tok.stroke))
                .focused($focused)
                .accessibilityLabel("Text added after each prompt")
                .autoID("prompts.after.text")
            if model.library.addsFooter {
                VStack(alignment: .leading, spacing: 4) {
                    GroupLabel(text: "A prompt then reads")
                    Text(model.library.composed("<your prompt>"))
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tok.text2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Tok.bg0.opacity(0.7))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            HStack(spacing: 8) {
                if !model.library.footer.isEmpty {
                    Button("Clear") { model.setPromptFooter("") }.buttonStyle(QuietButtonStyle())
                        .tip("Removes the text")
                        .autoID("prompts.after.clear")
                }
                Spacer()
                Button("Done") { model.sheet = nil }.buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .autoID("prompts.after.done")
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { focused = true }
    }
}

// MARK: List

struct PromptListColumn: View {
    @ObservedObject var model: AppModel
    @FocusState private var searchFocused: Bool

    var title: String {
        switch model.promptScope {
        case .all: return "All Prompts"
        case .trash: return "Recently Deleted"
        case .folder(let id): return model.library.folder(id)?.name ?? "Folder"
        }
    }

    var body: some View {
        let prompts = model.visiblePrompts
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                    Text(prompts.count == 1 ? "1 prompt" : "\(prompts.count) prompts").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                }
                Spacer(minLength: 2)
                if model.promptScope == .trash {
                    if !prompts.isEmpty {
                        Button("Empty") { model.emptyPromptTrash() }.buttonStyle(QuietButtonStyle())
                            .tip("Delete these prompts for good")
                            .autoID("prompts.emptytrash")
                    }
                } else {
                    Menu {
                        ForEach(PromptSort.allCases, id: \.self) { sort in
                            Button { model.promptSort = sort } label: {
                                if model.promptSort == sort { Label(sort.label, systemImage: "checkmark") } else { Text(sort.label) }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Tok.text2)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .tip("Sort by: \(model.promptSort.label)")
                    .accessibilityLabel("Sort prompts")
                    IconButton(symbol: "square.and.pencil", help: "New prompt") { model.newPrompt() }
                        .autoID("prompts.new")
                }
            }
            .padding(.leading, 14).padding(.trailing, 8)
            .frame(height: 46)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Tok.text3)
                TextField("Search prompts", text: Binding(get: { model.promptQuery }, set: { model.setPromptQuery($0) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onSubmit { model.promptFocusRequest = .body }
                    .autoID("prompts.search")
                if !model.promptQuery.isEmpty {
                    IconButton(symbol: "xmark.circle.fill", help: "Clear search", size: 11) { model.setPromptQuery("") }
                        .frame(width: 20, height: 20)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider().overlay(Tok.stroke)

            if prompts.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(prompts) { prompt in PromptRow(model: model, prompt: prompt) }
                    }
                    .padding(6)
                }
            }
            if model.promptScope == .trash {
                Divider().overlay(Tok.stroke)
                Text("Deleted prompts are kept for \(PromptLibrary.trashDays) days.")
                    .font(.system(size: 11)).foregroundStyle(Tok.text3)
                    .frame(maxWidth: .infinity).frame(height: 28)
            }
        }
        .background(Tok.bg0)
        .onChange(of: model.promptFocusRequest) { _, request in
            guard request == .search else { return }
            searchFocused = true
            model.promptFocusRequest = nil
        }
    }

    @ViewBuilder var empty: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: model.promptQuery.isEmpty ? "text.quote" : "magnifyingglass").font(.system(size: 22, weight: .light)).foregroundStyle(Tok.text3)
            Text(emptyText).font(.system(size: 12)).foregroundStyle(Tok.text3).multilineTextAlignment(.center).padding(.horizontal, 18)
            if model.promptScope != .trash, model.promptQuery.isEmpty {
                Button("New Prompt") { model.newPrompt() }.buttonStyle(QuietButtonStyle()).autoID("prompts.new.empty")
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    var emptyText: String {
        if !model.promptQuery.isEmpty { return "Nothing matches “\(model.promptQuery)” here." }
        switch model.promptScope {
        case .all: return "No prompts yet."
        case .trash: return "Nothing deleted."
        case .folder: return "This folder is empty. Drag prompts here, or write a new one."
        }
    }
}

struct PromptRow: View {
    @ObservedObject var model: AppModel
    var prompt: SavedPrompt
    @State private var hovering = false

    var body: some View {
        let selected = model.selectedPromptID == prompt.id
        let variables = PromptTemplate.variables(in: prompt.body).filter { !PromptContext.builtIn.contains($0.name) }
        let folder: String = {
            if case .folder(let id) = model.promptScope, id == prompt.folderID { return "" }
            return model.library.folder(prompt.folderID)?.name ?? ""
        }()
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(prompt.displayTitle).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                Spacer(minLength: 4)
                if let use = prompt.lastUse { PromptUseLabel(use: use, long: false) }
            }
            Text(prompt.preview.isEmpty ? "Empty" : prompt.preview)
                .font(.system(size: 11.5)).foregroundStyle(Tok.text2).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if !folder.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "folder").font(.system(size: 9))
                        Text(folder).font(.system(size: 10.5)).lineLimit(1)
                    }
                    .foregroundStyle(Tok.text3)
                }
                if !variables.isEmpty {
                    Text(variables.count == 1 ? "1 variable" : "\(variables.count) variables").font(.system(size: 10.5)).foregroundStyle(Tok.violet)
                }
                if prompt.useCount > 0 { Text("used \(prompt.useCount)×").font(.system(size: 10.5)).foregroundStyle(Tok.text3) }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(selected ? Tok.selected : (hovering ? Tok.hover : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.selectedPromptID = prompt.id }
        .onDrag { PromptDrag.provider(model, prompt) }
        .contextMenu { PromptMenu(model: model, prompt: prompt) }
        .tip(prompt.deletedAt == nil ? "Drag onto a session in the sidebar to type it there and go to that session" : "")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(prompt.displayTitle + (prompt.lastUse.map { ", " + $0.long() } ?? ", not sent"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .autoID("prompts.row.\(prompt.displayTitle)")
    }
}

enum PromptDrag {
    /// Starts dragging a prompt. Inside Splashdown the drop targets know which prompt it is;
    /// dropped on another app it is simply the prompt's text.
    @MainActor static func provider(_ model: AppModel, _ prompt: SavedPrompt) -> NSItemProvider {
        model.draggingPromptFolderID = nil
        model.endSessionDrag()
        model.draggingPromptID = prompt.deletedAt == nil ? prompt.id : nil
        return NSItemProvider(object: prompt.body as NSString)
    }

    /// The text a drag that started in the Prompt Manager carries, if one did.
    @MainActor static func expectedPayload(_ model: AppModel) -> String? {
        if let id = model.draggingPromptID { return model.library.prompt(id)?.body }
        if let id = model.draggingPromptFolderID { return model.library.folders.first { $0.id == id }?.name }
        return nil
    }

    /// Forgets the drag that started in the Prompt Manager.
    @MainActor static func forget(_ model: AppModel) {
        model.draggingPromptID = nil
        model.draggingPromptFolderID = nil
    }

    /// Reads what was dropped and tells `then` whether it is the prompt or folder dragged from the
    /// Prompt Manager. A drag that ended outside Splashdown leaves its marker behind; text dragged in
    /// from elsewhere later must not be taken for it, so anything else forgets the marker.
    @MainActor static func verify(_ providers: [NSItemProvider], _ model: AppModel, then: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard let expected = expectedPayload(model), let provider = providers.first,
              provider.canLoadObject(ofClass: NSString.self) else {
            forget(model)
            return false
        }
        let prompt = model.draggingPromptID, folder = model.draggingPromptFolderID
        _ = provider.loadObject(ofClass: NSString.self) { value, _ in
            let text = value as? String
            DispatchQueue.main.async {
                // Another drag may have started meanwhile; this drop is only about the one it saw.
                guard model.draggingPromptID == prompt, model.draggingPromptFolderID == folder else { return then(false) }
                if text == expected { return then(true) }
                forget(model)
                then(false)
            }
        }
        return true
    }
}

/// The actions on a prompt, shared by the right-click menu and the editor's "more" menu.
struct PromptMenu: View {
    @ObservedObject var model: AppModel
    var prompt: SavedPrompt

    var body: some View {
        if prompt.deletedAt != nil {
            Button("Restore") { model.restorePrompt(prompt.id) }
            Button("Delete Forever", role: .destructive) { model.deletePromptForever(prompt.id) }
        } else {
            PromptSendMenu(model: model, prompt: prompt, submit: false, title: "Insert in")
            PromptSendMenu(model: model, prompt: prompt, submit: true, title: "Send to")
            Divider()
            Button("Duplicate") { model.duplicatePrompt(prompt.id) }
            Button("Copy Text") { model.copyPrompt(prompt.id) }
            Menu("Move to") {
                Button("No Folder") { model.movePrompt(prompt.id, to: nil) }
                ForEach(model.library.rows()) { row in
                    Button(String(repeating: "    ", count: row.depth) + row.folder.name) { model.movePrompt(prompt.id, to: row.folder.id) }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { model.trashPrompt(prompt.id) }
        }
    }
}

/// A menu of every running session, by context.
struct PromptSendMenu: View {
    @ObservedObject var model: AppModel
    var prompt: SavedPrompt
    var submit: Bool
    var title: String

    var body: some View {
        Menu(title) {
            ForEach(model.workspace.contexts) { context in
                let sessions = model.orderedSessions(in: context.id).filter { model.runtime($0.id)?.runState == .running }
                if !sessions.isEmpty {
                    Section(context.name) {
                        ForEach(sessions) { session in
                            Button(session.name) { model.sendPrompt(prompt.id, to: session.id, submit: submit) }
                        }
                    }
                }
            }
        }
    }
}

/// "Sent 13:45" and the like: when a prompt last went to a session. Amber once its text has changed since.
struct PromptUseLabel: View {
    var use: PromptUse
    var long: Bool

    var body: some View {
        // Redrawn every minute so "13:45" turns into "yesterday 13:45" without anything else happening.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            HStack(spacing: 3) {
                Image(systemName: use.editedSince ? "pencil.line" : (use.submitted ? "paperplane.fill" : "arrow.right.to.line"))
                    .font(.system(size: long ? 9.5 : 8.5, weight: .semibold))
                Text(long ? use.long(now: timeline.date) : use.short(now: timeline.date))
                    .font(.system(size: long ? 11 : 10.5)).monospacedDigit().lineLimit(1)
            }
            .foregroundStyle(use.editedSince ? Tok.warn : (use.submitted ? Tok.ok : Tok.text2))
            .fixedSize()
        }
        .tip(use.explanation)
        .accessibilityLabel(use.long())
    }
}

// MARK: Editor

struct PromptEditor: View {
    @ObservedObject var model: AppModel
    /// Little room: labels shorten to icons.
    var compact = false
    @FocusState private var focus: PromptFocus?
    @State private var showHelp = false

    var body: some View {
        VStack(spacing: 0) {
            if let prompt = model.selectedPrompt {
                editor(prompt)
            } else {
                HStack {
                    Spacer()
                    IconButton(symbol: "xmark", help: "Close the Prompt Manager (esc)") { model.closePrompts() }.autoID("prompts.close")
                }
                .padding(.horizontal, 10).frame(height: 46)
                PromptWelcome(model: model)
            }
        }
        .background(Tok.bg0)
        .onChange(of: model.promptFocusRequest) { _, request in apply(request) }
        .onAppear { apply(model.promptFocusRequest) }
    }

    func apply(_ request: PromptFocus?) {
        guard let request, request != .search else { return }
        // The field for a prompt made a moment ago is not on screen until the next pass.
        DispatchQueue.main.async {
            focus = request
            model.promptFocusRequest = nil
        }
    }

    @ViewBuilder func editor(_ prompt: SavedPrompt) -> some View {
        let deleted = prompt.deletedAt != nil
        HStack(spacing: 4) {
            Menu {
                Button("No Folder") { model.movePrompt(prompt.id, to: nil) }
                ForEach(model.library.rows()) { row in
                    Button(String(repeating: "    ", count: row.depth) + row.folder.name) { model.movePrompt(prompt.id, to: row.folder.id) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: deleted ? "trash" : "folder").font(.system(size: 10.5))
                    Text(deleted ? "Recently Deleted" : (prompt.folderID == nil ? "No folder"
                        : (compact ? model.library.folder(prompt.folderID)?.name ?? "" : model.library.path(of: prompt.folderID))))
                        .font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: compact ? 90 : 320, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(Tok.text2)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .disabled(deleted)
            .tip("Move to another folder")
            Spacer(minLength: 4)
            if deleted {
                Button("Restore") { model.restorePrompt(prompt.id) }.buttonStyle(QuietButtonStyle()).autoID("prompt.restore")
                Button("Delete Forever") { model.deletePromptForever(prompt.id) }.buttonStyle(QuietButtonStyle()).autoID("prompt.deleteforever")
            } else {
                IconButton(symbol: model.dictation?.target == .prompt(prompt.id) ? "mic.fill" : "mic",
                           help: "Dictate: speak, and your words go in where the cursor is, or at the end" + model.keyTip("toggle_dictation"), size: 12) {
                    if model.dictation?.target == .prompt(prompt.id) { model.cancelDictation() } else { model.startDictation(.prompt(prompt.id)) }
                }
                .autoID("prompt.dictate")
                IconButton(symbol: "plus.square.on.square", help: "Duplicate", size: 12) { model.duplicatePrompt(prompt.id) }.autoID("prompt.duplicate")
                if !compact {
                    IconButton(symbol: "doc.on.doc", help: "Copy the text", size: 12) { model.copyPrompt(prompt.id) }.autoID("prompt.copy")
                }
                IconButton(symbol: "trash", help: "Delete (kept in Recently Deleted for \(PromptLibrary.trashDays) days)", size: 12) {
                    model.trashPrompt(prompt.id)
                }
                .autoID("prompt.delete")
            }
            Rectangle().fill(Tok.stroke).frame(width: 1, height: 16).padding(.horizontal, 4)
            IconButton(symbol: "xmark", help: "Close the Prompt Manager (esc)") { model.closePrompts() }.autoID("prompts.close")
        }
        .padding(.leading, compact ? 12 : 18).padding(.trailing, compact ? 4 : 10)
        .frame(height: 46)

        HStack(alignment: .firstTextBaseline, spacing: 10) {
            TextField("Title", text: Binding(get: { model.library.prompt(prompt.id)?.title ?? "" }, set: { model.editPrompt(prompt.id, title: $0) }))
                .textFieldStyle(.plain)
                .font(.system(size: compact ? 16 : 20, weight: .semibold))
                .foregroundStyle(Tok.text)
                .focused($focus, equals: .title)
                .onSubmit { focus = .body }
                .disabled(deleted)
                .autoID("prompt.title")
            // Whether this prompt has gone to a session, and when: the short form where room is tight.
            if let use = prompt.lastUse {
                PromptUseLabel(use: use, long: !compact).autoID("prompt.sent")
            } else {
                Text("Not sent yet").font(.system(size: 11)).foregroundStyle(Tok.text3).lineLimit(1).fixedSize()
                    .tip("This prompt has not been typed into or sent to any session.")
                    .autoID("prompt.sent")
            }
        }
        .padding(.horizontal, compact ? 14 : 20)
        .padding(.bottom, 6)

        ZStack(alignment: .topLeading) {
            TextEditor(text: Binding(get: { model.library.prompt(prompt.id)?.body ?? "" }, set: { model.editPrompt(prompt.id, body: $0) }))
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(Tok.text)
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .body)
                .disabled(deleted)
                .accessibilityLabel("Prompt text")
                .autoID("prompt.body")
            if prompt.body.isEmpty {
                Text("Write the prompt here.\n\nPut {{name}} where something should be filled in each time you send it.")
                    .font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Tok.text3)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, compact ? 9 : 15)
        .id(prompt.id)

        if let state = model.dictation, state.target == .prompt(prompt.id) { PromptDictationRow(model: model, state: state) }
        if showHelp { PromptVariableHelp(compact: compact) }
        Divider().overlay(Tok.stroke)
        PromptFooter(model: model, prompt: prompt, compact: compact, showHelp: $showHelp)
    }
}

/// Explains the variables a prompt can use.
struct PromptVariableHelp: View {
    static let rows: [(String, String)] = [
        ("{{name}}", "asked for when you send the prompt"),
        ("{{name=main}}", "asked for, with a suggestion already filled in"),
        ("{{depth:short|thorough}}", "a choice between fixed answers"),
        ("{{clipboard}}", "what is on the clipboard"),
        ("{{cwd}}  {{git_branch}}", "the folder and branch of the session it goes to"),
        ("{{session_name}}  {{context}}  {{date}}", "the session, its context, today's date"),
    ]

    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(PromptVariableHelp.rows, id: \.0) { row in
                let name = Text(row.0).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tok.violet)
                let meaning = Text(row.1).font(.system(size: 11.5)).foregroundStyle(Tok.text2)
                if compact {
                    VStack(alignment: .leading, spacing: 1) {
                        name.lineLimit(1)
                        meaning.fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        name.frame(width: 250, alignment: .leading)
                        meaning
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, compact ? 14 : 20).padding(.vertical, 12)
        .background(Tok.bg1)
        .overlay(alignment: .top) { Rectangle().fill(Tok.stroke).frame(height: 1) }
        .transition(.opacity)
    }
}

struct PromptFooter: View {
    @ObservedObject var model: AppModel
    var prompt: SavedPrompt
    var compact = false
    @Binding var showHelp: Bool

    var body: some View {
        let variables = PromptTemplate.variables(in: prompt.body)
        let words = prompt.body.split(whereSeparator: { $0.isWhitespace }).count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IconButton(symbol: showHelp ? "curlybraces.square.fill" : "curlybraces.square", help: "Variables: what {{name}} does", size: 13) { showHelp.toggle() }
                    .autoID("prompt.variables")
                if variables.isEmpty {
                    Text("No variables").font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                } else {
                    FlowLayout(spacing: 4) {
                        ForEach(variables) { variable in
                            Pill(text: variable.name, color: PromptContext.builtIn.contains(variable.name) ? Tok.text2 : Tok.violet)
                                .tip(PromptContext.builtIn.contains(variable.name) ? "Filled in by itself" : "You are asked for this when sending")
                        }
                    }
                }
                Spacer(minLength: 6)
                if model.library.addsFooter, !prompt.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "text.append").font(.system(size: 11, weight: .medium)).foregroundStyle(Tok.accent)
                        .tip("The “After each prompt” text is added when this prompt is sent, dropped or copied")
                        .autoID("prompt.aftertext")
                }
                Text(compact ? "~\(PromptTemplate.approximateTokens(prompt.body)) tokens"
                     : "\(words) word\(words == 1 ? "" : "s") · about \(PromptTemplate.approximateTokens(prompt.body)) tokens")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Tok.text3).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Tok.bg1)
    }
}

/// Shown when no prompt is selected.
struct PromptWelcome: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "text.quote").font(.system(size: 34, weight: .light)).foregroundStyle(Tok.aurora)
            VStack(spacing: 6) {
                Text("Your prompts, ready to drop").font(.system(size: 17, weight: .semibold)).foregroundStyle(Tok.text)
                Text("Keep the prompts you reuse in folders. Drag one onto a session in the sidebar and it is typed there, ready for you to send.")
                    .font(.system(size: 12.5)).foregroundStyle(Tok.text2).multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            if model.promptScope != .trash {
                Button("New Prompt") { model.newPrompt() }.buttonStyle(PrimaryButtonStyle()).autoID("prompts.new.welcome")
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }
}

// MARK: - Filling in variables

/// Asks for a prompt's variables, then types it into the session.
struct PromptFillSheet: View {
    @ObservedObject var model: AppModel
    var promptID: ID
    var sessionID: ID
    var submit: Bool
    var reveal: Bool
    @State private var values: [String: String] = [:]
    @State private var loaded = false
    @FocusState private var focused: String?

    var body: some View {
        let prompt = model.library.prompt(promptID)
        let session = model.workspace.session(sessionID)
        let context = model.promptContext(for: sessionID)
        let text = model.library.composed(prompt?.body ?? "")
        let questions = PromptTemplate.questions(in: text, context: context)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(prompt?.displayTitle ?? "Prompt").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                Text("Goes to “\(session?.name ?? "session")”").font(.system(size: 12)).foregroundStyle(Tok.text2)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(questions) { question in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(question.name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tok.text2)
                        if question.options.isEmpty {
                            TextField(question.defaultValue.isEmpty ? "" : question.defaultValue, text: binding(question.name), axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .lineLimit(1...5)
                                .focused($focused, equals: question.name)
                                .onSubmit { finish(submit: submit) }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(Tok.bg0.opacity(0.7))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused == question.name ? Tok.accent : Tok.stroke))
                                .autoID("fill.field.\(question.name)")
                        } else {
                            FlowLayout(spacing: 6) {
                                ForEach(question.options, id: \.self) { option in
                                    let chosen = (values[question.name] ?? question.defaultValue) == option
                                    Button { values[question.name] = option } label: {
                                        Text(option).font(.system(size: 12, weight: chosen ? .semibold : .medium))
                                            .foregroundStyle(chosen ? Tok.onAccent : Tok.text)
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(chosen ? Tok.accent : Tok.bg3)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(chosen ? .isSelected : [])
                                    .autoID("fill.option.\(question.name).\(option)")
                                }
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                GroupLabel(text: "What will be typed")
                ScrollView {
                    Text(PromptTemplate.render(text, values: values.filter { !$0.value.isEmpty }, context: context))
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tok.text2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 130)
                .background(Tok.bg0.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.sheet = nil }.buttonStyle(QuietButtonStyle()).autoID("fill.cancel")
                if submit {
                    Button("Insert Only") { finish(submit: false) }.buttonStyle(QuietButtonStyle()).autoID("fill.insert")
                    Button("Insert and Send") { finish(submit: true) }.buttonStyle(PrimaryButtonStyle()).autoID("fill.send")
                } else {
                    Button("Insert and Send") { finish(submit: true) }.buttonStyle(QuietButtonStyle()).autoID("fill.send")
                    Button("Insert") { finish(submit: false) }.buttonStyle(PrimaryButtonStyle()).autoID("fill.insert")
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            for question in questions {
                let remembered = model.lastPromptValues[question.name]
                if question.options.isEmpty {
                    values[question.name] = remembered ?? question.defaultValue
                } else {
                    values[question.name] = remembered.flatMap { question.options.contains($0) ? $0 : nil } ?? question.defaultValue
                }
            }
            focused = questions.first { $0.options.isEmpty }?.name
        }
    }

    func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    func finish(submit: Bool) {
        guard let prompt = model.library.prompt(promptID) else {
            model.sheet = nil
            return
        }
        for (name, value) in values where !value.isEmpty { model.lastPromptValues[name] = value }
        let text = PromptTemplate.render(model.library.composed(prompt.body), values: values, context: model.promptContext(for: sessionID))
        model.sheet = nil
        model.typePrompt(text, promptID: promptID, sessionID: sessionID, submit: submit, reveal: reveal)
    }
}
