@testable import SplashdownCore
import Foundation
import Testing

func runShell(_ shell: String, _ script: String) throws -> String {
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

/// The git behind the /usr/bin/git stand-in, for Repos.git in these tests: set once, before a test's first git command.
let realGit: Void = {
    if let path = try? runShell("/bin/sh", "/usr/bin/xcrun -f git 2>/dev/null").trimmingCharacters(in: .whitespacesAndNewlines),
       path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
        Repos.gitProgram = path
    }
}()

func tempDir(_ label: String = "core") -> URL {
    _ = realGit
    let url = URL(fileURLWithPath: "/tmp/bf-\(label)-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let trickyValues = ["plain", "", "two words", "it's", "\"double\"", "$HOME and `whoami` $(id)", "back\\slash", "ünïcödé 🚀 日本",
                    "line1\nline2", "a;b|c&d>e<f", "'''", "~/x *.txt !bang #hash", "\ttab"]

@Suite struct ShellQuoteTests {
    /// Read back by the shells themselves, those that are on this Mac.
    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/sh", "/bin/dash", "/bin/ksh", "/bin/tcsh", "/bin/csh"])
    func aQuotedNameIsReadBackAsItWas(_ shell: String) throws {
        guard FileManager.default.isExecutableFile(atPath: shell) else { return }
        for name in ["/a b", "/it's", "/a!b", "/a!!'!$HOME`id`\\", "/~x*?[1]{a,b}", "/é ’x"] {
            let quoted = try #require(ShellQuote.quote(name, forShell: shell))
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-f", "-c", "/usr/bin/printf %s " + quoted].filter { $0 != "-f" || shell.hasSuffix("csh") }
            process.standardOutput = out
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
            try process.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(text == name, "\(shell): \(quoted)")
        }
        #expect(ShellQuote.quote("/it's", forShell: "/x/elvish") == "'/it''s'")
        #expect(ShellQuote.quote("/it’s", forShell: "/x/pwsh") == "'/it’’s'")
    }

    @Test func leavesSafeWordsAlone() {
        #expect(ShellQuote.quote("abc-DEF_1.2/x:y=z@%+,") == "abc-DEF_1.2/x:y=z@%+,")
        #expect(ShellQuote.quote("") == "''")
        #expect(ShellQuote.quote("it's") == "'it'\\''s'")
        #expect(ShellQuote.fishQuote("it's a \\") == "'it\\'s a \\\\'")
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash", "/bin/sh"])
    func quotedValuesSurviveARealShell(shell: String) throws {
        for value in trickyValues {
            let printed = try runShell(shell, "printf '%s' \(ShellQuote.quote(value))")
            #expect(printed == value, "value \(value.debugDescription) in \(shell)")
        }
    }

    @Test func shellKindFromPath() {
        #expect(ShellKind(path: "/bin/zsh") == .zsh)
        #expect(ShellKind(path: "/opt/homebrew/bin/bash") == .bash)
        #expect(ShellKind(path: "/usr/local/bin/fish") == .fish)
        #expect(ShellKind(path: "/bin/dash") == .other)
    }
}

@Suite struct NameValidationTests {
    @Test func aliasNames() {
        #expect(NameValidation.aliasProblem("gs") == nil)
        #expect(NameValidation.aliasProblem("k-get.pods") == nil)
        #expect(NameValidation.aliasProblem("") == "Name is empty")
        #expect(NameValidation.aliasProblem("a b") == "Name cannot contain spaces")
        for bad in ["a=b", "a'b", "a$b", "a/b", "a;b", "a|b", "a(b"] {
            #expect(NameValidation.aliasProblem(bad) != nil)
        }
    }

    @Test func envNames() {
        #expect(NameValidation.envProblem("KUBECONFIG") == nil)
        #expect(NameValidation.envProblem("_x9") == nil)
        #expect(NameValidation.envProblem("") == "Name is empty")
        #expect(NameValidation.envProblem("9X") == "Name must start with a letter or underscore")
        #expect(NameValidation.envProblem("A-B") == "Use only letters, digits and underscore")
    }

    @Test func duplicatesAreFoundPerScope() {
        let items = [AliasEntry(name: "a", value: "1"), AliasEntry(name: "a", value: "2"),
                     AliasEntry(name: "b", value: "1"), AliasEntry(name: "b", value: "2", contextID: "r"),
                     AliasEntry(name: "c", value: "1"), AliasEntry(name: "c", value: "2", enabled: false),
                     AliasEntry(name: "", value: "1"), AliasEntry(name: "", value: "2")]
        let dupes = NameValidation.duplicates(items, name: { $0.name }, scope: { $0.contextID }, enabled: { $0.enabled })
        #expect(dupes == ["a"])
    }
}

@Suite struct AliasEnvFileTests {
    let context = "context-1"

    @Test func scopingPutsContextEntriesLast() {
        let aliases = [AliasEntry(name: "x", value: "context", contextID: context), AliasEntry(name: "x", value: "global"),
                       AliasEntry(name: "other", value: "v", contextID: "other-context"), AliasEntry(name: "off", value: "v", enabled: false),
                       AliasEntry(name: "bad name", value: "v"), AliasEntry(name: "empty", value: "")]
        #expect(AliasEnvFile.effectiveAliases(aliases, contextID: context).map(\.value) == ["global", "context"])
        #expect(AliasEnvFile.effectiveAliases(aliases, contextID: nil).map(\.value) == ["global"])
        let env = [EnvEntry(name: "K", value: "context", contextID: context), EnvEntry(name: "K", value: "global"),
                   EnvEntry(name: "9bad", value: "v"), EnvEntry(name: "OFF", value: "v", enabled: false), EnvEntry(name: "EMPTY", value: "")]
        #expect(AliasEnvFile.effectiveEnv(env, contextID: context).map(\.value) == ["global", "", "context"])
        #expect(AliasEnvFile.envDictionary(env, contextID: context) == ["K": "context", "EMPTY": ""])
        #expect(AliasEnvFile.envDictionary(env, contextID: "elsewhere") == ["K": "global", "EMPTY": ""])
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func generatedScriptWorksInARealShell(shell: String) throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var env: [EnvEntry] = [], aliases: [AliasEntry] = []
        for (i, value) in trickyValues.enumerated() {
            env.append(EnvEntry(name: "BF_V\(i)", value: value))
            if !value.isEmpty { aliases.append(AliasEntry(name: "bfa\(i)", value: "printf '%s' \(ShellQuote.quote(value))")) }
        }
        let file = dir.appendingPathComponent("vars.sh")
        try AtomicFile.write(AliasEnvFile.posixScript(aliases: aliases, env: env, contextID: nil), to: file)
        for (i, value) in trickyValues.enumerated() {
            let expand = shell.hasSuffix("bash") ? "shopt -s expand_aliases; " : "setopt aliases; "
            #expect(try runShell(shell, "\(expand)source \(file.path); printf '%s' \"$BF_V\(i)\"") == value)
            if !value.isEmpty {
                // Aliases expand when a line is read, so the use goes through eval.
                #expect(try runShell(shell, "\(expand)source \(file.path)\neval bfa\(i)") == value, "alias \(i) in \(shell)")
            }
        }
    }

    @Test func fishScriptShape() {
        let text = AliasEnvFile.fishScript(aliases: [AliasEntry(name: "ll", value: "ls -l 'x'")],
                                           env: [EnvEntry(name: "A", value: "it's")], contextID: nil)
        #expect(text.contains("set -gx A 'it\\'s'\n"))
        #expect(text.contains("alias ll 'ls -l \\'x\\''\n"))
        #expect(text.hasPrefix("# Generated by Splashdown"))
    }

    @Test func parsesAliasListings() {
        let text = """
        # comment
        alias gs='git status'
        ll="ls -l \\"x\\""
        alias -- gp='git push'
        alias -g G='| grep'
        alias -s txt=less
        it='echo it'\\''s'
        noequals
        bad name=x
        empty=
        plain=value
        """
        let parsed = AliasEnvFile.parseAliases(text)
        #expect(parsed.map(\.name) == ["gs", "ll", "gp", "it", "plain"])
        #expect(parsed.map(\.value) == ["git status", "ls -l \"x\"", "git push", "echo it's", "value"])
    }

    @Test func parsesDotenv() {
        let text = """
        # a comment
        export KUBECONFIG=/tmp/kube config
        API_TOKEN = "s3cr\\"et"
        SINGLE='a b'
        9BAD=1
        nonsense
        EMPTY=
        """
        let parsed = AliasEnvFile.parseEnv(text)
        #expect(parsed.map(\.name) == ["KUBECONFIG", "API_TOKEN", "SINGLE", "EMPTY"])
        #expect(parsed.map(\.value) == ["/tmp/kube config", "s3cr\"et", "a b", ""])
        #expect(parsed.map(\.secret) == [false, true, false, false])
    }

    @Test func roundTripsThroughParse() {
        let aliases = trickyValues.filter { !$0.isEmpty && !$0.contains("\n") }.enumerated().map { AliasEntry(name: "a\($0.offset)", value: $0.element) }
        let text = AliasEnvFile.posixScript(aliases: aliases, env: [], contextID: nil)
        #expect(AliasEnvFile.parseAliases(text).map(\.value) == aliases.map(\.value))
    }

    @Test func secretNames() {
        for name in ["GITHUB_TOKEN", "db_password", "MY_API_KEY", "AWS_SECRET_ACCESS_KEY", "SSH_PRIVATE_KEY", "apikey", "X_CREDENTIALS", "PASSWD"] {
            #expect(AliasEnvFile.looksSecret(name))
        }
        #expect(!AliasEnvFile.looksSecret("KUBECONFIG"))
        #expect(AliasEnvFile.unquote("x") == "x")
        #expect(AliasEnvFile.unquote("'") == "'")
    }
}

@Suite struct ShellIntegrationTests {
    @Test func launchForEachShell() {
        let base = ["HOME": "/h", "ZDOTDIR": "/h/.zsh"]
        let zsh = ShellIntegration.launch(shell: "/bin/zsh", command: nil, integrationDir: "/i", varsFile: "/v/r.sh", baseEnvironment: base)
        #expect(zsh.executable == "/bin/zsh")
        #expect(zsh.arguments == ["-l", "-i"])
        #expect(zsh.environment["ZDOTDIR"] == "/i/zsh")
        #expect(zsh.environment["SPLASHDOWN_USER_ZDOTDIR"] == "/h/.zsh")
        #expect(zsh.environment["SPLASHDOWN_VARS_FILE"] == "/v/r.sh")
        #expect(zsh.environment["SPLASHDOWN_VARS_FILE_FISH"] == "/v/r.sh.fish")
        #expect(zsh.environment["SPLASHDOWN_INTEGRATION_DIR"] == "/i")
        let zshNoDot = ShellIntegration.launch(shell: "/bin/zsh", command: "ls", integrationDir: "/i", varsFile: "/v", baseEnvironment: [:])
        #expect(zshNoDot.arguments == ["-l", "-i", "-c", "ls"])
        #expect(zshNoDot.environment["SPLASHDOWN_USER_ZDOTDIR"] == nil)

        let bash = ShellIntegration.launch(shell: "/bin/bash", command: nil, integrationDir: "/i", varsFile: "/v", baseEnvironment: base)
        #expect(bash.arguments == ["--rcfile", "/i/splashdown.bash", "-i"])
        #expect(bash.environment["ZDOTDIR"] == "/h/.zsh")
        #expect(ShellIntegration.launch(shell: "/bin/bash", command: "x y", integrationDir: "/i", varsFile: "/v", baseEnvironment: [:]).arguments == ["-l", "-i", "-c", "x y"])

        let fish = ShellIntegration.launch(shell: "/usr/bin/fish", command: nil, integrationDir: "/i i", varsFile: "/v", baseEnvironment: [:])
        #expect(fish.arguments == ["-l", "-i", "-C", "source '/i i/splashdown.fish'"])
        #expect(ShellIntegration.launch(shell: "/usr/bin/fish", command: "ls", integrationDir: "/i", varsFile: "/v", baseEnvironment: [:]).arguments == ["-l", "-c", "ls"])

        #expect(ShellIntegration.launch(shell: "/bin/dash", command: nil, integrationDir: "/i", varsFile: "/v", baseEnvironment: [:]).arguments == ["-l"])
        #expect(ShellIntegration.launch(shell: "/bin/dash", command: "ls", integrationDir: "/i", varsFile: "/v", baseEnvironment: [:]).arguments == ["-l", "-c", "ls"])
    }

    @Test func installWritesScriptsThatParse() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try ShellIntegration.install(into: dir)
        for file in ["zsh/.zshenv", "splashdown.zsh", "splashdown.bash", "splashdown.fish"] {
            let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            #expect(text.hasPrefix("# Splashdown shell integration"))
            #expect(text.hasSuffix("\n"))
        }
        // Syntax check with the real shells.
        #expect(try runShell("/bin/zsh", "zsh -n \(dir.path)/splashdown.zsh && zsh -n \(dir.path)/zsh/.zshenv && echo ok") == "ok\n")
        #expect(try runShell("/bin/bash", "bash -n \(dir.path)/splashdown.bash && echo ok") == "ok\n")
    }

    @Test func atomicFileCreatesParents() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a/b/c.txt")
        try AtomicFile.write("hi", to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "hi")
    }
}

