import AppKit
import SplashdownCore
import SwiftUI

public struct RootView: View {
    @ObservedObject var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        let covered = model.showOverview || model.showPrompts || model.showSearch || model.sheet != nil || model.dropdown != nil
        let _ = (TerminalHost.Container.inputBlocked = covered)
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                if model.sidebarVisible {
                    SidebarView(model: model)
                        .frame(width: model.sidebarWidth)
                        .transition(.move(edge: .leading))
                    SidebarEdge(model: model)
                }
                VStack(spacing: 0) {
                    ToolbarView(model: model)
                    Divider().overlay(Tok.stroke)
                    ZStack {
                        // Terminal panes are AppKit views; while something is shown on top of them
                        // they must not take the clicks meant for it.
                        content.allowsHitTesting(!covered)
                        if model.showOverview { OverviewView(model: model).transition(.opacity) }
                        if model.showPrompts { PromptManagerView(model: model).transition(.opacity) }
                    }
                }
                if let panel = model.panel {
                    PanelEdge(model: model)
                    Group {
                        switch panel {
                        case .actions: InboxView(model: model)
                        case .tokens: UsageView(model: model)
                        case .skills: SkillsView(model: model)
                        case .improve: ImproveView(model: model)
                        case .todos: TodoListView(model: model)
                        }
                    }
                    .frame(width: model.panelWidth)
                    .transition(.move(edge: .trailing))
                }
            }
            if model.showSearch {
                Button { model.closeSearch() } label: { Color.black.opacity(0.28).ignoresSafeArea() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close search")
                SearchPalette(model: model)
                    .padding(.top, 72)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
            if let dropdown = model.dropdown {
                // Clicking anywhere else closes the menu.
                Button { model.dropdown = nil } label: { Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close menu")
                Group {
                    switch dropdown {
                    case .contexts: WorkContextMenu(model: model).frame(width: 300)
                    case .newSession: NewSessionMenu(model: model).frame(width: 260)
                    }
                }
                .padding(6)
                .background(Tok.bg1)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tok.stroke))
                .shadow(color: .black.opacity(0.45), radius: 22, y: 8)
                .padding(.leading, 10)
                .padding(.top, dropdown == .contexts ? ToolbarView.height(model.settings) + 46 : 0)
                .padding(.bottom, dropdown == .newSession ? 48 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: dropdown == .contexts ? .topLeading : .bottomLeading)
                .transition(.opacity)
            }
            if let sheet = model.sheet {
                Color.black.opacity(0.4).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
                SheetRouter(model: model, sheet: sheet)
                    .background(Tok.bg1)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tok.stroke))
                    .shadow(color: .black.opacity(0.5), radius: 34, y: 14)
                    .padding(.top, 84)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                    .id(sheet.id)
            }
            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Tok.text)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Tok.bg3)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Tok.stroke))
                        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                        .padding(.bottom, 22)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .background(Tok.bg0)
        .environment(\.toolbarHeight, ToolbarView.height(model.settings))
        .animation(.easeOut(duration: 0.16), value: model.panel)
        .animation(.easeOut(duration: 0.16), value: model.sidebarVisible)
        .animation(.easeOut(duration: 0.12), value: model.showSearch)
        .animation(.easeOut(duration: 0.14), value: model.showOverview)
        .animation(.easeOut(duration: 0.14), value: model.showPrompts)
        .animation(.easeOut(duration: 0.18), value: model.toast)
        .animation(.easeOut(duration: 0.12), value: model.sheet)
        .animation(.easeOut(duration: 0.1), value: model.dropdown)
        .onChange(of: model.sheet) { _, sheet in
            // While a dialog is open nothing typed may reach the terminal.
            if sheet != nil {
                if model.mainWindow?.firstResponder is SplashdownTerminalView { model.mainWindow?.makeFirstResponder(nil) }
            } else {
                model.focusTerminal()
            }
        }
        .preferredColorScheme(model.theme.isDark ? .dark : .light)
    }

    @ViewBuilder var content: some View {
        switch model.connection {
        case .connecting where model.snapshot.workspace.contexts.isEmpty:
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Starting Splashdown…").font(.system(size: 13)).foregroundStyle(Tok.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(model.theme.background))
        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(Tok.warn)
                Text("Splashdown could not start").font(.system(size: 16, weight: .semibold)).foregroundStyle(Tok.text)
                Text(message).font(.system(size: 12.5)).foregroundStyle(Tok.text2).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("Try Again") { model.connect() }.buttonStyle(PrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if let context = model.activeContext, let layout = context.layout {
                if model.zoomed, let focused = model.focusedSessionID {
                    PaneView(model: model, sessionID: focused, showHeader: true)
                } else {
                    PaneTree(model: model, layout: layout, path: [], single: layout.sessionIDs.count == 1)
                }
            } else {
                EmptyContextView(model: model)
            }
        }
    }
}

