import AppKit
import SplashdownCore
import SwiftUI

public struct SettingsView: View {
    /// Also how `focusNewRow` finds the window.
    static let windowTitle = "\(AppVariant.current.name) Settings"
    @ObservedObject var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Button { model.settingsTab = tab } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.symbol).font(.system(size: 12.5)).frame(width: 18)
                            Text(tab.title).font(.system(size: 13))
                            Spacer()
                        }
                        .foregroundStyle(model.settingsTab == tab ? Tok.text : Tok.text2)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(model.settingsTab == tab ? Tok.selected : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .autoID("settings.tab.\(tab.rawValue)")
                }
                Spacer()
            }
            .padding(10)
            .padding(.top, 34)
            .frame(width: 180)
            .background(Tok.bg1)
            Divider().overlay(Tok.stroke)
            Group {
                switch model.settingsTab {
                case .general: GeneralSettings(model: model)
                case .appearance: AppearanceSettings(model: model)
                case .toolbar: ToolbarSettings(model: model)
                case .layout: LayoutSettings(model: model)
                case .tooltips: TooltipSettings(model: model)
                case .agents: AgentSettings(model: model)
                case .aliases: AliasEditor(model: model)
                case .environment: EnvEditor(model: model)
                case .secrets: SecretsEditor(model: model)
                case .shortcuts: KeysSettings(model: model)
                case .about: AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Tok.bg0)
        }
        .frame(minWidth: 820, minHeight: 540)
        .preferredColorScheme(model.theme.isDark ? .dark : .light)
    }
}

struct SettingsPage<Content: View>: View {
    var title: String
    var subtitle: String = ""
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Tok.text)
                    if !subtitle.isEmpty { Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true) }
                }
                content()
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SettingRow<Control: View>: View {
    var title: String
    var detail: String = ""
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundStyle(Tok.text)
                if !detail.isEmpty { Text(detail).font(.system(size: 11.5)).foregroundStyle(Tok.text3).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 6)
    }
}

struct SettingGroup<Content: View>: View {
    var title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(Tok.text3)
            VStack(alignment: .leading, spacing: 0) { content() }.card(padding: 12)
        }
    }
}

struct GeneralSettings: View {
    @ObservedObject var model: AppModel