@Suite struct PathsAndStoreTests {
    @Test func pathsFollowEnvironment() {
        let custom = SplashdownPaths(environment: ["SPLASHDOWN_HOME": "/tmp/x"])
        #expect(custom.home.path == "/tmp/x")
        #expect(custom.socket == "/tmp/x/daemon.sock")
        #expect(custom.workspaceFile.path == "/tmp/x/workspace.json")
        #expect(custom.runtimeFile.lastPathComponent == "runtime.json")
        #expect(custom.promptsFile.lastPathComponent == "prompts.jsonl")
        #expect(custom.claudeSettingsFile.lastPathComponent == "claude-hooks.json")
        #expect(custom.daemonLog.lastPathComponent == "daemon.log")
        #expect(custom.configFile.lastPathComponent == "config")
        #expect(custom.pidFile.lastPathComponent == "daemon.pid")
        #expect(custom.log(for: "abc").path == "/tmp/x/logs/abc.log")
        #expect(custom.varsFile(context: "r").path == "/tmp/x/vars/r.sh")
        let standard = SplashdownPaths(environment: ["HOME": "/Users/me", "SPLASHDOWN_HOME": ""])
        #expect(standard.home.path == "/Users/me/Library/Application Support/Splashdown")
        #expect(SplashdownPaths(environment: [:]).home.path.hasSuffix("Library/Application Support/Splashdown"))
        #expect(SplashdownPaths(home: URL(fileURLWithPath: "/a")) == SplashdownPaths(home: URL(fileURLWithPath: "/a")))
    }

