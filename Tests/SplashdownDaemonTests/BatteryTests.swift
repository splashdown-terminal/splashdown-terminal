import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Testing

@Suite struct BatteryTests {
    @Test func aSessionThatBurnsCPUShowsItAndStopsShowingItWhenItStops() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .shell, name: "busy"))
        // A child of the shell that keeps one core busy (not the shell itself).
        h.type(id, "sh -c 'while :; do :; done'\r")
        await h.wait("CPU shown", timeout: 15) { (h.runtime(id)?.cpu ?? 0) >= 70 }
        h.type(id, "\u{3}")
        // Once the loop has ended and the shell has waited for it, its time is not counted again.
        await h.wait("CPU gone", timeout: 15) {
            #expect((h.runtime(id)?.cpu ?? 0) <= 150)
            return h.runtime(id)?.cpu == nil
        }
    }

    @Test func shortRunsBetweenMeasurementsCountToo() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .shell, name: "build"))
        // Like a build: one short process after another, most of them started and ended between two
        // measurements (0.4 s apart here).
        h.type(id, "while :; do sh -c 'i=0; while [ $i -lt 3000 ]; do i=$((i+1)); done'; done\r")
        await h.wait("CPU shown", timeout: 15) { (h.runtime(id)?.cpu ?? 0) >= 60 }
        h.type(id, "\u{3}")
    }

    @Test func aChildMeasuredWhileItRanIsNotCountedAgainWhenItEnds() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.open(SessionSpec(contextID: h.contextID, kind: .shell, name: "tests"))
        // Children that each keep a core busy for 0.6 s: measured once or twice while they run (every
        // 0.4 s here), then waited for by the shell, which adds their whole time to its own. Each says
        // when it has ended.
        h.type(id, "while :; do zsh -fc 'zmodload zsh/datetime; e=$((EPOCHREALTIME+0.6)); while ((EPOCHREALTIME<e)); do :; done'; echo ended-$((1+1)); done\r")
        await h.wait("CPU shown", timeout: 15) { (h.runtime(id)?.cpu ?? 0) >= 60 }
        // Across two children ending after that: one core's worth, never more.
        func ended() -> Int { h.output(id).components(separatedBy: "ended-2").count - 1 }
        let before = ended()
        let deadline = Date().addingTimeInterval(10)
        while ended() < before + 2, Date() < deadline {
            #expect((h.runtime(id)?.cpu ?? 0) <= 150)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(ended() >= before + 2)
        // And the measurement just after the second ending (0.4 s apart).
        for _ in 0..<5 {
            #expect((h.runtime(id)?.cpu ?? 0) <= 150)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        h.type(id, "\u{3}")
    }

    @Test func cpuIsShownFrom20PercentInCoarseSteps() {
        #expect(SessionHost.shownCPU(0) == nil)
        #expect(SessionHost.shownCPU(19.9) == nil)
        #expect(SessionHost.shownCPU(20) == 20)
        #expect(SessionHost.shownCPU(44) == 40)
        #expect(SessionHost.shownCPU(96) == 100)
        #expect(SessionHost.shownCPU(130) == 150)
        #expect(SessionHost.shownCPU(204) == 200)
    }

    @Test func aProcessTreeAndItsCPUTimeAreRead() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        #expect(ProcInfo.children(getpid()).contains(child.processIdentifier))
        #expect(ProcInfo.tree(getpid()).contains { $0.pid == child.processIdentifier && $0.parent == getpid() })
        // About 300 ms of work on this thread shows up as about that much CPU, in nanoseconds.
        let wallStart = ProcessInfo.processInfo.systemUptime
        let before = try #require(ProcInfo.cpuSample(getpid()))
        let thread = try #require(ProcInfo.threadCPU())
        var x = 0.0
        while ProcInfo.threadCPU()! - thread < 300_000_000 { x += 1 }
        let after = try #require(ProcInfo.cpuSample(getpid()))
        let wall = ProcessInfo.processInfo.systemUptime - wallStart
        let grew = Double(after.own - before.own)
        // At least this thread's 300 ms; at most every core for the whole time (other tests run alongside).
        let most = wall * 1e9 * Double(ProcessInfo.processInfo.activeProcessorCount) + 50_000_000
        #expect(grew >= 280_000_000 && grew < most, "\(grew) ns in \(wall) s, \(x)")
        #expect(after.start == before.start)
    }

    @Test func onBatteryTheRoundsReallyComeThreeTimesApart() async throws {
        @Sendable func rounds(onBattery: Bool) async throws -> Int {
            let h = try Harness(configure: { $0.onBattery = { onBattery } })
            defer { h.cleanup() }
            let first = h.host.queue.sync { h.host.tickCount }
            try await Task.sleep(nanoseconds: 1_800_000_000)
            return h.host.queue.sync { h.host.tickCount } - first
        }
        // A round every 0.2 s on the charger, every 0.6 s on battery (each may come a little late on a busy Mac).
        // Both services at once: each counts its own rounds.
        async let pluggedRounds = rounds(onBattery: false)
        async let batteryRounds = rounds(onBattery: true)
        let plugged = try await pluggedRounds, battery = try await batteryRounds
        #expect(battery >= 1 && plugged >= 2 * battery, "\(plugged) rounds on the charger, \(battery) on battery")
    }

    @Test func onBatteryTheRoundsComeThreeTimesApartUnlessTheSaverIsOff() async throws {
        let h = try Harness(configure: { $0.onBattery = { true } })
        defer { h.cleanup() }
        #expect(h.host.queue.sync { h.host.tickSpacing } == h.host.tickInterval * 3)
        try "battery-saver = false\n".write(to: h.paths.configFile, atomically: true, encoding: .utf8)
        await h.wait("back to every round") { h.host.queue.sync { h.host.tickSpacing } == h.host.tickInterval }
        try "battery-saver = true\n".write(to: h.paths.configFile, atomically: true, encoding: .utf8)
        await h.wait("three times apart again") { h.host.queue.sync { h.host.tickSpacing } == h.host.tickInterval * 3 }
        // Plugged in: every round again.
        h.host.queue.sync { h.host.onBattery = { false } }
        await h.wait("on the charger") { h.host.queue.sync { h.host.tickSpacing } == h.host.tickInterval }
    }
}
