import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

/// A download is installed only when Splashdown's developer signed it; a build of a checkout needs no such thing.
@Suite struct UpdaterTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    static func run(_ command: [String], env: [String: String] = env) -> (status: Int32, output: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: command[0])
        p.arguments = Array(command.dropFirst())
        p.environment = env
        p.currentDirectoryURL = root
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitForExit()
        return (p.terminationStatus, output)
    }

    /// An ad-hoc signed app that calls itself Splashdown.
    static func app(version: String, in folder: URL) throws -> URL {
        let app = folder.appendingPathComponent("Splashdown.app"), macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        for name in ["Splashdown", "splashdownctl"] {
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macOS.appendingPathComponent(name).path)
        }
        let info: NSDictionary = ["CFBundleIdentifier": "io.github.splashdown-terminal.splashdown", "CFBundleExecutable": "Splashdown",
                                  "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        for part in [macOS.appendingPathComponent("splashdownctl").path, app.path] {
            #expect(run(["/usr/bin/codesign", "--force", "--sign", "-", part]).status == 0)
        }
        return app
    }

    static func version(_ app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test func aDownloadOurDeveloperDidNotSignIsRefusedEvenWithTheRightChecksum() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-upd-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = try Self.app(version: "1.0.0", in: dir.appendingPathComponent("Applications"))
        let source = dir.appendingPathComponent("image")
        _ = try Self.app(version: "99.0.0", in: source)
        let image = dir.appendingPathComponent("Splashdown-99.0.0.dmg")
        try #require(Self.run(["/usr/bin/hdiutil", "create", "-volname", "Splashdown test", "-srcfolder", source.path, "-format", "UDZO", image.path]).status == 0)
        let sum = Self.run(["/usr/bin/shasum", "-a", "256", image.path]).output
        try sum.write(toFile: image.path + ".sha256", atomically: true, encoding: .utf8)
        let feed = dir.appendingPathComponent("release.json")
        try """
        {"tag_name":"v99.0.0","assets":[{"name":"Splashdown-99.0.0.dmg","browser_download_url":"file://\(image.path)"},
        {"name":"Splashdown-99.0.0.dmg.sha256","browser_download_url":"file://\(image.path).sha256"}]}
        """.write(to: feed, atomically: true, encoding: .utf8)
        var env = Self.env
        env["SPLASHDOWN_UPDATE_FEED"] = feed.path
        env["SPLASHDOWN_HOME"] = dir.appendingPathComponent("state").path
        let executable = installed.appendingPathComponent("Contents/MacOS/Splashdown")

        // The installed copy is ad-hoc signed, which used to let any other ad-hoc signed app replace it.
        var outcome = Updater.run(executable: executable, currentVersion: "1.0.0", environment: env) { _ in }
        #expect(outcome == .failed("the download is not signed by Splashdown's developer, so it was not installed"))
        #expect(Self.version(installed) == "1.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/Applications") == ["Splashdown.app"])
        // The rest of the way works, with a requirement this build meets.
        env["SPLASHDOWN_UPDATE_REQUIREMENT"] = #"identifier "io.github.splashdown-terminal.splashdown""#
        outcome = Updater.run(executable: executable, currentVersion: "1.0.0", environment: env) { _ in }
        #expect(outcome == .installed("99.0.0"), "\(outcome)")
        #expect(Self.version(installed) == "99.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path + "/Applications") == ["Splashdown.app"])
    }

    @Test func theReleaseIsCheckedForWhatIsAskedOfIt() throws {
        // The checks are a script of their own, which the workflow and scripts/release-local.sh both run.
        let workflow = try String(contentsOf: Self.root.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)
        #expect(workflow.contains(#"run: scripts/check-release.sh "$VERSION""#))
        let local = try String(contentsOf: Self.root.appendingPathComponent("scripts/release-local.sh"), encoding: .utf8)
        #expect(local.contains(#"scripts/check-release.sh "$VERSION""#))
        let checks = try String(contentsOf: Self.root.appendingPathComponent("scripts/check-release.sh"), encoding: .utf8)
        #expect(checks.contains(#"-R="identifier \"$IDENTIFIER\" and $REQUIREMENT" "$app""#))
        let run = Self.run(["/bin/bash", "-c", "eval \"$(grep '^IDENTIFIER=' install.sh)\"; printf %s \"$IDENTIFIER\""])
        #expect(run.output == "io.github.splashdown-terminal.splashdown")
    }

    @Test func nothingButHttpsIsDownloaded() throws {
        // 1 is curl's "unsupported protocol": it is refused before anything is asked of the address.
        #expect(Self.run(Updater.Tool.download + ["http://127.0.0.1:9/"]).status == 1)
        #expect(Updater.Tool.download.contains("--proto-redir"))
        let script = try String(contentsOf: Self.root.appendingPathComponent("install.sh"), encoding: .utf8)
        let calls = script.split(separator: "\n").filter { $0.contains("curl ") && !$0.hasPrefix("#") }
        #expect(calls.count == 3 && calls.allSatisfy { $0.contains("--proto '=https' --proto-redir '=https'") })
    }

    @Test func theRequirementIsOneCodesignReadsAndTheInstallerAsksTheSame() throws {
        #expect(Self.run(["/usr/bin/csreq", "-r=" + Updater.releaseRequirement, "-t"]).status == 0)
        let script = try String(contentsOf: Self.root.appendingPathComponent("install.sh"), encoding: .utf8)
        #expect(script.contains("REQUIREMENT='\(Updater.releaseRequirement)'"))
        #expect(!script.contains("xattr"))
        // Signed by Apple itself is not signed by us.
        #expect(!Updater.isSigned(URL(fileURLWithPath: "/usr/bin/true"), as: Updater.releaseRequirement, env: Self.env))
        #expect(Updater.isSigned(URL(fileURLWithPath: "/usr/bin/true"), as: "anchor apple", env: Self.env))
        // One codesign cannot read is a no as well.
        #expect(!Updater.isSigned(URL(fileURLWithPath: "/usr/bin/true"), as: "not a requirement (", env: Self.env))
    }

    @Test func anotherRequirementIsOnlyForTests() {
        let app = URL(fileURLWithPath: "/nonexistent.app"), wanted = ["SPLASHDOWN_UPDATE_REQUIREMENT": "anchor apple"]
        func override(_ more: [String: String]) -> String? {
            Updater.requirementOverride(environment: wanted.merging(more) { $1 }, replacing: app)
        }
        #expect(override([:]) == nil)
        #expect(override(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json"]) == nil)
        #expect(override(["SPLASHDOWN_HOME": "/tmp/bf-own"]) == nil)
        #expect(override(["SPLASHDOWN_UPDATE_FEED": "/tmp/feed.json", "SPLASHDOWN_HOME": "/tmp/bf-own"]) == "anchor apple")
    }

    @Test func theInstallScriptKeepsTheOldAppWhenTheNewOneIsNotOurs() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-ins-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let apps = dir.appendingPathComponent("Applications")
        let installed = try Self.app(version: "1.0.0", in: apps), new = try Self.app(version: "2.0.0", in: dir.appendingPathComponent("image"))
        func place(_ before: String = "") -> (status: Int32, output: String) {
            Self.run(["/bin/bash", "-c", "source ./install.sh; \(before) place_app '\(new.path)' '\(apps.path)'"])
        }
        let refused = place()
        #expect(refused.status != 0 && refused.output.contains("not signed by Splashdown's developer"), "\(refused.output)")
        #expect(Self.version(installed) == "1.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: apps.path) == ["Splashdown.app"])
        let placed = place("REQUIREMENT='identifier \"io.github.splashdown-terminal.splashdown\"';")
        #expect(placed.status == 0 && Self.version(installed) == "2.0.0", "\(placed.output)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: apps.path) == ["Splashdown.app"])
    }

    @Test func theInstallScriptRefusesALinkAndAnOlderVersionAndRecoversAnInterruptedRun() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-ins-\(UUID().uuidString.prefix(8))"), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let apps = dir.appendingPathComponent("Applications"), image = dir.appendingPathComponent("image")
        let installed = try Self.app(version: "2.0.0", in: apps), old = try Self.app(version: "1.9.0", in: image)
        let link = dir.appendingPathComponent("link.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: installed)
        func place(_ app: URL) -> (status: Int32, output: String) {
            Self.run(["/bin/bash", "-c", "source ./install.sh; REQUIREMENT='!anchor apple'; place_app '\(app.path)' '\(apps.path)'"])
        }
        #expect(!Updater.isFolder(link) && Updater.isFolder(installed)) // the updater asks the same
        #expect(place(link).status != 0)
        #expect(Self.version(installed) == "2.0.0")
        let older = place(old)
        #expect(older.status != 0 && older.output.contains("is newer than the download"), "\(older.output)")
        #expect(Self.version(installed) == "2.0.0")
        // Stopped between the two moves: the old app is the only one there is.
        try fm.moveItem(at: installed, to: apps.appendingPathComponent(".Splashdown.app.old"))
        #expect(place(link).status != 0)
        #expect(Self.version(installed) == "2.0.0")
        // Another program of the same signer is not Splashdown.
        let program = image.appendingPathComponent("Splashdown.app").path
        #expect(Self.run(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier", "another.program", program]).status == 0)
        try fm.removeItem(at: installed)
        #expect(place(old).output.contains("not signed by Splashdown's developer"))
        #expect(!fm.fileExists(atPath: installed.path))
    }

    /// Which identity a build of a checkout gets, with stand-ins for the keychain and the running service.
    @Test func aLocalBuildUsesTheDeveloperIDWhenThisMacHasIt() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-id-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("bin"), app = dir.appendingPathComponent("Splashdown.app"), state = dir.appendingPathComponent("state")
        for folder in [bin, app, state] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        func tool(_ name: String, _ body: String) throws {
            let path = bin.appendingPathComponent(name).path
            try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
            chmod(path, 0o755)
        }
        let ours = String(repeating: "A1", count: 20), other = String(repeating: "B2", count: 20)
        func keychain(_ lines: [String]) throws { try tool("security", "cat <<'TEXT'\n\(lines.joined(separator: "\n"))\n     \(lines.count) valid identities found\nTEXT") }
        func service(team: String, from folder: String) throws {
            try tool("codesign", "echo 'TeamIdentifier=\(team)' >&2")
            try tool("lsof", "echo p1; echo 'n\(folder)/Contents/MacOS/splashdownctl'")
        }
        func identity(_ explicit: String? = nil, for target: URL? = nil) -> (status: Int32, output: String) {
            var env = ["PATH": bin.path + ":/usr/bin:/bin", "SPLASHDOWN_HOME": state.path, "HOME": dir.path]
            env["CODESIGN_IDENTITY"] = explicit
            return Self.run(["/bin/bash", "scripts/signing-identity.sh"] + (target.map { [$0.path] } ?? []), env: env)
        }
        let foreign = #"  1) \#(other) "Developer ID Application: Someone Else (ZZZZZZZZZZ)""#
        let real = URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path
        let folder = real.hasPrefix("/private") ? real : "/private" + real

        try keychain([foreign, #"  2) \#(ours) "Developer ID Application: Test (27S8VA45ZG)""#])
        try service(team: "27S8VA45ZG", from: folder)
        try "\(getpid())\n".write(to: state.appendingPathComponent("daemon.pid"), atomically: true, encoding: .utf8)
        #expect(identity(for: app) == (0, ours + "\n"))
        #expect(identity("-") == (0, "-\n"))
        #expect(identity("Somebody", for: app) == (0, "Somebody\n"))

        // Without the certificate the build is ad-hoc, which a running signed service would shut out.
        try keychain([foreign])
        #expect(identity() == (0, "-\n"))
        let stopped = identity(for: app)
        #expect(stopped.status == 1 && stopped.output.contains("Nothing was changed"), "\(stopped.output)")
        let insisted = identity("-", for: app)
        #expect(insisted.status == 0 && insisted.output.hasSuffix("\n-\n") && insisted.output.contains("will not let this ad-hoc build in"))
        // An ad-hoc signed service, a service of another copy, and none at all are no obstacle.
        try service(team: "not set", from: folder)
        #expect(identity(for: app) == (0, "-\n"))
        try service(team: "27S8VA45ZG", from: "/elsewhere/Splashdown.app")
        #expect(identity(for: app) == (0, "-\n"))
        try service(team: "27S8VA45ZG", from: folder)
        try FileManager.default.removeItem(at: state.appendingPathComponent("daemon.pid"))
        #expect(identity(for: app) == (0, "-\n"))
    }

    @Test func splashdownDevIsNeverReplacedByARelease() {
        let outcome = Updater.run(executable: URL(fileURLWithPath: "/Applications/Splashdown Dev.app/Contents/MacOS/Splashdown"),
                                  currentVersion: "0.0.1", environment: Self.env, variant: .dev) { _ in Issue.record("it looked for a release") }
        #expect(outcome == .failed("Splashdown Dev is built from a checkout: run scripts/update-local.sh there"))
    }

    /// `scripts/update-local.sh` as run from a session of the released app, with stand-ins for the build and for `open`.
    @Test func aLocalBuildGoesInBesideTheReleasedAppAndNeverOverIt() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-loc-\(UUID().uuidString.prefix(8))"), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let checkout = dir.appendingPathComponent("checkout"), scripts = checkout.appendingPathComponent("scripts")
        let bin = dir.appendingPathComponent("bin"), apps = dir.appendingPathComponent("Applications")
        for folder in [scripts, bin, apps, checkout.appendingPathComponent("Sources/SplashdownDaemonKit")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try fm.copyItem(at: Self.root.appendingPathComponent("scripts/update-local.sh"), to: scripts.appendingPathComponent("update-local.sh"))
        try fm.copyItem(at: Self.root.appendingPathComponent("Sources/SplashdownDaemonKit/SessionHost.swift"),
                        to: checkout.appendingPathComponent("Sources/SplashdownDaemonKit/SessionHost.swift"))
        func tool(_ url: URL, _ body: String) throws {
            try "#!/bin/bash\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            chmod(url.path, 0o755)
        }
        func plist(_ app: String, _ identifier: String) -> String {
            "mkdir -p '\(app)/Contents'; /usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string \(identifier)' '\(app)/Contents/Info.plist' >/dev/null"
        }
        try tool(scripts.appendingPathComponent("signing-identity.sh"), "echo -")
        try tool(scripts.appendingPathComponent("build-app.sh"),
                 "echo \"$*\" > '\(dir.path)/built'; rm -rf 'dist/Splashdown Dev.app'; " + plist("dist/Splashdown Dev.app", AppVariant.dev.appIdentifier))
        try tool(bin.appendingPathComponent("open"), "echo \"$1\" > '\(dir.path)/opened'; env > '\(dir.path)/env'")
        try tool(bin.appendingPathComponent("pgrep"), "exit 1")
        let released = apps.appendingPathComponent("Splashdown.app"), dev = apps.appendingPathComponent("Splashdown Dev.app")
        #expect(Self.run(["/bin/bash", "-c", plist(released.path, AppVariant.release.appIdentifier)]).status == 0)
        func update(_ target: URL) -> (status: Int32, output: String) {
            Self.run(["/bin/bash", scripts.appendingPathComponent("update-local.sh").path],
                     env: ["PATH": bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": dir.path, "SPLASHDOWN_APP": target.path,
                           "SPLASHDOWN_HOME": "/live", "SPLASHDOWN_SOCKET": "/live/daemon.sock", "SPLASHDOWN_SESSION_ID": "s", "A_SECRET": "x"])
        }
        let refused = update(released)
        #expect(refused.status == 1 && refused.output.contains("is not Splashdown Dev"), "\(refused.output)")
        #expect(!fm.fileExists(atPath: dir.path + "/built"))
        // The first time, and again over the one before.
        for _ in 0..<2 {
            let done = update(dev)
            #expect(done.status == 0, "\(done.output)")
            #expect(try fm.contentsOfDirectory(atPath: apps.path).sorted() == ["Splashdown Dev.app", "Splashdown.app"])
        }
        #expect(try String(contentsOfFile: dir.path + "/built", encoding: .utf8) == "release dev\n")
        #expect(try String(contentsOfFile: dir.path + "/opened", encoding: .utf8) == dev.path + "\n")
        // Nothing of the session it was run from reaches the app.
        let passed = try String(contentsOfFile: dir.path + "/env", encoding: .utf8)
        #expect(!passed.contains("SPLASHDOWN_") && !passed.contains("A_SECRET"), "\(passed)")
    }
}
