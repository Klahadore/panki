import CryptoKit
import Foundation

public enum VaultError: Error, LocalizedError, Equatable {
    case notAFolder
    case newerFormat(version: Int)
    case notFound
    case incompleteNote
    case invalidName
    case nameTaken

    public var errorDescription: String? {
        switch self {
        case .notAFolder:
            "That location isn't a folder panki can use."
        case .newerFormat(let version):
            "This folder was saved by a newer version of panki (format \(version)). Update panki to open it."
        case .notFound:
            "That item no longer exists."
        case .incompleteNote:
            "A card needs a front and a back separated by a line with only ---, or at least one {{cloze}}."
        case .invalidName:
            "That name can't be used for a deck."
        case .nameTaken:
            "There is already a folder with that name."
        }
    }
}

/// A folder of flashcards.
///
/// The folder is the source of truth: every note is a markdown file, every sub-folder is
/// a deck, and scheduling lives in append-only logs under `.panki/reviews/`, one per
/// device. A SQLite cache outside the folder indexes all of it and can be deleted at any
/// time. Not thread-safe; use it from one actor.
public final class Vault {
    public let root: URL
    public let deviceID: String
    /// Where pasted images live. Notes refer to them by file name.
    public var mediaDirectory: URL { root.appendingPathComponent(Self.mediaFolder, isDirectory: true) }
    /// Note files that were skipped because another file has the same name.
    public private(set) var duplicateFiles: [String] = []

    private let db: Database
    private let files = FileManager.default
    private let usesTrash: Bool

    static let formatVersion = 1
    static let cacheVersion = 2
    static let mediaFolder = "media"
    static let settingsFile = "deck.json"

    private var metaDirectory: URL { root.appendingPathComponent(".panki", isDirectory: true) }
    private var logDirectory: URL { metaDirectory.appendingPathComponent("reviews", isDirectory: true) }
    private var ownLogName: String { "\(deviceID).jsonl" }

    /// Opens the folder at `root`, setting it up as a vault if it isn't one yet.
    /// `cacheURL` is where the disposable index goes; by default the user's Caches folder.
    /// With `usesTrash` off, deleted files are removed outright instead of going to the Trash.
    public init(root: URL, deviceID: String, cacheURL: URL? = nil, usesTrash: Bool = true) throws {
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw VaultError.notAFolder
        }
        self.root = root
        self.usesTrash = usesTrash
        self.deviceID = deviceID.isEmpty ? "device" : deviceID

        let meta = root.appendingPathComponent(".panki", isDirectory: true)
        try files.createDirectory(
            at: meta.appendingPathComponent("reviews", isDirectory: true), withIntermediateDirectories: true)
        let formatFile = meta.appendingPathComponent("format")
        if let saved = try? String(contentsOf: formatFile, encoding: .utf8), let version = Int(saved.trimmed) {
            guard version <= Self.formatVersion else { throw VaultError.newerFormat(version: version) }
        } else {
            try "\(Self.formatVersion)\n".write(to: formatFile, atomically: true, encoding: .utf8)
        }

