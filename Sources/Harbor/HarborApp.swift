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
            Button("Copy Agent Context JSON") { store.copyAgentContext(for: store.selectedOrbitTarget) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Refresh") { Task { await store.refresh() } }.keyboardShortcut("r")
        }
        CommandMenu("Go") {
            Button("Orbit") { store.activeLens = .orbit }.keyboardShortcut("1")
            Button("Artifacts") { store.activeLens = .artifacts }.keyboardShortcut("2")
            Button("Machines") { store.activeLens = .machines }.keyboardShortcut("3")
            Divider()
            Button("Images") { store.activeLens = .artifacts; store.artifactSection = .images }.keyboardShortcut("4")
            Button("Volumes") { store.activeLens = .artifacts; store.artifactSection = .volumes }.keyboardShortcut("5")
            Button("Networks") { store.activeLens = .artifacts; store.artifactSection = .networks }.keyboardShortcut("6")
            Button("Kubernetes") { store.activeLens = .machines; store.machineSection = .kubernetes }.keyboardShortcut("7")
            Button("Linux Machines") { store.activeLens = .machines; store.machineSection = .linux }.keyboardShortcut("8")
            Divider()
            Button("Engine") { store.toggleEnginePopover() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("All Commands…") { store.present(.catalog) }
        }
    }
}
