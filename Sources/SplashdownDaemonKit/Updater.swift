import SplashdownCore
import CryptoKit
import Foundation

/// Fetches and installs the latest Splashdown. Blocks; run it off the main thread.
///
/// An installed app is replaced by the newest GitHub release. A copy running from a
/// source checkout (`dist/Splashdown.app` or `.build/…`) is rebuilt from that checkout.
public enum Updater {
    public static let repository = "splashdown-terminal/splashdown-terminal"

    /// Tools by absolute path, so a PATH entry cannot stand in for them.
    enum Tool {
        /// The GitHub CLI where Homebrew puts it; nil when it is not installed there.
        static var gh: String? {
            ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        /// From the network nothing but https, also after a redirect (a test's own feed names files).
        static let download = [curl, "-q", "-fsSL", "--proto", "=https,file", "--proto-redir", "=https"]
        /// Always given "-q" first: ~/.curlrc has no say in what is fetched and where it goes.
        static let curl = "/usr/bin/curl"
        static let hdiutil = "/usr/bin/hdiutil"
        static let ditto = "/usr/bin/ditto"
        static let codesign = "/usr/bin/codesign"
    }

    public enum Outcome: Equatable, Sendable {
        case upToDate(String)
        /// New program files are in place; the app has to start again to use them.
        case installed(String)
        case failed(String)
    }

    enum Target: Equatable {
        case app(bundle: URL)
        case checkoutApp(root: URL)
        case checkoutBinary(root: URL, configuration: String)
        case none
    }

    /// The `.app` that holds the executable, when there is one.
    public static func bundle(ofExecutable executable: URL) -> URL? {
        let macOS = executable.deletingLastPathComponent(), contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension == "app" else { return nil }
        return bundle
    }

