import AppKit
import SplashdownCore
import SwiftUI

// MARK: - Search everywhere

struct SearchPalette: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var selection = 0
    @State private var outputHits: [OutputHit] = []
    @State private var items: [SearchItem] = []
    @State private var searchToken = 0

    var results: [SearchResult] {
        var pool = items
        for (index, hit) in outputHits.enumerated() {
            let name = model.workspace.session(hit.sessionID)?.name ?? "session"
            pool.append(SearchItem(id: "output:\(index)", category: .output, title: hit.text.trimmingCharacters(in: .whitespaces),
                                   subtitle: "Output · \(name)", symbol: "text.alignleft", target: .output(sessionID: hit.sessionID, row: hit.row)))
        }
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            // Nothing typed yet: the most useful things first.
            let recent = pool.filter { $0.category == .sessions || $0.category == .actions }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            let rest = pool.filter { $0.category != .sessions && $0.category != .actions && $0.category != .prompts }
            let prompts = pool.filter { $0.category == .prompts }.prefix(20)
            return SearchEngine.search("", in: recent + rest + prompts, category: model.searchCategory, limit: 50)
        }
        return SearchEngine.search(query, in: pool, category: model.searchCategory, limit: 60)
    }

    var body: some View {
        let list = results
        let _ = (model.visibleSearchTitles = list.prefix(10).map(\.item.title))
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Tok.text3)
                CommandField(text: $query, placeholder: "Search sessions, prompts, output, commands, settings…",
                             font: .systemFont(ofSize: 16)) { key in
                    switch key {
                    case .down: selection = min(selection + 1, max(0, results.count - 1))
                    case .up: selection = max(selection - 1, 0)
                    // Closing removes this field, so it happens after the key event has finished.
                    case .enter: DispatchQueue.main.async { activate(results, alternate: false) }
                    case .commandEnter: DispatchQueue.main.async { activate(results, alternate: true) }
                    case .escape: DispatchQueue.main.async { model.closeSearch() }
                    case .tab, .backTab:
                        let all = SearchCategory.allCases
                        let index = all.firstIndex(of: model.searchCategory) ?? 0
                        model.searchCategory = all[(index + (key == .backTab ? all.count - 1 : 1)) % all.count]
                    }
                    return true
                }
                .frame(height: 24)
                .autoID("search.field")
                if !query.isEmpty {
                    IconButton(symbol: "xmark.circle.fill", help: "Clear", size: 12) { query = "" }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)

            HStack(spacing: 4) {
                ForEach(SearchCategory.allCases, id: \.self) { category in
                    Button { model.searchCategory = category } label: {
                        Text(category.title)
                            .font(.system(size: 11.5, weight: model.searchCategory == category ? .semibold : .regular))
                            .foregroundStyle(model.searchCategory == category ? Tok.text : Tok.text2)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(model.searchCategory == category ? Tok.selected : Color.clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("⇥ next tab").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            Divider().overlay(Tok.stroke)

            if list.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "sparkle.magnifyingglass").font(.system(size: 22)).foregroundStyle(Tok.text3)
                    Text(query.isEmpty ? "Type to search" : "Nothing matches “\(query)”").font(.system(size: 13)).foregroundStyle(Tok.text2)
                }
                .frame(maxWidth: .infinity).frame(height: 140)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            // Rows are identified by position (the keyboard selection and scrolling are by
                            // position too); each row shows whatever result is at that position now.
                            ForEach(Array(list.enumerated()), id: \.offset) { index, result in
                                // A button rather than a tap gesture: gestures on content drawn over
                                // a terminal pane do not reliably receive the click.
                                Button {
                                    selection = index
                                    activate(list, alternate: NSEvent.modifierFlags.contains(.command))
                                } label: {
                                    SearchRow(result: result, selected: index == selection)
                                        .id(result.id) // a different result is a different row, never a stale one
                                }
                                .buttonStyle(.plain)
                                .id(index)
                                .autoID("search.row.\(index)")
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 400)
                    .onChange(of: selection) { _, value in proxy.scrollTo(value) }
                }
            }
            Divider().overlay(Tok.stroke)
            HStack(spacing: 14) {
                Text("↑↓ move").font(.system(size: 10.5))
                Text("↩ open").font(.system(size: 10.5))
                Text("⌘↩ paste prompt into current session").font(.system(size: 10.5))
                Spacer()
                Text("esc close").font(.system(size: 10.5))
            }
            .foregroundStyle(Tok.text3)
            .padding(.horizontal, 14)
            .frame(height: 28)
        }
        .frame(width: 680)
        .background(Tok.bg1)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Tok.stroke))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .onAppear { items = model.searchItems() }
        .onChange(of: query) { _, value in
            selection = 0
            searchOutput(value)
        }
        .onChange(of: model.searchCategory) { _, _ in selection = 0 }
        .onChange(of: model.prompts.count) { _, _ in items = model.searchItems() }
    }

    func activate(_ list: [SearchResult], alternate: Bool) {
        guard list.indices.contains(selection) else { return }
        let item = list[selection].item
        let text = query
        model.activate(item, alternate: alternate)
        if case .output(let sessionID, _) = item.target {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { model.controller(for: sessionID).find(text) }
        }
    }

    func searchOutput(_ text: String) {
        searchToken += 1
        let token = searchToken
        guard text.trimmingCharacters(in: .whitespaces).count >= 2 else {
            outputHits = []
            return
        }
        // Debounced so fast typing does not flood the service.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard token == searchToken else { return }
            model.client?.searchOutput(text, limit: 40) { hits in
                if token == searchToken { outputHits = hits }
            }
        }
    }
}

