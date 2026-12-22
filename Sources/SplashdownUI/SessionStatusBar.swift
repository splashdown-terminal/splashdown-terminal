import AppKit
import SplashdownCore
import SwiftUI

extension AppModel {
    /// Whether an agent session shows the status bar under it.
    func showsStatusBar(_ sessionID: ID) -> Bool {
        guard settings.agentStatusBar, let session = workspace.session(sessionID) else { return false }
        return session.kind == .agent || session.agent != nil || runtime(sessionID)?.detectedAgent != nil
    }

    /// The repository a session's work is in: where its agent last worked in git, else its folder.
    func repoRoot(forSession sessionID: ID) -> String? {
        let dir = runtime(sessionID)?.agentGitDir ?? workspace.session(sessionID).flatMap { folder(of: $0) }
        return dir.flatMap { Repos.root(of: $0) }
    }

    func outlook(for sessionID: ID) -> SessionOutlook {
        let root = repoRoot(forSession: sessionID)
        let repo = root.flatMap { root in repos.first { $0.root == root } }
        return SessionOutlook(runtime: runtime(sessionID), repo: repo, inRepository: root != nil,
                              gitBusy: root.map { repoBusy.contains($0) } ?? false)
    }

    func runOutlookStep(_ step: SessionOutlook.Step, sessionID: ID) {
        switch step.kind {
        case .git(let task):
            guard let root = repoRoot(forSession: sessionID) else { return }
            runRepoTask(task, root: root)
        case .open(let path):
            openedDocument = path
            guard FileManager.default.fileExists(atPath: path) else {
                show("\((path as NSString).lastPathComponent) is no longer there", seconds: 5)
                return
            }
            guard let document = SessionBrief.document(at: path) else {
                show("\((path as NSString).lastPathComponent) is not a document", seconds: 5)
                return
            }
            if !AppDelegate.testMode { NSWorkspace.shared.open(document) }
        }
    }
}

/// A thin bar under an agent session: where it stands, what was last asked and answered, and what is
/// left to do in git, with up to four buttons for the next step. For coming back after a while.
struct SessionStatusBar: View {
    @ObservedObject var model: AppModel
    var sessionID: ID

