import Foundation
import Observation
import PankiCore

struct AlertMessage: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// The app's state: the open collection, its decks, and what the window is showing.
@Observable
final class AppModel {
    private(set) var store: Store?
    /// Set when the collection can't be opened; the window shows this instead of the app.
    private(set) var startupError: String?

    private(set) var decks: [Deck] = []
    private(set) var counts: [Int64: DeckCounts] = [:]
    /// Increases whenever saved data changes, so views know to reload.
    private(set) var revision = 0

    var selection: Int64? {
        didSet {
            guard selection != oldValue else { return }
            studying = false
            UserDefaults.standard.set(selection ?? 0, forKey: Self.selectionKey)
        }
    }
    var studying = false
    var alert: AlertMessage?
    var importing = false
    var creatingDeck = false
    /// Increases to ask the card composer to take keyboard focus.
    private(set) var composerFocus = 0

    /// The card restored by the most recent undo, for the study screen to show again.
    private(set) var undoneCard: Card?
    private(set) var undoCount = 0

    private static let selectionKey = "selectedDeck"

    init() {
        do {
            // `-collection <path>` opens a different collection; handy for development.
            let url = try UserDefaults.standard.string(forKey: "collection").map { URL(fileURLWithPath: $0) }
                ?? Store.defaultURL()
            let store = try Store(url: url)
            self.store = store
            if try store.decks().isEmpty { try store.createDeck(name: "Default") }
            reload()
            let saved = Int64(UserDefaults.standard.integer(forKey: Self.selectionKey))
            selection = decks.contains { $0.id == saved } ? saved : decks.first?.id
        } catch {
            startupError = error.localizedDescription
        }
    }

    var selectedDeck: Deck? { decks.first { $0.id == selection } }

    // MARK: - Loading

    func reload() {
        attempt("Couldn't load your decks") { store in
            decks = try store.decks()
            revision += 1
        }
        refreshCounts()
        if let selection, !decks.contains(where: { $0.id == selection }) {
            self.selection = decks.first?.id
        }
    }

    /// Due counts change as time passes, so this is also called on a timer.
    func refreshCounts() {
        guard let store else { return }
        var updated: [Int64: DeckCounts] = [:]
        for deck in decks {
            updated[deck.id] = (try? store.counts(deckID: deck.id)) ?? DeckCounts()
        }
        if updated != counts { counts = updated }
    }

    func counts(for deck: Deck) -> DeckCounts { counts[deck.id] ?? DeckCounts() }

    // MARK: - Decks

    func createDeck(named name: String) {
        attempt("Couldn't create the deck") { store in
            let deck = try store.createDeck(name: name)
            reload()
            selection = deck.id
        }
    }

    func update(_ deck: Deck) {
        attempt("Couldn't save the deck") { store in
            try store.updateDeck(deck)
            reload()
        }
    }

    func delete(_ deck: Deck) {
        attempt("Couldn't delete the deck") { store in
            try store.deleteDeck(id: deck.id)
            if try store.decks().isEmpty { try store.createDeck(name: "Default") }
            reload()
        }
    }

    // MARK: - Notes

    func focusComposer() {
        studying = false
        composerFocus += 1
    }

    /// Returns true if the note was added.
    @discardableResult
    func addNote(_ text: String, to deck: Deck) -> Bool {
        attempt("Couldn't add the card") { store in
            try store.addNote(deckID: deck.id, text: text)
            changed()
        }
    }

    @discardableResult
    func updateNote(id: Int64, text: String) -> Bool {
        attempt("Couldn't save the card") { store in
            try store.updateNote(id: id, text: text)
            changed()
        }
    }

    func deleteNote(id: Int64) {
        attempt("Couldn't delete the card") { store in
            try store.deleteNote(id: id)
            changed()
        }
    }

    func setSuspended(_ suspended: Bool, noteID: Int64) {
        attempt("Couldn't update the card") { store in
            try store.setSuspended(suspended, noteID: noteID)
            changed()
        }
    }

    func saveImage(_ data: Data, fileExtension: String) -> String? {
        var name: String?
        attempt("Couldn't save the image") { store in
            name = try store.saveMedia(data, fileExtension: fileExtension)
        }
        return name
    }

    func importNotes(from url: URL) {
        guard let deck = selectedDeck else { return }
        attempt("Couldn't import that file") { store in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let contents = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let notes = TextImport.notes(from: contents)
            let added = try store.addNotes(deckID: deck.id, texts: notes)
            changed()
            alert = AlertMessage(
                title: added == 0 ? "Nothing to import" : "Imported \(added) \(added == 1 ? "note" : "notes")",
                message: added == 0
                    ? "No cards were found. panki reads Anki's “Notes in Plain Text” export and CSV or TSV files with the front in the first column and the back in the second."
                    : "Added to “\(deck.name)”.")
        }
    }

    // MARK: - Studying

    /// Records an answer. Returns false if it couldn't be saved.
    func answer(_ card: Card, _ rating: Rating) -> Bool {
        attempt("Couldn't save your answer") { store in
            try store.answer(card, rating)
            changed()
        }
    }

    /// Takes back the last answer in a deck and hands the card to the study screen.
    func undoAnswer(in deckID: Int64) {
        attempt("Couldn't undo") { store in
            guard let card = try store.undoLastReview(deckID: deckID) else { return }
            undoneCard = card
            undoCount += 1
            changed()
        }
    }

    // MARK: - Helpers

    private func changed() {
        revision += 1
        refreshCounts()
    }

    /// Runs work against the store and reports any failure in an alert.
    @discardableResult
    private func attempt(_ title: String, _ work: (Store) throws -> Void) -> Bool {
        guard let store else { return false }
        do {
            try work(store)
            return true
        } catch {
            alert = AlertMessage(title: title, message: error.localizedDescription)
            return false
        }
    }
}
