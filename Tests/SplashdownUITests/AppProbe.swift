import AppKit
import SwiftTerm
import SplashdownCore
@testable import SplashdownUI

/// Reaches internal pieces of the app that are plain functions (kept in its own file: `@testable` is per file).
enum AppProbe {
    static func automationPath(_ env: [String: String], debug: Bool) -> String? { AutomationGate.path(env, debugBuild: debug) }
    static func dropped(_ paths: [String], shell: String) -> String? { TerminalController.droppedText(paths, shell: shell) }
    /// Whether a named control can be found after its view went away and came back in the same place.
    @MainActor static func controlIsFoundAfterComingBack() -> [Bool] {
        let registry = AutomationRegistry(), owner = UUID()
        registry.enabled = true
        registry.set("x", owner: owner, frame: CGRect(x: 1, y: 2, width: 3, height: 4), window: "main")
        let before = registry.frames["x"] != nil
        registry.remove("x", owner: owner)
        let away = registry.frames["x"] != nil
        registry.cameBack("x", owner: owner)
        return [before, away, registry.frames["x"]?.frame == CGRect(x: 1, y: 2, width: 3, height: 4)]
    }

    static func sanitizedPaste(_ text: String) -> String { TerminalController.sanitizedPaste(text) }

    /// How many lines of a card's text the Inbox shows, by the name of its kind; nil is all of them.
    static func inboxLines(_ kind: String) -> Int? { ActionKind(rawValue: kind).flatMap { ActionCard.detailLines($0, peek: false) } }

    /// What a terminal answers to `text`, shown as old output or as new.
    @MainActor static func answers(to text: String, old: Bool) async -> Int {
        final class Listener: NSObject, TerminalViewDelegate {
            var count = 0
            func send(source: TerminalView, data: ArraySlice<UInt8>) { count += 1 }
            func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
            func setTerminalTitle(source: TerminalView, title: String) {}
            func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
            func scrolled(source: TerminalView, position: Double) {}
            func clipboardCopy(source: TerminalView, content: Data) {}
            func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        }
        let view = SplashdownTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200)), listener = Listener()
        view.terminalDelegate = listener
        view.show(Array(text.utf8), old: old)
        try? await Task.sleep(nanoseconds: 100_000_000)
        return listener.count
    }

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
