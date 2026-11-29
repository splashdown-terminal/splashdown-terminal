import SplashdownCore
import Foundation
import Testing

@Suite struct DictationTests {
    @Test func phrasesSettleAsTheyEnd() {
        var said = DictationTranscript()
        #expect(said.isEmpty && said.text.isEmpty)
        // A phrase is heard again and again, longer or corrected each time.
        said.hear("fix the")
        said.hear(" fix the install script ")
        #expect(said.text == "fix the install script")
        #expect(said.settled.isEmpty)
        said.endPhrase("Fix the install script.")
        #expect(said.settled == "Fix the install script." && said.hearing.isEmpty)
        // The next phrase follows after one space.
        said.hear("then run")
        #expect(said.text == "Fix the install script. then run")
        said.endPhrase()
        #expect(said.settled == "Fix the install script. then run")
        // Ending a phrase nothing was heard in changes nothing.
        said.endPhrase()
        said.endPhrase("")
        #expect(said.text == "Fix the install script. then run")
        #expect(!said.isEmpty)
    }

    @Test func aPauseInTheSpeechDoesNotWipeWhatWasSaid() {
        typealias Out = PhraseTracker.Output
        // The recognizer starts its text over after a pause, without saying the earlier words were final.
        var run = PhraseTracker()
        #expect(run.take("Fix") == [.hearing("Fix")])
        #expect(run.take("Fix the install") == [.hearing("Fix the install")])
        // A correction of a word is the same phrase.
        #expect(run.take("Fix the installer script") == [.hearing("Fix the installer script")])
        #expect(run.take("Fix the install script") == [.hearing("Fix the install script")])
        #expect(run.take("Then") == [.ended("Fix the install script"), .hearing("Then")])
        #expect(run.take("Then run the tests") == [.hearing("Then run the tests")])
        #expect(run.finish() == "Then run the tests")
        #expect(run == PhraseTracker())

        // Together with the transcript: both phrases are there, in order.
        var said = DictationTranscript()
        var again = PhraseTracker()
        for report in ["Kör", "Kör alla testerna", "och", "och pusha sen"] {
            for output in again.take(report) {
                switch output {
                case .hearing(let phrase): said.hear(phrase)
                case .ended(let phrase): said.endPhrase(phrase)
                }
            }
        }
        said.endPhrase(again.finish())
        #expect(said.text == "Kör alla testerna och pusha sen")

        // What macOS reported for a recorded sentence with five seconds of silence in it (2026-11-23):
        // the stretch before the pause is marked settled, the text starts over, and the last report repeats the last stretch.
        var recorded = PhraseTracker()
        var spoken = DictationTranscript()
        let reports: [(String, Bool)] = [
            ("Fix", false), ("Fix the install script and check the result", false), ("Fix the install script and check the result", true),
            ("Then", false), ("Then run all the tests again", false), ("Then run all the tests again", true),
            ("Then run all the tests again", false), // the final one
        ]
        for (text, isSettled) in reports {
            for output in recorded.take(text, utteranceEnded: isSettled) {
                switch output {
                case .hearing(let phrase): spoken.hear(phrase)
                case .ended(let phrase): spoken.endPhrase(phrase)
                }
            }
        }
        spoken.endPhrase(recorded.finish())
        #expect(spoken.text == "Fix the install script and check the result Then run all the tests again")

        // The recognizer says a stretch is settled: it ends there, and only new words follow.
        var settled = PhraseTracker()
        #expect(settled.take("Review the diff") == [.hearing("Review the diff")])
        #expect(settled.take("Review the diff.", utteranceEnded: true) == [.ended("Review the diff.")])
        #expect(settled.take("Be") == [.hearing("Be")])
        #expect(settled.take("Be brief", utteranceEnded: true) == [.ended("Be brief")])
        // One that repeats the settled words in front of the new ones: they are not taken twice.
        var repeating = PhraseTracker()
        #expect(repeating.take("Review the diff.", utteranceEnded: true) == [.ended("Review the diff.")])
        #expect(repeating.take("Review the diff. Be") == [.hearing("Be")])
        #expect(repeating.take("Review the diff. Be brief") == [.hearing("Be brief")])
        #expect(repeating.take("Review the diff.") == [Out]())
        // Nothing heard is nothing said.
        var silent = PhraseTracker()
        #expect(silent.take("  ") == [Out]())
        #expect(silent.take("", utteranceEnded: true) == [Out]())
        #expect(silent.finish().isEmpty)
    }

    @Test func editingByHandKeepsWhatWasBeingHeard() {
        var said = DictationTranscript()
        said.endPhrase("Kör testerna")
        said.hear("och pusha")
        said.edit("Kör alla testerna och pusha")
        #expect(said.settled == "Kör alla testerna och pusha" && said.hearing.isEmpty)
        said.hear("sen")
        #expect(said.text == "Kör alla testerna och pusha sen")
        said.edit("")
        #expect(said.isEmpty)
        said.edit("  \n ")
        #expect(said.isEmpty)
    }

