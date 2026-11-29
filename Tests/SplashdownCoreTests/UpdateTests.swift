import SplashdownCore
import Foundation
import Testing

@Suite struct UpdateTests {
    @Test func versionsCompareByNumberNotByText() {
        #expect(VersionNumber.isNewer("v1.0.1", than: "1.0.0"))
        #expect(VersionNumber.isNewer("1.10.0", than: "1.9.3"))
        #expect(VersionNumber.isNewer("2", than: "1.9.9"))
        #expect(VersionNumber.isNewer("1.0.0.1", than: "1.0"))
        #expect(!VersionNumber.isNewer("1.0.0", than: "1.0.0"))
        #expect(!VersionNumber.isNewer("v1.0", than: "1.0.0"))
        #expect(!VersionNumber.isNewer("0.9.9", than: "1.0.0"))
        #expect(!VersionNumber.isNewer("nonsense", than: "1.0.0"))
        #expect(VersionNumber.isNewer("1.2.0-beta", than: "1.1.9"))
        #expect(VersionNumber.display(" v1.2.0\n") == "1.2.0")
    }

    @Test func releaseJSONGivesTheDiskImageAndItsChecksum() throws {
        let json = """
        {"tag_name":"v1.2.0","assets":[
          {"name":"notes.txt","browser_download_url":"https://example.com/notes.txt"},
          {"name":"Splashdown-1.2.0.dmg.sha256","browser_download_url":"https://example.com/Splashdown-1.2.0.dmg.sha256"},
          {"name":"Splashdown-1.2.0.dmg","browser_download_url":"https://example.com/Splashdown-1.2.0.dmg"}]}
        """
        let release = try #require(ReleaseInfo.parse(Data(json.utf8)))
        #expect(release.tag == "v1.2.0")
        #expect(release.version == "1.2.0")
        #expect(release.diskImageName == "Splashdown-1.2.0.dmg")
        #expect(release.diskImageURL == "https://example.com/Splashdown-1.2.0.dmg")
        #expect(release.checksumURL == "https://example.com/Splashdown-1.2.0.dmg.sha256")
        let bare = try #require(ReleaseInfo.parse(Data(#"{"tag_name":"3.0","assets":[{"name":"B.dmg","browser_download_url":"file:///tmp/B.dmg"}]}"#.utf8)))
        #expect(bare.checksumURL == nil)
        #expect(ReleaseInfo.parse(Data(#"{"tag_name":"v1.2.0","assets":[]}"#.utf8)) == nil)
        #expect(ReleaseInfo.parse(Data(#"{"message":"Not Found"}"#.utf8)) == nil)
        #expect(ReleaseInfo.parse(Data("not json".utf8)) == nil)
    }

    @Test func aReplacedProgramFileHasANewIdentity() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bf-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("one".utf8).write(to: file)
        let first = try #require(BuildIdentity.of(path: file.path))
        #expect(BuildIdentity.of(path: file.path) == first)
        try Data("three".utf8).write(to: file)
        #expect(BuildIdentity.of(path: file.path) != first)
        #expect(BuildIdentity.of(path: file.path + "-missing") == nil)
    }

    @Test func welcomeFromAnOlderServiceStillReads() throws {
        // Services before the build identity existed send a welcome without it.
        let old = #"{"welcome":{"version":2,"pid":7,"startedAt":1700000000000}}"#
        let message = try JSONStore.decoder().decode(ServerMessage.self, from: Data(old.utf8))
        guard case .welcome(let version, let pid, _, let build) = message else { Issue.record("not a welcome"); return }
        #expect(version == 2)
        #expect(pid == 7)
        #expect(build == nil)
        let handoff = Handoff(listenFD: 5, sessions: [.init(id: "a", fd: 9, pid: 10, cols: 80, rows: 24, startedAt: Date(timeIntervalSince1970: 1),
                                                           tracker: AgentTracker(declaredAgent: .claude), pendingWrite: Data([1, 2]))],
                              runtimes: ["a": SessionRuntime(id: "a")], lastSize: [80, 24])
        let back = try JSONStore.decoder().decode(Handoff.self, from: JSONStore.encoder().encode(handoff))
        #expect(back.listenFD == 5)
        #expect(back.sessions.first?.tracker == AgentTracker(declaredAgent: .claude))
        #expect(back.sessions.first?.pendingWrite == Data([1, 2]))
    }
}
