import Foundation
@testable import SplashdownCore
import Testing

/// Splashdown and Splashdown Dev run at the same time without getting at each other's sessions.
@Suite struct AppVariantTests {
    let release = SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .release)
    let dev = SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .dev)

    @Test func eachAppHasItsOwnFolderAndNames() {
        #expect(AppVariant.current == .release) // unless scripts/build-app.sh says otherwise
        #expect(release.home.path.hasSuffix("/Library/Application Support/Splashdown"))
        #expect(dev.home.path.hasSuffix("/Library/Application Support/Splashdown Dev"))
        #expect(release.socket != dev.socket)
        #expect(AppVariant.release.appIdentifier != AppVariant.dev.appIdentifier)
        #expect(AppVariant.release.ctlIdentifier != AppVariant.dev.ctlIdentifier)
    }

    /// Automation, stand-in secrets and test feeds are refused for a standard home, so for both.
    @Test func bothFoldersAreTheUsersOwnWhicheverAppAsks() {
        #expect(release.isStandardHome && dev.isStandardHome)
        #expect(release.isStandardHome(of: .release) && !release.isStandardHome(of: .dev))
        #expect(dev.isStandardHome(of: .dev) && !dev.isStandardHome(of: .release))
        #expect(!SplashdownPaths(home: URL(fileURLWithPath: "/tmp/bf-own")).isStandardHome)
    }

    @Test func anAppStartedFromTheOtherAppsSessionOpensItsOwnFolder() {
        let inRelease = ["SPLASHDOWN_SESSION_ID": "s", "SPLASHDOWN_SOCKET": release.socket, "SPLASHDOWN_HOME": release.home.path, "PATH": "/bin"]
        let inDev = ["SPLASHDOWN_SESSION_ID": "s", "SPLASHDOWN_SOCKET": dev.socket, "SPLASHDOWN_HOME": dev.home.path, "PATH": "/bin"]
        #expect(LaunchEnvironment.withoutSession(inRelease, variant: .dev) == ["PATH": "/bin"])
        #expect(LaunchEnvironment.withoutSession(inDev, variant: .release) == ["PATH": "/bin"])
        // Also when only the folder is left; and its own folder is no reason to start again.
        #expect(LaunchEnvironment.withoutSession(["SPLASHDOWN_HOME": release.home.path], variant: .dev) == [:])
        #expect(LaunchEnvironment.withoutSession(["SPLASHDOWN_HOME": dev.home.path], variant: .dev) == nil)
        #expect(LaunchEnvironment.withoutSession([:], variant: .dev) == nil)
    }
}
