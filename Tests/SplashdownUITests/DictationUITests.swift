import SplashdownCore
import Foundation
import Testing

private extension AppDriver {
    var dictation: [String: Any] { state["dictation"] as? [String: Any] ?? [:] }
    var dictationPhase: String { dictation["phase"] as? String ?? "" }
    var dictatedText: String { dictation["text"] as? String ?? "" }
    /// What a person would say into the microphone: a phrase still being heard, or one that is over.
    @discardableResult func say(_ text: String, end: Bool = false) -> Bool {
        (try? call(["cmd": "speak", "text": text, "end": end])["ok"] as? Bool) ?? false
    }
    var responder: String { (try? call(["cmd": "focusedText"])["class"] as? String) ?? "" }
    var body: String { (state["prompts"] as? [[String: Any]] ?? []).first { $0["title"] as? String == "Spoken" }?["body"] as? String ?? "" }
}

@Suite struct DictationUITests {
    @Test func wordsSpokenIntoASessionAreCheckedBeforeTheyAreTyped() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        let shell = await app.newShell()

        // Nothing listens until asked.
        #expect(app.dictation.isEmpty)
        #expect(!app.say("nobody hears this"))

        // The button starts listening for the focused session; the words wait in a bar under it.
        await app.click("toolbar.dictate") { app.dictationPhase == "listening" }
        #expect(app.dictation["target"] as? String == "session:" + shell)
        await app.wait("the bar has the keyboard") { !app.bool("firstResponderIsTerminal") }
        app.say("echo spoken")
        await app.wait("heard so far") { app.dictatedText == "echo spoken" }
        app.say("echo spoken-$((6*7))", end: true)
        await app.wait("phrase over") { app.dictatedText == "echo spoken-$((6*7))" }
        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/dictation-session.png"]) }
        // Nothing has reached the shell yet.
        #expect(!app.screen().joined(separator: "\n").contains("spoken"))

        // The shortcut pauses and resumes the microphone; the words stay.
        app.key("m", "cmd", "shift")
        await app.wait("paused") { app.dictationPhase == "paused" }
        #expect(!app.say("said while paused"))
        app.key("m", "cmd", "shift")
        await app.wait("listening again") { app.dictationPhase == "listening" }
        app.say("&& echo more", end: true)
        await app.wait("second phrase") { app.dictatedText == "echo spoken-$((6*7)) && echo more" }

        // Insert types it into the session without sending it; the terminal has the keyboard again.
        await app.click("dictation.insert") { app.dictation.isEmpty }
        #expect(await app.waitScreen("echo spoken-$((6*7)) && echo more"))
        await app.wait("keyboard in the shell") { app.string("keyboardSession") == shell }
        #expect(!app.screen().joined(separator: "\n").contains("spoken-42"))
        app.enter()
        #expect(await app.waitScreen("spoken-42"))

        // Send types it and presses Return.
        app.key("m", "cmd", "shift")
        await app.wait("listening") { app.dictationPhase == "listening" }
        app.say("echo sent-$((2*4))", end: true)
        await app.wait("heard") { app.dictatedText == "echo sent-$((2*4))" }
        await app.click("dictation.send") { app.dictation.isEmpty }
        #expect(await app.waitScreen("sent-8"))

        // Discard throws the words away.
        await app.click("toolbar.dictate") { app.dictationPhase == "listening" }
        app.say("echo never-typed", end: true)
        await app.wait("heard") { app.dictatedText == "echo never-typed" }
        await app.click("dictation.cancel") { app.dictation.isEmpty }
        await app.wait("keyboard back in the shell") { app.string("keyboardSession") == shell }
        #expect(!app.screen().joined(separator: "\n").contains("never-typed"))

