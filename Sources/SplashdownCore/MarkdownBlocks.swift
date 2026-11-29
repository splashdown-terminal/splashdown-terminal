import Foundation

/// A piece of an answer written in Markdown, ready to be laid out. Emphasis, code spans and links
/// inside the text are left as written for the view to style.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// A list item: how deep it is nested (0 for the outer list), its bullet or number, its text.
    case item(depth: Int, marker: String, text: String)
    case code(language: String, text: String)
    case table(header: [String], rows: [[String]])
    case quote(String)
    case rule
}

/// Splits Markdown as agents write it into blocks. Not a full parser: what it does not know is a paragraph.
public enum Markdown {
    public static func blocks(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] }
        }
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fence(trimmed) {
                flush()
                var body: [String] = []
                index += 1
                while index < lines.count {
                    let inner = lines[index].trimmingCharacters(in: .whitespaces)
                    if inner.hasPrefix(fence.marker), inner.allSatisfy({ $0 == fence.marker.first }) { break }
                    body.append(lines[index])
                    index += 1
                }
                index += 1 // The closing fence, or the end of a block that was never closed.
                blocks.append(.code(language: fence.language, text: outdent(body).joined(separator: "\n")))
                continue
            }
            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }
            if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                index += 1
                continue
            }
            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }
            if trimmed.hasPrefix("|"), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("|") else { break }
                    var values = cells(row)
                    // Every row as wide as the header, so the grid stays a grid.
                    if values.count < header.count { values += Array(repeating: "", count: header.count - values.count) }
                    rows.append(Array(values.prefix(max(header.count, 1))))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }
            if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                index += 1
                continue
            }
            if let item = item(line) {
                flush()
                blocks.append(item)
                index += 1
                continue
            }
            // A line indented under a list item continues it.
            if paragraph.isEmpty, quote.isEmpty, line.hasPrefix("  "), case .item(let depth, let marker, let text)? = blocks.last {
                blocks[blocks.count - 1] = .item(depth: depth, marker: marker, text: text + "\n" + trimmed)
                index += 1
                continue
            }
            if !quote.isEmpty { flush() }
            paragraph.append(trimmed)
            index += 1
        }
        flush()
        return blocks
    }

    static func fence(_ trimmed: String) -> (marker: String, language: String)? {
        for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) {
            let run = String(trimmed.prefix { $0 == marker.first })
            let language = trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
            // A fence that opens and closes on one line (```x```) is text, not the start of a block.
            if language.contains(marker) { return nil }
            return (run, language)
        }
        return nil
    }

    /// Takes away the indentation every line of a code block shares (a block inside a list item).
    static func outdent(_ lines: [String]) -> [String] {
        let shared = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return shared == 0 ? lines : lines.map { String($0.dropFirst(min(shared, $0.prefix { $0 == " " }.count))) }
    }

    static func heading(_ trimmed: String) -> MarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " else { return nil }
        var text = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        // "## Title ##" closes with hashes after a space; "C#" ends in one.
        let closing = text.reversed().prefix { $0 == "#" }.count
        if closing > 0, closing < text.count, text.dropLast(closing).last == " " {
            text = text.dropLast(closing).trimmingCharacters(in: .whitespaces)
        }
        return .heading(level: hashes, text: text)
    }

    static func isRule(_ trimmed: String) -> Bool {
        let marks = trimmed.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.contains("-") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) }
    }

    /// The cells of a table row; `\|` is a bar inside a cell, and so is a bar inside a code span.
    static func cells(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for character in row {
            if escaped {
                if character != "|" { current.append("\\") }
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "`" {
                inCode.toggle()
                current.append(character)
            } else if character == "|", !inCode {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        // The bars at the two ends open and close the row; they hold no cells.
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func item(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let depth = min(indent / 2, 6)
        if let first = trimmed.first, "-*+".contains(first), trimmed.dropFirst().first == " " {
            var text = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            var marker = "•"
            for (box, mark) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(box) {
                marker = mark
                text = String(text.dropFirst(box.count))
            }
            return .item(depth: depth, marker: marker, text: text)
        }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 { // "2026. A year…" is a sentence
            let rest = trimmed.dropFirst(digits.count)
            if let dot = rest.first, dot == "." || dot == ")", rest.dropFirst().first == " " {
                return .item(depth: depth, marker: digits + ".", text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}
