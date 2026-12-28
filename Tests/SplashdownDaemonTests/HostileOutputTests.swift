import SplashdownCore
@testable import SplashdownDaemonKit
@testable import SwiftTerm
import Foundation
import Testing

/// What a program prints, or a file shown with cat holds, comes from anywhere.
@Suite struct HostileOutputTests {
    @Test func askingForTheScreensChecksumSaysNothingAndBreaksNothing() {
        let engine = TermEngine(cols: 200, rows: 100, scrollback: 10)
        _ = engine.feed(Array("secret\u{1b}[H".utf8) + Array(String(repeating: "\u{10FFFD}", count: 18_000).utf8))
        var replies: [String] = []
        for query in ["\u{1b}[1;1;1;1;999;999*y", "\u{1b}[1;1;1;1;999;999*\u{0}y"] {
            for case .reply(let bytes) in engine.feed(Array(query.utf8)) { replies.append(String(decoding: bytes, as: UTF8.self)) }
        }
        #expect(replies.count == 2 && replies.allSatisfy { $0.contains("1!~0000") }, "\(replies)")
    }

    /// The last service ended while it read this session's old output: the next one starts without it.
    @Test func outputThatEndedTheServiceIsSetAsideAtTheNextStart() async throws {
        let first = try Harness()
        defer { try? FileManager.default.removeItem(at: first.home) }
        let bad = await first.shell(name: "bad"), good = await first.shell(name: "good")
        first.type(bad, "echo bad-$((40+2))\r")
        first.type(good, "echo good-$((40+2))\r")
        #expect(await first.screenContains(bad, "bad-42"))
        #expect(await first.screenContains(good, "good-42"))
        first.stop()
        try bad.write(to: first.paths.replayingFile, atomically: true, encoding: .utf8)

        let second = try Harness(home: first.home)
        defer { second.cleanup() }
        await second.wait("both back") { second.runtime(bad)?.runState == .running && second.runtime(good)?.runState == .running }
        second.client.send(.attach(bad))
        second.client.send(.attach(good))
        await second.wait("the other one's output") { second.replay(good).contains("good-42") }
        second.type(bad, "echo works-$((1+1))\r")
        #expect(await second.screenContains(bad, "works-2"))
        #expect(!second.replay(bad).contains("bad-42"))
        let aside = try String(decoding: Data(contentsOf: second.paths.log(for: bad).appendingPathExtension("unread")), as: UTF8.self)
        #expect(aside.contains("bad-42"))
        #expect(!FileManager.default.fileExists(atPath: second.paths.replayingFile.path))
    }

    @Test func aPrintedFolderDoesNotMoveTheSession() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "cd /usr/share\r")
        await h.wait("cwd") { h.runtime(id)?.cwd == "/usr/share" }
        h.type(id, "printf '\\e]7;file:///usr/lib\\a'; echo printed-$((1+1)); sleep 1\r")
        #expect(await h.screenContains(id, "printed-2"))
        try await Task.sleep(nanoseconds: 500_000_000) // the folder reaches the app a moment after the text
        #expect(h.runtime(id)?.cwd == "/usr/share")
        // A shell keeps the name the Mac had when it started.
        h.type(id, "HOST=name-on-another-network; cd /usr/lib\r")
        await h.wait("cwd under the old name") { h.runtime(id)?.cwd == "/usr/lib" }
    }

    /// A shell that reports nothing is looked up, also after something printed a report.
    @Test func aPrintedFolderDoesNotStopTheSessionFromBeingFollowed() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .service, name: "plain", command: "/bin/sh"))
        h.type(id, "printf '\\033]7;file://elsewhere/usr/lib\\007'; echo printed-$((1+1))\r")
        #expect(await h.screenContains(id, "printed-2"))
        h.type(id, "cd /usr/share\r")
        await h.wait("followed") { h.runtime(id)?.cwd == "/usr/share" }
    }

    /// The first program of a pipeline names its group, and may be gone while the rest still print.
    @Test func aReportFromAProgramWhoseLeaderHasEndedIsNotBelieved() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "cd /usr/share\r")
        await h.wait("cwd") { h.runtime(id)?.cwd == "/usr/share" }
        h.type(id, "/bin/sleep 0.2 | /bin/sh -c \"sleep 1; printf '\\033]7;file://localhost/usr/lib\\007'; echo printed-\\$((1+1)); sleep 2\"\r")
        #expect(await h.screenContains(id, "printed-2"))
        try await Task.sleep(nanoseconds: 500_000_000) // the folder reaches the app a moment after the text
        #expect(h.runtime(id)?.cwd == "/usr/share")
    }

    @Test func aLinkToAFileThatOpensSomethingElseIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bf-links-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func decision(_ name: String) -> UntrustedTerminalLink.Decision {
            let file = dir.appendingPathComponent(name)
            try? Data("x".utf8).write(to: file)
            return UntrustedTerminalLink(file.absoluteString).decision
        }
        for name in ["a.fileloc", "a.FILELOC", "a.ftploc", "a.vncloc", "a.prefPane", "a.configprofile", "a.jnlp", "a.wflow"] {
            #expect(decision(name) == .deny(.unsafeFile), "\(name)")
        }
        // Shown in Finder instead of opened.
        for name in ["a.dmg", "a.iso", "a.zip", "a.docm", "a.xlsx", "a.ics", "a.vcf", "a.eml", "a.unknownkind", "noextension", "a.ipynb",
                     "a.html", "a.xhtml", "a.svg", "a.m3u8", "a.pls", "a.xml", "a.rss", "a.asx", "a.ram"] {
            _ = decision(name)
            #expect(!UntrustedTerminalLink.opensDirectly(dir.appendingPathComponent(name)), "\(name)")
        }
        for name in ["a.md", "a.txt", "a.swift", "a.ts", "a.rs", "a.toml", "a.json", "a.yaml", "a.log", "a.csv", "a.png", "a.pdf", "a.mp4"] {
            guard case .allow = decision(name) else { Issue.record("\(name) is refused"); continue }
            #expect(UntrustedTerminalLink.opensDirectly(dir.appendingPathComponent(name)), "\(name)")
        }
        for (name, opens) in [("folder", true), ("a.playground", false), ("a.rtfd", false)] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
            #expect(UntrustedTerminalLink.opensDirectly(dir.appendingPathComponent(name)) == opens, "\(name)")
        }
        if case .allow = decision("notes.md") {} else { Issue.record("an ordinary document is opened") }
    }
}
