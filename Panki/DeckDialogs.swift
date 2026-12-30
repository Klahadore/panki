import PankiCore
import SwiftUI

/// The dialogs behind File → New Deck…, Rename Deck… and Delete Deck….
struct DeckDialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var name = ""

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .alert("New Deck", isPresented: $model.creatingDeck) {
                TextField("Name", text: $name)
                Button("Create") { model.createDeck(named: name) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A deck is a folder inside your cards folder.")
            }
            .onChange(of: model.creatingDeck) { _, showing in
                if showing { name = "" }
            }
            .alert(
                "Rename Deck",
                isPresented: Binding(get: { model.renamingDeck != nil }, set: { if !$0 { model.renamingDeck = nil } }),
                presenting: model.renamingDeck
            ) { deck in
                TextField("Name", text: $name)
                Button("Rename") {
                    var renamed = deck
                    renamed.name = name
                    model.update(renamed)
                }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: model.renamingDeck) { _, deck in
                if let deck { name = deck.name }
            }
            .confirmationDialog(
                "Delete “\(model.deletingDeck?.name ?? "")”?",
                isPresented: Binding(get: { model.deletingDeck != nil }, set: { if !$0 { model.deletingDeck = nil } }),
                presenting: model.deletingDeck
            ) { deck in
                Button("Delete Deck", role: .destructive) { model.delete(deck) }
            } message: { _ in
                Text("Its folder, with every card in it, will be moved to the Trash.")
            }
    }
}