struct SearchRow: View {
    var result: SearchResult
    var selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: result.item.symbol)
                .font(.system(size: 12.5))
                .foregroundStyle(selected ? Tok.accent : Tok.text2)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                highlighted(result.item.title, positions: result.titlePositions, base: Tok.text, hit: Tok.accent)
                    .font(.system(size: 13, design: result.item.category == .output ? .monospaced : .default))
                    .lineLimit(1)
                if !result.item.subtitle.isEmpty {
                    Text(result.item.subtitle).font(.system(size: 11)).foregroundStyle(Tok.text3).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(result.item.category.title).font(.system(size: 10)).foregroundStyle(Tok.text3)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(selected ? Tok.selected : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
    }
}

// MARK: - Inbox

struct PanelHeader<Trailing: View>: View {
    var title: String
    var subtitle: String
    var close: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.toolbarHeight) private var height

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tok.text)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Tok.text3)
            }
            Spacer()
            trailing()
            IconButton(symbol: "xmark", help: "Close panel", size: 11, action: close)
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .background(WindowDragArea())
    }
}

extension EnvironmentValues {
    /// Height of the menu bar above the terminals, which panel headers line up with.
    @Entry var toolbarHeight: CGFloat = Tok.toolbarHeight
}

struct InboxView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let all = model.snapshot.sortedActions
        let blocking = all.filter { $0.kind.blocking }
        let review = all.filter { !$0.kind.blocking }
        VStack(spacing: 0) {
            PanelHeader(title: "Inbox",
                        subtitle: blocking.isEmpty ? "Nothing is waiting for you" : "\(blocking.count) waiting for you",
                        close: { model.toggle(.actions) }) {
                if !review.isEmpty {
                    Button("Clear reviewed") { model.clearReviewItems() }.buttonStyle(QuietButtonStyle()).autoID("actions.clear")
                }
            }
            Divider().overlay(Tok.stroke)
            if all.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal").font(.system(size: 30, weight: .light)).foregroundStyle(Tok.ok)
                    Text("All clear").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
                    Text("Questions and permission prompts from every agent, failed services and finished commands show up here.")
                        .font(.system(size: 12)).foregroundStyle(Tok.text2).multilineTextAlignment(.center).frame(maxWidth: 260)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if !blocking.isEmpty {
                            GroupLabel(text: "Needs you")
                            ForEach(blocking) { ActionCard(model: model, item: $0) }
                        }
                        if !review.isEmpty {
                            GroupLabel(text: "Finished")
                            ForEach(review) { ActionCard(model: model, item: $0) }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .background(Tok.bg1)
    }
}

struct GroupLabel: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(Tok.text3).padding(.top, 2)
    }
}

struct ActionCard: View {
    @ObservedObject var model: AppModel
    var item: ActionItem
    @State private var reply = ""
    @State private var peek = false
    @State private var screen: [String] = []
    @State private var timer: Timer?

    /// Nil shows all of it. What waits for an answer is never cut: the end of a command counts as much as its start,
    /// and the buttons come after it.
    static func detailLines(_ kind: ActionKind, peek: Bool) -> Int? {
        kind.blocking && kind != .failed ? nil : peek ? 20 : 4
    }

    var color: Color {
        switch item.kind {
        case .permission, .question, .auth: return Tok.warn
        case .failed: return Tok.bad
        case .finished: return Tok.ok
        default: return Tok.accent
        }
    }

