import AppKit
import SplashdownCore
import SwiftUI

// MARK: - Model

extension AppModel {
    /// The repositories the sessions of the active context work in.
    func repoRoots() -> [String] {
        guard let context = activeContext else { return [] }
        let sessions = orderedSessions(in: context.id)
        // Where an agent last worked in git (a worktree, another repository) is looked at too: the bar
        // under that session shows its state.
        var roots = Repos.roots(of: sessions.compactMap { folder(of: $0) } + sessions.compactMap { runtime($0.id)?.agentGitDir })
        // The focused session's repository is always looked at, however many others there are.
        if let session = focusedSession, let folder = folder(of: session), let root = Repos.root(of: folder), !roots.contains(root) {
            roots.append(root)
        }
        // So are those of the agent sessions on screen, whose status bars show them.
        for id in context.layout?.sessionIDs ?? [] where showsStatusBar(id) {
            if let root = repoRoot(forSession: id), !roots.contains(root) { roots.append(root) }
        }
        return roots
    }

    /// Looks at the repositories again, off the main thread. `fetch` also asks their remotes what is new.
    public func refreshRepos(fetch: Bool = false, force: Bool = false) {
        let roots = repoRoots()
        if roots.isEmpty {
            if !repos.isEmpty { repos = [] }
            return
        }
        guard !repoScanRunning else {
            // A look is under way; asking the remotes must not be lost because of it.
            if fetch { repoFetchWanted = true }
            return
        }
        let fetch = fetch || repoFetchWanted
        repoFetchWanted = false
        repoScanRunning = true
        let now = Date()
        // Remotes are asked every few minutes, and never while a commit and push is under way.
        let stale = roots.filter { fetch || now.timeIntervalSince(repoFetchedAt[$0] ?? .distantPast) > 300 }.filter { !repoBusy.contains($0) }
        for root in stale { repoFetchedAt[root] = now }
        // A repository being committed and pushed is left alone; it keeps the status it had.
        let busy = repoBusy
        let previous = Dictionary(repos.map { ($0.root, $0) }, uniquingKeysWith: { first, _ in first })
        let watch = RepoWatch.shared
        watch.keep(roots)
        // A look nobody asked for skips repositories where nothing changed since the last one.
        let everything = fetch || force
        let asked = repoQuestions
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var found: [RepoStatus] = []
            for root in roots {
                if busy.contains(root) {
                    if let old = previous[root] { found.append(old) }
                    continue
                }
                let wanted = watch.needsLook(root) || everything || stale.contains(root)
                if !wanted, let old = previous[root] {
                    found.append(old)
                    continue
                }
                guard var status = Repos.status(of: root) else { continue }
                if stale.contains(root), status.hasRemote, status.tracked, Repos.fetch(root),
                   let fresh = Repos.status(of: root) {
                    status = fresh
                }
                found.append(status)
            }
            // A button's question is about submodules too, which the look above leaves alone.
            var settled: [String: GitQuestion?] = [:]
            for (root, question) in asked {
                let now = Repos.question(root)
                if now != question { settled[root] = .some(now) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.repoScanRunning = false
                // Unless a button has asked something else meanwhile.
                for (root, question) in settled where self.repoQuestions[root] == asked[root] { self.repoQuestions[root] = question }
                // The context changed while this scan ran: its result belongs to the old one.
                guard roots == self.repoRoots() else {
                    self.refreshRepos()
                    return
                }
                if self.repos != found { self.repos = found }
                if self.repoFetchWanted { self.refreshRepos() }
            }
        }
    }

