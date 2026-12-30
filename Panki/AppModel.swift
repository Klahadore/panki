import AppKit
import Foundation
import Observation
import PankiCore

struct AlertMessage: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// The app's state: the open folder, its decks, and what the window is showing.
@Observable
final class AppModel {
    /// The open folder of cards, or nil until one has been chosen.
    private(set) var vault: Vault?
    /// Why the last folder couldn't be opened; shown where the user picks a folder.
    private(set) var openError: String?

    private(set) var decks: [Deck] = []
    private(set) var counts: [Int64: DeckCounts] = [:]
    /// Increases whenever saved data changes, so views know to reload.
    private(set) var revision = 0

    var selection: Int64? {
        didSet {
            guard selection != oldValue else { return }
            if let path = selectedDeck?.path {
                UserDefaults.standard.set(path, forKey: Self.selectionKey)
            }
        }
    }
    /// The window shows either the study screen or the list of cards.
    var studying = false
    var alert: AlertMessage?
    var importing = false
    var creatingDeck = false
    var renamingDeck: Deck?
    var deletingDeck: Deck?
    /// Increases to ask the card composer to take keyboard focus.
    private(set) var composerFocus = 0

    /// The card restored by the most recent undo, for the study screen to show again.
    private(set) var undoneCard: Card?
    private(set) var undoCount = 0

    /// The name of the Obsidian vault whose tags are suggested, if one has been chosen.
    private(set) var obsidianVaultName: String?
    private var obsidianVault: URL?
    private var obsidianScoped = false
    private var obsidianWatcher: FolderWatcher?
    private var obsidianTags: [String] = []
    private var obsidianScan = 0
    /// Changes whenever the tags worth suggesting may have.
    var tagRevision: Int { revision &+ obsidianScan }

    private var watcher: FolderWatcher?
    /// The folder the sandbox has been asked to let us use, to hand back when we're done.
    private var scopedFolder: URL?
    private var reportedDuplicates: [String] = []

    private static let selectionKey = "selectedDeckPath"
    private static let bookmarkKey = "folderBookmark"
    private static let deviceKey = "deviceID"
    private static let obsidianKey = "obsidianVaultBookmark"

