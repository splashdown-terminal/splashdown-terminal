import AppKit

/// What a window shows, as text: every label, button and field with its place, read from the
/// accessibility tree inside the app (no Accessibility permission is involved; that permission is
/// about reading *other* apps). For the automation socket's `tree` command, so a test or an agent
/// can read the UI instead of guessing from a picture.
@MainActor
enum UITree {
    /// More than any real window has; a guard against a tree that never ends.
    static let nodeLimit = 4000

    /// Reads the window and hands the result to `done`, a moment later: SwiftUI builds its
    /// accessibility tree only once an assistive app has asked for it (which is what the attribute
    /// says), and fills in lists over the next turns of the run loop. So the window is read until two
    /// readings in a row have the same number of entries, for at most a second. The attribute is taken
    /// back afterwards, so the app behaves as it does for everyone else (AppKit changes a few
    /// behaviours while it is set).
    static func read(_ window: NSWindow, named: [String: CGRect], done: @escaping ([[String: Any]]) -> Void) {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(NSNumber(value: true), forAttribute: enhanced)
        func count(_ nodes: [[String: Any]]) -> Int {
            nodes.reduce(0) { $0 + 1 + count($1["children"] as? [[String: Any]] ?? []) }
        }
        func attempt(_ number: Int, last: Int) {
            let result = nodes(of: window, named: named)
            let size = count(result)
            if (size == last && number > 1) || number >= 12 || !window.isVisible {
                NSApp.accessibilitySetValue(NSNumber(value: false), forAttribute: enhanced)
                done(result)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { attempt(number + 1, last: size) }
            }
        }
        attempt(1, last: -1)
    }

    static func nodes(of window: NSWindow, named: [String: CGRect]) -> [[String: Any]] {
        guard let content = window.contentView else { return [] }
        var budget = nodeLimit
        var unused = named.filter { !$0.key.isEmpty }
        var result = children(of: content, window: window, height: content.frame.height, depth: 0, budget: &budget, named: &unused)
        // Named controls the tree did not carry (a plain shape with a tap gesture, say) are still clickable.
        for (id, frame) in unused.sorted(by: { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }) {
            result.append(["role": "named", "id": id, "frame": rounded(frame)])
        }
        return result
    }

    private static func rounded(_ frame: CGRect) -> [Double] {
        [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 }
    }

    private static func text(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string.isEmpty ? nil : string
        case let attributed as NSAttributedString: return attributed.string.isEmpty ? nil : attributed.string
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    /// SwiftUI's own nodes answer the accessibility methods without declaring the protocol, so they are
    /// asked by name. Only methods that return an object go through here.
    private static func ask(_ object: NSObject, _ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    /// The same for methods that return a number, a flag or a rectangle (key-value coding boxes those).
    private static func value(_ object: NSObject, _ key: String) -> Any? {
        object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
    }

    private static func children(of parent: Any, window: NSWindow, height: CGFloat, depth: Int, budget: inout Int,
                                 named: inout [String: CGRect]) -> [[String: Any]] {
        guard depth < 60, let element = parent as? NSObject else { return [] }
        var result: [[String: Any]] = []
        for child in ask(element, "accessibilityChildren") as? [Any] ?? [] {
            guard budget > 0 else { break }
            guard let item = child as? NSObject else { continue }
            budget -= 1
            let role = (text(ask(item, "accessibilityRole")) ?? "AXUnknown").replacingOccurrences(of: "AX", with: "")
            // A terminal offers its whole scrollback as its value; `screen` is the command for that.
            let isTerminal = child is SplashdownTerminalView
            let label = text(ask(item, "accessibilityLabel")) ?? text(ask(item, "accessibilityTitle"))
            var content = isTerminal ? nil : text(ask(item, "accessibilityValue"))
            if content == label { content = nil }
            // Screen coordinates (origin bottom-left) to the window's own, measured from its top-left corner.
            let onScreen = (value(item, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
            let inWindow = window.convertFromScreen(onScreen)
            let frame = CGRect(x: inWindow.minX, y: height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
            let below = isTerminal ? [] : children(of: child, window: window, height: height, depth: depth + 1, budget: &budget, named: &named)
            let id = named.first { abs($0.value.midX - frame.midX) < 2 && abs($0.value.midY - frame.midY) < 2
                && abs($0.value.width - frame.width) < 4 && abs($0.value.height - frame.height) < 4 }?.key
            if let id { named[id] = nil }
            // A container that says nothing of its own only adds a level: pass its children up.
            let silent = label == nil && content == nil && id == nil
                && ["Group", "Unknown", "ScrollArea", "SplitGroup", "LayoutArea", "List", "Outline", "Row", "Cell", "ScrollBar"].contains(role)
            if silent {
                result.append(contentsOf: below)
                continue
            }
            var node: [String: Any] = ["role": isTerminal ? "Terminal" : role]
            if let id { node["id"] = id }
            if let label { node["label"] = String(label.prefix(400)) }
            if let content { node["value"] = String(content.prefix(400)) }
            // The tooltip, which SwiftUI also hands to accessibility as help.
            if let help = text(ask(item, "accessibilityHelp")), help != label { node["help"] = String(help.prefix(400)) }
            // Finite only: JSON cannot carry infinity, and a node may report an unbounded rectangle.
            if frame.width > 0, frame.height > 0, [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) { node["frame"] = rounded(frame) }
            if (value(item, "isAccessibilityEnabled") as? NSNumber)?.boolValue == false,
               ["Button", "TextField", "CheckBox", "PopUpButton", "MenuButton", "Slider", "RadioButton"].contains(role) {
                node["disabled"] = true
            }
            if (value(item, "isAccessibilityFocused") as? NSNumber)?.boolValue == true { node["focused"] = true }
            if !below.isEmpty { node["children"] = below }
            result.append(node)
        }
        return result
    }
}
