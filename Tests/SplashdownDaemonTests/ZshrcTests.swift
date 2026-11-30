import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// Splashdown as an editor for ~/.zshrc: the "All terminals" entries are the block's lines and nothing else.
/// Each test has a home and a ~/.zshrc of its own, so they run side by side like the rest.
@Suite struct ZshrcTests {
    static func harness(_ prepare: ((URL) -> Void)? = nil) throws -> (Harness, URL) {
        var rc: URL!
        let h = try Harness(configure: { host in
            rc = URL(fileURLWithPath: host.baseEnvironment["HOME"]!).appendingPathComponent(".zshrc")
            host.baseEnvironment["SPLASHDOWN_ZSHRC"] = rc.path
        }, prepare: prepare)
        return (h, rc)
    }

    static func withFile(_ text: String) -> (URL) -> Void {
        { dir in try? text.write(to: dir.appendingPathComponent("userhome/.zshrc"), atomically: true, encoding: .utf8) }
    }

    static func edit(_ rc: URL, _ change: (String) -> String) throws {
        let text = (try? String(contentsOf: rc, encoding: .utf8)) ?? ""
        try Data(change(text).utf8).write(to: rc)
    }

    /// Adds lines at the end of the block.
    static func adding(_ lines: String) -> (String) -> String {
        { $0.replacingOccurrences(of: "\n\(ZshrcBlock.end)", with: "\n\(lines)\n\(ZshrcBlock.end)") }
    }

    @Test func settingsWriteTheBlockAndAHandEditIsWhatSettingsShows() async throws {
        let (h, rc) = try Self.harness(Self.withFile("export MINE=1\n"))
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        let start = h.snapshot.zshrc.generation

        let gs = AliasEntry(name: "gs", value: "git status", system: true)
        h.client.send(.putAliases([gs, AliasEntry(name: "inside", value: "echo only-splashdown")], zshrc: start))
        h.client.send(.putEnv([EnvEntry(name: "EDITOR", value: "nvim", system: true)], zshrc: start))
        await h.wait("written") {
            read().contains("alias -- gs='git status'") && read().contains("export EDITOR=nvim") && h.snapshot.zshrc.env.count == 1
                && h.snapshot.workspace.aliases.count == 1
        }
        #expect(read().hasPrefix("export MINE=1\n\n\(ZshrcBlock.begin)") && !read().contains("only-splashdown"))
        // Splashdown keeps no copy: the lines are in the snapshot's zshrc, its own entries in the workspace.
        #expect(h.snapshot.workspace.aliases.map(\.name) == ["inside"] && h.snapshot.workspace.env.isEmpty)
        #expect(h.snapshot.zshrc.aliases.map(\.id) == [gs.id] && h.snapshot.zshrc.generation == start)

        // Edited by hand: a value changed, a line added, one that expands, a blank line.
        try Self.edit(rc) { Self.adding("\n# mine\nexport P=\"$HOME/x\"\nalias ll='ls -la'")($0).replacingOccurrences(of: "EDITOR=nvim", with: "EDITOR=vim") }
        await h.wait("shown") { h.snapshot.zshrc.aliases.map(\.name) == ["gs", "ll"] && h.snapshot.zshrc.env.map(\.value) == ["vim"] }
        #expect(h.snapshot.zshrc.generation != start)
        #expect(h.snapshot.zshrc.aliases.first?.id == gs.id)

        // Settings, from the file as it is now: only the changed line is rewritten, the rest stays.
        let now = h.snapshot.zshrc
        var aliases = now.aliases
        aliases[1].value = "ls -lah"
        h.client.send(.putAliases(aliases, zshrc: now.generation))
        await h.wait("rewritten") { read().contains("alias -- ll='ls -lah'") }
        #expect(read().contains("alias -- gs='git status'\nexport EDITOR=vim\n\n# mine\nexport P=\"$HOME/x\"\n"), "\(read())")
        #expect(h.snapshot.zshrc.generation == now.generation)
    }

