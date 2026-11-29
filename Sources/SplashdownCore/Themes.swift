import Foundation

public struct RGB: Equatable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    /// Accepts `#rgb`, `#rrggbb` and the same without `#`.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        r = Double((value >> 16) & 0xff) / 255
        g = Double((value >> 8) & 0xff) / 255
        b = Double(value & 0xff) / 255
    }

    public var hex: String {
        String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// Relative luminance (WCAG).
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public func mixed(with other: RGB, amount: Double) -> RGB {
        RGB(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount, b: b + (other.b - b) * amount)
    }
}

public struct TerminalTheme: Equatable, Sendable {
    public var name: String
    public var background: RGB
    public var foreground: RGB
    public var cursor: RGB
    public var selection: RGB
    public var ansi: [RGB]

    public var isDark: Bool { background.luminance < 0.4 }

    static func make(_ name: String, bg: String, fg: String, cursor: String, selection: String, _ ansi: [String]) -> TerminalTheme {
        TerminalTheme(name: name, background: RGB(hex: bg)!, foreground: RGB(hex: fg)!, cursor: RGB(hex: cursor)!,
                      selection: RGB(hex: selection)!, ansi: ansi.map { RGB(hex: $0)! })
    }

    public static let builtIn: [TerminalTheme] = [
        make("Splashdown Dark", bg: "#0e1016", fg: "#d8dce6", cursor: "#8fd4ff", selection: "#2b3550",
             ["#1b1e28", "#ff6b81", "#5fe0a0", "#ffd166", "#6fb1ff", "#c79bff", "#5fd7e6", "#c8ccd8",
              "#4b5166", "#ff8fa0", "#84f0bb", "#ffe08f", "#93c6ff", "#d9b8ff", "#8be9f4", "#f2f4f8"]),
        make("Splashdown Light", bg: "#fbfbfd", fg: "#24272f", cursor: "#2f6fed", selection: "#cfdcf8",
             ["#24272f", "#c62f45", "#1a7f4b", "#946200", "#2459c9", "#7a3fc4", "#0f7f8c", "#6b7080",
              "#4b5166", "#d6405a", "#1f9658", "#a87100", "#2f6fed", "#8f52dd", "#12909f", "#9aa0b0"]),
        make("Tokyo Night", bg: "#1a1b26", fg: "#c0caf5", cursor: "#c0caf5", selection: "#283457",
             ["#15161e", "#f7768e", "#9ece6a", "#e0af68", "#7aa2f7", "#bb9af7", "#7dcfff", "#a9b1d6",
              "#414868", "#f7768e", "#9ece6a", "#e0af68", "#7aa2f7", "#bb9af7", "#7dcfff", "#c0caf5"]),
        make("Catppuccin Mocha", bg: "#1e1e2e", fg: "#cdd6f4", cursor: "#f5e0dc", selection: "#45475a",
             ["#45475a", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#bac2de",
              "#585b70", "#f38ba8", "#a6e3a1", "#f9e2af", "#89b4fa", "#f5c2e7", "#94e2d5", "#a6adc8"]),
        make("Catppuccin Latte", bg: "#eff1f5", fg: "#4c4f69", cursor: "#dc8a78", selection: "#ccd0da",
             ["#5c5f77", "#d20f39", "#40a02b", "#df8e1d", "#1e66f5", "#ea76cb", "#179299", "#acb0be",
              "#6c6f85", "#d20f39", "#40a02b", "#df8e1d", "#1e66f5", "#ea76cb", "#179299", "#bcc0cc"]),
        make("Dracula", bg: "#282a36", fg: "#f8f8f2", cursor: "#f8f8f2", selection: "#44475a",
             ["#21222c", "#ff5555", "#50fa7b", "#f1fa8c", "#bd93f9", "#ff79c6", "#8be9fd", "#f8f8f2",
              "#6272a4", "#ff6e6e", "#69ff94", "#ffffa5", "#d6acff", "#ff92df", "#a4ffff", "#ffffff"]),
        make("Nord", bg: "#2e3440", fg: "#d8dee9", cursor: "#d8dee9", selection: "#434c5e",
             ["#3b4252", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#88c0d0", "#e5e9f0",
              "#4c566a", "#bf616a", "#a3be8c", "#ebcb8b", "#81a1c1", "#b48ead", "#8fbcbb", "#eceff4"]),
        make("Gruvbox Dark", bg: "#282828", fg: "#ebdbb2", cursor: "#ebdbb2", selection: "#504945",
             ["#282828", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#a89984",
              "#928374", "#fb4934", "#b8bb26", "#fabd2f", "#83a598", "#d3869b", "#8ec07c", "#ebdbb2"]),
        make("Solarized Dark", bg: "#002b36", fg: "#839496", cursor: "#93a1a1", selection: "#073642",
             ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
              "#586e75", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"]),
        make("Solarized Light", bg: "#fdf6e3", fg: "#657b83", cursor: "#586e75", selection: "#eee8d5",
             ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
              "#002b36", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"]),
        make("One Dark", bg: "#282c34", fg: "#abb2bf", cursor: "#528bff", selection: "#3e4451",
             ["#282c34", "#e06c75", "#98c379", "#e5c07b", "#61afef", "#c678dd", "#56b6c2", "#abb2bf",
              "#5c6370", "#e06c75", "#98c379", "#e5c07b", "#61afef", "#c678dd", "#56b6c2", "#ffffff"]),
        make("GitHub Light", bg: "#ffffff", fg: "#24292f", cursor: "#0969da", selection: "#d0e4ff",
             ["#24292f", "#cf222e", "#116329", "#4d2d00", "#0969da", "#8250df", "#1b7c83", "#6e7781",
              "#57606a", "#a40e26", "#1a7f37", "#633c01", "#218bff", "#a475f9", "#3192aa", "#8c959f"]),
    ]

    public static let fallback = builtIn[0]

    public static func named(_ name: String, extra: [TerminalTheme] = []) -> TerminalTheme {
        let all = extra + builtIn
        return all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? fallback
    }

    /// Parses a Ghostty theme file (`palette = N=#hex`, `background = …`).
    public static func parseGhostty(name: String, text: String) -> TerminalTheme? {
        var theme = fallback
        theme.name = name
        var sawColor = false
        for (_, key, value) in ConfigFile.parseLines(text) {
            switch key {
            case "background": if let c = RGB(hex: value) { theme.background = c; sawColor = true }
            case "foreground": if let c = RGB(hex: value) { theme.foreground = c; sawColor = true }
            case "cursor-color": if let c = RGB(hex: value) { theme.cursor = c }
            case "selection-background": if let c = RGB(hex: value) { theme.selection = c }
            case "palette":
                let pair = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, let index = Int(pair[0]), (0..<16).contains(index), let c = RGB(hex: pair[1]) {
                    theme.ansi[index] = c
                    sawColor = true
                }
            default: break
            }
        }
        return sawColor ? theme : nil
    }

    /// Themes found in the user's theme folders (Splashdown's and Ghostty's).
    public static func loadUserThemes(directories: [String]) -> [TerminalTheme] {
        var result: [TerminalTheme] = []
        for dir in directories {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for file in names.sorted() where !file.hasPrefix(".") {
                guard let text = try? String(contentsOfFile: dir + "/" + file, encoding: .utf8),
                      let theme = parseGhostty(name: file, text: text) else { continue }
                result.append(theme)
            }
        }
        return result
    }
}