    @Test func ensureCreatesFolders() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir.appendingPathComponent("deep/home"))
        try paths.ensure()
        for url in [paths.logsDir, paths.integrationDir, paths.varsDir] {
            var isDir: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue)
        }
    }

    @Test func workspaceSaveLoadAndCorruptBackup() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        // Nothing saved yet: starter workspace.
        #expect(JSONStore.loadWorkspace(paths: paths).contexts.map(\.name) == ["Main"])

        var ws = Workspace.starter()
        ws.sessions.append(SessionSpec(contextID: ws.contexts[0].id, kind: .service, name: "api", command: "npm start", port: 8080))
        ws.todos.append(TodoItem(title: "ship", priority: .high))
        try JSONStore.save(ws, to: paths.workspaceFile)
        let loaded = JSONStore.loadWorkspace(paths: paths)
        #expect(loaded.sessions.first?.name == "api")
        #expect(loaded.sessions.first?.port == 8080)
        #expect(loaded.todos.first?.priority == .high)
        #expect(abs(loaded.sessions[0].createdAt.timeIntervalSince(ws.sessions[0].createdAt)) < 0.01)

        try "{not json".write(to: paths.workspaceFile, atomically: true, encoding: .utf8)
        #expect(JSONStore.loadWorkspace(paths: paths).contexts.map(\.name) == ["Main"])
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("workspace.corrupt-") })
        #expect(!files.contains("workspace.json"))
        #expect(JSONStore.load(Workspace.self, from: dir.appendingPathComponent("missing.json")) == nil)
    }
}
