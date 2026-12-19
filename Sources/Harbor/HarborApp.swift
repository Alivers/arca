import SwiftUI
import AppKit
import HarborCore

// Explicit alias selects the property-wrapper type on SDKs that also export a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct HarborApp: App {
    @ViewState<Store> private var store = Store()
    @AppStorage(Preference.menuBarExtra) private var showMenuBarExtra = true

    var body: some Scene {
        Window("Harbor", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 1120, minHeight: 700)
                .tint(.sbAccent)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1440, height: 900)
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
            Button("New container or image") { store.openCreate(mode: .run) }.keyboardShortcut("n")
            Button("Run container (advanced)…") { store.present(.run(RunOptions())) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Pull image") { store.openCreate(mode: .pull) }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Build image") { store.openCreate(mode: .build) }.keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button("Load image archive…") { store.loadImages() }.keyboardShortcut("o")
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { store.find(.focus) }.keyboardShortcut("f")
            Button("Find next") { store.find(.next) }.keyboardShortcut("g")
            Button("Find previous") { store.find(.previous) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Find or run command") { store.focusCommandBar() }.keyboardShortcut("k")
            Button("Copy context JSON") {
                if case .container(let id) = store.activeTarget {
                    store.copyAgentContext(for: id)
                } else {
                    store.copyAgentContext(for: nil)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Divider()
            Button("Refresh") { Task { await store.refresh(slowScope: .all) } }.keyboardShortcut("r")
        }
        CommandMenu("Switchboard") {
            Button("Toggle column 01 · Networks & containers") { store.toggleColumn(.containers) }.keyboardShortcut("1")
            Button("Toggle column 02 · Volumes & images") { store.toggleColumn(.storage) }.keyboardShortcut("2")
            Button("Toggle column 03 · Clusters & VMs") { store.toggleColumn(.clusters) }.keyboardShortcut("3")
            Divider()
            Button("Changes since last visit") { store.openUtility(.changes) }.keyboardShortcut("4")
            Button("Disk usage & cleanup") { store.openUtility(.disk) }.keyboardShortcut("5")
            Divider()
            Button("This Mac & engine") { store.hostPopoverOpen.toggle() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Engine & DNS defaults…") { store.present(.engine) }
            Button("All \(NativeOperation.all.count) native commands…") { store.present(.catalog) }.keyboardShortcut("l")
        }
    }
}