    @Test func aListMadeFromAnOlderFileIsNotWritten() async throws {
        let (h, rc) = try Self.harness(Self.withFile(""))
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        let start = h.snapshot.zshrc.generation
        let a = AliasEntry(name: "aa", value: "echo a", system: true)
        h.client.send(.putAliases([a], zshrc: start))
        await h.wait("written") { read().contains("aa=") }
        try Self.edit(rc, Self.adding("alias foo=bar"))
        await h.wait("shown") { h.snapshot.zshrc.aliases.map(\.name) == ["aa", "foo"] }
        // Still typing in a window that has not shown it: not written, however late it comes.
        h.client.send(.putAliases([a, AliasEntry(name: "bb", value: "echo b", system: true)], zshrc: start))
        // Splashdown's own rows go in regardless.
        h.client.send(.putAliases([a, AliasEntry(name: "own", value: "echo own")], zshrc: start))
        await h.wait("own") { h.snapshot.workspace.aliases.map(\.name) == ["own"] }
        #expect(read().contains("foo=bar") && !read().contains("bb="))
        // A sender that says nothing of the file (the CLI, an older window) leaves it alone.
        h.client.send(.putAliases([]))
        await h.wait("own gone") { h.snapshot.workspace.aliases.isEmpty }
        #expect(read().contains("foo=bar") && read().contains("aa="))
    }

    @Test func theBlockDeletedByHandIsGone() async throws {
        let (h, rc) = try Self.harness(Self.withFile("export MINE=1\n"))
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        h.client.send(.putEnv([EnvEntry(name: "X", value: "1", system: true)], zshrc: h.snapshot.zshrc.generation))
        await h.wait("written") { read().contains("export X=1") }
        try Data("export MINE=1\n".utf8).write(to: rc)
        await h.wait("shown") { h.snapshot.zshrc.env.isEmpty }
        try await Task.sleep(for: .seconds(1))
        #expect(read() == "export MINE=1\n")
        // Everything taken out in Settings: so is the block, and the file is as it was.
        h.client.send(.putEnv([EnvEntry(name: "Y", value: "2", system: true)], zshrc: h.snapshot.zshrc.generation))
        await h.wait("again") { read().contains("export Y=2") }
        h.client.send(.putEnv([], zshrc: h.snapshot.zshrc.generation))
        await h.wait("out") { read() == "export MINE=1\n" }
    }

    @Test func splashdownsOwnShellsGetTheBlocksEntriesToo() async throws {
        let (h, rc) = try Self.harness(Self.withFile("\(ZshrcBlock.begin)\nalias k=kubectl\nexport REGION=eu\n\(ZshrcBlock.end)\n"))
        defer { h.cleanup() }
        await h.wait("read") { h.snapshot.zshrc.aliases.map(\.name) == ["k"] }
        let context = try #require(h.snapshot.workspace.contexts.first)
        let vars = { (try? String(contentsOf: h.paths.varsFile(context: context.id), encoding: .utf8)) ?? "" }
        await h.wait("in vars") { vars().contains("kubectl") && vars().contains("REGION") }
        try Self.edit(rc) { $0.replacingOccurrences(of: "kubectl", with: "kubecolor") }
        await h.wait("followed") { vars().contains("kubecolor") }
    }

