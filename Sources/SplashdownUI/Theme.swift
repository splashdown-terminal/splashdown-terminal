import AppKit
import SplashdownCore
import SwiftUI

extension NSColor {
    convenience init(_ rgb: RGB, alpha: CGFloat = 1) {
        self.init(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
    }

    static func dynamic(dark: String, light: String) -> NSColor {
        let d = NSColor(RGB(hex: dark)!), l = NSColor(RGB(hex: light)!)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
        }
    }
}

extension Color {
    init(_ rgb: RGB) { self.init(nsColor: NSColor(rgb)) }
    init(hex: String) { self.init(nsColor: NSColor(RGB(hex: hex) ?? RGB(r: 0.5, g: 0.5, b: 0.5))) }
}

/// Design tokens for the window chrome.
enum Tok {
    static let bg0 = Color(nsColor: .dynamic(dark: "#0b0d12", light: "#ffffff"))
    static let bg1 = Color(nsColor: .dynamic(dark: "#10131a", light: "#f3f4f7"))
    static let bg2 = Color(nsColor: .dynamic(dark: "#171b25", light: "#ffffff"))
    static let bg3 = Color(nsColor: .dynamic(dark: "#1f2431", light: "#e9ebf0"))
    static let hover = Color(nsColor: .dynamic(dark: "#1a1e29", light: "#e9ebf0"))
    static let selected = Color(nsColor: .dynamic(dark: "#232a3b", light: "#dde5f7"))
    static let stroke = Color(nsColor: .dynamic(dark: "#252a38", light: "#dfe2e8"))
    static let text = Color(nsColor: .dynamic(dark: "#e8ebf2", light: "#1b1e25"))
    static let text2 = Color(nsColor: .dynamic(dark: "#a2aabb", light: "#565d6d"))
    static let text3 = Color(nsColor: .dynamic(dark: "#6b7386", light: "#878e9d"))
    static let accent = Color(nsColor: .dynamic(dark: "#7fb0ff", light: "#2f6fed"))
    /// A branch other than main under a session: halfway between text3 and accent, told apart at a
    /// glance without standing out.
    static let sideBranch = Color(nsColor: .dynamic(dark: "#7591c2", light: "#5b7ec5"))
    static let onAccent = Color(nsColor: .dynamic(dark: "#0b1020", light: "#ffffff"))
    static let ok = Color(nsColor: .dynamic(dark: "#5fe0a0", light: "#1a8a50"))
    static let warn = Color(nsColor: .dynamic(dark: "#ffc857", light: "#b27400"))
    static let bad = Color(nsColor: .dynamic(dark: "#ff6b81", light: "#cf2f48"))
    static let violet = Color(nsColor: .dynamic(dark: "#b79bff", light: "#7446d6"))

    /// The rainbow bridge.
    static let aurora = LinearGradient(colors: [Color(hex: "#5fe0c8"), Color(hex: "#6fb1ff"), Color(hex: "#b28cff"), Color(hex: "#ff8fb8")],
                                       startPoint: .leading, endPoint: .trailing)

    static let radius: CGFloat = 8
    static let sidebarWidth: CGFloat = 248
    static let toolbarHeight: CGFloat = 44

    static let contextColors: [(tag: String, color: Color)] = [
        ("aurora", Color(hex: "#6fb1ff")), ("ember", Color(hex: "#ff8a5c")), ("moss", Color(hex: "#5fd08a")),
        ("gold", Color(hex: "#f2c14e")), ("rose", Color(hex: "#ff7eb0")), ("violet", Color(hex: "#b28cff")),
        ("teal", Color(hex: "#4fd1c5")), ("slate", Color(hex: "#8a94a8")),
    ]

    static func contextColor(_ tag: String?) -> Color {
        contextColors.first { $0.tag == tag }?.color ?? contextColors[0].color
    }
}

extension View {
    func card(padding: CGFloat = 12) -> some View {
        self.padding(padding)
            .background(Tok.bg2)
            .clipShape(RoundedRectangle(cornerRadius: Tok.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tok.radius, style: .continuous).strokeBorder(Tok.stroke, lineWidth: 1))
    }
}

/// Small rounded label, e.g. a count or a state.
struct Pill: View {
    var text: String
    var color: Color
    var filled = false

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(filled ? Color.black.opacity(0.85) : color)
            .background(filled ? color : color.opacity(0.16))
            .clipShape(Capsule())
    }
}

