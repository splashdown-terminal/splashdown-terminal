import AppKit
import SplashdownCore
import SwiftUI

// The compact view of a Claude session: the conversation as text to read (what was asked, what was
// answered, one line for the work in between) above a strip of the real terminal, where typing,
// questions and everything else go on exactly as before. The default view is the terminal alone.

/// Reads a session's conversation from Claude Code's transcript file and keeps up with it.
@MainActor
final class ConversationFollower: ObservableObject {
    @Published private(set) var turns: [ConversationTurn] = []

    /// The reader lives on the reading queue; only that queue touches it.
    private final class Box: @unchecked Sendable {
        var reader = ConversationReader()
    }

    /// Concurrent, so one long conversation being read from its start does not hold up the others;
    /// a follower never has two reads of its own going (`reading`).
    private static let queue = DispatchQueue(label: "splashdown.conversation", qos: .userInitiated, attributes: .concurrent)
    private var box = Box()
    private var path: String?
    /// Reading goes on only while a pane shows the conversation.
    private var following = false
    private var viewers = 0
    private var timer: Timer?
    private var reading = false
    private var generation = 0
    static let interval: TimeInterval = AppDelegate.testMode ? 0.15 : 0.5

    /// The file to read, or nil to stop reading. What was read of a file is kept while it stays the same file.
    func follow(_ newPath: String?) {
        following = newPath != nil
        if let newPath, newPath != path {
            path = newPath
            generation += 1
            box = Box()
            reading = false
            if !turns.isEmpty { turns = [] }
        }
        update()
    }

    func appeared() {
        viewers += 1
        update()
    }

    func disappeared() {
        viewers = max(0, viewers - 1)
        update()
    }

    func close() {
        viewers = 0
        following = false
        update()
    }

    private func update() {
        let wanted = following && viewers > 0 && path != nil
        if wanted, timer == nil {
            let timer = Timer(timeInterval: ConversationFollower.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
            // Also while a menu is open or the window is being resized.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            read()
        } else if !wanted, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    private func read() {
        guard !reading, let path else { return }
        reading = true
        let box = box, generation = generation
        ConversationFollower.queue.async {
            let changed = box.reader.scan(path: path)
            let turns = changed ? box.reader.turns : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.generation else { return }
                self.reading = false
                if let turns { self.turns = turns }
            }
        }
    }
}

extension AppModel {
    /// A Claude Code is running in the session and has said where it keeps the conversation.
    func canShowCompact(_ sessionID: ID) -> Bool {
        guard let runtime = runtime(sessionID), runtime.agentState != .none else { return false }
        return runtime.transcriptPath?.isEmpty == false
    }

    /// The Compact | Default switch is shown: Claude Code runs in the session. From the moment it is
    /// seen, as the bar under the session is, so the terminal changes size once and not twice.
    func showsViewSwitch(_ sessionID: ID) -> Bool {
        guard let runtime = runtime(sessionID), runtime.agentState != .none else { return false }
        return runtime.detectedAgent == .claude
    }

    /// The conversation file to show in the compact view, when the session is to be shown that way.
    func compactPath(_ sessionID: ID) -> String? {
        settings.agentCompactView && canShowCompact(sessionID) ? runtime(sessionID)?.transcriptPath : nil
    }

    func conversation(for sessionID: ID) -> ConversationFollower {
        if let existing = conversations[sessionID] { return existing }
        let follower = ConversationFollower()
        conversations[sessionID] = follower
        return follower
    }

    func setCompactView(_ on: Bool) {
        updateSettings { $0.agentCompactView = on }
        focusTerminal()
    }

    func toggleCompactView() {
        setCompactView(!settings.agentCompactView)
        show(settings.agentCompactView ? "Compact view: the conversation, without the clutter" : "Default view: the terminal as Claude Code draws it")
    }
}

/// What a pane shows of its session: the terminal, and in the compact view the conversation above it.
struct SessionBody: View {
    @ObservedObject var model: AppModel
    @ObservedObject var follower: ConversationFollower
    var sessionID: ID

    /// Below this height a pane has no room for both; it shows the terminal.
    static let minHeight: CGFloat = 340
    static let minTerminal: CGFloat = 170
    static let minConversation: CGFloat = 140

