@testable import SplashdownCore
import Foundation
import Testing

@Suite struct FuzzyTests {
    @Test func substringBeatsScatteredMatch() throws {
        let exact = try #require(Fuzzy.match("api", "payments-api"))
        let scattered = try #require(Fuzzy.match("api", "a-p-i-service"))
        #expect(exact.score > scattered.score)
        #expect(exact.positions == [9, 10, 11])
        #expect(scattered.positions == [0, 2, 4])
    }

    @Test func prefixBeatsBoundaryBeatsMiddle() throws {
        let prefix = try #require(Fuzzy.match("log", "logs"))
        let boundary = try #require(Fuzzy.match("log", "api-logs"))
        let middle = try #require(Fuzzy.match("log", "catalogue"))
        #expect(prefix.score > boundary.score)
        #expect(boundary.score > middle.score)
    }

    @Test func camelCaseHumpsAndCaseInsensitivity() throws {
        let m = try #require(Fuzzy.match("ps", "PaymentService"))
        #expect(m.positions == [0, 7])
        #expect(Fuzzy.match("PAY", "payment") != nil)
        #expect(Fuzzy.match("k 9", "k9s")?.positions == [0, 1])
    }

    @Test func rejectsNonSubsequences() {
        #expect(Fuzzy.match("xyz", "payments") == nil)
        #expect(Fuzzy.match("longer than", "short") == nil)
        #expect(Fuzzy.match("ba", "ab") == nil)
        #expect(Fuzzy.match("", "anything") == FuzzyMatch(score: 0, positions: []))
        #expect(Fuzzy.match("   ", "anything")?.positions == [])
        #expect(Fuzzy.find(["a", "b"], in: ["a"]) == nil)
    }

    @Test func matchesWordStartsAndTheirContinuationsOnly() throws {
        // Word starts, each continued letter by letter.
        #expect(Fuzzy.match("paysvc", "payment-svc")?.positions == [0, 1, 2, 8, 9, 10])
        #expect(Fuzzy.match("sv", "bus-service-v")?.positions == [4, 12])
        // A run inside a word still matches as a substring.
        #expect(Fuzzy.match("xb", "axb x")?.positions == [1, 2])
        // Letters scattered through the middle of words do not.
        #expect(Fuzzy.match("shel", "Review the hotfix PR") == nil)
        #expect(Fuzzy.match("xw", "axbcdefghijklmnopqrstuvw x") == nil)
        #expect(Fuzzy.match("xy", "axb x") == nil)
        // An early choice that strands the rest of the query is backed out of.
        #expect(Fuzzy.match("xyz", "xy x-yz")?.positions == [0, 5, 6])
        // Pathological input ends quickly instead of exploring every combination.
        let many = String(repeating: "a ", count: 200)
        #expect(Fuzzy.match(String(repeating: "a", count: 30) + "z", many) == nil)
    }
}

@Suite struct SearchEngineTests {
    func makeSnapshot() -> Snapshot {
        let context = WorkContext(id: "r1", name: "Checkout")
        var ws = Workspace(contexts: [context, WorkContext(id: "r2", name: "Hotfix")], activeContextID: "r1")
        ws.sessions = [
            SessionSpec(id: "s1", contextID: "r1", kind: .service, name: "payments-api", command: "npm run dev", cwd: NSHomeDirectory() + "/code/pay"),
            SessionSpec(id: "s2", contextID: "r1", kind: .agent, name: "Claude pay", agent: .claude),
            SessionSpec(id: "s3", contextID: "r2", kind: .shell, name: "zsh"),
        ]
        ws.todos = [TodoItem(id: "t1", title: "Fix refund bug", notes: "ticket 42"), TodoItem(id: "t2", title: "Done thing", done: true)]
        ws.aliases = [AliasEntry(id: "a1", name: "kgp", value: "kubectl get pods")]
        ws.env = [EnvEntry(id: "e1", name: "KUBECONFIG", value: "/k"), EnvEntry(id: "e2", name: "API_TOKEN", value: "hunter2", secret: true)]
        var rt = SessionRuntime(id: "s1")
        rt.gitBranch = "feature/refunds"
        rt.title = "vite dev server"
        rt.lastActivity = Date()
        return Snapshot(workspace: ws, runtimes: ["s1": rt],
                        actions: [ActionItem(id: "ac1", sessionID: "s2", kind: .permission, title: "Allow Bash?", detail: "rm -rf build")])
    }

