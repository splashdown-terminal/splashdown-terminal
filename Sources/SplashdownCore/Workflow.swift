import CryptoKit
import Foundation

/// What was counted for one session on one day. The raw material for "Improve my workflow":
/// numbers only, never the text of a prompt or an answer.
///
/// A later record with the same day, session and run replaces an earlier one. A session counted in
/// several runs (the service was replaced, the session restarted) has one record per run; `days(in:)`
/// adds them up.
public struct WorkflowSessionDay: Codable, Equatable, Sendable {
    public var version = 1
    /// Names one stretch of counting, so its records replace each other and not another stretch's.
    public var run: String = ""
    /// The local calendar day, as `2026-11-29`.
    public var day: String
    public var sessionID: ID
    public var contextID: ID?
    public var contextName: String?
    public var kind: String?
    public var agent: String?
    /// The agent's own id for the conversation, which is how its transcript is found.
    public var conversation: String?
    public var folder: String?
    /// The folder the agent works in when that is not the session's own (a worktree, another repository).
    public var workFolder: String?

    public var prompts = 0
    public var promptCharacters = 0
    /// Prompts shorter than `WorkflowTally.shortPrompt` characters.
    public var shortPrompts = 0
    /// Fingerprints of the short prompts typed, with how often: enough to see that the same thing is
    /// typed again and again, without keeping what it was.
    public var promptPrints: [String: Int] = [:]
    /// The fingerprint of the first prompt the session ever got, when that was today.
    public var firstPromptPrint: String?
    /// Permission mode at each prompt.
    public var modes: [String: Int] = [:]

    public var toolCalls = 0
    public var tools: [String: Int] = [:]
    public var permissionsAsked = 0
    public var permissionsDenied = 0
    /// What permission was asked for, with how often: the tool, and for a shell command its first
    /// words (`Bash(git status)`), which is what an allow rule is written from.
    public var asked: [String: Int] = [:]
    /// Prompts Splashdown typed itself (a context's start prompt); counted in `prompts`, without a fingerprint.
    public var typedBySplashdown = 0
    public var questions = 0
    /// How the agent's conversations began: startup, resume, clear, compact.
    public var starts: [String: Int] = [:]
    /// Times the conversation ran out of room and was summarised.
    public var compactions = 0
    public var turns = 0
    public var failures = 0

    /// Seconds spent in each agent state (working, waiting, done, idle).
    public var seconds: [String: Double] = [:]
    /// Times the agent stopped to wait for the user, and the longest of those waits.
    public var waits = 0
    public var longestWait: Double = 0
    /// The longest the agent worked without a prompt being typed, and the most summaries in such a stretch.
    public var longestUnattended: Double = 0
    public var mostCompactionsUnattended = 0
    /// The most agents seen working at the same moment in this session's context, and in its folder.
    public var peakWorkingInContext = 0
    public var peakWorkingInFolder = 0
    /// How full the model's context window got, 0 to 100.
    public var peakContextPercent: Double?
    public var updatedAt: Date

    public init(day: String, sessionID: ID, run: String = "", updatedAt: Date = Date()) {
        self.day = day
        self.sessionID = sessionID
        self.run = run
        self.updatedAt = updatedAt
    }

