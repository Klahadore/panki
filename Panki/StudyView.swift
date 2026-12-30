import PankiCore
import SwiftUI

/// Reviewing: one card at a time. This is what the window opens to.
/// Space shows the answer; 1–4 (or Space for Good) grade it.
struct StudyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    let deck: Deck

    @State private var item: StudyItem?
    @State private var revealed = false
    @State private var previews: [Rating: Card] = [:]
    @State private var shownAt = Date()
    @State private var loaded = false
    /// When the next learning card comes due, if the deck is otherwise finished.
    @State private var nextDue: Date?
    @State private var answered = 0
    @State private var editing = false
    @State private var editText = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if editing, let item {
                ScrollView {
                    NoteComposer(
                        text: $editText, autofocus: true, submitTitle: "Save",
                        onSubmit: { saveEdit(of: item) },
                        onCancel: { editing = false }
                    )
                    .padding(32)
                    .frame(maxWidth: 780)
                    .frame(maxWidth: .infinity)
                }
            } else if let item {
                card(item)
                Divider()
                answerBar
            } else if loaded {
                finished
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(model.windowTitle)
        .task { load() }
        .task(id: nextDue) { await waitForNextCard() }
        .onChange(of: model.undoCount) { showUndoneCard() }
        .onDisappear { undoManager?.removeAllActions(withTarget: model) }
    }

    // MARK: - Pieces

    private var topBar: some View {
        HStack(spacing: 14) {
            Button("Cards") { model.studying = false }
                .keyboardShortcut(.cancelAction)
                .disabled(editing)
                .help("See, edit and add cards (Esc)")
            Spacer()
            DueSummary(counts: model.counts(for: deck))
            Spacer()
            Button("Undo") { undoManager?.undo() }
                .disabled(answered == 0 || editing)
                .help("Take back your last answer (⌘Z)")
            Button("Edit") { beginEditing() }
                .keyboardShortcut("e", modifiers: [])
                .disabled(item == nil || editing)
                .help("Edit this card (E)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func card(_ item: StudyItem) -> some View {
        GeometryReader { proxy in
          ScrollView {
            VStack(spacing: 24) {
                if revealed, item.face.isCloze {
                    MarkdownView(text: item.face.back, fontSize: 20)
                } else {
                    MarkdownView(text: item.face.front, fontSize: 20)
                    if revealed {
                        Divider()
                        MarkdownView(text: item.face.back, fontSize: 20)
                    }
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 40)
            .frame(maxWidth: 720)
            // Short cards sit in the middle of the window; long ones scroll.
            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
          }
        }
        .id(item.id)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(revealed ? "Card, answer showing" : "Card, question")
    }

    private var answerBar: some View {
        Group {
            if revealed {
                HStack(spacing: 10) {
                    ForEach(Rating.allCases, id: \.self) { rating in
                        AnswerButton(rating: rating, interval: intervalLabel(rating)) { grade(rating) }
                    }
                }
                // Space also means Good, as in Anki.
                .background {
                    Button("Good") { grade(.good) }
                        .keyboardShortcut(.space, modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            } else {
                Button {
                    revealed = true
                } label: {
                    Text("Show Answer")
                        .frame(maxWidth: 260)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.space, modifiers: [])
                .help("Show the answer (Space)")
            }
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }

    private var finished: some View {
        ContentUnavailableView {
            Label("All caught up", systemImage: "checkmark.circle")
        } description: {
            if let nextDue {
                Text("The next card is ready \(nextDue, format: .relative(presentation: .named)).")
            } else {
                Text("You've finished for today.")
            }
        } actions: {
            Button("Add Cards") { model.focusComposer() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Actions

    private func load() {
        guard let vault = model.vault else { return }
        do {
            let next = try vault.nextCard(deckID: deck.id)
            show(next)
            nextDue = next == nil ? try vault.nextLearningDue(deckID: deck.id) : nil
        } catch {
            model.alert = AlertMessage(title: "Couldn't load the next card", message: error.localizedDescription)
        }
        loaded = true
    }

    private func show(_ next: StudyItem?) {
        item = next
        revealed = false
        editing = false
        shownAt = Date()
        previews = [:]
        if let next, let scheduler = try? model.vault?.scheduler(for: next.card) {
            previews = scheduler.preview(next.card, now: shownAt)
        }
    }

    private func intervalLabel(_ rating: Rating) -> String {
        guard let card = previews[rating] else { return "" }
        let delay = card.state == .review
            ? Double(card.scheduledDays) * 86400
            : card.due.timeIntervalSince(shownAt)
        return Scheduler.label(for: delay)
    }

    private func grade(_ rating: Rating) {
        guard let item, revealed, model.answer(item.card, rating) else { return }
        answered += 1
        let deckID = deck.id
        undoManager?.registerUndo(withTarget: model) { model in
            model.undoAnswer(in: deckID)
        }
        undoManager?.setActionName("Answer")
        load()
    }

    private func showUndoneCard() {
        guard let card = model.undoneCard, let vault = model.vault else { return }
        answered = max(answered - 1, 0)
        if let restored = try? vault.studyItem(card) {
            show(restored)
            nextDue = nil
        } else {
            load()
        }
    }

    private func beginEditing() {
        guard let item else { return }
        editText = item.note.text
        editing = true
    }

    private func saveEdit(of item: StudyItem) {
        guard model.updateNote(id: item.note.id, text: editText), let vault = model.vault else { return }
        // The card may be gone if its cloze was removed; then move on.
        if let card = try? vault.card(id: item.card.id), let updated = try? vault.studyItem(card) {
            let wasRevealed = revealed
            show(updated)
            revealed = wasRevealed
        } else {
            load()
        }
    }

    /// When only waiting cards are left, come back when the first is nearly due.
    private func waitForNextCard() async {
        guard let nextDue else { return }
        let wake = nextDue.addingTimeInterval(-Scheduler.learnAheadLimit).timeIntervalSinceNow
        try? await Task.sleep(for: .seconds(max(wake, 1)))
        guard !Task.isCancelled, item == nil else { return }
        load()
        model.refreshCounts()
    }
}

private struct AnswerButton: View {
    let rating: Rating
    let interval: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(rating.title)
                    .fontWeight(.medium)
                Text(interval)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(colour)
        .keyboardShortcut(KeyEquivalent(Character("\(rating.rawValue)")), modifiers: [])
        .help("\(rating.title) (\(rating.rawValue))")
        .accessibilityLabel("\(rating.title), next review in \(interval)")
    }

    private var colour: Color {
        switch rating {
        case .again: .red
        case .hard: .orange
        case .good: .green
        case .easy: .blue
        }
    }
}
