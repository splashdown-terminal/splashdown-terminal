import SplashdownCore
import Foundation

/// Splashdown as an editor for `~/.zshrc`: the aliases and variables for "All terminals" are the lines
/// of a marked block there, and nowhere else. The service reads the block whenever the file changes
/// (`readZshrc`) and shows it in the snapshot; Settings' changes are written straight into it
/// (`putZshrc`). The rest of the file is never touched.
///
/// There is nothing to merge: the file is the only copy. A list from Settings made before the file
/// was changed by hand carries an older generation and is not written; Settings then shows the file.
extension SessionHost {
    /// The file edited: `$ZDOTDIR/.zshrc` or `~/.zshrc`, only for the released app's own folder. Tests and `scripts/bf`
    /// name a file of their own with `SPLASHDOWN_ZSHRC`, or get none. nil also while zsh is still being asked where
    /// it reads it from, and in Splashdown Dev.
    var zshrcLink: URL? {
        if !paths.isStandardHome { return Self.standInZshrc(paths: paths, environment: baseEnvironment) }
        guard Self.zshrcRefusal(paths: paths) == nil else { return nil }
        // A change to ~/.zshenv (where ZDOTDIR is set) is asked about again.
        let zshenv = zshrcStampNow(URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".zshenv"))
        // Asked (again, a minute after an ask that failed) until zsh has answered for .zshenv as it
        // is; the folder known so far holds meanwhile.
        if zshrcDirectory == nil || zshenv != zshrcDirectorySource { askZshForDirectory(for: zshenv) }
        guard let dir = zshrcDirectory else { return nil }
        return URL(fileURLWithPath: dir).appendingPathComponent(".zshrc")
    }

    /// `SPLASHDOWN_ZSHRC`, honoured only with a Splashdown folder of its own, like the other stand-ins.
    static func standInZshrc(paths: SplashdownPaths, environment: [String: String]) -> URL? {
        guard !paths.isStandardHome, let file = environment["SPLASHDOWN_ZSHRC"], !file.isEmpty else { return nil }
        return URL(fileURLWithPath: file)
    }

    /// Why this folder's app does not edit the user's file, shown in Settings. A build being tried out
    /// must not write in a file every terminal reads.
    static func zshrcRefusal(paths: SplashdownPaths) -> String? {
        paths.isStandardHome(of: .dev) ? "Splashdown Dev leaves it alone. Change it in Splashdown." : nil
    }

    /// Asks the user's zsh, off the service's queue, for `ZDOTDIR` as it ends up after `.zshenv`
    /// (where people set it). A failed ask is tried again a minute later; nothing is guessed.
    func askZshForDirectory(for zshenv: [AnyHashable]?) {
        if let asked = zshrcDirectoryAsked, Date().timeIntervalSince(asked) < 60 { return }
        zshrcDirectoryAsked = Date()
        let environment = baseEnvironment, ownDir = paths.integrationDir.standardizedFileURL.path
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let answer = Self.zshDirectory(environment: environment, ignoring: ownDir)
            self?.queue.async {
                guard let self, let answer else { return }
                self.zshrcDirectory = answer
                self.zshrcDirectorySource = zshenv
                self.zshrcDirectoryAsked = nil
                self.readZshrc()
            }
        }
    }

    /// nil when zsh could not say in time.
    static func zshDirectory(environment: [String: String], ignoring ownDir: String) -> String? {
        let home = NSHomeDirectory()
        // Started from inside a Splashdown shell, ZDOTDIR may be Splashdown's own; the user's is kept beside it.
        let isOurs = { (dir: String) -> Bool in
            let path = URL(fileURLWithPath: dir).standardizedFileURL.path
            return path == ownDir || path.hasPrefix(ownDir + "/")
        }
        if let user = environment["SPLASHDOWN_USER_ZDOTDIR"], !user.isEmpty, !isOurs(user) { return user }
        if let set = environment["ZDOTDIR"], !set.isEmpty, !isOurs(set) { return set }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // After a marker: .zshenv may print things of its own first.
        let marker = "__SPLASHDOWN_ZDOTDIR__"
        process.arguments = ["-c", "printf '\\n%s%s' \(marker) \"${ZDOTDIR:-$HOME}\""]
        process.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "USER": NSUserName()]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // Read as it comes (a .zshenv that prints a lot would otherwise fill the pipe and never end),
        // and stop at zsh's exit, not at the pipe's end, which a background child of .zshenv may hold.
        let lock = NSLock()
        nonisolated(unsafe) var data = Data()
        let reader = out.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.withLock { data.append(chunk) }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else {
            reader.readabilityHandler = nil
            return nil
        }
        let timedOut = exited.wait(timeout: .now() + 10) == .timedOut
        if timedOut { process.terminate() }
        // What zsh printed last may still be on its way to the handler.
        let markerData = Data(marker.utf8)
        for _ in 0..<40 where !timedOut {
            if lock.withLock({ data.range(of: markerData) != nil }) { usleep(20_000); break }
            usleep(25_000)
        }
        reader.readabilityHandler = nil
        try? reader.close()
        if timedOut { return nil }
        let output = String(decoding: lock.withLock { data }, as: UTF8.self)
        guard let range = output.range(of: marker, options: .backwards) else { return nil }
        let text = String(output[range.upperBound...])
        guard text.hasPrefix("/"), !isOurs(text) else { return home }
        return text
    }

    /// A file that is a link (dotfiles kept in a repository) is edited where it points.
    var zshrcURL: URL? { zshrcLink?.resolvingSymlinksInPath() }

    func zshrcStampNow(_ url: URL) -> [AnyHashable]? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return [attributes[.modificationDate] as? Date ?? Date.distantPast, attributes[.size] as? Int ?? -1,
                attributes[.systemFileNumber] as? Int ?? -1]
    }

    /// On each tick, and when the file to edit becomes known: reads the block if the file changed.
    /// A change is read once the file has stayed the same for a moment, so an editor that saves by
    /// emptying the file and writing it again is not read halfway.
    func readZshrc() {
        guard let url = zshrcURL else {
            let refusal = Self.zshrcRefusal(paths: paths)
            if zshrc.path != nil || zshrc.problem != refusal { showZshrc(ZshrcState(generation: zshrc.generation + 1, problem: refusal)) }
            return
        }
        let stamp = zshrcStampNow(url)
        let known = zshrc.path == url.path
        guard !known || stamp != zshrcStamp else { return }
        if known {
            guard let pending = zshrcPendingStamp, pending.stamp == stamp else {
                zshrcPendingStamp = (stamp, Date())
                return
            }
            guard Date().timeIntervalSince(pending.seen) >= min(0.5, tickInterval * 0.9) else { return }
        }
        zshrcPendingStamp = nil
        zshrcStamp = stamp
        var text = ""
        if stamp != nil {
            guard let read = try? String(contentsOf: url, encoding: .utf8) else {
                showZshrc(ZshrcState(path: url.path, generation: zshrc.generation + 1,
                                     problem: "\(url.path) is not UTF-8 text, so Splashdown leaves it alone."))
                return
            }
            text = read
        }
        let block = ZshrcBlock.body(in: text) ?? ""
        // Splashdown's own write, or a change elsewhere in the file: nothing new for Settings.
        guard !known || block != zshrcBlockText || zshrc.problem != nil else { return }
        let parsed = ZshrcBlock.parse(block)
        zshrcLayout = parsed.layout
        zshrcBlockText = block
        // Rows keep their identity (and a variable whether it is shown hidden) by name.
        let aliasesBefore = Dictionary(zshrc.aliases.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let envBefore = Dictionary(zshrc.env.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let aliases = parsed.aliases.map { entry in
            var entry = entry
            if let before = aliasesBefore[entry.name] { entry.id = before.id }
            return entry
        }
        let env = parsed.env.map { entry in
            var entry = entry
            if let before = envBefore[entry.name] {
                entry.id = before.id
                entry.secret = before.secret
            }
            return entry
        }
        showZshrc(ZshrcState(path: url.path, aliases: aliases, env: env, generation: zshrc.generation + 1))
    }

    func showZshrc(_ state: ZshrcState) {
        if state.path == nil {
            zshrcLayout = []
            zshrcBlockText = nil
            zshrcStamp = nil
        }
        zshrc = state
        writeVarsFiles()
        nudgeShells()
        changed()
    }

    /// Writes Settings' aliases or variables for "All terminals" into the block, if they were made
    /// from the file as it is (`generation`). Otherwise the file wins and Settings shows it again.
    /// Returns whether they are written. If not, Settings shows the file again (it was changed, or
    /// cannot be written now).
    @discardableResult
    func putZshrc(aliases: [AliasEntry]? = nil, env: [EnvEntry]? = nil, generation: Int) -> Bool {
        // Made from an older file: that window is about to show the file as it is.
        guard generation == zshrc.generation else { return false }
        guard zshrc.problem == nil, let url = zshrcURL, url.path == zshrc.path else {
            refuseZshrc()
            return false
        }
        if zshrcStampNow(url) != zshrcStamp {
            // Changed since read: fine if only outside the block; otherwise that edit wins.
            let stamp = zshrcStampNow(url)
            let current = stamp == nil ? "" : (try? String(contentsOf: url, encoding: .utf8)).map { ZshrcBlock.body(in: $0) ?? "" }
            guard let current, current == zshrcBlockText else {
                refuseZshrc()
                return false
            }
            zshrcStamp = stamp
            zshrcPendingStamp = nil
        }
        var next = zshrc
        if let aliases {
            next.aliases = aliases.map { entry in
                var entry = entry
                entry.enabled = true
                return entry
            }
        }
        if let env {
            next.env = env.map { entry in
                var entry = entry
                entry.enabled = true
                return entry
            }
        }
        guard next != zshrc else { return true }
        var text = ""
        if zshrcStamp != nil {
            guard let read = try? String(contentsOf: url, encoding: .utf8) else {
                refuseZshrc()
                return false
            }
            text = read
        }
        let hidden = ZshrcBlock.writableEnv(next.env).contains(where: \.secret)
        let block = ZshrcBlock.body(aliases: next.aliases, env: next.env, layout: zshrcLayout)
        var written = text
        if let patched = ZshrcBlock.applying(body: block, to: text) {
            guard Self.writeZshrcFile(patched, to: url, holdsSecrets: hidden) else {
                notify(nil, title: "~/.zshrc could not be written", body: "\(url.path): the change was not saved.")
                refuseZshrc()
                return false
            }
            written = patched
        } else if hidden, let mode = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int, mode & 0o077 != 0 {
            // A value just hidden, with no line changed: the file is still made readable only by its owner.
            _ = chmod(url.path, mode_t(mode & 0o700))
        }
        zshrcLayout = ZshrcBlock.parse(block).layout
        zshrcBlockText = ZshrcBlock.body(in: written) ?? ""
        // Saved by someone else meanwhile: read on the next tick, like any change.
        zshrcStamp = (try? String(contentsOf: url, encoding: .utf8)) == written ? zshrcStampNow(url) : nil
        zshrc = next
        writeVarsFiles()
        nudgeShells()
        changed()
        return true
    }

    /// A write that did not happen: Settings shows the file as it is, which is read again.
    func refuseZshrc() {
        zshrcStamp = nil
        zshrcPendingStamp = nil
        var state = zshrc
        state.generation += 1
        showZshrc(state)
    }

    /// Writes the user's file. With a variable hidden as a secret in it, it is made readable by the owner only; otherwise
    /// it keeps its mode. A file with more than one hard link is written in place, so the others
    /// (a dotfiles folder) see the change too.
    static func writeZshrcFile(_ text: String, to url: URL, holdsSecrets: Bool) -> Bool {
        let fm = FileManager.default
        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let mode = (attributes?[.posixPermissions] as? Int) ?? 0o644
        let wantedMode = holdsSecrets ? (mode & 0o700) : mode
        if let links = attributes?[.referenceCount] as? Int, links > 1 {
            guard let handle = FileHandle(forWritingAtPath: url.path) else { return false }
            defer { try? handle.close() }
            // Tightened before anything secret is in it.
            guard fchmod(handle.fileDescriptor, mode_t(wantedMode)) == 0 else { return false }
            // In place (the other links must see it), so a failed write puts the old text back.
            let original = try? Data(contentsOf: url)
            guard (try? handle.truncate(atOffset: 0)) != nil, (try? handle.write(contentsOf: Data(text.utf8))) != nil else {
                if let original {
                    _ = try? handle.truncate(atOffset: 0)
                    _ = try? handle.write(contentsOf: original)
                }
                return false
            }
        } else {
            guard (try? AtomicFile.write(text, to: url)) != nil else { return false }
        }
        return chmod(url.path, mode_t(wantedMode)) == 0
    }
}