        // A problem with the microphone is told in the bar, and what was said is kept.
        await app.click("toolbar.dictate") { app.dictationPhase == "listening" }
        app.say("echo kept", end: true)
        _ = try app.call(["cmd": "speak", "fail": "Splashdown may not use the microphone."])
        await app.wait("problem shown") { app.dictationPhase == "failed" && app.dictation["problem"] as? String == "Splashdown may not use the microphone." }
        #expect(app.dictatedText == "echo kept")
        await app.wait("problem on screen") { ((try? app.call(["cmd": "ids"]))?["ids"] as? [String: Any])?["dictation.problem"] != nil }
        await app.click("dictation.cancel") { app.dictation.isEmpty }
    }

    @Test func wordsSpokenIntoAPromptBecomeItsText() async throws {
        let app = try await AppDriver.start()
        defer { app.cleanup() }
        _ = await app.newShell()
        _ = try app.call(["cmd": "seed", "prompts": [["Spoken", "Review the diff."]]])
        await app.click("toolbar.prompts") { app.bool("showPrompts") }
        await app.click("prompts.row.Spoken") { app.string("selectedPrompt") == "Spoken" }

        // With a prompt open, dictation goes into the prompt: the words are added as they are heard.
        await app.click("prompt.dictate") { app.dictationPhase == "listening" }
        #expect(app.dictation["target"] as? String == "prompt:Spoken")
        app.say("Then run")
        await app.wait("heard so far") { app.body == "Review the diff. Then run" }
        app.say("Then run the tests.", end: true)
        await app.wait("phrase over") { app.body == "Review the diff. Then run the tests." }
        app.say("Report", end: false)
        app.say("Report what failed.", end: true)
        await app.wait("second phrase") { app.body == "Review the diff. Then run the tests. Report what failed." }

        if let shot = ProcessInfo.processInfo.environment["SPLASHDOWN_SHOT_DIR"] { _ = try? app.call(["cmd": "snapshot", "path": shot + "/dictation-prompt.png"]) }
        // Only languages installed for dictation on this Mac are offered, and listened for.
        #expect(app.dictation["language"] as? String == "en-US")
        #expect(app.dictation["languages"] as? [String] == ["en-US", "sv-SE"])
        _ = try app.call(["cmd": "speak", "missing": ["sv-SE"]])
        await app.wait("Swedish not offered") { app.dictation["languages"] as? [String] == ["en-US"] }
        _ = try app.call(["cmd": "speak", "missing": ["en-US"]])
        await app.wait("English not offered") { app.dictation["languages"] as? [String] == ["sv-SE"] }
        _ = try app.call(["cmd": "speak", "missing": []])

        // Done stops listening; the words stay in the prompt.
        await app.click("prompt.dictation.done") { app.dictation.isEmpty }
        #expect(app.body == "Review the diff. Then run the tests. Report what failed.")
        #expect(!app.say("too late"))

        // The toolbar button and the shortcut dictate into the open prompt too; leaving the manager ends it.
        await app.click("toolbar.dictate") { app.dictationPhase == "listening" && app.dictation["target"] as? String == "prompt:Spoken" }
        app.say("Be brief.", end: true)
        await app.wait("added") { app.body.hasSuffix("Report what failed. Be brief.") }
        await app.click("prompt.dictation.done") { app.dictation.isEmpty }

        // With the cursor in the text the words go in there, not at the end.
        _ = try app.call(["cmd": "promptEdit", "prompt": "Spoken", "body": "Review the diff."])
        // Return in the title puts the keyboard in the text.
        await app.click("prompt.title") { app.responder.contains("FieldEditor") || app.bool("typingInTextField") }
        app.enter()
        await app.wait("text has the keyboard") { app.responder.contains("TextView") && !app.responder.contains("FieldEditor") }
        app.key("up", "cmd") // to the start
        for _ in 0..<6 { app.key("right") } // after "Review"
        await app.click("prompt.dictate") { app.dictationPhase == "listening" }
        app.say("very")
        await app.wait("heard in the middle") { app.body == "Review very the diff." }
        app.say("very carefully", end: true)
        await app.wait("in the middle") { app.body == "Review very carefully the diff." }
        // Typing carries on right after the words, and so does what is said next.
        app.type("!")
        await app.wait("typed after the words") { app.body == "Review very carefully! the diff." }
        app.say("Twice.", end: true)
        await app.wait("goes on from the cursor") { app.body == "Review very carefully! Twice. the diff." }
        // The cursor put somewhere else between two phrases: the words follow it.
        app.key("up", "cmd")
        await app.wait("cursor at the start") { ((try? app.call(["cmd": "focusedText"]))?["selection"] as? [Int]) == [0, 0] }
        app.say("First.", end: true)
        await app.wait("words at the cursor's new place") { app.body == "First. Review very carefully! Twice. the diff." }
        _ = try app.call(["cmd": "promptEdit", "prompt": "Spoken", "body": "Review very carefully! Twice. the diff."])
        await app.wait("text put back") { ((try? app.call(["cmd": "focusedText"]))?["text"] as? String) == app.body }
        app.key("up", "cmd")
        for _ in 0..<29 { app.key("right") } // after "Twice."
        // A selection is replaced by what is said.
        await app.click("prompt.dictation.done") { app.dictation.isEmpty }
        for _ in 0..<6 { app.key("left", "shift") } // "Twice."
        await app.wait("selected") { ((try? app.call(["cmd": "focusedText"]))?["selection"] as? [Int]) == [23, 6] }
        await app.click("prompt.dictate") { app.dictationPhase == "listening" }
        // What is selected stays until there is a word to put in its place: listening alone removes nothing.
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(app.body == "Review very carefully! Twice. the diff.")
        await app.click("prompt.dictation.mic") { app.dictationPhase == "paused" }
        #expect(app.body == "Review very carefully! Twice. the diff.")
        await app.click("prompt.dictation.mic") { app.dictationPhase == "listening" }
        app.say("Then again.", end: true)
        await app.wait("selection replaced") { app.body == "Review very carefully! Then again. the diff." }

        // Escape first leaves the text, then closes the manager.
        app.key("escape")
        await app.wait("out of the text") { !app.responder.contains("TextView") }
        app.key("escape")
        await app.wait("manager closed, microphone off") { !app.bool("showPrompts") && app.dictation.isEmpty }
        #expect(app.body == "Review very carefully! Then again. the diff.")

        // Deleting the prompt that is being dictated into turns the microphone off.
        await app.click("toolbar.prompts") { app.bool("showPrompts") }
        await app.click("prompts.row.Spoken") { app.string("selectedPrompt") == "Spoken" }
        await app.click("prompt.dictate") { app.dictationPhase == "listening" }
        await app.click("prompt.delete") { (app.state["prompts"] as? [[String: Any]] ?? []).first { $0["title"] as? String == "Spoken" }?["deleted"] as? Bool == true }
        await app.wait("microphone off") { app.dictation.isEmpty }
        #expect(!app.say("too late"))
    }
}
