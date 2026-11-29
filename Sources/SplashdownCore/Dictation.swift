import Foundation

/// What has been said so far: the phrases already settled, and the one still being heard.
///
/// A recognizer reports the phrase it is hearing over and over, each time a little longer or
/// corrected, and then closes it. Only the settled part is safe to edit by hand.
public struct DictationTranscript: Equatable, Sendable {
    public private(set) var settled = ""
    public private(set) var hearing = ""

    public init(settled: String = "") { self.settled = settled }

    public var text: String { DictationTranscript.join(settled, hearing) }
    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The phrase being heard, as understood right now. Replaces the earlier guess.
    public mutating func hear(_ phrase: String) {
        hearing = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The phrase is over: what was heard becomes settled text. `phrase` is the final wording, when given.
    public mutating func endPhrase(_ phrase: String? = nil) {
        if let phrase { hear(phrase) }
        settled = DictationTranscript.join(settled, hearing)
        hearing = ""
    }

    /// The text was changed by hand. Whatever was still being heard is part of it now.
    public mutating func edit(_ text: String) {
        settled = text
        hearing = ""
    }

    /// Puts spoken text after existing text: one space between them, none after a line break or at the start.
    public static func join(_ before: String, _ spoken: String) -> String {
        guard !spoken.isEmpty else { return before }
        guard let last = before.last else { return spoken }
        return last.isWhitespace ? before + spoken : before + " " + spoken
    }

    /// Puts spoken text in the middle of existing text, between `before` and `after`: a space on
    /// either side of it where the words would otherwise run together. No space goes before a mark
    /// that closes what was said (a full stop, a comma, a closing bracket). Nothing said leaves the text as it was.
    public static func insert(_ spoken: String, between before: String, and after: String) -> String {
        guard !spoken.isEmpty else { return before + after }
        let head = join(before, spoken)
        guard let next = after.first else { return head }
        return next.isWhitespace || ".,;:!?)]}»”’…".contains(next) ? head + after : head + " " + after
    }
}

/// Follows one run of a recognizer and tells where one phrase stops and the next begins.
///
/// A recognizer reports the text it has understood so far, again and again. After a pause in the
/// speech it starts that text over from nothing, without saying that the earlier words were final.
/// Taking each report as the whole truth would wipe what was said before the pause.
public struct PhraseTracker: Equatable, Sendable {
    public enum Output: Equatable, Sendable {
        /// The phrase being heard, as understood so far.
        case hearing(String)
        /// A phrase is over; this is its wording.
        case ended(String)
    }

    /// The phrase being heard.
    public private(set) var current = ""
    /// Text of this run that has ended already, for a recognizer that keeps repeating it in front of new words.
    var closed = ""

    public init() {}

    /// One report from the recognizer. `utteranceEnded` is the recognizer saying that this stretch of
    /// speech is settled, which Apple's does after a pause; its next report then holds new words only.
    public mutating func take(_ report: String, utteranceEnded: Bool = false) -> [Output] {
        var output: [Output] = []
        var text = report.trimmingCharacters(in: .whitespacesAndNewlines)
        if !closed.isEmpty {
            if text.hasPrefix(closed) {
                text = String(text.dropFirst(closed.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                closed = ""
            }
        }
        if !current.isEmpty, startedOver(to: text) {
            output.append(.ended(current))
            current = ""
        }
        if !text.isEmpty || utteranceEnded { current = text }
        if utteranceEnded {
            if !current.isEmpty { output.append(.ended(current)) }
            closed = report.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
        } else if !text.isEmpty {
            output.append(.hearing(text))
        }
        return output
    }

    /// The run is over. Returns the phrase that was still being heard.
    public mutating func finish() -> String {
        let last = current
        self = PhraseTracker()
        return last
    }

    /// Whether `text` is a new phrase and not the current one grown or corrected. For a recognizer
    /// that starts over without saying so: a correction changes a word or two, while text that falls
    /// to half its length or less has begun again.
    func startedOver(to text: String) -> Bool {
        !text.isEmpty && text.count * 2 <= current.count && current.count - text.count >= 8
    }
}

public enum DictationLanguage {
    /// The language to listen for: the chosen one when it can be recognized, otherwise the closest to
    /// what the Mac is set to, otherwise the first of `supported`. Identifiers look like `sv-SE`.
    public static func pick(chosen: String, preferred: [String], supported: [String]) -> String? {
        func normal(_ id: String) -> String { id.replacingOccurrences(of: "_", with: "-").lowercased() }
        func language(_ id: String) -> String { String(normal(id).split(separator: "-").first ?? "") }
        for wanted in [chosen] + preferred where !wanted.isEmpty {
            if let exact = supported.first(where: { normal($0) == normal(wanted) }) { return exact }
            if let close = supported.first(where: { language($0) == language(wanted) }) { return close }
        }
        return supported.first
    }

    /// The languages worth offering, out of those that work (`supported`): one entry for each language
    /// the Mac is set to and each of `always`. Of several regions of one language, the one asked for
    /// wins (`preferred` before `always`), otherwise the first.
    public static func offered(preferred: [String], always: [String], supported: [String]) -> [String] {
        func normal(_ id: String) -> String { id.replacingOccurrences(of: "_", with: "-").lowercased() }
        func language(_ id: String) -> String { String(normal(id).split(separator: "-").first ?? "") }
        let asked = (preferred + always).filter { !$0.isEmpty }
        var chosen: [String] = []
        var seen = Set<String>()
        for wanted in asked where !seen.contains(language(wanted)) {
            let regions = supported.filter { language($0) == language(wanted) }.sorted()
            guard !regions.isEmpty else { continue }
            seen.insert(language(wanted))
            let exact = asked.lazy.compactMap { ask in regions.first { normal($0) == normal(ask) } }.first
            chosen.append(exact ?? regions[0])
        }
        return chosen.sorted()
    }
}

/// Reading the errors macOS speech recognition gives.
public enum DictationProblemKind {
    /// The error macOS gives every app while Siri and Dictation are both off in System Settings
    /// ("Siri and Dictation are disabled", from the assistant framework).
    public static func dictationOff(_ error: NSError) -> Bool {
        dictationOff(domain: error.domain, description: error.localizedDescription)
    }

    public static func dictationOff(domain: String, description: String) -> Bool {
        let text = description.lowercased()
        if text.contains("dictation") && text.contains("disabled") { return true }
        // The description may be in another language; the domain and the word Siri are not translated.
        return domain == "kAFAssistantErrorDomain" && text.contains("siri")
    }
}
