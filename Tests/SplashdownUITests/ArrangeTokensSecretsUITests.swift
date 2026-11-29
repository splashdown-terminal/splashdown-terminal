import SplashdownCore
import Foundation
import Testing

/// Stand-in for Claude Code: writes a transcript and reports through the real `splashdownctl`, as Claude Code does.
private let usageAgent = #"""
#!/bin/sh
sid="conv-$$"; t="$HOME/transcript-$sid.jsonl"
hook() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
answer() {
  printf '{"type":"assistant","requestId":"r-%s","timestamp":"%s","message":{"id":"%s","model":"claude-opus-5-5","usage":{"input_tokens":%s,"output_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s}}}\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" "$4" "$5" >> "$t"
}
hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"source\":\"startup\"}"
echo ready
while IFS= read -r line; do
  case "$line" in
    one) answer m1 10 200 3000 0
         hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"last_assistant_message\":\"done\"}";;
    two) answer m2 5 100 400 3010
         hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\"}";;
    status) printf '{"session_id":"%s","transcript_path":"%s","cost":{"total_cost_usd":0.42},"context_window":{"context_window_size":200000,"used_percentage":12.5},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":4102444800},"seven_day":{"used_percentage":41,"resets_at":%s}}}' "$sid" "$t" "$(( $(date +%s) + 172800 ))" | "$SPLASHDOWN_CTL" statusline;;
    quit) exit 0;;
  esac
  echo "did:$line"