    /// Asks GitHub what Actions are doing in the repositories, off the main thread: every 15 seconds
    /// while something builds there, every two minutes otherwise, and at once when `force`.
    public func refreshActions(force: Bool = false) {
        let roots = repos.filter(\.hasRemote).map(\.root)
        let gone = repoActions.keys.filter { !roots.contains($0) }
        for root in gone { repoActions[root] = nil }
        guard !actionsCheckRunning else { return }
        let now = Date()
        // Tests do not wait minutes for each look.
        let quick = ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1"
        let due = roots.filter { root in
            let every: TimeInterval = quick ? 0.3 : (repoActions[root]?.building == true ? 15 : 120)
            return force || now.timeIntervalSince(actionsCheckedAt[root] ?? .distantPast) > every
        }
        guard !due.isEmpty else { return }
        for root in due { actionsCheckedAt[root] = now }
        let branches = Dictionary(repos.map { ($0.root, $0.branch) }, uniquingKeysWith: { first, _ in first })
        actionsCheckRunning = true
        let known = actionFailures
        let askedRecently = Set(actionFailureAsked.filter { now.timeIntervalSince($0.value) < 600 }.keys)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var found: [String: ActionsStatus?] = [:]
            var reasons: [String: RunFailure] = [:]
            var asked: [String] = []
            for root in due {
                guard let slug = Actions.slug(of: root), let runs = Actions.runs(slug: slug) else {
                    found[root] = .some(nil)
                    continue
                }
                var status = ActionsStatus(runs: runs, branch: branches[root] ?? nil)
                // Why the last run did not pass: its jobs are asked about once, then remembered.
                if status.lastNeedsReason, let last = status.last {
                    let key = last.attemptKey
                    var reason = known[key] ?? reasons[key]
                    if reason?.certain != true, !askedRecently.contains(key), !asked.contains(key) {
                        asked.append(key)
                        reason = Actions.failure(slug: slug, run: last) ?? reason
                    }
                    if let reason {
                        reasons[key] = reason
                        status.lastFailure = reason
                    }
                }
                found[root] = status.isEmpty ? .some(nil) : status
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.actionsCheckRunning = false
                for key in asked { self.actionFailureAsked[key] = Date() }
                for (key, reason) in reasons { self.actionFailures[key] = reason }
                let current = Set(self.repos.map(\.root))
                for (root, status) in found where current.contains(root) && self.repoActions[root] != status {
                    self.repoActions[root] = status
                }
            }
        }
    }

    func startRepoWatch() {
        repoTimer?.invalidate()
        // Tests do not wait four seconds for each look.
        let interval = ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1" ? 0.4 : 4.0
        repoTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.sidebarVisible, self.appIsActive || self.repos.isEmpty else { return }
                self.refreshRepos()
                self.refreshActions()
            }
        }
        refreshRepos()
    }

    /// The repository the git section shows: the one the focused session works in, else the context's first.
    /// For an agent that is where it last worked in git (a worktree it made, say), as on the session's
    /// own row and in the bar under it: the three must name the same branch.
    public var focusedRepo: RepoStatus? {
        if let session = focusedSession, let root = repoRoot(forSession: session.id), let repo = repos.first(where: { $0.root == root }) {
            return repo
        }
        if let session = focusedSession, let folder = folder(of: session), let root = Repos.root(of: folder),
           let repo = repos.first(where: { $0.root == root }) {
            return repo
        }
        return repos.first
    }

    /// Shows a session that works in a repository, so the git section shows that repository.
    func showRepo(_ root: String) {
        guard let context = activeContext,
              let session = orderedSessions(in: context.id).first(where: { folder(of: $0).flatMap(Repos.root(of:)) == root }) else { return }
        select(session.id)
    }

    /// Commit & push in the repository shown (kept for the shortcut and menu): Claude resolves conflicts first.
    public func commitAndPushRepos() {
        guard let repo = focusedRepo else { return }
        runRepoTask(.commitAndPush, root: repo.root)
    }

    /// Runs one of the git buttons in a repository, off the main thread; the result shows in the
    /// status line, a failure stays under the buttons until the next try.
    public func runRepoTask(_ task: RepoTask, root: String) {
        guard let repo = repos.first(where: { $0.root == root }), !repoBusy.contains(root) else { return }
        guard task.enabled(for: repo) else { return }
        repoBusy.insert(root)
        repoErrors[root] = nil
        repoQuestions[root] = nil
        let resolves = repo.hasConflicts && (task == .commit || task == .commitAndPush)
        show(resolves ? "Resolving conflicts…" : task.working, seconds: nil)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let progress: (String) -> Void = { text in DispatchQueue.main.async { self?.show(text, seconds: nil) } }
            let message: (String) -> String? = { ClaudeCLI.commitMessage(root: $0) }
            let resolver: ((RepoStatus) throws -> Void)? = resolves ? { try ClaudeCLI.resolveConflicts($0) } : nil
            let outcome: Result<String, Error> = Result {
                switch task {
                case .pull: return try Repos.pull(root: root, progress: progress)
                case .commit: return try Repos.commitAndPush(root: root, resolver: resolver, message: message, progress: progress, push: false)
                case .commitAndPush: return try Repos.commitAndPush(root: root, resolver: resolver, message: message, progress: progress)
                case .mergeToMain: return try Repos.mergeToMain(root: root, message: message, progress: progress)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.repoBusy.remove(root)
                switch outcome {
                case .success(let line):
                    self.lastRepoResult = [line]
                    self.show(line.prefix(1).uppercased() + line.dropFirst(), seconds: 4)
                case .failure(let question as GitQuestion):
                    self.lastRepoResult = ["\(question)"]
                    self.repoQuestions[root] = question
                    self.show("Not done: \(question)", seconds: 7)
                case .failure(let error):
                    self.lastRepoResult = ["\(error)"]
                    self.repoErrors[root] = "\(error)"
                    self.show("Not done: \(error)", seconds: 7)
                }
                self.refreshRepos(force: true)
                // GitHub takes a moment to start the runs a push sets off.
                if task != .commit { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.refreshActions(force: true) } }
            }
        }
    }

    /// What the user has to allow before git runs in a repository: found when looking at it, or by a button.
    func gitQuestion(_ repo: RepoStatus) -> GitQuestion? { repo.question ?? repoQuestions[repo.root] }

    /// Allows the programs that were shown, and no others: settings changed since then ask again.
    func allowGitPrograms(_ question: GitQuestion, root: String) {
        GitApprovals.shared.allow(question)
        repoQuestions[root] = nil
        repoErrors[root] = nil
        refreshRepos(force: true)
    }

    // MARK: Widths

    static let sidebarWidths: ClosedRange<CGFloat> = 180...560
    static let panelWidths: ClosedRange<CGFloat> = 260...760

    var sidebarWidth: CGFloat { draggedSidebarWidth ?? min(max(CGFloat(settings.sidebarWidth), AppModel.sidebarWidths.lowerBound), AppModel.sidebarWidths.upperBound) }
    var panelWidth: CGFloat { draggedPanelWidth ?? min(max(CGFloat(settings.panelWidth), AppModel.panelWidths.lowerBound), AppModel.panelWidths.upperBound) }

    /// Keeps room for the terminal whatever is dragged.
    func clampWidth(_ width: CGFloat, to range: ClosedRange<CGFloat>, other: CGFloat) -> CGFloat {
        let window = mainWindow?.contentView?.frame.width ?? 1400
        return min(max(width, range.lowerBound), max(range.lowerBound, min(range.upperBound, window - other - 240)))
    }
}

