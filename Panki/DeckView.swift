import PankiCore
import SwiftUI

/// A deck: what's due, the field for adding cards, and the cards already in it.
struct DeckView: View {
    @Environment(AppModel.self) private var model
    let deck: Deck

    @State private var draft = ""
    @State private var search = ""
    @State private var notes: [NoteSummary] = []
    @State private var total = 0
    @State private var editingID: Int64?
    @State private var editText = ""
    @State private var showingSettings = false

    private struct ReloadKey: Equatable {
        var revision: Int
        var search: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                NoteComposer(text: $draft, focusToken: model.composerFocus) {
                    if model.addNote(draft, to: deck) { draft = "" }
                }
                noteList
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(model.windowTitle)
        .searchable(text: $search, prompt: "Search cards")
        .task(id: ReloadKey(revision: model.revision, search: search)) { load() }
    }

    private func load() {
        guard let vault = model.vault else { return }
        do {
            notes = try vault.notes(deckID: deck.id, search: search)
            total = try vault.noteCount(deckID: deck.id)
        } catch {
            model.alert = AlertMessage(title: "Couldn't load the cards", message: error.localizedDescription)
        }
    }

    // MARK: - Header

    private var header: some View {
        let counts = model.counts(for: deck)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Cards")
                    .font(.system(size: 30, weight: .bold))
                DueSummary(counts: counts)
            }
            Spacer()
            Button {
                showingSettings.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Deck settings")
            .accessibilityLabel("Deck settings")
            .popover(isPresented: $showingSettings, arrowEdge: .bottom) {
                DeckSettingsView(deck: deck)
            }

            Button {
                model.studying = true
            } label: {
                Text(counts.total > 0 ? "Study" : "All caught up")
                    .frame(minWidth: 84)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(counts.total == 0)
        }
    }

    // MARK: - Notes

    @ViewBuilder
    private var noteList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if total > 0 {
                Text(search.isEmpty ? "\(total) \(total == 1 ? "note" : "notes")" : "\(notes.count) of \(total) notes")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if total == 0 {
                Text("No cards yet. Write your first one above.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else if notes.isEmpty {
                Text("No cards match “\(search)”.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(notes) { summary in
                        if editingID == summary.id {
                            NoteComposer(
                                text: $editText, autofocus: true, submitTitle: "Save",
                                onSubmit: {
                                    if model.updateNote(id: summary.id, text: editText) { editingID = nil }
                                },
                                onCancel: { editingID = nil },
                                onDelete: {
                                    editingID = nil
                                    model.deleteNote(id: summary.id)
                                }
                            )
                            .padding(.vertical, 8)
                        } else {
                            NoteRow(summary: summary) {
                                editText = summary.note.text
                                editingID = summary.id
                            }
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

/// "12 new · 3 learning · 40 to review"
struct DueSummary: View {
    let counts: DeckCounts

    var body: some View {
        if counts.total == 0 {
            Text("Nothing due right now")
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 14) {
                if counts.new > 0 { part(counts.new, "new", .blue) }
                if counts.learning > 0 { part(counts.learning, "learning", .orange) }
                if counts.review > 0 { part(counts.review, "to review", .green) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func part(_ count: Int, _ label: String, _ colour: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 7, height: 7).accessibilityHidden(true)
            Text("\(count) \(label)").monospacedDigit()
        }
        .foregroundStyle(.secondary)
    }
}

private struct NoteRow: View {
    @Environment(AppModel.self) private var model
    let summary: NoteSummary
    let onEdit: () -> Void

    var body: some View {
        let lines = NoteParser.summary(summary.note.text)
        Button(action: onEdit) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    InlineText(content: InlineContent(lines.title), fontSize: 13)
                        .lineLimit(1)
                    if !lines.subtitle.isEmpty {
                        InlineText(content: InlineContent(lines.subtitle), fontSize: 12)
                            .lineLimit(1)
                            .opacity(0.6)
                    }
                }
                Spacer(minLength: 0)
                let tags = NoteParser.tags(summary.note.text)
                if !tags.isEmpty {
                    Text(tags.map { "#\($0)" }.joined(separator: " "))
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .accessibilityLabel("Tags: \(tags.joined(separator: ", "))")
                }
                Text(status)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .opacity(summary.suspended || summary.cardCount == 0 ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edits this card")
        .contextMenu {
            Button("Edit", action: onEdit)
            if summary.cardCount > 0 {
                Button(summary.suspended ? "Resume" : "Suspend") {
                    model.setSuspended(!summary.suspended, noteID: summary.id)
                }
            }
            Button("Show in Finder") { model.showInFinder(summary.note) }
            Divider()
            Button("Delete", role: .destructive) { model.deleteNote(id: summary.id) }
        }
    }

    private var status: String {
        if summary.cardCount == 0 { return "not a card yet" }
        if summary.suspended { return "suspended" }
        guard let due = summary.nextDue else { return "new" }
        let delay = due.timeIntervalSinceNow
        return delay <= 0 ? "due" : "in \(Scheduler.label(for: delay))"
    }
}

struct DeckSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var deck: Deck

    init(deck: Deck) {
        _deck = State(initialValue: deck)
    }

    var body: some View {
        Form {
            Stepper(value: $deck.newPerDay, in: 0...999, step: 5) {
                LabeledContent("New cards a day", value: "\(deck.newPerDay)")
            }
            Stepper(value: $deck.reviewsPerDay, in: 0...9999, step: 50) {
                LabeledContent("Reviews a day", value: "\(deck.reviewsPerDay)")
            }
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Desired retention", value: "\(Int((deck.desiredRetention * 100).rounded()))%")
                Slider(value: $deck.desiredRetention, in: 0.7...0.97, step: 0.01)
                    .accessibilityLabel("Desired retention")
                Text("How likely you want to be to remember a card when it comes up. Higher means more reviews.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(width: 300)
        .onChange(of: deck) { _, updated in
            model.update(updated)
        }
    }
}
