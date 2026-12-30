import SwiftUI
import UniformTypeIdentifiers

@main
struct PankiApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        @Bindable var model = model
        Window("panki", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 1040, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Card") { model.focusComposer() }
                    .keyboardShortcut("n")
                    .disabled(model.selectedDeck == nil)
                Divider()
                Button("Open Folder…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Import…") { model.importing = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(model.selectedDeck == nil)
                if let name = model.obsidianVaultName {
                    Button("Stop Using Tags from “\(name)”") { model.forgetObsidianVault() }
                } else {
                    Button("Use Tags from Obsidian Vault…") { model.chooseObsidianVault() }
                }
                Divider()
                // Decks are optional: everything works with the folder alone.
                Picker("Deck", selection: $model.selection) {
                    ForEach(model.decks) { deck in
                        Text(deck.isRoot ? "All Cards" : String(repeating: "    ", count: deck.depth) + deck.name)
                            .tag(Optional(deck.id))
                    }
                }
                .disabled(model.decks.count < 2)
                Button("New Deck…") { model.creatingDeck = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.vault == nil)
                Button("Rename Deck…") { model.renamingDeck = model.selectedDeck }
                    .disabled(model.selectedDeck?.isRoot ?? true)
                Button("Delete Deck…") { model.deletingDeck = model.selectedDeck }
                    .disabled(model.selectedDeck?.isRoot ?? true)
                Button("Show in Finder") {
                    if let deck = model.selectedDeck { model.showInFinder(deck) }
                }
                .disabled(model.selectedDeck == nil)
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.vault == nil {
                ContentUnavailableView {
                    Label("Choose a folder for your cards", systemImage: "folder")
                } description: {
                    Text(model.openError
                        ?? "panki keeps every card as a markdown file in a folder you pick. Start with an empty folder, or open one that already has cards.")
                } actions: {
                    Button("Choose Folder…") { model.chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                NavigationStack {
                    if let deck = model.selectedDeck {
                        if model.studying {
                            StudyView(deck: deck).id(deck.id)
                        } else {
                            DeckView(deck: deck).id(deck.id)
                        }
                    } else {
                        ContentUnavailableView("No deck selected", systemImage: "rectangle.stack")
                    }
                }
            }
        }
        .modifier(DeckDialogs())
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { _ in
            Button("OK") {}
        } message: { alert in
            Text(alert.message)
        }
        .fileImporter(
            isPresented: $model.importing,
            allowedContentTypes: [.plainText, .commaSeparatedText, .tabSeparatedText]
        ) { result in
            switch result {
            case .success(let url):
                model.importNotes(from: url)
            case .failure(let error):
                model.alert = AlertMessage(title: "Couldn't open that file", message: error.localizedDescription)
            }
        }
        .task {
            // Cards come due as time passes.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                model.refreshCounts()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            model.folderChanged()
            model.refreshCounts()
        }
    }
}
