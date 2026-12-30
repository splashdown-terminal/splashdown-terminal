import AppKit
import SplashdownCore
import SplashdownDaemonKit
import Carbon.HIToolbox
import SwiftUI

public enum SplashdownApplication {
    /// Entry point of the app.
    @MainActor
    public static func run() {
        dropInheritedSession()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(AppDelegate.testMode ? .accessory : .regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// Started from inside a session, the app would claim to be that session and the service would not
    /// let it show any terminal (see `LaunchEnvironment`). The service reads the environment a process
    /// was started with, so changing our own is not enough: start this program again, in the same
    /// process (same pid, so whatever started it still recognises it), without the session's variables.
    static func dropInheritedSession() {
        guard let cleaned = LaunchEnvironment.withoutSession(ProcessInfo.processInfo.environment),
              let executable = Bundle.main.executablePath else { return }
        let environment = cleaned.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(executable, CommandLine.unsafeArgv, environment)
        // Only reached when execve failed: carry on, the app at least shows why terminals stay empty.
        environment.forEach { free($0) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    /// UI tests run many copies at once: no Dock icon, no focus stealing, windows parked off screen.
    static let testMode = ProcessInfo.processInfo.environment["SPLASHDOWN_TEST_MODE"] == "1"
    private var runnerWatch: DispatchSourceProcess?
    /// Development: open behind everything else and leave the keyboard with whatever app has it.
    static let background = ProcessInfo.processInfo.environment["SPLASHDOWN_BACKGROUND"] == "1"
    /// The automation socket can type into panes and read screens, so naming a path is not enough
    /// on its own: it also takes test mode, an explicit `SPLASHDOWN_ALLOW_AUTOMATION=1` or a debug build.
    static let automationPath: String? = AutomationGate.path(ProcessInfo.processInfo.environment)
    let model = AppModel()
    var window: NSWindow!
    var settingsWindow: NSWindow?
    var monitors: [Any] = []
    var hotKey: GlobalHotKey?
    var automation: AutomationServer?
    var appearanceObservation: NSKeyValueObservation?
    var settingsObservation: Any?
    /// The Context menu, and where in it the list of contexts starts.
    var contextMenu: NSMenu?
    var agentMenu: NSMenu?
    var agentMenuFixedItems = 0
    var contextMenuFixedItems = 0
    /// Actions the menu bar being built already lists.
    var listedInMenu: Set<String> = []
    var keysObservation: Any?
    var keyboardGuard: Timer?
    private var lastShiftTap = Date.distantPast
    private var shiftAlone = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if AppDelegate.testMode {
            // Windows parked off screen are never composited; a window animation there waits forever.
            UserDefaults.standard.set(false, forKey: "NSAutomaticWindowAnimationsEnabled")
            // A test instance must never outlive the test run that started it: when the runner goes
            // away (finished, killed, crashed), this instance and its service end too.
            let runner = getppid()
            let watch = DispatchSource.makeProcessSource(identifier: runner, eventMask: .exit, queue: .main)
            watch.setEventHandler { [weak self] in
                self?.model.client?.send(.shutdown(killSessions: true))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
            }
            watch.resume()
            runnerWatch = watch
            if runner <= 1 { exit(0) }
        }
        buildMenu()
        buildWindow()
        model.openSettingsWindow = { [weak self] in self?.showSettings() }
        model.systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.model.systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                self.model.applySettingsToTerminals()
                self.applyWindowLook()
            }
        }
        settingsObservation = model.$settings.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.applyWindowLook()
                self?.updateHotKey()
            }
        }
        // A changed binding shows in the menus at once.
        keysObservation = model.$keys.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.buildMenu() }
        }
        model.watchConfig()
        AutomationRegistry.shared.enabled = AppDelegate.automationPath != nil
        installMonitors()
        updateHotKey()
        startKeyboardGuard()
        model.connect()
        if let path = AppDelegate.automationPath {
            automation = AutomationServer(path: path, model: model, delegate: self)
        }
        if !AppDelegate.testMode && !AppDelegate.background { NSApp.activate(ignoringOtherApps: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.setAppActive(true)
        model.reloadConfig()
        model.focusTerminal()
        startKeyboardGuard()
    }

    func applicationDidResignActive(_ notification: Notification) {
        model.setAppActive(false)
        // Nobody types into a window in the background; the check waking the app ten times a second
        // all day cost battery for nothing. Tests and background runs drive an inactive app.
        if !AppDelegate.testMode && !AppDelegate.background {
            keyboardGuard?.invalidate()
            keyboardGuard = nil
        }
    }

    func startKeyboardGuard() {
        guard keyboardGuard == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.keepKeyboardWhereTheWindowSaysItIs() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        keyboardGuard = timer
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.saveLibraryNow()
        // Sessions keep running in the background service; nothing to tear down.
        model.client?.flush()
    }

    // MARK: Windows

    func buildWindow() {
        window = (AppDelegate.testMode ? OffscreenWindow.self : NSWindow.self).init(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = AppVariant.current.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "main")
        window.toolbarStyle = .unifiedCompact
        window.toolbar?.showsBaselineSeparator = false
        window.minSize = NSSize(width: 780, height: 480)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingMode = .disallowed
        if AppDelegate.testMode { window.animationBehavior = .none }
        let host = NSHostingView(rootView: RootView(model: model).ignoresSafeArea())
        window.contentView = host
        model.mainWindow = window
        if AppDelegate.testMode {
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        } else {
            window.center()
            window.setFrameAutosaveName("SplashdownMainWindow")
        }
        applyWindowLook()
        if AppDelegate.background { window.orderBack(nil) } else { window.makeKeyAndOrderFront(nil) }
    }

    func applyWindowLook() {
        let theme = model.theme
        let appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window?.appearance = appearance
        settingsWindow?.appearance = appearance
        let translucent = model.settings.backgroundOpacity < 1
        window?.isOpaque = !translucent
        window?.backgroundColor = translucent ? .clear : NSColor(theme.background)
    }

    func showSettings() {
        if settingsWindow == nil {
            let w = (AppDelegate.testMode ? OffscreenWindow.self : NSWindow.self).init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = SettingsView.windowTitle
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            if AppDelegate.testMode { w.animationBehavior = .none }
            w.contentView = NSHostingView(rootView: SettingsView(model: model).environment(\.automationWindow, "settings").ignoresSafeArea())
            if AppDelegate.testMode {
                w.setFrameOrigin(NSPoint(x: -20_000, y: -18_000))
            } else {
                w.center()
                w.setFrameAutosaveName("SplashdownSettingsWindow")
            }
            settingsWindow = w
            applyWindowLook()
        }
        if AppDelegate.background { settingsWindow?.orderBack(nil) } else { settingsWindow?.makeKeyAndOrderFront(nil) }
        if !AppDelegate.testMode && !AppDelegate.background { NSApp.activate(ignoringOtherApps: true) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === window { model.focusTerminal() }
    }

    /// Self-healing for keyboard focus. Whatever raced with whatever: while a dialog or
    /// search is open no terminal has the keyboard, and otherwise the highlighted pane does.
    func keepKeyboardWhereTheWindowSaysItIs() {
        guard let window, window.isVisible else { return }
        let responder = window.firstResponder
        if model.showSearch || model.sheet != nil || model.showPrompts {
            if responder is SplashdownTerminalView { window.makeFirstResponder(nil) }
            return
        }
        guard let id = model.focusedSessionID, model.renamingSessionID == nil else { return }
        if responder === window || responder == nil {
            model.focusTerminal()
        } else if let terminal = responder as? SplashdownTerminalView, model.controllers[id]?.view !== terminal {
            model.focusTerminal()
        }
    }

    // MARK: Event monitors

    func installMonitors() {
        // Clicking a pane focuses its session.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] event in
            guard let self, event.window === self.window, let content = self.window.contentView else { return event }
            let hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
            var view = hit
            while let current = view {
                if let match = self.model.controllers.first(where: { $0.value.view === current }) {
                    self.model.focusPane(match.key)
                    break
                }
                view = current.superview
            }
            return event
        }) { monitors.append(monitor) }

        // Dialogs: Escape always cancels; Return confirms a yes/no dialog. Then the key bindings: a
        // key bound to an action is used up here, so it wins over the terminal, and a key bound to
        // nothing goes on to whatever has the keyboard.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self else { return event }
            if self.recordKey(event) { return nil }
            // Other windows (Settings, a file chooser) keep AppKit's own handling: their fields
            // first, then the menu bar, which shows the same bindings.
            guard event.window === self.window, NSApp.modalWindow == nil else { return event }
            // Whatever moved the keyboard since the last check, this key goes where the window says.
            self.keepKeyboardWhereTheWindowSaysItIs()
            let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            if self.model.dropdown != nil, event.keyCode == UInt16(kVK_Escape), plain {
                self.model.dropdown = nil
                return nil
            }
            // Prompt Manager: Escape first leaves the text being edited, then closes the manager.
            if self.model.sheet == nil, self.model.showPrompts, !self.model.showSearch, event.keyCode == UInt16(kVK_Escape), plain {
                if self.model.renamingPromptFolderID != nil {
                    self.model.renamingPromptFolderID = nil
                } else if self.window.firstResponder is NSText {
                    self.window.makeFirstResponder(nil)
                } else {
                    self.model.closePrompts()
                }
                return nil
            }
            guard let sheet = self.model.sheet else { return self.model.handleKey(event) ? nil : event }
            if event.keyCode == UInt16(kVK_Escape), plain {
                self.model.sheet = nil
                return nil
            }
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter), plain {
                switch sheet {
                case .confirmClose, .confirmDeleteContext:
                    self.model.confirmSheet()
                    return nil
                default:
                    break
                }
            }
            return self.model.handleKey(event) ? nil : event
        }) { monitors.append(monitor) }

        // Shift pressed twice, with nothing else in between, opens search.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: { [weak self] event in
            guard let self, self.model.settings.doubleShiftSearch else { return event }
            if event.type == .keyDown {
                self.shiftAlone = false
                self.lastShiftTap = .distantPast
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isShiftKey = event.keyCode == UInt16(kVK_Shift) || event.keyCode == UInt16(kVK_RightShift)
            if isShiftKey && flags == .shift {
                self.shiftAlone = true
            } else if isShiftKey && flags.isEmpty && self.shiftAlone {
                self.shiftAlone = false
                if Date().timeIntervalSince(self.lastShiftTap) < 0.35 {
                    self.lastShiftTap = .distantPast
                    if self.model.showSearch { self.model.closeSearch() } else { self.model.openSearch() }
                } else {
                    self.lastShiftTap = Date()
                }
            } else {
                self.shiftAlone = false
                self.lastShiftTap = .distantPast
            }
            return event
        }) { monitors.append(monitor) }
    }

    func updateHotKey() {
        if model.settings.showHideHotkey && !AppDelegate.testMode {
            if hotKey == nil {
                hotKey = GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey)) { [weak self] in self?.toggleVisibility() }
            }
        } else {
            hotKey = nil
        }
    }

    func toggleVisibility() {
        if NSApp.isActive && window.isVisible && window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            model.focusTerminal()
        }
    }

    // MARK: Menu

    @objc func selectContext(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { model.switchContext(id) }
    }

    @objc func quitAndStop(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Stop every session and quit?"
        alert.informativeText = "All shells, agents and services in every context will be ended. With a normal Quit they keep running in the background."
        alert.addButton(withTitle: "Stop All and Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.client?.send(.shutdown(killSessions: true))
        model.client?.flush()
        NSApp.terminate(nil)
    }

    // The menu bar is built in Keys.swift, from the action table.

    /// Called before the menu opens and before its shortcuts are looked up.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === contextMenu { listContexts(in: menu) }
        if menu === agentMenu { listAgents(in: menu) }
    }

    func submenu(_ menu: NSMenu, _ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        item.submenu = menu
        return item
    }
}

