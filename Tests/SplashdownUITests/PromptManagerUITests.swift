import SplashdownCore
import Foundation
import Testing

private extension AppDriver {
    var prompts: [[String: Any]] { state["prompts"] as? [[String: Any]] ?? [] }
    func prompt(_ title: String) -> [String: Any]? { prompts.first { $0["title"] as? String == title } }
    var promptList: [String] { state["promptList"] as? [String] ?? [] }
    var promptFolders: [[String: Any]] { state["promptFolders"] as? [[String: Any]] ?? [] }
    var responderClass: String { (try? call(["cmd": "focusedText"])["class"] as? String) ?? "" }

    func openPrompts() async {
        await click("toolbar.prompts") { bool("showPrompts") }
        await wait("the terminal to give up the keyboard") { !bool("firstResponderIsTerminal") }
    }

    /// Clicks a control that is already on screen and staying put, without first watching it for a
    /// moment to see that it has stopped moving, as `click` does for panels that slide in. That
    /// moment, spent on every click, was most of these tests' time. If the press has no effect (the
    /// first click in a window that is not key can be spent on making it key), `click` takes over.
    func tap(_ id: String, until done: () -> Bool) async {
        if press(id) {
            let deadline = Date().addingTimeInterval(0.8)
            while Date() < deadline {
                if done() { return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await click(id, until: done)
    }
}

@Suite struct PromptManagerUITests {
    @Test func promptsAreWrittenFiledAndTypedIntoSessions() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()

        await app.openPrompts()
        // A first launch comes with a few examples in nested folders.
        #expect(app.promptList == ["Review my changes", "Explain this error", "Write tests for…"])
        #expect(app.promptFolders.map { $0["path"] as? String } == ["Examples", "Examples / Review"])
        #expect(app.string("selectedPrompt") == "Review my changes")

        // A new folder is named as soon as it is made.
        await app.tap("prompts.newfolder") { app.bool("renamingPromptFolder") }
        await app.waitTextField()
        app.key("a", "cmd")
        app.type("Deploy")
        app.enter()
        await app.wait("folder named") { app.promptFolders.contains { $0["name"] as? String == "Deploy" } && !app.bool("renamingPromptFolder") }
        #expect(app.string("promptScope").hasPrefix("folder:"))
        #expect(app.promptList.isEmpty)

        // A new prompt lands in the folder being shown; Return in the title moves on to the text.
        await app.tap("prompts.new") { app.string("selectedPrompt") == "New Prompt" }
        await app.waitTextField()
        app.type("Ship it")
        app.enter()
        await app.wait("text has the keyboard") { app.responderClass.contains("TextView") }
        app.type("echo shipped-$((6*7))")
        await app.wait("prompt saved") { app.prompt("Ship it")?["body"] as? String == "echo shipped-$((6*7))" }
        #expect(app.prompt("Ship it")?["folder"] as? String == "Deploy")
        #expect(app.promptList == ["Ship it"])
        // Nothing lies on top of the editor: a click there reaches the text itself.
        let reached = try app.call(["cmd": "hit", "id": "prompt.body"])["views"] as? [String] ?? []
        #expect(reached.first?.contains("TextView") == true)
        #expect((try app.call(["cmd": "hit", "id": "no.such.control"])["views"] as? [String])?.isEmpty == true)

        // Dropped on a session in the sidebar it is typed there, and not sent.
        #expect(try app.call(["cmd": "promptDrop", "prompt": "Ship it", "session": shell])["ok"] as? Bool == true)
        await app.wait("typed into the shell") { app.serviceScreen(shell).contains { $0.contains("echo shipped-$((6*7))") } }
        #expect(app.string("toast").contains("Return sends it"))
        #expect(app.prompt("Ship it")?["uses"] as? Int == 1)
        // The session it went to is shown, with the keyboard in it.
        await app.wait("the session has the keyboard") {
            !app.bool("showPrompts") && app.string("focusedName") == shell && app.string("keyboardSession") == shell
        }
        await app.openPrompts()
        // The list and the editor say that it went there, and when.
        #expect((app.prompt("Ship it")?["sent"] as? String)?.hasPrefix("Inserted in “\(shell)” ") == true)
        #expect((app.prompt("Ship it")?["sentShort"] as? String)?.hasPrefix("Inserted ") == true)
        #expect((try app.call(["cmd": "hit", "id": "prompt.sent"])["views"] as? [String])?.isEmpty == false)
        // Had it been sent, the shell would have printed the answer long ago: since the text showed up,
        // the keyboard moved and the manager opened again, which takes far longer than an `echo`.
        #expect(!app.serviceScreen(shell).contains { $0.contains("shipped-42") })
        // Dropped with Option held it is sent as well.
        _ = try app.call(["cmd": "promptDrop", "prompt": "Ship it", "session": shell, "submit": true])
        await app.wait("ran in the shell") { app.serviceScreen(shell).contains { $0.contains("shipped-42") } }
        #expect(app.string("toast").hasPrefix("Sent to"))
        await app.wait("back in the session") { !app.bool("showPrompts") && app.string("keyboardSession") == shell }
        await app.openPrompts()
        let sent = app.prompt("Ship it")?["sent"] as? String ?? ""
        #expect(sent.hasPrefix("Sent to “\(shell)” ") && !sent.contains("edited"), "\(sent)")
        // Changing the text afterwards shows; putting it back takes the remark away again.
        _ = try app.call(["cmd": "promptEdit", "prompt": "Ship it", "body": "echo shipped-$((6*7)) twice"])
        #expect((app.prompt("Ship it")?["sent"] as? String)?.hasSuffix(", edited since") == true)
        #expect((app.prompt("Ship it")?["sentShort"] as? String)?.hasSuffix(" · edited") == true)
        _ = try app.call(["cmd": "promptEdit", "prompt": "Ship it", "body": "echo shipped-$((6*7))"])
        #expect(app.prompt("Ship it")?["sent"] as? String == sent)

        // The fixed lists.
        await app.tap("prompts.scope.trash") { app.string("promptScope") == "trash" }
        #expect(app.promptList.isEmpty)
        await app.tap("prompts.scope.all") { app.string("promptScope") == "all" }
        #expect(app.promptList.count == 4)
        // Pinned and Recently Used are gone, and so are the pin and the row of buttons under the editor.
        let controls = Set((try app.call(["cmd": "ids"])["ids"] as? [String: Any] ?? [:]).keys)
        #expect(controls.isSuperset(of: ["prompts.scope.all", "prompts.scope.trash", "prompt.dictate", "prompt.variables"]))
        #expect(controls.isDisjoint(with: ["prompts.scope.pinned", "prompts.scope.recent", "prompt.pin", "prompt.insert"]))

        // Searching narrows the list and keeps a prompt selected.
        await app.tap("prompts.search") { app.responderClass.contains("FieldEditor") }
        app.type("shipped")
        await app.wait("filtered") { app.promptList == ["Ship it"] && app.string("selectedPrompt") == "Ship it" }
        app.key("a", "cmd")
        app.key("delete")
        await app.wait("filter cleared") { app.promptList.count == 4 }

        // Saved prompts are part of Search Everything.
        let found = try app.call(["cmd": "searchResults", "query": "Ship it", "category": "prompts"])["results"] as? [[String: Any]] ?? []
        #expect(found.first?["title"] as? String == "Ship it")
        #expect(found.first?["subtitle"] as? String == "Prompt Manager · Deploy")

        // Dropped once more: it is typed into the session, and that session is shown.
        _ = try app.call(["cmd": "promptDrop", "prompt": "Ship it", "session": shell])
        await app.wait("manager left") { !app.bool("showPrompts") }
        await app.wait("keyboard in the shell") { app.string("keyboardSession") == shell }
        #expect(await app.waitScreen("echo shipped-$((6*7))"))
        #expect(app.prompt("Ship it")?["uses"] as? Int == 3)

        // The library is a file in Splashdown's folder.
        let file = app.stateDir.appendingPathComponent("prompt-library.json")
        await app.wait("library written") { (try? String(contentsOf: file, encoding: .utf8))?.contains("Ship it") == true }

        // Deleting keeps the prompt for a while; it can be brought back.
        app.key("p", "cmd", "shift")
        await app.wait("manager open") { app.bool("showPrompts") && !app.bool("firstResponderIsTerminal") }
        #expect(app.string("selectedPrompt") == "Ship it")
        await app.tap("prompt.duplicate") { app.string("selectedPrompt") == "Ship it copy" }
        await app.tap("prompt.delete") { app.prompt("Ship it copy")?["deleted"] as? Bool == true }
        await app.tap("prompts.scope.trash") { app.string("promptScope") == "trash" }
        #expect(app.promptList == ["Ship it copy"])
        await app.tap("prompt.restore") { app.prompt("Ship it copy")?["deleted"] as? Bool == false }
        await app.wait("trash empty") { app.promptList.isEmpty }
        await app.tap("prompts.scope.all") { app.string("promptScope") == "all" }
        await app.click("prompts.row.Ship it copy") { app.string("selectedPrompt") == "Ship it copy" }
        await app.tap("prompt.delete") { app.prompt("Ship it copy")?["deleted"] as? Bool == true }
        await app.tap("prompts.scope.trash") { app.string("promptScope") == "trash" }
        await app.tap("prompts.emptytrash") { app.prompt("Ship it copy") == nil }

        // Escape closes the manager and the terminal has the keyboard again.
        app.key("escape")
        await app.wait("closed") { !app.bool("showPrompts") && app.string("keyboardSession") == shell }
        // Its prompts survive a restart of the app.
        app.quitApp()
        try app.launch()
        await app.wait("library reloaded") { app.prompt("Ship it")?["folder"] as? String == "Deploy" }
    }

    // Once two tests with the same start (a shell, a few prompts, the manager open); one app instead of two.
    @Test func theTextAfterEachPromptGoesWithEveryPromptVariablesAreAskedForAndFoldersRearranged() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        _ = try app.call(["cmd": "seed", "prompts": [["Hello", "echo body-line", ""],
                                                     ["Greet", "echo hello-{{name}}-{{mood:calm|wild}}-{{session_name}}", "Team/Hello"],
                                                     ["Plain", "echo plain-{{date}}", "Team"]]])
        #expect(app.promptFolders.map { $0["path"] as? String }.contains("Team / Hello"))
        await app.openPrompts()

        // With a folder shown, the New Folder button still makes one at the top level.
        await app.tap("prompts.folder.Examples") { app.string("promptScope").hasPrefix("folder:") }
        await app.tap("prompts.newfolder") { app.bool("renamingPromptFolder") }
        await app.waitTextField()
        app.key("a", "cmd")
        app.type("Bugs")
        app.enter()
        await app.wait("folder named") { app.promptFolders.contains { $0["name"] as? String == "Bugs" } && !app.bool("renamingPromptFolder") }
        #expect(app.promptFolders.first { $0["name"] as? String == "Bugs" }?["depth"] as? Int == 0)
        await app.tap("prompts.newfolder") { app.bool("renamingPromptFolder") }
        await app.waitTextField()
        app.key("a", "cmd")
        app.type("Ideas")
        app.enter()
        await app.wait("second named") { app.promptFolders.contains { $0["name"] as? String == "Ideas" } }
        #expect(app.promptFolders.first { $0["name"] as? String == "Ideas" }?["path"] as? String == "Ideas")

        // "After each prompt", under All Prompts: clicking it opens its sheet with the keyboard in the text.
        // It is the only such row: there is no "Before each prompt" among the controls on screen.
        let ids = Set((try app.call(["cmd": "ids"])["ids"] as? [String: Any] ?? [:]).keys)
        #expect(ids.contains("prompts.footer") && ids.contains("prompts.footer.toggle"))
        #expect(!ids.contains { $0.contains("header") })
        #expect(app.string("promptFooter").isEmpty)
        await app.tap("prompts.footer") { app.string("sheet") == "prompt-footer" }
        await app.waitTextField()
        app.type("echo footer-line")
        await app.wait("text kept") { app.string("promptFooter") == "echo footer-line" }
        await app.tap("prompts.after.done") { app.string("sheet").isEmpty }

        // Copying gives the prompt and the text after it.
        await app.tap("prompts.scope.all") { app.string("promptScope") == "all" }
        await app.click("prompts.row.Hello") { app.string("selectedPrompt") == "Hello" }
        await app.tap("prompt.copy") { app.string("clipboard") == "echo body-line\n\necho footer-line" }
        #expect(app.string("toast") == "Prompt copied, with the “After each prompt” text")
        // The editor marks that something is added.
        #expect((try app.call(["cmd": "hit", "id": "prompt.aftertext"])["views"] as? [String])?.isEmpty == false)

        // Sent to a session, the text comes after the prompt.
        _ = try app.call(["cmd": "promptDrop", "prompt": "Hello", "session": shell, "submit": true])
        #expect(await app.waitScreen("body-line"))
        #expect(await app.waitScreen("footer-line"))

        // The switch leaves the text out but keeps it.
        app.run("prompts")
        await app.wait("manager open again") { app.bool("showPrompts") }
        await app.click("prompts.row.Hello") { app.string("selectedPrompt") == "Hello" }
        await app.tap("prompts.footer.toggle") { !app.bool("promptFooterOn") }
        #expect(app.string("promptFooter") == "echo footer-line")
        await app.tap("prompt.copy") { app.string("clipboard") == "echo body-line" }
        #expect(app.string("toast") == "Prompt copied")
        #expect((try app.call(["cmd": "hit", "id": "prompt.aftertext"])["views"] as? [String])?.isEmpty == true)

        // Cleared while off, then written again: the new text is switched on, not hidden.
        await app.tap("prompts.footer") { app.string("sheet") == "prompt-footer" }
        await app.click("prompts.after.clear") { app.string("promptFooter").isEmpty }
        await app.tap("prompts.after.text") { app.bool("typingInTextField") || app.responderClass.contains("FieldEditor") || app.responderClass.contains("Text") }
        app.type("echo again")
        await app.wait("switched on by writing") { app.string("promptFooter") == "echo again" && app.bool("promptFooterOn") }
        // The switch in the sheet does the same as the one in the row.
        await app.tap("prompts.after.toggle") { !app.bool("promptFooterOn") }
        await app.tap("prompts.after.done") { app.string("sheet").isEmpty }
        // Switched back on in the row, the new text goes after the prompt, not before it; off again, it is left out.
        await app.tap("prompts.footer.toggle") { app.bool("promptFooterOn") }
        await app.tap("prompt.copy") { app.string("clipboard") == "echo body-line\n\necho again" }
        await app.tap("prompts.footer.toggle") { !app.bool("promptFooterOn") }
        await app.tap("prompt.copy") { app.string("clipboard") == "echo body-line" }

        // Variables, with the manager still open and the text after each prompt switched off.
        await app.tap("prompts.folder.Team") { app.string("promptScope").hasPrefix("folder:") }
        // A folder shows the prompts of the folders inside it too.
        #expect(Set(app.promptList) == ["Greet", "Plain"])
        await app.tap("prompts.folder.toggle.Team") { !app.promptFolders.isEmpty }
        await app.click("prompts.row.Greet") { app.string("selectedPrompt") == "Greet" }

        // A prompt with variables asks before it is typed; built-in ones fill themselves in.
        _ = try app.call(["cmd": "promptDrop", "prompt": "Greet", "session": shell])
        await app.wait("asks for the variables") { app.string("sheet").hasPrefix("fill-prompt") }
        await app.waitTextField()
        app.type("ada")
        await app.click("fill.option.mood.wild")
        await app.tap("fill.field.name") { app.responderClass.contains("FieldEditor") || app.bool("typingInTextField") }
        app.enter()
        await app.wait("typed and shown") { app.string("sheet").isEmpty && !app.bool("showPrompts") && app.string("keyboardSession") == shell }
        #expect(await app.waitScreen("echo hello-ada-wild-\(shell)"))
        app.enter()
        #expect(await app.waitScreen("hello-ada-wild-\(shell)"))

        // Escape cancels the question; nothing is typed.
        app.run("prompts")
        await app.wait("manager open") { app.bool("showPrompts") }
        _ = try app.call(["cmd": "promptDrop", "prompt": "Greet", "session": shell, "submit": true])
        await app.wait("asked") { app.string("sheet").hasPrefix("fill-prompt") }
        app.key("escape")
        await app.wait("cancelled") { app.string("sheet").isEmpty }
        #expect(app.bool("showPrompts"))
        #expect(app.prompt("Greet")?["uses"] as? Int == 1)

        // Dropping prompts and folders on folders rearranges them.
        #expect(try app.call(["cmd": "promptMove", "prompt": "Plain", "folder": "Hello"])["ok"] as? Bool == true)
        #expect(app.prompt("Plain")?["folder"] as? String == "Team / Hello")
        #expect(try app.call(["cmd": "promptMove", "moveFolder": "Team", "folder": "Hello"])["ok"] as? Bool == false) // into itself
        #expect(try app.call(["cmd": "promptMove", "moveFolder": "Hello"])["ok"] as? Bool == true) // to the top level
        #expect(app.promptFolders.first { $0["name"] as? String == "Hello" }?["depth"] as? Int == 0)
        #expect(try app.call(["cmd": "promptMove", "prompt": "Plain"])["ok"] as? Bool == true) // out of every folder
        #expect(app.prompt("Plain")?["folder"] as? String == "")

        // A session that is not running cannot take a prompt.
        _ = app.ctl("new", "--kind", "tool", "--name", "gone", "--", "true")
        await app.wait("tool exited") { app.session("gone")?["runState"] as? String == "exited" }
        _ = try app.call(["cmd": "promptDrop", "prompt": "Plain", "session": "gone"])
        await app.wait("refused") { app.string("toast").contains("not running") }
        #expect(app.prompt("Plain")?["uses"] as? Int == 0)

        // Opening Overview leaves the manager; choosing a session in the sidebar does too.
        app.key("o", "cmd", "shift")
        await app.wait("overview") { app.bool("showOverview") && !app.bool("showPrompts") }
        app.key("p", "cmd", "shift")
        await app.wait("manager again") { app.bool("showPrompts") && !app.bool("showOverview") }
        await app.click("session.\(shell)") { !app.bool("showPrompts") }
        await app.wait("keyboard back") { app.string("keyboardSession") == shell }
    }
}
