@testable import SplashdownCore
import Foundation
import Testing

@Suite struct BarSettingsTests {
    @Test func defaultsShowEveryButtonButInboxAndTodos() {
        let s = Settings()
        // Inbox and Todos are opt-in; everything else, Skills too, is shown.
        #expect(s.toolbarItems == Set(ToolbarItem.allCases).subtracting([.actions, .todos]))
        #expect(s.shows(.skills))
        #expect(ConfigFile.parse("").settings.toolbarItems == ToolbarItem.shownByDefault)
        #expect(s.toolbarRows == 1)
        #expect(s.sessionRowStyle == .standard)
        #expect(!s.sessionKindIcon)
        #expect(s.sessionProjectIcon)
        #expect(s.sidebarGit)
    }

    @Test func barSettingsRoundTripThroughTheFile() {
        var s = Settings()
        s.toolbarItems = [.search, .actions]
        s.toolbarRows = 2
        s.sessionRowStyle = .compact
        s.sessionKindIcon = true
        s.sessionProjectIcon = false
        s.sidebarGit = false
        let text = ConfigFile.serialize(s)
        #expect(text.contains("toolbar-hidden = single,multi,overview,prompts,dictate,improve,usage,skills,todos"))
        #expect(text.contains("session-row-style = compact"))
        let (back, diags) = ConfigFile.parse(text)
        #expect(diags.isEmpty)
        #expect(back == s)
    }

    /// The bar's order from the left, as the owner asked for it; the view lays the buttons out in this order.
    @Test func theBarReadsSingleMultiOverviewPromptsDictateImproveAndSearchLast() {
        #expect(ToolbarItem.allCases == [.single, .multi, .overview, .prompts, .dictate, .improve, .actions, .tokens, .skills, .todos, .search])
        // Added after `toolbar-hidden` lists were written, so they show in a file that does not name them.
        #expect(ConfigFile.parse("toolbar-hidden = tokens").settings.shows(.single))
        #expect(ConfigFile.parse("toolbar-hidden = tokens").settings.shows(.multi))
        #expect(ConfigFile.parse("toolbar-hidden = single,multi").settings.toolbarItems == Set(ToolbarItem.allCases).subtracting([.single, .multi]))
    }

    @Test func singleIsTheDefaultLayoutAndMultiIsKeptInTheFile() {
        #expect(Settings().layoutMode == .single)
        var s = Settings()
        s.layoutMode = .multi
        let text = ConfigFile.serialize(s)
        #expect(text.contains("layout-mode = multi"))
        #expect(ConfigFile.parse(text).settings.layoutMode == .multi)
        let (bad, diags) = ConfigFile.parse("layout-mode = tiles")
        #expect(bad.layoutMode == .single)
        #expect(diags.count == 1)
    }

    @Test func noButtonsAndBadValuesAreUnderstood() {
        let all = ToolbarItem.allCases.map(\.rawValue).joined(separator: ",")
        let (s, diags) = ConfigFile.parse("toolbar-hidden = \(all)\ntoolbar-rows = 3\nsession-row-style = huge\ntoolbar-hidden = actions,bogus\nsession-row-style = medium")
        #expect(s.toolbarRows == 1)
        #expect(s.sessionRowStyle == .medium)
        #expect(diags.count == 2)
        #expect(s.toolbarItems == Set(ToolbarItem.allCases).subtracting([.actions]))
        var none = Settings()
        none.toolbarItems = []
        #expect(ConfigFile.parse(ConfigFile.serialize(none)).settings.toolbarItems.isEmpty)
        // Nothing hidden: every button, also ones added later.
        #expect(ConfigFile.parse("toolbar-hidden =").settings.toolbarItems == Set(ToolbarItem.allCases))
        #expect(ConfigFile.parse("toolbar-hidden = tokens").settings.toolbarItems == Set(ToolbarItem.allCases).subtracting([.tokens]))
    }
}

