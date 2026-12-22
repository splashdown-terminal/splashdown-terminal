@testable import SplashdownCore
import Foundation
import Testing

func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
func text(_ b: [UInt8]) -> String { String(decoding: b, as: UTF8.self) }
let E = "\u{1b}"

@Suite struct ReplaySanitizerTests {
    @Test(arguments: [
        "\u{1b}[c", "\u{1b}[>c", "\u{1b}[=c", "\u{1b}[0c", "\u{1b}[5n", "\u{1b}[6n", "\u{1b}[?6n", "\u{1b}[x", "\u{1b}[?2026$p", "\u{1b}[4$p",
        "\u{1b}[>q", "\u{1b}[>0q", "\u{1b}[?u", "\u{1b}[14t", "\u{1b}[18t", "\u{1b}[21t", "\u{1b}[16t", "\u{1b}[1;1;1;1;1*y",
        "\u{1b}]10;?\u{07}", "\u{1b}]11;?\u{1b}\\", "\u{1b}]12;?\u{07}", "\u{1b}]4;1;?\u{07}", "\u{1b}]52;c;?\u{07}", "\u{1b}]7501;?\u{1b}\\",
        "\u{1b}]21;foreground=?\u{07}", "\u{1b}P$qm\u{1b}\\", "\u{1b}P+q544e\u{1b}\\", "\u{1b}_Gi=1,a=q;AAAA\u{1b}\\", "\u{1b}Z", "\u{05}",
        "\u{1b}[1;1;1;1;1*\0y", "\u{1b}[\u{7f}c", "\u{1b}[6\u{05}n",
    ])
    func removesQueries(query: String) {
        #expect(text(ReplaySanitizer.sanitize(bytes("before" + query + "after"))) == "beforeafter")
    }

    @Test(arguments: [
        "\u{1b}[31m", "\u{1b}[2J", "\u{1b}[?1049h", "\u{1b}[10;20H", "\u{1b}[2 q", "\u{1b}[>4;1m", "\u{1b}[8;24;80t", "\u{1b}[22;0t", "\u{1b}[=1u", "\u{1b}[>1u", "\u{1b}[p",
        "\u{1b}]0;title\u{07}", "\u{1b}]7;file://h/p\u{1b}\\", "\u{1b}]10;#ffffff\u{07}", "\u{1b}]4;1;rgb:ff/00/00\u{07}", "\u{1b}]52;c;aGk=\u{07}",
        "\u{1b}]133;A\u{07}", "\u{1b}]7501;state=working\u{1b}\\", "\u{1b}]8;;http://x\u{1b}\\", "\u{1b}P1$r0m\u{1b}\\", "\u{1b}_Ga=T,f=100;AAAA\u{1b}\\",
        "\u{1b}^pm\u{1b}\\", "\u{1b}7", "\u{1b}=", "\u{1b}(B", "plain ünï 🚀 text\r\n", "\u{1b}]\u{07}",
    ])
    func keepsEverythingElse(sequence: String) {
        let input = bytes("a" + sequence + "b")
        #expect(ReplaySanitizer.sanitize(input) == input)
    }

    @Test func aControlCharacterInsideAQueryIsStillCarriedOut() {
        #expect(text(ReplaySanitizer.sanitize(bytes("a\u{1b}[6\nnb"))) == "a\nb")
    }

    @Test func keepsIncompleteTails() {
        // The program's next output completes a sequence cut off at the end of the log.
        #expect(text(ReplaySanitizer.sanitize(bytes("ok\u{1b}[12;"))) == "ok\u{1b}[12;")
        #expect(text(ReplaySanitizer.sanitize(bytes("ok\u{1b}]0;no terminator"))) == "ok\u{1b}]0;no terminator")
        #expect(text(ReplaySanitizer.sanitize(bytes("ok\u{1b}"))) == "ok\u{1b}")
        #expect(ReplaySanitizer.sanitize([]) == [])
    }

    @Test func modePreamble() {
        #expect(ReplaySanitizer.modePreamble(alternateScreen: false, applicationCursor: false, bracketedPaste: false, mouseMode: nil, focusReporting: false).isEmpty)
        let all = text(ReplaySanitizer.modePreamble(alternateScreen: true, applicationCursor: true, bracketedPaste: true, mouseMode: 1002, focusReporting: true))
        #expect(all == "\(E)[?1049h\(E)[?1h\(E)[?2004h\(E)[?1002h\(E)[?1006h\(E)[?1004h")
    }