    @Test func buildsItemsForEverything() {
        let items = SearchEngine.items(snapshot: makeSnapshot())
        #expect(items.map(\.id) == ["context:r1", "context:r2", "session:s1", "session:s2", "session:s3", "action:ac1",
                                    "todo:t1", "todo:t2", "alias:a1", "env:e1", "env:e2"])
        let s1 = items.first { $0.id == "session:s1" }!
        #expect(s1.subtitle == "Checkout · Service · ~/code/pay · feature/refunds")
        #expect(s1.keywords.contains("npm run dev"))
        #expect(items.first { $0.id == "context:r1" }?.subtitle == "Context (Workspace) · 2 sessions")
        #expect(items.first { $0.id == "env:e2" }?.subtitle == "Environment · ••••••")
        #expect(items.first { $0.id == "env:e1" }?.subtitle == "Environment · /k")
        #expect(items.first { $0.id == "todo:t2" }?.subtitle == "Todo · done")
        #expect(items.first { $0.id == "action:ac1" }?.subtitle == "Permission · Claude pay")
        #expect(items.first { $0.id == "alias:a1" }?.target == .alias("a1"))
    }

    @Test func ranksAndFilters() {
        let items = SearchEngine.items(snapshot: makeSnapshot())
        let pay = SearchEngine.search("pay", in: items)
        #expect(pay.first?.id == "session:s1")
        #expect(pay.first?.titlePositions == [0, 1, 2])
        // Matches via subtitle (branch) and keywords (command, notes, detail).
        #expect(SearchEngine.search("refunds", in: items).contains { $0.id == "session:s1" })
        #expect(SearchEngine.search("vite", in: items).map(\.id) == ["session:s1"])
        #expect(SearchEngine.search("ticket 42", in: items).map(\.id) == ["todo:t1"])
        #expect(SearchEngine.search("rm -rf", in: items).map(\.id) == ["action:ac1"])
        #expect(SearchEngine.search("zzzzqq", in: items).isEmpty)
        // Category filter and empty query.
        #expect(SearchEngine.search("", in: items, category: .todos).map(\.id) == ["todo:t1", "todo:t2"])
        #expect(SearchEngine.search("k", in: items, category: .settings).allSatisfy { $0.item.category == .settings })
        #expect(SearchEngine.search("", in: items, limit: 3).count == 3)
        #expect(SearchEngine.search("o", in: items, limit: 2).count == 2)
        #expect(SearchResult(item: items[0], score: 1, titlePositions: []).id == "context:r1")
    }

    @Test func tiesBreakByRecency() {
        let old = SearchItem(id: "a", category: .prompts, title: "deploy", symbol: "x", target: .command("a"), date: Date(timeIntervalSince1970: 1))
        let new = SearchItem(id: "b", category: .prompts, title: "deploy", symbol: "x", target: .command("b"), date: Date(timeIntervalSince1970: 2))
        let none = SearchItem(id: "c", category: .prompts, title: "deploy", symbol: "x", target: .command("c"))
        #expect(SearchEngine.search("deploy", in: [old, none, new]).map(\.id) == ["b", "a", "c"])
        for c in SearchCategory.allCases { #expect(!c.title.isEmpty) }
        #expect(SearchCategory.allCases.map(\.title) == ["All", "Sessions", "Prompts", "Output", "Commands", "Inbox", "Todos", "Settings"])
        #expect(SearchEngine.bonus(SearchItem(id: "x", category: .commands, title: "", symbol: "", target: .command(""))) == 8)
        #expect(SearchEngine.bonus(SearchItem(id: "x", category: .output, title: "", symbol: "", target: .command(""))) == 0)
    }

    @Test func pathDisplay() {
        #expect(PathDisplay.short("/Users/me", home: "/Users/me") == "~")
        #expect(PathDisplay.short("/Users/me/code/x", home: "/Users/me") == "~/code/x")
        #expect(PathDisplay.short("/Users/meh/code", home: "/Users/me") == "/Users/meh/code")
        #expect(PathDisplay.leaf("/Users/me", home: "/Users/me") == "~")
        #expect(PathDisplay.leaf("/Users/me/code/x", home: "/Users/me") == "x")
        #expect(PathDisplay.leaf("/", home: "/Users/me") == "/")
        // macOS reports /tmp both with and without /private; they are the same place.
        #expect(PathDisplay.short("/private/tmp/demo/home/work", home: "/tmp/demo/home") == "~/work")
        #expect(PathDisplay.short("/tmp/demo/home", home: "/private/tmp/demo/home") == "~")
        #expect(PathDisplay.short("/private/tmp/build") == "/tmp/build")
        #expect(PathDisplay.short("/private/var/log", home: "/Users/me") == "/var/log")
        #expect(PathDisplay.short("/privateer/x", home: "/Users/me") == "/privateer/x")
        #expect(PathDisplay.leaf("/private/tmp/demo/home", home: "/tmp/demo/home") == "~")
    }
}