    func bind<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in model.updateSettings { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        SettingsPage(title: "General") {
            SettingGroup(title: "Sessions") {
                SettingRow(title: "Bring sessions back after a restart",
                           detail: "After a reboot or crash every shell reopens in its folder with its scrollback, services start again and agents resume their conversation.") {
                    Toggle("", isOn: bind(\.restoreSessions)).labelsHidden().toggleStyle(.switch)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Ask before closing a busy session") {
                    Toggle("", isOn: bind(\.confirmClose)).labelsHidden().toggleStyle(.switch)
                        .autoID("setting.confirmClose")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Shell", detail: "Leave empty to use your login shell (\(PathDisplay.short(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"))).") {
                    TextField("/bin/zsh", text: bind(\.shell)).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Scrollback", detail: "Lines kept per session.") {
                    Picker("", selection: bind(\.scrollbackLines)) {
                        ForEach([1000, 5000, 10_000, 50_000, 100_000], id: \.self) { Text("\($0.formatted())").tag($0) }
                    }
                    .labelsHidden().frame(width: 120)
                }
            }
            SettingGroup(title: "Notifications") {
                SettingRow(title: "When an agent needs you or finishes", detail: "Shown as a desktop notification when you are looking elsewhere. Always listed in the Inbox.") {
                    Toggle("", isOn: bind(\.notifyOnAgent)).labelsHidden().toggleStyle(.switch)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Continue Claude after sleep", detail: "When the Mac sleeps mid-answer, Claude stops with “Your computer went to sleep mid-response”. Splashdown types “continue” for it a few seconds after waking.") {
                    Toggle("", isOn: bind(\.resumeAfterSleep)).labelsHidden().toggleStyle(.switch)
                        .autoID("settings.resumeAfterSleep")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "When a long command finishes") {
                    Picker("", selection: bind(\.notifyOnCommandFinish)) {
                        Text("Never").tag(NotifyMode.never)
                        Text("If not in view").tag(NotifyMode.unfocused)
                        Text("Always").tag(NotifyMode.always)
                    }
                    .labelsHidden().frame(width: 140)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "A command is long after") {
                    Picker("", selection: bind(\.notifyAfterSeconds)) {
                        ForEach([5, 10, 30, 60, 300], id: \.self) { Text($0 < 60 ? "\($0) seconds" : "\($0 / 60) min").tag($0) }
                    }
                    .labelsHidden().frame(width: 140)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Play a sound for the terminal bell") {
                    Toggle("", isOn: bind(\.bellSound)).labelsHidden().toggleStyle(.switch)
                        .autoID("setting.bell")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Play a sound with notifications", detail: "Off: notifications arrive silently.") {
                    Toggle("", isOn: bind(\.notificationSound)).labelsHidden().toggleStyle(.switch)
                        .autoID("setting.notificationSound")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Draw with the GPU", detail: "Metal, like Ghostty. Uses far less CPU while text streams. Turn off if text looks wrong.") {
                    Toggle("", isOn: Binding(get: { model.settings.gpuRendering }, set: { v in model.updateSettings { $0.gpuRendering = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.gpu")
                }
            }
            SettingGroup(title: "Improve my workflow") {
                SettingRow(title: "Measure how I work", detail: "Counts per session and context: prompts, tool calls, time agents wait for you, conversations that ran out of room. Never the text of a prompt or an answer. Kept sealed on this Mac, for suggestions to come. Switching off deletes what was counted.") {
                    Toggle("", isOn: bind(\.workflowMeasure)).labelsHidden().toggleStyle(.switch)
                        .autoID("settings.workflowMeasure")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Send to Claude without asking each time", detail: "“Ask Claude for more” sends the numbers and your repeated prompts, with keys, tokens and addresses taken out, to your own Claude account. Off, it shows what would be sent and waits for a yes every time.") {
                    Toggle("", isOn: bind(\.workflowClaude)).labelsHidden().toggleStyle(.switch)
                        .autoID("settings.workflowClaude")
                }
            }
            SettingGroup(title: "Keyboard") {
                SettingRow(title: "Option key works as Meta", detail: "Needed for Option-B / Option-F word movement in shells and for agent shortcuts.") {
                    Toggle("", isOn: bind(\.optionAsMeta)).labelsHidden().toggleStyle(.switch)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Press Shift twice to search") {
                    Toggle("", isOn: bind(\.doubleShiftSearch)).labelsHidden().toggleStyle(.switch)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show or hide Splashdown from anywhere with ⌃⌥Space", detail: "A system-wide shortcut. In the settings file: show-hide-hotkey.") {
                    Toggle("", isOn: bind(\.showHideHotkey)).labelsHidden().toggleStyle(.switch)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Copy text as soon as it is selected") {
                    Toggle("", isOn: bind(\.copyOnSelect)).labelsHidden().toggleStyle(.switch)
                }
            }
            SettingGroup(title: "Coming from Ghostty") {
                SettingRow(title: "Import your Ghostty settings", detail: "Reads font, theme, cursor and other settings Splashdown understands. The settings file uses the same syntax: \(PathDisplay.short(model.paths.configFile.path))") {
                    HStack {
                        Button("Import") { model.importGhosttyConfig() }
                        Button("Open Settings File") { NSWorkspace.shared.open(model.paths.configFile) }
                    }
                }
            }
            // Last on the page, so that the rows above keep their places.
            SettingGroup(title: "Battery") {
                SettingRow(title: "Save battery", detail: "On battery: terminals draw at most 30 frames a second (10 when not typed in), sessions are checked every 3 s instead of every second (what an agent without hooks is doing shows that much later), and token counts and CPU in the sidebar change in steps: CPU is measured every 15 s, and shown at most every 2 s.") {
                    Toggle("", isOn: bind(\.batterySaver)).labelsHidden().toggleStyle(.switch)
                        .autoID("setting.batterySaver")
                }
            }
        }
    }
}

struct AppearanceSettings: View {
    @ObservedObject var model: AppModel
    @State private var fonts: [String] = []

    var body: some View {
        SettingsPage(title: "Appearance") {
            SettingGroup(title: "Theme") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                    ForEach(model.allThemes, id: \.name) { theme in
                        Button { model.updateSettings { $0.theme = theme.name; $0.lightTheme = "" } } label: {
                            ThemeSwatch(theme: theme, selected: model.settings.theme == theme.name && model.settings.lightTheme.isEmpty
                                        || model.theme.name == theme.name)
                        }
                        .buttonStyle(.plain)
                        .autoID("swatch.\(theme.name)")
                    }
                }
                Divider().overlay(Tok.stroke).padding(.vertical, 6)
                SettingRow(title: "Use a different theme in light mode", detail: "Follows the system appearance.") {
                    Picker("", selection: Binding(get: { model.settings.lightTheme }, set: { v in model.updateSettings { $0.lightTheme = v } })) {
                        Text("Same theme").tag("")
                        ForEach(model.allThemes.filter { !$0.isDark }, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden().frame(width: 180)
                }
                Text("Drop Ghostty theme files into \(PathDisplay.short(model.paths.home.appendingPathComponent("themes").path)) to add more.")
                    .font(.system(size: 11)).foregroundStyle(Tok.text3)
            }
            SettingGroup(title: "Text") {
                SettingRow(title: "Font") {
                    Picker("", selection: Binding(get: { model.settings.fontFamily }, set: { v in model.updateSettings { $0.fontFamily = v } })) {
                        Text("Default").tag("")
                        ForEach(fonts, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 220)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Size") {
                    HStack(spacing: 8) {
                        Text("\(Int(model.settings.fontSize)) pt").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tok.text2)
                        Stepper("", value: Binding(get: { model.settings.fontSize }, set: { v in model.updateSettings { $0.fontSize = v } }), in: 6...72, step: 1).labelsHidden()
                    }
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Cursor") {
                    HStack {
                        Picker("", selection: Binding(get: { model.settings.cursorStyle }, set: { v in model.updateSettings { $0.cursorStyle = v } })) {
                            Text("Block").tag(CursorShape.block)
                            Text("Bar").tag(CursorShape.bar)
                            Text("Underline").tag(CursorShape.underline)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                        Toggle("Blink", isOn: Binding(get: { model.settings.cursorBlink }, set: { v in model.updateSettings { $0.cursorBlink = v } }))
                    }
                }
            }
            SettingGroup(title: "Window") {
                SettingRow(title: "Padding around the terminal") {
                    Slider(value: Binding(get: { model.settings.windowPadding }, set: { v in model.updateSettings { $0.windowPadding = v.rounded() } }), in: 0...24).frame(width: 200)
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Background opacity") {
                    Slider(value: Binding(get: { model.settings.backgroundOpacity }, set: { v in model.updateSettings { $0.backgroundOpacity = (v * 20).rounded() / 20 } }), in: 0.4...1).frame(width: 200)
                }
            }
        }
        .onAppear {
            if fonts.isEmpty {
                fonts = NSFontManager.shared.availableFontFamilies.filter { family in
                    NSFont(name: family, size: 12).map { $0.isFixedPitch } ?? false
                }
            }
        }
    }
}

/// The menu bar above the terminals: its rows and which buttons it shows.
struct ToolbarSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage(title: "Toolbar", subtitle: "The bar above the terminals. Hidden buttons keep their keyboard shortcuts and their items in the View menu.") {
            SettingGroup(title: "Rows") {
                SettingRow(title: "Rows", detail: "One row: the session's name and the buttons side by side. Two rows: the buttons get a row of their own and keep their labels.") {
                    Picker("", selection: Binding(get: { model.settings.toolbarRows }, set: { v in model.updateSettings { $0.toolbarRows = v } })) {
                        Text("1 row").tag(1)
                        Text("2 rows").tag(2)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 160)
                    .autoID("setting.toolbarRows")
                }
            }
            SettingGroup(title: "Buttons") {
                ForEach(Array(ToolbarItem.allCases.enumerated()), id: \.element) { index, item in
                    if index > 0 { Divider().overlay(Tok.stroke) }
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).font(.system(size: 12)).foregroundStyle(Tok.text2).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 13)).foregroundStyle(Tok.text)
                            Text(item.detail).font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                        }
                        Spacer()
                        Text(model.shortcut(of: item)).font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                        Toggle("", isOn: Binding(get: { model.settings.shows(item) }, set: { on in
                            model.updateSettings { if on { $0.toolbarItems.insert(item) } else { $0.toolbarItems.remove(item) } }
                        }))
                        .labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("Show \(item.title)")
                        .autoID("setting.toolbar.\(item.rawValue)")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

extension SplashdownCore.ToolbarItem {
    var symbol: String {
        switch self {
        case .single: return "rectangle"
        case .multi: return "rectangle.split.2x1"
        case .actions: return "tray.full"
        case .tokens: return "chart.bar.xaxis"
        case .skills: return "sparkles"
        case .improve: return "wand.and.stars"
        case .todos: return "checklist"
        case .prompts: return "text.quote"
        case .dictate: return "mic"
        case .overview: return "square.grid.2x2"
        case .search: return "magnifyingglass"
        }
    }

    /// The action behind the button, as named in the key bindings.
    var action: String {
        switch self {
        case .single: return "layout_single"
        case .multi: return "layout_multi"
        case .actions: return "toggle_inbox"
        case .tokens: return "toggle_usage"
        case .skills: return "toggle_skills"
        case .improve: return "toggle_improve"
        case .todos: return "toggle_todos"
        case .prompts: return "toggle_prompt_manager"
        case .dictate: return "toggle_dictation"
        case .overview: return "toggle_overview"
        case .search: return "search_everything"
        }
    }

    var detail: String {
        switch self {
        case .single: return "One session at a time"
        case .multi: return "Sessions side by side: drag one onto a pane's side"
        case .actions: return "Everything that needs you"
        case .tokens: return "Plan usage and tokens per session"
        case .skills: return "Claude Code skills: use per session, on or off"
        case .improve: return "Improve my workflow: suggestions from how you work"
        case .todos: return "Your todo list"
        case .prompts: return "Saved prompts to drag onto a session"
        case .dictate: return "Speak instead of typing"
        case .overview: return "Every session at once"
        case .search: return "Search everything"
        }
    }
}

/// What the session tabs in the sidebar show.
struct LayoutSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage(title: "Layout", subtitle: "What the session tabs in the sidebar show.") {
            SettingGroup(title: "Tab bar") {
                SettingRow(title: "Session tabs", detail: "Compact: the name on one line. Medium: the name and what is going on. Default: also the branch and how long it has been working or idle.") {
                    Picker("", selection: Binding(get: { model.settings.sessionRowStyle }, set: { v in model.updateSettings { $0.sessionRowStyle = v } })) {
                        ForEach(SessionRowStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                    .autoID("setting.sessionRowStyle")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show an icon for the session type", detail: "Shell, agent, service, port forward or tool.") {
                    Toggle("", isOn: Binding(get: { model.settings.sessionKindIcon }, set: { v in model.updateSettings { $0.sessionKindIcon = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.sessionKindIcon")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show the project's icon", detail: "The project's own picture, or a stand-in for its language.") {
                    Toggle("", isOn: Binding(get: { model.settings.sessionProjectIcon }, set: { v in model.updateSettings { $0.sessionProjectIcon = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.sessionProjectIcon")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show the Git section", detail: "The branch, changes and git buttons for the focused session, at the foot of the sidebar.") {
                    Toggle("", isOn: Binding(get: { model.settings.sidebarGit }, set: { v in model.updateSettings { $0.sidebarGit = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.sidebarGit")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show a status bar under agent sessions", detail: "What you last asked, the agent's answer, a document it wrote, and what is left to do in git, with buttons for the next step.") {
                    Toggle("", isOn: Binding(get: { model.settings.agentStatusBar }, set: { v in model.updateSettings { $0.agentStatusBar = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.agentStatusBar")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show Claude sessions in the compact view", detail: "What you asked and what Claude answered, as text to read, with one line for the work in between. The terminal stays below it for typing. Off: the terminal alone, as Claude Code draws it.") {
                    Toggle("", isOn: Binding(get: { model.settings.agentCompactView }, set: { v in model.updateSettings { $0.agentCompactView = v } }))
                        .labelsHidden().toggleStyle(.switch)
                        .autoID("setting.agentCompactView")
                }
            }
        }
    }
}

struct TooltipSettings: View {
    @ObservedObject var model: AppModel

    func bind<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in model.updateSettings { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        let on = model.settings.tooltips
        SettingsPage(title: "Tooltips", subtitle: "The text that shows when the pointer rests on a button, a label or a mark.") {
            SettingGroup(title: "Tooltips") {
                SettingRow(title: "Show tooltips", detail: "Off: no tooltips anywhere in Splashdown.") {
                    Toggle("", isOn: bind(\.tooltips)).labelsHidden().toggleStyle(.switch)
                        .autoID("setting.tooltips")
                }
                Divider().overlay(Tok.stroke)
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Delay").font(.system(size: 13)).foregroundStyle(Tok.text)
                        Text("How long the pointer rests before a tooltip shows.").font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                    }
                    TooltipDelayChoices(selection: bind(\.tooltipDelay))
                        .disabled(!on).opacity(on ? 1 : 0.5)
                }
                .padding(.vertical, 6)
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Detailed tooltips", detail: "Also explain: what a mark means, why a GitHub run failed, what a click does. Off: a few words.") {
                    Toggle("", isOn: bind(\.tooltipDetail)).labelsHidden().toggleStyle(.switch)
                        .disabled(!on)
                        .autoID("setting.tooltipDetail")
                }
                Divider().overlay(Tok.stroke)
                SettingRow(title: "Show keyboard shortcuts", detail: "A button's tooltip ends with its shortcut, such as (\(model.keyLabel("new_shell").isEmpty ? "⌘T" : model.keyLabel("new_shell"))).") {
                    Toggle("", isOn: bind(\.tooltipShortcuts)).labelsHidden().toggleStyle(.switch)
                        .disabled(!on)
                        .autoID("setting.tooltipShortcuts")
                }
            }
        }
    }
}

/// The four delays side by side, each with what it really waits underneath.
struct TooltipDelayChoices: View {
    @Binding var selection: TooltipDelay

    static func caption(_ delay: TooltipDelay) -> String {
        let ms = delay.milliseconds ?? TooltipDelayControl.systemMilliseconds
        return "\(ms) ms" + (delay == AppSettings().tooltipDelay ? " · default" : "")
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(TooltipDelay.allCases, id: \.self) { delay in
                let chosen = selection == delay
                Button { selection = delay } label: {
                    VStack(spacing: 2) {
                        Text(delay.title).font(.system(size: 12, weight: chosen ? .semibold : .regular)).foregroundStyle(Tok.text)
                        Text(TooltipDelayChoices.caption(delay)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Tok.text3)
                    }
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(chosen ? Tok.selected : Tok.bg2)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(chosen ? Tok.accent.opacity(0.7) : Tok.stroke))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(delay.title), \(TooltipDelayChoices.caption(delay))")
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .autoID("setting.tooltipDelay.\(delay.rawValue)")
            }
        }
    }
}

struct ThemeSwatch: View {
    var theme: TerminalTheme
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                (Text("~ ").foregroundColor(Color(theme.ansi[4])) + Text("git status").foregroundColor(Color(theme.foreground)))
                (Text("M ").foregroundColor(Color(theme.ansi[3])) + Text("bridge.swift").foregroundColor(Color(theme.ansi[2])))
                HStack(spacing: 3) {
                    ForEach(0..<8, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2).fill(Color(theme.ansi[index == 0 ? 8 : index])).frame(width: 14, height: 6)
                    }
                }
            }
            .font(.system(size: 10.5, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color(theme.background))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(theme.name).font(.system(size: 11.5, weight: selected ? .semibold : .regular)).foregroundStyle(Tok.text)
        }
        .padding(6)
        .background(selected ? Tok.selected : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? Tok.accent : Tok.stroke, lineWidth: selected ? 1.5 : 1))
        .contentShape(Rectangle())
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Aliases and environment

/// Where a variable or secret applies, as the editors show it: everywhere, or only in one context.
/// "Global" is ~/.zshrc for a variable (every terminal on the Mac) and every Splashdown session for a
/// secret, whose value cannot go in a file.
enum EntryGroup: Hashable {
    case global
    case context(ID)

    init(_ scope: EntryScope) {
        if case .context(let id) = scope { self = .context(id) } else { self = .global }
    }
}

/// Moves a row between Global and a context.
struct GroupPicker: View {
    @ObservedObject var model: AppModel
    @Binding var scope: EntryScope
    /// The scope a row moved to Global gets.
    var global: EntryScope
    /// What Global means here, as the menu item's tooltip.
    var globalHelp: String

    static let width: CGFloat = 26

    var body: some View {
        Menu {
            Section("Move to") {
                Button { if EntryGroup(scope) != .global { scope = global } } label: { item("Global", selected: EntryGroup(scope) == .global, symbol: "globe") }
                    .tip(globalHelp)
            }
            if !model.workspace.contexts.isEmpty {
                Section("Context") {
                    ForEach(model.workspace.contexts) { context in
                        Button { scope = .context(context.id) } label: { item(context.name, selected: scope == .context(context.id), symbol: "square.stack.3d.up") }
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.text2)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: GroupPicker.width, height: 26)
        .tip("Move to Global or to a context")
        .accessibilityLabel("Move to Global or to a context")
        .autoID("scope.picker")
    }

    @ViewBuilder func item(_ title: String, selected: Bool, symbol: String) -> some View {
        Label(title, systemImage: selected ? "checkmark" : symbol)
    }
}

/// The sections an editor shows, in order: Global, the current context, each other context that
/// has a row, and any context deleted while its rows are still here.
@MainActor
func entryGroups(model: AppModel, used: [EntryScope]) -> [EntryGroup] {
    var result: [EntryGroup] = [.global]
    let active = model.workspace.activeContextID
    if let active, model.workspace.context(active) != nil { result.append(.context(active)) }
    for context in model.workspace.contexts where context.id != active && used.contains(.context(context.id)) {
        result.append(.context(context.id))
    }
    for scope in used where !result.contains(EntryGroup(scope)) { result.append(EntryGroup(scope)) }
    return result
}

/// One section of an editor, drawn as its own box: what it is, what it applies to, its rows,
/// and at the bottom the one way to add a row to it.
struct EntrySection<Rows: View>: View {
    @ObservedObject var model: AppModel
    var group: EntryGroup
    var count: Int
    /// What Global means for this kind of entry.
    var globalText: String
    @ViewBuilder var rows: () -> Rows

    var key: String { EntrySection.key(group, model: model) }

    static func key(_ group: EntryGroup, model: AppModel) -> String {
        switch group {
        case .global: return "global"
        case .context(let id): return id == model.workspace.activeContextID ? "context" : "context.\(id)"
        }
    }

    var title: String {
        switch group {
        case .global: return "Global"
        case .context(let id): return "Context: \(model.workspace.context(id)?.name ?? "deleted")"
        }
    }

    var subtitle: String {
        switch group {
        case .global: return globalText
        case .context(let id):
            if model.workspace.context(id) == nil { return "This context was deleted. Move these to Global or another context, or delete them." }
            return id == model.workspace.activeContextID
                ? "Only sessions in this context, the one you are in. Here they win over Global ones of the same name."
                : "Only sessions in this context. There they win over Global ones of the same name."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: group == .global ? "globe" : "square.stack.3d.up")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(group == .global ? Tok.accent : Tok.violet)
                    .frame(width: 28, height: 28)
                    .background((group == .global ? Tok.accent : Tok.violet).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tok.text)
                        if case .context(let id) = group, id == model.workspace.activeContextID {
                            Text("current").font(.system(size: 10, weight: .semibold)).foregroundStyle(Tok.violet)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Tok.violet.opacity(0.14)).clipShape(Capsule())
                        }
                        Text("\(count)").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Tok.text3)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Tok.bg3).clipShape(Capsule())
                    }
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .autoID("section.\(key)")
            VStack(spacing: 4) { rows() }
        }
        .padding(12)
        .background(Tok.bg1)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tok.stroke))
        .padding(.bottom, 10)
    }
}

/// Adds a row: a button, then a row to fill in. Nothing is saved until the name is valid and the
/// value is there; Return (or Add) saves it, Escape (or ×) throws it away.
struct NewEntryRow: View {
    /// The button's words: "Add a global variable".
    var label: String
    /// This button's automation id.
    var buttonID: String
    /// Which editor-wide draft this is; `open` holds the one being filled in.
    var key: String
    @Binding var open: String?
    var nameWidth: CGFloat = 190
    /// Room before the name, to line it up with the rows' names (after their On box).
    var leading: CGFloat = 0
    var namePlaceholder = "NAME"
    var valuePlaceholder = "value"
    /// Whether the value is typed hidden, from the name typed so far.
    var hidden: (String) -> Bool = { _ in false }
    /// Why it cannot be added yet, from the name and value; nil when it can.
    var problem: (String, String) -> String?
    var shortcut: KeyEquivalent? = nil
    var onAdd: (String, String) -> Void
    @State private var name = ""
    @State private var value = ""
    @FocusState private var focus: String?

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    var missing: Bool { trimmedName.isEmpty || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var reason: String? { missing ? nil : problem(trimmedName, value) }
    var ready: Bool { !missing && reason == nil }

    var body: some View {
        if open == key {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if leading > 0 { Color.clear.frame(width: leading - 8, height: 1) }
                    TextField(namePlaceholder, text: $name)
                        .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                        .focused($focus, equals: "name")
                        .frame(width: nameWidth)
                        .onSubmit { focus = "value" }
                        .autoID("new.name")
                    Group {
                        if hidden(name) {
                            SecureField(valuePlaceholder, text: $value)
                        } else {
                            TextField(valuePlaceholder, text: $value)
                        }
                    }
                    .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                    .focused($focus, equals: "value")
                    .frame(maxWidth: .infinity)
                    .onSubmit(save)
                    .autoID("new.value")
                    Button("Add", action: save)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!ready).opacity(ready ? 1 : 0.4)
                        .tip(ready ? "Add it" : "Fill in both the name and the value first")
                        .autoID("new.save")
                    IconButton(symbol: "xmark", help: "Don't add it", size: 10.5, action: cancel)
                        .autoID("new.cancel")
                }
                Text(reason ?? "Fill in both. Return adds it, Escape cancels.")
                    .font(.system(size: 10.5)).foregroundStyle(reason == nil ? Tok.text3 : Tok.warn)
                    .padding(.leading, leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.accent.opacity(0.7)).allowsHitTesting(false))
            .onExitCommand(perform: cancel)
            .onAppear {
                name = ""
                value = ""
                focusNewRow({ focus = $0 }, id: "name")
            }
        } else {
            Button {
                open = key
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 10.5, weight: .semibold))
                    Text(label).font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Tok.accent)
                .padding(.horizontal, 10).frame(height: 32)
                .contentShape(Rectangle())
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Tok.stroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            }
            .buttonStyle(.plain)
            .modifier(OptionalShortcut(key: shortcut))
            .autoID(buttonID)
        }
    }

    func save() {
        guard ready else { return }
        onAdd(trimmedName, value)
        cancel()
    }

    func cancel() {
        name = ""
        value = ""
        open = nil
    }
}

struct OptionalShortcut: ViewModifier {
    var key: KeyEquivalent?
    func body(content: Content) -> some View {
        if let key { content.keyboardShortcut(key, modifiers: [.command]) } else { content }
    }
}

/// The rows whose name or value the user emptied on this visit: they go when the page is left.
/// Only those: a line already in ~/.zshrc with an empty value (`export FOO=`) is the user's own.
func clearedRows<T: Identifiable>(_ old: [T], _ new: [T], into cleared: inout Set<T.ID>, empty: (T) -> Bool) {
    let before = Dictionary(old.map { ($0.id, empty($0)) }, uniquingKeysWith: { a, _ in a })
    for row in new where empty(row) && before[row.id] == false { cleared.insert(row.id) }
    cleared = cleared.filter { id in new.contains { $0.id == id && empty($0) } }
}

/// What a kept row says when its name or value was cleared: it goes when the page is left.
func emptyRowNote(name: String, value: String?) -> String? {
    if name.trimmingCharacters(in: .whitespaces).isEmpty { return "No name: removed when you leave this page" }
    if let value, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "No value: removed when you leave this page" }
    return nil
}

/// A row the user asked to delete, waiting for them to confirm.
struct PendingDelete: Identifiable, Equatable {
    var id: ID
    /// "alias", "variable" or "secret".
    var noun: String
    var name: String
    /// What else goes with it, said in the dialog; empty for nothing more.
    var detail: String
}

/// Asks before a row is deleted: Delete removes it, Cancel (or Escape) keeps it. Drawn
/// over the editor inside the Settings window, which it blocks until answered.
struct ConfirmDelete: ViewModifier {
    @Binding var pending: PendingDelete?
    var onDelete: (ID) -> Void

    func body(content: Content) -> some View {
        // Keyboard shortcuts behind the dialog (⌘N) wait until it is answered.
        content.disabled(pending != nil).overlay {
            if let item = pending {
                ZStack {
                    Color.black.opacity(0.28)
                        .contentShape(Rectangle())
                        .onTapGesture {}
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "trash").font(.system(size: 18)).foregroundStyle(Tok.bad)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.name.isEmpty ? "Really delete this \(item.noun)?" : "Really delete the \(item.noun) “\(item.name)”?")
                                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Tok.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(item.detail.isEmpty ? "This cannot be undone." : item.detail + " This cannot be undone.")
                                    .font(.system(size: 12)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Cancel") { pending = nil }
                                .keyboardShortcut(.cancelAction).buttonStyle(QuietButtonStyle())
                                .autoID("delete.cancel")
                            Button("Delete") {
                                pending = nil
                                onDelete(item.id)
                            }
                            // No Return shortcut: a deletion is never one keystroke away. Escape cancels.
                            .buttonStyle(DestructiveButtonStyle())
                            .autoID("delete.confirm")
                        }
                    }
                    .padding(18)
                    .frame(width: 380)
                    .background(Tok.bg2)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tok.stroke))
                    .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                }
                // The row's text field lets go of the keyboard, so Escape reaches Cancel.
                .onAppear { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
        }
    }
}

struct DestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(.white)
            .background(Tok.bad.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct EditorChrome<Rows: View>: View {
    var title: String
    var subtitle: String
    @Binding var filter: String
    var count: Int
    /// Column headings over the rows; none for an editor in sections.
    var columns: [(String, CGFloat?)] = []
    var footerSymbol = "bolt.fill"
    var footer = "Saved as you type. Open shells pick up changes at their next prompt — no restart, no sourcing."
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Tok.text)
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11)).foregroundStyle(Tok.text3)
                    TextField("Filter", text: $filter).textFieldStyle(.plain).font(.system(size: 12.5)).frame(width: 140)
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(Tok.bg2).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Tok.stroke))
                .padding(.top, 2)
            }
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 14)
            if !columns.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        Text(column.0.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.5).foregroundStyle(Tok.text3)
                            .frame(width: column.1, alignment: .leading)
                            .frame(maxWidth: column.1 == nil ? .infinity : nil, alignment: .leading)
                    }
                }
                .padding(.horizontal, 34).padding(.bottom, 4)
            }
            ScrollView {
                LazyVStack(spacing: 4) { rows() }
                    .padding(.horizontal, 24).padding(.bottom, 16)
            }
            if count == 0 {
                Spacer()
            }
            Divider().overlay(Tok.stroke)
            HStack(spacing: 6) {
                Image(systemName: footerSymbol).font(.system(size: 10)).foregroundStyle(Tok.ok)
                Text(footer).font(.system(size: 11.5)).foregroundStyle(Tok.text2).lineLimit(2)
            }
            .padding(.horizontal, 24).frame(height: 34)
        }
    }
}