    var symbol: String {
        switch item.kind {
        case .permission: return "hand.raised.fill"
        case .question: return "questionmark.bubble.fill"
        case .auth: return "person.badge.key.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .finished: return "checkmark.circle.fill"
        case .commandFinished: return "flag.checkered"
        case .notification: return "bell.fill"
        }
    }

    var body: some View {
        let session = model.workspace.session(item.sessionID)
        let context = model.workspace.context(session?.contextID)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(color)
                Text(session?.name ?? (item.sessionID.isEmpty ? "Notice" : "Session")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tok.text2).lineLimit(1)
                if let context, model.workspace.contexts.count > 1 {
                    Text(context.name).font(.system(size: 10)).foregroundStyle(Tok.contextColor(context.colorTag))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Tok.contextColor(context.colorTag).opacity(0.14)).clipShape(Capsule())
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text(TextUtil.relativeTime(item.createdAt)).font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                }
                IconButton(symbol: "xmark", help: "Dismiss", size: 9) { model.dismiss(item) }
                    .autoID("dismiss.\(session?.name ?? "notice")")
            }
            Text(item.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Tok.text)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Tok.text2)
                    .lineLimit(ActionCard.detailLines(item.kind, peek: peek))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Tok.bg0.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .textSelection(.enabled)
            }
            if peek {
                Text(screen.isEmpty ? " " : screen.joined(separator: "\n"))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Tok.text2)
                    .lineLimit(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(model.theme.background))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            if !item.options.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(item.options.enumerated()), id: \.offset) { index, option in
                        if index == 0 {
                            Button(option.label) { model.answer(item, option: option) }.buttonStyle(PrimaryButtonStyle())
                                .autoID("option.\(session?.name ?? "").\(index + 1)")
                        } else {
                            Button(option.label) { model.answer(item, option: option) }.buttonStyle(QuietButtonStyle())
                                .autoID("option.\(session?.name ?? "").\(index + 1)")
                        }
                    }
                }
            }
            if item.kind.blocking && item.kind != .failed || item.kind == .finished {
                HStack(spacing: 6) {
                    TextField(item.kind == .finished ? "Follow up…" : "Reply…", text: $reply)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Tok.bg0.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .onSubmit(send)
                        .autoID("reply.\(session?.name ?? "")")
                    IconButton(symbol: "arrow.up.circle.fill", help: "Send to the session", size: 15, action: send)
                }
            }
            if session != nil {
            HStack(spacing: 6) {
                Button("Open") { model.select(item.sessionID) }.buttonStyle(QuietButtonStyle()).autoID("open.\(session?.name ?? "")")
                Button(peek ? "Hide screen" : "Peek") { togglePeek() }.buttonStyle(QuietButtonStyle()).autoID("peek.\(session?.name ?? "")")
                Spacer()
            }
            }
        }
        .card(padding: 10)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3).padding(.vertical, 8)
        }
        .onDisappear { timer?.invalidate() }
        .autoID("action.\(item.kind.rawValue)")
    }

    func send() {
        model.reply(item, text: reply)
        reply = ""
    }

    func togglePeek() {
        peek.toggle()
        timer?.invalidate()
        guard peek else { return }
        let refresh = {
            model.client?.screenText(item.sessionID, lines: 14) { lines in
                var trimmed = lines
                while let last = trimmed.last, last.trimmingCharacters(in: .whitespaces).isEmpty { trimmed.removeLast() }
                screen = trimmed
            }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in DispatchQueue.main.async { refresh() } }
    }
}

/// Wraps children onto new lines when they run out of width.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Todos

