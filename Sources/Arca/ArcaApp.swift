import SwiftUI
import AppKit
import ArcaCore

// Explicit alias selects the property-wrapper type on SDKs that also export a State macro.
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct ArcaApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle: AppLifecycle
    @ViewState<Store> private var store: Store
    @AppStorage(Preference.menuBarExtra) private var showMenuBarExtra = true
    @AppStorage(Preference.menuBarColourIcon) private var colourMenuBarIcon = true
    @AppStorage(Preference.menuBarShowsUsage) private var menuBarShowsUsage = false

    init() {
        // Before the store reads any setting or opens the stats database.
        AppMigration.fromLegacyNames()
        let store = Store()
        _store = ViewState(wrappedValue: store)
        lifecycle.store = store
    }

    var body: some Scene {
        Window("Arca", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 1120, minHeight: 700)
                .tint(.sbAccent)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1440, height: 900)
        // Quitting from the menu bar with the window closed must not make the next launch start without a window.
        .defaultLaunchBehavior(.presented)
        .commands { ArcaCommands(store: store) }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarPanel().environment(store).tint(.sbAccent)
        } label: {
            MenuBarLabel(store: store, colour: colourMenuBarIcon, showsUsage: menuBarShowsUsage)
        }
        .menuBarExtraStyle(.window)
        // The icon can also be dragged out of the menu bar; without it a closed window needs the Dock icon.
        .onChange(of: showMenuBarExtra) { store.updateDockIcon() }
    }
}

struct ArcaCommands: Commands {
    @AppStorage(Preference.appearance) private var appearanceRaw = AppAppearance.system.rawValue
    let store: Store

    /// Opens the main window for a command that continues there, closing Settings so the result isn't hidden under
    /// its backdrop (⌘K's list, the Deck, a sheet). Settings… reopens it right after.
    private func ensureMainWindow() {
        store.showMainWindow()
        store.closeSettings()
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Arca") { AppInfo.showAboutPanel() }
            Button("Check for Updates…") { ensureMainWindow(); store.present(.updates) }
        }
        CommandGroup(replacing: .appSettings) {
            // Settings is a floating panel inside the main window (`SettingsOverlayLayer`), not a separate window.
            Button("Settings…") { ensureMainWindow(); store.openSettings() }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .appTermination) {
            Button("Quit Arca") { store.requestQuit() }.keyboardShortcut("q")
        }
        CommandGroup(replacing: .newItem) {
            Button("New container or image") { ensureMainWindow(); store.openCreate(mode: .run) }.keyboardShortcut("n")
            Button("Run container (advanced)…") { ensureMainWindow(); store.present(.run(RunOptions())) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Pull image") { ensureMainWindow(); store.openCreate(mode: .pull) }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Build image") { ensureMainWindow(); store.openCreate(mode: .build) }.keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button("Load image archive…") { ensureMainWindow(); store.loadImages() }.keyboardShortcut("o")
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { store.find(.focus) }.keyboardShortcut("f")
            Button("Find next") { store.find(.next) }.keyboardShortcut("g")
            Button("Find previous") { store.find(.previous) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(before: .toolbar) {
            // Moved out of the toolbar; RootView applies the stored value whenever it changes.
            Picker("Appearance", selection: $appearanceRaw) {
                ForEach(AppAppearance.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            Divider()
        }
        CommandGroup(after: .help) {
            Button("Arca Legend") { ensureMainWindow(); store.legendPopoverOpen.toggle() }
                .keyboardShortcut("/")
        }
        CommandGroup(after: .toolbar) {
            Button("Find or run command") { ensureMainWindow(); store.focusCommandBar() }.keyboardShortcut("k")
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
            Button("Toggle column 01 · Networks & containers") { ensureMainWindow(); store.toggleColumn(.containers) }.keyboardShortcut("1")
            Button("Toggle column 02 · Volumes & images") { ensureMainWindow(); store.toggleColumn(.storage) }.keyboardShortcut("2")
            Button("Toggle column 03 · Clusters & VMs") { ensureMainWindow(); store.toggleColumn(.clusters) }.keyboardShortcut("3")
            Divider()
            Button("Changes since last visit") { ensureMainWindow(); store.openUtility(.changes) }.keyboardShortcut("4")
            Button("Disk usage & cleanup") { ensureMainWindow(); store.openUtility(.disk) }.keyboardShortcut("5")
            Divider()
            Button("This Mac & engine") { ensureMainWindow(); store.hostPopoverOpen.toggle() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Engine & DNS defaults…") { ensureMainWindow(); store.present(.engine) }
            Button("All \(NativeOperation.all.count) native commands…") { ensureMainWindow(); store.present(.catalog) }.keyboardShortcut("l")
        }
    }
}
