import SplashdownCore
import Testing

@Suite struct LaunchEnvironmentTests {
    @Test func anAppStartedFromASessionLosesOnlyThatSessionsIdentity() {
        let inherited = ["SPLASHDOWN_SESSION_ID": "s1", "SPLASHDOWN_SOCKET": "/x.sock",
                         "SPLASHDOWN_HOME": "/h", "PATH": "/usr/bin"]
        #expect(LaunchEnvironment.withoutSession(inherited) == ["SPLASHDOWN_HOME": "/h", "PATH": "/usr/bin"])
        #expect(LaunchEnvironment.withoutSession(["SPLASHDOWN_SOCKET": "/x.sock"]) == [:])
    }

    @Test func anAppStartedNormallyIsNotStartedAgain() {
        #expect(LaunchEnvironment.withoutSession(["PATH": "/usr/bin", "SPLASHDOWN_HOME": "/h"]) == nil)
    }

    @Test func onlyARefusalBecomesANotice() {
        #expect(LaunchEnvironment.refusalNotice(forServiceError: "Not permitted: an unidentified program cannot type into a session") != nil)
        #expect(LaunchEnvironment.refusalNotice(forServiceError: "Unreadable message") == nil)
    }
}