struct TodoListView: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""
    @State private var onlyThisContext = false
    @State private var showDone = false
    @State private var editing: ID?
    @FocusState private var addFocused: Bool

    var body: some View {
        let contextID = model.activeContext?.id
        let scoped = model.workspace.todos.filter { !onlyThisContext || $0.contextID == contextID }
        let open = scoped.filter { !$0.done }.sorted { $0.priority > $1.priority }
        let done = scoped.filter { $0.done }.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        VStack(spacing: 0) {
            PanelHeader(title: "Todos", subtitle: open.isEmpty ? "Nothing open" : "\(open.count) open",
                        close: { model.toggle(.todos) }) {
                Picker("", selection: $onlyThisContext) {
                    Text("All").tag(false)
                    Text(model.activeContext?.name ?? "Context").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
            Divider().overlay(Tok.stroke)
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").font(.system(size: 15)).foregroundStyle(Tok.accent)
                TextField("Add a todo and press Return", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($addFocused)
                    .onSubmit {
                        if model.addTodo(draft, contextID: onlyThisContext ? contextID : nil) != nil { draft = "" }
                        addFocused = true
                    }
                    .autoID("todo.add")
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Tok.bg2)
            Divider().overlay(Tok.stroke)
            if open.isEmpty && done.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checklist").font(.system(size: 28, weight: .light)).foregroundStyle(Tok.text3)
                    Text("No todos yet").font(.system(size: 14, weight: .semibold)).foregroundStyle(Tok.text)
                    Text("Keep track of what to do next while your agents work. A todo can be handed to an agent as a prompt.")
                        .font(.system(size: 12)).foregroundStyle(Tok.text2).multilineTextAlignment(.center).frame(maxWidth: 260)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(open) { TodoRow(model: model, todo: $0, editing: $editing) }
                        if !done.isEmpty {
                            HStack {
                                Button {
                                    showDone.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: showDone ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                                        Text("Done · \(done.count)").font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundStyle(Tok.text3)
                                }
                                .buttonStyle(.plain)
                                .autoID("todo.showdone")
                                Spacer()
                                if showDone { Button("Clear done") { model.clearCompletedTodos() }.buttonStyle(QuietButtonStyle()).autoID("todo.cleardone") }
                            }
                            .padding(.top, 10).padding(.horizontal, 4)
                            if showDone { ForEach(done) { TodoRow(model: model, todo: $0, editing: $editing) } }
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(Tok.bg1)
        .onAppear { addFocused = true }
    }
}

struct TodoRow: View {
    @ObservedObject var model: AppModel
    var todo: TodoItem
    @Binding var editing: ID?
    @State private var title = ""
    @State private var notes = ""
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        let expanded = editing == todo.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Button { model.toggleTodo(todo.id) } label: {
                    Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(todo.done ? Tok.ok : (todo.priority == .high ? Tok.bad : Tok.text3))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(todo.done ? "Mark as not done" : "Mark as done")
                .autoID("todo.toggle.\(todo.title)")
                VStack(alignment: .leading, spacing: 3) {
                    if expanded {
                        TextField("Title", text: $title).textFieldStyle(.plain).font(.system(size: 13, weight: .medium))
                            .onSubmit(save)
                            .autoID("todo.title")
                    } else {
                        Text(todo.title).font(.system(size: 13)).strikethrough(todo.done)
                            .foregroundStyle(todo.done ? Tok.text3 : Tok.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !expanded {
                        HStack(spacing: 6) {
                            if todo.priority == .high { Pill(text: "High", color: Tok.bad) }
                            if let context = model.workspace.context(todo.contextID) { Pill(text: context.name, color: Tok.contextColor(context.colorTag)) }
                            if let session = todo.sessionID.flatMap({ model.workspace.session($0) }) {
                                Button { model.select(session.id) } label: { Pill(text: "↗ \(session.name)", color: Tok.accent) }.buttonStyle(.plain)
                            }
                            if !todo.notes.isEmpty { Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(Tok.text3) }
                        }
                    }
                }
                Spacer(minLength: 4)
                if hovering && !expanded {
                    IconButton(symbol: "trash", help: "Delete todo", size: 10) { model.deleteTodo(todo.id) }
                }
            }
            if expanded {
                TextField("Notes", text: $notes, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .lineLimit(2...6)
                    .padding(6)
                    .background(Tok.bg0.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                HStack(spacing: 6) {
                    Menu {
                        ForEach(TodoPriority.allCases.reversed(), id: \.self) { priority in
                            Button(priority.label) { update { $0.priority = priority } }
                        }
                    } label: { Text("Priority: \(todo.priority.label)").font(.system(size: 11.5)) }
                        .menuStyle(.borderlessButton).fixedSize()
                    Menu {
                        Button("All contexts") { update { $0.contextID = nil } }
                        ForEach(model.workspace.contexts) { context in Button(context.name) { update { $0.contextID = context.id } } }
                    } label: { Text(model.workspace.context(todo.contextID)?.name ?? "All contexts").font(.system(size: 11.5)) }
                        .menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                }
                HStack(spacing: 6) {
                    let agents = model.workspace.sessions.filter { $0.kind == .agent && model.runtime($0.id)?.runState == .running }
                    if agents.count == 1, let only = agents.first {
                        // One agent running: no need for a menu.
                        Button {
                            save()
                            model.sendTodoToSession(todo, sessionID: only.id)
                        } label: { Label("Hand to \(only.name)", systemImage: "sparkles").font(.system(size: 11.5)) }
                            .buttonStyle(QuietButtonStyle())
                            .autoID("todo.hand")
                    } else if !agents.isEmpty {
                        Menu {
                            ForEach(agents) { session in
                                Button(session.name) {
                                    save()
                                    model.sendTodoToSession(todo, sessionID: session.id)
                                }
                            }
                        } label: { Label("Send to agent", systemImage: "sparkles").font(.system(size: 11.5)) }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                    Spacer()
                    Button("Delete") { model.deleteTodo(todo.id) }.buttonStyle(QuietButtonStyle()).autoID("todo.delete")
                    Button("Done") { save() }.buttonStyle(PrimaryButtonStyle()).autoID("todo.save")
                }
            }
        }
        .padding(8)
        .background(expanded ? Tok.bg2 : (hovering ? Tok.hover : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: .top) { if dropTarget { Rectangle().fill(Tok.accent).frame(height: 2) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard !expanded else { return }
            title = todo.title
            notes = todo.notes
            editing = todo.id
        }
        .onDrag { NSItemProvider(object: todo.id as NSString) }
        .onDrop(of: [.text], isTargeted: $dropTarget) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                guard let id = value as? String else { return }
                DispatchQueue.main.async { model.moveTodo(id, before: todo.id) }
            }
            return true
        }
        .autoID("todo.row.\(todo.title)")
    }

    func update(_ change: (inout TodoItem) -> Void) {
        var copy = todo
        copy.title = title.trimmingCharacters(in: .whitespaces).isEmpty ? todo.title : title
        copy.notes = notes
        change(&copy)
        model.updateTodo(copy)
    }

    func save() {
        update { _ in }
        editing = nil
    }
}

// MARK: - Overview

struct OverviewView: View {
    @ObservedObject var model: AppModel
    @State private var allContexts = false
    @State private var screens: [ID: [String]] = [:]
    @State private var timer: Timer?

    var sessions: [SessionSpec] {
        if allContexts { return model.workspace.contexts.flatMap { model.orderedSessions(in: $0.id) } }
        return model.activeContext.map { model.orderedSessions(in: $0.id) } ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Overview").font(.system(size: 15, weight: .semibold)).foregroundStyle(Tok.text)
                Text("\(sessions.count) sessions").font(.system(size: 12)).foregroundStyle(Tok.text3)
                Spacer()
                Picker("", selection: $allContexts) {
                    Text(model.activeContext?.name ?? "Context").tag(false)
                    Text("All contexts").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                IconButton(symbol: "xmark", help: "Close overview (esc)") { model.showOverview = false }
            }
            .padding(.horizontal, 16).frame(height: 46)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 12)], spacing: 12) {
                    ForEach(sessions) { session in
                        Button { model.select(session.id) } label: {
                            OverviewCard(model: model, session: session, lines: screens[session.id] ?? [])
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
        .background(Tok.bg0)
        .onAppear {
            refresh()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in DispatchQueue.main.async { refresh() } }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
        .onChange(of: allContexts) { _, _ in refresh() }
        .onExitCommand { model.showOverview = false }
    }

    func refresh() {
        for session in sessions {
            model.client?.screenText(session.id, lines: 12) { lines in
                var trimmed = lines
                while let last = trimmed.last, last.trimmingCharacters(in: .whitespaces).isEmpty { trimmed.removeLast() }
                screens[session.id] = Array(trimmed.suffix(9))
            }
        }
    }
}

struct OverviewCard: View {
    @ObservedObject var model: AppModel
    var session: SessionSpec
    var lines: [String]
    @State private var hovering = false

    var body: some View {
        let rt = model.runtime(session.id)
        let blocking = model.actions(for: session.id).filter { $0.kind.blocking }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                StatusDot(model: model, session: session)
                Image(systemName: session.kind.symbol).font(.system(size: 11)).foregroundStyle(Tok.text3)
                Text(session.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                Spacer()
                if blocking > 0 { Pill(text: "Needs you", color: Tok.warn, filled: true) }
                else if let rt, rt.agentState != .none { Pill(text: rt.agentState.label, color: StatusDot.color(for: rt, spec: session)) }
            }
            .padding(.horizontal, 10).frame(height: 32)
            Text(lines.isEmpty ? " " : lines.joined(separator: "\n"))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color(model.theme.foreground).opacity(0.85))
                .lineLimit(9)
                .frame(maxWidth: .infinity, minHeight: 118, maxHeight: 118, alignment: .bottomLeading)
                .padding(8)
                .background(Color(model.theme.background))
            Text(SessionRow.subtitle(session, rt))
                .font(.system(size: 10.5)).foregroundStyle(Tok.text3).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 24, alignment: .leading)
        }
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(blocking > 0 ? Tok.warn.opacity(0.8) : (hovering ? Tok.accent.opacity(0.7) : Tok.stroke), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .autoID("overview.\(session.name)")
    }
}
