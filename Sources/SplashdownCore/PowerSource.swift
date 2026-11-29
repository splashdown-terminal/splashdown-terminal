import Foundation
import IOKit.ps
import notify

/// Where the Mac takes its power from now.
public enum PowerSource {
    /// True while the Mac runs on its battery. `SPLASHDOWN_ON_BATTERY=1` or `0` decides instead (tests).
    public static func onBattery() -> Bool {
        if let forced { return forced == "1" }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    private static let forced = ProcessInfo.processInfo.environment["SPLASHDOWN_ON_BATTERY"]

    /// Answers `onBattery()` from what it read last, and reads again only after the system has said
    /// that the power source changed: cheap enough to ask every second.
    public final class Watch: @unchecked Sendable {
        private var token: Int32 = NOTIFY_TOKEN_INVALID
        private var known: Bool?

        public init() {
            if notify_register_check(kIOPSNotifyPowerSource, &token) != UInt32(NOTIFY_STATUS_OK) { token = NOTIFY_TOKEN_INVALID }
        }

        deinit { if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) } }

        public func onBattery() -> Bool {
            var changed: Int32 = 1
            if token != NOTIFY_TOKEN_INVALID { notify_check(token, &changed) }
            if let known, changed == 0 { return known }
            let now = PowerSource.onBattery()
            known = now
            return now
        }
    }

    /// Calls `change` on the main queue with `onBattery()` whenever the Mac switches between battery
    /// and power adapter. Keep the returned token; dropping it stops the calls.
    @MainActor public static func observe(_ change: @escaping @MainActor (Bool) -> Void) -> AnyObject? {
        let box = Observer()
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &box.token, .main) { _ in
            MainActor.assumeIsolated { change(PowerSource.onBattery()) }
        }
        return status == UInt32(NOTIFY_STATUS_OK) ? box : nil
    }

    final class Observer {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        deinit { if token != NOTIFY_TOKEN_INVALID { notify_cancel(token) } }
    }
}