// MARK: - Toolbar

struct ToolbarView: View {
    @ObservedObject var model: AppModel
    /// Widths the choice between labelled and icon-only buttons is made from.
    @State private var barWidth: CGFloat = 0
    @State private var leadingWidth: CGFloat = 0
    @State private var trailingWidth: CGFloat = 0
    @State private var labelledWidth: CGFloat = 0
    /// Room kept for the session's name before the buttons drop their labels.
    static let titleRoom: CGFloat = 150
    static let secondRowHeight: CGFloat = 34

    /// Height of the whole bar: one row, or two when the buttons have a row of their own.
    static func height(_ settings: AppSettings) -> CGFloat {
        settings.toolbarRows == 2 && hasToggles(settings) ? Tok.toolbarHeight + secondRowHeight : Tok.toolbarHeight
    }

    static func hasToggles(_ settings: AppSettings) -> Bool {
        settings.toolbarItems.contains { $0 != .search }
    }

    var twoRows: Bool { model.settings.toolbarRows == 2 && ToolbarView.hasToggles(model.settings) }

    /// With little room the buttons keep their icons and drop their labels. Worked out from measured
    /// widths, so the same buttons stay in place and only their labels come and go: swapping one row
    /// of buttons for another (ViewThatFits) left labels drawn over each other.
    var showLabels: Bool {
        guard barWidth > 0, labelledWidth > 0 else { return true }
        // On a row of their own the buttons have the whole width.
        if twoRows { return labelledWidth <= barWidth - 20 }
        let spacing: CGFloat = 6 * 4
        return labelledWidth <= barWidth - 20 - leadingWidth - trailingWidth - ToolbarView.titleRoom - 8 - spacing
    }

    var body: some View {
        // The bar takes the width it is given; were the buttons to ask for theirs, the window could
        // not be made narrow enough for them ever to drop their labels.
        Color.clear
            .frame(height: ToolbarView.height(model.settings))
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            .overlay(bar)
            // Never shown: only says how wide the labelled buttons would be.
            .background(toggles(labels: true, measuring: true).fixedSize().hidden().allowsHitTesting(false).accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelledWidth = $0 })
            .background(WindowDragArea())
            .background(Tok.bg0)
    }

    var bar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    if !model.sidebarVisible {
                        Color.clear.frame(width: 70)
                        IconButton(symbol: "sidebar.left", help: "Show sidebar" + model.keyTip("toggle_sidebar")) { model.sidebarVisible = true }
                            .autoID("sidebar.show")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leadingWidth = $0 }
                if let session = model.focusedSession {
                    // Room is kept for the name, so the buttons drop their labels before the title is squeezed out.
                    SessionTitle(model: model, session: session).frame(minWidth: ToolbarView.titleRoom, alignment: .leading)
                }
                Spacer(minLength: 8)
                if !twoRows {
                    toggles(labels: showLabels)
                        .fixedSize()
                        .layoutPriority(1)
                        .transaction { $0.animation = nil }
                }
                trailing
            }
            .padding(.horizontal, 10)
            .frame(height: Tok.toolbarHeight)
            if twoRows {
                HStack(spacing: 0) {
                    toggles(labels: showLabels)
                        .fixedSize()
                        .transaction { $0.animation = nil }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: ToolbarView.secondRowHeight, alignment: .top)
            }
        }
    }

    var trailing: some View {
        HStack(spacing: 6) {
            if model.connection == .connecting && !model.snapshot.workspace.contexts.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Reconnecting…").font(.system(size: 11.5)).foregroundStyle(Tok.text2)
                }
            }
            if model.settings.shows(.search) {
                Button { model.openSearch() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .semibold))
                        Text("Search").font(.system(size: 12))
                        Text("⇧⇧").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.text3)
                    }
                    .foregroundStyle(Tok.text2)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Tok.bg2)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke))
                }
                .buttonStyle(.plain)
                .help("Search everything: sessions, prompts, output, commands" + model.searchKeyTip)
                .autoID("toolbar.search")
            }
        }
        .fixedSize()
        .layoutPriority(2)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
    }
}