@Suite struct ConfigTests {
    @Test func defaultsRoundTrip() {
        let text = ConfigFile.serialize(Settings())
        let (parsed, diags) = ConfigFile.parse(text)
        #expect(parsed == Settings())
        #expect(diags.isEmpty)
    }

    @Test func notificationsAndTheBellAreSilentUnlessTurnedOn() {
        // An existing config without the key (the owner's) must stay silent too.
        let (s, _) = ConfigFile.parse("notify-on-agent = true\n")
        #expect(!s.notificationSound)
        #expect(!s.bellSound)
        #expect(ConfigFile.serialize(Settings()).contains("notification-sound = false"))
    }

    @Test func customValuesRoundTrip() {
        var s = Settings()
        s.fontFamily = "JetBrains Mono"
        s.fontSize = 14.5
        s.theme = "Nord"
        s.lightTheme = "GitHub Light"
        s.cursorStyle = .bar
        s.cursorBlink = false
        s.scrollbackLines = 50_000
        s.optionAsMeta = false
        s.shell = "/opt/homebrew/bin/fish"
        s.copyOnSelect = true
        s.confirmClose = false
        s.restoreSessions = false
        s.notifyOnCommandFinish = .always
        s.notifyAfterSeconds = 30
        s.notifyOnAgent = false
        s.bellSound = true
        s.notificationSound = true
        s.backgroundOpacity = 0.85
        s.windowPadding = 12
        s.showHideHotkey = false
        s.doubleShiftSearch = false
        s.gpuRendering = false
        let (parsed, diags) = ConfigFile.parse(ConfigFile.serialize(s))
        #expect(parsed == s)
        #expect(diags.isEmpty)
        #expect(s.themeName(dark: true) == "Nord")
        #expect(s.themeName(dark: false) == "GitHub Light")
        #expect(Settings().themeName(dark: false) == "Splashdown Dark")
    }