// MARK: - Dragging a width

/// The line between two parts of the window; drag it to change the width of the part beside it.
struct ResizeHandle: NSViewRepresentable {
    /// +1 when dragging right widens the part (sidebar), -1 when dragging left does (side panel).
    var direction: CGFloat
    /// Up and down instead of sideways (the border between panes one above the other); `width` is then a height.
    var vertical = false
    var width: () -> CGFloat
    var change: (CGFloat) -> Void
    var end: () -> Void

    final class Handle: NSView {
        var direction: CGFloat = 1
        var vertical = false
        var width: () -> CGFloat = { 0 }
        var change: (CGFloat) -> Void = { _ in }
        var end: () -> Void = {}

        override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeUpDown : .resizeLeftRight) }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// Along the drag, growing rightwards or downwards (the window counts y upwards).
        func position(_ event: NSEvent) -> CGFloat { vertical ? -event.locationInWindow.y : event.locationInWindow.x }

        override func mouseDown(with event: NSEvent) {
            let start = position(event), initial = width()
            // Follow the mouse here until the button comes up, so nothing else sees the drag.
            var moved = false
            while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                // A click without a move leaves the size as it was (a pane held at its smallest would otherwise shift).
                if next.type == .leftMouseDragged { moved = true }
                if moved { change(initial + (position(next) - start) * direction) }
                if next.type == .leftMouseUp { break }
            }
            end()
        }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.direction = direction
        if view.vertical != vertical {
            view.vertical = vertical
            view.window?.invalidateCursorRects(for: view)
        }
        view.width = width
        view.change = change
        view.end = end
    }
}

struct SidebarEdge: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack(alignment: .trailing) {
            Tok.bg1
            Tok.stroke.frame(width: 1)
            ResizeHandle(direction: 1, width: { model.sidebarWidth },
                         change: { model.draggedSidebarWidth = model.clampWidth($0, to: AppModel.sidebarWidths, other: model.panel == nil ? 0 : model.panelWidth) },
                         end: {
                             if let width = model.draggedSidebarWidth { model.updateSettings { $0.sidebarWidth = Double(width.rounded()) } }
                             model.draggedSidebarWidth = nil
                         })
        }
        .frame(width: 5)
        .tip("Drag to change the width of the sidebar")
        .accessibilityLabel("Sidebar width")
        .autoID("sidebar.resize")
    }
}

struct PanelEdge: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack(alignment: .leading) {
            Tok.bg1
            Tok.stroke.frame(width: 1)
            ResizeHandle(direction: -1, width: { model.panelWidth },
                         change: { model.draggedPanelWidth = model.clampWidth($0, to: AppModel.panelWidths, other: model.sidebarVisible ? model.sidebarWidth : 0) },
                         end: {
                             if let width = model.draggedPanelWidth { model.updateSettings { $0.panelWidth = Double(width.rounded()) } }
                             model.draggedPanelWidth = nil
                         })
        }
        .frame(width: 5)
        .tip("Drag to change the width of the panel")
        .accessibilityLabel("Panel width")
        .autoID("panel.resize")
    }
}