extension ToolbarView {
    func toggles(labels: Bool, measuring: Bool = false) -> some View {
        let shown = model.settings
        return HStack(spacing: labels ? 6 : 2) {
            if shown.shows(.actions) {
                ToolbarToggle(symbol: "tray.full", label: "Inbox", count: model.snapshot.actions.count,
                              urgent: model.blockingActionCount > 0, active: model.panel == .actions,
                              help: "Everything that needs you" + model.keyTip("toggle_inbox"), showLabel: labels) { model.toggle(.actions) }
                    .autoID(measuring ? "" : "toolbar.actions")
            }
            if shown.shows(.tokens) {
                ToolbarToggle(symbol: "chart.bar.xaxis", label: "Usage", count: 0, urgent: false, active: model.panel == .tokens,
                              help: "Plan usage and tokens per session" + model.keyTip("toggle_usage"), showLabel: labels) { model.toggle(.tokens) }
                    .autoID(measuring ? "" : "toolbar.tokens")
            }
            if shown.shows(.skills) {
                ToolbarToggle(symbol: SplashdownCore.ToolbarItem.skills.symbol, label: "Skills", count: 0, urgent: false, active: model.panel == .skills,
                              help: "Claude Code skills: what each is used for in this session, and turning them on or off" + model.keyTip("toggle_skills"),
                              showLabel: labels) { model.toggle(.skills) }
                    .autoID(measuring ? "" : "toolbar.skills")
            }
            if shown.shows(.improve) {
                // Dimmed while there is too little to go on; it still opens, and says how far it has come.
                ToolbarToggle(symbol: SplashdownCore.ToolbarItem.improve.symbol, label: "Improve", count: model.improve.contextID == model.workspace.activeContextID ? model.improve.suggestions.count : 0, urgent: false, active: model.panel == .improve,
                              help: "Improve my workflow: \(model.improveStage.tip)" + model.keyTip("toggle_improve"),
                              showLabel: labels, dimmed: model.improveStage != .ready) { model.toggle(.improve) }
                    .autoID(measuring ? "" : "toolbar.improve")
            }
            if shown.shows(.todos) {
                ToolbarToggle(symbol: "checklist", label: "Todos", count: model.openTodoCount, urgent: false,
                              active: model.panel == .todos, help: "Todos" + model.keyTip("toggle_todos"), showLabel: labels) { model.toggle(.todos) }
                    .autoID(measuring ? "" : "toolbar.todos")
            }
            if shown.shows(.prompts) {
                ToolbarToggle(symbol: "text.quote", label: "Prompt Manager", count: 0, urgent: false,
                              active: model.showPrompts, help: "Your saved prompts: drag one onto a session" + model.keyTip("toggle_prompt_manager"), showLabel: labels) { model.togglePrompts() }
                    .autoID(measuring ? "" : "toolbar.prompts")
            }
            if shown.shows(.dictate) {
                ToolbarToggle(symbol: model.dictation == nil ? "mic" : "mic.fill", label: "Dictate", count: 0, urgent: false,
                              active: model.dictation != nil, help: "Speak instead of typing: into this session, or into the prompt open in the Prompt Manager" + model.keyTip("toggle_dictation"),
                              showLabel: labels) { model.toggleDictation() }
                    .autoID(measuring ? "" : "toolbar.dictate")
            }
            if shown.shows(.overview) {
                ToolbarToggle(symbol: "square.grid.2x2", label: "Overview", count: 0, urgent: false,
                              active: model.showOverview, help: "See every session at once" + model.keyTip("toggle_overview"), showLabel: labels) { model.showOverview.toggle() }
                    .autoID(measuring ? "" : "toolbar.overview")
            }
        }
    }
}

struct SessionTitle: View {
    @ObservedObject var model: AppModel
    var session: SessionSpec

    var body: some View {
        let rt = model.runtime(session.id)
        HStack(spacing: 8) {
            StatusDot(model: model, session: session)
            ProjectIconView(model: model, directory: model.folder(of: session))
            // State, mode, folder and branch are on the session's row in the sidebar already.
            Text(session.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                .layoutPriority(3)
        }
        .allowsHitTesting(false)
    }
}

struct BranchChip: View {
    var branch: String?