done
"""#

@Suite struct ArrangeTokensSecretsUITests {
    @Test func sidebarArrangesByFolderTypeOrRecentChange() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let api = await app.newShell()
        app.command("mkdir -p work/api work/web/src && cd work/api")
        await app.wait("first folder") { (app.session(api)?["cwd"] as? String)?.hasSuffix("/work/api") == true }
        let src = await app.newShell()
        app.command("cd ../web/src")
        await app.wait("second folder") { (app.session(src)?["cwd"] as? String)?.hasSuffix("/work/web/src") == true }
        _ = app.ctl("new", "--kind", "service", "--name", "srv", "--cwd", app.userHome.appendingPathComponent("work/web").path, "--", "sleep 300")
        await app.wait("service") { (app.session("srv")?["cwd"] as? String)?.hasSuffix("/work/web") == true }

        // By type, as before: services above shells.
        #expect(app.string("arrange") == "type")
        #expect(app.state["sidebarOrder"] as? [String] == ["srv", api, src])

        // By folder: the folder structure the sessions work in, with nothing above their common parent.
        await app.click("arrange.folder") { app.string("arrange") == "folder" }
        let folders = (app.state["folders"] as? [[String: Any]] ?? []).map { "\($0["depth"] ?? "") \($0["label"] ?? "") \($0["count"] ?? "")" }
        #expect(folders == ["0 ~/work 0", "1 api 1", "1 web 1", "2 src 1"])
        #expect(app.state["sidebarOrder"] as? [String] == [api, "srv", src])
        // Rows are still clickable under their folder, and ⌘-numbers follow what is shown.
        await app.select("srv")
        app.key("1", "cmd")
        await app.wait("⌘1 is the first row shown") { app.string("focusedName") == api }
        app.key("3", "cmd")
        await app.wait("⌘3 is the third row shown") { app.string("focusedName") == src }

        // The choice is a setting, and is still there after a restart.
        #expect((try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)).contains("sidebar-arrange = folder"))
        app.quitApp()
        try app.launch()
        await app.wait("still by folder") { app.string("arrange") == "folder" && app.sessions.count == 3 }

        await app.click("arrange.type") { app.string("arrange") == "type" }
        #expect(app.state["sidebarOrder"] as? [String] == ["srv", api, src])
        // The same from the command list.
        app.run("arrange.folder")
        await app.wait("command") { app.string("arrange") == "folder" }

        // Recent: the session whose state changed last on top. A command finishing counts…
        await app.click("arrange.recent") { app.string("arrange") == "recent" }
        await app.select(api)
        app.command("true")
        await app.wait("finished command moves it up") { (app.state["sidebarOrder"] as? [String])?.first == api }
        await app.select(src)
        app.command("echo moved")
        await app.wait("the next one goes above it") { (app.state["sidebarOrder"] as? [String])?.prefix(2) == [src, api] }
        // …output alone does not: a loop printing in the background leaves the order as it is.
        await app.select(api)
        app.command("(for i in $(seq 1 30); do echo tick-$i; sleep 0.1; done) &")
        await app.wait("background loop started") { (app.state["sidebarOrder"] as? [String])?.first == api }
        await app.select(src)
        app.command("true")
        await app.wait("src on top") { (app.state["sidebarOrder"] as? [String])?.first == src }
        #expect(await app.waitScreen("tick-25", in: api))
        #expect((app.state["sidebarOrder"] as? [String])?.first == src)
        // ⌘1 is the top row here too, and dragging does not rearrange (the order is the sessions' own).
        app.key("1", "cmd")
        await app.wait("⌘1 is the top row") { app.string("focusedName") == src }
        #expect((try String(contentsOf: app.stateDir.appendingPathComponent("config"), encoding: .utf8)).contains("sidebar-arrange = recent"))
    }

    @Test func usagePanelShowsPlanUsageAndTheHeaviestSessions() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let bin = app.userHome.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try usageAgent.write(to: bin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
        chmod(bin.appendingPathComponent("claude").path, 0o755)

        // Claude started by typing its name into a shell.
        let light = await app.newShell()
        #expect(app.session(light)?["claude"] as? Bool == false)
        app.command("~/bin/claude")
        #expect(await app.waitScreen("ready"))
        await app.wait("recognised as Claude") { app.session(light)?["claude"] as? Bool == true }
        app.command("one")
        await app.wait("tokens counted") { app.session(light)?["tokens"] as? Int == 3210 }

        let heavy = await app.newShell()
        app.command("~/bin/claude")
        #expect(await app.waitScreen("ready", in: heavy))
        app.command("one")
        app.command("two")
        await app.wait("more tokens") { app.session(heavy)?["tokens"] as? Int == 6725 }
        #expect(app.state["topTokenSessions"] as? [String] == [heavy, light])

        // Plan usage arrives with Claude Code's status line.
        #expect(app.state["planFiveHour"] as? Double == -1)
        app.command("status")
        await app.wait("plan usage") { app.state["planFiveHour"] as? Double == 23.5 && app.state["planSevenDay"] as? Double == 41 }

        // The week's 41% is split between the two sessions by what each used, priced per kind of token.
        func share(_ name: String) -> Double { app.session(name)?["weekPercent"] as? Double ?? -1 }
        await app.wait("share of the week") { share(light) > 0 && abs(share(light) + share(heavy) - 41) < 0.001 }
        // Opus 5.5 per million: input 4, output 20, cache write 5, cache read 0.2.
        let first: Double = 40 + 4000 + 15000
        let second: Double = 20 + 2000 + 2000 + 602
        #expect(abs(share(light) - 41 * first / (2 * first + second)) < 0.001)

        // The button sits beside the Inbox and opens the panel; a row there goes to its session.
        await app.click("toolbar.tokens") { app.string("panel") == "tokens" }
        await app.click("tokens.top.2") { app.string("focusedName") == light }
        await app.click("tokens.top.1") { app.string("focusedName") == heavy }
        // The panel shows it for the selected session and for all open sessions together.
        await app.wait("share shown") {
            let ids = (try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any]
            return ids?["tokens.selected.week"] != nil && ids?["tokens.all.week"] != nil
        }
        await app.click("toolbar.actions") { app.string("panel") == "actions" }
        await app.click("toolbar.tokens") { app.string("panel") == "tokens" }
        await app.click("toolbar.tokens") { app.string("panel").isEmpty }
        app.key("k", "cmd", "shift")
        await app.wait("shortcut") { app.string("panel") == "tokens" }

        // Leaving Claude turns the row back into a shell; what it used stays listed.
        await app.select(light)
        app.command("quit")
        await app.wait("back to a shell") { app.session(light)?["claude"] as? Bool == false }
        #expect(app.session(light)?["tokens"] as? Int == 3210)
        // Arranged by type, a shell running Claude is listed with the agents, ahead of the shells,
        // and goes back among the shells when Claude exits (light was made first, so it would lead otherwise).
        #expect(app.string("arrange") == "type")
        await app.wait("agents first") {
            let order = app.state["sidebarOrder"] as? [String] ?? []
            return (order.firstIndex(of: heavy) ?? .max) < (order.firstIndex(of: light) ?? -1)
        }
        await app.select(heavy)
        app.command("quit")
        await app.wait("both shells again") {
            let order = app.state["sidebarOrder"] as? [String] ?? []
            return (order.firstIndex(of: light) ?? .max) < (order.firstIndex(of: heavy) ?? -1)
        }
    }

    @Test func secretsAreTypedOnceAndStayOutOfSplashdownsFiles() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()
        func secrets() -> [[String: Any]] { app.state["secrets"] as? [[String: Any]] ?? [] }

        _ = try app.call(["cmd": "settings", "tab": "secrets"])
        await app.click("section.add.global") { app.settingsTyping }
        app.type("DEPLOY_TOKEN")
        app.key("tab")
        app.type("tok-55-hidden")
        app.key("return")
        await app.wait("stored") { secrets().first?["name"] as? String == "DEPLOY_TOKEN" && secrets().first?["stored"] as? Bool == true }

        // The value is in the store (a file here, the Keychain for real) and nowhere else.
        await app.wait("saved") { (try? String(contentsOf: app.stateDir.appendingPathComponent("workspace.json"), encoding: .utf8))?.contains("DEPLOY_TOKEN") == true }
        let workspace = try String(contentsOf: app.stateDir.appendingPathComponent("workspace.json"), encoding: .utf8)
        #expect(workspace.contains("DEPLOY_TOKEN"))
        #expect(!workspace.contains("tok-55-hidden"))
        #expect((try String(contentsOf: app.home.appendingPathComponent("secrets.json"), encoding: .utf8)).contains("tok-55-hidden"))
        #expect(!String(decoding: try JSONSerialization.data(withJSONObject: app.state), as: UTF8.self).contains("tok-55-hidden"))
        let vars = try FileManager.default.contentsOfDirectory(atPath: app.stateDir.appendingPathComponent("vars").path)
        for file in vars {
            #expect(!(try String(contentsOf: app.stateDir.appendingPathComponent("vars/\(file)"), encoding: .utf8)).contains("tok-55-hidden"))
        }

        // The shell that was open all along has it at its next prompt.
        _ = try app.call(["cmd": "closeSettings"])
        await app.wait("keyboard back") { app.string("keyboardSession") == shell }
        app.enter()
        app.command("echo \"t=$DEPLOY_TOKEN\"")
        #expect(await app.waitScreen("t=tok-55-hidden"))
        // Search finds the name, never the value.
        let found = try app.call(["cmd": "searchResults", "query": "deploy", "category": "settings"])["results"] as? [[String: Any]] ?? []
        #expect(found.first?["title"] as? String == "DEPLOY_TOKEN")
        #expect(found.first?["subtitle"] as? String == "Secret · stored in the Keychain")

        // Shown only on request: the eye fetches it into the field.
        _ = try app.call(["cmd": "settings", "tab": "secrets"])
        await app.click("secret.reveal") { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any])?["secret.value.shown"] != nil }
        await app.click("secret.value.shown") { (try? app.call(["cmd": "focusedText"])["text"] as? String) == "tok-55-hidden" }

        // A variable that turned out to be a secret moves over with its value.
        _ = try app.call(["cmd": "closeSettings"])
        _ = try app.call(["cmd": "seed", "env": [["API_KEY", "abc-123-moved"]]])
        await app.wait("variable") { (app.state["env"] as? [[String: Any]])?.count == 1 }
        _ = try app.call(["cmd": "settings", "tab": "environment"])
        await app.click("env.tosecret") { secrets().count == 2 && (app.state["env"] as? [[String: Any]])?.isEmpty == true }
        await app.wait("moved") { secrets().last?["name"] as? String == "API_KEY" && secrets().last?["stored"] as? Bool == true }
        #expect(app.string("toast") == "API_KEY moved to Secrets")
        await app.wait("out of the workspace file") {
            (try? String(contentsOf: app.stateDir.appendingPathComponent("workspace.json"), encoding: .utf8))?.contains("abc-123-moved") == false
        }
        _ = try app.call(["cmd": "closeSettings"])
        let second = await app.newShell()
        app.command("echo \"k=$API_KEY\"")
        #expect(await app.waitScreen("k=abc-123-moved", in: second))
    }

    @Test func editorsShowGlobalAndContextAndAddOnlyFilledInRows() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        func ids() -> [String: Any] { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any]) ?? [:] }
        func aliases() -> [[String: Any]] { app.state["aliases"] as? [[String: Any]] ?? [] }
        func fileAliases() -> [[String: Any]] { app.state["zshrcAliases"] as? [[String: Any]] ?? [] }
        func env() -> [[String: Any]] { app.state["env"] as? [[String: Any]] ?? [] }
        func fileEnv() -> [[String: Any]] { app.state["zshrcEnv"] as? [[String: Any]] ?? [] }
        func secrets() -> [[String: Any]] { app.state["secrets"] as? [[String: Any]] ?? [] }
        let context = app.string("activeContextID")
        #expect(!context.isEmpty)
        let shots = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"]
        func shot(_ name: String) { if let shots { _ = try? app.call(["cmd": "window", "name": "settings"]); _ = try? app.call(["cmd": "snapshot", "path": shots + "/" + name]) } }

        // Aliases: a plain list of ~/.zshrc's; one Splashdown kept of its own moves into the file.
        _ = try app.call(["cmd": "seed", "aliases": [["gs", "git status"]]])
        await app.wait("seeded") { aliases().count == 1 }
        _ = try app.call(["cmd": "settings", "tab": "aliases"])
        await app.wait("moved to ~/.zshrc") { fileAliases().first?["name"] as? String == "gs" && aliases().isEmpty }
        #expect(ids()["editor.paste"] == nil && ids()["scope.picker"] == nil)
        // Adding opens a row to fill in; nothing is saved until both are there.
        await app.click("editor.add") { app.settingsTyping }
        app.type("half")
        app.key("return")
        app.key("return")
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(fileAliases().count == 1)
        app.key("escape")
        await app.wait("draft gone") { ids()["new.name"] == nil }
        #expect(fileAliases().count == 1)
        await app.click("editor.add") { app.settingsTyping }
        app.type("onlyhere")
        app.key("tab")
        app.type("echo x")
        app.key("return")
        await app.wait("added") { fileAliases().last?["name"] as? String == "onlyhere" && ids()["new.name"] == nil }
        shot("aliases.png")

        // The bin asks first: Cancel keeps it, Delete removes it.
        await app.click("alias.delete") { ids()["delete.cancel"] != nil }
        await app.click("delete.cancel") { ids()["delete.cancel"] == nil }
        try? await Task.sleep(nanoseconds: 600_000_000)
        #expect(fileAliases().count == 2)
        await app.click("alias.delete") { ids()["delete.confirm"] != nil }
        await app.click("delete.confirm") { fileAliases().count == 1 }

        // Variables: Global (~/.zshrc) and the context, nothing else.
        _ = try app.call(["cmd": "settings", "tab": "environment"])
        await app.wait("variable sections") { ids()["section.global"] != nil && ids()["section.context"] != nil }
        #expect(ids()["section.splashdown"] == nil && ids()["section.system"] == nil && ids()["editor.paste"] == nil)
        await app.click("section.add.global") { app.settingsTyping }
        app.type("KEEP_ME")
        app.key("tab")
        app.type("1")
        app.key("return")
        await app.wait("global is ~/.zshrc") { fileEnv().first?["name"] as? String == "KEEP_ME" }
        #expect(env().isEmpty)
        await app.wait("in ~/.zshrc") { (try? String(contentsOf: app.userHome.appendingPathComponent(".zshrc"), encoding: .utf8))?.contains("export KEEP_ME=") == true }
        await app.click("section.add.context") { app.settingsTyping }
        app.type("KUBECONFIG")
        app.key("tab")
        app.type("/tmp/kube")
        app.key("return")
        await app.wait("context variable") { env().first?["name"] as? String == "KUBECONFIG" }
        #expect(env().first?["context"] as? String == context)
        // The same name twice in one section is refused while typing.
        await app.click("section.add.context") { app.settingsTyping }
        app.type("KUBECONFIG")
        app.key("tab")
        app.type("/tmp/other")
        app.key("return")
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(env().count == 1)
        shot("environment.png")
        app.key("escape")
        await app.wait("draft gone") { ids()["new.name"] == nil }
        // Escape is Cancel in the delete dialog too.
        await app.click("env.delete") { ids()["delete.cancel"] != nil }
        app.key("escape")
        await app.wait("dialog gone") { ids()["delete.cancel"] == nil }
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(fileEnv().count == 1 && env().count == 1)

        // Secrets: Global (every Splashdown session) and the context; the value is required too.
        _ = try app.call(["cmd": "settings", "tab": "secrets"])
        await app.wait("secret sections") { ids()["section.global"] != nil && ids()["section.context"] != nil }
        await app.click("section.add.context") { app.settingsTyping }
        app.type("HUMAN_TOKEN")
        app.key("tab")
        app.key("return")
        try? await Task.sleep(nanoseconds: 500_000_000)
        #expect(secrets().isEmpty)
        app.type("tok-1")
        app.key("return")
        await app.wait("added") { secrets().first?["name"] as? String == "HUMAN_TOKEN" && secrets().first?["stored"] as? Bool == true }
        #expect(secrets().first?["context"] as? String == context)
        shot("secrets.png")
        await app.click("secret.delete") { ids()["delete.cancel"] != nil }
        await app.click("delete.cancel") { ids()["delete.cancel"] == nil }
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(secrets().count == 1)
        await app.click("secret.delete") { ids()["delete.confirm"] != nil }
        await app.click("delete.confirm") { secrets().isEmpty }
    }

    @Test func copyButtonsCopyTheNameOrTheValueInOneClick() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        func ids() -> [String: Any] { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any]) ?? [:] }
        func fileAliases() -> [[String: Any]] { app.state["zshrcAliases"] as? [[String: Any]] ?? [] }
        func fileEnv() -> [[String: Any]] { app.state["zshrcEnv"] as? [[String: Any]] ?? [] }
        func secrets() -> [[String: Any]] { app.state["secrets"] as? [[String: Any]] ?? [] }

        _ = try app.call(["cmd": "seed", "aliases": [["gs", "git status"]]])
        _ = try app.call(["cmd": "settings", "tab": "aliases"])
        await app.wait("alias listed") { fileAliases().first?["name"] as? String == "gs" && ids()["alias.copy.name"] != nil }
        await app.click("alias.copy.name") { app.string("clipboard") == "gs" }
        await app.click("alias.copy.value") { app.string("clipboard") == "git status" }

        _ = try app.call(["cmd": "settings", "tab": "environment"])
        await app.click("section.add.global") { app.settingsTyping }
        app.type("EDITOR")
        app.key("tab")
        app.type("nvim")
        app.key("return")
        await app.wait("added") { fileEnv().first?["value"] as? String == "nvim" && ids()["env.copy.name"] != nil }
        await app.click("env.copy.name") { app.string("clipboard") == "EDITOR" }
        await app.click("env.copy.value") { app.string("clipboard") == "nvim" }

        // A secret's value is copied from the Keychain without being shown.
        _ = try app.call(["cmd": "settings", "tab": "secrets"])
        await app.click("section.add.global") { app.settingsTyping }
        app.type("API_TOKEN")
        app.key("tab")
        app.type("s3cr3t-value")
        app.key("return")
        await app.wait("stored") { secrets().first?["stored"] as? Bool == true }
        _ = try app.call(["cmd": "settings", "tab": "aliases"])
        _ = try app.call(["cmd": "settings", "tab": "secrets"])
        await app.wait("reopened") { ids()["secret.copy.value"] != nil }
        #expect(ids()["secret.value.shown"] == nil)
        await app.click("secret.copy.name") { app.string("clipboard") == "API_TOKEN" }
        await app.click("secret.copy.value") { app.string("clipboard") == "s3cr3t-value" }
        #expect(ids()["secret.value.shown"] == nil)
    }
}