    /// The terminal under the conversation: the height it has (`strip`, what the program in it is told)
    /// and how much of its foot shows (`visible`).
    ///
    /// Left alone the strip is what Claude Code's prompt and some lines above it need, and only the
    /// prompt and the line under it show: the output above is what the conversation already says.
    /// Once the line between the two was dragged, the share chosen shows. A question from Claude (a
    /// permission, a choice) is drawn in the terminal and gets most of the pane while it waits; so
    /// does a screen with no prompt on it get all of the strip.
    static func terminal(total: CGFloat, share: Double?, waiting: Bool, prompt: Prompt?, padding: CGFloat) -> (strip: CGFloat, visible: CGFloat) {
        let most = max(minVisible, total - minConversation)
        var strip = min(max(total * 0.3, 200), 300)
        var visible = strip
        if let share {
            visible = total * share
        } else if let prompt {
            // The rows end a little above the foot of the view (what is left over of a row), hence the margin.
            visible = max(prompt.rowHeight * 3, CGFloat(prompt.rows) * prompt.rowHeight + prompt.rowHeight * 0.5 + padding)
        }
        if waiting { visible = max(visible, total * 0.6) }
        visible = max(minVisible, min(visible, most))
        // The terminal is never smaller than what shows of it, and not smaller than it is when left alone
        // either: a few rows are too few for Claude Code to draw in.
        strip = min(max(strip, visible), max(most, minTerminal))
        return (strip, min(visible, strip))
    }

    static let minVisible: CGFloat = 56

    /// Whether the pane has a row of its own for the Compact | Default switch. A pane with a header
    /// (panes side by side) has the switch there.
    var switchRow = true
    /// Claude Code's prompt as last seen at the foot of the terminal: its rows, and the height of one.
    @State private var prompt: Prompt?

    struct Prompt: Equatable {
        var rows: Int
        var rowHeight: CGFloat
    }

    static let switchRowHeight: CGFloat = 26

    var body: some View {
        let path = model.compactPath(sessionID)
        let runtime = model.runtime(sessionID)
        let waiting = runtime?.agentState == .waiting || runtime?.awaitingInput == true
        let padding = CGFloat(model.settings.windowPadding)
        let background = NSColor(model.theme.background, alpha: model.settings.backgroundOpacity)
        VStack(spacing: 0) {
            // The switch belongs to the session, so it is in the session's own pane, top right: not
            // among the window's buttons, and not on top of the text either.
            if switchRow, model.showsViewSwitch(sessionID) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ViewModePicker(model: model, sessionID: sessionID, labels: true, scope: "")
                }
                .padding(.trailing, 10)
                .frame(height: SessionBody.switchRowHeight)
                .frame(maxWidth: .infinity)
                .background(path != nil && !follower.turns.isEmpty ? Tok.bg1 : Color(nsColor: background))
                .autoID("view.row")
            }
            GeometryReader { geo in
                let total = geo.size.height
                let compact = path != nil && !follower.turns.isEmpty && total >= SessionBody.minHeight
                let (strip, visible) = SessionBody.terminal(total: total, share: model.compactTerminalShare, waiting: waiting,
                                                            prompt: prompt, padding: padding)
                VStack(spacing: 0) {
                    if compact {
                        ConversationView(turns: follower.turns, fontSize: CGFloat(model.settings.fontSize),
                                         state: runtime?.agentState ?? .none)
                            .equatable()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.focusPane(sessionID)
                                model.focusTerminal()
                            }
                        // While Claude waits the terminal has the room it needs; there is nothing to drag.
                        CompactDivider(total: total, share: Double(visible / max(1, total)), fixed: waiting,
                                       reset: { model.compactTerminalShare = nil }) { model.compactTerminalShare = $0 }
                    }
                    TerminalHost(controller: model.controller(for: sessionID), padding: padding, background: background,
                                 fullHeight: compact ? strip : nil)
                        .frame(height: compact ? visible : nil)
                        .autoID("terminal.pane")
                }
                .task(id: compact) {
                    // What is at the foot of the terminal changes with every key; looked at a few times a second.
                    let controller = model.controller(for: sessionID)
                    defer { controller.promptRowsShown = nil }
                    guard compact else { prompt = nil; return }
                    // Taken on only when seen twice running: a look in the middle of a redraw finds the
                    // prompt half drawn or gone, and the pane must not jump for that.
                    var seen: Prompt??
                    while !Task.isCancelled {
                        let area = controller.promptArea().map { Prompt(rows: $0.rows, rowHeight: $0.rowHeight) }
                        if let before = seen, before == area {
                            if area != prompt { prompt = area }
                            controller.promptRowsShown = area?.rows
                        }
                        seen = .some(area)
                        try? await Task.sleep(nanoseconds: AppDelegate.testMode ? 60_000_000 : 150_000_000)
                    }
                }
            }
        }
        .onAppear {
            follower.appeared()
            follower.follow(path)
        }
        .onDisappear { follower.disappeared() }
        .onChange(of: path) { _, new in follower.follow(new) }
    }
}