// MARK: - What a session is waiting for

/// Whether a session is stopped, idle, busy, or waiting for the user to answer.
enum SessionActivity: String {
    case stopped, failed, input, busy, idle

    init(_ rt: SessionRuntime?) {
        guard let rt else { self = .stopped; return }
        switch rt.runState {
        case .stopped: self = .stopped
        case .exited: self = (rt.exitCode ?? 0) == 0 ? .stopped : .failed
        case .starting: self = .busy
        case .running:
            if rt.agentState == .waiting || rt.awaitingInput == true { self = .input }
            else if rt.agentState == .working || (rt.agentState == .none && rt.commandRunning) { self = .busy }
            else { self = .idle }
        }
    }

    var symbol: String {
        switch self {
        case .stopped, .failed: return "stop.fill"
        case .input: return "exclamationmark.bubble.fill"
        case .busy: return "play.fill"
        case .idle: return "moon.fill"
        }
    }

    var color: Color {
        switch self {
        case .stopped: return Tok.text3
        case .failed: return Tok.bad
        case .input: return Tok.warn
        case .busy: return Tok.accent
        case .idle: return Tok.text3.opacity(0.8)
        }
    }

    var explanation: String {
        switch self {
        case .stopped: return "Stopped"
        case .failed: return "Stopped with an error"
        case .input: return "Waiting for your answer"
        case .busy: return "Working"
        case .idle: return "Idle"
        }
    }

    /// One sentence more, for detailed tooltips.
    var detail: String {
        switch self {
        case .stopped: return "The program is not running. Right-click ▸ Start to run it."
        case .failed: return "The program ended with an error. Press Return in it, or right-click ▸ Start, to run it again."
        case .input: return "It asks you something. Go to the session to answer."
        case .busy: return "Something is running or the agent is working on your prompt."
        case .idle: return "Running, with nothing going on. An agent here has finished and waits for your next prompt."
        }
    }
}

struct ActivityIcon: View {
    var activity: SessionActivity

    var body: some View {
        Image(systemName: activity.symbol)
            .font(.system(size: activity == .input ? 11 : 8.5, weight: .semibold))
            .foregroundStyle(activity.color)
            .frame(width: 13, height: 14)
            .tip(activity.explanation, more: activity.detail)
            .accessibilityLabel(activity.explanation)
    }
}

/// ↑ commits to push and ↓ commits to pull, right after a branch name; nothing when in step.
struct BranchSync: View {
    var ahead: Int
    var behind: Int

    var body: some View {
        if ahead > 0 || behind > 0 {
            HStack(spacing: 3) {
                if ahead > 0 { mark("arrow.up", ahead, Tok.accent) }
                if behind > 0 { mark("arrow.down", behind, Tok.warn) }
            }
            .fixedSize()
            .tip([ahead > 0 ? "\(ahead) commit\(ahead == 1 ? "" : "s") to push" : nil,
                   behind > 0 ? "\(behind) commit\(behind == 1 ? "" : "s") to pull" : nil].compactMap { $0 }.joined(separator: ", "))
        }
    }

    func mark(_ symbol: String, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 1) {
            Image(systemName: symbol).font(.system(size: 7.5, weight: .bold))
            Text("\(count)").font(.system(size: 10, weight: .medium)).monospacedDigit()
        }
        .foregroundStyle(color)
    }
}

/// The activity symbol small, in the corner of the Claude mark.
struct ActivityBadge: View {
    var activity: SessionActivity

    var body: some View {
        Image(systemName: activity.symbol)
            .font(.system(size: activity == .input ? 7 : 5.5, weight: .bold))
            .foregroundStyle(activity == .idle || activity == .stopped ? Tok.text2 : activity.color)
            .frame(width: 10, height: 10)
            .background(Circle().fill(Tok.bg1))
            // No tooltip of its own: it sits in the mark of a sidebar row, whose tooltip says it.
    }
}

/// The agent's permission mode: plan, auto and so on.
struct ModeIcon: View {
    var mode: AgentMode
    var labelled = false

    static func symbol(_ mode: AgentMode) -> String {
        switch mode {
        case .manual: return "hand.raised"
        case .acceptEdits: return "pencil.line"
        case .plan: return "list.clipboard"
        case .auto: return "bolt.fill"
        case .bypass: return "exclamationmark.shield"
        case .dontAsk: return "nosign"
        }
    }