@Suite struct EntryScopeTests {
    @Test func scopeIsSystemSplashdownOrOneContext() {
        var alias = AliasEntry(name: "k", value: "kubectl")
        #expect(alias.scope == .splashdown)
        alias.scope = .system
        #expect(alias.system && alias.contextID == nil)
        alias.scope = .context("c1")
        #expect(!alias.system && alias.contextID == "c1")
        // System-wide never goes with a context.
        #expect(EnvEntry(contextID: "c1", system: true).system == false)
    }

    @Test func systemIsSavedAndOlderFilesReadAsSplashdownOnly() throws {
        let env = EnvEntry(name: "EDITOR", value: "nvim", system: true)
        let back = try JSONDecoder().decode(EnvEntry.self, from: JSONEncoder().encode(env))
        #expect(back.system)
        let old = try JSONDecoder().decode(SecretEntry.self, from: Data(#"{"id":"s","name":"T","enabled":true}"#.utf8))
        #expect(!old.system && old.scope == .splashdown)
        let contradictory = try JSONDecoder().decode(AliasEntry.self, from: Data(#"{"id":"a","name":"k","value":"x","realmID":"c","system":true}"#.utf8))
        #expect(!contradictory.system)
    }

    @Test func systemEntriesAlsoApplyInEveryContext() {
        let env = [EnvEntry(name: "A", value: "1", system: true), EnvEntry(name: "B", value: "2"), EnvEntry(name: "C", value: "3", contextID: "c1")]
        #expect(AliasEnvFile.envDictionary(env, contextID: "c1") == ["A": "1", "B": "2", "C": "3"])
        #expect(AliasEnvFile.systemEnv(env).map(\.name) == ["A"])
    }
}

@Suite struct ZshrcBlockTests {
    @Test func blockHasOnlyEveryTerminalEntriesAndRunsInEveryShell() throws {
        let aliases = [AliasEntry(name: "gs", value: "git status", system: true), AliasEntry(name: "inside", value: "echo no")]
        let env = [EnvEntry(name: "SYS_VAR", value: "it's here", system: true), EnvEntry(name: "LOCAL_VAR", value: "no"),
                   EnvEntry(name: "TOKEN", value: "a'b $c", secret: true, system: true)]
        let body = ZshrcBlock.body(aliases: aliases, env: env)
        #expect(!body.contains("LOCAL_VAR") && !body.contains("inside"))
        let rc = ZshrcBlock.applying(body: body, to: "export MINE=1\n")!
        let url = tempDir("zshrc").appendingPathComponent(".zshrc")
        try rc.write(to: url, atomically: true, encoding: .utf8)
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            // Inside a Splashdown session too (a nested shell, tmux): Splashdown's own entries load after it.
            for session in ["unset SPLASHDOWN_SESSION_ID", "SPLASHDOWN_SESSION_ID=x"] {
                let out = try runShell(shell, "\(session); . '\(url.path)'; echo \"[$SYS_VAR][$TOKEN][$MINE]\"; alias gs")
                #expect(out.contains("[it's here][a'b $c][1]"), "\(shell): \(out)")
                #expect(out.contains("git status"), "\(shell): \(out)")
            }
        }
    }

    @Test func blockIsAddedOnceReplacedAndTakenOut() {
        let rc = "export PATH=$HOME/bin:$PATH"
        let body = ZshrcBlock.body(aliases: [AliasEntry(name: "gs", value: "git status", system: true)], env: [])
        let once = ZshrcBlock.applying(body: body, to: rc)!
        #expect(once.hasPrefix(rc + "\n\n" + ZshrcBlock.begin))
        #expect(ZshrcBlock.applying(body: body, to: once) == nil)
        #expect(ZshrcBlock.body(in: once) == body)
        let other = ZshrcBlock.body(aliases: [AliasEntry(name: "gl", value: "git log", system: true)], env: [])
        let replaced = ZshrcBlock.applying(body: other, to: once)!
        #expect(replaced.components(separatedBy: ZshrcBlock.begin).count == 2 && replaced.contains("git log") && !replaced.contains("git status"))
        // Nothing marked: the block goes, and the file is as it was.
        #expect(ZshrcBlock.applying(body: "", to: once) == rc + "\n")
        #expect(ZshrcBlock.applying(body: "", to: rc) == nil)
        #expect(ZshrcBlock.body(aliases: [], env: []).isEmpty)
    }

    @Test func handEditsAreReadAndExpandingLinesKeptAsWritten() {
        let body = """
        export EDITOR=nvim
        export NAME='it'\\''s'
        export PATH="$HOME/bin:$PATH"
        export GREETING="hello"
        alias -- gs='git status'
        alias ll="ls -la"
        # my note
        source ~/.cargo/env
        alias ll2=ls{,-la}
        export BANG="a!b"
        export SPACED= bar
        """
        let parsed = ZshrcBlock.parse(body)
        #expect(parsed.env.map(\.name) == ["EDITOR", "NAME", "GREETING"])
        #expect(parsed.env.map(\.value) == ["nvim", "it's", "hello"])
        #expect(parsed.aliases.map(\.name) == ["gs", "ll"] && parsed.aliases.map(\.value) == ["git status", "ls -la"])
        #expect(parsed.kept == ["export PATH=\"$HOME/bin:$PATH\"", "# my note", "source ~/.cargo/env", "alias ll2=ls{,-la}", "export BANG=\"a!b\"",
                                "export SPACED= bar"])
        // Written again, the kept lines are still there word for word, in their place.
        let again = ZshrcBlock.body(aliases: [], env: [EnvEntry(name: "EDITOR", value: "nvim", system: true)], layout: parsed.layout)
        #expect(again.hasPrefix("export EDITOR=nvim\nexport PATH=\"$HOME/bin:$PATH\"\n# my note\nsource ~/.cargo/env"))
    }

    @Test func anIfOfTheUsersOwnInsideTheBlockStaysWhole() throws {
        let body = """
        export A=1
        if [ -d ~/bin ]; then
          export PATH=~/bin:$PATH
        fi
        if [[ -n $X ]] { echo hi }
        if command -v pyenv >/dev/null; then eval "$(pyenv init -)"; fi
        """
        let parsed = ZshrcBlock.parse(body)
        #expect(parsed.kept == ["if [ -d ~/bin ]; then", "  export PATH=~/bin:$PATH", "fi", "if [[ -n $X ]] { echo hi }",
                                "if command -v pyenv >/dev/null; then eval \"$(pyenv init -)\"; fi"])
        let again = ZshrcBlock.body(aliases: [], env: parsed.env.map { var e = $0; e.system = true; return e }, layout: parsed.layout)
        #expect(again == body)
        let url = tempDir("ifs").appendingPathComponent(".zshrc")
        try ZshrcBlock.applying(body: again, to: "")!.write(to: url, atomically: true, encoding: .utf8)
        let out = try runShell("/bin/zsh", ". '\(url.path)' && echo \"ok[$A]\"")
        #expect(out.contains("ok[1]"), "\(out)")
    }

    @Test func markersLineEndsAndOrderAreHandled() {
        // The end marker deleted by hand: a new block is added, and the user's lines below the old
        // begin marker are never taken for the block's.
        let orphan = "\(ZshrcBlock.begin)\nexport MINE=1\nalias mine=ls\n"
        #expect(ZshrcBlock.body(in: orphan) == nil)
        let once = ZshrcBlock.applying(body: "export X=1", to: orphan)!
        let twice = ZshrcBlock.applying(body: "export Y=1", to: once)!
        #expect(twice.contains("export MINE=1\nalias mine=ls") && twice.contains("Y=1") && !twice.contains("X=1"))
        // A stray end marker above the block does not hide it.
        let strayEnd = "\(ZshrcBlock.end)\nexport MINE=1\n"
        let added = ZshrcBlock.applying(body: "export X=1", to: strayEnd)!
        #expect(ZshrcBlock.body(in: added) == "export X=1")
        #expect(ZshrcBlock.applying(body: "export X=1", to: added) == nil)
        // Lines keep their order, so one that overrides another still comes after it.
        let ordered = ZshrcBlock.parse("export EDITOR=\"$(command -v nvim)\"\nexport EDITOR=vim")
        let rewritten = ZshrcBlock.body(aliases: [], env: [EnvEntry(name: "EDITOR", value: "vim", system: true)], layout: ordered.layout)
        #expect(rewritten.range(of: "nvim")!.lowerBound < rewritten.range(of: "EDITOR=vim")!.lowerBound)
        // A name written twice: the last line counts in the shell, so it is the one managed.
        let dup = ZshrcBlock.parse("alias gs=a\nalias gs=b")
        #expect(dup.aliases.map(\.value) == ["b"] && dup.kept == ["alias gs=a"])
        var changed = dup.aliases
        changed[0].value = "c"
        #expect(ZshrcBlock.body(aliases: changed, env: [], layout: dup.layout) == "alias gs=a\nalias -- gs=c")
        // Deleted in Settings: the earlier line goes too, or gs would still be defined.
        #expect(ZshrcBlock.body(aliases: [], env: [], layout: ZshrcBlock.parse("alias gs=a\n# x\nalias gs=b").layout) == "# x")
        // zsh expands = after a colon in an assignment: quoted when written, and not managed when read.
        #expect(ShellQuote.quote("a:=ls") == "'a:=ls'")
        #expect(ZshrcBlock.parse("export X=p:=git").env.isEmpty)
        // Indented, inside something of the user's: not on its own, so kept.
        let inIf = ZshrcBlock.parse("if [[ $HOST == work ]]; then\n  export PROXY=x\nfi")
        #expect(inIf.env.isEmpty && inIf.kept.count == 3)
        // Windows line ends: the block goes in and out without leaving blank lines behind.
        let crlf = "export MINE=1\r\n"
        let withBlock = ZshrcBlock.applying(body: "export X=1\nexport Y=2", to: crlf)!
        #expect(!withBlock.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(ZshrcBlock.parse(ZshrcBlock.body(in: withBlock)!).env.map(\.value) == ["1", "2"])
        #expect(ZshrcBlock.applying(body: "", to: withBlock) == crlf)
        // A value starting with = is quoted, and so read back as the same value.
        #expect(ShellQuote.quote("=foo") == "'=foo'")
        let eq = ZshrcBlock.body(aliases: [], env: [EnvEntry(name: "X", value: "=foo", system: true)])
        #expect(ZshrcBlock.parse(eq).env.first?.value == "=foo")
        // zsh expands a leading = to a command's path: not a plain value.
        #expect(ZshrcBlock.parse("export MYLS==ls").kept == ["export MYLS==ls"])
    }

    @Test func valuesOverSeveralLinesStayOutOfTheBlock() {
        let body = ZshrcBlock.body(aliases: [AliasEntry(name: "two", value: "echo a\necho b", system: true)],
                                   env: [EnvEntry(name: "ONE", value: "x", system: true), EnvEntry(name: "KEY", value: "-----BEGIN\nabc\n-----END", system: true)])
        #expect(body.contains("ONE=x") && !body.contains("two") && !body.contains("KEY") && !body.contains("BEGIN"))
    }

    @Test func linesAsWrittenStayAsWrittenUntilTheirValueChanges() {
        let block = "alias ll=\"ls -la\"\n\n# work\nexport  EDITOR=nvim\n\nexport API_TOKEN=abc"
        let parsed = ZshrcBlock.parse(block)
        #expect(parsed.aliases.allSatisfy(\.system) && parsed.env.allSatisfy(\.system))
        #expect(parsed.env.first { $0.name == "API_TOKEN" }?.secret == true && parsed.env.first { $0.name == "EDITOR" }?.secret == false)
        // Nothing changed: the same text, blank lines and spacing and all.
        #expect(ZshrcBlock.body(aliases: parsed.aliases, env: parsed.env, layout: parsed.layout) == block)
        // One value changed: only that line is written anew.
        var env = parsed.env
        env[0].value = "vim"
        #expect(ZshrcBlock.body(aliases: parsed.aliases, env: env, layout: parsed.layout) == block.replacingOccurrences(of: "export  EDITOR=nvim", with: "export EDITOR=vim"))
        // Deleted in Settings: the line goes, the others stay.
        #expect(ZshrcBlock.body(aliases: [], env: parsed.env, layout: parsed.layout) == "# work\nexport  EDITOR=nvim\n\nexport API_TOKEN=abc")
    }
}
