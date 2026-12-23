import AppKit
import ArcaCore

/// What keeps Arca running and what ends it. Closing the window never quits: with the menu bar icon shown Arca goes
/// there and leaves the Dock, without it Arca stays in the background behind its Dock icon. ⌘Q, the panel's power button
/// and the Dock's Quit ask first, because they also stop the containers and the engine (`Store.requestQuit`).
@MainActor final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var store: Store?
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let store = self?.store, let window, window === store.mainWindow else { return }
                // The window is still on screen while it says it will close.
                DispatchQueue.main.async { store.mainWindowClosed() }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The Dock icon was clicked, or Arca was opened again from Finder, Spotlight or `open`.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let store, store.mainWindow?.isVisible != true else { return true }
        store.showMainWindow()
        return false
    }

    /// Only the Dock's Quit asks here. Logging out, `NSApp.terminate` after an update or a finished stop, and scripts
    /// quit Arca alone and leave the engine as it is.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, isQuitFromDock, store.asksBeforeQuitting else { return .terminateNow }
        // After this event is answered: the question can be a modal alert. While a stop chosen earlier still runs, `requestQuit`
        // does nothing: exiting now would cut `container system stop` off halfway, and Arca exits by itself after it.
        DispatchQueue.main.async { store.requestQuit() }
        return .terminateCancel
    }

    private var isQuitFromDock: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEQuitApplication,
              let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value else { return false }
        return NSRunningApplication(processIdentifier: sender)?.bundleIdentifier == "com.apple.dock"
    }
}

extension Store {
    // MARK: Main window

    /// Opens the main window in front, from wherever Arca is: the menu bar, the background, minimized or hidden.
    func showMainWindow() {
        onCloseMenuBarPanel?()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        onOpenMainWindow?()
        if let window = mainWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        comeToFront()
    }

    /// `NSApp.activate()` only asks: from the menu bar, where Arca isn't the app in front, macOS 27 can leave the window
    /// behind the other app's. Everything that comes here answers something the user just did in Arca.
    private func comeToFront() { NSApp.activate(ignoringOtherApps: true) }

    func mainWindowClosed() {
        updateDockIcon()
        stepBack()
    }

    /// The Dock icon leaves only while the window is closed and the menu bar icon is there to bring it back.
    func updateDockIcon() {
        let windowOpen = mainWindow.map { $0.isVisible || $0.isMiniaturized } ?? false
        let policy: NSApplication.ActivationPolicy = !windowOpen && Preference.enabled(Preference.menuBarExtra) ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    /// Hands the keyboard to the next app when no window is left, so Arca counts as in the background: it reads less
    /// often, and finished jobs and alerts notify.
    private func stepBack() {
        guard NSApp.isActive, !NSApp.windows.contains(where: { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain }) else { return }
        NSApp.hide(nil)
    }

    // MARK: Quit

    /// Whether quitting has something to stop, and so something to ask. An engine that is still starting, as when Arca
    /// has just opened, counts: exiting then would leave it running, or cut its first kernel download off.
    var asksBeforeQuitting: Bool { (engine.isRunning || isBusy("engine")) && !PerfMode.isEnabled }

    /// ⌘Q and every Quit button: asks whether to stop the containers and the engine too, on the window when it is on
    /// screen and in an alert otherwise. With the engine stopped and nothing starting it there is nothing to ask.
    func requestQuit() {
        guard !stoppingToQuit, !askingToQuit else { return }
        guard asksBeforeQuitting else { quitNow(); return }
        // The Dock can ask again while the alert is up.
        askingToQuit = true
        // Arca also counts as active while only the menu bar panel is open.
        guard !NSApp.isActive || mainWindow?.isVisible != true else { askToQuit(); return }
        onCloseMenuBarPanel?()
        Task {
            // Without the window only the container list is read, so clusters and machines started since are missing.
            await readWhatStopsWithEngine()
            askToQuit()
        }
    }

    private func askToQuit() {
        defer { askingToQuit = false }
        guard asksBeforeQuitting else { quitNow(); return }
        if mainWindow?.isVisible == true {
            closeSettings()
            showMainWindow()
            // ⌘Q again while the question is up keeps that sheet.
            if confirmation?.title != Self.quitTitle { confirmQuit() }
        } else {
            onCloseMenuBarPanel?()
            askToQuitInAlert()
        }
    }

    private func askToQuitInAlert() {
        comeToFront()
        let alert = NSAlert()
        alert.messageText = Self.quitTitle
        let names = quitGroups.flatMap(\.items).map(\.name)
        alert.informativeText = ([quitMessage] + names.prefix(8) + (names.count > 8 ? ["and \(names.count - 8) more"] : [])).joined(separator: "\n")
        // Cancel first: it is the default (Return), as in the window's confirmations.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: Self.quitConfirmTitle)
        alert.addButton(withTitle: Self.quitOnlyTitle)
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            stopEverythingAndQuit()
            // The stop can take a while and has no window to show; the keyboard goes back to the app in front before.
            stepBack()
        case .alertThirdButtonReturn: quitNow()
        default: stepBack()
        }
    }

    /// `container system stop` stops every container, then the engine; Arca exits once it is done. When it fails Arca
    /// stays and shows its output.
    func stopEverythingAndQuit() {
        guard !stoppingToQuit else { return }
        // Sample data has no engine of its own to stop.
        guard !SnapshotMode.isSampleMode else { quitNow(); return }
        stoppingToQuit = true
        showToast("Stopping containers and the engine, then quitting")
        Task {
            // An engine start, stop or restart already under way finishes first. `engine` can still show the state from
            // before it when another read was under way; stopping an engine that is already stopped does nothing.
            var waited = false
            while let job = jobs.first(where: { $0.subject == "engine" && $0.isRunning }), let task = job.task {
                await task.value
                waited = true
            }
            if engine.isRunning || waited, let job = stopEngine() {
                await job.task?.value
                guard job.status == .succeeded else {
                    stoppingToQuit = false
                    showMainWindow()
                    present(.output(job))
                    return
                }
            }
            quitNow()
        }
    }

    /// Exits after the user chose to. AppKit refuses to terminate while a sheet is attached: the question's own sheet can
    /// still be closing at this point, and another one (a failed stop's output, a form) may be open.
    func quitNow() {
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        NSApp.terminate(nil)
    }
}