/// A plain editor for the aliases in ~/.zshrc: a name, what it runs, a bin. Nothing else.
///
/// Aliases Splashdown kept of its own (the "Only in Splashdown" and per-context ones of earlier versions)
/// move into ~/.zshrc the first time this opens. One switched off, or over several lines (which
/// cannot be a line of the file), stays where it was and does what it did.
struct AliasEditor: View {
    @ObservedObject var model: AppModel
    /// The file's aliases, as shown.
    @State private var rows: [AliasEntry] = []
    /// Splashdown's own that stay as they are, sent back unchanged with every change.
    @State private var kept: [AliasEntry] = []
    /// The ~/.zshrc block's generation `rows` were made from.
    @State private var generation = 0
    @State private var filter = ""
    @State private var loaded = false
    @State private var pendingDelete: PendingDelete?
    @State private var drafting: String?
    @State private var cleared = Set<ID>()

    var editable: Bool { model.snapshot.zshrc.path != nil && model.snapshot.zshrc.problem == nil }

    var body: some View {
        let duplicates = NameValidation.duplicates(rows, name: \.name, scope: { _ in nil }, enabled: { _ in true })
        let visible = rows.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || $0.value.localizedCaseInsensitiveContains(filter) }
        EditorChrome(title: "Aliases",
                     subtitle: "The aliases in your ~/.zshrc. Every zsh on this Mac has them, in Splashdown or not.",
                     filter: $filter, count: visible.count + 1,
                     columns: editable && !rows.isEmpty ? [("Name", 150), ("Runs", nil), ("", 20), ("", 26)] : [],
                     footer: "Saved to ~/.zshrc as you type. Open shells pick it up at their next prompt.") {
            if !editable {
                EmptyEditor(symbol: "exclamationmark.triangle", title: "~/.zshrc cannot be edited",
                            text: model.snapshot.zshrc.problem ?? "")
                    .autoID("aliases.unavailable")
            } else {
                if !filter.isEmpty && visible.isEmpty {
                    EmptyEditor(symbol: "character.cursor.ibeam", title: "No alias matches", text: "")
                }
                ForEach(visible) { entry in row(entry, duplicates: duplicates) }
                NewEntryRow(label: rows.isEmpty ? "Add an alias — for example  k  runs  kubectl" : "Add an alias",
                            buttonID: "editor.add", key: "alias", open: $drafting,
                            nameWidth: 150, namePlaceholder: "name", valuePlaceholder: "command",
                            problem: { name, value in
                                NameValidation.aliasProblem(name)
                                    ?? (!ZshrcBlock.writable(value) ? "Over several lines: cannot be a line of ~/.zshrc" : nil)
                                    ?? (rows.contains { $0.name == name } ? "There is already an alias called \(name)" : nil)
                            },
                            shortcut: "n") { name, value in
                    filter = ""
                    var entry = AliasEntry()
                    entry.name = name
                    entry.value = value
                    entry.system = true
                    rows.append(entry)
                }
                .padding(.top, rows.isEmpty ? 0 : 4)
            }
        }
        .modifier(ConfirmDelete(pending: $pendingDelete) { id in rows.removeAll { $0.id == id } })
        .onAppear {
            if !loaded {
                load()
                loaded = true
            }
        }
        // Nothing is sent while the file cannot be edited: Splashdown's own aliases stay as they are.
        .onChange(of: rows) { old, value in
            clearedRows(old, value, into: &cleared) { emptyRowNote(name: $0.name, value: $0.value) != nil }
            if editable { model.setAliases(value + kept, zshrc: generation) }
        }
        .onDisappear {
            // A row whose name or command was cleared here does not stay behind.
            let full = rows.filter { !cleared.contains($0.id) }
            if editable, full.count != rows.count { model.setAliases(full + kept, zshrc: generation) }
            model.flushPendingPuts()
        }
        // ~/.zshrc changed (by hand, or the service started again): its lines are shown as they now are.
        .onChange(of: model.snapshot.zshrc.generation) { _, _ in reloadFile() }
        .onChange(of: editable) { _, _ in reloadFile(force: true) }
    }

    @ViewBuilder func row(_ entry: AliasEntry, duplicates: Set<String>) -> some View {
        if let index = rows.firstIndex(where: { $0.id == entry.id }) {
            let problem = (cleared.contains(entry.id) ? emptyRowNote(name: rows[index].name, value: rows[index].value) : nil)
                ?? (rows[index].name.isEmpty ? nil : NameValidation.aliasProblem(rows[index].name))
                ?? (!ZshrcBlock.writable(rows[index].value) ? "Over several lines: not written to ~/.zshrc" : nil)
                ?? (duplicates.contains(rows[index].name) ? "Defined more than once — the last one wins" : nil)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        TextField("name", text: $rows[index].name)
                            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                            .autoID("alias.name")
                        CopyButton(what: "name", text: rows[index].name).autoID("alias.copy.name")
                    }
                    .frame(width: 150)
                    TextField("command", text: $rows[index].value)
                        .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .autoID("alias.value")
                    CopyButton(what: "command", text: rows[index].value).autoID("alias.copy.value")
                    IconButton(symbol: "trash", help: "Delete alias", size: 10.5) {
                        pendingDelete = PendingDelete(id: entry.id, noun: "alias", name: rows[index].name,
                                                      detail: "Its line is taken out of your ~/.zshrc.")
                    }
                    .autoID("alias.delete")
                }
                if let problem { Text(problem).font(.system(size: 10.5)).foregroundStyle(Tok.warn) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(model.highlightEntryID == entry.id ? Tok.selected : Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(problem == nil ? Tok.stroke : Tok.warn.opacity(0.6)).allowsHitTesting(false))
        }
    }

    /// The file's aliases, and Splashdown's own that can move there (see the type's comment). A blank
    /// one (no name, no command) is dropped: there is nothing in it.
    func load() {
        generation = model.snapshot.zshrc.generation
        cleared = []
        let own = model.workspace.aliases.filter { !($0.name.isEmpty && $0.value.isEmpty) }
        guard editable else {
            rows = []
            kept = own
            return
        }
        let moving = own.filter { $0.enabled && emptyRowNote(name: $0.name, value: $0.value) == nil && ZshrcBlock.writable($0.value) }, ids = Set(moving.map(\.id))
        kept = own.filter { !ids.contains($0.id) }
        rows = model.snapshot.zshrc.aliases + moving.map { var e = $0; e.contextID = nil; e.system = true; return e }
    }

    func reloadFile(force: Bool = false) {
        guard force || model.snapshot.zshrc.generation != generation else { return }
        // Opened before the service answered, or ~/.zshrc just became editable: nothing here is the user's yet.
        if force || generation == 0 {
            load()
            return
        }
        generation = model.snapshot.zshrc.generation
        let file = model.snapshot.zshrc.aliases, inFile = Set(file.map(\.id))
        // Rows not in the file (a name or command cleared, or over several lines) stay below it.
        let pending = rows.filter { !inFile.contains($0.id) && (emptyRowNote(name: $0.name, value: $0.value) != nil || !ZshrcBlock.writable($0.value)) }
        rows = file + pending
    }
}