    /// Adds what another run counted for the same session and day: counts add up, peaks keep the
    /// higher, and who the session is comes from the later record.
    public mutating func add(_ other: WorkflowSessionDay) {
        let later = other.updatedAt >= updatedAt
        if later {
            contextID = other.contextID ?? contextID
            contextName = other.contextName ?? contextName
            kind = other.kind ?? kind
            agent = other.agent ?? agent
            conversation = other.conversation ?? conversation
            folder = other.folder ?? folder
            workFolder = other.workFolder
            updatedAt = other.updatedAt
        }
        // The session's first prompt is the one from the earlier run.
        if firstPromptPrint == nil || (!later && other.firstPromptPrint != nil) { firstPromptPrint = other.firstPromptPrint ?? firstPromptPrint }
        prompts += other.prompts
        promptCharacters += other.promptCharacters
        shortPrompts += other.shortPrompts
        promptPrints.merge(other.promptPrints, uniquingKeysWith: +)
        modes.merge(other.modes, uniquingKeysWith: +)
        toolCalls += other.toolCalls
        tools.merge(other.tools, uniquingKeysWith: +)
        permissionsAsked += other.permissionsAsked
        asked.merge(other.asked, uniquingKeysWith: +)
        typedBySplashdown += other.typedBySplashdown
        permissionsDenied += other.permissionsDenied
        questions += other.questions
        starts.merge(other.starts, uniquingKeysWith: +)
        compactions += other.compactions
        turns += other.turns
        failures += other.failures
        seconds.merge(other.seconds, uniquingKeysWith: +)
        waits += other.waits
        longestWait = max(longestWait, other.longestWait)
        longestUnattended = max(longestUnattended, other.longestUnattended)
        mostCompactionsUnattended = max(mostCompactionsUnattended, other.mostCompactionsUnattended)
        peakWorkingInContext = max(peakWorkingInContext, other.peakWorkingInContext)
        peakWorkingInFolder = max(peakWorkingInFolder, other.peakWorkingInFolder)
        if let theirs = other.peakContextPercent { peakContextPercent = max(peakContextPercent ?? 0, theirs) }
    }

    /// True when nothing worth keeping happened.
    public var isEmpty: Bool {
        prompts == 0 && toolCalls == 0 && turns == 0 && permissionsAsked == 0 && questions == 0 && starts.isEmpty
            && (seconds["working"] ?? 0) == 0 && (seconds["waiting"] ?? 0) == 0
    }
}

extension WorkflowSessionDay {
    // Read by newer and older versions than the one that wrote it: every count has a default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        sessionID = try c.decode(ID.self, forKey: .sessionID)
        updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date(timeIntervalSince1970: 0)
        func text(_ key: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil }
        func int(_ key: CodingKeys) -> Int { ((try? c.decodeIfPresent(Int.self, forKey: key)) ?? nil) ?? 0 }
        func number(_ key: CodingKeys) -> Double { ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil) ?? 0 }
        func counts(_ key: CodingKeys) -> [String: Int] { ((try? c.decodeIfPresent([String: Int].self, forKey: key)) ?? nil) ?? [:] }
        version = max(1, int(.version))
        run = text(.run) ?? ""
        contextID = text(.contextID)
        contextName = text(.contextName)
        kind = text(.kind)
        agent = text(.agent)
        conversation = text(.conversation)
        folder = text(.folder)
        workFolder = text(.workFolder)
        prompts = int(.prompts)
        promptCharacters = int(.promptCharacters)
        shortPrompts = int(.shortPrompts)
        promptPrints = counts(.promptPrints)
        firstPromptPrint = text(.firstPromptPrint)
        modes = counts(.modes)
        toolCalls = int(.toolCalls)
        tools = counts(.tools)
        permissionsAsked = int(.permissionsAsked)
        permissionsDenied = int(.permissionsDenied)
        asked = counts(.asked)
        typedBySplashdown = int(.typedBySplashdown)
        questions = int(.questions)
        starts = counts(.starts)
        compactions = int(.compactions)
        turns = int(.turns)
        failures = int(.failures)
        seconds = ((try? c.decodeIfPresent([String: Double].self, forKey: .seconds)) ?? nil) ?? [:]
        waits = int(.waits)
        longestWait = number(.longestWait)
        longestUnattended = number(.longestUnattended)
        mostCompactionsUnattended = int(.mostCompactionsUnattended)
        peakWorkingInContext = int(.peakWorkingInContext)
        peakWorkingInFolder = int(.peakWorkingInFolder)
        peakContextPercent = (try? c.decodeIfPresent(Double.self, forKey: .peakContextPercent)) ?? nil
    }
}

/// Adds up one session's day as its hooks and state changes come in.
public struct WorkflowTally: Sendable {
    /// A prompt under this many characters counts as short.
    public static let shortPrompt = 40
    /// Prompts up to this length get a fingerprint; longer ones are not typed twice the same way.
    public static let printLimit = 200
    /// Most different fingerprints and tool names kept per day.
    public static let mostNames = 200
    /// A gap between two looks longer than this is the Mac asleep or the service stalled, not time in a state.
    public static let longestStep: TimeInterval = 30