    var body: some View {
        if let branch {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
                Text(branch).font(.system(size: 11.5)).lineLimit(1)
            }
            .foregroundStyle(Tok.text2)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Tok.bg2).clipShape(Capsule())
            .fixedSize()
        }
    }
}

struct ToolbarToggle: View {
    var symbol: String
    var label: String
    var count: Int
    var urgent: Bool
    var active: Bool
    var help: String
    var showLabel = true
    /// Shown fainter: there, and it opens, but it has nothing new to say yet.
    var dimmed = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12.5, weight: .medium))
                if showLabel { Text(label).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize() }
                if count > 0 { Pill(text: "\(count)", color: urgent ? Tok.warn : Tok.text2, filled: urgent) }
            }
            .foregroundStyle(active ? Tok.text : Tok.text2)
            .opacity(dimmed && !active && !hovering ? 0.55 : 1)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(active ? Tok.selected : (hovering ? Tok.hover : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(count > 0 ? "\(label), \(count)" : label)
    }
}

// MARK: - Status

struct StatusDot: View {
    @ObservedObject var model: AppModel
    var session: SessionSpec
    /// In a sidebar row the dot says what the session is doing with the activity symbol (play, idle, stop…).
    var activity = false

    static func color(for rt: SessionRuntime?, spec: SessionSpec) -> Color {
        guard let rt else { return Tok.text3 }
        switch rt.runState {
        case .exited: return (rt.exitCode ?? 0) == 0 ? Tok.text3 : Tok.bad
        case .stopped: return Tok.text3
        case .starting: return Tok.accent
        case .running:
            switch rt.agentState {
            case .working: return Tok.violet
            case .waiting: return Tok.warn
            case .done: return Tok.ok
            case .error: return Tok.bad
            case .idle: return Tok.text3
            case .none:
                if spec.kind == .service || spec.kind == .portForward {
                    if let open = rt.portOpen { return open ? Tok.ok : Tok.warn }
                    return Tok.ok
                }
                return rt.commandRunning ? Tok.accent : Tok.text3
            }
        }
    }

    /// Claude Code is what runs here: started by Splashdown, or typed into a shell.
    static func isClaude(_ rt: SessionRuntime?, spec: SessionSpec) -> Bool {
        if rt?.detectedAgent == .claude { return true }
        return spec.kind == .agent && (spec.agent ?? AgentKind.detect(commandLine: spec.command ?? "")) == .claude
    }

    /// The agent that runs here: the one detected, or the one an agent session was made for.
    static func agent(_ rt: SessionRuntime?, spec: SessionSpec) -> AgentKind? {
        rt?.detectedAgent ?? (spec.kind == .agent ? spec.agent : nil)
    }

    var body: some View {
        let rt = model.runtime(session.id)
        if StatusDot.isClaude(rt, spec: session) {
            ClaudeStatus(color: StatusDot.color(for: rt, spec: session),
                         working: rt?.runState == .running && rt?.agentState == .working,
                         quiet: rt?.runState == .running && (rt?.agentState == .idle || rt?.agentState == AgentState.none),
                         stopped: rt == nil || rt?.runState == .stopped || rt?.runState == .exited,
                         activity: activity ? SessionActivity(rt) : nil)
                .accessibilityLabel("Claude Code, " + StatusDot.describe(rt, spec: session))
        } else if let agent = StatusDot.agent(rt, spec: session) {
            // Another agent: its own mark, with what it is doing in the corner as for Claude Code.
            let stopped = rt == nil || rt?.runState == .stopped || rt?.runState == .exited
            let quiet = rt?.runState == .running && (rt?.agentState == .idle || rt?.agentState == AgentState.none)
            AgentMark(agent: agent, definition: model.agents.definition(agent), size: 14)
                .opacity(stopped ? 0.45 : 1)
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    if activity {
                        ActivityBadge(activity: SessionActivity(rt)).offset(x: 3.5, y: 3.5)
                    } else if !quiet && !stopped {
                        Circle().fill(StatusDot.color(for: rt, spec: session)).frame(width: 6.5, height: 6.5)
                            .overlay(Circle().strokeBorder(Tok.bg1, lineWidth: 1.2))
                            .offset(x: 2, y: 2)
                    }
                }
                .accessibilityLabel(model.agents.name(of: agent) + ", " + StatusDot.describe(rt, spec: session))
        } else if activity {
            ActivityIcon(activity: SessionActivity(rt)).frame(width: 16, height: 16)
        } else {
            dot(rt)
        }
    }

    @ViewBuilder func dot(_ rt: SessionRuntime?) -> some View {
        let color = StatusDot.color(for: rt, spec: session)
        let working = rt?.runState == .running && rt?.agentState == .working
        let hollow = rt?.runState == .stopped || rt?.runState == .exited
        ZStack {
            if working {
                PulseRing(color: color.opacity(0.5)).frame(width: 14, height: 14)
            }
            if hollow {
                Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 8, height: 8)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityLabel(StatusDot.describe(rt, spec: session))
    }

    static func describe(_ rt: SessionRuntime?, spec: SessionSpec) -> String {
        guard let rt else { return "Stopped" }
        switch rt.runState {
        case .starting: return "Starting"
        case .stopped: return "Stopped"
        case .exited: return "Exited with code \(rt.exitCode ?? 0)"
        case .running:
            if rt.agentState != .none { return rt.agentState.label }
            if let open = rt.portOpen { return open ? "Port open" : "Port not answering" }
            return rt.commandRunning ? "Running a command" : "Ready"
        }
    }
}