    @Test func aHiddenVariableMakesTheFileTheOwnersOnlyAndHardLinksAreWrittenInPlace() async throws {
        let (h, rc) = try Self.harness { dir in
            let file = dir.appendingPathComponent("userhome/.zshrc")
            try? "export MINE=1\n".write(to: file, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            try? FileManager.default.linkItem(at: file, to: dir.appendingPathComponent("userhome/dotfiles-zshrc"))
        }
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        let mode = { (try? FileManager.default.attributesOfItem(atPath: rc.path)[.posixPermissions] as? Int) ?? 0 }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        h.client.send(.putEnv([EnvEntry(name: "PLAIN", value: "1", system: true)], zshrc: h.snapshot.zshrc.generation))
        await h.wait("written") { read().contains("PLAIN=1") }
        #expect(mode() == 0o644)
        let other = URL(fileURLWithPath: h.userHome).appendingPathComponent("dotfiles-zshrc")
        #expect((try? String(contentsOf: other, encoding: .utf8)) == read())
        h.client.send(.putEnv([EnvEntry(name: "PLAIN", value: "1", system: true), EnvEntry(name: "API_TOKEN", value: "s3", secret: true, system: true)],
                              zshrc: h.snapshot.zshrc.generation))
        await h.wait("hidden") { read().contains("API_TOKEN=s3") }
        #expect(mode() == 0o600)
    }

    @Test func aFileThatIsNotTextIsLeftAlone() async throws {
        let (h, rc) = try Self.harness { dir in
            try? Data([0x65, 0x78, 0xE9, 0x0A]).write(to: dir.appendingPathComponent("userhome/.zshrc"))
        }
        defer { h.cleanup() }
        await h.wait("problem") { h.snapshot.zshrc.problem != nil }
        h.client.send(.putEnv([EnvEntry(name: "X", value: "1", system: true)], zshrc: h.snapshot.zshrc.generation))
        try await Task.sleep(for: .seconds(0.5))
        #expect((try? Data(contentsOf: rc)) == Data([0x65, 0x78, 0xE9, 0x0A]))
        try Data("export A=1\n".utf8).write(to: rc)
        await h.wait("fine again") { h.snapshot.zshrc.problem == nil }
    }

    @Test func oneMovedToAllTerminalsThatCannotBeWrittenStaysSplashdowns() async throws {
        let block = { (value: Int) in "\(ZshrcBlock.begin)\nexport MINE=\(value)\n\(ZshrcBlock.end)\n" }
        let (h, rc) = try Self.harness(Self.withFile(block(1)))
        defer { h.cleanup() }
        await h.wait("read") { h.snapshot.zshrc.env.map(\.value) == ["1"] }
        var k = AliasEntry(name: "k", value: "kubectl")
        h.client.send(.putAliases([k]))
        await h.wait("own") { h.snapshot.workspace.aliases.map(\.name) == ["k"] }
        let generation = h.snapshot.zshrc.generation
        // The block saved in an editor a moment ago, not read yet: the move cannot be written now.
        try Data(block(2).utf8).write(to: rc)
        k.system = true
        h.client.send(.putAliases([k], zshrc: generation))
        await h.wait("shown again") { h.snapshot.zshrc.generation != generation }
        #expect(h.snapshot.workspace.aliases.map(\.name) == ["k"])
        #expect((try? String(contentsOf: rc, encoding: .utf8)) == block(2))
    }

    @Test func aChangeOutsideTheBlockDoesNotStopAWrite() async throws {
        let (h, rc) = try Self.harness(Self.withFile("export MINE=1\n"))
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        let generation = h.snapshot.zshrc.generation
        try Data("export MINE=2\n".utf8).write(to: rc)
        h.client.send(.putAliases([AliasEntry(name: "k", value: "kubectl", system: true)], zshrc: generation))
        await h.wait("written") { read().hasPrefix("export MINE=2\n") && read().contains("k=kubectl") }
        #expect(h.snapshot.zshrc.generation == generation)
    }

    @Test func oneThatCannotBeALineStaysSplashdownsAndZshKeepsTheFilesValue() async throws {
        let (h, rc) = try Self.harness(Self.withFile("export MINE=1\n"))
        defer { h.cleanup() }
        let read = { (try? String(contentsOf: rc, encoding: .utf8)) ?? "" }
        await h.wait("read") { h.snapshot.zshrc.path == rc.path }
        let two = AliasEntry(name: "two", value: "echo a\necho b", system: true)
        h.client.send(.putAliases([two, AliasEntry(name: "gs", value: "git status", system: true)], zshrc: h.snapshot.zshrc.generation))
        await h.wait("written") { read().contains("gs=") && h.snapshot.workspace.aliases.map(\.name) == ["two"] }
        #expect(h.snapshot.zshrc.aliases.map(\.name) == ["gs"] && !read().contains("echo b"))
        // The vars file gives every shell the block's aliases, zsh too, so shells already open get a
        // change at their next prompt (zsh reads ~/.zshrc only as it starts).
        let context = try #require(h.snapshot.workspace.contexts.first)
        let vars = try String(contentsOf: h.paths.varsFile(context: context.id), encoding: .utf8)
        let zsh = try runShell("/bin/zsh", ". '\(h.paths.varsFile(context: context.id).path)'; alias gs || echo none")
        #expect(zsh.contains("git status"), "\(zsh)")
        let bash = try runShell("/bin/bash", "shopt -s expand_aliases; . '\(h.paths.varsFile(context: context.id).path)'; alias gs")
        #expect(bash.contains("git status"), "\(bash) \(vars)")
    }

    @Test func hidingAValueMakesTheFileTheOwnersOnly() async throws {
        let (h, rc) = try Self.harness { dir in
            let file = dir.appendingPathComponent("userhome/.zshrc")
            try? "\(ZshrcBlock.begin)\nexport MY_KEY=abc\n\(ZshrcBlock.end)\n".write(to: file, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        defer { h.cleanup() }
        await h.wait("read") { h.snapshot.zshrc.env.map(\.name) == ["MY_KEY"] }
        var env = h.snapshot.zshrc.env
        env[0].secret = true
        h.client.send(.putEnv(env, zshrc: h.snapshot.zshrc.generation))
        await h.wait("owner only") { (try? FileManager.default.attributesOfItem(atPath: rc.path)[.posixPermissions] as? Int) == 0o600 }
    }

    @Test func splashdownsOwnZdotdirIsNotTheUsers() {
        let own = "/Users/x/Library/Application Support/Splashdown/shell"
        #expect(SessionHost.zshDirectory(environment: ["ZDOTDIR": own + "/zsh", "SPLASHDOWN_USER_ZDOTDIR": "/Users/x/.config/zsh"], ignoring: own) == "/Users/x/.config/zsh")
        #expect(SessionHost.zshDirectory(environment: ["ZDOTDIR": "/Users/x/.zdot"], ignoring: own) == "/Users/x/.zdot")
    }

    /// An open zsh takes a block variable only when Settings adds or changes it after the shell
    /// started; at the start ~/.zshrc itself set it, and a later line of the user's still wins.
    @Test func openZshTakesBlockVariablesOnlyWhenTheyChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String, _ env: [(String, String)]) throws -> String {
            let url = dir.appendingPathComponent(name)
            try SessionHost.zshBlockEnv(env.map { var e = EnvEntry(contextID: nil); e.name = $0.0; e.value = $0.1; e.system = true; return e })
                .write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        let empty = try file("0.sh", []), first = try file("1.sh", [("EDITOR", "vim")])
        let added = try file("2.sh", [("EDITOR", "vim"), ("STAGE", "dev")]), changed = try file("3.sh", [("EDITOR", "nvim"), ("STAGE", "dev")])
        // As the prompt does it: sourced from inside a function.
        let load = "load() { local stamp; source \"$1\" }; "
        // The user's later line (EDITOR=emacs) wins at the start and over an unrelated change.
        let out = try runShell("/bin/zsh", load + "EDITOR=emacs; load '\(first)'; load '\(added)'; echo \"a=$EDITOR/$STAGE\"; load '\(changed)'; echo \"b=$EDITOR/$STAGE\"")
        #expect(out.contains("a=emacs/dev"))
        #expect(out.contains("b=nvim/dev"))
        // A shell that started with no block variables takes the first one added.
        #expect(try runShell("/bin/zsh", load + "load '\(empty)'; load '\(added)'; echo \"c=$STAGE\"").contains("c=dev"))
        // bash ignores all of it.
        #expect(try runShell("/bin/bash", ". '\(added)'; echo \"d=${STAGE:-none}\"").contains("d=none"))
    }
}

private func runShell(_ shell: String, _ script: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-c", script]
    let out = Pipe()
    process.standardOutput = out
    process.standardError = Pipe()
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning { usleep(2_000) }
    return String(decoding: data, as: UTF8.self)
}
