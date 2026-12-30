import Foundation
import Testing
@testable import PankiCore

@Suite struct StoreTests {
    let store: Store
    let deck: Deck
    /// Midday local time, so "today" is unambiguous whatever the time zone.
    let now: Date

    init() throws {
        store = try Store()
        deck = try store.createDeck(name: "Test")
        now = Calendar.current.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 12))!
    }

    @Test func addingANoteCreatesItsCards() throws {
        let basic = try store.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        #expect(try store.cards(noteID: basic.id).map(\.ordinal) == [0])

        let cloze = try store.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        #expect(try store.cards(noteID: cloze.id).map(\.ordinal) == [1, 2])
        #expect(try store.noteCount(deckID: deck.id) == 2)
    }

    @Test func incompleteNotesAreRejected() throws {
        #expect(throws: StoreError.incompleteNote) {
            try store.addNote(deckID: deck.id, text: "no answer here")
        }
        let note = try store.addNote(deckID: deck.id, text: "Q\n---\nA")
        #expect(throws: StoreError.incompleteNote) { try store.updateNote(id: note.id, text: "Q") }
        #expect(try store.note(id: note.id).text == "Q\n---\nA")
    }

    @Test func editingKeepsSchedulesAndSyncsClozes() throws {
        let note = try store.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        let first = try store.cards(noteID: note.id)[0]
        let answered = try store.answer(first, .easy, now: now)

        try store.updateNote(id: note.id, text: "{{one}}, {{two}} and {{three}}", now: now)
        let cards = try store.cards(noteID: note.id)
        #expect(cards.map(\.ordinal) == [1, 2, 3])
        #expect(cards[0].state == .review)
        #expect(cards[0].due == answered.due)

        try store.updateNote(id: note.id, text: "only {{one}}", now: now)
        #expect(try store.cards(noteID: note.id).map(\.ordinal) == [1])
    }

    @Test func deletingCascades() throws {
        let note = try store.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let card = try store.cards(noteID: note.id)[0]
        try store.answer(card, .good, now: now)
        try store.deleteNote(id: note.id)
        #expect(throws: StoreError.notFound) { try store.card(id: card.id) }

        try store.addNote(deckID: deck.id, text: "Q2\n---\nA2", now: now)
        try store.deleteDeck(id: deck.id)
        #expect(try store.decks().isEmpty)
        #expect(try store.noteCount(deckID: deck.id) == 0)
    }

    @Test func deckNamesAreValidatedAndSettingsSaved() throws {
        #expect(throws: StoreError.emptyName) { try store.createDeck(name: "   ") }
        var changed = deck
        changed.name = "  Renamed "
        changed.newPerDay = 5
        changed.desiredRetention = 0.85
        try store.updateDeck(changed)
        let saved = try store.deck(id: deck.id)
        #expect(saved.name == "Renamed")
        #expect(saved.newPerDay == 5)
        #expect(saved.desiredRetention == 0.85)
    }

    @Test func queueShowsNewCardsInOrderAndRespectsTheDailyLimit() throws {
        var limited = deck
        limited.newPerDay = 2
        try store.updateDeck(limited)
        for index in 1...3 { try store.addNote(deckID: deck.id, text: "Q\(index)\n---\nA", now: now) }
        #expect(try store.counts(deckID: deck.id, now: now) == DeckCounts(new: 2, learning: 0, review: 0))

        let first = try #require(try store.nextCard(deckID: deck.id, now: now))
        #expect(first.face.front == "Q1")
        try store.answer(first.card, .easy, now: now)
        let second = try #require(try store.nextCard(deckID: deck.id, now: now))
        #expect(second.face.front == "Q2")
        try store.answer(second.card, .easy, now: now)

        #expect(try store.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try store.counts(deckID: deck.id, now: now).total == 0)

        // The third card appears the next day.
        let tomorrow = now.addingTimeInterval(86400)
        #expect(try store.nextCard(deckID: deck.id, now: tomorrow)?.face.front == "Q3")
    }

    @Test func learningCardsComeBackAndAreShownEarlyWhenNothingElseIsLeft() throws {
        try store.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let item = try #require(try store.nextCard(deckID: deck.id, now: now))
        let learning = try store.answer(item.card, .good, now: now)
        #expect(learning.state == .learning)
        #expect(try store.counts(deckID: deck.id, now: now) == DeckCounts(new: 0, learning: 1, review: 0))
        #expect(try store.nextLearningDue(deckID: deck.id) == learning.due)

        // Due in 10 minutes, inside the learn-ahead window, so it is shown right away.
        #expect(try store.nextCard(deckID: deck.id, now: now)?.card.id == item.card.id)

        let waiting = try store.answer(learning, .again, now: now.addingTimeInterval(-3600))
        #expect(waiting.state == .learning)
    }

    @Test func dueReviewsComeBeforeNewCards() throws {
        let old = try store.addNote(deckID: deck.id, text: "Old\n---\nA", now: now)
        let reviewed = try store.answer(try store.cards(noteID: old.id)[0], .easy, now: now)
        try store.addNote(deckID: deck.id, text: "New\n---\nA", now: now)

        let later = reviewed.due.addingTimeInterval(8 * 3600)
        #expect(try store.counts(deckID: deck.id, now: later) == DeckCounts(new: 1, learning: 0, review: 1))
        #expect(try store.nextCard(deckID: deck.id, now: later)?.face.front == "Old")
    }

    @Test func siblingsWaitUntilTomorrow() throws {
        try store.addNote(deckID: deck.id, text: "{{one}} and {{two}}", now: now)
        let first = try #require(try store.nextCard(deckID: deck.id, now: now))
        #expect(first.card.ordinal == 1)
        try store.answer(first.card, .easy, now: now)
        #expect(try store.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try store.nextCard(deckID: deck.id, now: now.addingTimeInterval(86400))?.card.ordinal == 2)
    }

    @Test func suspendedNotesAreNotStudied() throws {
        let note = try store.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        try store.setSuspended(true, noteID: note.id)
        #expect(try store.nextCard(deckID: deck.id, now: now) == nil)
        #expect(try store.notes(deckID: deck.id).first?.suspended == true)
        try store.setSuspended(false, noteID: note.id)
        #expect(try store.nextCard(deckID: deck.id, now: now) != nil)
    }

    @Test func undoRestoresTheCardExactly() throws {
        try store.addNote(deckID: deck.id, text: "Q\n---\nA", now: now)
        let before = try #require(try store.nextCard(deckID: deck.id, now: now)).card
        try store.answer(before, .good, now: now)
        #expect(try store.reviewedToday(deckID: deck.id, now: now) == 1)

        let restored = try store.undoLastReview(deckID: deck.id)
        #expect(restored == before)
        #expect(try store.reviewedToday(deckID: deck.id, now: now) == 0)
        #expect(try store.undoLastReview(deckID: deck.id) == nil)
    }

    @Test func searchFiltersNotesNewestFirst() throws {
        try store.addNote(deckID: deck.id, text: "Capital of France\n---\nParis", now: now)
        try store.addNote(deckID: deck.id, text: "Capital of Peru\n---\nLima", now: now)
        #expect(try store.notes(deckID: deck.id).map { NoteParser.summary($0.note.text).subtitle } == ["Lima", "Paris"])
        #expect(try store.notes(deckID: deck.id, search: "pARIS").count == 1)
        #expect(try store.notes(deckID: deck.id, search: "100%").isEmpty)
    }

    @Test func collectionPersistsAndRefusesNewerFormats() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("panki-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("panki.sqlite")

        do {
            let file = try Store(url: url)
            let deck = try file.createDeck(name: "Saved")
            try file.addNote(deckID: deck.id, text: "Q\n---\nA")
            #expect(file.formatVersion == Store.migrations.count)
        }
        do {
            let reopened = try Store(url: url)
            let deck = try #require(try reopened.decks().first)
            #expect(deck.name == "Saved")
            #expect(try reopened.noteCount(deckID: deck.id) == 1)
        }
        do {
            let raw = try Database(path: url.path)
            try raw.execute("PRAGMA user_version = 999")
        }
        #expect(throws: StoreError.newerDatabase(version: 999)) { try Store(url: url) }
    }

    @Test func mediaIsStoredOncePerContent() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("panki-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(inMemoryWithMedia: folder)
        let first = try store.saveMedia(Data([1, 2, 3]), fileExtension: "PNG")
        let second = try store.saveMedia(Data([1, 2, 3]), fileExtension: "png")
        #expect(first == second)
        #expect(first.hasSuffix(".png"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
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

    @Test func importedNotesBecomeCards() throws {
        let store = try Store()
        let deck = try store.createDeck(name: "Imported")
        let added = try store.addNotes(deckID: deck.id, texts: ["Q\n---\nA", "not a card", "{{cloze}}"])
        #expect(added == 2)
        #expect(try store.noteCount(deckID: deck.id) == 2)
    }
}