/// The Claude mark: a burst of uneven rays in Claude's orange.
struct ClaudeSpark: Shape {
    /// Angle in degrees and length (0–1) of each ray; deliberately a little irregular, like the hand-drawn original.
    static let rays: [(Double, Double)] = [(0, 1.0), (31, 0.86), (58, 0.98), (90, 0.9), (122, 1.0), (151, 0.84),
                                           (180, 0.97), (212, 0.88), (239, 1.0), (270, 0.87), (301, 0.99), (329, 0.85)]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        for (degrees, length) in ClaudeSpark.rays {
            let angle = degrees * .pi / 180
            let direction = CGPoint(x: cos(angle), y: sin(angle))
            path.move(to: CGPoint(x: center.x + direction.x * radius * 0.16, y: center.y + direction.y * radius * 0.16))
            path.addLine(to: CGPoint(x: center.x + direction.x * radius * length, y: center.y + direction.y * radius * length))
        }
        return path
    }
}

struct ClaudeMark: View {
    var size: CGFloat = 14
    var dimmed = false
    static let orange = Color(hex: "#D97757")

    var body: some View {
        ClaudeSpark()
            .stroke(ClaudeMark.orange.opacity(dimmed ? 0.45 : 1), style: StrokeStyle(lineWidth: max(1.2, size * 0.115), lineCap: .round))
            .frame(width: size, height: size)
    }
}

/// The ring that spreads from a working session's dot, animated by Core Animation for the same
/// reason as `SpinningClaudeMark`: a SwiftUI `repeatForever` redraws the whole sidebar each frame.
struct PulseRing: NSViewRepresentable {
    var color: Color

    final class RingView: NSView {
        // Only decoration: clicks and drags go to the row underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        let ring = CAShapeLayer()
        static let key = "pulse"

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(ring)
            ring.fillColor = nil
            ring.lineWidth = 1.5
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
            ring.bounds = rect
            ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
            ring.path = CGPath(ellipseIn: rect.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            CATransaction.commit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            ring.contentsScale = window?.backingScaleFactor ?? 2
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ring.removeAnimation(forKey: Self.key)
            guard window != nil else { return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 1.9
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.1
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            ring.add(group, forKey: Self.key)
        }
    }

    func makeNSView(context: Context) -> RingView { RingView(frame: .zero) }

    func updateNSView(_ view: RingView, context: Context) {
        view.ring.strokeColor = NSColor(color).cgColor
        view.needsLayout = true
    }
}

/// The Claude mark drawn by Core Animation, so turning it costs nothing on the main thread.
/// A SwiftUI `repeatForever` rotation re-renders the whole sidebar's hosting view every frame,
/// which kept the app near half a core busy for as long as any agent was working.
struct SpinningClaudeMark: NSViewRepresentable {
    var size: CGFloat
    var dimmed: Bool
    var spinning: Bool

