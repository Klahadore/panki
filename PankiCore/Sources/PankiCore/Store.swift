import CryptoKit
import Foundation

public enum StoreError: Error, LocalizedError, Equatable {
    case newerDatabase(version: Int)
    case notFound
    case incompleteNote
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .newerDatabase(let version):
            "This collection was saved by a newer version of panki (format \(version)). Update panki to open it."
        case .notFound:
            "That item no longer exists."
        case .incompleteNote:
            "A card needs a front and a back separated by a line with only ---, or at least one {{cloze}}."
        case .emptyName:
            "A deck needs a name."
        }
    }
}

/// Everything panki saves: decks, notes, cards and the review history, in one SQLite file.
/// Not thread-safe; use it from one actor.
public final class Store {
    /// Where pasted images live. Notes refer to them by file name.
    public let mediaDirectory: URL
    private let db: Database
    private let fileURL: URL?

    /// Opens (or creates) the collection at `url`, upgrading its format if needed.
    public init(url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        mediaDirectory = directory.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        fileURL = url
        db = try Database(path: url.path)
        try migrate()
    }

    /// A throwaway collection, for tests and previews.
    public init(inMemoryWithMedia mediaDirectory: URL = FileManager.default.temporaryDirectory) throws {
        self.mediaDirectory = mediaDirectory
        fileURL = nil
        db = try Database(path: ":memory:")
        try migrate()
    }