    static func color(_ mode: AgentMode) -> Color {
        switch mode {
        case .manual, .dontAsk: return Tok.text3
        case .acceptEdits: return Tok.ok
        case .plan: return Tok.accent
        case .auto: return Tok.violet
        case .bypass: return Tok.bad
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: ModeIcon.symbol(mode)).font(.system(size: 10, weight: .semibold))
            if labelled { Text(mode.label).font(.system(size: 11, weight: .medium)).lineLimit(1) }
        }
        .foregroundStyle(ModeIcon.color(mode))
        .fixedSize()
        .tip(mode.explanation)
        .accessibilityLabel("Mode: \(mode.label)")
    }
}

/// Third line of a session row: the branch on the left, how long it has been thinking or idle on the right.
struct SessionFootline: View {
    var branch: String?
    var ahead: Int? = nil
    var behind: Int? = nil
    var runtime: SessionRuntime?

    static func shows(_ branch: String?, _ runtime: SessionRuntime?) -> Bool { branch != nil || Elapsed.label(for: runtime) != nil }

    /// The branches taken as main when a session's own repository is not looked up.
    static func isMain(_ branch: String) -> Bool { ["main", "master"].contains(branch) }

    var body: some View {
        HStack(spacing: 4) {
            if let branch {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 8.5, weight: .medium))
                    Text(branch).font(.system(size: 10.5)).lineLimit(1).truncationMode(.head)
                }
                .foregroundStyle(Self.isMain(branch) ? Tok.text3 : Tok.sideBranch)
                .layoutPriority(1)
                .tip(SessionTips.branch(branch, ahead: ahead ?? 0, behind: behind ?? 0),
                     more: SessionTips.branchMore(branch, ahead: ahead ?? 0, behind: behind ?? 0))
                BranchSync(ahead: ahead ?? 0, behind: behind ?? 0)
            }
            Spacer(minLength: 4)
            if Elapsed.label(for: runtime) != nil {
                ElapsedClock(runtime: runtime,
                             color: NSColor(runtime?.agentState == .working ? Tok.violet : (runtime?.agentState == .waiting ? Tok.warn : Tok.text3)))
                    .fixedSize()
                    // The clock is an AppKit view that takes no mouse events, so the tooltip sits on a
                    // SwiftUI layer over it. That layer has no gesture: clicks still reach the row.
                    .overlay(Color.clear.contentShape(Rectangle())
                        .tip(SessionTips.elapsed(runtime).0, more: SessionTips.elapsed(runtime).1))
            }
        }
        .foregroundStyle(Tok.text3)
    }
}

/// "thinking 12s", counted by AppKit. A SwiftUI `TimelineView` ticking every second re-lays out the
/// whole sidebar each second; this label only redraws itself, and asks for a new layout only when
/// its width changes (9s to 10s, 59s to 1m 00s).
struct ElapsedClock: NSViewRepresentable {
    var runtime: SessionRuntime?
    var color: NSColor

    final class ClockView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        let field = NSTextField(labelWithString: "")
        var runtime: SessionRuntime?
        var timer: Timer?
        private var shape = ""

        override init(frame: NSRect) {
            super.init(frame: frame)
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            field.lineBreakMode = .byClipping
            field.alignment = .right
            field.translatesAutoresizingMaskIntoConstraints = true
            addSubview(field)
        }
        required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: NSSize {
            let size = field.intrinsicContentSize
            return NSSize(width: ceil(size.width), height: ceil(size.height))
        }

        override func layout() {
            super.layout()
            field.frame = bounds
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            schedule()
        }

        func update() {
            let text = Elapsed.label(for: runtime) ?? ""
            if field.stringValue != text { field.stringValue = text }
            // Digits are all as wide: the width only changes when the shape of the text does.
            let newShape = String(text.map { $0.isNumber ? "0" : $0 })
            if newShape != shape {
                shape = newShape
                invalidateIntrinsicContentSize()
            }
        }

        func schedule() {
            timer?.invalidate()
            timer = nil
            update()
            guard window != nil, let runtime else { return }
            // Seconds are shown while working or running; otherwise the text changes once a minute.
            let precise = runtime.agentState == .working || (runtime.agentState == .none && runtime.commandRunning)
            let every: TimeInterval = precise ? 1 : 15
            let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            timer.tolerance = precise ? 0.1 : 3
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        deinit { timer?.invalidate() }
    }

