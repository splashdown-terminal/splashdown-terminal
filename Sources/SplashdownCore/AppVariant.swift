import Foundation

/// Which of the two apps this program belongs to. A build of a checkout made with `scripts/update-local.sh`
/// is an app of its own, "Splashdown Dev", that runs beside the released one: its own Dock icon, folder,
/// service, Keychain items and macOS permissions.
///
/// Decided when the program is compiled (`SPLASHDOWN_DEV`, set by `scripts/build-app.sh … dev`) and not looked up
/// while it runs: no variable, link or edited Info.plist can make one app take itself for the other.
public enum AppVariant: String, CaseIterable, Sendable {
    case release, dev

    #if SPLASHDOWN_DEV
    public static let current = AppVariant.dev
    #else
    public static let current = AppVariant.release
    #endif

    /// The app's name, and the name of its folder in Application Support.
    public var name: String { self == .dev ? "Splashdown Dev" : "Splashdown" }

    /// What the app is signed as. The service of one app never takes the other for its own (`CodeIdentity`).
    public var appIdentifier: String { "io.github.splashdown-terminal.splashdown" + (self == .dev ? ".dev" : "") }

    /// What `splashdownctl` is signed as. Different too, because the Keychain lets a program read an item by
    /// this name and its signer: Dev's service must not get at the released app's secrets unasked.
    public var ctlIdentifier: String { self == .dev ? "splashdownctl.dev" : "splashdownctl" }
}
