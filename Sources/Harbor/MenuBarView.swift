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
        if !store.activeAlerts.isEmpty {
            Divider()
            Text(store.activeAlerts.count == 1 ? "Alerts (1)" : "Alerts (\(store.activeAlerts.count))")
            ForEach(store.activeAlerts) { alert in
                Button {
                    show()
                    store.focus(.container(alert.containerID), subTab: .stats, forceTrace: true)
                } label: {
                    Label("\(alert.title) · \(alert.detail)", systemImage: alert.sfSymbol)
                }
            }
        }
        if store.engine.isRunning {
            Button { confirmStop() } label: { Label("Stop engine…", systemImage: "stop.circle") }
                .disabled(store.isBusy("engine"))
        } else if store.engine.isInstalled {
            Button { store.startEngine() } label: { Label("Start engine", systemImage: "play.circle") }
                .disabled(store.isBusy("engine"))
        }
        if !store.activeAlerts.isEmpty {
            Divider()
            Text(store.activeAlerts.count == 1 ? "Alerts (1)" : "Alerts (\(store.activeAlerts.count))")
            ForEach(store.activeAlerts) { alert in
                Button {
                    show()
                    store.focus(.container(alert.containerID), subTab: .stats, forceTrace: true)
                } label: {
                    Label("\(alert.title) · \(alert.detail)", systemImage: alert.sfSymbol)
                }
            }
        }
        if store.engine.isRunning {
            Divider()
            let running = store.containers.filter(\.running)
            let stopped = store.containers.filter { !$0.running }
            if running.isEmpty { Text("No running containers") }
            ForEach(running) { c in
                Menu {
                    ForEach(c.portMappings.compactMap(\.url), id: \.self) { url in
                        Button { NSWorkspace.shared.open(url) } label: {
                            Label("Open \(url.host() ?? "localhost"):\(url.port ?? 0)", systemImage: "arrow.up.right.square")
                        }
                    }
                    Button { store.openShell(c) } label: { Label("Open shell in Terminal", systemImage: "terminal") }
                    Divider()
                    Button { store.restart(c) } label: { Label("Restart", systemImage: "arrow.clockwise") }
                        .disabled(store.isBusy(c.id))
                    Button { store.stop(c) } label: { Label("Stop", systemImage: "stop.fill") }
                        .disabled(store.isBusy(c.id))
                } label: {
                    Label(c.name, systemImage: "shippingbox.fill")
                }
            }
            if !stopped.isEmpty {
                Menu {
                    ForEach(stopped) { c in
                        Button { store.start(c) } label: { Label("Start \(c.name)", systemImage: "play.fill") }
                            .disabled(store.isBusy(c.id))
                    }
                } label: {
                    Label("Stopped (\(stopped.count))", systemImage: "shippingbox")
                }
            }
            Divider()
            Button { show(); store.present(.run(RunOptions())) } label: {
                Label("Run container…", systemImage: "plus.circle")
            }
        }
        Divider()
        Button { show() } label: { Label("Open Harbor", systemImage: "macwindow") }
        Button { NSApplication.shared.activate(); openSettings() } label: { Label("Settings…", systemImage: "gearshape") }
        Divider()
        Button { NSApplication.shared.terminate(nil) } label: { Label("Quit Harbor", systemImage: "power") }
            .keyboardShortcut("q")
            .onAppear {
                store.onOpenMainWindow = { openWindow(id: "main") }
            }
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
