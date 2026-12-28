@testable import SplashdownCore
import Foundation
import Testing

/// The renames of 2026-11-29 (Action List became Inbox, Token Stats became Usage, Top Menu became
/// Toolbar, `quick-terminal-hotkey` became `show-hide-hotkey`): what a user saved under the old
/// names still loads and behaves the same, and Splashdown writes the new names.
@Suite struct RenamedNamesTests {
    static let old = """
    font-size = 14
    quick-terminal-hotkey = false
    toolbar-hidden = actions,tokens
    keybind = cmd+shift+j=toggle_token_stats
    keybind = cmd+shift+y=toggle_action_list
    """
    static let new = """
    font-size = 14
    show-hide-hotkey = false
    toolbar-hidden = inbox,usage
    keybind = cmd+shift+j=toggle_usage
    keybind = cmd+shift+y=toggle_inbox
    """

    @Test func aSettingsFileWithTheOldNamesLoadsTheSame() {
        let (was, wasDiags) = ConfigFile.parse(RenamedNamesTests.old)
        let (now, nowDiags) = ConfigFile.parse(RenamedNamesTests.new)
        #expect(wasDiags.isEmpty && nowDiags.isEmpty)
        #expect(!was.showHideHotkey && !now.showHideHotkey)
        #expect(Settings().showHideHotkey)
        #expect(was.toolbarItems == Set(ToolbarItem.allCases).subtracting([.actions, .tokens]))
        #expect(was.toolbarItems == now.toolbarItems)
        // The lines are kept as written; the bindings they make are the same.
        #expect(was.keybinds == ["cmd+shift+j=toggle_token_stats", "cmd+shift+y=toggle_action_list"])
        let a = KeyBindingSet.resolve(was.keybinds), b = KeyBindingSet.resolve(now.keybinds)
        #expect(a.problems.isEmpty && b.problems.isEmpty)
        #expect(a.set == b.set)
        #expect(a.set.triggers(for: "toggle_usage").map(\.display) == ["⇧⌘J", "⇧⌘K"])
        #expect(a.set.triggers(for: "toggle_inbox").map(\.display) == ["⇧⌘Y", "⇧⌘A"])
        #expect(a.set.action(for: try! KeyTrigger.parse("cmd+shift+j")) == "toggle_usage")
    }

    @Test func theNewNamesAreTheOnesWritten() {
        var s = Settings()
        s.showHideHotkey = false
        s.toolbarItems = Set(ToolbarItem.allCases).subtracting([.actions, .tokens])
        let text = ConfigFile.serialize(s)
        #expect(text.contains("show-hide-hotkey = false\n"))
        #expect(text.contains("toolbar-hidden = inbox,usage\n"))
        #expect(!text.contains("quick-terminal") && !text.contains("actions") && !text.contains("tokens"))
        #expect(ConfigFile.parse(text).settings == s)
        #expect(ToolbarItem.allCases.map(\.configName) == ["single", "multi", "overview", "prompts", "dictate", "improve", "inbox", "usage", "skills", "todos", "search"])
        for item in ToolbarItem.allCases {
            #expect(ToolbarItem(configName: item.configName) == item)
            #expect(ToolbarItem(configName: item.rawValue) == item) // `actions`, `tokens`: the names until 2026-11-29
        }
        #expect(ToolbarItem(configName: "bogus") == nil)
        #expect(ToolbarItem.actions.title == "Inbox" && ToolbarItem.tokens.title == "Usage")
    }