    public private(set) var record: WorkflowSessionDay
    /// Something changed since `saved()`.
    public private(set) var dirty = false
    var state: AgentState = .none
    var lookedAt: Date?
    var currentWait: Double = 0
    var unattended: Double = 0
    var compactionsUnattended = 0
    var sawPrompt = false
    /// The fingerprint of a prompt Splashdown is about to type itself; that prompt is not counted as typed by the user.
    var expected: String?

    public init(sessionID: ID, day: String, run: String = UUID().uuidString, now: Date = Date()) {
        record = WorkflowSessionDay(day: day, sessionID: sessionID, run: run, updatedAt: now)
    }

    /// `2026-11-29` for the local day `date` falls on.
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// What two prompts that say the same thing have in common: case, spacing and the ends do not count.
    public static func print(of prompt: String) -> String? {
        let words = prompt.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let plain = words.joined(separator: " ")
        guard !plain.isEmpty, plain.count <= printLimit else { return nil }
        return SHA256.hash(data: Data(plain.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a prompt was written by a person. Agents are also handed messages nobody typed (a
    /// finished background task, a message from another session, the summary a conversation
    /// continues from), and those arrive as prompts too.
    public static func isTyped(_ prompt: String) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return false }
        if text.hasPrefix("This session is being continued from a previous conversation") { return false }
        if text.hasPrefix("[SYSTEM") || text.hasPrefix("[Request interrupted") { return false }
        guard text.hasPrefix("<") else { return true }
        // Text the user pasted is theirs; any other tag at the very start is the harness speaking.
        return text.hasPrefix("<pasted_content") || !(text.dropFirst().first.map { $0.isLetter } ?? false)
    }

    /// Splashdown is about to type `prompt` into the session itself.
    public mutating func expect(_ prompt: String) { expected = WorkflowTally.print(of: prompt) }

    /// What a permission request was for, as an allow rule would name it: `Bash(git status)` for a
    /// shell command (its program and, when that is a plain word, the word after it), else the tool.
    public static func permissionKey(tool: String?, command: String?) -> String? {
        guard let tool, !tool.isEmpty else { return nil }
        guard tool == "Bash", let command else { return tool }
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).prefix(2).map(String.init)
        func plain(_ word: String) -> Bool {
            !word.isEmpty && word.count <= 24 && word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "." }
        }
        guard let program = words.first, plain(program) else { return "Bash" }
        if words.count > 1, plain(words[1]), !words[1].hasPrefix("-") { return "Bash(\(program) \(words[1]))" }
        return "Bash(\(program))"
    }

    /// A new day: the counts start over, what the session is doing carries on.
    public mutating func roll(to day: String, now: Date) {
        guard day != record.day else { return }
        var next = WorkflowSessionDay(day: day, sessionID: record.sessionID, run: record.run, updatedAt: now)
        next.contextID = record.contextID
        next.contextName = record.contextName
        next.kind = record.kind
        next.agent = record.agent
        next.conversation = record.conversation
        next.folder = record.folder
        next.workFolder = record.workFolder
        record = next
        dirty = false
    }

    /// Who the session is, as known now.
    public mutating func identify(contextID: ID?, contextName: String?, kind: String?, agent: String?, conversation: String?,
                                  folder: String?, workFolder: String?) {
        record.contextID = contextID
        record.contextName = contextName
        record.kind = kind
        if let agent { record.agent = agent }
        if let conversation { record.conversation = conversation }
        record.folder = folder
        record.workFolder = workFolder == folder ? nil : workFolder
    }