    func makeNSView(context: Context) -> ClockView {
        let view = ClockView()
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    func updateNSView(_ view: ClockView, context: Context) {
        view.field.textColor = color
        let changed = view.runtime?.agentState != runtime?.agentState || view.runtime?.since != runtime?.since
            || view.runtime?.commandRunning != runtime?.commandRunning || view.runtime?.runState != runtime?.runState
        view.runtime = runtime
        if changed || view.timer == nil { view.schedule() } else { view.update() }
    }

    static func dismantleNSView(_ view: ClockView, coordinator: ()) {
        view.timer?.invalidate()
        view.timer = nil
    }
}

// MARK: - Repositories

/// The repository the focused session works in: its branch, where it stands, and the git buttons.
struct RepoSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let repo = model.focusedRepo {
            let busy = model.repoBusy.contains(repo.root)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text("GIT").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(Tok.text3)
                        .tip("Git for the focused session's repository",
                             more: "Its branch, what is not committed or pushed, GitHub Actions, and buttons to pull, commit and push. Shown or hidden in Settings ▸ Layout.")
                    if model.repos.count > 1 {
                        Menu {
                            ForEach(model.repos, id: \.root) { other in
                                Button { model.showRepo(other.root) } label: {
                                    if other.root == repo.root { Label("\(other.name) — \(other.summary)", systemImage: "checkmark") }
                                    else { Text("\(other.name) — \(other.summary)") }
                                }
                            }
                        } label: {
                            Text("\(model.repos.count) repos").font(.system(size: 10, weight: .medium)).foregroundStyle(Tok.text3)
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .tip("The context's other repositories: choosing one shows a session that works there")
                        .autoID("repos.pick")
                    }
                    Spacer()
                    IconButton(symbol: "arrow.clockwise", help: "Check the remote now", size: 9.5) {
                        model.refreshRepos(fetch: true)
                        model.refreshActions(force: true)
                    }
                    .autoID("repos.refresh")
                }
                .padding(.leading, 8).padding(.trailing, 2)
                .frame(height: 20)

                RepoRow(repo: repo, busy: busy)
                if let question = model.gitQuestion(repo) {
                    GitQuestionView(question: question) { model.allowGitPrograms(question, root: repo.root) }
                }
                if repo.question == nil {
                HStack(spacing: 5) {
                    Image(systemName: repo.hasConflicts ? "exclamationmark.triangle.fill" : (repo.changed > 0 ? "doc.badge.ellipsis" : "checkmark.circle"))
                        .font(.system(size: 9.5, weight: .semibold)).frame(width: 14)
                    Text(repo.changesLine).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .tip(repo.changesLine, more: repo.changesExplanation)
                .foregroundStyle(repo.hasConflicts ? Tok.bad : (repo.changed > 0 ? Tok.warn : Tok.text3))
                .padding(.horizontal, 8)
                .accessibilityElement(children: .combine)
                .autoID("repo.changes")
                }
                if let status = model.repoActions[repo.root] {
                    ActionsLine(repo: repo.name, status: status)
                }

                HStack(spacing: 4) {
                    RepoTaskButton(model: model, repo: repo, task: .pull,
                                   symbol: "arrow.down", label: repo.behind > 0 ? "Pull \(repo.behind)" : "Pull",
                                   help: repo.canPull ? "Fetch and bring in what the remote has for \(repo.branch ?? "this branch")" : "This branch has no upstream to pull from")
                    RepoTaskButton(model: model, repo: repo, task: .commit,
                                   symbol: repo.hasConflicts ? "wand.and.stars" : "checkmark", label: "Commit",
                                   help: repo.hasConflicts ? "Claude resolves the conflicts, then everything is committed (not pushed)"
                                       : "Commit every change here (Claude reads them and writes the message); nothing is pushed")
                }
                .padding(.horizontal, 2)
                HStack(spacing: 4) {
                    RepoTaskButton(model: model, repo: repo, task: .commitAndPush,
                                   symbol: repo.hasConflicts ? "wand.and.stars" : "arrow.up", label: repo.hasConflicts ? "Resolve" : "Commit & Push",
                                   help: repo.hasConflicts ? "Claude resolves the conflicts and the result is committed here. Look it through, then press again to push"
                                       : "Commit every change (Claude reads them and writes the message), bring in the remote's, and push", prominent: true)
                }
                .padding(.horizontal, 2)
                if repo.canMergeToMain, let main = repo.mainBranch {
                    RepoTaskButton(model: model, repo: repo, task: .mergeToMain,
                                   symbol: "arrow.triangle.merge", label: "Merge to \(main)",
                                   help: "Commit what is left, merge \(repo.branch ?? "this branch") into \(main) and push \(main). Nothing changes if they conflict.")
                        .padding(.horizontal, 2)
                }
                if let error = model.repoErrors[repo.root] {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 10, weight: .semibold)).padding(.top, 1)
                        Text(error).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 0)
                        IconButton(symbol: "xmark", help: "Dismiss", size: 8.5) { model.repoErrors[repo.root] = nil }
                            .frame(width: 16, height: 16)
                    }
                    .foregroundStyle(Tok.bad)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Tok.bad.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.horizontal, 2)
                    .autoID("repo.error")
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            Divider().overlay(Tok.stroke)
        }
    }
}

