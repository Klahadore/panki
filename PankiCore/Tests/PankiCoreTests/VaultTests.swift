import Foundation
import Testing
@testable import PankiCore

/// A scratch folder that is removed when the test ends.
final class ScratchFolder {
    let url: URL
    let cache: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("panki-tests-\(UUID().uuidString)", isDirectory: true)
        url = base.appendingPathComponent("Cards", isDirectory: true)
        cache = base.appendingPathComponent("cache.sqlite")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func vault(device: String = "mac", cache: URL? = nil) throws -> Vault {
        try Vault(root: url, deviceID: device, cacheURL: cache ?? self.cache, usesTrash: false)
    }

    func write(_ text: String, to path: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }
}

@Suite struct VaultTests {
    let folder: ScratchFolder
    let vault: Vault
    let deck: Deck
    /// Midday local time, so "today" is unambiguous whatever the time zone.
    let now: Date

    init() throws {
        folder = try ScratchFolder()
        vault = try folder.vault()
        deck = try vault.createDeck(name: "Test")
        now = Calendar.current.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 12))!
    }

    // MARK: Files

    @Test func aNoteIsAPlainMarkdownFile() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        #expect(note.path == "Test/20270310-120000.md")
        #expect(try folder.read(note.path) == "Q\n---\nA\n")
        #expect(try vault.cards(noteID: note.id).map(\.key) == ["20270310-120000#0"])

        // Notes made in the same second still get their own files.
        let second = try vault.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        #expect(second.stem == "20270310-120000-002")
        #expect(try vault.cards(noteID: second.id).map(\.ordinal) == [1, 2])
        #expect(try vault.noteCount(deckID: deck.id) == 2)
    }

    @Test func foldersAreDecksAndFilesAreNotes() throws {
        try folder.write("Hola\n---\nHello", to: "Spanish/hola.md")
        try folder.write("Adiós\n---\nGoodbye\n", to: "Spanish/Verbs/adios.md")
        try folder.write("just some notes", to: "Spanish/ideas.md")
        try folder.write("not markdown", to: "Spanish/readme.txt")
        try folder.write("hidden\n---\nfile", to: ".obsidian/hidden.md")
        try folder.write("an image", to: "media/picture.md")
        #expect(try vault.sync())
        #expect(try !vault.sync())

        #expect(try vault.decks().map(\.path) == ["", "Spanish", "Spanish/Verbs", "Test"])
        let spanish = try vault.deck(path: "Spanish")
        #expect(spanish.name == "Spanish")
        #expect(try vault.deck(path: "Spanish/Verbs").depth == 1)
        #expect(try vault.decks()[0].name == "Cards")

        // A file that isn't a card yet is listed but never studied.
        let listed = try vault.notes(deckID: spanish.id)
        #expect(Set(listed.map(\.note.stem)) == ["adios", "hola", "ideas"])
        #expect(try vault.noteCount(deckID: vault.deck(path: "Spanish/Verbs").id) == 1)
        #expect(listed.first { $0.note.stem == "ideas" }?.cardCount == 0)
        // A deck's counts include the decks inside it.
        #expect(try vault.counts(deckID: spanish.id, now: now).new == 2)
        #expect(try vault.counts(deckID: vault.decks()[0].id, now: now).new == 2)
    }

    @Test func frontMatterIsNotPartOfTheCard() throws {
        try folder.write("---\ntags: [spanish]\n---\nHola\n---\nHello\n", to: "Test/hola.md")
        try vault.sync()
        let item = try #require(try vault.nextCard(deckID: deck.id, now: now))
        #expect(item.face.front == "Hola")
        #expect(item.face.back == "Hello")
    }

    @Test func editsMadeOutsideTheAppArePickedUp() throws {
        let note = try vault.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        let answered = try vault.answer(try vault.cards(noteID: note.id)[0], .easy, now: now)

        try folder.write("{{one}}, {{two}} and {{three}}", to: note.path)
        try vault.sync()
        let cards = try vault.cards(noteID: note.id)
        #expect(cards.map(\.ordinal) == [1, 2, 3])
        #expect(cards[0].state == .review)
        #expect(cards[0].due == answered.due)

        try FileManager.default.removeItem(at: vault.fileURL(for: note))
        try vault.sync()
        #expect(throws: VaultError.notFound) { try vault.note(id: note.id) }
    }

    @Test func movingOrRenamingAFileKeepsItsSchedule() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let answered = try vault.answer(try vault.cards(noteID: note.id)[0], .easy, now: now)
        let other = try vault.createDeck(name: "Other")

        // Moved to another deck with the same file name.
        try FileManager.default.moveItem(
            at: vault.fileURL(for: note), to: folder.url.appendingPathComponent("Other/\(note.stem).md"))
        try vault.sync()
        var moved = try #require(try vault.notes(deckID: other.id).first)
        #expect(try vault.noteCount(deckID: deck.id) == 0)
        #expect(try vault.cards(noteID: moved.note.id)[0].due == answered.due)

        // Renamed: recognised by its unchanged contents.
        try FileManager.default.moveItem(
            at: vault.fileURL(for: moved.note), to: folder.url.appendingPathComponent("Other/capital.md"))
        try vault.sync()
        moved = try #require(try vault.notes(deckID: other.id).first)
        #expect(moved.note.stem == "capital")
        let card = try vault.cards(noteID: moved.note.id)[0]
        #expect(card.state == .review)
        #expect(card.due == answered.due)

        // The rename is in the log, so a rebuilt cache agrees.
        let rebuilt = try folder.vault(cache: folder.cache.appendingPathExtension("2"))
        let again = try #require(try rebuilt.notes(deckID: rebuilt.deck(path: "Other").id).first)
        #expect(try rebuilt.cards(noteID: again.note.id)[0].due == answered.due)
    }

    @Test func filesWithTheSameNameAreReported() throws {
        try folder.write("A\n---\nB", to: "Test/same.md")
        try folder.write("C\n---\nD", to: "Zeta/same.md")
        try vault.sync()
        #expect(vault.duplicateFiles == ["Zeta/same.md"])
        #expect(try vault.noteCount(deckID: deck.id) == 1)
    }

    // MARK: Notes and decks

    @Test func incompleteNotesAreRejected() throws {
        #expect(throws: VaultError.incompleteNote) {
            try vault.addNote(deckID: deck.id, text: "no answer here")
        }
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA")
        #expect(throws: VaultError.incompleteNote) { try vault.updateNote(id: note.id, text: "Q") }
        #expect(try vault.note(id: note.id).text == "Q\n---\nA")
    }

    @Test func editingRewritesTheFile() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        try vault.updateNote(id: note.id, text: "Q\n---\nBetter answer")
        #expect(try folder.read(note.path) == "Q\n---\nBetter answer\n")
        #expect(try !vault.sync())
    }

    @Test func deletingRemovesTheFilesButKeepsHistory() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let card = try vault.cards(noteID: note.id)[0]
        let answered = try vault.answer(card, .easy, now: now)
        try vault.deleteNote(id: note.id)
        #expect(!folder.exists(note.path))
        #expect(throws: VaultError.notFound) { try vault.card(id: card.id) }

        // Putting the file back brings its schedule with it.
        try folder.write("Q\n---\nA\n", to: note.path)
        try vault.sync()
        let restored = try #require(try vault.notes(deckID: deck.id).first)
        #expect(try vault.cards(noteID: restored.note.id)[0].due == answered.due)

        try vault.deleteDeck(id: deck.id)
        #expect(!folder.exists("Test"))
        #expect(try vault.decks().map(\.path) == [""])
    }

    @Test func decksAreFoldersWithOptionalSettings() throws {
        #expect(throws: VaultError.invalidName) { try vault.createDeck(name: "   ") }
        #expect(throws: VaultError.invalidName) { try vault.createDeck(name: ".hidden") }
        #expect(throws: VaultError.invalidName) { try vault.createDeck(name: "media") }
        #expect(throws: VaultError.nameTaken) { try vault.createDeck(name: "Test") }
        #expect(try vault.createDeck(name: "Languages/Spanish").path == "Languages/Spanish")
        #expect(!folder.exists("Test/deck.json"))

        try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        var changed = deck
        changed.name = "  Renamed "
        changed.newPerDay = 5
        changed.desiredRetention = 0.85
        let saved = try vault.updateDeck(changed)
        #expect(saved.path == "Renamed")
        #expect(saved.newPerDay == 5)
        #expect(saved.desiredRetention == 0.85)
        #expect(folder.exists("Renamed/deck.json"))
        #expect(!folder.exists("Test"))
        #expect(try vault.noteCount(deckID: saved.id) == 1)

        // Back to the defaults: no settings file is left behind.
        var reset = saved
        reset.newPerDay = Deck.defaultNewPerDay
        reset.desiredRetention = Deck.defaultRetention
        try vault.updateDeck(reset)
        #expect(!folder.exists("Renamed/deck.json"))
    }

    @Test func searchFiltersNotesNewestFirst() throws {
        try vault.addNote(deckID: deck.id, text: "Capital of France\n---\nParis", now: now)
        try vault.addNote(deckID: deck.id, text: "Capital of Peru\n---\nLima", now: now.addingTimeInterval(60))
        #expect(try vault.notes(deckID: deck.id).map { NoteParser.summary($0.note.text).subtitle } == ["Lima", "Paris"])
        #expect(try vault.notes(deckID: deck.id, search: "pARIS").count == 1)
        #expect(try vault.notes(deckID: deck.id, search: "100%").isEmpty)
    }

    @Test func mediaIsStoredOncePerContent() throws {
        let first = try vault.saveMedia(Data([1, 2, 3]), fileExtension: "PNG")
        let second = try vault.saveMedia(Data([1, 2, 3]), fileExtension: "png")
        #expect(first == second)
        #expect(first.hasSuffix(".png"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.mediaDirectory.path).count == 1)
        // The media folder is not a deck.
        try vault.sync()
        #expect(try vault.decks().map(\.path) == ["", "Test"])
    }

    // MARK: Studying

    @Test func queueShowsNewCardsInOrderAndRespectsTheDailyLimit() throws {
        var limited = deck
        limited.newPerDay = 2
        try vault.updateDeck(limited)
        for index in 1...3 { try vault.addNote(deckID: deck.id, text: "Q\(index)\n---\nA", now: now) }
        #expect(try vault.counts(deckID: deck.id, now: now) == DeckCounts(new: 2, learning: 0, review: 0))

        let first = try #require(try vault.nextCard(deckID: deck.id, now: now))
        #expect(first.face.front == "Q1")
        try vault.answer(first.card, .easy, now: now)
        let second = try #require(try vault.nextCard(deckID: deck.id, now: now))
        #expect(second.face.front == "Q2")
        try vault.answer(second.card, .easy, now: now)

        #expect(try vault.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try vault.counts(deckID: deck.id, now: now).total == 0)

        // The third card appears the next day.
        let tomorrow = now.addingTimeInterval(86400)
        #expect(try vault.nextCard(deckID: deck.id, now: tomorrow)?.face.front == "Q3")
    }

    @Test func learningCardsComeBackAndAreShownEarlyWhenNothingElseIsLeft() throws {
        try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let item = try #require(try vault.nextCard(deckID: deck.id, now: now))
        let learning = try vault.answer(item.card, .good, now: now)
        #expect(learning.state == .learning)
        #expect(try vault.counts(deckID: deck.id, now: now) == DeckCounts(new: 0, learning: 1, review: 0))
        #expect(try vault.nextLearningDue(deckID: deck.id) == learning.due)

        // Due in 10 minutes, inside the learn-ahead window, so it is shown right away.
        #expect(try vault.nextCard(deckID: deck.id, now: now)?.card.id == item.card.id)
    }

    @Test func dueReviewsComeBeforeNewCards() throws {
        let old = try vault.addNote(deckID: deck.id, text: "Old\n---\nA", now: now)
        let reviewed = try vault.answer(try vault.cards(noteID: old.id)[0], .easy, now: now)
        try vault.addNote(deckID: deck.id, text: "New\n---\nA", now: now)

        let later = reviewed.due.addingTimeInterval(8 * 3600)
        #expect(try vault.counts(deckID: deck.id, now: later) == DeckCounts(new: 1, learning: 0, review: 1))
        #expect(try vault.nextCard(deckID: deck.id, now: later)?.face.front == "Old")
    }

    @Test func siblingsWaitUntilTomorrow() throws {
        try vault.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        let first = try #require(try vault.nextCard(deckID: deck.id, now: now))
        #expect(first.card.ordinal == 1)
        try vault.answer(first.card, .easy, now: now)
        #expect(try vault.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try vault.nextCard(deckID: deck.id, now: now.addingTimeInterval(86400))?.card.ordinal == 2)
    }

    @Test func suspendedNotesAreNotStudied() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        try vault.setSuspended(true, noteID: note.id, now: now)
        #expect(try vault.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try vault.notes(deckID: deck.id).first?.suspended == true)
        try vault.setSuspended(false, noteID: note.id, now: now.addingTimeInterval(1))
        #expect(try vault.nextCard(deckID: deck.id, now: now) != nil)
    }

    @Test func undoRestoresTheCardExactly() throws {
        try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let before = try #require(try vault.nextCard(deckID: deck.id, now: now)).card
        let learning = try vault.answer(before, .good, now: now)
        try vault.answer(learning, .good, now: now.addingTimeInterval(600))
        #expect(try vault.reviewedToday(deckID: deck.id, now: now) == 2)

        #expect(try vault.undoLastReview(deckID: deck.id) == learning)
        #expect(try vault.undoLastReview(deckID: deck.id) == before)
        #expect(try vault.reviewedToday(deckID: deck.id, now: now) == 0)
        #expect(try vault.undoLastReview(deckID: deck.id) == nil)
        #expect(try folder.read(".panki/reviews/mac.jsonl").isEmpty)
    }

    // MARK: The log

    @Test func everythingSurvivesLosingTheCache() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let other = try vault.addNote(deckID: deck.id, text: "Q2\n---\nA2", now: now)
        let answered = try vault.answer(try vault.cards(noteID: note.id)[0], .good, now: now)
        try vault.setSuspended(true, noteID: other.id, now: now)

        let rebuilt = try folder.vault(cache: folder.cache.appendingPathExtension("2"))
        let deck = try rebuilt.deck(path: "Test")
        let notes = try rebuilt.notes(deckID: deck.id)
        let same = try #require(notes.first { $0.note.stem == note.stem })
        var card = try rebuilt.cards(noteID: same.note.id)[0]
        // Ids belong to a cache; everything else is the same.
        card.id = answered.id
        card.noteID = answered.noteID
        card.deckID = answered.deckID
        #expect(card == answered)
        #expect(notes.first { $0.note.stem == other.stem }?.suspended == true)
        #expect(try rebuilt.reviewedToday(deckID: deck.id, now: now) == 1)
    }

    @Test func logLinesAreReadableJSON() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        try vault.answer(try vault.cards(noteID: note.id)[0], .easy, now: now)
        let line = try folder.read(".panki/reviews/mac.jsonl")
        #expect(line.hasSuffix("\n"))
        let event = try #require(LogCodec.decode(line.trimmed))
        #expect(event.card == "20270310-120000#0")
        #expect(event.rating == 4)
        #expect(event.before == "new")
        #expect(event.state == "review")
        #expect(event.t == now)
    }

    @Test func reviewsFromAnotherDeviceMergeAndTheLatestWins() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let card = try vault.cards(noteID: note.id)[0]
        let mine = try vault.answer(card, .good, now: now)

        // A second Mac reviews the same card an hour later, from the same folder.
        let laptop = try folder.vault(device: "laptop", cache: folder.cache.appendingPathExtension("laptop"))
        let theirCard = try laptop.cards(noteID: laptop.notes(deckID: laptop.deck(path: "Test").id)[0].note.id)[0]
        #expect(theirCard.due == mine.due)
        let theirs = try laptop.answer(theirCard, .easy, now: now.addingTimeInterval(3600))
        #expect(folder.exists(".panki/reviews/laptop.jsonl"))

        #expect(try vault.sync())
        let merged = try vault.card(id: card.id)
        #expect(merged.state == .review)
        #expect(merged.due == theirs.due)
        #expect(try vault.reviewedToday(deckID: deck.id, now: now.addingTimeInterval(3600)) == 2)

        // An older review arriving late doesn't override a newer one.
        var stale = LogEvent(review: card, rating: .again, next: mine, at: now.addingTimeInterval(-60))
        stale.card = card.key
        try folder.write(try LogCodec.encode(stale) + "\n", to: ".panki/reviews/phone.jsonl")
        try vault.sync()
        #expect(try vault.card(id: card.id).due == theirs.due)

        // Undo only takes back this device's own answers.
        #expect(try vault.undoLastReview(deckID: deck.id)?.due == theirs.due)
    }

    @Test func damagedLogLinesAreSkipped() throws {
        let note = try vault.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let card = try vault.cards(noteID: note.id)[0]
        let answered = try vault.answer(card, .easy, now: now)
        let good = try folder.read(".panki/reviews/mac.jsonl")
        try folder.write("not json\n{\"t\":\"nonsense\"}\n" + good + "{\"t\":\"2027-03-10T1", to: ".panki/reviews/other.jsonl")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(".panki/reviews/mac.jsonl"))

        let rebuilt = try folder.vault(cache: folder.cache.appendingPathExtension("2"))
        let found = try rebuilt.cards(noteID: rebuilt.notes(deckID: rebuilt.deck(path: "Test").id)[0].note.id)[0]
        #expect(found.due == answered.due)
    }

    @Test func aNewerFormatIsRefused() throws {
        try folder.write("999\n", to: ".panki/format")
        #expect(throws: VaultError.newerFormat(version: 999)) { try folder.vault() }
        #expect(throws: VaultError.notAFolder) {
            try Vault(root: folder.url.appendingPathComponent("missing"), deviceID: "mac", cacheURL: folder.cache)
        }
    }
}

