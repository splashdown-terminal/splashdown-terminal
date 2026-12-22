import Foundation

/// The bar under an agent session, worked out from what is known about it: where the agent stands,
/// what was last asked and answered, and what is left to do in git, with at most four next steps.
/// Made for someone who comes back after a day and wants to know at a glance whether anything
/// needs doing.
public struct SessionOutlook: Equatable, Sendable {
    public enum Tone: String, Sendable { case calm, working, attention, done, problem }

    /// A button: a git step on the session's repository, or opening the document the agent wrote.
    public struct Step: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case git(RepoTask)
            case open(String)
        }
        public var kind: Kind
        public var title: String
        public var symbol: String
        /// The one step that moves things on; drawn as the main button.
        public var primary: Bool
        public var id: String

        public init(kind: Kind, title: String, symbol: String, primary: Bool, id: String) {
            self.kind = kind
            self.title = title
            self.symbol = symbol
            self.primary = primary
            self.id = id
        }
    }

    /// "Waiting for you", "Done", "Working", …
    public var state: String
    public var tone: Tone
    /// The last prompt, as typed.
    public var prompt: String?
    public var promptAt: Date?
    /// The answer to it, the question being asked, or what the agent is doing now.
    public var detail: String?
    /// What git still needs: "3 files not committed", "Everything is in main", …; nil outside a repository.
    public var git: String?
    public var gitTone: Tone
    public var steps: [Step]
    /// Nothing is left to do: the agent is not busy or waiting, and everything is committed, pushed and in main.
    public var allDone: Bool

    public static let maxSteps = 4

    /// `inRepository`: the session works in a repository, whether or not its status has been read yet.
    /// Until it has, nothing is called done.
    public init(runtime: SessionRuntime?, repo: RepoStatus?, inRepository: Bool = false, gitBusy: Bool = false,
                fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        let brief = runtime?.brief
        prompt = brief?.prompt
        promptAt = brief?.promptAt
        let message = runtime?.agentMessage.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reply = brief?.currentReply
        switch runtime?.agentState ?? .none {
        case .waiting:
            state = "Waiting for you"
            tone = .attention
            detail = message.isEmpty ? nil : message
        case .working:
            state = "Working"
            tone = .working
            detail = message.isEmpty || message == brief?.prompt ? nil : message
        case .error:
            state = "Stopped"
            tone = .problem
            detail = message.isEmpty ? "The agent stopped with an error" : message
        case .done:
            state = "Done"
            tone = .done
            detail = reply ?? (message.isEmpty ? nil : message)
        case .idle, .none:
            if runtime?.awaitingInput == true {
                state = "Waiting for you"
                tone = .attention
            } else if reply != nil {
                state = "Done"
                tone = .done
            } else {
                state = brief?.prompt == nil ? "Ready" : "Idle"
                tone = .calm
            }
            detail = reply
        }

        var steps: [Step] = []
        let agentBusy = tone == .working || tone == .attention
        gitTone = .calm
        var gitSettled = true
        if let repo {
            gitSettled = false
            let branch = repo.branch ?? "detached HEAD"
            let onMain = repo.branch != nil && repo.branch == repo.mainBranch
            func add(_ task: RepoTask, _ title: String, _ symbol: String, primary: Bool) {
                guard task.enabled(for: repo) || (task == .commitAndPush && repo.ahead > 0) else { return }
                steps.append(Step(kind: .git(task), title: title, symbol: symbol, primary: primary, id: "git.\(task.rawValue)"))
            }
            if repo.question != nil {
                git = "Git settings need your OK"
                gitTone = .attention
            } else if repo.hasConflicts || repo.operation != nil {
                git = repo.changesLine
                gitTone = .problem
            } else if repo.changed > 0 {
                git = "\(repo.changed) file\(repo.changed == 1 ? "" : "s") not committed" + (onMain ? "" : " on \(branch)")
                gitTone = .attention
                add(.commit, "Commit", "checkmark", primary: !repo.hasRemote)
                if repo.hasRemote { add(.commitAndPush, "Commit & Push", "arrow.up", primary: true) }
            } else if repo.ahead > 0 && repo.hasRemote {
                git = "\(repo.ahead) commit\(repo.ahead == 1 ? "" : "s") not pushed" + (onMain ? "" : " on \(branch)")
                gitTone = .attention
                add(.commitAndPush, "Push", "arrow.up", primary: true)
            } else if !onMain, repo.mainBranch != nil, repo.branch != nil, repo.notInMain > 0 {
                git = "\(repo.notInMain) commit\(repo.notInMain == 1 ? "" : "s") on \(branch), not in \(repo.mainBranch ?? "main")"
                gitTone = .attention
                add(.mergeToMain, "Merge to \(repo.mainBranch ?? "main")", "arrow.triangle.merge", primary: true)
            } else if repo.behind > 0 {
                git = "\(repo.behind) commit\(repo.behind == 1 ? "" : "s") to pull"
                gitTone = .calm
                add(.pull, "Pull", "arrow.down", primary: true)
            } else if onMain || repo.mainBranch == nil {
                git = repo.hasRemote ? "Everything pushed\(onMain ? " to \(branch)" : "")" : "Everything committed"
                gitTone = .done
                gitSettled = true
            } else {
                git = "\(branch) is in \(repo.mainBranch ?? "main")"
                gitTone = .done
                gitSettled = true
            }
            if gitBusy { steps = [] }
            // A step offered while the agent is still at work would act on work that is not finished.
            if agentBusy { steps = steps.map { var s = $0; s.primary = false; return s } }
        } else {
            git = nil
            gitSettled = !inRepository
        }
        // Only a document from the latest prompt, and only while it is still there: a report from
        // an earlier task, or one since moved, would send the user the wrong way.
        if let document = brief?.document,
           brief?.promptAt == nil || (brief?.documentAt ?? .distantPast) >= (brief?.promptAt ?? .distantPast),
           fileExists(document) {
            let name = (document as NSString).lastPathComponent
            steps.append(Step(kind: .open(document), title: name, symbol: "doc.text", primary: false, id: "open"))
        }
        self.steps = Array(steps.prefix(SessionOutlook.maxSteps))
        allDone = !agentBusy && tone != .problem && gitSettled
        if allDone, reply != nil || brief?.prompt != nil { state = "All done" }
    }
}