    public mutating func hook(_ event: HookEvent, now: Date = Date()) {
        switch event.name {
        case "UserPromptSubmit", "BeforeAgent":
            guard let prompt = event.prompt, WorkflowTally.isTyped(prompt) else { return }
            record.prompts += 1
            record.promptCharacters += prompt.count
            if prompt.count < WorkflowTally.shortPrompt { record.shortPrompts += 1 }
            let print = WorkflowTally.print(of: prompt)
            if let print, print == expected {
                expected = nil
                sawPrompt = true
                record.typedBySplashdown += 1
            } else {
                if let print { count(print, in: &record.promptPrints) }
                if !sawPrompt {
                    sawPrompt = true
                    record.firstPromptPrint = print
                }
            }
            if let mode = event.permissionMode, !mode.isEmpty { count(mode, in: &record.modes) }
            unattended = 0
            compactionsUnattended = 0
        case "PostToolUse", "AfterTool":
            record.toolCalls += 1
            if let name = event.toolName, !name.isEmpty { count(name, in: &record.tools) }
        case "PermissionRequest":
            record.permissionsAsked += 1
            if let key = WorkflowTally.permissionKey(tool: event.toolName, command: event.toolCommand) { count(key, in: &record.asked) }
        case "PermissionDenied":
            record.permissionsDenied += 1
        case "PreToolUse" where event.toolName == "AskUserQuestion", "Elicitation":
            record.questions += 1
        case "SessionStart":
            let source = event.source.flatMap { $0.isEmpty ? nil : $0 } ?? "startup"
            count(source, in: &record.starts)
            if source == "compact" {
                record.compactions += 1
                compactionsUnattended += 1
                record.mostCompactionsUnattended = max(record.mostCompactionsUnattended, compactionsUnattended)
            }
        case "Stop", "AfterAgent":
            record.turns += 1
        case "StopFailure":
            record.failures += 1
        default:
            return
        }
        touch(now)
    }

    /// Called at every look at the session: the time since the last look went to the state it was in.
    public mutating func observe(_ newState: AgentState, now: Date = Date()) {
        if let last = lookedAt, state != .none {
            let step = now.timeIntervalSince(last)
            if step > 0, step <= WorkflowTally.longestStep {
                record.seconds[state.rawValue, default: 0] += step
                switch state {
                case .waiting:
                    currentWait += step
                    record.longestWait = max(record.longestWait, currentWait)
                    touch(now)
                case .working:
                    unattended += step
                    record.longestUnattended = max(record.longestUnattended, unattended)
                    touch(now)
                case .done:
                    touch(now)
                default:
                    break
                }
            }
        }
        if newState != state {
            if newState == .waiting {
                record.waits += 1
                currentWait = 0
                touch(now)
            }
            state = newState
        }
        lookedAt = now
    }

    /// How many agents are working right now beside this one, itself included.
    public mutating func together(inContext: Int, inFolder: Int) {
        guard state == .working else { return }
        if inContext > record.peakWorkingInContext { record.peakWorkingInContext = inContext; dirty = true }
        if inFolder > record.peakWorkingInFolder { record.peakWorkingInFolder = inFolder; dirty = true }
    }

    public mutating func context(percent: Double?) {
        guard let percent, percent > (record.peakContextPercent ?? 0) else { return }
        record.peakContextPercent = percent
        dirty = true
    }

    public mutating func saved() { dirty = false }

    private mutating func touch(_ now: Date) {
        record.updatedAt = now
        dirty = true
    }

    private func count(_ name: String, in counts: inout [String: Int]) {
        if counts[name] == nil, counts.count >= WorkflowTally.mostNames { return }
        counts[name, default: 0] += 1
    }
}

/// The sealed file the records are kept in.
///
/// Writing needs only the public key, which lies beside the file; reading needs the private key,
/// which is in the Keychain. So the service can record all day without ever asking the Keychain
/// for anything, and what it wrote cannot be read back with what is on disk.
///
/// A file is lines. `K <key>` is the public half of a key made for one run of the writer; each
/// `R <box>` after it is one record sealed (ChaCha20-Poly1305) with the key that run and the
/// store's key agree on (X25519, HKDF-SHA256). A writer puts its `K` line before every batch, so
/// two writers may add to one file in any order.
public enum WorkflowLog {
    public struct KeyPair: Sendable {
        /// Base64 of the raw keys.
        public var privateKey: String
        public var publicKey: String
    }