/// A window that may sit outside every screen (AppKit otherwise drags it back).
final class OffscreenWindow: NSWindow {
    /// The window that would be key if this background instance were the active app.
    /// Controls decide whether to accept keyboard focus by asking the window if it is key.
    static weak var current: OffscreenWindow?

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var isKeyWindow: Bool { OffscreenWindow.current === self }
    override var isMainWindow: Bool { OffscreenWindow.current === self }
    override var canBecomeKey: Bool { true }

    override func makeKey() {
        OffscreenWindow.current = self
        super.makeKey()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        OffscreenWindow.current = self
        super.makeKeyAndOrderFront(sender)
    }

    override func close() {
        if OffscreenWindow.current === self { OffscreenWindow.current = nil }
        super.close()
    }

    /// A key nothing takes makes AppKit play the system alert. Test copies are sent keys by the
    /// hundred and must never make a sound on the owner's Mac: counted instead (`soundsSilenced`).
    override func noResponder(for eventSelector: Selector) {
        TestSounds.silenced += 1
    }
}

/// Sounds a test copy of the app would have played, for tests to see (it plays none).
@MainActor enum TestSounds {
    static var silenced = 0
}

/// A system-wide keyboard shortcut (Carbon hot key; needs no special permission).
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private static var registry: [UInt32: GlobalHotKey] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        id = GlobalHotKey.nextID
        GlobalHotKey.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            if let target = GlobalHotKey.registry[hotKeyID.id] {
                DispatchQueue.main.async { target.action() }
            }
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4246_5254), id: id) // "BFRT"
        guard RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr else {
            if let handler { RemoveEventHandler(handler) }
            return nil
        }
        GlobalHotKey.registry[id] = self
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        GlobalHotKey.registry[id] = nil
    }
}