struct EnvEditor: View {
    @ObservedObject var model: AppModel
    @State private var rows: [EnvEntry] = []
    @State private var generation = 0
    @State private var filter = ""
    @State private var loaded = false
    @State private var revealed = Set<ID>()
    @State private var pendingDelete: PendingDelete?
    @State private var drafting: String?
    @State private var cleared = Set<ID>()

    var editable: Bool { model.snapshot.zshrc.path != nil && model.snapshot.zshrc.problem == nil }
    /// Where a Global variable lives: in ~/.zshrc, or in Splashdown while that file cannot be written.
    var globalScope: EntryScope { editable ? .system : .splashdown }
    var globalText: String {
        editable ? "Export lines in your ~/.zshrc: every terminal on this Mac has them, in Splashdown or not."
            : "Every Splashdown session. (Your ~/.zshrc cannot be edited: \(model.snapshot.zshrc.problem ?? "there is none").)"
    }

    var body: some View {
        let duplicates = NameValidation.duplicates(rows, name: \.name, scope: \.contextID, enabled: \.enabled)
        let visible = rows.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        EditorChrome(title: "Environment Variables",
                     subtitle: "Variables your shells start with. Global ones are everywhere; put one under a context to point its tools somewhere else there, for example KUBECONFIG or DOCKER_CONTEXT.",
                     filter: $filter, count: visible.count + 1) {
            if !filter.isEmpty && visible.isEmpty {
                EmptyEditor(symbol: "curlybraces", title: "No variable matches", text: "")
            }
            ForEach(entryGroups(model: model, used: rows.map(\.scope)), id: \.self) { group in
                let inSection = visible.filter { EntryGroup($0.scope) == group }
                if filter.isEmpty || !inSection.isEmpty {
                    EntrySection(model: model, group: group, count: inSection.count, globalText: globalText) {
                        ForEach(inSection) { entry in row(entry, duplicates: duplicates) }
                        if let scope = target(group) {
                            let key = EntrySection<EmptyView>.key(group, model: model)
                            NewEntryRow(label: group == .global ? "Add a global variable" : "Add a variable to this context",
                                        buttonID: "section.add.\(key)", key: key, open: $drafting,
                                        leading: 30, hidden: { AliasEnvFile.looksSecret($0) },
                                        problem: { name, _ in
                                            NameValidation.envProblem(name)
                                                ?? (rows.contains { $0.name == name && EntryGroup($0.scope) == group } ? "There is already a variable called \(name) here" : nil)
                                        },
                                        shortcut: group == .global ? "n" : nil) { name, value in
                                filter = ""
                                var entry = EnvEntry(contextID: nil)
                                entry.name = name
                                entry.value = value
                                entry.secret = AliasEnvFile.looksSecret(name)
                                // One that looks like a credential is not written to ~/.zshrc as plain text.
                                entry.scope = entry.secret && scope == .system ? .splashdown : scope
                                rows.append(entry)
                            }
                        }
                    }
                }
            }
        }
        .modifier(ConfirmDelete(pending: $pendingDelete) { id in rows.removeAll { $0.id == id } })
        .onAppear {
            if !loaded {
                load()
                loaded = true
            }
        }
        .onChange(of: rows) { old, value in
            clearedRows(old, value, into: &cleared) { emptyRowNote(name: $0.name, value: $0.value) != nil }
            model.setEnv(value, zshrc: generation)
        }
        .onDisappear {
            // A row whose name or value was cleared here does not stay behind.
            let full = rows.filter { !cleared.contains($0.id) }
            if full.count != rows.count { model.setEnv(full, zshrc: generation) }
            model.flushPendingPuts()
        }
        // ~/.zshrc changed (by hand, or the service started again): its lines are shown as they now are.
        .onChange(of: model.snapshot.zshrc.generation) { _, _ in reloadFile() }
    }