/// The line between the conversation and the terminal; dragging it gives one more room.
struct CompactDivider: View {
    var total: CGFloat
    var share: Double
    var fixed = false
    /// Double-click: back to the height worked out from Claude Code's prompt.
    var reset: () -> Void = {}
    var change: (Double) -> Void
    @State private var hovering = false
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(!fixed && (hovering || start != nil) ? Tok.accent : Tok.stroke)
            .frame(height: 1)
            .overlay(
                Rectangle().fill(Color.clear)
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        // Nothing to drag while it is fixed, so nothing says there is.
                        let over = inside && !fixed
                        guard over != hovering else { return }
                        hovering = over
                        if over { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                    .onChange(of: fixed) { _, now in
                        if now, hovering { NSCursor.pop(); hovering = false }
                    }
                    // Taken away while the pointer is on it (the view was switched): no hover-out comes.
                    .onDisappear {
                        if hovering { NSCursor.pop() }
                        hovering = false
                    }
                    .onTapGesture(count: 2) { if !fixed { reset() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            guard !fixed else { return }
                            let from = start ?? share
                            start = from
                            change(min(0.8, max(0.05, from - Double(value.translation.height / max(1, total)))))
                        }
                        .onEnded { _ in start = nil })
                    .autoID("compact.divider")
            )
            .zIndex(1)
    }
}

/// Compact | Default: how Claude sessions are shown.
struct ViewModePicker: View {
    @ObservedObject var model: AppModel
    var sessionID: ID
    var labels: Bool
    /// Tells the switches of several panes apart for tests; empty for a pane on its own.
    var scope: String

    var body: some View {
        let compact = model.settings.agentCompactView
        HStack(spacing: 1) {
            segment("Compact", symbol: "text.alignleft", on: compact, id: "view.compact",
                    help: "Compact view: what you asked and what Claude answered, without the clutter" + model.keyTip("toggle_compact_view")) {
                choose(true)
            }
            segment("Default", symbol: "terminal", on: !compact, id: "view.default",
                    help: "Default view: the terminal as Claude Code draws it" + model.keyTip("toggle_compact_view")) {
                choose(false)
            }
        }
        .padding(2)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View of Claude sessions")
    }

    /// The pane whose switch was pressed is the one the keyboard goes to afterwards.
    func choose(_ compact: Bool) {
        model.focusPane(sessionID)
        model.setCompactView(compact)
    }

    func segment(_ title: String, symbol: String, on: Bool, id: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                if labels { Text(title).font(.system(size: 11, weight: on ? .semibold : .medium)).lineLimit(1) }
            }
            .foregroundStyle(on ? Tok.text : Tok.text3)
            .padding(.horizontal, labels ? 8 : 6)
            .frame(height: 18)
            .background(on ? Tok.selected : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title + " view")
        .accessibilityAddTraits(on ? .isSelected : [])
        .autoID(scope.isEmpty ? id : "\(id).\(scope)")
    }
}

// MARK: - The conversation

struct ConversationView: View, Equatable {
    var turns: [ConversationTurn]
    var fontSize: CGFloat
    var state: AgentState
    /// How many of the latest turns are laid out; the rest wait behind "Show earlier".
    @State private var shown = ConversationView.page

    static let page = 20

    nonisolated static func == (a: ConversationView, b: ConversationView) -> Bool {
        a.turns == b.turns && a.fontSize == b.fontSize && a.state == b.state
    }

    var body: some View {
        ScrollView(.vertical) {
            // Not lazy: with the view resting at its foot and turns growing, a lazy stack left the
            // whole area blank at times. The latest turns are few enough to lay out at once.
            VStack(alignment: .leading, spacing: 20) {
                if turns.count > shown {
                    Button { shown += ConversationView.page } label: {
                        Text("Show earlier (\(turns.count - shown) more)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tok.accent)
                    }
                    .buttonStyle(.plain)
                    .autoID("conversation.earlier")
                }
                ForEach(turns.suffix(shown)) { turn in
                    TurnView(turn: turn, fontSize: fontSize)
                }
                footer
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .background(Tok.bg1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversation")
        .autoID("conversation.view")
    }

    @ViewBuilder var footer: some View {
        switch state {
        case .working:
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini)
                Text(turns.last?.steps.last.map { "Working · \($0.text)" } ?? "Working…")
                    .font(.system(size: 11.5)).foregroundStyle(Tok.violet).lineLimit(1)
            }
            .autoID("conversation.working")
        case .waiting:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 10.5, weight: .semibold))
                Text("Claude is waiting for you — answer in the terminal below").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Tok.warn)
            .autoID("conversation.waiting")
        default:
            EmptyView()
        }
    }
}