    @Test func savingLeavesOldLinesAloneUntilTheirSettingChanges() {
        // Another setting changes: the lines with old names stay exactly as they were.
        var s = ConfigFile.parse(RenamedNamesTests.old).settings
        s.fontSize = 16
        #expect(ConfigFile.patch(RenamedNamesTests.old + "\n", with: s) == RenamedNamesTests.old.replacingOccurrences(of: "font-size = 14", with: "font-size = 16") + "\n")
        // The setting itself changes: its line is rewritten in place under the new name, not added a second time.
        s.showHideHotkey = true
        s.toolbarItems.insert(.tokens)
        let patched = ConfigFile.patch(RenamedNamesTests.old + "\n", with: s)
        #expect(patched == """
        font-size = 16
        show-hide-hotkey = true
        toolbar-hidden = inbox
        keybind = cmd+shift+j=toggle_token_stats
        keybind = cmd+shift+y=toggle_action_list

        """)
        #expect(ConfigFile.parse(patched).settings == s)
    }

    @Test func settingsKeysReplacesALineWrittenWithTheOldName() throws {
        let start = "keybind = cmd+shift+j=toggle_token_stats\n"
        // Recording another shortcut for Usage takes the old line away and writes the new name.
        let changed = ConfigFile.settingKeys(start, action: "toggle_usage", to: [try KeyTrigger.parse("cmd+shift+y")])
        #expect(changed == "keybind = cmd+shift+k=unbind\nkeybind = cmd+shift+y=toggle_usage\n")
        // Asked for by the old name, the same happens.
        #expect(ConfigFile.settingKeys(start, action: "toggle_token_stats", to: [try KeyTrigger.parse("cmd+shift+y")]) == changed)
        // Back to the defaults: nothing is left.
        #expect(ConfigFile.settingKeys(start, action: "toggle_usage", to: nil) == "\n")
    }

    @Test func actionNamesAndTitles() throws {
        #expect(KeyActions.aliases == ["toggle_action_list": "toggle_inbox", "toggle_token_stats": "toggle_usage"])
        for (old, now) in KeyActions.aliases {
            #expect(KeyActions.byName[old] == nil && KeyActions.byName[now] != nil)
            #expect(KeyActions.canonical(old) == now && KeyActions.canonical(now) == now)
            #expect(try KeyBindingSet.parseLine("cmd+shift+j=\(old)") == .bind(try KeyTrigger.parse("cmd+shift+j"), now))
        }
        #expect(KeyActions.byName["toggle_inbox"]?.title == "Inbox")
        #expect(KeyActions.byName["toggle_usage"]?.title == "Usage")
        // The dotted ids of menus and Search Everything did not change.
        #expect(KeyActions.byCommand["panel.actions"]?.name == "toggle_inbox")
        #expect(KeyActions.byCommand["panel.tokens"]?.name == "toggle_usage")
        let table = KeyActions.readmeTable()
        #expect(table.contains("| Inbox | `⇧⌘A` | `toggle_inbox` |"))
        #expect(table.contains("| Usage | `⇧⌘K` | `toggle_usage` |"))
        #expect(!table.contains("action_list") && !table.contains("token_stats"))
        #expect(ActionKind.commandFinished.label == "Command finished")
        #expect(SearchCategory.actions.title == "Inbox")
    }

    @Test func workspaceFindsEveryContextCommandAndEveryContext() {
        // Search Everything matches a command's keywords: "workspace" for everything about contexts,
        // and the names Inbox and Usage had before.
        let contextActions = KeyActions.all.filter { $0.group == .contexts }
        #expect(contextActions.count == 14)
        #expect(contextActions.allSatisfy { $0.keywords == "workspace" })
        #expect(KeyActions.all.filter { $0.group != .contexts }.allSatisfy { !$0.keywords.contains("workspace") })
        #expect(KeyActions.byName["toggle_inbox"]?.keywords == "action list")
        #expect(KeyActions.byName["toggle_usage"]?.keywords == "token stats")
        let commands = KeyActions.all.filter(\.inSearch).map {
            SearchItem(id: "command:\($0.command)", category: .commands, title: $0.title, symbol: $0.symbol, target: .command($0.command), keywords: $0.keywords)
        }
        let found = Set(SearchEngine.search("workspace", in: commands, limit: 200).map(\.id))
        #expect(found == ["command:context.new", "command:context.edit", "command:context.delete", "command:context.next", "command:context.previous"])
        #expect(SearchEngine.search("action list", in: commands).first?.item.title == "Inbox")
        #expect(SearchEngine.search("token stats", in: commands).first?.item.title == "Usage")

        var ws = Workspace()
        ws.contexts = [WorkContext(id: "r1", name: "Checkout"), WorkContext(id: "r2", name: "Staging")]
        ws.sessions = [SessionSpec(id: "s1", contextID: "r1", kind: .shell, name: "zsh")]
        let items = SearchEngine.items(snapshot: Snapshot(workspace: ws))
        #expect(SearchEngine.search("workspace", in: items).map(\.id).sorted() == ["context:r1", "context:r2"])
        #expect(KeyActionGroup.contexts.title == "Contexts (Workspaces)")
        #expect(KeyActions.menus.map(\.title).contains("Context (Workspace)"))
    }
}