    @Test func truncateKeepsWholeLines() {
        let data = Data("line one\nline two\nline three\n".utf8)
        #expect(ReplaySanitizer.truncate(data, keep: 1000) == data)
        #expect(String(decoding: ReplaySanitizer.truncate(data, keep: 14), as: UTF8.self) == "line three\n")
        // No newline to cut at: plain byte cut.
        #expect(String(decoding: ReplaySanitizer.truncate(Data("abcdefgh".utf8), keep: 3), as: UTF8.self) == "fgh")
        // Only newline is the very last byte: plain byte cut.
        #expect(String(decoding: ReplaySanitizer.truncate(Data("abcdefg\n".utf8), keep: 3), as: UTF8.self) == "fg\n")
    }
}

@Suite struct PromptEndMarkTests {
    @Test func zshEndOfLineMarkerIsDroppedFromReplay() {
        let mark = "\u{1b}[1m\u{1b}[7m%\u{1b}[27m\u{1b}[1m\u{1b}[0m" + String(repeating: " ", count: 99) + "\r \r"
        let prompt = "\u{1b}]133;A\u{07}me@host ~ % "
        let recorded = Array(("first\r\n" + mark + prompt + "ls\r\n" + mark + prompt).utf8)
        let replay = String(decoding: ReplaySanitizer.sanitize(recorded), as: UTF8.self)
        #expect(replay == "first\r\n" + prompt + "ls\r\n" + prompt)
        // The root prompt uses "#".
        let root = "\u{1b}[1m\u{1b}[7m#\u{1b}[27m\u{1b}[1m\u{1b}[0m   \r \r$ "
        #expect(String(decoding: ReplaySanitizer.sanitize(Array(root.utf8)), as: UTF8.self) == "$ ")
        // Look-alikes are left alone: other text in the same style, or a marker cut short.
        let bold = "\u{1b}[1m\u{1b}[7mX\u{1b}[27m\u{1b}[1m\u{1b}[0m  \r \r"
        #expect(ReplaySanitizer.sanitize(Array(bold.utf8)) == Array(bold.utf8))
        let noErase = "\u{1b}[1m\u{1b}[7m%\u{1b}[27m\u{1b}[1m\u{1b}[0m   text"
        #expect(ReplaySanitizer.sanitize(Array(noErase.utf8)) == Array(noErase.utf8))
        let cut = "\u{1b}[1m\u{1b}[7m%\u{1b}[27m"
        #expect(ReplaySanitizer.sanitize(Array(cut.utf8)) == Array(cut.utf8))
    }
}

@Suite struct OSCScannerTests {
    @Test func extractsWithBothTerminators() {
        var s = OSCScanner()
        let events = s.feed(bytes("x\(E)]133;D;1\u{07}y\(E)]7;file://h/tmp\(E)\\z\(E)]2\u{07}\(E)[31m"))
        #expect(events == [.init(code: 133, payload: "D;1"), .init(code: 7, payload: "file://h/tmp"), .init(code: 2, payload: "")])
    }

    @Test func survivesAnySplitPoint() {
        let stream = bytes("ab\(E)]7702;aGVsbG8=\u{07}cd\(E)]133;A\(E)\\ef")
        for cut in 0...stream.count {
            var s = OSCScanner()
            let events = s.feed(stream[..<cut]) + s.feed(stream[cut...])
            #expect(events == [.init(code: 7702, payload: "aGVsbG8="), .init(code: 133, payload: "A")], "cut at \(cut)")
        }
    }

    @Test func ignoresMalformedSequences() {
        var s = OSCScanner()
        #expect(s.feed(bytes("\(E)]notanumber;x\u{07}")).isEmpty)
        // ESC inside an OSC that is not a terminator abandons it; ESC ] starts over.
        #expect(s.feed(bytes("\(E)]1;abc\(E)X\(E)]2;ok\u{07}")) == [.init(code: 2, payload: "ok")])
        #expect(s.feed(bytes("\(E)]1;abc\(E)]3;new\u{07}")) == [.init(code: 3, payload: "new")])
        #expect(s.feed(bytes("\(E)\(E)]4;x\u{07}")) == [.init(code: 4, payload: "x")])
        // Oversized payloads are capped rather than growing without bound.
        let big = s.feed(bytes("\(E)]9;" + String(repeating: "x", count: 20_000) + "\u{07}"))
        #expect(big.first?.payload.count == OSCScanner.maxLength - 2)
    }