    init() {
        // `-vault <path>` opens a folder directly; handy for development.
        if let path = UserDefaults.standard.string(forKey: "vault") {
            open(URL(fileURLWithPath: path, isDirectory: true), remember: false)
        } else if let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale) {
                open(url, remember: stale)
            } else {
                openError = "panki can't find the folder it had open. Choose it again, or pick another."
            }
        }
        // `-obsidian <path>` reads tags from a folder directly; also for development.
        if let path = UserDefaults.standard.string(forKey: "obsidian") {
            useObsidianVault(URL(fileURLWithPath: path, isDirectory: true), remember: false)
        } else if let bookmark = UserDefaults.standard.data(forKey: Self.obsidianKey) {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale) {
                useObsidianVault(url, remember: stale)
            }
        }
    }

    var selectedDeck: Deck? { decks.first { $0.id == selection } }

    /// The deck's name once there is more than one to tell apart; otherwise just the app's.
    var windowTitle: String {
        guard decks.count > 1, let deck = selectedDeck, !deck.isRoot else { return "panki" }
        return deck.name
    }

    // MARK: - Opening a folder

    /// Asks which folder to use.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder for your cards. An empty folder is fine."
        if panel.runModal() == .OK, let url = panel.url {
            open(url, remember: true)
        }
    }

    // MARK: - Tags from Obsidian

    /// Asks for an Obsidian vault to take tag suggestions from. Nothing in it is changed.
    func chooseObsidianVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Tags"
        panel.message = "Choose your Obsidian vault. panki reads the tags in its notes and changes nothing."
        // The cards usually live inside the vault, so start there.
        panel.directoryURL = vault?.root.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            useObsidianVault(url, remember: true)
        }
    }

    func forgetObsidianVault() {
        obsidianWatcher?.stop()
        obsidianWatcher = nil
        if obsidianScoped { obsidianVault?.stopAccessingSecurityScopedResource() }
        obsidianVault = nil
        obsidianScoped = false
        obsidianVaultName = nil
        obsidianTags = []
        obsidianScan &+= 1
        UserDefaults.standard.removeObject(forKey: Self.obsidianKey)
    }

    private func useObsidianVault(_ url: URL, remember: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        guard (try? url.checkResourceIsReachable()) == true else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return
        }
        obsidianWatcher?.stop()
        if obsidianScoped { obsidianVault?.stopAccessingSecurityScopedResource() }
        obsidianVault = url
        obsidianScoped = scoped
        obsidianVaultName = url.lastPathComponent
        if remember, let bookmark = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(bookmark, forKey: Self.obsidianKey)
        }
        obsidianWatcher = FolderWatcher(url: url) { [weak self] in self?.scanObsidianVault() }
        scanObsidianVault()
    }

    /// Reads the vault's tags off the main thread; a big vault takes a moment.
    private func scanObsidianVault() {
        guard let url = obsidianVault else { return }
        Task { [weak self] in
            let tags = await Task.detached(priority: .utility) { ObsidianTags.scan(url) }.value
            guard let self, self.obsidianVault == url, tags != self.obsidianTags else { return }
            self.obsidianTags = tags
            self.obsidianScan &+= 1
        }
    }

    private func open(_ url: URL, remember: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let opened = try Vault(root: url, deviceID: Self.deviceID())
            close()
            vault = opened
            scopedFolder = scoped ? url : nil
            openError = nil
            if remember, let bookmark = try? url.bookmarkData(options: .withSecurityScope) {
                UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
            }
            watcher = FolderWatcher(url: url) { [weak self] in self?.folderChanged() }
            reload()
            let saved = UserDefaults.standard.string(forKey: Self.selectionKey)
            selection = (decks.first { $0.path == saved } ?? decks.first)?.id
            // Open ready to study, unless there is nothing to study yet.
            studying = (selection.flatMap { try? opened.noteCount(deckID: $0) } ?? 0) > 0
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            let message = "“\(url.lastPathComponent)” couldn't be opened. \(error.localizedDescription)"
            if vault == nil {
                openError = message
            } else {
                alert = AlertMessage(title: "Couldn't open that folder", message: message)
            }
        }
    }

    private func close() {
        watcher?.stop()
        watcher = nil
        scopedFolder?.stopAccessingSecurityScopedResource()
        scopedFolder = nil
        vault = nil
        decks = []
        counts = [:]
        reportedDuplicates = []
        studying = false
    }

    /// Something in the folder changed on disk: an edit elsewhere, or a sync.
    func folderChanged() {
        guard let vault else { return }
        if (try? vault.sync()) == true { reload() }
    }

    func showInFinder(_ deck: Deck) {
        guard let vault else { return }
        let url = deck.isRoot ? vault.root : vault.root.appendingPathComponent(deck.path, isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func showInFinder(_ note: Note) {
        guard let vault else { return }
        NSWorkspace.shared.activateFileViewerSelecting([vault.fileURL(for: note)])
    }

    /// Names this Mac's review log. Random, so nothing personal ends up in a shared folder.
    private static func deviceID() -> String {
        if let saved = UserDefaults.standard.string(forKey: deviceKey), !saved.isEmpty { return saved }
        let fresh = "mac-" + UUID().uuidString.prefix(8).lowercased()
        UserDefaults.standard.set(fresh, forKey: deviceKey)
        return fresh
    }

    // MARK: - Loading

    func reload() {
        let path = selectedDeck?.path
        attempt("Couldn't load your decks") { vault in
            decks = try vault.decks()
            revision += 1
        }
        refreshCounts()
        if selectedDeck == nil {
            // Ids don't outlive a renamed folder; its path may.
            selection = (decks.first { $0.path == path } ?? decks.first)?.id
        }
        reportDuplicates()
    }

    /// Due counts change as time passes, so this is also called on a timer.
    func refreshCounts() {
        guard let vault else { return }
        var updated: [Int64: DeckCounts] = [:]
        for deck in decks {
            updated[deck.id] = (try? vault.counts(deckID: deck.id)) ?? DeckCounts()
        }
        if updated != counts { counts = updated }
    }

    func counts(for deck: Deck) -> DeckCounts { counts[deck.id] ?? DeckCounts() }

    private func reportDuplicates() {
        guard let duplicates = vault?.duplicateFiles, duplicates != reportedDuplicates else { return }
        reportedDuplicates = duplicates
        guard !duplicates.isEmpty else { return }
        let listed = duplicates.prefix(5).joined(separator: "\n") + (duplicates.count > 5 ? "\n…" : "")
        alert = AlertMessage(
            title: duplicates.count == 1 ? "A file was skipped" : "\(duplicates.count) files were skipped",
            message: "Two cards can't share a file name, even in different folders. Rename to use:\n\(listed)")
    }

    // MARK: - Decks

    func createDeck(named name: String) {
        attempt("Couldn't create the deck") { vault in
            let deck = try vault.createDeck(name: name)
            reload()
            selection = deck.id
        }
    }

    func update(_ deck: Deck) {
        attempt("Couldn't save the deck") { vault in
            let wasSelected = selection == deck.id
            let saved = try vault.updateDeck(deck)
            reload()
            if wasSelected { selection = saved.id }
        }
    }

    func delete(_ deck: Deck) {
        attempt("Couldn't delete the deck") { vault in
            try vault.deleteDeck(id: deck.id)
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
        attempt("Couldn't add the card") { vault in
            try vault.addNote(deckID: deck.id, text: text)
            changed()
        }
    }

    @discardableResult
    func updateNote(id: Int64, text: String) -> Bool {
        attempt("Couldn't save the card") { vault in
            try vault.updateNote(id: id, text: text)
            changed()
        }
    }

    func deleteNote(id: Int64) {
        attempt("Couldn't delete the card") { vault in
            try vault.deleteNote(id: id)
            changed()
        }
    }

    func setSuspended(_ suspended: Bool, noteID: Int64) {
        attempt("Couldn't update the card") { vault in
            try vault.setSuspended(suspended, noteID: noteID)
            changed()
        }
    }

    /// Every tag in use, for the tags box to suggest.
    func knownTags() -> [String] {
        let own = (try? vault?.tags()) ?? []
        guard !obsidianTags.isEmpty else { return own }
        return Tags.unique(own + Tags.withAncestors(obsidianTags))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func saveImage(_ data: Data, fileExtension: String) -> String? {
        var name: String?
        attempt("Couldn't save the image") { vault in
            name = try vault.saveMedia(data, fileExtension: fileExtension)
        }
        return name
    }

    func importNotes(from url: URL) {
        guard let deck = selectedDeck else { return }
        attempt("Couldn't import that file") { vault in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let contents = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let notes = TextImport.notes(from: contents)
            let added = try vault.addNotes(deckID: deck.id, texts: notes)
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
        attempt("Couldn't save your answer") { vault in
            try vault.answer(card, rating)
            changed()
        }
    }

    /// Takes back the last answer in a deck and hands the card to the study screen.
    func undoAnswer(in deckID: Int64) {
        attempt("Couldn't undo") { vault in
            guard let card = try vault.undoLastReview(deckID: deckID) else { return }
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

    /// Runs work against the open folder and reports any failure in an alert.
    @discardableResult
    private func attempt(_ title: String, _ work: (Vault) throws -> Void) -> Bool {
        guard let vault else { return false }
        do {
            try work(vault)
            return true
        } catch {
            alert = AlertMessage(title: title, message: error.localizedDescription)
            return false
        }
    }
}
