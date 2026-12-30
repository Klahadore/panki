import PankiCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var renaming: Deck?
    @State private var deleting: Deck?

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section("Decks") {
                ForEach(model.decks) { deck in
                    DeckRow(deck: deck, counts: model.counts(for: deck))
                        .tag(deck.id)
                        .contextMenu {
                            Button("Rename…") {
                                name = deck.name
                                renaming = deck
                            }
                            Button("Delete…", role: .destructive) { deleting = deck }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom, alignment: .leading) {
            Button {
                model.creatingDeck = true
            } label: {
                Label("New Deck", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(12)
        }
        .alert("New Deck", isPresented: $model.creatingDeck) {
            TextField("Name", text: $name)
            Button("Create") { model.createDeck(named: name) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.creatingDeck) { _, showing in
            if showing { name = "" }
        }
        .alert("Rename Deck", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") {
                if var deck = renaming {
                    deck.name = name
                    model.update(deck)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { deck in
            Button("Delete Deck", role: .destructive) { model.delete(deck) }
        } message: { _ in
            Text("All of its cards and their review history will be deleted. This can't be undone.")
        }
    }
}

private struct DeckRow: View {
    let deck: Deck
    let counts: DeckCounts

    var body: some View {
        HStack {
            Label(deck.name, systemImage: "rectangle.stack")
                .lineLimit(1)
            Spacer()
            if counts.total > 0 {
                Text("\(counts.total)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(deck.name)
        .accessibilityValue(counts.total == 0 ? "Nothing due" : "\(counts.total) due")
    }
}
