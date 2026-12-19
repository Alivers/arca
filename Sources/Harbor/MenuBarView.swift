import SwiftUI
import AppKit
import HarborCore

/// The menu bar extra: engine state and quick container actions, available while the window is closed.
struct MenuBarContent: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Text(engineTitle)
        if store.engine.isRunning {
            Button("Stop engine…") { confirmStop() }.disabled(store.isBusy("engine"))
        } else if store.engine.isInstalled {
            Button("Start engine") { store.startEngine() }.disabled(store.isBusy("engine"))
        }
        if store.engine.isRunning {
            Divider()
            let running = store.containers.filter(\.running)
            let stopped = store.containers.filter { !$0.running }
            if running.isEmpty { Text("No running containers") }
            ForEach(running) { c in
                Menu(c.name) {
                    ForEach(c.portMappings.compactMap(\.url), id: \.self) { url in
                        Button("Open \(url.host() ?? "localhost"):\(url.port ?? 0)") { NSWorkspace.shared.open(url) }
                    }
                    Button("Open shell in Terminal") { store.openShell(c) }
                    Divider()
                    Button("Restart") { store.restart(c) }.disabled(store.isBusy(c.id))
                    Button("Stop") { store.stop(c) }.disabled(store.isBusy(c.id))
                }
            }
            if !stopped.isEmpty {
                Menu("Stopped (\(stopped.count))") {
                    ForEach(stopped) { c in Button("Start \(c.name)") { store.start(c) }.disabled(store.isBusy(c.id)) }
                }
            }
            Divider()
            Button("Run container…") { show(); store.present(.run(RunOptions())) }
        }
        Divider()
        Button("Open Harbor") { show() }
        Button("Settings…") { NSApplication.shared.activate(); openSettings() }
        Divider()
        Button("Quit Harbor") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
    /// The same confirmation as the Engine page: stopping the engine stops every container.
    private func confirmStop() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Stop Apple Container?"
        alert.informativeText = "All running containers stop with it."
        alert.addButton(withTitle: "Stop engine").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { store.stopEngine() }
    }

    private var engineTitle: String {
        switch store.engine {
        case .checking: "Apple Container: connecting…"
        case .missingCLI: "Apple Container: not installed"
        case .stopped: "Apple Container: stopped"
        case .running: "Apple Container: running · \(store.containers.filter(\.running).count) running"
        }
    }
    private func show() {
        openWindow(id: "main")
        NSApplication.shared.activate()
    }
}