/// Says that a repository's own git settings start programs, which ones, and offers to allow them.
struct GitQuestionView: View {
    var question: GitQuestion
    var allow: () -> Void

    private var settings: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(question.settings.enumerated()), id: \.offset) { _, setting in
                Text(setting.line).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Tok.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "hand.raised.fill").font(.system(size: 10, weight: .semibold)).padding(.top, 1)
                Text("This repository's git settings start programs, so Splashdown does not run git here until you allow it:")
                    .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tok.warn)
            // Every setting in full: Allow is for all of them, so none may hide behind "and 3 more".
            ViewThatFits(in: .vertical) {
                settings
                ScrollView(.vertical) { settings }
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .tip(question.settings.map(\.line).joined(separator: "\n"))
            Button(action: allow) {
                Text("Allow").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Tok.text)
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(Tok.bg3)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Allow exactly these settings in this repository. If they change, you are asked again.")
            .accessibilityLabel("Allow the programs in this repository's git settings")
            .autoID("repos.allow")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Tok.warn.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 2)
        .accessibilityElement(children: .contain)
        .autoID("repo.question")
    }
}

/// One git button; at narrow widths it keeps only its icon.
struct RepoTaskButton: View {
    @ObservedObject var model: AppModel
    var repo: RepoStatus
    var task: RepoTask
    var symbol: String
    var label: String
    var help: String
    var prominent = false

    var body: some View {
        let busy = model.repoBusy.contains(repo.root)
        let enabled = task.enabled(for: repo) && !busy
        let warn = prominent && repo.hasConflicts
        Button { model.runRepoTask(task, root: repo.root) } label: {
            ViewThatFits(in: .horizontal) {
                content(text: true)
                content(text: false)
            }
            .foregroundStyle(enabled ? (warn ? Color.black.opacity(0.85) : Tok.text) : Tok.text3)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(enabled ? (warn ? Tok.warn : (prominent ? Tok.bg3 : Tok.bg2)) : Tok.bg2.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke))
            .opacity(enabled ? 1 : 0.6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .tip(enabled ? help : (busy ? "Busy in \(repo.name)…" : "Nothing to \(task.title.lowercased()) — " + help))
        .accessibilityLabel(label)
        .autoID("repos.\(task.rawValue)")
    }

    func content(text: Bool) -> some View {
        HStack(spacing: 4) {
            if model.repoBusy.contains(repo.root) && prominent {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
            }
            if text { Text(label).font(.system(size: 11.5, weight: .medium)).lineLimit(1).fixedSize() }
        }
        .padding(.horizontal, 6)
    }
}

struct RepoRow: View {
    var repo: RepoStatus
    var busy: Bool