/// Decides whether the automation socket is opened.
enum AutomationGate {
    #if DEBUG
    static let debugBuild = true
    #else
    static let debugBuild = false
    #endif

    /// The socket path to listen on, or nil. `SPLASHDOWN_AUTOMATION` names it; outside a debug build
    /// it also takes `SPLASHDOWN_TEST_MODE=1` or `SPLASHDOWN_ALLOW_AUTOMATION=1`. Never with the user's own
    /// Splashdown folder: any program can start the app with these variables (`open --env`), and must not
    /// get a remote control for the real sessions that way. Tests and demos use a home of their own.
    static func path(_ env: [String: String], debugBuild: Bool = AutomationGate.debugBuild) -> String? {
        guard let path = env["SPLASHDOWN_AUTOMATION"], !path.isEmpty else { return nil }
        guard !SplashdownPaths(environment: env).isStandardHome else { return nil }
        if debugBuild || env["SPLASHDOWN_TEST_MODE"] == "1" || env["SPLASHDOWN_ALLOW_AUTOMATION"] == "1" { return path }
        return nil
    }
}

/// Lets tests look at and steer the running app over a local socket.
/// Only active when `SPLASHDOWN_AUTOMATION` names a socket path and `AppDelegate.automationPath` allows it.
@MainActor
final class AutomationServer {
    let model: AppModel
    weak var delegate: AppDelegate?
    var listenFD: Int32 = -1
    var source: DispatchSourceRead?

    init?(path: String, model: AppModel, delegate: AppDelegate) {
        self.model = model
        self.delegate = delegate
        guard let fd = UnixSocket.listen(path) else { return nil }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        self.source = source
    }