    @Test func parsesGhosttySyntaxAndAliases() {
        let text = """
        # comment

        font-family = "Fira Code"
        font-size=15
        theme = light:Solarized Light,dark:Dracula
        cursor-style = underline
        cursor-style-blink = no
        scrollback-limit = 10000000
        macos-option-as-alt = left
        command = /bin/bash
        copy-on-select = clipboard
        confirm-close-surface = always
        window-save-state = never
        notify-on-command-finish = never
        notify-on-command-finish-after = 5s
        notify-on-agent = off
        bell-sound = on
        notification-sound = on
        battery-saver = off
        background-opacity = 0.5
        window-padding-x = 4,6
        quick-terminal-hotkey = 0
        double-shift-search = 1
        gpu-rendering = off
        """
        let (s, diags) = ConfigFile.parse(text)
        #expect(diags.isEmpty)
        #expect(s.fontFamily == "Fira Code")
        #expect(s.fontSize == 15)
        #expect(s.theme == "Dracula")
        #expect(s.lightTheme == "Solarized Light")
        #expect(s.cursorStyle == .underline)
        #expect(!s.cursorBlink)
        #expect(s.scrollbackLines == 100_000)
        #expect(s.optionAsMeta)
        #expect(s.shell == "/bin/bash")
        #expect(s.copyOnSelect)
        #expect(!s.batterySaver)
        #expect(s.confirmClose)
        #expect(!s.restoreSessions)
        #expect(s.notifyOnCommandFinish == .never)
        #expect(s.notifyAfterSeconds == 5)
        #expect(!s.notifyOnAgent)
        #expect(s.bellSound)
        #expect(s.notificationSound)
        #expect(s.backgroundOpacity == 0.5)
        #expect(s.windowPadding == 4)
        #expect(!s.showHideHotkey)
        #expect(s.doubleShiftSearch)
        #expect(!s.gpuRendering)
        #expect(Settings().gpuRendering)
    }

    @Test func moreAcceptedForms() {
        let (s, diags) = ConfigFile.parse("""
        theme = light:A,dark:B
        theme = Plain
        macos-option-as-alt = false
        copy-on-select = false
        confirm-close = false
        restore-sessions = true
        window-save-state = always
        scrollback-limit = 10
        shell = /bin/zsh
        scrollback-lines = 0
        window-padding = 0
        window-padding-y = 3
        theme = junk:,light:L
        """)
        #expect(diags.isEmpty)
        #expect(s.theme == "Plain")
        #expect(s.lightTheme == "L")
        #expect(!s.optionAsMeta)
        #expect(!s.copyOnSelect)
        #expect(!s.confirmClose)
        #expect(s.restoreSessions)
        #expect(s.scrollbackLines == 0)
        #expect(s.shell == "/bin/zsh")
        #expect(s.windowPadding == 3)
        #expect(ConfigFile.parse("scrollback-limit = 10").settings.scrollbackLines == 1000)
        #expect(ConfigFile.parse("restore-sessions = default").settings.restoreSessions)
    }

    @Test func reportsBadValuesWithLineNumbers() {
        let keys = ["font-size = 500", "cursor-style = wobble", "cursor-style-blink = maybe", "scrollback-lines = -1",
                    "scrollback-limit = x", "macos-option-as-alt = up", "copy-on-select = sometimes", "confirm-close = perhaps",
                    "restore-sessions = sure", "notify-on-command-finish = loud", "notify-on-command-finish-after = soon",
                    "notify-on-agent = x", "bell-sound = x", "battery-saver = x", "background-opacity = 0.01", "window-padding = 900",
                    "quick-terminal-hotkey = x", "double-shift-search = x", "keybind = cmd+t=new_tab", "lonely"]
        var (s, diags) = ConfigFile.parse(keys.joined(separator: "\n"))
        // The key binding is kept as written, also when it cannot be used.
        #expect(s.keybinds == ["cmd+t=new_tab"])
        s.keybinds = []
        #expect(s == Settings())
        #expect(diags.count == keys.count)
        #expect(diags.map(\.line) == Array(1...keys.count))
        #expect(diags[0].message == "Invalid value “500” for font-size")
        #expect(diags[18].message == "Unknown action “new_tab”; in Splashdown it is called “new_shell”")
        #expect(diags[19].message == "Unknown setting “lonely” (ignored)")
    }

    @Test func loadSaveAndGhosttyImport() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        #expect(ConfigFile.load(paths: paths) == Settings())
        var s = Settings()
        s.fontSize = 16
        try ConfigFile.save(s, paths: paths)
        #expect(ConfigFile.load(paths: paths).fontSize == 16)

