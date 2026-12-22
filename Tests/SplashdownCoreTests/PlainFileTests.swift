@testable import SplashdownCore
import Foundation
import Testing

@Suite struct PlainFileTests {
    /// Reading a named pipe nobody writes to waits for ever, and the service has one queue for every session.
    @Test(.timeLimit(.minutes(1))) func aNamedPipeInPlaceOfAFileHoldsNothingUp() throws {
        let dir = tempDir("pipe")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipe = dir.appendingPathComponent("pipe.jsonl").path
        #expect(mkfifo(pipe, 0o600) == 0)
        var usage = TranscriptScanner(), conversation = ConversationReader()
        #expect(!usage.scan(path: pipe) && !conversation.scan(path: pipe))

        let head = dir.appendingPathComponent("a"), pointer = dir.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: head.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pointer, withIntermediateDirectories: true)
        #expect(mkfifo(head.path + "/.git/HEAD", 0o600) == 0 && mkfifo(pointer.path + "/.git", 0o600) == 0)
        #expect(Git.currentBranch(at: head.path) == nil && Git.currentBranch(at: pointer.path) == nil)
        #expect(Repos.gitDirs(of: pointer.path) == nil && GitGuard.verdict(pointer.path) == .unreadable)
    }

    @Test func onlySmallTextIsRead() throws {
        let dir = tempDir("plain")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("f").path
        try String(repeating: "a", count: 100).write(toFile: file, atomically: true, encoding: .utf8)
        #expect(PlainFile.text(file, limit: 100)?.count == 100)
        #expect(PlainFile.text(file, limit: 99) == nil && PlainFile.text(dir.path) == nil && PlainFile.text(file + "x") == nil)
    }
}