    func accept() {
        let fd = Darwin.accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        DispatchQueue.global().async {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                while let newline = buffer.firstIndex(of: 0x0a) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer = Data(buffer[(newline + 1)...])
                    let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
                    let semaphore = DispatchSemaphore(value: 0)
                    var response: [String: Any] = [:]
                    DispatchQueue.main.async {
                        self.handle(request) { result in
                            response = result
                            semaphore.signal()
                        }
                    }
                    // A command whose reply never comes must not hold this connection forever.
                    if semaphore.wait(timeout: .now() + 5) == .timedOut {
                        response = ["ok": false, "error": "timed out"]
                    }
                    var data = (try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])) ?? Data("{}".utf8)
                    data.append(0x0a)
                    _ = UnixSocket.writeAll(fd, data)
                }
            }
            close(fd)
        }
    }

    func handle(_ request: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        switch request["cmd"] as? String {
        case "state":
            reply(state())
        case "run":
            // "ok" says whether the name is one of the app's actions or commands (a misspelt one runs nothing).
            let id = request["id"] as? String ?? ""
            let known = KeyActions.byCommand[id] != nil || KeyActions.byName[KeyActions.canonical(id)] != nil
                || model.commands.contains { $0.id == id }
                || KeyActions.customAgentID(id).map { agent in model.agents.definitions.contains { $0.id == agent } } == true
            model.run(id)
            reply(["ok": known])
        case "select":
            if let name = request["name"] as? String, let session = model.workspace.sessions.first(where: { $0.name == name }) {
                model.select(session.id)
                reply(["ok": true])
            } else {
                reply(["ok": false])
            }
        case "screen":
            let id = (request["session"] as? String) ?? model.focusedSessionID ?? ""
            if let controller = model.controllers[id] {
                let grid = controller.view.terminalDimensions
                reply(["rows": controller.view.visibleRowsText(0..<max(1, grid.rows)), "cols": grid.cols, "rowCount": grid.rows])
            } else {
                reply(["rows": [String]()])
            }
        case "ptySize":
            // Tells the service a size directly, as if the pane's own report had gone wrong.
            if let id = request["session"] as? String, let cols = request["cols"] as? Int, let rows = request["rows"] as? Int {
                model.client?.send(.resize(id, cols: cols, rows: rows))
            }
            reply(["ok": true])
        case "daemonScreen":
            let id = (request["session"] as? String) ?? model.focusedSessionID ?? ""
            if let client = model.client {
                client.screenText(id, lines: 200) { reply(["rows": $0]) }
            } else {
                reply(["rows": [String]()])
            }
        case "settings":
            model.openSettings(SettingsTab(rawValue: request["tab"] as? String ?? "general") ?? .general)
            currentWindow = "settings"
            targetWindow()?.makeKey()

            reply(["ok": true, "window": delegate?.settingsWindow?.windowNumber ?? 0])
        case "closeSettings":
            delegate?.settingsWindow?.close()
            currentWindow = "main"
            delegate?.window.makeKey()
            reply(["ok": true])
        case "sheet":
            switch request["name"] as? String {
            case "context": model.sheet = .context(nil)
            case "editContext": model.sheet = .context(model.workspace.activeContextID)
            case "editSession": if let id = request["session"] as? String { model.sheet = .editSession(id) }
            case "service": model.sheet = .newSession(.service, nil)
            default: model.sheet = nil
            }
            reply(["ok": true])
        case "search":
            if let category = SearchCategory(rawValue: request["category"] as? String ?? "all") { model.openSearch(category) }
            reply(["ok": true])
        case "resize":
            // The window the test is working in: the main one, or Settings after `settings`.
            if let w = request["width"] as? Double, let h = request["height"] as? Double, let window = targetWindow() ?? delegate?.window {
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - h, width: w, height: h), display: true)
            }
            reply(["ok": true])
        case "key":
            sendKey(request["key"] as? String ?? "", mods: request["mods"] as? [String] ?? [])
            reply(["ok": true])
        case "type":
            for ch in request["text"] as? String ?? "" { sendKey(String(ch), mods: []) }
            reply(["ok": true])
        case "speak":
            // What a test "says": a phrase still being heard, or ("end": true) one that is over; "fail" stops listening.
            guard let engine = model.speech as? ScriptedSpeechEngine else {
                reply(["ok": false])
                return
            }
            if let missing = request["missing"] as? [String] {
                // Languages this "Mac" has not installed for dictation.
                engine.missing = Set(missing)
                model.objectWillChange.send()
                reply(["ok": true])
                return
            }
            guard engine.isListening else {
                reply(["ok": false])
                return
            }
            if let message = request["fail"] as? String {
                engine.say(.failed(message))
            } else {
                let text = request["text"] as? String ?? ""
                engine.say(request["end"] as? Bool == true ? .phraseEnded(text) : .hearing(text))
            }
            reply(["ok": true])
        case "doubleShift":
            for _ in 0..<2 {
                sendFlags(.shift, keyCode: UInt16(kVK_Shift))
                sendFlags([], keyCode: UInt16(kVK_Shift))
            }
            reply(["ok": true])
        case "click":
            if let x = request["x"] as? Double, let y = request["y"] as? Double { click(x: x, y: y, count: request["count"] as? Int ?? 1) }
            reply(["ok": true])
        case "drag":
            // Presses at one point and lets go at another (`toX`, and `toY` for up and down), with one
            // move half way, or `steps` moves along the way as a hand makes them.
            if let x = request["x"] as? Double, let y = request["y"] as? Double, let window = targetWindow() {
                let toX = request["toX"] as? Double ?? x, toY = request["toY"] as? Double ?? y
                let height = Double(window.contentView?.frame.height ?? window.frame.height)
                func event(_ type: NSEvent.EventType, _ fraction: Double) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: x + (toX - x) * fraction, y: height - (y + (toY - y) * fraction)),
                                       modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                let steps = request["steps"] as? Int ?? 0
                for fraction in steps > 0 ? (1...steps).map({ Double($0) / Double(steps) }) : [0.5] {
                    if let move = event(.leftMouseDragged, fraction) { NSApp.postEvent(move, atStart: false) }
                }
                if let up = event(.leftMouseUp, 1) { NSApp.postEvent(up, atStart: false) }
                if let down = event(.leftMouseDown, 0) { NSApp.sendEvent(down) }
            }
            reply(["ok": true])
        case "quit":
            reply(["ok": true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NSApp.terminate(nil) }
        case "linkTarget":
            // What a click on a link in a session's terminal would open ("" = the link as it is).
            guard let id = (request["session"] as? String).flatMap({ name in model.workspace.sessions.first { $0.name == name }?.id }) else {
                reply(["ok": false])
                return
            }
            reply(["ok": true, "target": model.controller(for: id).linkTarget(for: request["link"] as? String ?? "") ?? ""])
        case "focusedText":
            // Text of whichever text field has keyboard focus (to check where typing lands).
            let responder = targetWindow()?.firstResponder
            reply(["text": (responder as? NSText)?.string ?? "", "selection": (responder as? NSText).map { [$0.selectedRange.location, $0.selectedRange.length] } ?? [],
                   "isTerminal": responder is SplashdownTerminalView, "isTextField": responder is NSText,
                   "class": responder.map { String(describing: type(of: $0)) } ?? "nil", "isWindow": responder === targetWindow()])
        case "searchResults":
            // What Search Everything would list for a query (same ranking code as the palette).
            let category = SearchCategory(rawValue: request["category"] as? String ?? "all") ?? .all
            model.prompts = PromptHistory.merged([PromptHistory.loadOwn(model.paths.promptsFile),
                                                  PromptHistory.loadClaude(URL(fileURLWithPath: NSHomeDirectory() + "/.claude/history.jsonl")),
                                                  PromptHistory.loadCodex(URL(fileURLWithPath: NSHomeDirectory() + "/.codex/history.jsonl"))])
            let results = SearchEngine.search(request["query"] as? String ?? "", in: model.searchItems(), category: category, limit: 20)
            reply(["results": results.map { ["title": $0.item.title, "subtitle": $0.item.subtitle, "category": $0.item.category.rawValue] }])
        case "layout":
            // Arranges panes by session name: a name, or ["h"|"v", first, second, ratio?]. For demos and tests.
            func build(_ value: Any) -> PaneLayout? {
                if let name = value as? String {
                    return model.workspace.sessions(in: model.activeContext?.id ?? "").first { $0.name == name }.map { .leaf($0.id) }
                }
                guard let parts = value as? [Any], parts.count >= 3, let axis = parts[0] as? String,
                      let first = build(parts[1]), let second = build(parts[2]) else { return nil }
                return .split(axis: axis == "v" ? .vertical : .horizontal, ratio: parts.count > 3 ? (parts[3] as? Double ?? 0.5) : 0.5,
                              first: first, second: second)
            }
            if var context = model.activeContext, let layout = build(request["tree"] as Any) {
                context.layout = layout
                let focus = request["focus"] as? String
                context.focusedSessionID = model.workspace.sessions(in: context.id).first { $0.name == focus }?.id ?? layout.sessionIDs.first
                model.putContext(context)
                // Panes arranged here are meant to be seen.
                if layout.sessionIDs.count > 1 { model.showSplits() }
                model.focusTerminal()
                reply(["ok": true])
            } else {
                reply(["ok": false])
            }
        case "seed":
            // Fills aliases, variables and todos in one go. For demos.
            if let aliases = request["aliases"] as? [[String]] {
                model.setAliases(aliases.filter { $0.count >= 2 }.map { AliasEntry(name: $0[0], value: $0[1]) })
            }
            if let env = request["env"] as? [[String]] {
                model.setEnv(env.filter { $0.count >= 2 }.map { item in
                    let context = item.count > 2 ? model.workspace.contexts.first { $0.name == item[2] }?.id : nil
                    return EnvEntry(name: item[0], value: item[1], contextID: context, secret: AliasEnvFile.looksSecret(item[0]))
                })
            }
            for item in request["secrets"] as? [[String]] ?? [] where item.count >= 2 {
                let context = item.count > 2 ? model.workspace.contexts.first { $0.name == item[2] }?.id : nil
                model.addSecret(name: item[0], value: item[1], contextID: context)
            }
            for todo in request["todos"] as? [String] ?? [] { model.addTodo(todo) }
            // Prompts as [title, text, folder path]; folders in the path are created as needed.
            for item in request["prompts"] as? [[String]] ?? [] where item.count >= 2 {
                var parent: ID?
                for name in (item.count > 2 ? item[2] : "").split(separator: "/").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
                    parent = model.library.children(of: parent).first { $0.name == name }?.id ?? model.addPromptFolder(name: name, parent: parent).id
                }
                model.addPrompt(title: item[0], body: item[1], folderID: parent)
            }
            reply(["ok": true])
        case "sessionDrop":
            // What dropping a session on a pane does in Multi (drags cannot be synthesised):
            // {"session": name, "onto": name, "edge": left|right|top|bottom|center}.
            let sessions = model.workspace.sessions(in: model.activeContext?.id ?? "")
            func named(_ name: Any?) -> SessionSpec? { sessions.first { $0.name == name as? String } }
            if let session = named(request["session"]), let onto = named(request["onto"]),
               let edge = PaneEdge(rawValue: request["edge"] as? String ?? "") {
                reply(["ok": model.placeSession(session.id, at: edge, of: onto.id)])
            } else {
                reply(["ok": false])
            }
        case "sessionDrag":
            // Starts or ends the marker a drag of a session sets, to see the drop zones: {"session": name} or {}.
            if let id = model.workspace.sessions.first(where: { $0.name == request["session"] as? String })?.id {
                model.draggingSessionID = id
            } else {
                model.endSessionDrag()
            }
            reply(["ok": true])
        case "promptDrop":
            // What dropping a prompt on a session in the sidebar does (drags cannot be synthesised).
            let prompt = model.library.live.first { $0.displayTitle == request["prompt"] as? String }
            let session = model.workspace.sessions.first { $0.name == request["session"] as? String }
            if let prompt, let session {
                // `text` stands in for what the drop carried; leaving it out means the prompt's own text.
                model.draggingPromptID = prompt.id
                let typed = model.dropPrompt(on: session.id, payload: request["text"] as? String ?? prompt.body,
                                             submit: request["submit"] as? Bool ?? false)
                reply(["ok": typed, "dragging": model.draggingPromptID != nil])
            } else {
                reply(["ok": false])
            }
        case "promptEdit":
            // What typing in the editor does to the prompt's text.
            if let prompt = model.library.live.first(where: { $0.displayTitle == request["prompt"] as? String }),
               let body = request["body"] as? String {
                model.editPrompt(prompt.id, body: body)
                reply(["ok": true])
            } else {
                reply(["ok": false])
            }
        case "promptMove":
            // What dropping a prompt or a folder on a folder does.
            let target = model.library.folders.first { $0.name == request["folder"] as? String }
            if let name = request["prompt"] as? String, let prompt = model.library.live.first(where: { $0.displayTitle == name }) {
                model.draggingPromptID = prompt.id
            } else if let name = request["moveFolder"] as? String, let folder = model.library.folders.first(where: { $0.name == name }) {
                model.draggingPromptFolderID = folder.id
            }
            reply(["ok": model.dropOnPromptFolder(target?.id)])
        case "ids":
            // `ids` are the centres (what a click needs); `frames` the whole rectangles with their window,
            // and `windows` each open window's size in points, for cropping a snapshot to one control.
            let frames = AutomationRegistry.shared.frames
            var windows: [String: [Double]] = [:]
            for name in ["main", "settings"] {
                if let content = targetWindow(name)?.contentView, targetWindow(name)?.isVisible == true {
                    windows[name] = [Double(content.frame.width), Double(content.frame.height)]
                }
            }
            reply(["ids": frames.mapValues { [Double($0.frame.midX), Double($0.frame.midY)] },
                   "frames": frames.mapValues { ["frame": [Double($0.frame.minX), Double($0.frame.minY), Double($0.frame.width), Double($0.frame.height)],
                                                 "window": $0.window] as [String: Any] },
                   "windows": windows])
        case "tree":
            // What a window shows, as text (see `UITree`). "window": main (the default) or settings.
            let name = request["window"] as? String ?? currentWindow
            guard let window = targetWindow(name), window.isVisible, let content = window.contentView else {
                reply(["ok": false])
                return
            }
            let named = AutomationRegistry.shared.frames.filter { $0.value.window == name }.mapValues(\.frame)
            let size = [Double(content.frame.width), Double(content.frame.height)]
            UITree.read(window, named: named) { reply(["ok": true, "window": name, "size": size, "nodes": $0]) }
        case "window":
            currentWindow = request["name"] as? String ?? "main"
            targetWindow()?.makeKey()
            reply(["ok": true])
        case "gpuCheck":
            // Renders a known screen through SwiftTerm's Metal pipeline off screen and reads the pixels back:
            // proof that the GPU path really draws here, which a screenshot can't give without Screen Recording.
            let result = SplashdownTerminalView.compareMetalSurfaces()
            reply(["ok": result.matches, "drawnPixels": result.nonUniformPixels, "reason": result.unavailableReason ?? ""])
        case "front":
            // On screen above other apps without taking the keyboard, so it is really drawn (benchmarks).
            targetWindow()?.orderFrontRegardless()
            reply(["ok": true])
        case "press":
            reply(["ok": press(identifier: request["id"] as? String ?? "")])
        case "hit":
            // Which view a click on a named control would reach (to find what is covering it).
            if let entry = AutomationRegistry.shared.frames[request["id"] as? String ?? ""], let window = targetWindow(entry.window),
               let content = window.contentView {
                let point = NSPoint(x: entry.frame.midX, y: content.frame.height - entry.frame.midY)
                var chain: [String] = []
                var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
                while let current = view {
                    chain.append(String(describing: type(of: current)))
                    view = current.superview
                }
                reply(["views": chain])
            } else {
                reply(["views": [String]()])
            }
        case "snapshot":
            // The window drawn by the app itself, for looking at the UI without Screen Recording permission.
            // "window" (main or settings) picks one without moving the keyboard there; the default is the current one.
            guard let path = request["path"] as? String, let view = targetWindow(request["window"] as? String)?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                reply(["ok": false])
                return
            }
            // Terminals drawn with Metal are switched to Core Graphics for the capture: cacheDisplay can't read a Metal layer.
            let terminals = model.controllers.values.map(\.view).filter { $0.window === view.window && !$0.isHiddenOrHasHiddenAncestor }
            // What `cacheDisplay` gives for a terminal cannot be used: the window and the terminal paint
            // their backgrounds in their layers, which it does not draw, and the terminal's text comes
            // out missing or misplaced. So each terminal is cut out of the window's picture, and the
            // picture is laid over the backgrounds and the terminals' text, drawn here one by one.
            let scale = view.bounds.width > 0 ? CGFloat(bitmap.pixelsWide) / view.bounds.width : 1
            var texts: [(rect: CGRect, color: NSColor, image: CGImage?)] = []
            func capture(_ rest: ArraySlice<SplashdownTerminalView>) {
                guard let first = rest.first else {
                    let holes = terminals.compactMap { terminal -> SnapshotHole? in
                        guard let parent = terminal.superview else { return nil }
                        let hole = SnapshotHole(frame: terminal.frame)
                        parent.addSubview(hole, positioned: .above, relativeTo: terminal)
                        return hole
                    }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    holes.forEach { $0.removeFromSuperview() }
                    for terminal in terminals {
                        var rect = terminal.convert(terminal.bounds, to: view)
                        if view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
                        texts.append((rect, terminal.nativeBackgroundColor, terminal.textImage(scale: scale)))
                    }
                    return
                }
                first.withCPURendering { capture(rest.dropFirst()) }
            }
            capture(terminals[...])
            var picture = bitmap
            if let image = bitmap.cgImage,
               let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide, pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
               let context = NSGraphicsContext(bitmapImageRep: canvas)?.cgContext, view.bounds.width > 0 {
                context.scaleBy(x: scale, y: scale)
                context.setFillColor((view.window?.backgroundColor ?? .black).usingColorSpace(.sRGB)?.cgColor ?? .black)
                context.fill(view.bounds)
                for text in texts {
                    context.setFillColor(text.color.usingColorSpace(.sRGB)?.cgColor ?? .black)
                    context.fill(text.rect)
                    if let image = text.image { context.draw(image, in: text.rect) }
                }
                context.draw(image, in: view.bounds)
                canvas.size = bitmap.size
                picture = canvas
            }
            let written = (try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
            reply(["ok": written])
        default:
            reply(["error": "unknown command"])
        }
    }

    // MARK: Synthetic input (dispatched through AppKit exactly like hardware events)

    /// The window synthetic input goes to. Explicit, because the app is usually not frontmost during tests.
    var currentWindow = "main"

    func targetWindow(_ name: String? = nil) -> NSWindow? {
        switch name ?? currentWindow {
        case "settings": return delegate?.settingsWindow
        default: return delegate?.window
        }
    }

    static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
        "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "return": kVK_Return, "\r": kVK_Return, "\n": kVK_Return, "tab": kVK_Tab, "\t": kVK_Tab, "space": kVK_Space, " ": kVK_Space,
        "escape": kVK_Escape, "delete": kVK_Delete, "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "`": kVK_ANSI_Grave, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
    ]

    static let special: [String: String] = [
        "return": "\r", "tab": "\t", "space": " ", "escape": "\u{1b}", "delete": "\u{7f}",
        "left": String(UnicodeScalar(NSLeftArrowFunctionKey)!), "right": String(UnicodeScalar(NSRightArrowFunctionKey)!),
        "up": String(UnicodeScalar(NSUpArrowFunctionKey)!), "down": String(UnicodeScalar(NSDownArrowFunctionKey)!),
    ]

    func sendKey(_ key: String, mods: [String]) {
        guard let window = targetWindow() else { return }
        var flags: NSEvent.ModifierFlags = []
        if mods.contains("cmd") { flags.insert(.command) }
        if mods.contains("shift") { flags.insert(.shift) }
        if mods.contains("ctrl") { flags.insert(.control) }
        if mods.contains("opt") { flags.insert(.option) }
        let plain = AutomationServer.special[key] ?? key
        if ["left", "right", "up", "down"].contains(key) { flags.insert([.function, .numericPad]) }
        var characters = plain
        if flags.contains(.control), let scalar = plain.lowercased().unicodeScalars.first, scalar.value >= 0x61, scalar.value <= 0x7a {
            characters = String(UnicodeScalar(scalar.value - 0x60)!)
        } else if flags.contains(.shift), plain.count == 1, plain.first!.isLetter {
            characters = plain.uppercased()
        }
        if plain.count == 1, plain.first!.isUppercase, plain.first!.isLetter { flags.insert(.shift) }
        // A real keyboard reports Shift-Tab as the back-tab character.
        var ignoring = flags.contains(.shift) ? plain.uppercased() : plain.lowercased()
        if key == "tab", flags.contains(.shift) {
            characters = "\u{19}"
            ignoring = "\u{19}"
        }
        let code = UInt16(AutomationServer.keyCodes[key.lowercased()] ?? 0)
        // The text-input context is deliberately not activated by hand here. A background test
        // instance never becomes key, so AppKit never activates it, and the key events below
        // reach the first responder all the same. Activating it before each key press made the
        // system's cursor service (CursorUIViewService) set up a drawing context every time; a
        // full test run left that service spinning on several cores, and WindowServer with it,
        // for minutes after the tests had finished.
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
    }

    func sendFlags(_ flags: NSEvent.ModifierFlags, keyCode: UInt16) {
        guard let window = targetWindow(), let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode) else { return }
        NSApp.sendEvent(event)
    }

    /// Clicks at a point given in window coordinates measured from the top-left corner.
    func click(x: Double, y: Double, count: Int, window name: String? = nil) {
        guard let window = targetWindow(name) else { return }
        // SwiftUI's global space starts at the top of the content view, which fills the window.
        let point = NSPoint(x: x, y: Double(window.contentView?.frame.height ?? window.frame.height) - y)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
        }
        // Controls such as text fields track the mouse in their own event loop until the
        // button is released, so the release must already be waiting in the queue.
        if let up = event(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
        if let down = event(.leftMouseDown) { NSApp.sendEvent(down) }
    }

    /// Clicks the centre of a control named with `autoID`.
    func press(identifier: String) -> Bool {
        guard let entry = AutomationRegistry.shared.frames[identifier] else { return false }
        if currentWindow != entry.window {
            currentWindow = entry.window
            targetWindow()?.makeKey()
        }
        click(x: Double(entry.frame.midX), y: Double(entry.frame.midY), count: 1, window: entry.window)
        return true
    }

    func state() -> [String: Any] {
        let ws = model.workspace
        let sessions: [[String: Any]] = ws.sessions.map { session in
            let rt = model.runtime(session.id)
            return [
                "id": session.id, "name": session.name, "kind": session.kind.rawValue, "context": session.contextID,
                "runState": rt?.runState.rawValue ?? "", "agentState": rt?.agentState.rawValue ?? "",
                "cwd": rt?.cwd ?? "", "branch": rt?.gitBranch ?? "", "ahead": rt?.gitAhead ?? 0, "behind": rt?.gitBehind ?? 0,
                "agentMessage": rt?.agentMessage ?? "", "lastCommand": rt?.lastCommand ?? "",
                "gpu": model.controllers[session.id]?.view.isUsingMetalRenderer ?? false,
                "exitCode": rt?.exitCode ?? -1, "portOpen": rt?.portOpen ?? false, "unread": rt?.unread ?? false,
                "subtitle": SessionRow.subtitle(session, rt),
                "claude": StatusDot.isClaude(rt, spec: session),
                "agent": StatusDot.agent(rt, spec: session)?.rawValue ?? "",
                "agentName": StatusDot.agent(rt, spec: session).map(model.agents.name(of:)) ?? "",
                "activity": SessionActivity(rt).rawValue,
                "mode": rt?.agentMode?.rawValue ?? "",
                "elapsed": Elapsed.label(for: rt) ?? "",
                "agentSessionID": rt?.agentSessionID ?? "",
                "tokens": rt?.usage?.total ?? 0,
                "weekPercent": rt?.usage?.weekPercent ?? -1,
                "projectIcon": model.projectIconPaths[model.folder(of: session) ?? ""] ?? "",
                "projectLanguage": model.projectLanguages[model.folder(of: session) ?? ""]?.rawValue ?? "",
            ]
        }
        let window = delegate?.window
        return [
            "connected": model.connection == .connected,
            "soundsSilenced": TestSounds.silenced,
            "serviceRefusal": model.serviceRefusal ?? "",
            "launchedWithSessionID": ProcessInfo.processInfo.environment["SPLASHDOWN_SESSION_ID"] != nil,
            "agents": model.agents.definitions.map { ["id": $0.id, "name": $0.name, "command": $0.command, "builtIn": $0.builtIn, "resume": $0.resume] as [String: Any] },
            "agentMenu": { () -> [String] in
                guard let menu = delegate?.agentMenu else { return [] }
                delegate?.menuNeedsUpdate(menu)
                return menu.items.map(\.title)
            }(),
            "contexts": ws.contexts.map { ["id": $0.id, "name": $0.name] },
            "activeContext": ws.activeContext?.name ?? "",
            "menus": NSApp.mainMenu?.items.map(\.title) ?? [],
            "contextMenu": { () -> [String] in
                guard let menu = delegate?.contextMenu else { return [] }
                delegate?.menuNeedsUpdate(menu)
                return menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : ($0.state == .on ? "✓ " : "") + $0.title }
            }(),
            "activeContextID": ws.activeContext?.id ?? "",
            "sessions": sessions,
            "focused": model.focusedSessionID ?? "",
            "focusedName": model.focusedSession?.name ?? "",
            "panes": ws.activeContext?.layout?.sessionIDs ?? [],
            "layoutMode": model.layoutMode.rawValue,
            "layoutRatios": ws.activeContext?.layout?.ratios ?? [],
            "layoutTree": ws.activeContext?.layout?.describe { id in ws.session(id)?.name ?? id } ?? "",
            "draggingSession": model.draggingSessionID.flatMap { ws.session($0)?.name } ?? "",
            "panel": model.panel?.rawValue ?? "",
            "improveStage": model.improveStage.rawValue,
            "improveCards": model.improve.suggestions.map(\.title),
            "improveWhy": model.improve.suggestions.map(\.why),
            "improveIdeas": model.improve.ideas.map(\.title),
            "improveResults": model.improve.results.map { "\($0.state.rawValue): \($0.title) — \($0.text)" },
            "improveAsking": model.improve.asking,
            "improveConsent": model.improve.consent ?? "",
            "improveNote": model.improve.claudeNote ?? "",
            "openedURL": model.openedURL ?? "",
            "improveSteps": model.improveProgress.steps.map { "\($0.have)/\($0.need) \($0.name)" },
            "showSearch": model.showSearch,
            "searchCategory": model.searchCategory.rawValue,
            "searchTitles": model.showSearch ? model.visibleSearchTitles : [],
            "showOverview": model.showOverview,
            "sidebar": model.sidebarVisible,
            "sheet": model.sheet?.id ?? "",
            "dropdown": model.dropdown?.rawValue ?? "",
            "zoomed": model.zoomed,
            "toast": model.toast ?? "",
            "theme": model.theme.name,
            "fontSize": model.settings.fontSize,
            "actions": model.snapshot.sortedActions.map { ["kind": $0.kind.rawValue, "title": $0.title, "detail": $0.detail, "session": $0.sessionID, "options": $0.options.map(\.label)] },
            "todos": ws.todos.map { ["title": $0.title, "done": $0.done] },
            "showPrompts": model.showPrompts,
            "dictation": model.dictation.map { state -> [String: Any] in
                var target = "", phase = "", problem = ""
                switch state.target {
                case .session(let id): target = "session:" + (model.workspace.session(id)?.name ?? "")
                case .prompt(let id): target = "prompt:" + (model.library.prompt(id)?.displayTitle ?? "")
                }
                switch state.phase {
                case .starting: phase = "starting"
                case .listening: phase = "listening"
                case .paused: phase = "paused"
                case .failed(let message): phase = "failed"; problem = message
                }
                return ["target": target, "phase": phase, "problem": problem, "text": state.transcript.text, "languages": model.dictationLanguages,
                        "language": (model.speech as? ScriptedSpeechEngine)?.language ?? model.dictationLanguage]
            } ?? [:],
            "promptScope": model.promptScope.key,
            "promptQuery": model.promptQuery,
            "selectedPrompt": model.selectedPrompt?.displayTitle ?? "",
            "promptList": model.showPrompts ? model.visiblePrompts.map(\.displayTitle) : [],
            "prompts": model.library.prompts.map { ["title": $0.displayTitle, "body": $0.body, "folder": model.library.path(of: $0.folderID),
                                                    "uses": $0.useCount, "deleted": $0.deletedAt != nil,
                                                    "sent": $0.lastUse?.long() ?? "", "sentShort": $0.lastUse?.short() ?? ""] },
            "promptFolders": model.library.rows().map { ["name": $0.folder.name, "depth": $0.depth, "path": model.library.path(of: $0.folder.id)] },
            "renamingPromptFolder": model.renamingPromptFolderID != nil,
            "promptFooter": model.library.footer,
            "promptFooterOn": model.library.footerOn,
            "clipboard": NSPasteboard.general.string(forType: .string) ?? "",
            "aliases": ws.aliases.map { ["name": $0.name, "value": $0.value, "context": $0.contextID ?? ""] },
            "zshrcAliases": model.snapshot.zshrc.aliases.map { ["name": $0.name, "value": $0.value] },
            "zshrcEnv": model.snapshot.zshrc.env.map { ["name": $0.name, "value": $0.value] },
            "env": ws.env.map { ["name": $0.name, "value": $0.value, "context": $0.contextID ?? ""] },
            // Names only: secret values never leave the Keychain for the automation socket.
            "secrets": ws.secrets.map { ["name": $0.name, "stored": $0.hasValue, "enabled": $0.enabled, "context": $0.contextID ?? ""] },
            "secretsProblem": model.snapshot.secretsProblem ?? "",
            "arrange": model.settings.sidebarArrange.rawValue,
            "statusBar": model.focusedSessionID.flatMap { id -> [String: Any]? in
                guard model.showsStatusBar(id) else { return nil }
                let o = model.outlook(for: id)
                return ["state": o.state, "prompt": o.prompt ?? "", "detail": o.detail ?? "", "git": o.git ?? "",
                        "steps": o.steps.map(\.title), "primary": o.steps.filter(\.primary).map(\.title), "allDone": o.allDone]
            } ?? [:],
            "openedDocument": model.openedDocument ?? "",
            "compact": model.focusedSessionID.map { id -> [String: Any] in
                let follower = model.conversation(for: id)
                return ["setting": model.settings.agentCompactView, "available": model.canShowCompact(id),
                        "showing": model.compactPath(id) != nil && !follower.turns.isEmpty,
                        "share": model.compactTerminalShare ?? 0,
                        "promptRows": model.controller(for: id).promptRowsShown ?? 0,
                        "turns": follower.turns.map { ["opening": $0.opening.rawValue, "prompt": $0.prompt, "summary": $0.summary ?? "",
                                                       "answer": $0.answer.joined(separator: "\n\n"),
                                                       "highlights": $0.highlights.count] as [String: Any] }]
            } ?? [:],
            "sidebarWidth": Double(model.sidebarWidth),
            "panelWidth": Double(model.panelWidth),
            "repos": model.repos.map { ["name": $0.name, "branch": $0.branch ?? "", "changed": $0.changed, "ahead": $0.ahead,
                                        "behind": $0.behind, "conflicts": $0.hasConflicts] as [String: Any] },
            "repoFocus": model.focusedRepo?.name ?? "",
            "repoChanges": model.focusedRepo?.changesLine ?? "",
            "repoMain": model.focusedRepo?.mainBranch ?? "",
            "repoTasks": model.focusedRepo.map { repo in RepoTask.allCases.filter { $0 != .mergeToMain || repo.canMergeToMain }
                .map { "\($0.rawValue):\($0.enabled(for: repo) && !model.repoBusy.contains(repo.root))" } } ?? [],
            "repoError": model.focusedRepo.flatMap { model.repoErrors[$0.root] } ?? "",
            "repoQuestion": model.focusedRepo.flatMap { model.gitQuestion($0)?.settings.map(\.line) } ?? [],
            "repoBusy": !model.repoBusy.isEmpty,
            "repoResult": model.lastRepoResult,
            "repoActions": Dictionary(model.repos.compactMap { repo in model.repoActions[repo.root].map { (repo.name, $0.title) } },
                                  uniquingKeysWith: { first, _ in first }),
            // The two lines the Git section draws: what builds now, and how the last run ended and why.
            "repoActionsNow": Dictionary(model.repos.compactMap { repo in model.repoActions[repo.root].map { (repo.name, $0.currentTitle ?? "") } },
                                     uniquingKeysWith: { first, _ in first }),
            "repoActionsLast": Dictionary(model.repos.compactMap { repo in model.repoActions[repo.root].map { (repo.name, $0.lastTitle ?? "") } },
                                      uniquingKeysWith: { first, _ in first }),
            "tooltips": ["on": TooltipPrefs.shared.enabled, "detailed": TooltipPrefs.shared.detailed,
                         "delay": TooltipDelayControl.current.map { Int(($0 * 1000).rounded()) } ?? -1,
                         "systemDelay": TooltipDelayControl.systemMilliseconds] as [String: Any],
            // What each sidebar row last drew: its name, "*" when drawn as selected, and its ⌘ number.
            "sidebarDrawn": ws.activeContext.map { model.orderedSessions(in: $0.id).map { session -> String in
                let drawn = AutomationRegistry.shared.drawn[session.id] ?? [:]
                return session.name + (drawn["selected"] == "true" ? "*" : "") + " " + (drawn["number"] ?? "?")
            } } ?? [],
            "sidebarDraws": AutomationRegistry.shared.draws,
            "sidebarOrder": ws.activeContext.map { model.orderedSessions(in: $0.id).map(\.name) } ?? [],
            "folders": ws.activeContext.map { model.folderGroups(in: $0.id).map { ["label": $0.label, "depth": $0.depth, "count": $0.ids.count] } } ?? [],
            "planFiveHour": model.snapshot.plan?.fiveHour?.usedPercent ?? -1,
            "planSevenDay": model.snapshot.plan?.sevenDay?.usedPercent ?? -1,
            "topTokenSessions": model.sessionsByUsage().prefix(5).map { $0.session.name },
            "windowNumber": window?.windowNumber ?? 0,
            "settingsWindow": delegate?.settingsWindow?.isVisible == true ? (delegate?.settingsWindow?.windowNumber ?? 0) : 0,
            "settingsTab": model.settingsTab.rawValue,
            "shortcuts": Dictionary(KeyActions.all.map { ($0.name, model.keys.triggers(for: $0.name).map(\.display).joined(separator: " ")) }, uniquingKeysWith: { first, _ in first }),
            "menuShortcuts": delegate?.menuShortcuts() ?? [:],
            "configProblems": model.configProblems.map { "line \($0.line): \($0.message)" },
            "actionsWithoutHandler": AppModel.actionsWithoutHandler,
            "recordingKey": model.keyRecorder != nil,
            "ghosttySkipped": model.lastGhosttySkipped,
            "frame": [Double(window?.frame.minX ?? 0), Double(window?.frame.minY ?? 0), Double(window?.frame.width ?? 0), Double(window?.frame.height ?? 0)],
            "firstResponderIsTerminal": window?.firstResponder is SplashdownTerminalView,
            "typingInTextField": window?.firstResponder is NSText,
            "keyboardSession": model.controllers.first(where: { $0.value.view === window?.firstResponder }).flatMap { model.workspace.session($0.key)?.name } ?? "",
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "unbracketedPastes": TerminalController.unbracketedPastesConfirmed,
            "screenHeight": Double(NSScreen.screens.first?.frame.height ?? 0),
        ]
    }
}
