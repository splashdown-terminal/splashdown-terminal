@testable import SplashdownCore
import Foundation
import Testing

@Suite struct PromptLibraryTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func foldersNestAndKeepTheirPromptsTogether() {
        var library = PromptLibrary()
        let work = library.addFolder(name: "Work")
        let reviews = library.addFolder(name: "Reviews", parentID: work.id)
        let deep = library.addFolder(name: "Security", parentID: reviews.id)
        let home = library.addFolder(name: "Home")
        // Names are unique among siblings only; blank names get a default.
        do { let made = library.addFolder(name: "work"); #expect(made.name == "work 2") }
        do { let made = library.addFolder(name: "Work", parentID: home.id); #expect(made.name == "Work") }
        do { let made = library.addFolder(name: "  "); #expect(made.name == "New Folder") }
        do { let made = library.addFolder(name: "New Folder"); #expect(made.name == "New Folder 2") }
        do { let made = library.addFolder(name: "Orphan", parentID: "missing"); #expect(made.parentID == nil) }

        let a = library.addPrompt(title: "A", folderID: work.id, now: t0)
        let b = library.addPrompt(title: "B", folderID: deep.id, now: t0)
        let loose = library.addPrompt(title: "Loose", folderID: "missing", now: t0)
        #expect(loose.folderID == nil)
        #expect(library.prompts(in: .folder(work.id)).map(\.id) == [a.id, b.id])
        #expect(library.count(in: .folder(reviews.id)) == 1)
        #expect(library.count(in: .folder(home.id)) == 0)
        #expect(library.count(in: .all) == 3)
        #expect(library.path(of: deep.id) == "Work / Reviews / Security")
        #expect(library.path(of: nil) == "")
        #expect(library.descendants(of: work.id) == [reviews.id, deep.id])

        let rows = library.rows()
        #expect(rows.prefix(5).map(\.folder.name) == ["Home", "Work", "New Folder", "New Folder 2", "Orphan"])
        #expect(rows.first { $0.folder.id == deep.id }?.depth == 2)
        #expect(rows.first { $0.folder.id == work.id }?.hasChildren == true)
        #expect(rows.first { $0.folder.id == deep.id }?.hasChildren == false)
        #expect(rows.first { $0.id == deep.id } != nil)
        #expect(!library.rows(collapsed: [work.id]).contains { $0.folder.id == reviews.id })

        // Moving: never into itself or its own descendants.
        do { let moved = library.moveFolder(work.id, into: deep.id); #expect(!moved) }
        do { let moved = library.moveFolder(work.id, into: work.id); #expect(!moved) }
        do { let moved = library.moveFolder(work.id, into: "missing"); #expect(!moved) }
        do { let moved = library.moveFolder("missing", into: nil); #expect(!moved) }
        do { let moved = library.moveFolder(work.id, into: nil); #expect(!moved) }
        do { let moved = library.moveFolder(deep.id, into: nil); #expect(moved) }
        #expect(library.path(of: deep.id) == "Security")
        do { let moved = library.moveFolder(deep.id, into: home.id); #expect(moved) }
        #expect(library.path(of: deep.id) == "Home / Security")

        library.renameFolder(deep.id, to: "  Sec  ")
        #expect(library.folder(deep.id)?.name == "Sec")
        library.renameFolder(deep.id, to: "Work")
        #expect(library.folder(deep.id)?.name == "Work 2")
        library.renameFolder(deep.id, to: " ")
        library.renameFolder("missing", to: "x")
        #expect(library.folder(deep.id)?.name == "Work 2")

        // Deleting a folder takes the folders inside with it; their prompts can still be restored.
        library.deleteFolder(home.id, now: t0)
        library.deleteFolder("missing")
        #expect(library.folder(deep.id) == nil)
        #expect(library.prompt(b.id)?.deletedAt == t0)
        #expect(library.prompt(b.id)?.folderID == nil)
        #expect(library.prompts(in: .trash).map(\.id) == [b.id])
        #expect(library.prompt(a.id)?.deletedAt == nil)
    }

    @Test func promptsAreSortedSearchedAndTrashed() {
        var library = PromptLibrary()
        let folder = library.addFolder(name: "F")
        let old = library.addPrompt(title: "Zebra review", body: "check the stripes", now: t0)
        let mid = library.addPrompt(title: "", body: "\n  Apple pie recipe  \nsecond line", folderID: folder.id, now: t0.addingTimeInterval(10))
        let new = library.addPrompt(title: "Mango", body: "", now: t0.addingTimeInterval(20))
        #expect(mid.displayTitle == "Apple pie recipe")
        #expect(mid.preview == "Apple pie recipe second line")
        #expect(new.displayTitle == "Mango")
        #expect(SavedPrompt().displayTitle == "New Prompt")
        #expect(SavedPrompt(title: "  ", body: "   \n").displayTitle == "New Prompt")

        #expect(library.list(.all).map(\.id) == [new.id, mid.id, old.id])
        #expect(library.list(.all, sort: .created).map(\.id) == [new.id, mid.id, old.id])
        #expect(library.list(.all, sort: .title).map(\.id) == [mid.id, new.id, old.id])

        // Editing moves a prompt to the top of "Date Edited"; an edit that changes nothing does not.
        library.edit(mid.id, body: "Apple pie recipe", now: t0.addingTimeInterval(30))
        #expect(library.prompt(mid.id)?.updatedAt == t0.addingTimeInterval(30))
        library.edit(mid.id, title: "", body: "Apple pie recipe", now: t0.addingTimeInterval(99))
        #expect(library.prompt(mid.id)?.updatedAt == t0.addingTimeInterval(30))
        library.edit("missing", title: "x")
        #expect(library.list(.all).map(\.id) == [mid.id, new.id, old.id])

        // Search: titles fuzzily, text by what it contains; title matches first.
        #expect(library.list(.all, query: "zr").map(\.id) == [old.id])
        #expect(library.list(.all, query: "STRIPES").map(\.id) == [old.id])
        library.edit(new.id, body: "an apple a day")
        #expect(library.list(.all, query: "apple").map(\.id) == [mid.id, new.id])
        #expect(library.list(.all, query: "nothing-like-this").isEmpty)
        #expect(library.list(.folder(folder.id), query: " ").map(\.id) == [mid.id])

        // Used prompts.
        library.noteUsed(new.id, now: t0.addingTimeInterval(40))
        library.noteUsed(old.id, now: t0.addingTimeInterval(50))
        library.noteUsed(new.id, now: t0.addingTimeInterval(60))
        #expect(library.prompt(new.id)?.useCount == 2)
        #expect(library.list(.all, sort: .used).map(\.id) == [new.id, old.id, mid.id])

        // Duplicate, move, trash, restore, delete for good.
        let copy = library.duplicate(mid.id, now: t0.addingTimeInterval(70))
        #expect(copy?.title == "Apple pie recipe copy")
        #expect(copy?.folderID == folder.id)
        do { let none = library.duplicate("missing"); #expect(none == nil) }
        library.movePrompt(old.id, to: folder.id)
        #expect(library.prompt(old.id)?.folderID == folder.id)
        library.movePrompt(old.id, to: "missing")
        #expect(library.prompt(old.id)?.folderID == nil)

        library.trash(old.id, now: t0.addingTimeInterval(80))
        library.trash(old.id, now: t0.addingTimeInterval(999))
        library.trash(new.id, now: t0.addingTimeInterval(90))
        #expect(library.prompt(old.id)?.deletedAt == t0.addingTimeInterval(80))
        #expect(library.list(.trash).map(\.id) == [new.id, old.id])
        #expect(!library.list(.all).contains { $0.id == old.id })
        library.deleteForever(mid.id) // not in the trash: stays
        #expect(library.prompt(mid.id) != nil)
        library.restore(old.id)
        #expect(library.list(.all).contains { $0.id == old.id })
        library.movePrompt(new.id, to: folder.id) // moving out of the trash restores
        #expect(library.prompt(new.id)?.deletedAt == nil)
        library.trash(new.id)
        library.deleteForever(new.id)
        #expect(library.prompt(new.id) == nil)
        library.trash(old.id)
        library.emptyTrash()
        #expect(library.trashed.isEmpty)
        #expect(library.live.count == 2)
        #expect(Set(PromptSort.allCases.map(\.label)).count == 4)
        #expect(Set([PromptScope.all, .trash, .folder("x")].map(\.key)) == ["all", "trash", "folder:x"])
    }

    @Test func theLibrarySurvivesTheDiskAndBadFiles() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-prompts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = SplashdownPaths(home: dir).promptLibraryFile
        #expect(url.lastPathComponent == "prompt-library.json")

        // First launch: a few examples, with folders and variables.
        let starter = PromptLibrary.load(from: url, now: t0)
        #expect(starter.folders.map(\.name) == ["Examples", "Review"])
        #expect(starter.live.count == 3)
        #expect(starter.list(.all).first?.title == "Review my changes")
        #expect(starter.live.contains { !PromptTemplate.questions(in: $0.body).isEmpty })

        var library = PromptLibrary()
        let folder = library.addFolder(name: "Keep")
        let kept = library.addPrompt(title: "Kept", body: "text {{x}}", folderID: folder.id, now: t0)
        let recent = library.addPrompt(title: "Deleted yesterday", now: t0)
        let ancient = library.addPrompt(title: "Deleted long ago", now: t0)
        library.trash(recent.id, now: t0.addingTimeInterval(-86_400))
        library.trash(ancient.id, now: t0.addingTimeInterval(-31 * 86_400))
        try library.save(to: url)
        let loaded = PromptLibrary.load(from: url, now: t0)
        #expect(loaded.prompt(kept.id) == library.prompt(kept.id))
        #expect(loaded.prompt(recent.id) != nil)
        #expect(loaded.prompt(ancient.id) == nil) // past the 30 days
        #expect(loaded.folders.map(\.id) == library.folders.map(\.id))
        #expect(loaded.folder(folder.id)?.name == "Keep")

        // A hand-edited file with dangling references, duplicates and a loop is repaired.
        let broken = #"{"folders":[{"id":"a","name":"A","parentID":"b","createdAt":1},{"id":"b","name":"B","parentID":"a","createdAt":1},{"id":"a","name":"Dup","createdAt":1},{"id":"c","name":"C","parentID":"gone","createdAt":1},{"id":"d","name":"D","parentID":"d","createdAt":1}],"prompts":[{"id":"p","title":"P","body":"","folderID":"gone","pinned":false,"createdAt":1,"updatedAt":1,"useCount":0},{"id":"p","title":"P again","body":"","pinned":false,"createdAt":1,"updatedAt":1,"useCount":0}]}"#
        try Data(broken.utf8).write(to: url)
        let repaired = PromptLibrary.load(from: url, now: t0)
        #expect(repaired.folders.map(\.id) == ["a", "b", "c", "d"])
        #expect(repaired.folder("c")?.parentID == nil)
        #expect(repaired.folder("d")?.parentID == nil)
        #expect(repaired.rows().count == 4) // every folder is reachable again
        #expect(repaired.prompts.count == 1)
        #expect(repaired.prompts[0].folderID == nil)
        #expect(!repaired.path(of: "a").isEmpty)

        // Files from a version with fewer fields still load.
        let bare = try JSONStore.decoder().decode(PromptLibrary.self, from: Data("{}".utf8))
        #expect(bare.folders.isEmpty && bare.prompts.isEmpty && bare.footer.isEmpty)
        #expect(bare.layoutVersion == 1) // older than the folder repair, so it gets it

        // An unreadable file is put aside, not overwritten.
        try Data("not json".utf8).write(to: url)
        let fallback = PromptLibrary.load(from: url, now: t0)
        #expect(fallback.live.count == 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.contains { $0.hasPrefix("prompt-library.corrupt-") })
        #expect(!names.contains("prompt-library.json"))
    }

    @Test func savedPromptsAreInSearchEverything() {
        var library = PromptLibrary()
        let folder = library.addFolder(name: "Ops")
        let inner = library.addFolder(name: "Deploy", parentID: folder.id)
        let prompt = library.addPrompt(title: "Roll back", body: "revert the last release", folderID: inner.id, now: t0)
        library.addPrompt(title: "Loose", body: "", now: t0)
        let gone = library.addPrompt(title: "Gone")
        library.trash(gone.id)
        let items = library.searchItems()
        #expect(items.count == 2)
        #expect(items[0].target == .savedPrompt(prompt.id))
        #expect(items[0].subtitle == "Prompt Manager · Ops / Deploy")
        #expect(items[1].subtitle == "Prompt Manager")
        #expect(SearchEngine.search("release", in: items, category: .prompts).first?.item.title == "Roll back")
    }
}

@Suite struct PromptUseTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm")!
        return calendar
    }
    let locale = Locale(identifier: "en_GB")
    func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func aPromptSaysWhenItWentWhereAndWhetherItChangedSince() {
        var library = PromptLibrary()
        let prompt = library.addPrompt(title: "Review", body: "Review the diff", now: at(2026, 11, 23, 9, 0))
        #expect(library.prompt(prompt.id)?.lastUse == nil)
        let now = at(2026, 11, 23, 15, 0)

        // Typed into a session, Return not pressed.
        library.noteUsed(prompt.id, in: "api", submitted: false, now: at(2026, 11, 23, 13, 45))
        var use = library.prompt(prompt.id)!.lastUse!
        #expect(use == PromptUse(at: at(2026, 11, 23, 13, 45), session: "api", submitted: false, editedSince: false))
        #expect(use.short(now: now, calendar: calendar, locale: locale) == "Inserted 13:45")
        #expect(use.long(now: now, calendar: calendar, locale: locale) == "Inserted in “api” 13:45")
        #expect(use.explanation == "This prompt was typed into “api”; pressing Return there sends it.")

        // Sent.
        library.noteUsed(prompt.id, in: "api", submitted: true, now: at(2026, 11, 23, 13, 50))
        use = library.prompt(prompt.id)!.lastUse!
        #expect(use.short(now: now, calendar: calendar, locale: locale) == "Sent 13:50")
        #expect(use.long(now: now, calendar: calendar, locale: locale) == "Sent to “api” 13:50")

        // A new title is not a change to what was sent; new text is, until it is put back.
        library.edit(prompt.id, title: "Review it", now: at(2026, 11, 23, 14, 0))
        #expect(library.prompt(prompt.id)?.lastUse?.editedSince == false)
        library.edit(prompt.id, body: "Review the diff carefully", now: at(2026, 11, 23, 14, 1))
        use = library.prompt(prompt.id)!.lastUse!
        #expect(use.editedSince)
        #expect(use.short(now: now, calendar: calendar, locale: locale) == "Sent 13:50 · edited")
        #expect(use.long(now: now, calendar: calendar, locale: locale) == "Sent to “api” 13:50, edited since")
        #expect(use.explanation == "This prompt was sent to “api”. Its text has been edited since.")
        library.edit(prompt.id, body: "Review the diff", now: at(2026, 11, 23, 14, 2))
        #expect(library.prompt(prompt.id)?.lastUse?.editedSince == false)
        // Spaces and line breaks alone are not an edit, wherever they are added or removed.
        library.edit(prompt.id, body: "\n  Review  the\tdiff \n\n", now: at(2026, 11, 23, 14, 2))
        #expect(library.prompt(prompt.id)?.lastUse?.editedSince == false)
        library.edit(prompt.id, body: "Review\u{00A0}the\r\ndiff", now: at(2026, 11, 23, 14, 2))
        #expect(library.prompt(prompt.id)?.lastUse?.editedSince == false)
        library.edit(prompt.id, body: "Review the diff.\n", now: at(2026, 11, 23, 14, 2))
        #expect(library.prompt(prompt.id)?.lastUse?.editedSince == true)
        // A use recorded with the fingerprint of the whole text still reads as unchanged.
        var old = SavedPrompt(body: "a b\n", usedAt: at(2026, 11, 23, 14, 0), usedText: SavedPrompt.fingerprint("a b\n"))
        #expect(old.lastUse?.editedSince == false)
        old.body = "a c\n"
        #expect(old.lastUse?.editedSince == true)
        // Sending the edited text settles it again.
        library.edit(prompt.id, body: "Review everything", now: at(2026, 11, 23, 14, 3))
        library.noteUsed(prompt.id, in: "web", submitted: true, now: at(2026, 11, 23, 14, 4))
        #expect(library.prompt(prompt.id)?.lastUse == PromptUse(at: at(2026, 11, 23, 14, 4), session: "web"))

        // A copy has not gone anywhere.
        #expect(library.duplicate(prompt.id)?.lastUse == nil)
    }

    @Test func olderDaysAreNamed() {
        let now = at(2026, 11, 23, 15, 0)
        func when(_ date: Date) -> String { PromptUse.when(date, now: now, calendar: calendar, locale: locale) }
        #expect(when(at(2026, 11, 23, 0, 5)) == "00:05")
        #expect(when(at(2026, 11, 22, 23, 59)) == "yesterday 23:59")
        #expect(when(at(2026, 11, 21, 8, 30)) == "21 Nov 08:30")
        #expect(when(at(2026, 1, 2, 8, 30)) == "2 Jan 08:30")
        #expect(when(at(2025, 12, 31, 8, 30)) == "31 Dec 2025")
        // A clock that was ahead does not produce "tomorrow".
        #expect(when(at(2026, 11, 24, 7, 0)) == "07:00")
    }

    @Test func usesSavedBeforeThisWasRecordedStillRead() throws {
        // No session, no fingerprint: counted as sent, and edited when the prompt changed after it.
        let json = #"{"folders":[],"prompts":[{"id":"a","title":"A","body":"x","pinned":false,"createdAt":100,"updatedAt":100,"usedAt":200,"useCount":1},"#
            + #"{"id":"b","title":"B","body":"y","pinned":false,"createdAt":100,"updatedAt":300,"usedAt":200,"useCount":1,"usedIn":7}]}"#
        let library = try JSONDecoder().decode(PromptLibrary.self, from: Data(json.utf8))
        #expect(library.prompt("a")?.lastUse == PromptUse(at: Date(timeIntervalSinceReferenceDate: 200), session: nil, submitted: true, editedSince: false))
        #expect(library.prompt("b")?.lastUse?.editedSince == true)
        #expect(library.prompt("b")?.lastUse?.session == nil) // a value of the wrong kind is passed over
        #expect(library.prompt("a")?.lastUse?.long(now: Date(timeIntervalSinceReferenceDate: 260), calendar: calendar, locale: locale) == "Sent 01:03")
        #expect(SavedPrompt.fingerprint("abc") == SavedPrompt.fingerprint("abc") && SavedPrompt.fingerprint("abc") != SavedPrompt.fingerprint("abd"))
        #expect(SavedPrompt.fingerprint("") == "0-cbf29ce484222325")
    }
}

@Suite struct PromptTemplateTests {
    @Test func variablesAreFoundOnceInOrder() {
        let text = "Deploy {{service}} to {{ env : staging | production }} from {{branch=main}}; again {{service}} and {{branch}}."
        let variables = PromptTemplate.variables(in: text)
        #expect(variables.map(\.name) == ["service", "env", "branch"])
        #expect(variables.map(\.id) == ["service", "env", "branch"])
        #expect(variables[1].options == ["staging", "production"])
        #expect(variables[1].defaultValue == "staging")
        #expect(variables[2].defaultValue == "main")
        // The default may be given on a later mention.
        #expect(PromptTemplate.variables(in: "{{a}} {{a=late}}") == [PromptVariable(name: "a", defaultValue: "late")])
        // Not variables: code that merely contains braces, bad names, an escaped opener, an unclosed one.
        for text in ["{{ }}", "{{1st}}", "{{two words}}", "{{a.b}}", "{{pick:}}", "{{pick: | }}", "\\{{literal}}", "{{open", "{ {x} }", "f({{\n}})"] {
            #expect(PromptTemplate.variables(in: text).isEmpty, "\(text)")
        }
        #expect(PromptTemplate.variables(in: "{{bad name}} then {{good_one-2}}").map(\.name) == ["good_one-2"])
        #expect(PromptTemplate.variables(in: "{{{{x}}").map(\.name) == ["x"])
    }

    @Test func fillingUsesContextThenAnswersThenDefaults() {
        let text = "On {{git_branch}} in {{cwd}}: fix {{what}} ({{depth:quick|deep}}, ticket {{ticket=none}}). Clipboard: {{clipboard}} \\{{kept}}"
        let context = PromptContext(["git_branch": "main", "cwd": "~/app", "clipboard": "boom"])
        #expect(PromptTemplate.questions(in: text, context: context).map(\.name) == ["what", "depth", "ticket"])
        #expect(PromptTemplate.questions(in: text).count == 6)
        let filled = PromptTemplate.fill(text, values: ["what": "the login", "depth": "deep", "ticket": ""], context: context)
        #expect(filled == "On main in ~/app: fix the login (deep, ticket none). Clipboard: boom {{kept}}")
        // Nothing answered: defaults where there are any, the rest stays as written.
        #expect(PromptTemplate.fill("{{a}} {{b=two}} {{c:x|y}}") == "{{a}} two x")
        // Answered with nothing and no default: left out.
        #expect(PromptTemplate.fill("[{{a}}]", values: ["a": ""]) == "[]")
        // Values are not expanded again.
        #expect(PromptTemplate.fill("{{a}}", values: ["a": "{{b}}", "b": "no"]) == "{{b}}")
        #expect(PromptTemplate.render("  hello {{a}}\n\n \n", values: ["a": "you"]) == "  hello you")
        #expect(PromptTemplate.render("plain") == "plain")
        #expect(PromptTemplate.approximateTokens("") == 0)
        #expect(PromptTemplate.approximateTokens("a") == 1)
        #expect(PromptTemplate.approximateTokens(String(repeating: "x", count: 400)) == 100)
        #expect(PromptContext.builtIn.contains("clipboard"))
        #expect(PromptContext() == PromptContext([:]))
    }

    @Test func theTextAfterEachPromptGoesWithEveryPrompt() throws {
        var library = PromptLibrary()
        #expect(!library.addsFooter)
        #expect(library.composed("Lorem ipsum") == "Lorem ipsum")
        library.footer = "  Before complete, review code changes and ensure test coverage. After complete, merge to main\n\n"
        #expect(library.addsFooter)
        #expect(library.composed("Lorem ipsum…\n") == """
        Lorem ipsum…

        Before complete, review code changes and ensure test coverage. After complete, merge to main
        """)
        // An empty prompt stays empty, so "This prompt is empty" still applies; only blanks add nothing.
        #expect(library.composed("\n") == "")
        #expect(library.composed("   ") == "   ")
        // Switched off, the text is kept but left out.
        library.footerOn = false
        #expect(!library.addsFooter && library.composed("Do it") == "Do it")
        #expect(library.footer.hasPrefix("  Before complete"))
        library.footerOn = true
        library.footer = "   \n"
        #expect(!library.addsFooter && library.composed("Do it") == "Do it")
        // Variables in it are filled in with the prompt's.
        library.footer = "Then push {{git_branch}}."
        let text = library.composed("Fix {{what}}")
        #expect(PromptTemplate.questions(in: text, context: PromptContext(["git_branch": "main"])).map(\.name) == ["what"])
        #expect(PromptTemplate.render(text, values: ["what": "it"], context: PromptContext(["git_branch": "main"])) == "Fix it\n\nThen push main.")

        // Kept on disk, with its switch.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-after-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("prompt-library.json")
        library.footerOn = false
        try library.save(to: url)
        let loaded = PromptLibrary.load(from: url)
        #expect(loaded.footer == library.footer && !loaded.footerOn)
        // A library saved before the switch existed has it on.
        #expect(try JSONDecoder().decode(PromptLibrary.self, from: Data(#"{"footer":"f"}"#.utf8)).addsFooter)
    }

    /// "Before each prompt" is gone. A file that still has it loads, nothing is put before prompts,
    /// and the next save leaves it out.
    @Test func aLibraryThatStillHasTextBeforeEachPromptLoadsWithoutIt() throws {
        let json = #"{"folders":[],"prompts":[],"header":"Use max effort","headerOn":true,"footer":"Then merge","footerOn":true}"#
        let library = try JSONDecoder().decode(PromptLibrary.self, from: Data(json.utf8))
        #expect(library.composed("Do it") == "Do it\n\nThen merge")
        let saved = String(decoding: try JSONEncoder().encode(library), as: UTF8.self)
        #expect(!saved.contains("header") && !saved.contains("Use max effort") && saved.contains("Then merge"))
        // Only the old text, switched on: nothing is added any more.
        let onlyBefore = try JSONDecoder().decode(PromptLibrary.self, from: Data(#"{"header":"h"}"#.utf8))
        #expect(!onlyBefore.addsFooter && onlyBefore.composed("Do it") == "Do it")
    }

    @Test func ownFoldersComeOutOfTheExamplesFolderOnce() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-examples-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("prompt-library.json")
        // As the old New Folder button left it: every folder made inside Examples, one name clashing at the top.
        let old = #"{"folders":[{"id":"e","name":"Examples","createdAt":1},{"id":"r","name":"Review","parentID":"e","createdAt":1},{"id":"b","name":"Bugs","parentID":"e","createdAt":1},{"id":"n","name":"Inner","parentID":"b","createdAt":1},{"id":"t","name":"Bugs","createdAt":1}],"prompts":[{"id":"p","title":"P","body":"x","folderID":"b","pinned":false,"createdAt":1,"updatedAt":1,"useCount":0}]}"#
        try Data(old.utf8).write(to: url)
        var library = PromptLibrary.load(from: url, now: t0)
        #expect(library.layoutVersion == 2)
        #expect(library.folder("b")?.parentID == nil)
        #expect(library.folder("b")?.name == "Bugs 2")
        #expect(library.folder("n")?.parentID == "b") // folders inside them come along
        #expect(library.folder("r")?.parentID == "e") // the example's own stays
        #expect(library.prompt("p")?.folderID == "b")
        // Examples is a folder like any other: it can be deleted.
        library.deleteFolder("e", now: t0)
        #expect(library.folder("e") == nil && library.folder("r") == nil && library.folder("b") != nil)

        // Done once: a folder put inside Examples later stays there.
        var fresh = PromptLibrary.starter(now: t0)
        let examples = try #require(fresh.folders.first { $0.name == "Examples" })
        let mine = fresh.addFolder(name: "Mine", parentID: examples.id)
        try fresh.save(to: url)
        #expect(PromptLibrary.load(from: url, now: t0).folder(mine.id)?.parentID == examples.id)
    }
}
