import AppKit
import os
import SplashdownCore
import SwiftTerm
import SwiftUI
import UserNotifications

/// Laid over a terminal while its window is drawn into a bitmap: clears its own rectangle, so the
/// picture has a hole exactly where the terminal is. Whatever lies above the terminal (search, a
/// menu, a dimming layer) is drawn after it and stays, which is what lets the terminal's own text be
/// laid underneath afterwards.
final class SnapshotHole: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(bounds)
    }
}

/// Terminal view with the few behaviours Splashdown adds on top of SwiftTerm.
final class SplashdownTerminalView: TerminalView {
    var copyOnSelect = false
    /// Draw with SwiftTerm's Metal renderer (glyph atlas, one GPU quad per cell) instead of Core Graphics.
    /// Applied once the view is in a window, which Metal needs.
    var wantsGPU = true { didSet { updateRenderer() } }
    /// Metal could not start here (no GPU, a virtual machine): stay on Core Graphics instead of retrying.
    private(set) var gpuUnavailable = false
    /// `SPLASHDOWN_RENDERER=cpu` forces Core Graphics whatever the setting says.
    static let forceCPU = ProcessInfo.processInfo.environment["SPLASHDOWN_RENDERER"] == "cpu"

    func updateRenderer() {
        guard window != nil else { return }
        let want = wantsGPU && !gpuUnavailable && !SplashdownTerminalView.forceCPU
        guard want != isUsingMetalRenderer else { return }
        do {
            try setUseMetal(want)
        } catch {
            if want { gpuUnavailable = true }
            NSLog("Splashdown: terminal renderer stays on \(isUsingMetalRenderer ? "Metal" : "Core Graphics"): \(error)")
        }
    }

    /// Runs `body` with the terminal drawn by Core Graphics, so `cacheDisplay` (which cannot read a
    /// Metal layer) captures the text. Used by the automation socket's snapshots.
    func withCPURendering(_ body: () -> Void) {
        let wasGPU = isUsingMetalRenderer
        if wasGPU { try? setUseMetal(false); layoutSubtreeIfNeeded() }
        // SwiftTerm prepares what `draw` paints on its frame ticks, and those stop while the window is
        // not visible (off screen in tests, or behind other windows). A frame made here keeps a
        // terminal that always draws with Core Graphics from coming out empty.
        prepareFrameNow()
        display()
        body()
        if wasGPU { updateRenderer() }
    }
    /// The terminal's text drawn by Core Graphics on a clear background, `scale` pixels to a point.
    /// Call inside `withCPURendering`. For snapshots: `cacheDisplay` of the window does not paint a
    /// terminal's text reliably, so there it is cut out (`SnapshotHole`) and this is laid underneath.
    func textImage(scale: CGFloat) -> CGImage? {
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        context.scaleBy(x: scale, y: scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: isFlipped)
        draw(bounds)
        NSGraphicsContext.current = previous
        return bitmap.cgImage
    }

    /// Called whenever the size of the view may have changed.
    var onLayout: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onLayout?()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateRenderer()
        onLayout?()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if copyOnSelect, selectionActive, let text = getSelection(), !text.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// False while old output is shown: whoever asked the questions in it is not waiting for an answer,
    /// which would arrive as typed text. `ReplaySanitizer` takes out the ones it knows.
    nonisolated let answers = OSAllocatedUnfairLock(initialState: true)

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        if answers.withLock({ $0 }) { super.send(source: source, data: data) }
    }

    func show(_ bytes: [UInt8], old: Bool) {
        answers.withLock { $0 = !old }
        feed(byteArray: bytes[...])
        answers.withLock { $0 = true }
    }

    var dropShell: () -> String = { "/bin/zsh" }
    var onRefusedDrop: (() -> Void)?

    // Dropping files types their paths, quoted for the shell.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        guard let text = TerminalController.droppedText(urls.map(\.path), shell: dropShell()) else {
            onRefusedDrop?()
            return false
        }
        send(txt: text)
        window?.makeFirstResponder(self)
        return true
    }
}

/// Owns the terminal view of one session and connects it to the background service.
@MainActor
final class TerminalController: NSObject, TerminalViewDelegate {
    let sessionID: ID
    let view: SplashdownTerminalView
    weak var model: AppModel?
    var attached = false
    /// The pane container currently showing this terminal.
    weak var hostContainer: NSView?
    private(set) var cols = 0
    private(set) var rows = 0
    /// How many rows of Claude Code's prompt the compact view last found at the foot of the screen; for tests.
    var promptRowsShown: Int?
    private var appliedTheme: String?
    private var appliedFont: String?
    private var sizeReport: DispatchWorkItem?
    private var sizeRetries = 0
    private var lastSent: (cols: Int, rows: Int, at: Date)?
    /// True once the session's history has been fed in, so the local terminal knows the program's modes.
    private var receivedOutput = false
    /// The folder the shell last reported (OSC 7), with the name of its computer.
    private var shellDirectory: String?