    final class MarkView: NSView {
        // Only decoration: clicks and drags go to the row underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        let shape = CAShapeLayer()
        var size: CGFloat = 14
        static let spinKey = "spin"

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(shape)
            shape.fillColor = nil
            shape.lineCap = .round
        }
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let rect = CGRect(x: 0, y: 0, width: size, height: size)
            shape.bounds = rect
            shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
            shape.path = ClaudeSpark().path(in: rect).cgPath
            CATransaction.commit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            shape.contentsScale = window?.backingScaleFactor ?? 2
        }

        func setSpinning(_ on: Bool) {
            let running = shape.animation(forKey: Self.spinKey) != nil
            guard on != running else { return }
            if on {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -2 * Double.pi // clockwise, as the SwiftUI rotation was
                spin.duration = 2.8
                spin.repeatCount = .infinity
                spin.isRemovedOnCompletion = false
                shape.add(spin, forKey: Self.spinKey)
            } else {
                shape.removeAnimation(forKey: Self.spinKey)
            }
        }

        // Animations are dropped when a layer leaves its window; start again on return.
        var wantsSpin = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            shape.removeAnimation(forKey: Self.spinKey)
            if window != nil { setSpinning(wantsSpin) }
        }
    }

    func makeNSView(context: Context) -> MarkView { MarkView(frame: .zero) }

    func updateNSView(_ view: MarkView, context: Context) {
        view.size = size
        view.shape.strokeColor = NSColor(ClaudeMark.orange.opacity(dimmed ? 0.45 : 1)).cgColor
        view.shape.lineWidth = max(1.2, size * 0.115)
        view.wantsSpin = spinning
        view.needsLayout = true
        if view.window != nil { view.setSpinning(spinning) }
    }
}

/// The Claude mark with the session's state: it turns while Claude works, and a small
/// coloured dot says when it needs you, has finished or failed.
struct ClaudeStatus: View {
    var color: Color
    var working: Bool
    var quiet: Bool
    var stopped: Bool
    /// Shown in the corner instead of the coloured dot (sidebar rows).
    var activity: SessionActivity?

    var body: some View {
        SpinningClaudeMark(size: 14, dimmed: stopped, spinning: working)
            .frame(width: 16, height: 16)
            .overlay(alignment: .bottomTrailing) {
                if let activity {
                    ActivityBadge(activity: activity).offset(x: 3.5, y: 3.5)
                } else if !quiet && !stopped {
                    Circle().fill(color).frame(width: 6.5, height: 6.5)
                        .overlay(Circle().strokeBorder(Tok.bg1, lineWidth: 1.2))
                        .offset(x: 2, y: 2)
                }
            }
    }
}

/// A project's own icon, shown small beside a session that works in it.
struct ProjectIconView: View {
    @ObservedObject var model: AppModel
    var directory: String?
    var size: CGFloat = 16

    var body: some View {
        if let image = model.projectIcon(for: directory) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                .accessibilityLabel("Project icon")
        }
    }
}

// MARK: - Panes

struct PaneTree: View {
    @ObservedObject var model: AppModel
    var layout: PaneLayout
    var path: [Bool]
    var single: Bool

    var body: some View {
        switch layout {
        case .leaf(let id):
            PaneView(model: model, sessionID: id, showHeader: !single)
        case .split(let axis, let ratio, let first, let second):
            GeometryReader { geo in
                let total = axis == .horizontal ? geo.size.width : geo.size.height
                let firstSize = max(80, min(total - 80, total * ratio))
                let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                stack {
                    PaneTree(model: model, layout: first, path: path + [false], single: false)
                        .frame(width: axis == .horizontal ? firstSize : nil, height: axis == .vertical ? firstSize : nil)
                    SplitHandle(axis: axis) { delta in
                        model.setRatio((firstSize + delta) / max(1, total), at: path)
                    }
                    PaneTree(model: model, layout: second, path: path + [true], single: false)
                }
            }
        }
    }
}

struct SplitHandle: View {
    var axis: SplitAxis
    var drag: (CGFloat) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        Rectangle()
            .fill(hovering || dragging ? Tok.accent : Tok.stroke)
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .overlay(
                Rectangle().fill(Color.clear)
                    .frame(width: axis == .horizontal ? 9 : nil, height: axis == .vertical ? 9 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside { (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            dragging = true
                            drag(axis == .horizontal ? value.translation.width : value.translation.height)
                        }
                        .onEnded { _ in dragging = false })
            )
            .zIndex(1)
    }
}

