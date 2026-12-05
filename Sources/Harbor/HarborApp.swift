import SwiftUI
import AppKit
import HarborCore

// Explicit alias selects the property-wrapper type on SDKs that also export a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct HarborApp: App {
    @ViewState<Store> private var store = Store()
    @ViewState<Backdrop> private var backdrop = Backdrop()
    @AppStorage(Preference.menuBarExtra) private var showMenuBarExtra = true
    var body: some Scene {
        // One window: the store's sheet, spatial lens and activity state belong to a single place.
        Window("Harbor", id: "main") {
            RootView()
                .environment(store)
                .environment(backdrop)
                .frame(minWidth: 1020, minHeight: 620)
                .tint(.harbor)
        }
        // No title bar: the Liquid Glass HUD floats directly over the Spatial Optics atmosphere.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1220, height: 760)
        .commands { HarborCommands(store: store) }
        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent().environment(store)
        } label: {
            Label("Harbor", systemImage: "shippingbox.fill")
        }
    }
}

struct HarborCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let store: Store
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                openWindow(id: "main")
                NSApplication.shared.activate()
                store.present(.settings)
            }
            .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("Run Container…") { store.present(.run(RunOptions())) }.keyboardShortcut("n")
            Button("Pull Image…") { store.present(.pull) }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Build Image…") { store.present(.build(BuildOptions())) }.keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button("Load Image Archive…") { store.loadImages() }.keyboardShortcut("o")
        }
        CommandGroup(after: .toolbar) {
            Button("Command Deck") { store.toggleCommandDeck() }.keyboardShortcut("k")
            Button("Toggle Key Hints") { store.showKeyHints.toggle() }.keyboardShortcut("/")
            Button("Copy Agent Context JSON") { store.copyAgentContext(for: store.selectedOrbitTarget) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Refresh") { Task { await store.refresh() } }.keyboardShortcut("r")
        }
        CommandMenu("Go") {
            Button("Orbit") { store.activeLens = .orbit; store.libraryFocus = nil }.keyboardShortcut("1")
            Button("Library") { store.activeLens = .library; store.libraryFocus = nil }.keyboardShortcut("2")
            Divider()
            Button("Images") { store.requestedPage = .images }.keyboardShortcut("3")
            Button("Networks") { store.requestedPage = .networks }.keyboardShortcut("4")
            Button("Volumes") { store.requestedPage = .volumes }.keyboardShortcut("5")
            Button("Linux Machines") { store.requestedPage = .machines }.keyboardShortcut("6")
            Button("Kubernetes") { store.requestedPage = .kubernetes }.keyboardShortcut("7")
            Button("Engine") { store.requestedPage = .engine }.keyboardShortcut("8")
            Button("All Commands") { store.requestedPage = .commands }
        }
    }
}