    @Test func spokenTextJoinsExistingText() {
        #expect(DictationTranscript.join("", "hello") == "hello")
        #expect(DictationTranscript.join("Review this.", "Then test") == "Review this. Then test")
        #expect(DictationTranscript.join("Review this.\n", "Then test") == "Review this.\nThen test")
        #expect(DictationTranscript.join("Review this. ", "Then test") == "Review this. Then test")
        // In the middle of a text: a space on each side where words would run together, and no more.
        #expect(DictationTranscript.insert("carefully", between: "Review", and: " the diff.") == "Review carefully the diff.")
        #expect(DictationTranscript.insert("carefully", between: "Review ", and: "the diff.") == "Review carefully the diff.")
        #expect(DictationTranscript.insert("twice", between: "Review the diff", and: ".") == "Review the diff twice.")
        #expect(DictationTranscript.insert("First.", between: "", and: "Review.") == "First. Review.")
        #expect(DictationTranscript.insert("Last.", between: "Review.", and: "") == "Review. Last.")
        #expect(DictationTranscript.insert("", between: "Rev", and: "iew") == "Review")
        // A mark that opens something is not a closing one: a variable, a bracket, a quote keep their space.
        #expect(DictationTranscript.insert("now", between: "Run ", and: "{{command}}") == "Run now {{command}}")
        #expect(DictationTranscript.insert("carefully", between: "Review ", and: "(the diff)") == "Review carefully (the diff)")
        #expect(DictationTranscript.insert("it", between: "(check ", and: ")") == "(check it)")
        #expect(DictationTranscript.insert("say", between: "", and: "“hello”") == "say “hello”")
        #expect(DictationTranscript.insert("fix", between: "", and: "\nnext line") == "fix\nnext line")
        #expect(DictationTranscript.join("kept", "") == "kept")
        #expect(DictationTranscript(settled: "Start").text == "Start")
    }

    @Test func languageIsTheChosenOneOrTheMacsOwn() {
        let supported = ["en-GB", "en-US", "sv-SE", "de-DE"]
        #expect(DictationLanguage.pick(chosen: "sv-SE", preferred: ["en-US"], supported: supported) == "sv-SE")
        // Written the other way, or for a region that is not offered: the same language still.
        #expect(DictationLanguage.pick(chosen: "sv_SE", preferred: [], supported: supported) == "sv-SE")
        #expect(DictationLanguage.pick(chosen: "sv-FI", preferred: ["en-US"], supported: supported) == "sv-SE")
        // Nothing chosen: what the Mac is set to, in its order.
        #expect(DictationLanguage.pick(chosen: "", preferred: ["fi-FI", "en-US", "sv-SE"], supported: supported) == "en-US")
        #expect(DictationLanguage.pick(chosen: "", preferred: ["en"], supported: supported) == "en-GB")
        #expect(DictationLanguage.pick(chosen: "xx", preferred: ["fi"], supported: supported) == "en-GB")
        #expect(DictationLanguage.pick(chosen: "sv-SE", preferred: [], supported: []) == nil)
        // Offered: one entry per language asked for, and only what works.
        #expect(DictationLanguage.offered(preferred: ["de-AT", ""], always: ["sv-SE"], supported: supported + ["fr-FR"]) == ["de-DE", "sv-SE"])
        // English as set on a Swedish Mac (en-SE) is not a region that can be recognized: the usual one stands in.
        #expect(DictationLanguage.offered(preferred: ["en-SE", "sv-SE"], always: ["sv-SE", "en-US"], supported: ["en-ID", "en-PH", "en-US", "sv-SE"]) == ["en-US", "sv-SE"])
        #expect(DictationLanguage.offered(preferred: ["en-GB"], always: ["en-US"], supported: ["en-GB", "en-US"]) == ["en-GB"])
        #expect(DictationLanguage.offered(preferred: ["en-SE"], always: [], supported: ["en-PH", "en-ID"]) == ["en-ID"])
        // Swedish is not there when it does not work on this Mac.
        #expect(DictationLanguage.offered(preferred: ["en-SE", "sv-SE"], always: ["sv-SE", "en-US"], supported: ["en-US"]) == ["en-US"])
        #expect(DictationLanguage.offered(preferred: ["sv-SE"], always: [], supported: []).isEmpty)
    }

    @Test func languageIsASetting() {
        #expect(Settings().dictationLanguage.isEmpty)
        #expect(ConfigFile.parse("dictation-language = sv-SE\n").settings.dictationLanguage == "sv-SE")
        #expect(ConfigFile.parse("dictation-language = not a language!\n").diagnostics.count == 1)
    }
}

@Suite struct DictationProblemTests {
    @Test func dictationTurnedOffIsRecognized() {
        #expect(DictationProblemKind.dictationOff(domain: "kAFAssistantErrorDomain", description: "Siri and Dictation are disabled"))
        #expect(DictationProblemKind.dictationOff(domain: "Other", description: "Siri and Dictation are disabled"))
        #expect(DictationProblemKind.dictationOff(domain: "kAFAssistantErrorDomain", description: "Siri och diktering är avstängda"))
        #expect(!DictationProblemKind.dictationOff(domain: "kAFAssistantErrorDomain", description: "No speech detected"))
        #expect(!DictationProblemKind.dictationOff(domain: "NSURLErrorDomain", description: "The network connection was lost"))
    }
}