    /// The scope a row added to a section gets; nil for a deleted context, which takes nothing new.
    func target(_ group: EntryGroup) -> EntryScope? {
        switch group {
        case .global: return globalScope
        case .context(let id): return model.workspace.context(id) == nil ? nil : .context(id)
        }
    }

    @ViewBuilder func row(_ entry: EnvEntry, duplicates: Set<String>) -> some View {
        if let index = rows.firstIndex(where: { $0.id == entry.id }) {
            let row = rows[index]
            let problem = (cleared.contains(entry.id) ? emptyRowNote(name: row.name, value: row.value) : nil)
                ?? (row.name.isEmpty ? nil : NameValidation.envProblem(row.name))
                ?? (row.system && !ZshrcBlock.writable(row.value) ? "Over several lines: not written to ~/.zshrc" : nil)
                ?? (duplicates.contains(row.name) ? "Defined more than once — the last one wins" : nil)
            // A Global one Splashdown keeps itself, not in ~/.zshrc (see `load`): said, so it is no surprise.
            let note: String? = row.scope == .splashdown && editable && row.enabled
                ? (row.secret ? "Hidden value: kept out of ~/.zshrc, so only Splashdown sessions have it. The key moves it to Secrets." : "Only Splashdown sessions have this one: it is not in ~/.zshrc.")
                : nil
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Toggle("", isOn: row.system ? .constant(true) : $rows[index].enabled).labelsHidden().toggleStyle(.checkbox).frame(width: 22, alignment: .leading)
                        .disabled(row.system).tip(row.system ? "A line in ~/.zshrc is always on: delete it to take it out" : "On: sessions get it. Off: kept here, but not set.")
                    HStack(spacing: 2) {
                        TextField("NAME", text: $rows[index].name)
                            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                            .onChange(of: rows[index].name) { old, new in
                                // Names that look like credentials are hidden by default.
                                if !AliasEnvFile.looksSecret(old), AliasEnvFile.looksSecret(new) { rows[index].secret = true }
                            }
                            .autoID("env.name")
                        CopyButton(what: "name", text: row.name).autoID("env.copy.name")
                    }
                    .frame(width: 190)
                    if row.secret && !revealed.contains(entry.id) {
                        SecureField("value", text: $rows[index].value)
                            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).frame(maxWidth: .infinity)
                    } else {
                        TextField("value", text: $rows[index].value)
                            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).frame(maxWidth: .infinity)
                            .autoID("env.value")
                    }
                    CopyButton(what: "value", concealed: row.secret, text: row.value).autoID("env.copy.value")
                    GroupPicker(model: model, scope: $rows[index].scope,
                                global: row.secret || AliasEnvFile.looksSecret(row.name) ? .splashdown : globalScope,
                                globalHelp: editable ? "An export line in your ~/.zshrc, so every terminal has it. A value hidden here is still plain text there (the file is then made readable only by you)." : "Every Splashdown session")
                    IconButton(symbol: row.secret ? (revealed.contains(entry.id) ? "eye" : "eye.slash") : "lock.open",
                               help: row.secret ? "Show or hide the value" : "Treat as a secret (hide the value)", size: 10.5) {
                        if rows[index].secret {
                            if revealed.contains(entry.id) { revealed.remove(entry.id) } else { revealed.insert(entry.id) }
                        } else {
                            rows[index].secret = true
                        }
                    }
                    IconButton(symbol: "key", help: "Move to Secrets: the value goes into the Keychain and out of Splashdown's files", size: 10.5) {
                        let row = rows[index]
                        guard NameValidation.envProblem(row.name) == nil, !row.value.isEmpty else { return }
                        model.addSecret(name: row.name, value: row.value, contextID: row.contextID, enabled: row.enabled)
                        rows.removeAll { $0.id == entry.id }
                        model.show("\(row.name) moved to Secrets")
                    }
                    .opacity(row.secret ? 1 : 0.35)
                    .autoID("env.tosecret")
                    IconButton(symbol: "trash", help: "Delete variable", size: 10.5) {
                        pendingDelete = PendingDelete(id: entry.id, noun: "variable", name: rows[index].name,
                                                      detail: rows[index].system ? "Its export line is taken out of your ~/.zshrc too." : "")
                    }
                    .autoID("env.delete")
                }
                if let text = problem ?? note {
                    Text(text).font(.system(size: 10.5)).foregroundStyle(problem == nil ? Tok.text3 : Tok.warn).padding(.leading, 30)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(model.highlightEntryID == entry.id ? Tok.selected : Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(problem == nil ? Tok.stroke : Tok.warn.opacity(0.6)).allowsHitTesting(false))
            .opacity(row.enabled ? 1 : 0.55)
        }
    }

    /// The file's variables and Splashdown's own. Splashdown's own that were "every Splashdown session" move
    /// into ~/.zshrc, as Global is there now; except one switched off, over several lines, or with
    /// a hidden value or a name that looks like a credential (it would be plain text in the file). A blank one (no name, no value) is dropped: there is nothing in it.
    func load() {
        generation = model.snapshot.zshrc.generation
        cleared = []
        let own = model.workspace.env.filter { !($0.name.isEmpty && $0.value.isEmpty) }
        rows = model.snapshot.zshrc.env + own.map { entry in
            guard editable, entry.scope == .splashdown, entry.enabled, emptyRowNote(name: entry.name, value: entry.value) == nil, !entry.secret, !AliasEnvFile.looksSecret(entry.name), ZshrcBlock.writable(entry.value),
                  NameValidation.envProblem(entry.name) == nil else { return entry }
            var moved = entry
            moved.scope = .system
            return moved
        }
    }

    func reloadFile() {
        guard model.snapshot.zshrc.generation != generation else { return }
        // Opened before the service answered: nothing here is the user's yet.
        if generation == 0 {
            load()
            return
        }
        generation = model.snapshot.zshrc.generation
        let file = model.snapshot.zshrc.env, inFile = Set(file.map(\.id))
        // In the place of the file's rows, the rest as they are. A row moved to Global that
        // could not be written is Splashdown's again, as the service kept it.
        let position = rows.firstIndex(where: \.system) ?? 0
        var own = rows.compactMap { row in
            row.system ? model.workspace.env.first { $0.id == row.id } : (inFile.contains(row.id) ? nil : row)
        }
        own.insert(contentsOf: file, at: min(position, own.count))
        rows = own
    }
}