    /// `~/Library/Application Support/panki/panki.sqlite` (inside the app's container when sandboxed).
    public static func defaultURL() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("panki", isDirectory: true)
            .appendingPathComponent("panki.sqlite")
    }

    // MARK: - Schema

    /// One entry per format version, applied in order. Never edit an entry that has shipped; add a new one.
    static let migrations: [String] = [
        """
        CREATE TABLE decks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            newPerDay INTEGER NOT NULL DEFAULT 20,
            reviewsPerDay INTEGER NOT NULL DEFAULT 200,
            desiredRetention REAL NOT NULL DEFAULT 0.9,
            createdAt REAL NOT NULL
        );
        CREATE TABLE notes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            deckID INTEGER NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
            text TEXT NOT NULL,
            createdAt REAL NOT NULL,
            modifiedAt REAL NOT NULL
        );
        CREATE INDEX notes_deck ON notes(deckID);
        CREATE TABLE cards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            noteID INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL,
            state INTEGER NOT NULL DEFAULT 0,
            due REAL NOT NULL,
            stability REAL,
            difficulty REAL,
            step INTEGER NOT NULL DEFAULT 0,
            scheduledDays INTEGER NOT NULL DEFAULT 0,
            lastReview REAL,
            reps INTEGER NOT NULL DEFAULT 0,
            lapses INTEGER NOT NULL DEFAULT 0,
            suspended INTEGER NOT NULL DEFAULT 0,
            UNIQUE (noteID, ordinal)
        );
        CREATE INDEX cards_queue ON cards(state, due);
        CREATE TABLE reviews (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cardID INTEGER NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
            date REAL NOT NULL,
            rating INTEGER NOT NULL,
            stateBefore INTEGER NOT NULL,
            previous TEXT NOT NULL
        );
        CREATE INDEX reviews_card ON reviews(cardID);
        CREATE INDEX reviews_date ON reviews(date);
        """,
    ]

    public var formatVersion: Int {
        (try? db.count("PRAGMA user_version")) ?? 0
    }

    private func migrate() throws {
        let current = try db.count("PRAGMA user_version")
        let latest = Self.migrations.count
        guard current <= latest else { throw StoreError.newerDatabase(version: current) }
        guard current < latest else { return }

        // Keep a copy of the old format before changing a collection that has data in it.
        if current > 0, let fileURL {
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("panki-backup-v\(current).sqlite")
            try? FileManager.default.removeItem(at: backup)
            try db.run("VACUUM INTO ?", [backup.path])
        }
        for version in current..<latest {
            try db.transaction {
                try db.execute(Self.migrations[version])
                try db.execute("PRAGMA user_version = \(version + 1)")
            }
        }
    }

    // MARK: - Decks

    public func decks() throws -> [Deck] {
        try db.query("SELECT \(Self.deckColumns) FROM decks ORDER BY name COLLATE NOCASE, id", [], Self.deck)
    }

    public func deck(id: Int64) throws -> Deck {
        guard let deck = try db.query(
            "SELECT \(Self.deckColumns) FROM decks WHERE id = ?", [id], Self.deck).first
        else { throw StoreError.notFound }
        return deck
    }

    @discardableResult
    public func createDeck(name: String, now: Date = Date()) throws -> Deck {
        let name = try Self.validated(name)
        let id = try db.run("INSERT INTO decks (name, createdAt) VALUES (?, ?)", [name, now])
        return try deck(id: id)
    }

    /// Saves the deck's name, daily limits and desired retention.
    public func updateDeck(_ deck: Deck) throws {
        let name = try Self.validated(deck.name)
        try db.run(
            "UPDATE decks SET name = ?, newPerDay = ?, reviewsPerDay = ?, desiredRetention = ? WHERE id = ?",
            [name, max(deck.newPerDay, 0), max(deck.reviewsPerDay, 0),
             min(max(deck.desiredRetention, 0.7), 0.99), deck.id]
        )
    }

    /// Deletes the deck with all its notes, cards and history.
    public func deleteDeck(id: Int64) throws {
        try db.run("DELETE FROM decks WHERE id = ?", [id])
    }

    private static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { throw StoreError.emptyName }
        return trimmed
    }

    // MARK: - Notes

    /// Adds a note and the cards it produces.
    @discardableResult
    public func addNote(deckID: Int64, text: String, now: Date = Date()) throws -> Note {
        let faces = NoteParser.faces(text)
        guard !faces.isEmpty else { throw StoreError.incompleteNote }
        return try db.transaction {
            let id = try db.run(
                "INSERT INTO notes (deckID, text, createdAt, modifiedAt) VALUES (?, ?, ?, ?)",
                [deckID, text.trimmed, now, now]
            )
            for face in faces { try insertCard(noteID: id, ordinal: face.ordinal, now: now) }
            return try note(id: id)
        }
    }

    /// Adds many notes at once, skipping any that aren't complete cards. Returns how many were added.
    @discardableResult
    public func addNotes(deckID: Int64, texts: [String], now: Date = Date()) throws -> Int {
        try db.transaction {
            var added = 0
            for text in texts where !NoteParser.faces(text).isEmpty {
                try addNote(deckID: deckID, text: text, now: now)
                added += 1
            }
            return added
        }
    }

    /// Changes a note's text. Cards that still exist keep their schedule; new clozes get
    /// new cards and removed ones are deleted.
    public func updateNote(id: Int64, text: String, now: Date = Date()) throws {
        let faces = NoteParser.faces(text)
        guard !faces.isEmpty else { throw StoreError.incompleteNote }
        try db.transaction {
            try db.run("UPDATE notes SET text = ?, modifiedAt = ? WHERE id = ?", [text.trimmed, now, id])
            let existing = Set(try db.query("SELECT ordinal FROM cards WHERE noteID = ?", [id]) { $0.int(0) })
            let wanted = Set(faces.map(\.ordinal))
            for ordinal in wanted.subtracting(existing) {
                try insertCard(noteID: id, ordinal: ordinal, now: now)
            }
            for ordinal in existing.subtracting(wanted) {
                try db.run("DELETE FROM cards WHERE noteID = ? AND ordinal = ?", [id, ordinal])
            }
        }
    }

    public func deleteNote(id: Int64) throws {
        try db.run("DELETE FROM notes WHERE id = ?", [id])
    }

    public func note(id: Int64) throws -> Note {
        guard let note = try db.query(
            "SELECT id, deckID, text, createdAt, modifiedAt FROM notes WHERE id = ?", [id], Self.note).first
        else { throw StoreError.notFound }
        return note
    }

    /// Notes in a deck, newest first, optionally only those containing `search`.
    public func notes(deckID: Int64, search: String = "", limit: Int = 2000) throws -> [NoteSummary] {
        let term = search.trimmed
        var values: [DatabaseValue?] = [deckID]
        var filter = ""
        if !term.isEmpty {
            filter = "AND instr(lower(n.text), lower(?)) > 0"
            values.append(term)
        }
        values.append(limit)
        return try db.query(
            """
            SELECT n.id, n.deckID, n.text, n.createdAt, n.modifiedAt,
                   COUNT(c.id), MIN(CASE WHEN c.state != 0 THEN c.due END), COALESCE(MAX(c.suspended), 0)
            FROM notes n LEFT JOIN cards c ON c.noteID = n.id
            WHERE n.deckID = ? \(filter)
            GROUP BY n.id ORDER BY n.id DESC LIMIT ?
            """, values
        ) { row in
            NoteSummary(
                note: Self.note(row), cardCount: row.int(5),
                nextDue: row.optionalDate(6), suspended: row.bool(7)
            )
        }
    }

    public func noteCount(deckID: Int64) throws -> Int {
        try db.count("SELECT COUNT(*) FROM notes WHERE deckID = ?", [deckID])
    }

    /// Suspended notes are kept but never shown for study.
    public func setSuspended(_ suspended: Bool, noteID: Int64) throws {
        try db.run("UPDATE cards SET suspended = ? WHERE noteID = ?", [suspended, noteID])
    }

    private func insertCard(noteID: Int64, ordinal: Int, now: Date) throws {
        try db.run("INSERT INTO cards (noteID, ordinal, due) VALUES (?, ?, ?)", [noteID, ordinal, now])
    }

    // MARK: - Cards

    public func card(id: Int64) throws -> Card {
        guard let card = try db.query("\(Self.cardSelect) WHERE c.id = ?", [id], Self.card).first
        else { throw StoreError.notFound }
        return card
    }

    public func cards(noteID: Int64) throws -> [Card] {
        try db.query("\(Self.cardSelect) WHERE c.noteID = ? ORDER BY c.ordinal", [noteID], Self.card)
    }

    // MARK: - Studying

    /// How many cards are waiting in a deck right now, after daily limits.
    public func counts(deckID: Int64, now: Date = Date()) throws -> DeckCounts {
        let deck = try deck(id: deckID)
        let scheduler = Scheduler(deck: deck)
        let today = scheduler.startOfDay(now)
        let tomorrow = scheduler.calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86400)
        let limits = try remainingLimits(deck, today: today)

        let new = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE n.deckID = ? AND c.suspended = 0 AND c.state = 0 AND \(Self.notBuried)",
            [deckID, today])
        let learning = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE n.deckID = ? AND c.suspended = 0 AND c.state IN (1, 3) AND c.due < ?",
            [deckID, tomorrow])
        let review = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE n.deckID = ? AND c.suspended = 0 AND c.state = 2 AND c.due <= ? AND \(Self.notBuried)",
            [deckID, now, today])
        return DeckCounts(new: min(new, limits.new), learning: learning, review: min(review, limits.review))
    }

    /// The card to show next, or nil when the deck is done for now.
    /// Order: learning cards that are due, then reviews, then new cards, then learning
    /// cards that are almost due.
    public func nextCard(deckID: Int64, now: Date = Date()) throws -> StudyItem? {
        let deck = try deck(id: deckID)
        let today = Scheduler(deck: deck).startOfDay(now)
        let limits = try remainingLimits(deck, today: today)
        let base = "\(Self.cardSelect) WHERE n.deckID = ? AND c.suspended = 0"

        func first(_ condition: String, _ values: [DatabaseValue?], order: String) throws -> Card? {
            try db.query("\(base) AND \(condition) ORDER BY \(order) LIMIT 1", [deckID] + values, Self.card).first
        }

        var card = try first("c.state IN (1, 3) AND c.due <= ?", [now], order: "c.due, c.id")
        if card == nil, limits.review > 0 {
            card = try first("c.state = 2 AND c.due <= ? AND \(Self.notBuried)", [now, today], order: "c.due, c.id")
        }
        if card == nil, limits.new > 0 {
            card = try first("c.state = 0 AND \(Self.notBuried)", [today], order: "c.id")
        }
        if card == nil {
            card = try first(
                "c.state IN (1, 3) AND c.due <= ?", [now.addingTimeInterval(Scheduler.learnAheadLimit)],
                order: "c.due, c.id")
        }
        return try card.map(studyItem)
    }

    /// When the next learning card in the deck comes due, if any are waiting.
    public func nextLearningDue(deckID: Int64) throws -> Date? {
        try db.query(
            "SELECT MIN(c.due) \(Self.cardFrom) WHERE n.deckID = ? AND c.suspended = 0 AND c.state IN (1, 3)",
            [deckID]
        ) { $0.optionalDate(0) }.first ?? nil
    }

    public func studyItem(_ card: Card) throws -> StudyItem {
        let note = try note(id: card.noteID)
        let faces = NoteParser.faces(note.text)
        let face = faces.first { $0.ordinal == card.ordinal }
            ?? faces.first
            ?? CardFace(ordinal: card.ordinal, front: note.text, back: "", isCloze: false)
        return StudyItem(card: card, note: note, face: face)
    }

    /// The scheduler for the deck a card belongs to.
    public func scheduler(for card: Card) throws -> Scheduler {
        Scheduler(deck: try deck(id: card.deckID))
    }

    /// Records an answer and reschedules the card. Returns the card's new state.
    @discardableResult
    public func answer(_ card: Card, _ rating: Rating, now: Date = Date()) throws -> Card {
        let next = try scheduler(for: card).answer(card, rating, now: now)
        let previous = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        try db.transaction {
            try save(next)
            try db.run(
                "INSERT INTO reviews (cardID, date, rating, stateBefore, previous) VALUES (?, ?, ?, ?, ?)",
                [card.id, now, rating.rawValue, card.state.rawValue, previous]
            )
        }
        return next
    }

    /// Takes back the most recent answer in a deck. Returns the card as it was before, or nil
    /// if there is nothing to undo.
    public func undoLastReview(deckID: Int64) throws -> Card? {
        try db.transaction {
            guard let (reviewID, previous) = try db.query(
                "SELECT r.id, r.previous FROM reviews r JOIN cards c ON c.id = r.cardID JOIN notes n ON n.id = c.noteID WHERE n.deckID = ? ORDER BY r.id DESC LIMIT 1",
                [deckID], { ($0.int64(0), $0.string(1)) }
            ).first else { return nil }
            let card = try JSONDecoder().decode(Card.self, from: Data(previous.utf8))
            try save(card)
            try db.run("DELETE FROM reviews WHERE id = ?", [reviewID])
            return try self.card(id: card.id)
        }
    }

    /// How many answers were given in a deck during the current study day.
    public func reviewedToday(deckID: Int64, now: Date = Date()) throws -> Int {
        let today = Scheduler().startOfDay(now)
        return try db.count(
            "SELECT COUNT(*) FROM reviews r JOIN cards c ON c.id = r.cardID JOIN notes n ON n.id = c.noteID WHERE n.deckID = ? AND r.date >= ?",
            [deckID, today])
    }

    private func remainingLimits(_ deck: Deck, today: Date) throws -> (new: Int, review: Int) {
        func done(_ state: CardState) throws -> Int {
            try db.count(
                "SELECT COUNT(*) FROM reviews r JOIN cards c ON c.id = r.cardID JOIN notes n ON n.id = c.noteID WHERE n.deckID = ? AND r.date >= ? AND r.stateBefore = ?",
                [deck.id, today, state.rawValue])
        }
        return (max(deck.newPerDay - (try done(.new)), 0), max(deck.reviewsPerDay - (try done(.review)), 0))
    }

    private func save(_ card: Card) throws {
        try db.run(
            """
            UPDATE cards SET state = ?, due = ?, stability = ?, difficulty = ?, step = ?,
                scheduledDays = ?, lastReview = ?, reps = ?, lapses = ?, suspended = ?
            WHERE id = ?
            """,
            [card.state.rawValue, card.due, card.stability, card.difficulty, card.step,
             card.scheduledDays, card.lastReview, card.reps, card.lapses, card.suspended, card.id]
        )
    }

    // MARK: - Media

    /// Stores image data and returns the file name to use in `![](name)`.
    /// Identical data is stored once.
    public func saveMedia(_ data: Data, fileExtension: String) throws -> String {
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = "\(digest).\(fileExtension.lowercased())"
        let url = mediaDirectory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
        }
        return name
    }

    // MARK: - Row mapping

    private static let deckColumns = "id, name, newPerDay, reviewsPerDay, desiredRetention, createdAt"
    private static let cardFrom = "FROM cards c JOIN notes n ON n.id = c.noteID"
    private static let cardSelect = """
        SELECT c.id, c.noteID, n.deckID, c.ordinal, c.state, c.due, c.stability, c.difficulty, c.step,
               c.scheduledDays, c.lastReview, c.reps, c.lapses, c.suspended \(cardFrom)
        """
    /// Like Anki's sibling burying: once one card of a note has been answered today, the
    /// note's other cards wait until tomorrow. Takes the start of today as its parameter.
    private static let notBuried = """
        NOT EXISTS (SELECT 1 FROM reviews r JOIN cards s ON s.id = r.cardID
                    WHERE s.noteID = c.noteID AND s.id != c.id AND r.date >= ?)
        """

    private static func deck(_ row: Row) -> Deck {
        Deck(
            id: row.int64(0), name: row.string(1), newPerDay: row.int(2), reviewsPerDay: row.int(3),
            desiredRetention: row.double(4), createdAt: row.date(5)
        )
    }

    private static func note(_ row: Row) -> Note {
        Note(id: row.int64(0), deckID: row.int64(1), text: row.string(2), createdAt: row.date(3), modifiedAt: row.date(4))
    }

    private static func card(_ row: Row) -> Card {
        Card(
            id: row.int64(0), noteID: row.int64(1), deckID: row.int64(2), ordinal: row.int(3),
            state: CardState(rawValue: row.int(4)) ?? .new, due: row.date(5),
            stability: row.optionalDouble(6), difficulty: row.optionalDouble(7), step: row.int(8),
            scheduledDays: row.int(9), lastReview: row.optionalDate(10), reps: row.int(11),
            lapses: row.int(12), suspended: row.bool(13)
        )
    }
}