    var body: some View {
        HStack(spacing: 6) {
            Group {
                Image(systemName: "shippingbox").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.text3).frame(width: 14)
                Text(repo.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text).lineLimit(1).truncationMode(.middle)
            }
            .tip("Repository \(repo.name)", more: PathDisplay.short(repo.root) + (repo.hasRemote ? "" : "\nNo remote."))
            if let branch = repo.branch {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9, weight: .semibold))
                    Text(branch).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.head)
                }
                .foregroundStyle(branch == repo.mainBranch ? Tok.text2 : Tok.accent)
                .layoutPriority(-1)
                .tip("Branch \(branch)", more: repo.branchExplanation)
                .autoID("repo.branch")
            } else {
                Text("no branch").font(.system(size: 10.5)).foregroundStyle(Tok.warn)
                    .tip("No branch", more: repo.branchExplanation)
            }
            Spacer(minLength: 4)
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                if repo.question != nil {
                    Image(systemName: "hand.raised.fill").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Tok.warn)
                        .tip("Waiting for you to allow its git settings", more: repo.changesExplanation)
                }
                if repo.hasConflicts {
                    mark("exclamationmark.triangle.fill", repo.conflicted > 0 ? "\(repo.conflicted)" : "", Tok.bad)
                        .tip(repo.conflicted > 0 ? "\(repo.conflicted) file\(repo.conflicted == 1 ? "" : "s") in conflict" : "Conflicts", more: repo.changesExplanation)
                }
                if repo.changed > 0 {
                    mark("pencil", "\(repo.changed)", Tok.warn)
                        .tip("\(repo.changed) file\(repo.changed == 1 ? "" : "s") not committed", more: "Changed, new or deleted files that are in no commit yet.")
                }
                if repo.ahead > 0 {
                    mark("arrow.up", "\(repo.ahead)", Tok.accent)
                        .tip("\(repo.ahead) commit\(repo.ahead == 1 ? "" : "s") to push", more: "Committed here, not on \(repo.upstream ?? "the remote") yet.")
                }
                if repo.behind > 0 {
                    mark("arrow.down", "\(repo.behind)", Tok.text2)
                        .tip("\(repo.behind) commit\(repo.behind == 1 ? "" : "s") to pull", more: "On \(repo.upstream ?? "the remote"), not here yet. Pull brings them in.")
                }
                if repo.question == nil, !repo.hasConflicts, repo.changed == 0, repo.ahead == 0, repo.behind == 0 {
                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Tok.text3)
                        .tip("In step", more: repo.changesExplanation)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .contentShape(Rectangle())
        .tip("\(PathDisplay.short(repo.root)) — \(repo.summary)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(repo.name), \(repo.summary)")
        .autoID("repo.\(repo.name)")
    }

    func mark(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 1.5) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .bold))
            if !text.isEmpty { Text(text).font(.system(size: 10.5, weight: .semibold)).monospacedDigit() }
        }
        .foregroundStyle(color)
        .fixedSize()
    }
}

/// The lines under a repository saying what GitHub Actions is doing there, one for now and one for
/// how the last run ended, so a red result stays in sight, with its reason, while the fix builds.
///
///     ◌ Building Release                 2m 14s      only while something builds or waits
///     ✕ Release failed · tests failed    2h ago      the last finished run, and why it did not pass
struct ActionsLine: View {
    var repo: String
    var status: ActionsStatus

    var body: some View {
        // The times in the tooltips and in what VoiceOver reads move on too.
        TimelineView(.periodic(from: .now, by: 30)) { rows(now: $0.date) }
    }

    func rows(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = status.currentTitle {
                row(link: status.link, id: "actions.\(repo).now",
                    tip: current, more: status.currentDetail(now: now) + (status.link == nil ? "" : "\nClick to open it on GitHub")) { date in
                    ProgressView().controlSize(.mini).scaleEffect(0.75).frame(width: 14)
                    Text(current).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.violet)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(status.age(now: date)).font(.system(size: 10.5)).monospacedDigit()
                        .foregroundStyle(Tok.text3).lineLimit(1).fixedSize()
                }
                .accessibilityLabel("GitHub Actions for \(repo) now: \(current), \(status.age(now: now))")
            }
            if let last = status.lastTitle {
                row(link: status.last?.url, id: "actions.\(repo).last",
                    tip: (status.building ? "Last finished: " : "") + last,
                    more: status.lastDetail(now: now) + "\nClick to open it on GitHub") { date in
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(color).frame(width: 14)
                    // With a run going this line is the past: its mark and "30m ago" say so, and it is
                    // quieter. No "Last:" in front, which left no room for the reason at sidebar width.
                    Text(last).font(.system(size: 10.5))
                        .foregroundStyle(status.outcome == .failed ? Tok.bad : Tok.text2)
                        .opacity(status.building ? 0.85 : 1)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(status.lastAge(now: date)).font(.system(size: 10.5)).monospacedDigit()
                        .foregroundStyle(Tok.text3).lineLimit(1).fixedSize()
                }
                .accessibilityLabel("GitHub Actions for \(repo), last run: \(last), \(status.lastAge(now: now))")
            }
        }
        .accessibilityElement(children: .contain)
        .autoID("actions.\(repo)")
    }

    func row<Content: View>(link: String?, id: String, tip: String, more: String,
                            @ViewBuilder content: @escaping (Date) -> Content) -> some View {
        Button {
            if let url = Actions.page(link) { NSWorkspace.shared.open(url) }
        } label: {
            TimelineView(.periodic(from: .now, by: status.building ? 1 : 30)) { context in
                HStack(spacing: 5) { content(context.date) }
            }
            .padding(.horizontal, 8)
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(tip, more: more)
        .accessibilityElement(children: .ignore)
        .autoID(id)
    }

    var symbol: String {
        switch status.outcome {
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .cancelled, nil: return "minus.circle"
        }
    }

    var color: Color {
        switch status.outcome {
        case .passed: return Tok.ok
        case .failed: return Tok.bad
        case .cancelled, nil: return Tok.text3
        }
    }
}