        let result = ConfigFile.importGhostty("font-size = 18\ntheme = Nord\nkeybind = ctrl+a=x\nfont-thicken = true\n", into: Settings())
        #expect(result.settings.fontSize == 18)
        #expect(result.settings.theme == "Nord")
        #expect(result.imported == 2)
        #expect(result.skipped.count == 2)
        let candidates = ConfigFile.ghosttyConfigCandidates(home: "/h")
        #expect(candidates == ["/h/.config/ghostty/config", "/h/Library/Application Support/com.mitchellh.ghostty/config"])
    }
}

@Suite struct ThemeTests {
    @Test func hexParsingAndFormatting() {
        #expect(RGB(hex: "#ff8000")?.hex == "#ff8000")
        #expect(RGB(hex: "FFF")?.hex == "#ffffff")
        #expect(RGB(hex: " #000 ")?.hex == "#000000")
        #expect(RGB(hex: "#12345") == nil)
        #expect(RGB(hex: "zzzzzz") == nil)
        #expect(RGB(hex: "") == nil)
    }

    @Test func luminanceContrastAndMix() {
        let white = RGB(hex: "#fff")!, black = RGB(hex: "#000")!
        #expect(abs(white.contrast(with: black) - 21) < 0.001)
        #expect(abs(black.contrast(with: white) - 21) < 0.001)
        #expect(black.luminance == 0)
        #expect(white.mixed(with: black, amount: 0.5).hex == "#808080")
        #expect(RGB(r: 1, g: 0, b: 0).hex == "#ff0000")
    }

    @Test func builtInThemesAreCompleteAndReadable() {
        #expect(TerminalTheme.builtIn.count >= 10)
        #expect(Set(TerminalTheme.builtIn.map(\.name)).count == TerminalTheme.builtIn.count)
        for theme in TerminalTheme.builtIn {
            #expect(theme.ansi.count == 16)
            // Solarized keeps its published colours, which sit a little under WCAG AA.
            let floor = theme.name.hasPrefix("Solarized") ? 4.0 : 4.5
            #expect(theme.foreground.contrast(with: theme.background) >= floor, "\(theme.name) body text contrast")
        }
        #expect(TerminalTheme.named("Splashdown Dark").isDark)
        #expect(!TerminalTheme.named("splashdown light").isDark)
        #expect(TerminalTheme.named("No Such Theme") == TerminalTheme.fallback)
    }

    @Test func parsesGhosttyThemeFilesAndFolders() throws {
        let text = """
        palette = 0=#111111
        palette = 15=#eeeeee
        palette = 99=#ffffff
        palette = nonsense
        background = #101010
        foreground = f0f0f0
        cursor-color = #ff0000
        selection-background = #333333
        font-size = 12
        """
        let theme = try #require(TerminalTheme.parseGhostty(name: "Mine", text: text))
        #expect(theme.name == "Mine")
        #expect(theme.background.hex == "#101010")
        #expect(theme.foreground.hex == "#f0f0f0")
        #expect(theme.cursor.hex == "#ff0000")
        #expect(theme.selection.hex == "#333333")
        #expect(theme.ansi[0].hex == "#111111")
        #expect(theme.ansi[15].hex == "#eeeeee")
        #expect(theme.ansi[1] == TerminalTheme.fallback.ansi[1])
        #expect(TerminalTheme.parseGhostty(name: "Empty", text: "font-size = 3\ncursor-color = #fff") == nil)

        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try text.write(to: dir.appendingPathComponent("Zeta"), atomically: true, encoding: .utf8)
        try "background = #fafafa".write(to: dir.appendingPathComponent("Alpha"), atomically: true, encoding: .utf8)
        try "not a theme".write(to: dir.appendingPathComponent("Broken"), atomically: true, encoding: .utf8)
        try text.write(to: dir.appendingPathComponent(".hidden"), atomically: true, encoding: .utf8)
        let loaded = TerminalTheme.loadUserThemes(directories: ["/nonexistent/themes", dir.path])
        #expect(loaded.map(\.name) == ["Alpha", "Zeta"])
        #expect(TerminalTheme.named("alpha", extra: loaded).background.hex == "#fafafa")
    }
}