/// Secret environment variables. Names are edited here like variables; values go straight to the Keychain.
struct SecretsEditor: View {
    @ObservedObject var model: AppModel
    @State private var rows: [SecretEntry] = []
    @State private var filter = ""
    @State private var loaded = false
    @State private var pendingDelete: PendingDelete?
    @State private var drafting: String?

    var body: some View {
        let duplicates = NameValidation.duplicates(rows, name: \.name, scope: \.contextID, enabled: \.enabled)
        let visible = rows.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        EditorChrome(title: "Secrets",
                     subtitle: "API keys, tokens and passwords your sessions need as environment variables. Values are kept in your macOS Keychain — never in Splashdown's files, in search, or on screen unless you ask.",
                     filter: $filter, count: visible.count + 1,
                     footerSymbol: "lock.fill",
                     footer: "Stored in the macOS Keychain, encrypted and locked with your Mac. New sessions get them at once; open shells at their next prompt.") {
            if let problem = model.snapshot.secretsProblem {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tok.warn)
                    Text(problem + ". Sessions start without secrets until this is resolved; nothing stored has been changed.")
                        .font(.system(size: 12)).foregroundStyle(Tok.text).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(10)
                .background(Tok.warn.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if !filter.isEmpty && visible.isEmpty {
                EmptyEditor(symbol: "key", title: "No secret matches", text: "")
            }
            ForEach(entryGroups(model: model, used: rows.map(\.scope)), id: \.self) { group in
                let inSection = visible.filter { EntryGroup($0.scope) == group }
                if filter.isEmpty || !inSection.isEmpty {
                    EntrySection(model: model, group: group, count: inSection.count,
                                 globalText: "Every Splashdown session, in every context. (Not other terminals: a secret's value never goes in a file.)") {
                        ForEach(inSection) { entry in row(entry, duplicates: duplicates) }
                        if let scope = target(group) {
                            let key = EntrySection<EmptyView>.key(group, model: model)
                            NewEntryRow(label: group == .global ? "Add a global secret" : "Add a secret to this context",
                                        buttonID: "section.add.\(key)", key: key, open: $drafting,
                                        leading: 30, hidden: { _ in true },
                                        problem: { name, _ in
                                            NameValidation.envProblem(name)
                                                ?? (rows.contains { $0.name == name && EntryGroup($0.scope) == group } ? "There is already a secret called \(name) here" : nil)
                                        },
                                        shortcut: group == .global ? "n" : nil) { name, value in
                                filter = ""
                                var entry = SecretEntry(name: name)
                                entry.scope = scope
                                rows.append(entry)
                                // Known to the service before its value is sent, so the value has a home.
                                model.setSecrets(rows)
                                model.setSecretValue(entry.id, value)
                            }
                        }
                    }
                }
            }
        }
        .modifier(ConfirmDelete(pending: $pendingDelete) { id in rows.removeAll { $0.id == id } })
        .onAppear {
            if !loaded {
                // A blank one (no name, nothing in the Keychain) is dropped: there is nothing in it.
                rows = model.workspace.secrets.filter { !($0.name.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasValue) }
                loaded = true
            }
        }
        .onChange(of: rows) { _, value in model.setSecrets(value) }
        .onDisappear {
            // One whose name was cleared here, with nothing in the Keychain, does not stay behind.
            let stored = Set(model.workspace.secrets.filter(\.hasValue).map(\.id))
            let kept = rows.filter { !($0.name.trimmingCharacters(in: .whitespaces).isEmpty && !stored.contains($0.id)) }
            if kept.count != rows.count { model.setSecrets(kept) }
        }
    }

    func target(_ group: EntryGroup) -> EntryScope? {
        switch group {
        case .global: return .splashdown
        case .context(let id): return model.workspace.context(id) == nil ? nil : .context(id)
        }
    }

    @ViewBuilder func row(_ entry: SecretEntry, duplicates: Set<String>) -> some View {
        if let index = rows.firstIndex(where: { $0.id == entry.id }) {
            let problem = (rows[index].name.isEmpty ? "No name: sessions do not get it until it has one" : nil)
                ?? NameValidation.envProblem(rows[index].name)
                ?? (duplicates.contains(rows[index].name) ? "Defined more than once — the last one wins" : nil)
            let stored = model.workspace.secrets.first { $0.id == entry.id }?.hasValue ?? false
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Toggle("", isOn: $rows[index].enabled).labelsHidden().toggleStyle(.checkbox).frame(width: 22, alignment: .leading)
                        .tip("On: sessions get it. Off: kept in the Keychain, but not set.")
                    HStack(spacing: 2) {
                        TextField("NAME", text: $rows[index].name)
                            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                            .autoID("secret.name")
                        CopyButton(what: "name", text: rows[index].name).autoID("secret.copy.name")
                    }
                    .frame(width: 190)
                    SecretValueField(model: model, id: entry.id, stored: stored)
                    GroupPicker(model: model, scope: $rows[index].scope, global: .splashdown, globalHelp: "Every Splashdown session, in every context")
                    IconButton(symbol: "trash", help: "Delete secret (also removes it from the Keychain)", size: 10.5) {
                        pendingDelete = PendingDelete(id: entry.id, noun: "secret", name: rows[index].name,
                                                      detail: stored ? "Its value is removed from the Keychain too." : "")
                    }
                    .autoID("secret.delete")
                }
                if let problem { Text(problem).font(.system(size: 10.5)).foregroundStyle(Tok.warn).padding(.leading, 30) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(model.highlightEntryID == entry.id ? Tok.selected : Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(problem == nil ? Tok.stroke : Tok.warn.opacity(0.6)).allowsHitTesting(false))
            .opacity(rows[index].enabled ? 1 : 0.55)
        }
    }
}

/// The value of one secret: hidden while typing, saved to the Keychain shortly after the last keystroke.
struct SecretValueField: View {
    @ObservedObject var model: AppModel
    var id: ID
    var stored: Bool
    @State private var draft = ""
    @State private var revealed = false
    @State private var edited = false
    @State private var programmatic = false
    @State private var save: DispatchWorkItem?