    var body: some View {
        let outlook = model.outlook(for: sessionID)
        let root = model.repoRoot(forSession: sessionID)
        let error = root.flatMap { model.repoErrors[$0] }
        VStack(alignment: .leading, spacing: 4) {
            // First line: where it stands, what was asked, and what is left in git.
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: symbol(outlook)).font(.system(size: 10.5, weight: .semibold))
                    Text(outlook.state).font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(color(outlook.tone))
                .fixedSize()
                .autoID("status.state")
                if let prompt = outlook.prompt {
                    Text(promptLine(prompt, at: outlook.promptAt))
                        .font(.system(size: 11)).foregroundStyle(Tok.text3)
                        .lineLimit(1).truncationMode(.tail)
                        .help("You asked\(outlook.promptAt.map { " " + ago($0) } ?? ""):\n\(prompt)")
                        .autoID("status.prompt")
                }
                Spacer(minLength: 6)
                gitLine(outlook, root: root, error: error)
                    .fixedSize()
                    .layoutPriority(1)
            }
            // Second line: the answer, and the buttons for the next step.
            HStack(spacing: 8) {
                Text(outlook.detail ?? "")
                    .font(.system(size: 11)).foregroundStyle(Tok.text2)
                    .lineLimit(1).truncationMode(.tail)
                    .help(outlook.detail ?? "")
                Spacer(minLength: 6)
                // When the pane is narrow, the secondary buttons and then all of them show only their
                // icon (the name is in the tooltip).
                ViewThatFits(in: .horizontal) {
                    buttons(outlook, root: root, compact: .none)
                    buttons(outlook, root: root, compact: .secondary)
                    buttons(outlook, root: root, compact: .all)
                }
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        // The bar takes the pane's width and never asks for more: a pane that grew when the git
        // buttons arrived pushed the side panel and changed the terminal's width.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(Tok.bg1)
        .overlay(alignment: .top) { Rectangle().fill(Tok.stroke).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Status: \(outlook.state)")
        .autoID("status.bar")
    }

    enum Compact { case none, secondary, all }

    @ViewBuilder
    func gitLine(_ outlook: SessionOutlook, root: String?, error: String?) -> some View {
        if let error {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .semibold))
                Text("Not done").font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Tok.bad)
            .help(error + "\n(Click to clear)")
            .onTapGesture { if let root { model.repoErrors[root] = nil } }
            .autoID("status.error")
        } else if let git = outlook.git {
            HStack(spacing: 4) {
                Image(systemName: outlook.gitTone == .done ? "checkmark.circle" : "arrow.triangle.branch")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(git).font(.system(size: 11)).lineLimit(1)
            }
            .foregroundStyle(outlook.gitTone == .attention ? Tok.warn : (outlook.gitTone == .problem ? Tok.bad : Tok.text3))
            .help(git + (root.map { "\nIn \($0)" } ?? ""))
            .autoID("status.git")
        }
    }

    func buttons(_ outlook: SessionOutlook, root: String?, compact: Compact) -> some View {
        HStack(spacing: 6) {
            ForEach(outlook.steps, id: \.id) { step in
                StatusStepButton(step: step, busy: root.map { model.repoBusy.contains($0) } ?? false,
                                 iconOnly: compact == .all || (compact == .secondary && !step.primary)) {
                    model.runOutlookStep(step, sessionID: sessionID)
                }
            }
        }
        .fixedSize()
    }

    func promptLine(_ prompt: String, at date: Date?) -> String {
        "You asked\(date.map { " " + ago($0) } ?? ""): \u{201C}\(prompt)\u{201D}"
    }

    func ago(_ date: Date) -> String {
        let text = TextUtil.relativeTime(date)
        return text == "now" ? "just now" : text + " ago"
    }

    func symbol(_ outlook: SessionOutlook) -> String {
        if outlook.allDone { return "checkmark.circle.fill" }
        switch outlook.tone {
        case .attention: return "exclamationmark.bubble.fill"
        case .working: return "ellipsis.circle"
        case .problem: return "xmark.octagon.fill"
        case .done: return "checkmark.circle"
        case .calm: return "circle"
        }
    }

    func color(_ tone: SessionOutlook.Tone) -> Color {
        switch tone {
        case .attention: return Tok.warn
        case .working: return Tok.violet
        case .problem: return Tok.bad
        case .done: return Tok.ok
        case .calm: return Tok.text2
        }
    }
}

struct StatusStepButton: View {
    var step: SessionOutlook.Step
    var busy: Bool
    var iconOnly = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        let isGit = { if case .git = step.kind { return true } else { return false } }()
        let disabled = busy && isGit
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: step.symbol).font(.system(size: 9.5, weight: .semibold))
                if !iconOnly {
                    Text(StatusStepButton.short(step.title)).font(.system(size: 11, weight: step.primary ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(step.primary ? Color.black.opacity(0.85) : Tok.text)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(step.primary ? Tok.accent.opacity(hovering ? 0.85 : 1) : (hovering ? Tok.bg3 : Tok.bg2))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(step.primary ? Color.clear : Tok.stroke))
            .opacity(disabled ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(iconOnly ? step.title + " — " + help : help)
        .accessibilityLabel(step.title)
        .autoID("status.\(step.id)")
    }

    /// A long file name keeps its start and its extension.
    static func short(_ title: String, limit: Int = 28) -> String {
        guard title.count > limit else { return title }
        let ext = (title as NSString).pathExtension
        let keep = limit - ext.count - 2
        return String(title.prefix(max(8, keep))) + "…" + (ext.isEmpty ? "" : "." + ext)
    }

    var help: String {
        switch step.kind {
        case .git(.commit): return "Commit the changes here (Claude reads them and writes the message)"
        case .git(.commitAndPush): return "Commit what is left and push this branch"
        case .git(.mergeToMain): return "Merge this branch into main and push main"
        case .git(.pull): return "Bring in the remote's commits"
        case .open(let path): return "Open \(path)"
        }
    }
}
