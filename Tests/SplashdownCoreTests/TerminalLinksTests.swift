import Foundation
import Testing
@testable import SplashdownCore

@Suite struct TerminalLinksTests {
    /// A repository with a file in docs/ and a sub-folder, in a temporary home.
    private func repository() throws -> (home: String, repo: String) {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("links-\(UUID().uuidString)")
        let repo = home.appendingPathComponent("Projects/My App")
        for folder in [".git", "docs", "Sources/UI"] {
            try FileManager.default.createDirectory(at: repo.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for folder in ["tel", "localhost", "Sources/UI/docs"] {
            try FileManager.default.createDirectory(at: repo.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["docs/STATUS.md", "Sources/UI/App.swift", "main.swift", "Sources/UI/docs/STATUS.md"] {
            try "x".write(to: repo.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try "x".write(to: home.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        return (home.path, repo.path)
    }

    @Test func pathsOpenTheFileInTheSessionFolder() throws {
        let (home, repo) = try repository()
        defer { try? FileManager.default.removeItem(atPath: home) }
        func path(_ link: String, in directory: String?) -> String? {
            TerminalLinks.fileURL(for: link, directory: directory, home: home)?.path
        }
        #expect(path("docs/STATUS.md", in: repo) == repo + "/docs/STATUS.md")
        #expect(path("./docs/STATUS.md", in: repo) == repo + "/docs/STATUS.md")
        // The link in the report: a path from the top of the repository, written with a leading "/".
        #expect(path("/docs/STATUS.md", in: repo) == repo + "/docs/STATUS.md")
        #expect(path(repo + "/docs/STATUS.md", in: nil) == repo + "/docs/STATUS.md")
        // From a sub-folder, the folders above it are tried up to the top of the repository.
        #expect(path("main.swift", in: repo + "/Sources/UI") == repo + "/main.swift")
        // A relative path means the nearest file; a path with a leading "/" means the one at the top.
        #expect(path("docs/STATUS.md", in: repo + "/Sources/UI") == repo + "/Sources/UI/docs/STATUS.md")
        #expect(path("/docs/STATUS.md", in: repo + "/Sources/UI") == repo + "/docs/STATUS.md")
        #expect(path("App.swift", in: repo + "/Sources/UI") == repo + "/Sources/UI/App.swift")
        #expect(path("~/notes.txt", in: repo) == home + "/notes.txt")
        #expect(path("docs", in: repo) == repo + "/docs")
        // A line, a column or a heading after the path does not hide the file.
        #expect(path("Sources/UI/App.swift:12", in: repo) == repo + "/Sources/UI/App.swift")
        #expect(path("main.swift:12:4", in: repo) == repo + "/main.swift")
        #expect(path("docs/STATUS.md#now", in: repo) == repo + "/docs/STATUS.md")
        #expect(path("docs/STATUS.md:3#now", in: repo) == repo + "/docs/STATUS.md")
        // The URL keeps a space in the path.
        #expect(TerminalLinks.fileURL(for: "docs/STATUS.md", directory: repo, home: home)?.absoluteString.contains("My%20App") == true)
    }

    @Test func aMissingFileStillNamesWhereItWasLookedFor() throws {
        let (home, repo) = try repository()
        defer { try? FileManager.default.removeItem(atPath: home) }
        #expect(TerminalLinks.fileURL(for: "docs/gone.md", directory: repo, home: home)?.path == repo + "/docs/gone.md")
        #expect(TerminalLinks.fileURL(for: "/nowhere/gone.md", directory: repo, home: home)?.path == "/nowhere/gone.md")
        // Files outside the repository are not searched for above its top folder.
        try "x".write(toFile: home + "/Projects/outside.txt", atomically: true, encoding: .utf8)
        #expect(TerminalLinks.fileURL(for: "outside.txt", directory: repo, home: home)?.path == repo + "/outside.txt")
        #expect(TerminalLinks.fileURL(for: "docs/STATUS.md", directory: nil, home: home) == nil)
        // A missing file is named without its line number.
        #expect(TerminalLinks.fileURL(for: "gone.swift:12", directory: repo, home: home)?.path == repo + "/gone.swift")
        #expect(TerminalLinks.fileURL(for: "docs/gone.md:3#x", directory: repo, home: home)?.path == repo + "/docs/gone.md")
        // Outside a repository only the session's folder counts.
        let plain = home + "/plain/inner"
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        try "x".write(toFile: home + "/plain/up.txt", atomically: true, encoding: .utf8)
        #expect(TerminalLinks.fileURL(for: "up.txt", directory: plain, home: home)?.path == plain + "/up.txt")
    }

    @Test func realLinksAndUnsafeTextStayAsTheyAre() throws {
        let (home, repo) = try repository()
        defer { try? FileManager.default.removeItem(atPath: home) }
        for link in ["https://example.com/docs/STATUS.md", "mailto:someone@example.com", "file:///etc/hosts", "tel:112",
                     "localhost:8080", "sms:5551234", "//example.com/docs", "", "docs/STATUS.md\n", "docs/\u{202E}STATUS.md",
                     "docs/STATUS.md\u{200B}"] {
            #expect(TerminalLinks.fileURL(for: link, directory: repo, home: home) == nil, "\(link.debugDescription)")
        }
    }

    @Test func aSessionOnAnotherComputerIsRemote() {
        func remote(_ directory: String?, _ program: String = "zsh") -> Bool {
            TerminalLinks.isRemote(shellDirectory: directory, foregroundProcess: program, localHost: "My-Mac.local")
        }
        #expect(!remote(nil))
        #expect(!remote("file:///Users/me/proj"))
        #expect(!remote("file://localhost/Users/me"))
        #expect(!remote("file://my-mac/Users/me"))
        #expect(!remote("file://My-Mac.local/Users/me"))
        #expect(remote("file://server/home/me/proj"))
        #expect(remote(nil, "ssh"))
        #expect(remote("file:///Users/me", "/usr/bin/ssh"))
        #expect(!remote(nil, "claude"))
    }
}