        db = try Self.openCache(at: cacheURL ?? Self.defaultCacheURL(for: root))
        try sync()
    }

    /// One cache file per vault path, in the user's Caches folder.
    public static func defaultCacheURL(for root: URL) throws -> URL {
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        return try FileManager.default
            .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("panki", isDirectory: true)
            .appendingPathComponent("\(digest).sqlite")
    }

    // MARK: - Cache

    private static let schema = """
        CREATE TABLE decks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL UNIQUE,
            newPerDay INTEGER NOT NULL,
            reviewsPerDay INTEGER NOT NULL,
            desiredRetention REAL NOT NULL
        );
        CREATE TABLE notes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            deckID INTEGER NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
            stem TEXT NOT NULL UNIQUE,
            path TEXT NOT NULL,
            text TEXT NOT NULL,
            mtime REAL NOT NULL,
            size INTEGER NOT NULL,
            createdAt REAL NOT NULL
        );
        CREATE INDEX notes_deck ON notes(deckID);
        CREATE TABLE cards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            noteID INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL,
            key TEXT NOT NULL UNIQUE
        );
        CREATE INDEX cards_note ON cards(noteID);
        CREATE TABLE states (
            key TEXT PRIMARY KEY,
            state INTEGER NOT NULL DEFAULT 0,
            due REAL NOT NULL DEFAULT 0,
            stability REAL,
            difficulty REAL,
            step INTEGER NOT NULL DEFAULT 0,
            scheduledDays INTEGER NOT NULL DEFAULT 0,
            lastReview REAL,
            reps INTEGER NOT NULL DEFAULT 0,
            lapses INTEGER NOT NULL DEFAULT 0,
            suspended INTEGER NOT NULL DEFAULT 0,
            suspendedAt REAL NOT NULL DEFAULT 0
        );
        CREATE TABLE reviews (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            key TEXT NOT NULL,
            date REAL NOT NULL,
            rating INTEGER NOT NULL,
            stateBefore INTEGER NOT NULL,
            device TEXT NOT NULL,
            line TEXT NOT NULL
        );
        CREATE INDEX reviews_key ON reviews(key);
        CREATE INDEX reviews_date ON reviews(date);
        CREATE TABLE logs (name TEXT PRIMARY KEY, offset INTEGER NOT NULL);
        CREATE TABLE renames (old TEXT PRIMARY KEY, new TEXT NOT NULL);
        CREATE TABLE tags (
            noteID INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
            tag TEXT NOT NULL
        );
        CREATE INDEX tags_note ON tags(noteID);
        """

    /// Opens the cache, starting it afresh if it is missing, damaged or from another version.
    private static func openCache(at url: URL) throws -> Database {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let existing = try? Database(path: url.path),
           (try? existing.count("PRAGMA user_version")) == cacheVersion {
            return existing
        }
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
        let fresh = try Database(path: url.path)
        try fresh.transaction {
            try fresh.execute(schema)
            try fresh.execute("PRAGMA user_version = \(cacheVersion)")
        }
        return fresh
    }

    // MARK: - Reading the folder

    private struct FileInfo {
        var path: String
        var stem: String
        var deckPath: String
        var mtime: Double
        var size: Int
        var createdAt: Double
    }

    /// Brings the cache up to date with the files and logs on disk. Call it when the
    /// folder may have changed. Returns true if anything was different.
    @discardableResult
    public func sync() throws -> Bool {
        let (directories, noteFiles) = try scan()
        return try db.transaction {
            var changed = try reconcileDecks(directories)
            changed = try reconcileNotes(noteFiles) || changed
            let wanted = Set(directories + [""])
            for path in try db.query("SELECT path FROM decks", [], { $0.string(0) }) where !wanted.contains(path) {
                try db.run("DELETE FROM decks WHERE path = ?", [path])
                changed = true
            }
            return try ingestLogs() || changed
        }
    }

    private func scan() throws -> (directories: [String], files: [FileInfo]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey, .creationDateKey]
        guard let enumerator = files.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw VaultError.notAFolder }

        let rootDepth = root.standardizedFileURL.pathComponents.count
        var directories: [String] = []
        var found: [FileInfo] = []
        for case let url as URL in enumerator {
            let components = url.standardizedFileURL.pathComponents.dropFirst(rootDepth)
            let path = components.joined(separator: "/")
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true {
                if path == Self.mediaFolder {
                    enumerator.skipDescendants()
                } else {
                    directories.append(path)
                }
            } else if url.pathExtension.lowercased() == "md" {
                let modified = values.contentModificationDate ?? Date()
                found.append(FileInfo(
                    path: path,
                    stem: url.deletingPathExtension().lastPathComponent,
                    deckPath: components.dropLast().joined(separator: "/"),
                    mtime: modified.timeIntervalSince1970,
                    size: values.fileSize ?? 0,
                    createdAt: (values.creationDate ?? modified).timeIntervalSince1970))
            }
        }
        return (directories.sorted(), found.sorted { $0.path < $1.path })
    }

    private func reconcileDecks(_ directories: [String]) throws -> Bool {
        var changed = false
        let existing = Dictionary(
            uniqueKeysWithValues: try db.query(
                "SELECT path, newPerDay, reviewsPerDay, desiredRetention FROM decks", [],
                { ($0.string(0), [Double($0.int(1)), Double($0.int(2)), $0.double(3)]) }))
        for path in [""] + directories {
            let settings = readSettings(deckPath: path)
            let values = [Double(settings.newPerDay), Double(settings.reviewsPerDay), settings.desiredRetention]
            if existing[path] == nil {
                try db.run(
                    "INSERT INTO decks (path, newPerDay, reviewsPerDay, desiredRetention) VALUES (?, ?, ?, ?)",
                    [path, settings.newPerDay, settings.reviewsPerDay, settings.desiredRetention])
                changed = true
            } else if existing[path] != values {
                try db.run(
                    "UPDATE decks SET newPerDay = ?, reviewsPerDay = ?, desiredRetention = ? WHERE path = ?",
                    [settings.newPerDay, settings.reviewsPerDay, settings.desiredRetention, path])
                changed = true
            }
        }
        return changed
    }

    private func reconcileNotes(_ found: [FileInfo]) throws -> Bool {
        struct Known {
            var id: Int64
            var path: String
            var mtime: Double
            var size: Int
        }
        var changed = false
        let known = Dictionary(
            uniqueKeysWithValues: try db.query(
                "SELECT stem, id, path, mtime, size FROM notes", [],
                { ($0.string(0), Known(id: $0.int64(1), path: $0.string(2), mtime: $0.double(3), size: $0.int(4))) }))
        let deckIDs = Dictionary(
            uniqueKeysWithValues: try db.query("SELECT path, id FROM decks", [], { ($0.string(0), $0.int64(1)) }))

        var seen = Set<String>()
        var added: [(stem: String, text: String)] = []
        var duplicates: [String] = []
        for file in found {
            guard seen.insert(file.stem).inserted else {
                duplicates.append(file.path)
                continue
            }
            if let old = known[file.stem], old.path == file.path, old.mtime == file.mtime, old.size == file.size {
                continue
            }
            guard let deckID = deckIDs[file.deckPath],
                  let text = try? String(contentsOf: root.appendingPathComponent(file.path), encoding: .utf8)
            else {
                seen.remove(file.stem)
                continue
            }
            try save(file, text: text.trimmed, deckID: deckID, existingID: known[file.stem]?.id)
            if known[file.stem] == nil { added.append((file.stem, text.trimmed)) }
            changed = true
        }
        if duplicates != duplicateFiles {
            duplicateFiles = duplicates
            changed = true
        }

        // A file that vanished while an identical new one appeared was renamed: carry its
        // history over. Then forget the files that are gone.
        for (stem, old) in known where !seen.contains(stem) {
            let text = try db.query("SELECT text FROM notes WHERE id = ?", [old.id], { $0.string(0) }).first
            if let match = added.firstIndex(where: { $0.text == text }) {
                let renamed = added.remove(at: match)
                if try !hasHistory(stem: renamed.stem), try hasHistory(stem: stem) {
                    var event = LogEvent(t: Date())
                    event.rename = stem
                    event.to = renamed.stem
                    try append(event)
                }
            }
            try db.run("DELETE FROM notes WHERE id = ?", [old.id])
            changed = true
        }
        return changed
    }

    /// Writes one note file's contents into the cache and brings its cards in line.
    @discardableResult
    private func save(_ file: FileInfo, text: String, deckID: Int64, existingID: Int64?) throws -> Int64 {
        let id: Int64
        if let existingID {
            try db.run(
                "UPDATE notes SET deckID = ?, path = ?, text = ?, mtime = ?, size = ? WHERE id = ?",
                [deckID, file.path, text, file.mtime, file.size, existingID])
            id = existingID
        } else {
            id = try db.run(
                "INSERT INTO notes (deckID, stem, path, text, mtime, size, createdAt) VALUES (?, ?, ?, ?, ?, ?, ?)",
                [deckID, file.stem, file.path, text, file.mtime, file.size,
                 Self.date(fromStem: file.stem)?.timeIntervalSince1970 ?? file.createdAt])
        }
        let wanted = Set(NoteParser.faces(text).map(\.ordinal))
        let existing = Set(try db.query("SELECT ordinal FROM cards WHERE noteID = ?", [id]) { $0.int(0) })
        for ordinal in wanted.subtracting(existing).sorted() {
            try db.run(
                "INSERT INTO cards (noteID, ordinal, key) VALUES (?, ?, ?)",
                [id, ordinal, "\(file.stem)#\(ordinal)"])
        }
        for ordinal in existing.subtracting(wanted) {
            try db.run("DELETE FROM cards WHERE noteID = ? AND ordinal = ?", [id, ordinal])
        }
        try db.run("DELETE FROM tags WHERE noteID = ?", [id])
        for tag in NoteParser.tags(text) {
            try db.run("INSERT INTO tags (noteID, tag) VALUES (?, ?)", [id, tag])
        }
        return id
    }

    private func hasHistory(stem: String) throws -> Bool {
        try db.count(
            "SELECT COUNT(*) FROM states WHERE substr(key, 1, length(?) + 1) = ? || '#'", [stem, stem]) > 0
    }

    private func fileInfo(path: String) throws -> FileInfo {
        let url = root.appendingPathComponent(path)
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .creationDateKey])
        let modified = values.contentModificationDate ?? Date()
        return FileInfo(
            path: path, stem: url.deletingPathExtension().lastPathComponent,
            deckPath: (path as NSString).deletingLastPathComponent,
            mtime: modified.timeIntervalSince1970, size: values.fileSize ?? 0,
            createdAt: (values.creationDate ?? modified).timeIntervalSince1970)
    }

    // MARK: - Review log

    private func append(_ event: LogEvent) throws {
        let line = try LogCodec.encode(event) + "\n"
        let url = logDirectory.appendingPathComponent(ownLogName)
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line.utf8))
        try handle.synchronize()
        try db.transaction { _ = try ingestLogs() }
    }

    /// Reads whatever has been added to any device's log since last time.
    private func ingestLogs() throws -> Bool {
        let names = ((try? files.contentsOfDirectory(atPath: logDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.sorted()
        var offsets = Dictionary(
            uniqueKeysWithValues: try db.query("SELECT name, offset FROM logs", [], { ($0.string(0), $0.int(1)) }))
        func size(_ name: String) -> Int {
            ((try? files.attributesOfItem(atPath: logDirectory.appendingPathComponent(name).path))?[.size] as? Int) ?? 0
        }

        // A log that got shorter, or went away, was changed behind our back: start over.
        let shrunk = offsets.contains { name, offset in !names.contains(name) || size(name) < offset }
        var changed = false
        if shrunk {
            for table in ["states", "reviews", "logs", "renames"] { try db.execute("DELETE FROM \(table)") }
            offsets = [:]
            changed = true
        }

        for name in names {
            let offset = offsets[name] ?? 0
            guard size(name) > offset else { continue }
            let handle = try FileHandle(forReadingFrom: logDirectory.appendingPathComponent(name))
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.readToEnd() ?? Data()
            // Only whole lines count; a line still being written is picked up next time.
            guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            let complete = data[data.startIndex...lastNewline]
            let device = String(name.dropLast(".jsonl".count))
            for line in String(decoding: complete, as: UTF8.self).split(separator: "\n") {
                if let event = LogCodec.decode(String(line)) {
                    try apply(event, device: device, line: String(line))
                }
            }
            try db.run(
                "INSERT INTO logs (name, offset) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET offset = excluded.offset",
                [name, offset + complete.count])
            changed = true
        }
        return changed
    }

    private func apply(_ event: LogEvent, device: String, line: String) throws {
        if let old = event.rename, let new = event.to {
            try db.run("INSERT OR REPLACE INTO renames (old, new) VALUES (?, ?)", [old, new])
            try db.run(
                "UPDATE OR IGNORE states SET key = ? || substr(key, length(?) + 1) WHERE substr(key, 1, length(?) + 1) = ? || '#'",
                [new, old, old, old])
            try db.run(
                "UPDATE reviews SET key = ? || substr(key, length(?) + 1) WHERE substr(key, 1, length(?) + 1) = ? || '#'",
                [new, old, old, old])
            return
        }
        guard let card = event.card else { return }
        let key = try resolve(card)

        if let rating = event.rating, let before = event.before.flatMap(CardState.init(name:)),
           event.state.flatMap(CardState.init(name:)) != nil, event.due != nil {
            try db.run(
                "INSERT INTO reviews (key, date, rating, stateBefore, device, line) VALUES (?, ?, ?, ?, ?, ?)",
                [key, event.t, rating, before.rawValue, device, line])
            try applyLatestReview(key)
        } else if let suspended = event.suspended {
            try db.run(
                """
                INSERT INTO states (key, suspended, suspendedAt) VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET suspended = excluded.suspended, suspendedAt = excluded.suspendedAt
                WHERE excluded.suspendedAt >= states.suspendedAt
                """, [key, suspended, event.t])
        }
    }

    /// A card key as it is today, following any renames of its note file.
    private func resolve(_ key: String) throws -> String {
        guard let hash = key.lastIndex(of: "#") else { return key }
        var stem = String(key[..<hash])
        for _ in 0..<16 {
            guard let next = try db.query("SELECT new FROM renames WHERE old = ?", [stem], { $0.string(0) }).first,
                  next != stem else { break }
            stem = next
        }
        return stem + key[hash...]
    }

    /// Sets a card's schedule from its most recent review, wherever that review was made.
    /// With no reviews left (after an undo) the card is new again.
    private func applyLatestReview(_ key: String) throws {
        let latest = try db.query(
            "SELECT line FROM reviews WHERE key = ? ORDER BY date DESC, id DESC LIMIT 1", [key], { $0.string(0) }
        ).first.flatMap(LogCodec.decode)

        guard let event = latest, let state = event.state.flatMap(CardState.init(name:)), let due = event.due else {
            try db.run(
                """
                UPDATE states SET state = 0, due = 0, stability = NULL, difficulty = NULL, step = 0,
                    scheduledDays = 0, lastReview = NULL, reps = 0, lapses = 0 WHERE key = ?
                """, [key])
            return
        }
        try db.run(
            """
            INSERT INTO states (key, state, due, stability, difficulty, step, scheduledDays, lastReview, reps, lapses)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET state = excluded.state, due = excluded.due,
                stability = excluded.stability, difficulty = excluded.difficulty, step = excluded.step,
                scheduledDays = excluded.scheduledDays, lastReview = excluded.lastReview,
                reps = excluded.reps, lapses = excluded.lapses
            """,
            [key, state.rawValue, due, event.stability, event.difficulty, event.step ?? 0,
             event.days ?? 0, event.t, event.reps ?? 0, event.lapses ?? 0])
    }

    // MARK: - Decks

    /// All decks, parents before children. The first is the vault itself.
    public func decks() throws -> [Deck] {
        try db.query("SELECT \(Self.deckColumns) FROM decks ORDER BY path COLLATE NOCASE", [], deck)
    }

    public func deck(id: Int64) throws -> Deck {
        guard let found = try db.query("SELECT \(Self.deckColumns) FROM decks WHERE id = ?", [id], deck).first
        else { throw VaultError.notFound }
        return found
    }

    public func deck(path: String) throws -> Deck {
        guard let found = try db.query("SELECT \(Self.deckColumns) FROM decks WHERE path = ?", [path], deck).first
        else { throw VaultError.notFound }
        return found
    }

    /// Creates a deck folder. "Languages/Spanish" creates both levels.
    @discardableResult
    public func createDeck(name: String) throws -> Deck {
        let components = try name.split(separator: "/").map { try Self.validated(String($0)) }
        guard !components.isEmpty, components.first != Self.mediaFolder else { throw VaultError.invalidName }
        let path = components.joined(separator: "/")
        let url = root.appendingPathComponent(path, isDirectory: true)
        guard !files.fileExists(atPath: url.path) else { throw VaultError.nameTaken }
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        try sync()
        return try deck(path: path)
    }

    /// Saves a deck's settings and, if its name changed, renames its folder.
    @discardableResult
    public func updateDeck(_ deck: Deck) throws -> Deck {
        let current = try self.deck(id: deck.id)
        var path = current.path
        if !current.isRoot, deck.name != current.name {
            let name = try Self.validated(deck.name)
            let parent = (current.path as NSString).deletingLastPathComponent
            path = parent.isEmpty ? name : "\(parent)/\(name)"
            guard path != Self.mediaFolder else { throw VaultError.invalidName }
            let destination = root.appendingPathComponent(path, isDirectory: true)
            // A change of letter case alone is the same folder on most Macs.
            let sameFolder = path.lowercased() == current.path.lowercased()
            guard sameFolder || !files.fileExists(atPath: destination.path) else { throw VaultError.nameTaken }
            try files.moveItem(at: root.appendingPathComponent(current.path, isDirectory: true), to: destination)
        }

        var settings = DeckSettings()
        settings.newPerDay = max(deck.newPerDay, 0)
        settings.reviewsPerDay = max(deck.reviewsPerDay, 0)
        settings.desiredRetention = min(max(deck.desiredRetention, 0.7), 0.99)
        let settingsURL = root.appendingPathComponent(path, isDirectory: true).appendingPathComponent(Self.settingsFile)
        if settings.isDefault {
            try? files.removeItem(at: settingsURL)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: settingsURL, options: .atomic)
        }
        try sync()
        return try self.deck(path: path)
    }

    /// Moves the deck's folder, with everything in it, to the Trash.
    public func deleteDeck(id: Int64) throws {
        let deck = try deck(id: id)
        guard !deck.isRoot else { throw VaultError.invalidName }
        try discard(root.appendingPathComponent(deck.path, isDirectory: true))
        try sync()
    }

    private func readSettings(deckPath: String) -> DeckSettings {
        let url = root.appendingPathComponent(deckPath, isDirectory: true).appendingPathComponent(Self.settingsFile)
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(DeckSettings.self, from: data) else { return DeckSettings() }
        return settings
    }

    private static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty, !trimmed.hasPrefix("."), !trimmed.contains("/"), !trimmed.contains(":")
        else { throw VaultError.invalidName }
        return trimmed
    }

    /// Trash where there is one, so a mistake can be put back; otherwise delete.
    private func discard(_ url: URL) throws {
        if usesTrash, (try? files.trashItem(at: url, resultingItemURL: nil)) != nil { return }
        try files.removeItem(at: url)
    }

    // MARK: - Notes

    /// Writes a new note file into the deck's folder.
    @discardableResult
    public func addNote(deckID: Int64, text: String, now: Date = Date()) throws -> Note {
        guard !NoteParser.faces(text).isEmpty else { throw VaultError.incompleteNote }
        let deck = try deck(id: deckID)
        let stem = try newStem(at: now)
        let path = deck.isRoot ? "\(stem).md" : "\(deck.path)/\(stem).md"
        try write(text, to: path)
        let id = try db.transaction {
            try save(try fileInfo(path: path), text: text.trimmed, deckID: deckID, existingID: nil)
        }
        return try note(id: id)
    }

    /// Adds many notes at once, skipping any that aren't complete cards. Returns how many were added.
    @discardableResult
    public func addNotes(deckID: Int64, texts: [String], now: Date = Date()) throws -> Int {
        var added = 0
        for text in texts where !NoteParser.faces(text).isEmpty {
            try addNote(deckID: deckID, text: text, now: now)
            added += 1
        }
        return added
    }

    /// Rewrites a note's file. Cards that still exist keep their schedule.
    public func updateNote(id: Int64, text: String) throws {
        guard !NoteParser.faces(text).isEmpty else { throw VaultError.incompleteNote }
        let note = try note(id: id)
        try write(text, to: note.path)
        try db.transaction {
            _ = try save(try fileInfo(path: note.path), text: text.trimmed, deckID: note.deckID, existingID: id)
        }
    }

    /// Moves the note's file to the Trash. Its history stays in the log, so putting the
    /// file back restores its schedule.
    public func deleteNote(id: Int64) throws {
        let note = try note(id: id)
        let url = fileURL(for: note)
        if files.fileExists(atPath: url.path) { try discard(url) }
        try db.run("DELETE FROM notes WHERE id = ?", [id])
    }

    public func note(id: Int64) throws -> Note {
        guard let found = try db.query("SELECT \(Self.noteColumns) FROM notes n WHERE n.id = ?", [id], Self.note).first
        else { throw VaultError.notFound }
        return found
    }

    public func fileURL(for note: Note) -> URL {
        root.appendingPathComponent(note.path)
    }

    /// Notes in a deck and the decks inside it, newest first, optionally only those
    /// containing `search`.
    public func notes(deckID: Int64, search: String = "", limit: Int = 2000) throws -> [NoteSummary] {
        let term = search.trimmed
        let scope = Self.inDeck(try deck(id: deckID).path)
        var values = scope.values
        var filter = ""
        if !term.isEmpty {
            filter = "AND instr(lower(n.text), lower(?)) > 0"
            values.append(term)
        }
        values.append(limit)
        return try db.query(
            """
            SELECT \(Self.noteColumns), COUNT(c.id),
                   MIN(CASE WHEN COALESCE(s.state, 0) != 0 THEN s.due END), COALESCE(MAX(s.suspended), 0)
            FROM notes n LEFT JOIN cards c ON c.noteID = n.id LEFT JOIN states s ON s.key = c.key
            WHERE \(scope.sql) \(filter)
            GROUP BY n.id ORDER BY n.createdAt DESC, n.stem DESC LIMIT ?
            """, values
        ) { row in
            NoteSummary(
                note: Self.note(row), cardCount: row.int(7), nextDue: row.optionalDate(8), suspended: row.bool(9))
        }
    }

    /// Every tag used anywhere in the folder, with the tags they are nested in, A to Z.
    public func tags() throws -> [String] {
        Tags.withAncestors(try db.query("SELECT DISTINCT tag FROM tags", [], { $0.string(0) }))
    }

    /// How many notes are in a deck and the decks inside it.
    public func noteCount(deckID: Int64) throws -> Int {
        guard let deck = try? deck(id: deckID) else { return 0 }
        let scope = Self.inDeck(deck.path)
        return try db.count("SELECT COUNT(*) FROM notes n WHERE \(scope.sql)", scope.values)
    }

    /// Suspended notes are kept but never shown for study.
    public func setSuspended(_ suspended: Bool, noteID: Int64, now: Date = Date()) throws {
        for card in try cards(noteID: noteID) {
            var event = LogEvent(t: now)
            event.card = card.key
            event.suspended = suspended
            try append(event)
        }
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.trimmed + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static let stemFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// When a note was made, read from a file name panki chose. This survives copying
    /// and syncing, which a file's creation date does not.
    static func date(fromStem stem: String) -> Date? {
        guard stem.count >= 15 else { return nil }
        return stemFormatter.date(from: String(stem.prefix(15)))
    }

    /// A file name from the time, unique in the whole vault: "20261229-201403", then
    /// "20261229-201403-002" and so on for notes made in the same second.
    private func newStem(at date: Date) throws -> String {
        let base = Self.stemFormatter.string(from: date)
        var stem = base
        var suffix = 1
        while try db.count("SELECT COUNT(*) FROM notes WHERE stem = ? COLLATE NOCASE", [stem]) > 0 {
            suffix += 1
            stem = base + String(format: "-%03d", suffix)
        }
        return stem
    }

    // MARK: - Cards

    public func card(id: Int64) throws -> Card {
        guard let found = try db.query("\(Self.cardSelect) WHERE c.id = ?", [id], Self.card).first
        else { throw VaultError.notFound }
        return found
    }

    public func cards(noteID: Int64) throws -> [Card] {
        try db.query("\(Self.cardSelect) WHERE c.noteID = ? ORDER BY c.ordinal", [noteID], Self.card)
    }

    // MARK: - Studying

    /// How many cards are waiting in a deck and the decks inside it, after daily limits.
    public func counts(deckID: Int64, now: Date = Date()) throws -> DeckCounts {
        let deck = try deck(id: deckID)
        let scheduler = Scheduler(deck: deck)
        let today = scheduler.startOfDay(now)
        let tomorrow = scheduler.calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86400)
        let limits = try remainingLimits(deck, today: today)
        let scope = Self.inDeck(deck.path)

        let new = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE \(scope.sql) AND \(Self.active) AND \(Self.state) = 0 AND \(Self.notBuried)",
            scope.values + [today])
        let learning = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE \(scope.sql) AND \(Self.active) AND \(Self.state) IN (1, 3) AND s.due < ?",
            scope.values + [tomorrow])
        let review = try db.count(
            "SELECT COUNT(*) \(Self.cardFrom) WHERE \(scope.sql) AND \(Self.active) AND \(Self.state) = 2 AND s.due <= ? AND \(Self.notBuried)",
            scope.values + [now, today])
        return DeckCounts(new: min(new, limits.new), learning: learning, review: min(review, limits.review))
    }

    /// The card to show next, or nil when the deck is done for now.
    /// Order: learning cards that are due, then reviews, then new cards, then learning
    /// cards that are almost due.
    public func nextCard(deckID: Int64, now: Date = Date()) throws -> StudyItem? {
        let deck = try deck(id: deckID)
        let today = Scheduler(deck: deck).startOfDay(now)
        let limits = try remainingLimits(deck, today: today)
        let scope = Self.inDeck(deck.path)
        let base = "\(Self.cardSelect) WHERE \(scope.sql) AND \(Self.active)"

        func first(_ condition: String, _ values: [DatabaseValue?], order: String) throws -> Card? {
            try db.query("\(base) AND \(condition) ORDER BY \(order) LIMIT 1", scope.values + values, Self.card).first
        }

        var card = try first("\(Self.state) IN (1, 3) AND s.due <= ?", [now], order: "s.due, c.id")
        if card == nil, limits.review > 0 {
            card = try first(
                "\(Self.state) = 2 AND s.due <= ? AND \(Self.notBuried)", [now, today], order: "s.due, c.id")
        }
        if card == nil, limits.new > 0 {
            card = try first("\(Self.state) = 0 AND \(Self.notBuried)", [today], order: "n.createdAt, n.stem, c.ordinal")
        }
        if card == nil {
            card = try first(
                "\(Self.state) IN (1, 3) AND s.due <= ?", [now.addingTimeInterval(Scheduler.learnAheadLimit)],
                order: "s.due, c.id")
        }
        return try card.map(studyItem)
    }

    /// When the next learning card in the deck comes due, if any are waiting.
    public func nextLearningDue(deckID: Int64) throws -> Date? {
        let scope = Self.inDeck(try deck(id: deckID).path)
        return try db.query(
            "SELECT MIN(s.due) \(Self.cardFrom) WHERE \(scope.sql) AND \(Self.active) AND \(Self.state) IN (1, 3)",
            scope.values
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

    /// Records an answer in this device's log and reschedules the card. Returns the
    /// card's new state.
    @discardableResult
    public func answer(_ card: Card, _ rating: Rating, now: Date = Date()) throws -> Card {
        let next = try scheduler(for: card).answer(card, rating, now: now)
        try append(LogEvent(review: card, rating: rating, next: next, at: now))
        return try self.card(id: card.id)
    }

    /// Takes back this device's most recent answer, if it was for a card in the given deck.
    /// Returns the card as it is afterwards, or nil if there is nothing to undo.
    public func undoLastReview(deckID: Int64) throws -> Card? {
        let url = logDirectory.appendingPathComponent(ownLogName)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let body = data.last == UInt8(ascii: "\n") ? data.dropLast() : data[...]
        let lineStart = body.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? body.startIndex
        guard let event = LogCodec.decode(String(decoding: body[lineStart...], as: UTF8.self)),
              event.rating != nil, let logged = event.card else { return nil }

        let key = try resolve(logged)
        let scope = Self.inDeck(try deck(id: deckID).path)
        guard let card = try db.query(
            "\(Self.cardSelect) WHERE \(scope.sql) AND c.key = ?", scope.values + [key], Self.card).first
        else { return nil }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(lineStart - data.startIndex))
        try handle.synchronize()
        try db.transaction {
            try db.run(
                """
                DELETE FROM reviews WHERE id = (
                    SELECT id FROM reviews WHERE key = ? AND device = ? ORDER BY date DESC, id DESC LIMIT 1)
                """, [key, deviceID])
            try applyLatestReview(key)
            try db.run("UPDATE logs SET offset = ? WHERE name = ?", [lineStart - data.startIndex, ownLogName])
        }
        return try self.card(id: card.id)
    }

    /// How many answers were given in a deck during the current study day, on any device.
    public func reviewedToday(deckID: Int64, now: Date = Date()) throws -> Int {
        let scope = Self.inDeck(try deck(id: deckID).path)
        return try db.count(
            "SELECT COUNT(*) FROM reviews r JOIN cards c ON c.key = r.key JOIN notes n ON n.id = c.noteID WHERE \(scope.sql) AND r.date >= ?",
            scope.values + [Scheduler().startOfDay(now)])
    }

    private func remainingLimits(_ deck: Deck, today: Date) throws -> (new: Int, review: Int) {
        let scope = Self.inDeck(deck.path)
        func done(_ state: CardState) throws -> Int {
            try db.count(
                "SELECT COUNT(*) FROM reviews r JOIN cards c ON c.key = r.key JOIN notes n ON n.id = c.noteID WHERE \(scope.sql) AND r.date >= ? AND r.stateBefore = ?",
                scope.values + [today, state.rawValue])
        }
        return (max(deck.newPerDay - (try done(.new)), 0), max(deck.reviewsPerDay - (try done(.review)), 0))
    }

    // MARK: - Media

    /// Stores image data and returns the file name to use in `![](name)`.
    /// Identical data is stored once.
    public func saveMedia(_ data: Data, fileExtension: String) throws -> String {
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = "\(digest).\(fileExtension.lowercased())"
        try files.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        let url = mediaDirectory.appendingPathComponent(name)
        if !files.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
        }
        return name
    }

    // MARK: - SQL pieces and row mapping

    private static let deckColumns = "id, path, newPerDay, reviewsPerDay, desiredRetention"
    private static let noteColumns = "n.id, n.deckID, n.stem, n.path, n.text, n.createdAt, n.mtime"
    private static let cardFrom = "FROM cards c JOIN notes n ON n.id = c.noteID LEFT JOIN states s ON s.key = c.key"
    private static let cardSelect = """
        SELECT c.id, c.noteID, n.deckID, c.ordinal, c.key, COALESCE(s.state, 0),
               CASE WHEN COALESCE(s.state, 0) = 0 THEN n.createdAt ELSE s.due END,
               s.stability, s.difficulty, COALESCE(s.step, 0), COALESCE(s.scheduledDays, 0), s.lastReview,
               COALESCE(s.reps, 0), COALESCE(s.lapses, 0), COALESCE(s.suspended, 0) \(cardFrom)
        """
    /// A card with no log entries has no row in `states`, which means new and not suspended.
    private static let state = "COALESCE(s.state, 0)"
    private static let active = "COALESCE(s.suspended, 0) = 0"
    /// Like Anki's sibling burying: once one card of a note has been answered today, the
    /// note's other cards wait until tomorrow. Takes the start of today as its parameter.
    private static let notBuried = """
        NOT EXISTS (SELECT 1 FROM reviews r JOIN cards x ON x.key = r.key
                    WHERE x.noteID = c.noteID AND x.id != c.id AND r.date >= ?)
        """

    /// Matches notes in the deck at `path` or in any deck inside it.
    private static func inDeck(_ path: String) -> (sql: String, values: [DatabaseValue?]) {
        (
            """
            n.deckID IN (SELECT id FROM decks
                         WHERE ? = '' OR path = ? OR substr(path, 1, length(?) + 1) = ? || '/')
            """,
            [path, path, path, path]
        )
    }

    private func deck(_ row: Row) -> Deck {
        let path = row.string(1)
        return Deck(
            id: row.int64(0), path: path,
            name: path.isEmpty ? root.lastPathComponent : (path as NSString).lastPathComponent,
            newPerDay: row.int(2), reviewsPerDay: row.int(3), desiredRetention: row.double(4))
    }

    private static func note(_ row: Row) -> Note {
        Note(
            id: row.int64(0), deckID: row.int64(1), stem: row.string(2), path: row.string(3),
            text: row.string(4), createdAt: row.date(5), modifiedAt: row.date(6))
    }

    private static func card(_ row: Row) -> Card {
        Card(
            id: row.int64(0), noteID: row.int64(1), deckID: row.int64(2), ordinal: row.int(3),
            key: row.string(4), state: CardState(rawValue: row.int(5)) ?? .new, due: row.date(6),
            stability: row.optionalDouble(7), difficulty: row.optionalDouble(8), step: row.int(9),
            scheduledDays: row.int(10), lastReview: row.optionalDate(11), reps: row.int(12),
            lapses: row.int(13), suspended: row.bool(14))
    }
}