    public enum Problem: Error, Equatable { case badKey, cannotWrite }

    public static func newKeyPair() -> KeyPair {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return KeyPair(privateKey: key.rawRepresentation.base64EncodedString(), publicKey: key.publicKey.rawRepresentation.base64EncodedString())
    }

    /// The public half of a private key, to check that the two on hand belong together.
    public static func publicKey(of privateKey: String) -> String? {
        guard let data = Data(base64Encoded: privateKey), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) else { return nil }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    static func sealingKey(_ secret: SharedSecret, run: Data, store: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: run + store, sharedInfo: Data("splashdown-workflow-1".utf8), outputByteCount: 32)
    }

    /// The file for the month `date` is in. A month per file, so old months can be dropped without reading them.
    public static func file(in directory: URL, for date: Date, calendar: Calendar = .current) -> URL {
        directory.appendingPathComponent(String(WorkflowTally.day(date, calendar: calendar).prefix(7)) + ".log")
    }

    /// Appends sealed records. Holds no key that can open them.
    public struct Writer {
        let header: Data
        let key: SymmetricKey

        public init(publicKey: String) throws {
            guard let raw = Data(base64Encoded: publicKey), let store = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else {
                throw Problem.badKey
            }
            let run = Curve25519.KeyAgreement.PrivateKey()
            guard let secret = try? run.sharedSecretFromKeyAgreement(with: store) else { throw Problem.badKey }
            let mine = run.publicKey.rawRepresentation
            key = WorkflowLog.sealingKey(secret, run: mine, store: raw)
            header = Data("K \(mine.base64EncodedString())\n".utf8)
        }

        public func append(_ records: [Data], to url: URL) throws {
            guard !records.isEmpty else { return }
            var out = header
            let path = url.path
            for record in records {
                guard let box = try? ChaChaPoly.seal(record, using: key).combined else { throw Problem.cannotWrite }
                out.append(Data("R \(box.base64EncodedString())\n".utf8))
            }
            if !FileManager.default.fileExists(atPath: path) {
                guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Problem.cannotWrite }
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { throw Problem.cannotWrite }
            defer { try? handle.close() }
            do {
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: out)
            } catch {
                throw Problem.cannotWrite
            }
        }
    }

    /// Every record in a file that `privateKey` opens, in the order written. Lines that are damaged,
    /// or sealed for another key, are passed over.
    public static func read(_ url: URL, privateKey: String) -> [Data] {
        guard let raw = Data(base64Encoded: privateKey), let mine = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw),
              let data = try? Data(contentsOf: url) else { return [] }
        let store = mine.publicKey.rawRepresentation
        var key: SymmetricKey?
        var records: [Data] = []
        for line in data.split(separator: 0x0a) where line.count > 2 {
            guard let body = Data(base64Encoded: Data(line.dropFirst(2))) else { continue }
            switch line.first {
            case UInt8(ascii: "K"):
                key = nil
                if let run = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: body),
                   let secret = try? mine.sharedSecretFromKeyAgreement(with: run) {
                    key = sealingKey(secret, run: body, store: store)
                }
            case UInt8(ascii: "R"):
                if let key, let box = try? ChaChaPoly.SealedBox(combined: body), let plain = try? ChaChaPoly.open(box, using: key) {
                    records.append(plain)
                }
            default:
                continue
            }
        }
        return records
    }

    /// What the files in `directory` hold: one record for each session and day, its runs added up.
    public static func days(in directory: URL, privateKey: String) -> [WorkflowSessionDay] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".log") }.sorted()
        let decoder = JSONStore.decoder()
        var latest: [String: WorkflowSessionDay] = [:]
        var order: [String] = []
        for name in names {
            for data in read(directory.appendingPathComponent(name), privateKey: privateKey) {
                guard let record = try? decoder.decode(WorkflowSessionDay.self, from: data) else { continue }
                let key = record.day + "\u{0}" + record.sessionID + "\u{0}" + record.run
                if latest[key] == nil { order.append(key) }
                latest[key] = record
            }
        }
        var days: [String: WorkflowSessionDay] = [:]
        var dayOrder: [String] = []
        for record in order.compactMap({ latest[$0] }).sorted(by: { $0.updatedAt < $1.updatedAt }) {
            let key = record.day + "\u{0}" + record.sessionID
            if days[key] == nil {
                dayOrder.append(key)
                days[key] = record
            } else {
                days[key]?.add(record)
            }
        }
        return dayOrder.compactMap { days[$0] }
    }

    /// Removes the files of months that ended more than `months` months before `now`.
    public static func prune(_ directory: URL, keepingMonths months: Int, now: Date = Date(), calendar: Calendar = .current) {
        guard let limit = calendar.date(byAdding: .month, value: -months, to: now) else { return }
        let oldest = String(WorkflowTally.day(limit, calendar: calendar).prefix(7))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".log") {
            let month = String(name.dropLast(4))
            if month.count == 7, month < oldest { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
        }
    }
}

