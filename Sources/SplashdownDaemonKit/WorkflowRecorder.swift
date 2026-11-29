import SplashdownCore
import Foundation

/// Counts how each session is used and keeps the counts sealed on disk, for "Improve my workflow".
///
/// Holds no prompt text and no key that opens what it wrote: the private key is put in the Keychain
/// once, when the store is made, and only read again when the counts are to be shown.
final class WorkflowRecorder {
    /// Who a session is, looked up when its counts are saved.
    struct Identity {
        var contextID: ID?
        var contextName: String?
        var kind: String?
        var agent: String?
        var conversation: String?
        var folder: String?
        var workFolder: String?
    }

    /// The id the private key is stored under in its `SecretStore`.
    static let keyID: ID = "private-key"
    /// Months of counts kept.
    static let monthsKept = 13

    let directory: URL
    let publicKeyFile: URL
    let progressFile: URL
    let keys: SecretStore
    let note: (String) -> Void
    private(set) var enabled = false
    private var tallies: [ID: WorkflowTally] = [:]
    private var writer: WorkflowLog.Writer?
    /// How far the counting has come per context, for the panel (see `WorkflowProgress`).
    private(set) var progress = WorkflowProgress()
    private var progressDirty = false
    /// The store could not be made; said once, tried again when switched on anew.
    private var failed = false

    init(paths: SplashdownPaths, keys: SecretStore, note: @escaping (String) -> Void = { _ in }) {
        directory = paths.workflowDir
        publicKeyFile = paths.workflowPublicKeyFile
        progressFile = paths.workflowProgressFile
        self.keys = keys
        self.note = note
    }

    /// Where the key that opens the counts is kept: its own Keychain item. A Splashdown folder that is
    /// not the user's own (tests, development, demos) holds nothing worth sealing and must leave no
    /// items behind in the Keychain, so its key is a file: beside `SPLASHDOWN_SECRETS_FILE` when that
    /// is set, else in the folder itself.
    static func keyStore(paths: SplashdownPaths, environment: [String: String]) -> SecretStore {
        guard !paths.isStandardHome else { return KeychainSecretStore.workflowKey(forHome: paths) }
        if let file = environment["SPLASHDOWN_SECRETS_FILE"], !file.isEmpty {
            return FileSecretStore(url: URL(fileURLWithPath: file + ".workflow-key"))
        }
        return FileSecretStore(url: paths.home.appendingPathComponent("workflow-key.json"))
    }

    /// Switching off deletes what was counted, and the key with it.
    func setEnabled(_ on: Bool) {
        if on {
            guard !enabled else { return }
            enabled = true
            failed = false
            // A service that takes over carries on from what the one before it had counted.
            progress = WorkflowProgress.load(progressFile) ?? WorkflowProgress()
            progressDirty = false
            WorkflowLog.prune(directory, keepingMonths: WorkflowRecorder.monthsKept)
        } else {
            enabled = false
            erase()
        }
    }

    func erase() {
        tallies = [:]
        writer = nil
        progress = WorkflowProgress()
        progressDirty = false
        try? FileManager.default.removeItem(at: directory)
        // Only an item that is there is touched: a Mac that never measured has none to ask about.
        if let stored = try? keys.load(), !stored.isEmpty { try? keys.save([:]) }
    }

    /// `context` is the context the session is in, for the progress shown in the panel.
    func hook(_ id: ID, context: ID? = nil, _ event: HookEvent, now: Date = Date()) {
        guard enabled else { return }
        tally(id, now: now) { $0.hook(event, now: now) }
        if let context, event.name == "UserPromptSubmit" || event.name == "BeforeAgent", WorkflowTally.isTyped(event.prompt ?? "") {
            progress.prompt(context: context, session: id, day: WorkflowTally.day(now))
            progressDirty = true
        }
    }

    /// Splashdown is about to type `prompt` into the session itself.
    func expect(_ id: ID, _ prompt: String, now: Date = Date()) {
        guard enabled else { return }
        tally(id, now: now) { $0.expect(prompt) }
    }

    /// What has been counted, opened with the key from the Keychain. Call `flush` first.
    func days() throws -> [WorkflowSessionDay] {
        guard enabled, FileManager.default.fileExists(atPath: publicKeyFile.path) else { return [] }
        guard let key = try keys.load()[WorkflowRecorder.keyID] else {
            throw SecretStoreError("The key that opens the counts is not in the Keychain; switching measuring off and on again starts anew")
        }
        return WorkflowLog.days(in: directory, privateKey: key)
    }