    @Test func notificationParsing() {
        func note(_ code: Int, _ payload: String) -> (String, String)? {
            OSCScanner.notification(.init(code: code, payload: payload)).map { ($0.title, $0.body) }
        }
        #expect(note(9, "Build done")! == ("", "Build done"))
        #expect(note(9, "4;1;50") == nil)
        #expect(note(9, "4") == nil)
        #expect(note(9, "") == nil)
        #expect(note(9, "3 tests failed; see log")! == ("", "3 tests failed; see log"))
        #expect(note(777, "notify;Title;Body; with; semis")! == ("Title", "Body; with; semis"))
        #expect(note(777, "notify;OnlyTitle")! == ("OnlyTitle", ""))
        #expect(note(777, "notify")! == ("", ""))
        #expect(note(777, "other;x") == nil)
        #expect(note(99, "i=1:d=0;Hello")! == ("Hello", ""))
        #expect(note(99, "i=1:p=body;Details")! == ("", "Details"))
        #expect(note(99, "i=1;") == nil)
        #expect(note(99, "nosemi") == nil)
        #expect(note(0, "title") == nil)
    }
}

@Suite struct FrameTests {
    @Test func roundTripsEveryFrameType() {
        let frames: [Frame] = [.json(Data("{\"a\":1}".utf8)), .output(session: "sess-1", data: Data([0, 1, 2, 255])),
                               .replay(session: "ünï", data: Data()), .input(session: "", data: Data("ls\r".utf8))]
        var decoder = FrameDecoder()
        var stream = Data()
        for f in frames { stream.append(f.encoded()) }
        #expect(decoder.append(stream) == frames)
        #expect(!decoder.failed)
    }

    @Test func handlesFragmentation() {
        let frames: [Frame] = [.output(session: "s", data: Data(repeating: 7, count: 1000)), .message(ClientMessage.ping(request: 5))]
        var stream = Data()
        for f in frames { stream.append(f.encoded()) }
        var decoder = FrameDecoder()
        var got: [Frame] = []
        for byte in stream { got += decoder.append(Data([byte])) }
        #expect(got == frames)
        #expect(got[1].decode(ClientMessage.self) == .ping(request: 5))
        #expect(got[0].decode(ClientMessage.self) == nil)
    }

    @Test func rejectsOversizeAndZeroLength() {
        var decoder = FrameDecoder()
        #expect(decoder.append(Data([0xff, 0xff, 0xff, 0xff, 1])).isEmpty)
        #expect(decoder.failed)
        #expect(decoder.append(Frame.json(Data()).encoded()).isEmpty)
        var zero = FrameDecoder()
        _ = zero.append(Data([0, 0, 0, 0, 0]))
        #expect(zero.failed)
    }

    @Test func skipsUnknownAndMalformedFrames() {
        var decoder = FrameDecoder()
        var stream = Data([0, 0, 0, 3, 99, 1, 2])           // unknown type 99
        stream.append(Data([0, 0, 0, 3, 2, 200, 1]))         // output frame whose id length exceeds the body
        stream.append(Data([0, 0, 0, 1, 3]))                 // replay frame with no body at all
        stream.append(Data([0, 0, 0, 3, 4, 200, 1]))         // malformed input frame
        stream.append(Frame.json(Data("x".utf8)).encoded())
        #expect(decoder.append(stream) == [.json(Data("x".utf8))])
    }

    @Test func longSessionIDsAreClamped() {
        let long = String(repeating: "a", count: 300)
        var decoder = FrameDecoder()
        let frames = decoder.append(Frame.output(session: long, data: Data("z".utf8)).encoded())
        #expect(frames == [.output(session: String(repeating: "a", count: 255), data: Data("z".utf8))])
    }