/// One prompt, the work in one line, and the answer.
struct TurnView: View, Equatable {
    var turn: ConversationTurn
    var fontSize: CGFloat
    @State private var showWork = false
    @State private var showPrompt = false

    nonisolated static func == (a: TurnView, b: TurnView) -> Bool { a.turn == b.turn && a.fontSize == b.fontSize }

    static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    static func stamp(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? time.string(from: date) : day.string(from: date)
    }

    /// A prompt longer than this is cut, with a button to show the rest.
    static let promptLines = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch turn.opening {
            case .prompt: prompt
            case .command:
                Text(turn.prompt).font(.system(size: fontSize - 1.5, design: .monospaced)).foregroundStyle(Tok.text3)
                    .lineLimit(2).truncationMode(.tail)
            case .event:
                HStack(spacing: 5) {
                    Image(systemName: "bolt.horizontal").font(.system(size: 9.5, weight: .semibold))
                    Text(turn.prompt + (turn.at.map { "  ·  " + TurnView.stamp($0) } ?? "")).font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Tok.text3)
            case .none: EmptyView()
            }
            if let summary = turn.summary { work(summary) }
            // The answer, with plans, questions and problems where they came.
            ForEach(Array(turn.shown.enumerated()), id: \.offset) { _, entry in
                if case .text(let text) = entry {
                    MarkdownView(text: text, fontSize: fontSize)
                        .contextMenu { Button("Copy Answer") { TurnView.copy(turn.answer.joined(separator: "\n\n")) } }
                } else {
                    highlight(entry)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var prompt: some View {
        let long = turn.prompt.count > 700 || turn.prompt.filter { $0 == "\n" }.count >= TurnView.promptLines
        return HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1).fill(Tok.accent).frame(width: 2.5)
            VStack(alignment: .leading, spacing: 4) {
                Text("You" + (turn.at.map { "  ·  " + TurnView.stamp($0) } ?? ""))
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Tok.text3)
                Text(turn.prompt)
                    .font(.system(size: fontSize)).foregroundStyle(Tok.text)
                    .lineSpacing(2.5)
                    .lineLimit(long && !showPrompt ? TurnView.promptLines : nil)
                    .fixedSize(horizontal: false, vertical: true)
                if long {
                    Button { showPrompt.toggle() } label: {
                        Text(showPrompt ? "Show less" : "Show all of it").font(.system(size: 11, weight: .medium)).foregroundStyle(Tok.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 10).padding(.trailing, 12).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tok.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contextMenu { Button("Copy Prompt") { TurnView.copy(turn.prompt) } }
    }

    func work(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { showWork.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: showWork ? "chevron.down" : "chevron.right").font(.system(size: 8.5, weight: .bold))
                        .frame(width: 10)
                    Text(summary).font(.system(size: 11.5)).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(turn.steps.contains(where: \.failed) ? Tok.text2 : Tok.text3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showWork ? "Hide the steps" : "Show each step Claude took")
            .accessibilityLabel("Work: \(summary)")
            if showWork {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(turn.work.enumerated()), id: \.offset) { _, entry in
                        switch entry {
                        case .step(let step):
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: TurnView.symbol(step.kind)).font(.system(size: 9.5)).frame(width: 14)
                                    .foregroundStyle(step.failed ? Tok.bad : Tok.text3)
                                Text(step.text + (step.failed ? " — failed" : "")).font(.system(size: 11.5))
                                    .foregroundStyle(step.failed ? Tok.bad : Tok.text2)
                                    .lineLimit(2)
                                    .help(step.target ?? step.text)
                            }
                        case .text(let text):
                            Text(TextUtil.oneLine(text, limit: 400)).font(.system(size: 11.5)).foregroundStyle(Tok.text2)
                                .lineLimit(3).padding(.top, 2)
                                .help(text)
                        default: EmptyView()
                        }
                    }
                }
                .padding(.leading, 16)
            }
        }
    }

    static func symbol(_ kind: ConversationStep.Kind) -> String {
        switch kind {
        case .edit: return "pencil"
        case .read: return "doc.text"
        case .command: return "terminal"
        case .search: return "magnifyingglass"
        case .web: return "globe"
        case .agent: return "person.2"
        case .other: return "circle.dotted"
        }
    }

    @ViewBuilder func highlight(_ entry: ConversationEntry) -> some View {
        switch entry {
        case .plan(let plan):
            VStack(alignment: .leading, spacing: 6) {
                Text("PLAN").font(.system(size: 10, weight: .bold)).foregroundStyle(Tok.violet)
                MarkdownView(text: plan, fontSize: fontSize)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
            .contextMenu { Button("Copy Plan") { TurnView.copy(plan) } }
        case .note(let note):
            Text(note).font(.system(size: fontSize - 1.5)).foregroundStyle(Tok.text2)
                .fixedSize(horizontal: false, vertical: true)
        case .problem(let problem):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5))
                Text(problem).font(.system(size: fontSize - 1)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tok.bad)
        case .text, .step:
            EmptyView()
        }
    }
}

