@testable import SplashdownCore
import Foundation
import Testing

@Suite struct ConfigSaveTests {
    @Test func savingKeepsCommentsUnknownKeysAndBadLines() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = """
        # my settings
        font-size = 14
          # indented comment
        keybind = ctrl+a=new_tab
        this line makes no sense

        shell = /bin/zsh
        theme = Nord
        """
        try original.write(to: paths.configFile, atomically: true, encoding: .utf8)
        var s = ConfigFile.load(paths: paths)
        #expect(s.fontSize == 14 && s.shell == "/bin/zsh" && s.theme == "Nord")
        s.fontSize = 16
        s.shell = "/bin/bash"
        s.bellSound = true
        try ConfigFile.save(s, paths: paths)
        let saved = try String(contentsOf: paths.configFile, encoding: .utf8)
        #expect(saved == """
        # my settings
        font-size = 16
          # indented comment
        keybind = ctrl+a=new_tab
        this line makes no sense

        command = /bin/bash
        theme = Nord
        bell-sound = true

        """)
        #expect(ConfigFile.load(paths: paths) == s)
        // Nothing changed: the file is left alone.
        try ConfigFile.save(s, paths: paths)
        #expect(try String(contentsOf: paths.configFile, encoding: .utf8) == saved)
    }

    @Test func everyLineOfASettingIsUpdated() {
        var s = Settings()
        s.windowPadding = 4
        let patched = ConfigFile.patch("window-padding-x = 10\nwindow-padding-y = 10\n", with: s)
        #expect(patched == "window-padding = 4\nwindow-padding = 4\n")
        #expect(ConfigFile.parse(patched).settings.windowPadding == 4)
        // Clearing a setting that has no line adds nothing.
        #expect(ConfigFile.patch("# empty\n", with: Settings()) == "# empty\n")
        var font = Settings()
        font.fontFamily = "Menlo"
        let withFont = ConfigFile.patch("font-family = Menlo", with: font)
        #expect(withFont == "font-family = Menlo\n")
        #expect(ConfigFile.parse(ConfigFile.patch(withFont, with: Settings())).settings.fontFamily == "")
    }

    @Test func aFileThatIsNotTextIsKeptAside() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let junk = Data([0x66, 0x6f, 0xff, 0xfe, 0x00, 0x80])
        try junk.write(to: paths.configFile)
        #expect(ConfigFile.load(paths: paths) == Settings())
        var s = Settings()
        s.fontSize = 20
        try ConfigFile.save(s, paths: paths)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("config.bak-") }
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(backups[0])) == junk)
        #expect(ConfigFile.load(paths: paths).fontSize == 20)
    }
}

@Suite struct PreReleaseVersionTests {
    @Test func preReleasesComeBeforeTheRelease() {
        #expect(VersionNumber.isNewer("1.2.0", than: "1.2.0-beta.1"))
        #expect(!VersionNumber.isNewer("1.2.0-beta.1", than: "1.2.0"))
        #expect(VersionNumber.isNewer("1.2.0-beta.2", than: "1.2.0-beta.1"))
        #expect(VersionNumber.isNewer("1.2.0-beta.10", than: "1.2.0-beta.9"))
        #expect(VersionNumber.isNewer("1.2.0-rc.1", than: "1.2.0-beta.3"))
        #expect(VersionNumber.isNewer("1.2.0-beta", than: "1.2.0-alpha.5"))
        #expect(VersionNumber.isNewer("1.2.0-beta.1", than: "1.2.0-beta"))
        #expect(VersionNumber.isNewer("1.2.0-beta.a", than: "1.2.0-beta.1"))
        #expect(VersionNumber.isNewer("v1.2.1-beta.1", than: "1.2.0"))
        #expect(!VersionNumber.isNewer("1.2.0-beta.1", than: "1.2.0-beta.1"))
        #expect(!VersionNumber.isNewer("1.2.0+build.7", than: "1.2.0+build.3"))
        #expect(!VersionNumber.isNewer("v1.2.0", than: "1.2.0"))
    }

    @Test func displayKeepsThePreRelease() {
        #expect(VersionNumber.display("v1.2.0-beta.1") == "1.2.0-beta.1")
        #expect(VersionNumber.display("1.2.0+build.5") == "1.2.0")
        #expect(VersionNumber.prerelease("1.2.0-rc.2") == ["rc", "2"])
        #expect(VersionNumber.parts("1.2.0-rc.2") == [1, 2, 0])
        let json = #"{"tag_name":"v1.3.0-beta.2","assets":[{"name":"Splashdown.dmg","browser_download_url":"https://x/b.dmg"}]}"#
        let release = ReleaseInfo.parse(Data(json.utf8))
        #expect(release?.version == "1.3.0-beta.2")
        #expect(VersionNumber.isNewer(release?.version ?? "", than: "1.3.0-beta.1"))
        #expect(!VersionNumber.isNewer(release?.version ?? "", than: "1.3.0"))
    }
}

@Suite struct FileSafetyTests {
    @Test func idsCannotLeaveTheirFolder() {
        let paths = SplashdownPaths(home: URL(fileURLWithPath: "/tmp/x"))
        let uuid = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        #expect(paths.log(for: uuid).path == "/tmp/x/logs/\(uuid).log")
        #expect(paths.varsFile(context: "my_context-2").path == "/tmp/x/vars/my_context-2.sh")
        for bad in ["../../etc/passwd", "a/b", "", ".", "..", "with space", "ünï", String(repeating: "a", count: 129), "x\0y"] {
            let log = paths.log(for: bad), vars = paths.varsFile(context: bad)
            #expect(log.deletingLastPathComponent().path == "/tmp/x/logs", "\(bad)")
            #expect(vars.deletingLastPathComponent().path == "/tmp/x/vars", "\(bad)")
            #expect(log.lastPathComponent.count == 64 + 4, "\(bad)")
            #expect(SplashdownPaths.fileName(for: bad).allSatisfy { $0.isHexDigit })
        }
        // Stable, and different ids do not share a file.
        #expect(SplashdownPaths.fileName(for: "../a") == SplashdownPaths.fileName(for: "../a"))
        #expect(SplashdownPaths.fileName(for: "../a") != SplashdownPaths.fileName(for: "../b"))
    }

    @Test func atomicFilesAreTheOwnersOnly() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("secret.json")
        try AtomicFile.write("one", to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try AtomicFile.write("two", to: url)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o777 == 0o600)
        #expect(try String(contentsOf: url, encoding: .utf8) == "two")
        // No temporary files are left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["secret.json"])
    }

    @Test func gitThatWritesALotToBothOutputsDoesNotHang() throws {
        let dir = tempDir("git")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Git.run(["init", "-q"], in: dir.path)
        // An alias that runs a shell: 200 KB on standard error, then on standard output.
        try Git.run(["config", "alias.noisy", "!f() { yes e | head -c 200000 >&2; yes o | head -c 200000 | tr -d '\\n'; }; f"], in: dir.path)
        let out = try Git.run(["noisy"], in: dir.path)
        #expect(out.count == 100_000)
        #expect(throws: Git.Failure.self) { try Git.run(["rev-parse", "--verify", "no-such-ref"], in: dir.path) }
    }
}

@Suite struct WorkingDirectoryReportTests {
    /// Runs the line of an integration script that reports the directory, in `directory`.
    func report(_ shell: String, script: String, in directory: String) throws -> String {
        let lines = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.firstIndex(where: { $0.hasPrefix("local _splashdown_p=") }),
              let last = lines.firstIndex(where: { $0.contains("]7;file://") }) else { return "" }
        let body = lines[first...last].joined(separator: "\n")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = shell.hasSuffix("zsh") ? ["-f", "-c", "f() {\n\(body)\n}; HOST=h; f"] : ["--norc", "--noprofile", "-c", "f() {\n\(body)\n}; HOSTNAME=h; f"]
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = ["PATH": "/usr/bin:/bin", "PWD": directory]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitForExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func awkwardDirectoryNamesSurviveTheTrip(shell: String) throws {
        let base = tempDir("osc7")
        defer { try? FileManager.default.removeItem(at: base) }
        let dir = base.appendingPathComponent("100% done #1 ?x&y")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let real = dir.resolvingSymlinksInPath().path
        let script = shell.hasSuffix("zsh") ? ShellIntegration.zshMain : ShellIntegration.bashMain
        let output = try report(shell, script: script, in: real)
        #expect(output.hasPrefix("\u{1b}]7;file://h/") && output.hasSuffix("\u{07}"), "\(output)")
        let reported = String(output.dropFirst("\u{1b}]7;file://h".count).dropLast())
        #expect(!reported.contains(" ") && !reported.contains("#") && !reported.contains("?"), "\(reported)")
        #expect(reported.removingPercentEncoding == real, "\(reported)")
        #expect(URL(string: "file://h" + reported)?.path == real)
    }

    @Test func fishUsesItsOwnURLEscaping() {
        #expect(ShellIntegration.fishMain.contains("string escape --style=url -- $PWD"))
    }
}

@Suite struct TemplateEscapeTests {
    @Test func valuesAreInsertedExactly() {
        #expect(PromptTemplate.fill("Say {{a}}", values: ["a": #"\{{b}}"#]) == #"Say \{{b}}"#)
        #expect(PromptTemplate.fill("{{a}} \\{{lit}}", context: PromptContext(["a": #"\{{x}}"#])) == #"\{{x}} {{lit}}"#)
        #expect(PromptTemplate.fill(#"\{{kept}} and {{a=\{{d}}}}"#) == "{{kept}} and {{d}}")
    }
}

@Suite struct ReplayRecoveryTests {
    @Test func aBrokenSequenceDoesNotSwallowWhatFollows() {
        // An OSC broken off by another escape sequence: everything after it stays.
        #expect(text(ReplaySanitizer.sanitize(bytes("a\(E)]0;title\(E)[31mred\(E)[6nb"))) == "a\(E)]0;title\(E)[31mredb")
        // Broken off by CAN.
        #expect(text(ReplaySanitizer.sanitize(bytes("a\(E)]0;x\u{18}rest"))) == "a\(E)]0;x\u{18}rest")
        // A CSI with a byte that cannot end it.
        #expect(text(ReplaySanitizer.sanitize(bytes("a\(E)[12\u{07}after\(E)[c"))) == "a\(E)[12\u{07}after")
        // A long unterminated string loses only its introducer.
        let long = String(repeating: "line of output\r\n", count: 1000)
        #expect(text(ReplaySanitizer.sanitize(bytes("a\(E)P" + long))) == "a" + long)
        // Ended by another sequence instead: passed on as the terminal saw it.
        #expect(text(ReplaySanitizer.sanitize(bytes("a\(E)]" + long + "\(E)[5n"))) == "a\(E)]" + long)
    }
}
