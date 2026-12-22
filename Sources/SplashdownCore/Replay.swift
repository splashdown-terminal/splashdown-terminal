import Foundation

/// Removes terminal *queries* from recorded output so that replaying it into a
/// fresh terminal view does not make the view answer questions nobody is asking
/// any more (the answers would be typed into the shell as garbage).
public enum ReplaySanitizer {
    /// zsh ends every prompt with an inverse "%" followed by a line of spaces, which it then
    /// erases. That only works at the width it was printed at; replayed into a pane of another
    /// width the "%" would stay. The marker carries no information, so replay drops it.
    static func droppingPromptEndMarks(_ input: [UInt8]) -> [UInt8] {
        let head = Array("\u{1b}[1m\u{1b}[7m".utf8), tail = Array("\u{1b}[27m\u{1b}[1m\u{1b}[0m".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        var i = 0
        let n = input.count
        scan: while i < n {
            if input[i] == 0x1b, i + head.count + 1 + tail.count < n, input[(i)..<(i + head.count)].elementsEqual(head),
               input[i + head.count] == UInt8(ascii: "%") || input[i + head.count] == UInt8(ascii: "#"),
               input[(i + head.count + 1)..<(i + head.count + 1 + tail.count)].elementsEqual(tail) {
                var j = i + head.count + 1 + tail.count
                while j < n, input[j] == 0x20 { j += 1 }
                if j + 2 < n, input[j] == 0x0d, input[j + 1] == 0x20, input[j + 2] == 0x0d {
                    i = j + 3
                    continue scan
                }
            }
            out.append(input[i])
            i += 1
        }
        return out
    }

    /// Longest unterminated string sequence at the end of the output that is kept as it is.
    static let unterminatedLimit = 4096

    public static func sanitize(_ raw: [UInt8]) -> [UInt8] {
        let input = droppingPromptEndMarks(raw)
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        var i = 0
        let n = input.count
        while i < n {
            let b = input[i]
            if b == 0x05 { i += 1; continue } // ENQ asks for an answerback
            guard b == 0x1b, i + 1 < n else {
                out.append(b)
                i += 1
                continue
            }
            let kind = input[i + 1]
            if kind == UInt8(ascii: "[") {
                // CSI: parameters 0x30-0x3f, intermediates 0x20-0x2f, final 0x40-0x7e
                var j = i + 2
                // A terminal carries out a control character inside a sequence, or ignores it, and reads on.
                var controls: [UInt8] = []
                while j < n, (0x20...0x3f).contains(input[j]) || isIgnoredInSequence(input[j]) {
                    if input[j] != 0, input[j] < 0x20 { controls.append(input[j]) }
                    j += 1
                }
                guard j < n else {
                    // Cut off at the end: what follows (the program's next output) completes it.
                    out.append(contentsOf: input[i...])
                    break
                }
                let final = input[j]
                guard (0x40...0x7e).contains(final) else {
                    // Not a sequence after all: pass it on as the terminal received it and go on
                    // with the byte that broke it off.
                    out.append(contentsOf: input[i..<j])
                    i = j
                    continue
                }
                let body = input[(i + 2)..<j].filter { !isIgnoredInSequence($0) }
                if !isQueryCSI(body: body[...], final: final) {
                    out.append(contentsOf: input[i...j])
                } else {
                    out.append(contentsOf: controls.filter { $0 != 0x05 })
                }
                i = j + 1
            } else if kind == UInt8(ascii: "]") || kind == UInt8(ascii: "P") || kind == UInt8(ascii: "_") || kind == UInt8(ascii: "^") {
                // String sequences end with BEL or ESC \
                var j = i + 2
                var end = -1, abandoned = false
                while j < n {
                    if input[j] == 0x07 { end = j; break }
                    if input[j] == 0x1b, j + 1 < n, input[j + 1] == UInt8(ascii: "\\") { end = j + 1; break }
                    // Another escape sequence, CAN or SUB ends an unfinished string, as in a terminal.
                    if (input[j] == 0x1b && j + 1 < n) || input[j] == 0x18 || input[j] == 0x1a { abandoned = true; break }
                    j += 1
                }
                if abandoned {
                    out.append(contentsOf: input[i..<j])
                    i = j
                    continue
                }
                guard end >= 0 else {
                    if n - i <= unterminatedLimit {
                        // Cut off at the end: what follows (the program's next output) completes it.
                        out.append(contentsOf: input[i...])
                        break
                    }
                    // Too long to be a sequence that was cut off: leave out the introducer only, so
                    // the text after it is not swallowed.
                    i += 2
                    continue
                }
                let payloadEnd = input[end] == 0x07 ? end : end - 1
                let payload = input[(i + 2)..<payloadEnd]
                let drop: Bool
                if kind == UInt8(ascii: "]") { drop = isQueryOSC(payload) }
                else if kind == UInt8(ascii: "P") { drop = isQueryDCS(payload) }
                else if kind == UInt8(ascii: "_") { drop = payload.first == UInt8(ascii: "G") && isKittyGraphicsQuery(payload) }
                else { drop = false }
                if !drop { out.append(contentsOf: input[i...end]) }
                i = end + 1
            } else if kind == UInt8(ascii: "Z") {
                i += 2 // DECID
            } else {
                out.append(b)
                i += 1
            }
        }
        return out
    }

    /// Control characters that do not end a sequence they stand in: all but CAN, SUB and ESC.
    static func isIgnoredInSequence(_ byte: UInt8) -> Bool {
        byte == 0x7f || byte < 0x20 && byte != 0x18 && byte != 0x1a && byte != 0x1b
    }

    static func isQueryCSI(body: ArraySlice<UInt8>, final: UInt8) -> Bool {
        let text = String(decoding: body, as: UTF8.self)
        switch final {
        case UInt8(ascii: "c"): return true // DA1, DA2, DA3
        case UInt8(ascii: "n"): return true // DSR, CPR
        case UInt8(ascii: "x"): return true // DECREQTPARM
        case UInt8(ascii: "p"): return text.hasSuffix("$") // DECRQM
        case UInt8(ascii: "q"): return text.hasPrefix(">") // XTVERSION
        case UInt8(ascii: "u"): return text == "?" // kitty keyboard query
        case UInt8(ascii: "t"):
            let first = text.split(separator: ";").first.map(String.init) ?? ""
            return ["11", "13", "14", "15", "16", "18", "19", "20", "21"].contains(first)
        case UInt8(ascii: "y"): return text.hasSuffix("*") // DECRQCRA
        default: return false
        }
    }

    static func isQueryOSC(_ payload: ArraySlice<UInt8>) -> Bool {
        let text = String(decoding: payload.prefix(64), as: UTF8.self)
        let parts = text.split(separator: ";", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard let code = parts.first else { return false }
        switch code {
        case "4": return parts.count >= 3 && parts[2] == "?"
        case "10", "11", "12", "13", "14", "17", "19": return parts.count >= 2 && parts[1] == "?"
        case "52": return parts.count >= 3 && parts[2] == "?"
        case "7501": return parts.count >= 2 && parts[1] == "?"
        case "21": return text.contains("=?")
        default: return false
        }
    }

    static func isQueryDCS(_ payload: ArraySlice<UInt8>) -> Bool {
        let text = String(decoding: payload.prefix(4), as: UTF8.self)
        return text.hasPrefix("$q") || text.hasPrefix("+q")
    }

    static func isKittyGraphicsQuery(_ payload: ArraySlice<UInt8>) -> Bool {
        let control = payload.split(separator: UInt8(ascii: ";"), maxSplits: 1).first ?? payload
        let text = String(decoding: control, as: UTF8.self)
        return text.contains("a=q")
    }

    /// Escape sequence that restores input modes after scrollback was truncated.
    public static func modePreamble(alternateScreen: Bool, applicationCursor: Bool, bracketedPaste: Bool, mouseMode: Int?, focusReporting: Bool) -> [UInt8] {
        var text = ""
        if alternateScreen { text += "\u{1b}[?1049h" }
        if applicationCursor { text += "\u{1b}[?1h" }
        if bracketedPaste { text += "\u{1b}[?2004h" }
        if let mouseMode { text += "\u{1b}[?\(mouseMode)h\u{1b}[?1006h" }
        if focusReporting { text += "\u{1b}[?1004h" }
        return Array(text.utf8)
    }

    /// Cuts a log down to roughly `keep` bytes without splitting a line.
    public static func truncate(_ data: Data, keep: Int) -> Data {
        guard data.count > keep else { return data }
        let start = data.count - keep
        if let newline = data[start...].firstIndex(of: 0x0a), newline + 1 < data.count {
            return data.subdata(in: (newline + 1)..<data.count)
        }
        return data.subdata(in: start..<data.count)
    }
}

/// Streaming extractor of OSC sequences; state carries over between chunks.
public struct OSCScanner: Sendable {
    public struct Event: Equatable, Sendable {
        public var code: Int
        public var payload: String
        public init(code: Int, payload: String) {
            self.code = code
            self.payload = payload
        }
    }

    enum State: Sendable { case ground, escape, osc, oscEscape }
    var state: State = .ground
    var buffer: [UInt8] = []
    static let maxLength = 8192

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [Event] where S.Element == UInt8 {
        var events: [Event] = []
        for b in bytes {
            switch state {
            case .ground:
                if b == 0x1b { state = .escape }
            case .escape:
                if b == UInt8(ascii: "]") {
                    state = .osc
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    state = b == 0x1b ? .escape : .ground
                }
            case .osc:
                if b == 0x07 {
                    finish(&events)
                } else if b == 0x1b {
                    state = .oscEscape
                } else if buffer.count < OSCScanner.maxLength {
                    buffer.append(b)
                }
            case .oscEscape:
                if b == UInt8(ascii: "\\") {
                    finish(&events)
                } else {
                    // Not a terminator: the sequence was abandoned.
                    buffer.removeAll(keepingCapacity: true)
                    state = b == UInt8(ascii: "]") ? .osc : .ground
                }
            }
        }
        return events
    }

    mutating func finish(_ events: inout [Event]) {
        state = .ground
        let text = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: true)
        let parts = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard let code = parts.first.flatMap({ Int($0) }) else { return }
        events.append(Event(code: code, payload: parts.count > 1 ? String(parts[1]) : ""))
    }

    /// Text of a desktop-notification OSC (9, 99, 777); nil when it is something else (e.g. 9;4 progress).
    public static func notification(_ event: Event) -> (title: String, body: String)? {
        switch event.code {
        case 9:
            let p = event.payload
            if p.isEmpty { return nil }
            if let first = p.split(separator: ";").first, Int(first) != nil, p.contains(";") || Int(p) != nil { return nil }
            return ("", p)
        case 777:
            let parts = event.payload.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.first == "notify" else { return nil }
            return (parts.count > 1 ? parts[1] : "", parts.count > 2 ? parts[2] : "")
        case 99:
            let parts = event.payload.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty else { return nil }
            if parts[0].contains("p=body") { return ("", parts[1]) }
            return (parts[1], "")
        default:
            return nil
        }
    }
}