// MARK: - Markdown

/// An answer laid out: headings, paragraphs, lists, code and tables.
struct MarkdownView: View, Equatable {
    var text: String
    var fontSize: CGFloat

    var body: some View {
        let blocks = Markdown.blocks(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Tok.accent)
    }

    /// Emphasis, code spans and links, as Markdown writes them inside a line.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        // The text is the model's, and partly what it read on the web. A link opens only web pages, and
        // says where it goes when its words do not: "[github.com](https://elsewhere.example)" must not pass.
        // A link whose words are styled in parts (bold inside it) comes as several runs: one link, one range.
        var links: [(range: Range<AttributedString.Index>, url: URL)] = []
        for run in result.runs {
            guard let url = run.link else { continue }
            if let last = links.last, last.url == url, last.range.upperBound == run.range.lowerBound {
                links[links.count - 1].range = last.range.lowerBound..<run.range.upperBound
            } else {
                links.append((run.range, url))
            }
        }
        for link in links.reversed() {
            let label = String(result[link.range].characters)
            guard let scheme = link.url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = link.url.host, !host.isEmpty else {
                result[link.range].link = nil
                continue
            }
            if !MarkdownView.names(label, host: host) {
                var place = AttributedString(" (\(host))")
                place.foregroundColor = Tok.text3
                result.insert(place, at: link.range.upperBound)
            }
        }
        return result
    }

    /// Whether a link's words say where it goes: every site they name is the link's own (or the
    /// site it is part of), and they name at least one. "github.com" does not name "hub.com".
    static func names(_ label: String, host: String) -> Bool {
        let host = host.lowercased()
        let text = label.lowercased()
        guard let pattern = try? NSRegularExpression(pattern: #"[a-z0-9-]+(\.[a-z0-9-]+)+"#) else { return false }
        let sites = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            // "report.md" and "v2.1" are not sites: the last part of one is letters.
            .filter { ($0.split(separator: ".").last ?? "").allSatisfy(\.isLetter) }
        guard !sites.isEmpty else { return false }
        return sites.allSatisfy { $0 == host || host.hasSuffix("." + $0) || $0 == "www." + host }
    }

    @ViewBuilder func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownView.inline(text))
                .font(.system(size: fontSize + (level == 1 ? 4 : (level == 2 ? 2.5 : 1)), weight: .semibold))
                .foregroundStyle(Tok.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        case .paragraph(let text):
            Text(MarkdownView.inline(text))
                .font(.system(size: fontSize)).foregroundStyle(Tok.text)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .item(let depth, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(marker).font(.system(size: fontSize)).monospacedDigit().foregroundStyle(Tok.text3)
                    .frame(minWidth: 14, alignment: .trailing)
                Text(MarkdownView.inline(text))
                    .font(.system(size: fontSize)).foregroundStyle(Tok.text)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 18)
            .padding(.vertical, -1.5)
        case .code(_, let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(size: fontSize - 1, design: .monospaced)).foregroundStyle(Tok.text)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
            .contextMenu { Button("Copy Code") { TurnView.copy(text) } }
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 7) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(MarkdownView.inline(cell)).font(.system(size: fontSize - 0.5, weight: .semibold)).foregroundStyle(Tok.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Rectangle().fill(Tok.stroke).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownView.inline(cell)).font(.system(size: fontSize - 0.5)).foregroundStyle(Tok.text)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
        case .quote(let text):
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1).fill(Tok.text3).frame(width: 2)
                Text(MarkdownView.inline(text))
                    .font(.system(size: fontSize)).foregroundStyle(Tok.text2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            Rectangle().fill(Tok.stroke).frame(height: 1).padding(.vertical, 3)
        }
    }
}