    /// Writes the progress when it has moved. `contexts` are the ones that exist; the others are dropped.
    func saveProgress(contexts: Set<ID>? = nil) {
        guard enabled, progressDirty, !failed else { return }
        if let contexts { progress.keep(only: contexts) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONStore.save(progress, to: progressFile)
            progressDirty = false
        } catch {
            fail("could not write to \(directory.path)")
        }
    }

    func observe(_ id: ID, state: AgentState, contextPercent: Double?, now: Date = Date()) {
        guard enabled else { return }
        // A session no agent has been seen in is not followed until one is.
        if tallies[id] == nil, state == .none { return }
        tally(id, now: now) {
            $0.observe(state, now: now)
            $0.context(percent: contextPercent)
        }
    }

    func together(_ id: ID, inContext: Int, inFolder: Int) {
        guard enabled, tallies[id] != nil else { return }
        tallies[id]?.together(inContext: inContext, inFolder: inFolder)
    }

    private func tally(_ id: ID, now: Date, _ change: (inout WorkflowTally) -> Void) {
        let day = WorkflowTally.day(now)
        var tally = tallies[id] ?? WorkflowTally(sessionID: id, day: day, now: now)
        if tally.record.day != day {
            // The day that ended is saved as it stands before the counts start over.
            save([id: tally], now: now)
            tally.roll(to: day, now: now)
        }
        change(&tally)
        tallies[id] = tally
    }

    /// Saves the sessions whose counts changed. `identity` says who each is now.
    func flush(identity: (ID) -> Identity?, now: Date = Date()) {
        guard enabled else { return }
        var changed: [ID: WorkflowTally] = [:]
        for (id, var tally) in tallies where tally.dirty {
            if let who = identity(id) {
                tally.identify(contextID: who.contextID, contextName: who.contextName, kind: who.kind, agent: who.agent,
                               conversation: who.conversation, folder: who.folder, workFolder: who.workFolder)
            }
            tallies[id] = tally
            changed[id] = tally
        }
        save(changed, now: now)
    }

    /// The session ended or was removed: its counts are saved and it is no longer followed.
    func end(_ id: ID, identity: (ID) -> Identity?, now: Date = Date()) {
        guard enabled, tallies[id] != nil else { return }
        tallies[id]?.observe(.none, now: now)
        flush(identity: identity, now: now)
        tallies[id] = nil
    }

    private func save(_ changed: [ID: WorkflowTally], now: Date) {
        let encoder = JSONStore.encoder()
        var byFile: [URL: [Data]] = [:]
        var saved: [ID] = []
        for (id, tally) in changed where !tally.record.isEmpty {
            guard let data = try? encoder.encode(tally.record) else { continue }
            // A record goes in the file of its own day's month.
            let file = directory.appendingPathComponent(String(tally.record.day.prefix(7)) + ".log")
            byFile[file, default: []].append(data)
            saved.append(id)
        }
        guard !byFile.isEmpty, prepare() else { return }
        do {
            for (file, records) in byFile { try writer?.append(records, to: file) }
            for id in saved where tallies[id]?.record.day == changed[id]?.record.day { tallies[id]?.saved() }
        } catch {
            fail("could not write to \(directory.path)")
        }
    }

    /// Makes the folder, the key pair and the writer when they are not there yet.
    private func prepare() -> Bool {
        if failed { return false }
        let fm = FileManager.default
        if writer != nil, fm.fileExists(atPath: publicKeyFile.path) { return true }
        writer = nil
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var publicKey = (try? String(contentsOf: publicKeyFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if publicKey.isEmpty {
                // A new store: nothing written before can be opened with the new key, so nothing is kept.
                for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".log") {
                    try? fm.removeItem(at: directory.appendingPathComponent(name))
                }
                let pair = WorkflowLog.newKeyPair()
                // A key left from a store that is gone opens nothing any more.
                try? keys.save([:])
                try keys.save([WorkflowRecorder.keyID: pair.privateKey])
                try AtomicFile.write(Data((pair.publicKey + "\n").utf8), to: publicKeyFile)
                chmod(publicKeyFile.path, 0o600)
                publicKey = pair.publicKey
            }
            writer = try WorkflowLog.Writer(publicKey: publicKey)
            return true
        } catch {
            fail("could not set up its store: \(error)")
            return false
        }
    }

    private func fail(_ what: String) {
        guard !failed else { return }
        failed = true
        writer = nil
        note("Improve my workflow \(what); nothing is counted until it is switched on again")
    }
}