    var body: some View {
        let placeholder = stored ? "•••••••••••• in Keychain" : "value"
        HStack(spacing: 4) {
            Group {
                if revealed {
                    TextField(placeholder, text: $draft).autoID("secret.value.shown")
                } else {
                    SecureField(placeholder, text: $draft).autoID("secret.value")
                }
            }
            .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).frame(maxWidth: .infinity)
            .onSubmit { flush() }
            if stored && !edited {
                Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Tok.ok).tip("Stored in the Keychain")
            }
            CopyButton(what: "value", concealed: true, available: !draft.isEmpty || stored) { done in
                // What is typed is what is copied; otherwise the Keychain's value, without showing it.
                if !draft.isEmpty { return done(draft) }
                model.revealSecret(id, done)
            }
            .autoID("secret.copy.value")
            IconButton(symbol: revealed ? "eye" : "eye.slash", help: revealed ? "Hide the value" : "Show the value", size: 10.5) { toggle() }
                .autoID("secret.reveal")
        }
        .onChange(of: draft) { _, _ in
            if programmatic {
                programmatic = false
                return
            }
            edited = true
            save?.cancel()
            let work = DispatchWorkItem { flush() }
            save = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        .onDisappear { flush() }
    }

    func flush() {
        save?.cancel()
        save = nil
        guard edited else { return }
        edited = false
        model.setSecretValue(id, draft)
    }

