import SwiftUI
import UniformTypeIdentifiers

@main
struct PankiApp: App {
    @State private var model = AppModel()

    var body: some Scene {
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
                Button("New Deck…") { model.creatingDeck = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.store == nil)
                Divider()
                Button("Import…") { model.importing = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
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
            if let message = model.startupError {
                ContentUnavailableView {
                    Label("panki couldn't open your collection", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                }
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
                } detail: {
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
            if phase == .active { model.refreshCounts() }
        }
    }
}