@Suite struct TextImportTests {
    @Test func readsAnkiPlainTextExport() {
        let export = [
            "#separator:tab",
            "#html:true",
            "#tags column:3",
            "What is <b>H2O</b>?\tWater<br>(a liquid)\tchemistry",
            #""Multi"#,
            #"line"\#t"He said ""hi"""\#t"#,
            "{{c1::Paris}} is the capital of France\t\t",
            "only a front\t\t",
        ].joined(separator: "\n")
        let notes = TextImport.notes(from: export)
        #expect(notes == [
            "What is **H2O**?\n---\nWater\n(a liquid)",
            "Multi\nline\n---\nHe said \"hi\"",
            "{{c1::Paris}} is the capital of France",
        ])
    }

    @Test func readsCommaSeparatedFilesAndEntities() {
        let notes = TextImport.notes(from: "a &amp; b,\"x, y\"\r\n1 &lt; 2,&amp;lt;\r\n")
        #expect(notes == ["a & b\n---\nx, y", "1 < 2\n---\n&lt;"])
    }

    @Test func importedNotesBecomeFiles() throws {
        let folder = try ScratchFolder()
        let vault = try folder.vault()
        let deck = try vault.createDeck(name: "Imported")
        let added = try vault.addNotes(deckID: deck.id, texts: ["Q\n---\nA", "not a card", "{{cloze}}"])
        #expect(added == 2)
        #expect(try vault.noteCount(deckID: deck.id) == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("Imported").path).count == 2)
    }
}
