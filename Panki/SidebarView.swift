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
            // The folder itself: everything in it, studied together.
            ForEach(model.decks.filter(\.isRoot)) { deck in
                DeckRow(deck: deck, counts: model.counts(for: deck))
                    .tag(deck.id)
                    .contextMenu {
                        Button("Show in Finder") { model.showInFinder(deck) }
                    }
            }
            let folders = model.decks.filter { !$0.isRoot }
            if !folders.isEmpty {
                Section("Decks") {
                    ForEach(folders) { deck in
                        DeckRow(deck: deck, counts: model.counts(for: deck))
                            .tag(deck.id)
                            .contextMenu {
                                Button("Rename…") {
                                    name = deck.name
                                    renaming = deck
                                }
                                Button("Show in Finder") { model.showInFinder(deck) }
                                Divider()
                                Button("Delete…", role: .destructive) { deleting = deck }
                            }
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
            Text("Its folder, with every card in it, will be moved to the Trash.")
        }
    }
}

private struct DeckRow: View {
    let deck: Deck
    let counts: DeckCounts

    var body: some View {
        HStack {
            Label(deck.name, systemImage: deck.isRoot ? "folder" : "rectangle.stack")
                .lineLimit(1)
                .padding(.leading, CGFloat(deck.depth) * 14)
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