    static func target(executable: URL) -> Target {
        let fm = FileManager.default
        func isCheckout(_ root: URL) -> Bool { fm.fileExists(atPath: root.appendingPathComponent("Package.swift").path) }
        if let bundle = bundle(ofExecutable: executable) {
            let parent = bundle.deletingLastPathComponent(), root = parent.deletingLastPathComponent()
            if parent.lastPathComponent == "dist", isCheckout(root),
               fm.fileExists(atPath: root.appendingPathComponent("scripts/build-app.sh").path) {
                return .checkoutApp(root: root)
            }
            return .app(bundle: bundle)
        }
        let parts = executable.pathComponents
        if let index = parts.lastIndex(of: ".build"), index > 0 {
            let root = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<index])))
            let configuration = executable.deletingLastPathComponent().lastPathComponent
            if isCheckout(root), ["debug", "release"].contains(configuration) { return .checkoutBinary(root: root, configuration: configuration) }
        }
        return .none
    }

    /// `SPLASHDOWN_UPDATE_FEED` in the environment names a file or address holding release JSON
    /// in GitHub's format, used instead of asking GitHub (for testing an update end to end).
    public static func run(executable: URL, currentVersion: String,
                           environment: [String: String] = ProcessInfo.processInfo.environment, variant: AppVariant = .current,
                           progress: @escaping (String) -> Void) -> Outcome {
        // No release is Splashdown Dev, and it does not know which checkout it should be built from.
        guard variant == .release else { return .failed("\(variant.name) is built from a checkout: run scripts/update-local.sh there") }
        var env = environment
        env["PATH"] = [environment["PATH"], "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"].compactMap { $0 }.joined(separator: ":")
        let feed = feedOverride(environment)
        let target = target(executable: executable)
        do {
            switch target {
            case .checkoutApp(let root) where feed == nil:
                return try rebuild(root: root, executable: executable, env: env, progress: progress) {
                    try sh(["/bin/bash", "scripts/build-app.sh", "release"], in: root, env: env)
                }
            case .checkoutBinary(let root, let configuration) where feed == nil:
                return try rebuild(root: root, executable: executable, env: env, progress: progress) {
                    for product in ["Splashdown", "splashdownctl"] {
                        try sh(["swift", "build", "-c", configuration, "--product", product], in: root, env: env)
                    }
                }
            default:
                return try installRelease(target: target, executable: executable, currentVersion: currentVersion, feed: feed, env: env, progress: progress)
            }
        } catch let failure as Failure {
            return .failed(failure.message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// `SPLASHDOWN_UPDATE_FEED`, honoured only with a Splashdown folder of its own (tests): it decides the
    /// download and its checksum alike, so for the user's own copy it would decide what gets installed.
    static func feedOverride(_ environment: [String: String]) -> String? {
        guard let feed = environment["SPLASHDOWN_UPDATE_FEED"], !feed.isEmpty, !SplashdownPaths(environment: environment).isStandardHome else { return nil }
        return feed
    }

    // MARK: From a source checkout

    static func rebuild(root: URL, executable: URL, env: [String: String], progress: (String) -> Void, build: () throws -> Void) throws -> Outcome {
        let ctl = executable.deletingLastPathComponent().appendingPathComponent("splashdownctl")
        func identity() -> [String?] { [BuildIdentity.of(path: executable.path), BuildIdentity.of(path: ctl.path)] }
        let before = identity()
        // Fetch new commits only when nothing is being edited here.
        if let status = try? sh(["git", "status", "--porcelain"], in: root, env: env), status.isEmpty {
            progress("Fetching the latest Splashdown source…")
            _ = try? sh(["git", "pull", "--ff-only"], in: root, env: env)
        }
        progress("Building the latest Splashdown…")
        try build()
        let version = ((try? sh([ctl.path, "version"], in: root, env: env)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return identity() == before ? .upToDate(version) : .installed(version)
    }

    // MARK: From a release

    static func installRelease(target: Target, executable: URL, currentVersion: String, feed: String?, env: [String: String],
                               progress: (String) -> Void) throws -> Outcome {
        progress("Checking for updates…")
        let fm = FileManager.default
        var viaGitHubCLI = false
        let json: Data
        if let feed {
            json = try fetch(feed, env: env)
        } else if let gh = Tool.gh, let answer = try? sh([gh, "api", "repos/\(repository)/releases/latest"], in: nil, env: env), !answer.isEmpty {
            // The GitHub CLI also reaches a private repository.
            json = Data(answer.utf8)
            viaGitHubCLI = true
        } else {
            guard let answer = try? fetch("https://api.github.com/repos/\(repository)/releases/latest", env: env) else {
                throw Failure("could not reach GitHub to look for a new version")
            }
            json = answer
        }
        guard let release = ReleaseInfo.parse(json) else { throw Failure("the latest release has no download") }
        guard VersionNumber.isNewer(release.version, than: currentVersion) else { return .upToDate(VersionNumber.display(currentVersion)) }
        guard case .app(let bundle) = target else {
            throw Failure("Splashdown \(release.version) is available, but this copy is not an installed app and cannot replace itself")
        }
        let folder = bundle.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path) else { throw Failure("no permission to replace the app in \(folder.path)") }
        // Nothing is installed that cannot be checked against the checksum published with it.
        guard let checksumAddress = release.checksumURL else {
            throw Failure("Splashdown \(release.version) has no published checksum, so its download cannot be verified")
        }

        progress("Downloading Splashdown \(release.version)…")
        let work = fm.temporaryDirectory.appendingPathComponent("splashdown-update-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let image = work.appendingPathComponent("Splashdown.dmg")
        if viaGitHubCLI {
            try sh([Tool.gh ?? "/opt/homebrew/bin/gh", "release", "download", release.tag, "-R", repository, "-p", release.diskImageName, "-O", image.path], in: nil, env: env)
        } else {
            try sh(Tool.download + ["-o", image.path, release.diskImageURL], in: nil, env: env)
        }
        let published: String?
        if viaGitHubCLI {
            let file = work.appendingPathComponent("sha256")
            _ = try? sh([Tool.gh ?? "/opt/homebrew/bin/gh", "release", "download", release.tag, "-R", repository, "-p", release.diskImageName + ".sha256", "-O", file.path], in: nil, env: env)
            published = try? String(contentsOf: file, encoding: .utf8)
        } else {
            published = (try? fetch(checksumAddress, env: env)).map { String(decoding: $0, as: UTF8.self) }
        }
        let expected = published?.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init)?.lowercased()
        let actual = SHA256.hash(data: try Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
        guard let expected, expected.count == 64, expected == actual else {
            throw Failure("the download does not match its published checksum")
        }

        progress("Installing Splashdown \(release.version)…")
        let mount = work.appendingPathComponent("mount")
        try sh([Tool.hdiutil, "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path], in: nil, env: env)
        let staged = folder.appendingPathComponent(".\(bundle.deletingPathExtension().lastPathComponent)-update-\(UUID().uuidString.prefix(8)).app")
        defer { try? fm.removeItem(at: staged) }
        do {
            defer { _ = try? sh([Tool.hdiutil, "detach", mount.path, "-force"], in: nil, env: env) }
            guard let name = try fm.contentsOfDirectory(atPath: mount.path).first(where: { $0.hasSuffix(".app") }) else {
                throw Failure("the download holds no app")
            }
            // A link would be checked where it points and installed as a link.
            guard isFolder(mount.appendingPathComponent(name)) else {
                throw Failure("the download holds no app")
            }
            try sh([Tool.ditto, mount.appendingPathComponent(name).path, staged.path], in: nil, env: env)
        }
        // The new copy must be whole, be what the release says it is, and come from the same signer.
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        guard let found = info?["CFBundleShortVersionString"] as? String, VersionNumber.parts(found) == VersionNumber.parts(release.version),
              info?["CFBundleIdentifier"] as? String == (Bundle(url: bundle)?.bundleIdentifier ?? "io.github.splashdown-terminal.splashdown") else {
            throw Failure("the download is not Splashdown \(release.version)")
        }
        for program in ["Splashdown", "splashdownctl"] {
            guard fm.isExecutableFile(atPath: staged.appendingPathComponent("Contents/MacOS/\(program)").path) else {
                throw Failure("the download is incomplete")
            }
        }
        // Signed by us with a Developer ID, whatever signed the copy it replaces. The published checksum
        // comes from the same place as the download and says nothing about who made it. This is the very
        // copy that is put in place, and a check that cannot be made counts as a no.
        let wanted = requirementOverride(environment: env, replacing: bundle) ?? releaseRequirement
        guard isSigned(staged, as: "identifier \"io.github.splashdown-terminal.splashdown\" and \(wanted)", env: env) else {
            throw Failure("the download is not signed by Splashdown's developer, so it was not installed")
        }

        // Swap: the two change places in one step where the disk can do that, so there is an app at every moment.
        // What is then in the staged place is the old copy, removed on the way out.
        if renamex_np(staged.path, bundle.path, UInt32(RENAME_SWAP)) == 0 { return .installed(release.version) }
        // Otherwise the running copy moves aside and the new one takes its place.
        let aside = folder.appendingPathComponent(".\(bundle.deletingPathExtension().lastPathComponent)-old-\(UUID().uuidString.prefix(8)).app")
        try fm.moveItem(at: bundle, to: aside)
        do {
            try fm.moveItem(at: staged, to: bundle)
        } catch {
            try? fm.moveItem(at: aside, to: bundle)
            throw Failure("the new version could not be put in place")
        }
        try? fm.removeItem(at: aside)
        return .installed(release.version)
    }

    /// What a released copy's signature has to meet: a Developer ID certificate issued by Apple to
    /// Splashdown's team. install.sh asks the same.
    static let releaseRequirement = """
    anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
    certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "27S8VA45ZG"
    """

    /// A folder itself, not a link to one.
    static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// Whether the whole app is validly signed and its signature meets the requirement.
    static func isSigned(_ app: URL, as requirement: String, env: [String: String]) -> Bool {
        (try? sh([Tool.codesign, "--verify", "--deep", "--strict", "-R=\(requirement)", app.path], in: nil, env: env)) != nil
    }

    /// `SPLASHDOWN_UPDATE_REQUIREMENT` stands in for the release requirement, so a test can install a build
    /// of its own. Like the feed only with a Splashdown folder of its own, and never to replace a released copy.
    static func requirementOverride(environment: [String: String], replacing bundle: URL) -> String? {
        guard feedOverride(environment) != nil, let requirement = environment["SPLASHDOWN_UPDATE_REQUIREMENT"], !requirement.isEmpty,
              !isSigned(bundle, as: releaseRequirement, env: environment) else { return nil }
        return requirement
    }

    // MARK: Plumbing

    struct Failure: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    /// Contents of a local file or a web address.
    static func fetch(_ address: String, env: [String: String]) throws -> Data {
        if address.hasPrefix("/") { return try Data(contentsOf: URL(fileURLWithPath: address)) }
        return Data(try sh(Tool.download + ["-H", "Accept: application/vnd.github+json", address], in: nil, env: env).utf8)
    }

    /// Runs a program (an absolute path, or a name found on PATH) and returns what it printed
    /// (both streams). Throws when it fails.
    @discardableResult
    static func sh(_ command: [String], in directory: URL?, env: [String: String]) throws -> String {
        let process = Process()
        if command[0].hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = command
        }
        process.environment = env
        if let directory { process.currentDirectoryURL = directory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure("could not run \(command[0])") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitForExit()
        guard process.terminationStatus == 0 else {
            let tail = output.split(separator: "\n").suffix(3).joined(separator: " ")
            throw Failure("\((command[0] as NSString).lastPathComponent) failed" + (tail.isEmpty ? "" : ": \(TextUtil.oneLine(tail, limit: 220))"))
        }
        return output
    }
}