struct IconButton: View {
    var symbol: String
    var help: String
    var size: CGFloat = 13
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(hovering ? Tok.text : Tok.text2)
                .frame(width: 26, height: 26)
                .background(hovering ? Tok.hover : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(help)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(Tok.onAccent)
            .background(Tok.accent.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .foregroundStyle(Tok.text)
            .background(configuration.isPressed ? Tok.selected : Tok.bg3)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Lets the user drag the window by an otherwise empty area.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Text with fuzzy-match characters emphasised.
func highlighted(_ text: String, positions: [Int], base: Color, hit: Color) -> Text {
    guard !positions.isEmpty else { return Text(text).foregroundColor(base) }
    let set = Set(positions)
    var result = Text("")
    var run = ""
    var runHit = false
    for (index, ch) in text.enumerated() {
        let isHit = set.contains(index)
        if isHit != runHit, !run.isEmpty {
            result = result + Text(run).foregroundColor(runHit ? hit : base).fontWeight(runHit ? .bold : .regular)
            run = ""
        }
        runHit = isHit
        run.append(ch)
    }
    if !run.isEmpty { result = result + Text(run).foregroundColor(runHit ? hit : base).fontWeight(runHit ? .bold : .regular) }
    return result
}

/// Where named controls are on screen, so UI tests can click them. Filled only under automation.
final class AutomationRegistry {
    static let shared = AutomationRegistry()
    var enabled = false
    /// Several views can carry the same name for a moment (one layout replacing another),
    /// so each keeps its own entry and the most recently laid out one wins.
    private var entries: [String: [UUID: (frame: CGRect, window: String, stamp: Int)]] = [:]
    private var counter = 0
    /// Views that said they went away. One that comes back in the same place is not laid out again, so it says so itself.
    private var gone: [UUID: (id: String, frame: CGRect, window: String)] = [:]
    /// What a view last drew, by name, so a test can tell a view that was not drawn again.
    private(set) var drawn: [String: [String: String]] = [:]
    /// How many times views were drawn in all.
    private(set) var draws = 0

    func noteDrawn(_ id: String, _ what: [String: String]) {
        drawn[id] = what
        draws += 1
    }

    func set(_ id: String, owner: UUID, frame: CGRect, window: String) {
        guard enabled else { return }
        counter += 1
        gone[owner] = nil
        entries[id, default: [:]][owner] = (frame, window, counter)
    }

    func remove(_ id: String, owner: UUID) {
        if let entry = entries[id]?[owner] {
            if gone.count > 2_000 { gone.removeAll() }
            gone[owner] = (id, entry.frame, entry.window)
        }
        entries[id]?[owner] = nil
        if entries[id]?.isEmpty == true { entries[id] = nil }
    }

    func cameBack(_ id: String, owner: UUID) {
        guard let old = gone.removeValue(forKey: owner), old.id == id else { return }
        set(id, owner: owner, frame: old.frame, window: old.window)
    }

    var frames: [String: (frame: CGRect, window: String)] {
        entries.compactMapValues { owners in owners.values.max { $0.stamp < $1.stamp }.map { ($0.frame, $0.window) } }
    }
}

private struct AutomationWindowKey: EnvironmentKey {
    static let defaultValue = "main"
}

extension EnvironmentValues {
    /// Which window a view belongs to ("main" or "settings"), for UI tests.
    var automationWindow: String {
        get { self[AutomationWindowKey.self] }
        set { self[AutomationWindowKey.self] = newValue }
    }
}

private struct AutoID: ViewModifier {
    let id: String
    @Environment(\.automationWindow) private var window
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { geo -> Color in
                AutomationRegistry.shared.set(id, owner: owner, frame: geo.frame(in: .global), window: window)
                return Color.clear
            })
            .onAppear { AutomationRegistry.shared.cameBack(id, owner: owner) }
            .onDisappear { AutomationRegistry.shared.remove(id, owner: owner) }
    }
}

extension View {
    /// Names a control for assistive technology and for UI tests.
    @ViewBuilder func autoID(_ id: String) -> some View {
        if AutomationRegistry.shared.enabled {
            accessibilityIdentifier(id).modifier(AutoID(id: id))
        } else {
            accessibilityIdentifier(id)
        }
    }
}

/// A text field that takes the keyboard as soon as it is on screen and reports
/// navigation keys. SwiftUI's own focus requests are not reliable while a
/// terminal pane underneath is being swapped, and search must never miss a keystroke.
struct CommandField: NSViewRepresentable {
    enum Key { case up, down, enter, commandEnter, escape, tab, backTab }

    @Binding var text: String
    var placeholder: String
    var font: NSFont
    var onKey: (Key) -> Bool

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            claim()
        }