    init(sessionID: ID, model: AppModel) {
        self.sessionID = sessionID
        self.model = model
        var options = TerminalOptions.default
        options.scrollback = model.settings.scrollbackLines
        view = SplashdownTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500), font: TerminalController.font(model.settings), options: options)
        super.init()
        view.terminalDelegate = self
        view.onLayout = { [weak self] in self?.scheduleSizeReport() }
        view.dropShell = { [weak self] in
            let chosen = self?.model?.settings.shell ?? ""
            return chosen.isEmpty ? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" : chosen
        }
        view.onRefusedDrop = { [weak self] in self?.model?.show("The file's name has characters in it that cannot be typed safely here, so it was not typed", seconds: 6) }
        view.registerForDraggedTypes([.fileURL])
        applySettings()
    }

    static func font(_ settings: AppSettings) -> NSFont {
        let size = CGFloat(settings.fontSize)
        if !settings.fontFamily.isEmpty, let custom = NSFont(name: settings.fontFamily, size: size) { return custom }
        for name in ["JetBrainsMono-Regular", "SFMono-Regular", "Menlo-Regular"] {
            if let font = NSFont(name: name, size: size) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func applySettings() {
        guard let model else { return }
        let settings = model.settings
        let fontKey = "\(settings.fontFamily)-\(settings.fontSize)"
        if appliedFont != fontKey {
            appliedFont = fontKey
            view.font = TerminalController.font(settings)
        }
        let theme = model.theme
        let themeKey = theme.name + "-\(settings.backgroundOpacity)"
        if appliedTheme != themeKey {
            appliedTheme = themeKey
            view.installColors(theme.ansi.map { SwiftTerm.Color(red8: UInt16($0.r * 255), green8: UInt16($0.g * 255), blue8: UInt16($0.b * 255)) })
            view.nativeBackgroundColor = NSColor(theme.background)
            view.nativeForegroundColor = NSColor(theme.foreground)
            view.caretColor = NSColor(theme.cursor)
            view.selectedTextBackgroundColor = NSColor(theme.selection)
            view.updateColorScheme(theme.isDark ? .dark : .light)
        }
        view.optionAsMetaKey = settings.optionAsMeta
        view.copyOnSelect = settings.copyOnSelect
        if view.wantsGPU != settings.gpuRendering { view.wantsGPU = settings.gpuRendering }
        view.bellStyle = .sound
        switch settings.cursorStyle {
        case .block: view.setCursorStyle(settings.cursorBlink ? .blinkBlock : .steadyBlock)
        case .bar: view.setCursorStyle(settings.cursorBlink ? .blinkBar : .steadyBar)
        case .underline: view.setCursorStyle(settings.cursorBlink ? .blinkUnderline : .steadyUnderline)
        }
        view.changeScrollback(settings.scrollbackLines)
    }

    func feed(_ data: Data, replay: Bool) {
        if replay {
            // A replay is the full recorded history, so start from a clean terminal.
            view.resetToInitialState()
            view.clearScrollback()
        }
        view.show([UInt8](data), old: replay)
        receivedOutput = true
        if replay {
            lastSent = nil
            syncSize()
        }
    }

    /// Makes the program in the session work with the size this pane really has.
    ///
    /// The terminal view tells us when its grid changes, but that single notification can be
    /// lost (it is dropped in some orders of events while a window is dragged), and then a
    /// full-screen program keeps drawing for the old width: its lines wrap and land on top of
    /// each other. So this does not rely on the notification. It compares the grid the view has
    /// now with the size the service says the session has, and is called on every layout, on
    /// every state update from the service and after a replay.
    func syncSize() {
        guard attached, view.window != nil, let model, let client = model.client else { return }
        let grid = view.terminalDimensions
        guard grid.cols >= 2, grid.rows >= 1 else { return }
        cols = grid.cols
        rows = grid.rows
        let runtime = model.snapshot.runtimes[sessionID]
        if let known = runtime?.cols, let knownRows = runtime?.rows {
            if known == grid.cols, knownRows == grid.rows { return }
        } else if let last = lastSent, last.cols == grid.cols, last.rows == grid.rows {
            return // A service that does not report sizes: once per size is all we can do.
        }
        // Already sent and the service has not caught up yet: look again shortly instead of repeating it.
        if let last = lastSent, last.cols == grid.cols, last.rows == grid.rows, Date().timeIntervalSince(last.at) < 0.5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.syncSize() }
            return
        }
        lastSent = (grid.cols, grid.rows, Date())
        client.send(.resize(sessionID, cols: grid.cols, rows: grid.rows))
    }

    /// Types text Splashdown supplies (a prompt, a todo, a search result) as a paste. A real ⌘V is not
    /// this: SwiftTerm's own `paste(_:)` handles that, with the same bracketing rules.
    ///
    /// When the program asked for bracketed paste (DECSET 2004) the text is wrapped, so multi-line text
    /// lands in its prompt. Otherwise it goes as typed, where every line break is a Return; text with
    /// line breaks then asks first. Returns false when nothing was sent.
    @discardableResult
    func paste(_ text: String) -> Bool {
        let clean = TerminalController.sanitizedPaste(text)
        guard !clean.isEmpty else { return false }
        // Before the session's history has arrived the local terminal knows none of its modes;
        // bracketing is then the safer guess (and what every shell Splashdown starts asks for).
        let bracketed = receivedOutput ? (view.terminalInputStateSnapshot()?.bracketedPasteMode ?? true) : true
        if bracketed {
            model?.sendText(sessionID, "\u{1b}[200~" + clean + "\u{1b}[201~")
            return true
        }
        let typed = clean.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if typed.contains("\r") {
            var lines = typed.split(separator: "\r", omittingEmptySubsequences: false)
            while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
            guard TerminalController.confirmUnbracketedPaste(lines: lines.count) else { return false }
        }
        model?.sendText(sessionID, typed)
        return true
    }

    /// How many times a multi-line paste into a program without bracketed paste was let through
    /// without asking, because the app runs under test. Tests read it through the automation state.
    static var unbracketedPastesConfirmed = 0

    static func confirmUnbracketedPaste(lines: Int) -> Bool {
        if AppDelegate.testMode {
            unbracketedPastesConfirmed += 1
            return true
        }
        let alert = NSAlert()
        alert.messageText = "Paste \(lines) line\(lines == 1 ? "" : "s")?"
        alert.informativeText = "This program doesn't support bracketed paste, so the \(lines) line\(lines == 1 ? "" : "s") will run one by one. Paste anyway?"
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Text without the control characters a program would act on: C0 controls other than tab and line
    /// breaks, DEL and the C1 range (U+0080–U+009F, which includes the one-character CSI). Without ESC
    /// the text also cannot end a bracketed paste early.
    /// What dropping files types. Nil when a name holds a control character (typed, it would be
    /// a key press) or one that the shell in Settings may read in a way not known here.
    nonisolated static func droppedText(_ paths: [String], shell: String) -> String? {
        guard !paths.contains(where: { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) else { return nil }
        let quoted = paths.compactMap { ShellQuote.quote($0, forShell: shell) }
        return quoted.count == paths.count ? quoted.joined(separator: " ") + " " : nil
    }

    nonisolated static func sanitizedPaste(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0a, 0x0d: scalars.append(scalar)
            case 0x00...0x1f, 0x7f...0x9f: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// The rows at the foot of the screen that hold Claude Code's prompt and what is under it, and how
    /// high a row is. Nil when no prompt is on screen.
    func promptArea() -> (rows: Int, rowHeight: CGFloat)? {
        let grid = view.terminalDimensions
        guard grid.rows >= 3, view.frame.height > 0 else { return nil }
        let text = view.visibleRowsText(0..<grid.rows)
        guard text.count == grid.rows, let rows = ClaudeScreen.promptRows(in: text) else { return nil }
        return (rows, view.frame.height / CGFloat(grid.rows))
    }

    func clear() {
        view.clearScrollback()
        model?.sendText(sessionID, "\u{0c}")
    }

    func find(_ text: String) {
        _ = view.findNext(text)
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols != cols || newRows != rows else { return }
        cols = newCols
        rows = newRows
        scheduleSizeReport()
    }

    /// Reports the size once layout has settled. A view that is not in a window
    /// yet still has its placeholder size, which must never reach the shell.
    private func scheduleSizeReport() {
        sizeReport?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.view.window != nil, self.cols > 0 else {
                if self.sizeRetries < 40 {
                    self.sizeRetries += 1
                    self.scheduleSizeReport()
                }
                return
            }
            self.sizeRetries = 0
            if self.attached {
                self.syncSize()
            } else {
                self.attachIfNeeded()
            }
        }
        sizeReport = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    /// Asks the service for the session's history and live output. Done once the
    /// pane knows its size, so the history is laid out at the right width.
    func attachIfNeeded() {
        guard !attached, view.window != nil, let client = model?.client else { return }
        let grid = view.terminalDimensions
        guard grid.cols >= 2, grid.rows >= 1, cols > 0 else { return }
        cols = grid.cols
        rows = grid.rows
        attached = true
        lastSent = (cols, rows, Date())
        client.send(.resize(sessionID, cols: cols, rows: rows))
        client.send(.attach(sessionID))
    }

    /// Called when the pane is put on screen or the connection comes back.
    func attachSoon() {
        scheduleSizeReport()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        model?.sendInput(sessionID, Data(data))
    }

    /// A link that is a file path opens the file it means in the session's folder.
    /// Every link still goes through the terminal view's safety check.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        request.openDefault(linkTarget(for: request.link))
    }

    /// What to open for a link from the terminal output. Nil opens the link as it is.
    func linkTarget(for link: String) -> String? {
        let runtime = model?.runtime(sessionID)
        // On another computer (ssh), a path is not a file on this Mac.
        guard !TerminalLinks.isRemote(shellDirectory: shellDirectory, foregroundProcess: runtime?.foregroundProcess ?? "") else { return nil }
        let folder = runtime?.cwd ?? model?.workspace.sessions.first { $0.id == sessionID }?.cwd
        return TerminalLinks.fileURL(for: link, directory: folder)?.absoluteString
    }

    func bell(source: TerminalView) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) { shellDirectory = directory }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Hosts a session's long-lived terminal view inside SwiftUI.
struct TerminalHost: NSViewRepresentable {
    let controller: TerminalController
    let padding: CGFloat
    let background: NSColor
    /// The height the terminal keeps when its pane shows only the foot of it (the compact view shows
    /// Claude Code's prompt and hides the output above). Nil: the terminal fills its pane.
    var fullHeight: CGFloat?

    final class Container: NSView {
        /// True while something is drawn on top of the panes (search, overview, a dialog, a menu).
        /// AppKit would otherwise hand clicks to the terminal underneath instead of what is on top.
        static var inputBlocked = false
        /// The terminal fills the pane (`top`), or keeps a height of its own with its foot in the pane (`fixed`).
        var top: NSLayoutConstraint?
        var fixed: NSLayoutConstraint?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            Container.inputBlocked ? nil : super.hitTest(point)
        }
    }

    func makeNSView(context: Context) -> Container {
        let container = Container()
        container.wantsLayer = true
        // A terminal taller than its pane shows only what is inside the pane.
        container.clipsToBounds = true
        container.layer?.masksToBounds = true
        // The newest pane showing a session owns its terminal view. While a layout is being
        // replaced (zoom, split) the old pane still exists for a moment and must not take it back.
        controller.hostContainer = container
        return container
    }

    func updateNSView(_ container: Container, context: Context) {
        container.layer?.backgroundColor = background.cgColor
        if controller.hostContainer == nil { controller.hostContainer = container }
        guard controller.hostContainer === container else { return }
        let view = controller.view
        if view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            // A height the pane it comes from gave it is the view's own constraint and would come along.
            NSLayoutConstraint.deactivate(view.constraints.filter { $0.firstItem === view && $0.firstAttribute == .height && $0.secondItem == nil })
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: padding),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -padding / 2),
            ])
            container.top = view.topAnchor.constraint(equalTo: container.topAnchor, constant: padding / 2)
            container.fixed = view.heightAnchor.constraint(equalToConstant: 100)
        }
        if let fullHeight {
            container.top?.isActive = false
            container.fixed?.constant = max(20, fullHeight - padding)
            container.fixed?.isActive = true
        } else {
            container.fixed?.isActive = false
            container.top?.isActive = true
        }
    }

    static func dismantleNSView(_ container: Container, coordinator: ()) {
        // Nothing to do: the terminal view belongs to its controller and moves to the next pane.
    }
}

/// Desktop notifications. Silent when the app is not running from a bundle.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var authorized = false
    private var requested = false
    weak var model: AppModel?

    var available: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
            && ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] != "1"
    }

    func post(title: String, body: String, sessionID: ID?, onlyWhenInactive: Bool, model: AppModel) {
        guard available else { return }
        if onlyWhenInactive && model.appIsActive { return }
        self.model = model
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let send = {
            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? AppVariant.current.name : title
            content.body = body
            content.sound = model.settings.notificationSound ? .default : nil
            if let sessionID { content.userInfo = ["session": sessionID] }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if authorized {
            send()
        } else if !requested {
            requested = true
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                DispatchQueue.main.async {
                    self.authorized = granted
                    if granted { send() }
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let session = response.notification.request.content.userInfo["session"] as? String
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            if let session { self.model?.select(session) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The sound was chosen when the notification was made (none unless notification-sound is on).
        notification.request.content.sound == nil ? [.banner] : [.banner, .sound]
    }
}