    func toggle() {
        if revealed {
            revealed = false
            if !edited, !draft.isEmpty {
                // Back to the placeholder: the value is not left sitting in the field.
                programmatic = true
                draft = ""
            }
        } else {
            revealed = true
            if draft.isEmpty, stored {
                model.revealSecret(id) { value in
                    guard revealed, draft.isEmpty, let value, !value.isEmpty else { return }
                    programmatic = true
                    draft = value
                }
            }
        }
    }
}

/// Copies one field of a row, a name or a value, to the clipboard in one click, and shows a tick
/// for a moment. A hidden value is marked concealed, so clipboard managers that respect that
/// (nspasteboard.org's convention) do not keep it in their history.
struct CopyButton: View {
    /// Said in the tooltip: "Copy the name".
    var what: String
    var concealed = false
    /// False when there is nothing to copy: the button is then dimmed and does nothing.
    var available = true
    /// Hands over the text to copy, at once or after asking the service (a secret in the Keychain).
    var fetch: (@escaping (String?) -> Void) -> Void
    @State private var copied = false
    @State private var hovering = false

    init(what: String, concealed: Bool = false, text: String) {
        self.what = what
        self.concealed = concealed
        self.available = !text.isEmpty
        self.fetch = { $0(text) }
    }

    init(what: String, concealed: Bool = false, available: Bool, fetch: @escaping (@escaping (String?) -> Void) -> Void) {
        self.what = what
        self.concealed = concealed
        self.available = available
        self.fetch = fetch
    }

    var body: some View {
        Button {
            guard available else { return }
            fetch { text in
                DispatchQueue.main.async {
                    guard let text, !text.isEmpty else { return }
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.setString(text, forType: .string)
                    if concealed { board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) }
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(copied ? Tok.ok : (hovering && available ? Tok.text : Tok.text3))
                .frame(width: 20, height: 20)
                .background(hovering && available ? Tok.hover : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0.35)
        .onHover { hovering = $0 }
        .tip(copied ? "Copied" : "Copy the \(what)")
        .accessibilityLabel("Copy the \(what)")
    }
}

/// Puts the keyboard in a newly added row. A single request can be lost while the row is
/// still being inserted, so it is repeated until a text field really has the keyboard.
@MainActor
func focusNewRow(_ set: @escaping (String?) -> Void, id: String) {
    func textFieldActive() -> Bool { NSApp.windows.contains { $0.isVisible && $0.title == SettingsView.windowTitle && $0.firstResponder is NSText } }
    set(id)
    for (index, delay) in [0.05, 0.12, 0.25, 0.45, 0.8].enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !textFieldActive() else { return }
            if index > 0 { set(nil) }
            set(id)
        }
    }
}

struct EmptyEditor: View {
    var symbol: String
    var title: String
    var text: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundStyle(Tok.text3)
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tok.text)
            if !text.isEmpty { Text(text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tok.text2) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

// MARK: - About (Settings › Keys is in Keys.swift)

struct AboutView: View {
    var body: some View {
        SettingsPage(title: AppVariant.current.name) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "water.waves").font(.system(size: 44, weight: .light)).foregroundStyle(Tok.aurora)
                Text("Version \(SplashdownVersionInfo.version)").font(.system(size: 13)).foregroundStyle(Tok.text2)
                Text("A splashdown is the moment a mission comes home and the job is done. Splashdown watches every shell, service and AI agent you send out — on CPUs, containers, clusters or the cloud — and brings each back to you the moment it needs an answer or has finished. You think fast and type slowly; Splashdown makes what comes back easy to see and easy to answer.")
                    .font(.system(size: 13)).foregroundStyle(Tok.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 520, alignment: .leading)
                Text("Terminal emulation by SwiftTerm (MIT). Made by the Splashdown team.")
                    .font(.system(size: 12)).foregroundStyle(Tok.text3)
            }
        }
    }
}

enum SplashdownVersionInfo {
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }
}