struct PaneView: View {
    @ObservedObject var model: AppModel
    var sessionID: ID
    var showHeader: Bool

    var body: some View {
        let focused = model.focusedSessionID == sessionID
        VStack(spacing: 0) {
            if showHeader, let session = model.workspace.session(sessionID) {
                HStack(spacing: 6) {
                    StatusDot(model: model, session: session)
                    Text(session.name).font(.system(size: 11.5, weight: focused ? .semibold : .regular))
                        .foregroundStyle(focused ? Tok.text : Tok.text2).lineLimit(1)
                    if let rt = model.runtime(sessionID), rt.agentState != .none, !rt.agentMessage.isEmpty {
                        Text(rt.agentMessage).font(.system(size: 11)).foregroundStyle(Tok.text3).lineLimit(1)
                    }
                    Spacer()
                    if model.showsViewSwitch(sessionID) { ViewModePicker(model: model, sessionID: sessionID, labels: false, scope: session.name) }
                    if model.zoomed {
                        IconButton(symbol: "arrow.down.right.and.arrow.up.left", help: "Unzoom" + model.keyTip("zoom_pane"), size: 10.5) { model.zoomed = false }
                            .autoID("pane.unzoom")
                    } else {
                        IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Zoom pane" + model.keyTip("zoom_pane"), size: 10.5) {
                            model.focusPane(sessionID)
                            model.zoomed = true
                        }
                        .autoID("pane.zoom.\(session.name)")
                        IconButton(symbol: "xmark", help: "Hide pane — the session keeps running" + model.keyTip("close_pane"), size: 10.5) {
                            model.focusPane(sessionID)
                            model.closePane()
                        }
                        .autoID("pane.hide.\(session.name)")
                    }
                }
                .padding(.leading, 8).padding(.trailing, 4)
                .frame(height: 26)
                .background(focused ? Tok.bg2 : Tok.bg1)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(focused ? AnyShapeStyle(Tok.aurora) : AnyShapeStyle(Tok.stroke)).frame(height: focused ? 1.5 : 1)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    model.focusPane(sessionID)
                    model.focusTerminal()
                }
            }
            // One per session: a pane that goes on to show another session starts over, so the reading of
            // the first conversation stops and the second begins.
            SessionBody(model: model, follower: model.conversation(for: sessionID), sessionID: sessionID, switchRow: !showHeader)
                .id(sessionID)
                .opacity(showHeader && !focused ? 0.82 : 1)
            if model.showsStatusBar(sessionID) {
                SessionStatusBar(model: model, sessionID: sessionID)
            }
            if let state = model.dictation, state.target == .session(sessionID) {
                DictationBar(model: model, state: state)
            }
        }
        .onAppear { if focused { model.focusTerminal() } }
    }
}

struct EmptyContextView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "rainbow").font(.system(size: 40, weight: .light)).foregroundStyle(Tok.aurora)
            VStack(spacing: 6) {
                Text(model.activeContext.map { "\($0.name) is empty" } ?? "Welcome to Splashdown")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(Tok.text)
                Text("Open a shell, start an agent, or add the services this context runs.")
                    .font(.system(size: 13)).foregroundStyle(Tok.text2)
            }
            HStack(spacing: 10) {
                StartCard(symbol: "terminal", title: "Shell", hint: model.keyLabel("new_shell")) { model.newShell() }
                    .autoID("start.shell")
                StartCard(symbol: "sparkles", title: "Claude Code", hint: model.keyLabel("new_agent:claude")) { model.newAgent(.claude) }
                StartCard(symbol: "server.rack", title: "Service", hint: model.keyLabel("new_session")) { model.sheet = .newSession(.service, nil) }
                StartCard(symbol: "arrow.left.arrow.right", title: "Port forward", hint: "") { model.sheet = .newSession(.portForward, nil) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tok.bg0)
    }
}

struct StartCard: View {
    var symbol: String
    var title: String
    var hint: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Tok.accent)
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tok.text)
                Text(hint.isEmpty ? " " : hint).font(.system(size: 10.5)).foregroundStyle(Tok.text3)
            }
            .frame(width: 112, height: 92)
            .background(hovering ? Tok.hover : Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(hovering ? Tok.accent.opacity(0.6) : Tok.stroke))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
