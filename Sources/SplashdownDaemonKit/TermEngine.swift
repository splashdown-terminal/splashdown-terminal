import SplashdownCore
import Foundation
import SwiftTerm

/// A terminal emulator without a view. The background service keeps one per
/// session so it knows the screen contents, title, directory and agent status
/// even when no window is attached.
final class TermEngine: TerminalDelegate {
    enum Event {
        case title(String)
        case cwd(String?)
        case bell
        case notify(title: String, body: String)
        case programStatus([TerminalProgramStatus])
        case progress(Int?)
        case reply([UInt8])
    }

    private(set) var terminal: Terminal!
    private var events: [Event] = []
    /// The live screen as text, kept until output, a resize or the program's exit changes it:
    /// the periodic checks read the same screen every second and most of the time nothing moved.
    private var screenText: [String]?
    /// Goes up whenever the screen may have changed, so a check can skip a screen it already read.
    private(set) var revision = 0

    init(cols: Int, rows: Int, scrollback: Int) {
        var options = TerminalOptions.default
        options.cols = cols
        options.rows = rows
        options.scrollback = scrollback
        terminal = Terminal(delegate: self, options: options)
        // Splashdown's own command report; handled by the OSC scanner.
        terminal.registerOscHandler(code: ShellIntegration.commandOSC) { _ in }
    }

    /// Parses output and returns what happened. Delegate callbacks run under the
    /// terminal lock, so they only record events that are handled afterwards.
    func feed(_ bytes: [UInt8]) -> [Event] {
        terminal.terminalLock.withLock { terminal.feed(byteArray: bytes) }
        screenText = nil
        revision &+= 1
        let out = events
        events.removeAll(keepingCapacity: true)
        return out
    }

    func resize(cols: Int, rows: Int) {
        terminal.terminalLock.withLock { terminal.resize(cols: cols, rows: rows) }
        screenText = nil
        revision &+= 1
        events.removeAll(keepingCapacity: true)
    }

    func processExited() -> [Event] {
        terminal.terminalLock.withLock { terminal.programStatusProcessExited() }
        screenText = nil
        revision &+= 1
        let out = events
        events.removeAll(keepingCapacity: true)
        return out
    }

    /// Text of the last `count` rows of the live screen.
    func screenRows(last count: Int) -> [String] {
        let rows: [String]
        if let kept = screenText {
            rows = kept
        } else {
            var text = terminal.contentSnapshot(region: .history(maximumScrollbackRows: -1)).rows.map(\.text)
            // The interesting part is where the text is, not the empty rows below the cursor.
            while let last = text.last, last.allSatisfy({ $0 == " " }) { text.removeLast() }
            screenText = text
            rows = text
        }
        return Array(rows.suffix(max(0, count)))
    }

    /// Screen plus up to `scrollback` rows of history.
    func rows(scrollback: Int) -> [(row: Int, text: String)] {
        let snapshot = terminal.contentSnapshot(region: .history(maximumScrollbackRows: max(0, scrollback)))
        return snapshot.rows.map { ($0.absoluteRow, $0.text) }
    }

    func modePreamble() -> [UInt8] {
        let state = terminal.inputStateSnapshot()
        let mouse: Int?
        switch state.mouseMode {
        case .off: mouse = nil
        case .x10: mouse = 9
        case .vt200: mouse = 1000
        case .buttonEventTracking: mouse = 1002
        case .anyEvent: mouse = 1003
        }
        return ReplaySanitizer.modePreamble(alternateScreen: state.isAlternateBuffer, applicationCursor: state.applicationCursor,
                                            bracketedPaste: state.bracketedPasteMode, mouseMode: mouse,
                                            focusReporting: state.focusReportingEnabled)
    }

    // MARK: TerminalDelegate

    func send(source: Terminal, data: ArraySlice<UInt8>) { events.append(.reply(Array(data))) }
    func setTerminalTitle(source: Terminal, title: String) { events.append(.title(title)) }
    func hostCurrentDirectoryUpdated(source: Terminal) { events.append(.cwd(source.hostCurrentDirectory)) }
    func bell(source: Terminal) { events.append(.bell) }
    func notify(source: Terminal, title: String, body: String) { events.append(.notify(title: title, body: body)) }
    func programStatusChanged(source: Terminal, records: [TerminalProgramStatus]) { events.append(.programStatus(records)) }
    func progressReport(source: Terminal, report: Terminal.ProgressReport) {
        events.append(.progress(report.progress.map(Int.init)))
    }
    func showCursor(source: Terminal) {}
    func hideCursor(source: Terminal) {}
    func mouseModeChanged(source: Terminal) {}
    func sizeChanged(source: Terminal) {}
    func scrolled(source: Terminal, yDisp: Int) {}
    func linefeed(source: Terminal) {}
    func bufferActivated(source: Terminal) {}
    func selectionChanged(source: Terminal) {}
    func isProcessTrusted(source: Terminal) -> Bool { true }
    func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {}
    func colorChanged(source: Terminal, idx: Int?) {}
    func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? { nil }
}
