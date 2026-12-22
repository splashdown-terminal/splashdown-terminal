import AppKit
import SplashdownCore
@testable import SplashdownUI

/// Reaches internal pieces of the app that are plain functions (kept in its own file: `@testable` is per file).
enum AppProbe {
    static func automationPath(_ env: [String: String], debug: Bool) -> String? { AutomationGate.path(env, debugBuild: debug) }
    static func dropped(_ paths: [String], shell: String) -> String? { TerminalController.droppedText(paths, shell: shell) }
    static func sanitizedPaste(_ text: String) -> String { TerminalController.sanitizedPaste(text) }

    /// A line of an answer in the compact view: its words as shown, and where its links go.
    static func answerLine(_ markdown: String) -> (text: String, links: [String]) {
        let line = MarkdownView.inline(markdown)
        return (String(line.characters), line.runs.compactMap { $0.link?.absoluteString })
    }

    /// The terminal under the conversation: its height and how much of its foot shows. `promptRows` of 17-point rows.
    static func terminal(total: Double, share: Double? = nil, waiting: Bool = false, promptRows: Int? = nil) -> [Double] {
        let size = SessionBody.terminal(total: total, share: share, waiting: waiting,
                                        prompt: promptRows.map { SessionBody.Prompt(rows: $0, rowHeight: 17) }, padding: 8)
        return [Double(size.strip), Double(size.visible)]
    }

    /// The chords a key press can be read as (see `KeyChord.candidates`), as written in the settings file.
    /// `mods` are cmd, ctrl, opt and shift.
    @MainActor static func chords(keyCode: Int, typed: String, mods: [String]) -> [String] {
        var flags: NSEvent.ModifierFlags = []
        if mods.contains("cmd") { flags.insert(.command) }
        if mods.contains("ctrl") { flags.insert(.control) }
        if mods.contains("opt") { flags.insert(.option) }
        if mods.contains("shift") { flags.insert(.shift) }
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                           characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: UInt16(keyCode)) else { return [] }
        return KeyChord.candidates(for: event).map(\.configText)
    }

    static var actionsWithoutHandler: [String] { MainActor.assumeIsolated { AppModel.actionsWithoutHandler } }
}