    @Test func messagesRoundTripThroughJSON() throws {
        let context = WorkContext(name: "R", layout: .split(axis: .vertical, ratio: 0.3, first: .leaf("a"), second: .leaf("b")))
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let spec = SessionSpec(contextID: context.id, kind: .portForward, name: "pf", command: "kubectl port-forward", port: 5432, createdAt: at)
        let client: [ClientMessage] = [
            .hello(version: 1, client: "app"), .hello(version: 2, client: "app", changes: true), .reorder(sessions: ["a"], contexts: ["r"]), .putContext(context), .deleteContext("r"),
            .setActiveContext("r"), .putSession(spec, start: true), .deleteSession("s"), .restartSession("s"), .stopSession("s"),
            .attach("s"), .detach("s"), .resize("s", cols: 120, rows: 40), .focus(nil), .focus("s"),
            .putAliases([AliasEntry(name: "a", value: "b")]), .putEnv([EnvEntry(name: "A", value: "B", secret: true)]),
            .putTodos([TodoItem(title: "t", createdAt: at, completedAt: at)]), .dismissAction("x"), .dismissAllActions,
            .hook(sessionID: "s", payload: Data("{}".utf8)), .notify(sessionID: nil, title: "t", body: "b"),
            .screenText(request: 1, sessionID: "s", lines: 10), .searchOutput(request: 2, query: "q", limit: 5),
            .shutdown(killSessions: true), .ping(request: 3),
        ]
        for message in client {
            let decoded = try #require(Frame.message(message).decode(ClientMessage.self))
            #expect(decoded == message)
        }
        var runtime = SessionRuntime(id: "s")
        runtime.agentState = .waiting
        runtime.lastActivity = at
        let snapshot = Snapshot(workspace: Workspace(contexts: [context], sessions: [spec]), runtimes: ["s": runtime],
                                actions: [ActionItem(sessionID: "s", kind: .question, title: "?", options: [ActionOption(label: "Yes", keys: "1")], createdAt: at)], revision: 9)
        let server: [ServerMessage] = [
            .welcome(version: 1, pid: 42, startedAt: Date(timeIntervalSince1970: 1_700_000_000)), .snapshot(snapshot),
            .screenText(request: 1, lines: ["a", "b"]), .searchResults(request: 2, hits: [OutputHit(sessionID: "s", row: 3, text: "x")]),
            .event(.agentWaiting, sessionID: "s", title: "t", body: "b"), .pong(request: 3), .error("bad"),
            .snapshotChange(SnapshotChange(from: Snapshot(revision: 8), to: snapshot)),
        ]
        for message in server {
            let decoded = try #require(Frame.message(message).decode(ServerMessage.self))
            #expect(decoded == message)
        }
        #expect(SplashdownProtocol.version >= 1)
    }

    @Test func aSnapshotChangeCarriesOnlyWhatMoved() throws {
        // Whole seconds, so what went over the wire compares equal.
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let context = WorkContext(name: "R")
        let a = SessionSpec(contextID: context.id, kind: .shell, name: "a", createdAt: at)
        let b = SessionSpec(contextID: context.id, kind: .shell, name: "b", createdAt: at)
        var ra = SessionRuntime(id: a.id), rb = SessionRuntime(id: b.id)
        ra.foregroundProcess = "zsh"
        rb.foregroundProcess = "zsh"
        ra.lastActivity = at
        rb.lastActivity = at
        let old = Snapshot(workspace: Workspace(contexts: [context], sessions: [a, b]), runtimes: [a.id: ra, b.id: rb], revision: 4)

        // One session's process changed: only its runtime travels.
        var new = old
        new.revision = 5
        new.runtimes[a.id]?.foregroundProcess = "vim"
        let change = SnapshotChange(from: old, to: new)
        #expect(change.base == 4 && change.revision == 5)
        #expect(Array(change.runtimes.keys) == [a.id])
        #expect(change.removedRuntimes.isEmpty)
        #expect(change.rest == nil)
        #expect(change.applied(to: old) == new)
        // Made against another revision, it is refused rather than applied wrongly.
        #expect(change.applied(to: new) == nil)

        // A session went away and the workspace changed: both are in the change.
        var later = new
        later.revision = 9
        later.runtimes[b.id] = nil
        later.workspace.sessions.removeAll { $0.id == b.id }
        later.plan = PlanUsage(updatedAt: at)
        let second = SnapshotChange(from: new, to: later)
        #expect(second.runtimes.isEmpty)
        #expect(second.removedRuntimes == [b.id])
        #expect(second.rest?.workspace == later.workspace)
        #expect(second.rest?.runtimes.isEmpty == true)
        #expect(second.applied(to: new) == later)
        // And it survives the wire.
        let decoded = try #require(Frame.message(ServerMessage.snapshotChange(second)).decode(ServerMessage.self))
        guard case .snapshotChange(let back) = decoded else { Issue.record("not a change"); return }
        #expect(back.applied(to: new) == later)
    }
}