        /// Takes the keyboard, retrying briefly in case the window is busy handing it elsewhere.
        func claim(tries: Int = 20) {
            guard let window, tries > 0 else { return }
            if window.firstResponder !== currentEditor() || currentEditor() == nil {
                window.makeFirstResponder(self)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, self.window != nil else { return }
                if self.currentEditor() == nil || self.window?.firstResponder !== self.currentEditor() { self.claim(tries: tries - 1) }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandField
        init(_ parent: CommandField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
            case #selector(NSResponder.insertNewline(_:)):
                return parent.onKey(NSApp.currentEvent?.modifierFlags.contains(.command) == true ? .commandEnter : .enter)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
            case #selector(NSResponder.insertTab(_:)): return parent.onKey(.tab)
            case #selector(NSResponder.insertBacktab(_:)): return parent.onKey(.backTab)
            default: return false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        // SwiftUI may bring the same view back without it "moving to a window" again,
        // so the keyboard is also claimed whenever the field is shown without it.
        DispatchQueue.main.async { [weak field] in
            guard let field, field.window != nil, field.currentEditor() == nil else { return }
            field.claim()
        }
    }
}

// MARK: - Tooltips

/// What Settings ▸ Tooltips says, for every tooltip in the app. Shared rather than passed down: rows of
/// the sidebar do not observe the model, and some windows have hosting views of their own.
@MainActor
final class TooltipPrefs: ObservableObject {
    static let shared = TooltipPrefs()
    @Published private(set) var enabled = true
    @Published private(set) var detailed = true

    func apply(_ settings: AppSettings) {
        if enabled != settings.tooltips { enabled = settings.tooltips }
        if detailed != settings.tooltipDetail { detailed = settings.tooltipDetail }
        TooltipDelayControl.set(settings.tooltipDelay)
    }
}

/// How long AppKit waits before a tooltip, SwiftUI's included. AppKit reads `NSInitialToolTipDelay`
/// only once, when its tooltip manager is made, so changing the default later does nothing; the
/// manager's own setter takes effect at once. It is not public API, so it is asked for by name and
/// skipped if a later macOS drops it; the default, set first, then still covers the next launch.
@MainActor
enum TooltipDelayControl {
    private static let manager: NSObject? = {
        guard let type = NSClassFromString("NSToolTipManager") as AnyObject?,
              type.responds(to: NSSelectorFromString("sharedToolTipManager")) else { return nil }
        return type.perform(NSSelectorFromString("sharedToolTipManager"))?.takeUnretainedValue() as? NSObject
    }()

    /// The Mac's own delay in seconds, as AppKit worked it out before Splashdown changed anything.
    private(set) static var systemSeconds: Double?

    /// The Mac's own delay in milliseconds, for Settings to show.
    static var systemMilliseconds: Int { Int(((systemSeconds ?? current ?? 1.5) * 1000).rounded()) }

    /// The manager's method, only while it takes exactly the arguments it is called with here.
    private static func method(_ selector: Selector, taking types: [String]) -> IMP? {
        guard let manager, let found = class_getInstanceMethod(type(of: manager), selector), let encoding = method_getTypeEncoding(found),
              types.contains(String(cString: encoding)) else { return nil }
        return method_getImplementation(found)
    }

    static func set(_ choice: TooltipDelay) {
        // What the Mac uses is asked once, before anything here changes it.
        if systemSeconds == nil { systemSeconds = current }
        let seconds = choice.milliseconds.map { Double($0) / 1000 } ?? systemSeconds ?? 1.5
        // In the registration domain, which lives in memory only: nothing is written to the
        // preferences file, which the installed app and a dev copy may share.
        let defaults = UserDefaults.standard, key = "NSInitialToolTipDelay"
        var registered = defaults.volatileDomain(forName: UserDefaults.registrationDomain)
        if registered[key] as? Int != choice.milliseconds {
            if let ms = choice.milliseconds { registered[key] = ms } else { registered.removeValue(forKey: key) }
            defaults.setVolatileDomain(registered, forName: UserDefaults.registrationDomain)
        }
        let selector = NSSelectorFromString("setInitialToolTipDelay:")
        guard let manager, let method = method(selector, taking: ["v24@0:8d16"]) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Double) -> Void
        unsafeBitCast(method, to: Setter.self)(manager, selector, seconds)
    }

    /// The delay AppKit will use, in seconds, as it works it out before showing a tooltip; nil when
    /// it cannot be asked. For tests: it says whether the setting really took.
    static var current: Double? {
        let selector = NSSelectorFromString("_getDisplayDelay:inQuickMode:forView:")
        guard let manager, let method = method(selector, taking: ["v40@0:8^d16^B24@32", "v40@0:8^d16^c24@32"]) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<Double>, UnsafeMutablePointer<ObjCBool>, NSView?) -> Void
        var delay = -1.0, quick = ObjCBool(false)
        unsafeBitCast(method, to: Getter.self)(manager, selector, &delay, &quick, NSView())
        return delay >= 0 ? delay : nil
    }
}

/// A tooltip that follows Settings ▸ Tooltips. `more` is the explanation shown only with detailed
/// tooltips on. The view keeps the same structure either way, so switching does not reset its state.
struct Tip: ViewModifier {
    @ObservedObject private var prefs = TooltipPrefs.shared
    var text: String
    var more: String?

    static func text(_ text: String, more: String?, detailed: Bool) -> String {
        guard detailed, let more, !more.isEmpty else { return text }
        return text.isEmpty ? more : text + "\n" + more
    }

    func body(content: Content) -> some View {
        content.help(prefs.enabled ? Tip.text(text, more: more, detailed: prefs.detailed) : "")
    }
}

extension View {
    /// Use this instead of `.help`: it can be switched off and shortened in Settings ▸ Tooltips.
    func tip(_ text: String, more: String? = nil) -> some View {
        modifier(Tip(text: text, more: more))
    }
}