/// How far the counting has come in each context: what the "Improve my workflow" panel shows
/// until there is enough to go on. Kept in the open beside the sealed counts, since it only says
/// how many prompts, sessions and days there have been.
public struct WorkflowProgress: Codable, Equatable, Sendable {
    public struct Context: Codable, Equatable, Sendable {
        public var prompts = 0
        /// Sessions a prompt was typed in, and the days one was typed on.
        public var sessions: Set<ID> = []
        public var days: Set<String> = []

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            prompts = ((try? c.decodeIfPresent(Int.self, forKey: .prompts)) ?? nil) ?? 0
            sessions = ((try? c.decodeIfPresent(Set<ID>.self, forKey: .sessions)) ?? nil) ?? []
            days = ((try? c.decodeIfPresent(Set<String>.self, forKey: .days)) ?? nil) ?? []
        }

        /// The parts of "enough", each with how far it has come.
        public var steps: [Step] {
            [Step(name: "prompts", have: prompts, need: WorkflowProgress.promptsNeeded),
             Step(name: "sessions", have: sessions.count, need: WorkflowProgress.sessionsNeeded),
             Step(name: "days", have: days.count, need: WorkflowProgress.daysNeeded)]
        }

        public var isEnough: Bool { steps.allSatisfy { $0.have >= $0.need } }
        /// 0 to 1: the mean of how far each part has come.
        public var fraction: Double {
            let parts = steps.map { min(1, Double($0.have) / Double($0.need)) }
            return parts.reduce(0, +) / Double(parts.count)
        }
    }

    public struct Step: Equatable, Sendable {
        public var name: String
        public var have: Int
        public var need: Int
    }

    /// What it takes before the first suggestions: 20 typed prompts in 5 sessions on 3 days.
    public static let promptsNeeded = 20
    public static let sessionsNeeded = 5
    public static let daysNeeded = 3
    /// Most sessions and days remembered per context; more than is ever needed to be "enough".
    static let mostKept = 400

    /// When counting began.
    public var since: Date
    public var contexts: [ID: Context] = [:]

    public init(since: Date = Date()) { self.since = since }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = (try? c.decode(Date.self, forKey: .since)) ?? Date()
        contexts = ((try? c.decodeIfPresent([ID: Context].self, forKey: .contexts)) ?? nil) ?? [:]
    }

    public func context(_ id: ID?) -> Context { id.flatMap { contexts[$0] } ?? Context() }

    public mutating func prompt(context: ID, session: ID, day: String) {
        var entry = contexts[context] ?? Context()
        entry.prompts += 1
        if entry.sessions.count < WorkflowProgress.mostKept { entry.sessions.insert(session) }
        if entry.days.count < WorkflowProgress.mostKept { entry.days.insert(day) }
        contexts[context] = entry
    }

    /// A context that was deleted takes its progress with it.
    public mutating func keep(only ids: Set<ID>) {
        contexts = contexts.filter { ids.contains($0.key) }
    }

    public static func load(_ url: URL) -> WorkflowProgress? {
        JSONStore.load(WorkflowProgress.self, from: url)
    }
}
