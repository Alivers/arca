import SwiftUI
import AppKit
import ArcaCore

/// Top-level Switchboard shell: unified macOS 27 Toolbar + 3 collapsible columns (with non-overlapping toast) +
/// conditional Signal Trace bar + docked bottom Workbench Deck + native popovers, sheets, and alerts.
struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Preference.appearance) private var appearanceRaw = AppAppearance.system.rawValue

    var body: some View {
        @Bindable var bindable = store
        SwitchboardShellContent()
            .overlay { SettingsOverlayLayer() }
            .foregroundStyle(Color.sbInk)
            .background(Color.sbCanvas)
            .background(MainWindowReader { store.mainWindow = $0 })
            .toolbar { SwitchboardToolbar() }
            .sheet(item: $bindable.sheet) { route in
                SwitchboardSheetContent(route: route)
                    .environment(store)
                    .interactiveDismissDisabled(!route.dismissesOnBackdropTap)
                    .modifier(ConfirmationSheetModifier(active: true))
            }
            .modifier(ConfirmationSheetModifier(active: store.sheet == nil))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await store.refresh(includeSlowDue: true) }
            }
            .onAppear {
                store.onOpenMainWindow = { openWindow(id: "main") }
                (AppAppearance(rawValue: appearanceRaw) ?? .system).apply()
            }
            .onChange(of: appearanceRaw) { _, newValue in
                (AppAppearance(rawValue: newValue) ?? .system).apply()
            }
            .dropDestination(for: URL.self) { urls, _ in store.open(urls) }
            .snapshotHook(store: store)
            .perfHarness(store: store)
    }
}

/// Workspace body kept separate from `RootView` so engine, trace-visibility, and ⌘K dropdown changes
/// never re-evaluate `RootView` or rebuild the AppKit toolbar bridge.
private struct SwitchboardShellContent: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isEngineStopped: Bool {
        if case .stopped = store.engine { return true }
        return false
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                VStack(spacing: 0) {
                    if store.engine == .missingCLI || isEngineStopped {
                        EngineSetupView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.sbCanvas)
                    } else {
                        SwitchboardColumnsView(availableWidth: geo.size.width)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    SeamTraceBar()
                    WorkbenchDeckView(availableHeight: geo.size.height)
                }

                CommandDropdownLayer()
                    .zIndex(20)
            }
            .coordinateSpace(name: "switchboardWindow")
        }
        // Keyboard focus (Tab) stays out of the controls under the Settings backdrop, which only blocks the mouse.
        .disabled(store.settingsOpen)
        .animation(reduceMotion ? nil : .snappy(duration: 0.20, extraBounce: 0), value: store.isTraceVisible)
        .animation(reduceMotion ? nil : .snappy(duration: 0.20, extraBounce: 0), value: store.toastMessage)
    }
}

/// Dedicated layer for the ⌘K dropdown and its click-outside backdrop so typing in the toolbar search field
/// never invalidates `RootView`, the toolbar, or the Switchboard shell.
private struct CommandDropdownLayer: View {
    @Environment(Store.self) private var store

    var body: some View {
        if !store.commandDropdownDismissed {
            let trimmed = store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty || store.commandStartersOpen {
                let snapshot = CommandDropdownSearch.snapshot(store: store)
                if !snapshot.isEmpty {
                    ZStack {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture {
                                // Dismiss the dropdown while keeping the live Switchboard filter active.
                                SwitchboardCommandActions.dismissForOutsideClick(store: store, window: NSApp.keyWindow)
                            }
                            .zIndex(20)

                        CommandDropdownOverlay(snapshot: snapshot)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.top, 6)
                            .transition(.opacity)
                            .zIndex(28)
                    }
                }
            }
        }
    }
}

// MARK: - Settings Panel

/// Settings as a floating panel inside the main window, like an in-app modal: a dimmed backdrop over the content and
/// the panel centred on it. A click on the backdrop or on the toolbar, Esc, or the close button closes it; there is
/// no Apply step to lose, because settings apply as they change and the CLI path applies on close. Its own layer, so
/// opening and closing never re-evaluates `RootView` or the Switchboard shell.
private struct SettingsOverlayLayer: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if store.settingsOpen {
                Color.sbScrim
                    .contentShape(.rect)
                    .onTapGesture { store.closeSettings() }
                    // Esc and the panel's close button cover it; one "Close Settings" for VoiceOver.
                    .accessibilityHidden(true)
                    .transition(.opacity)

                SettingsPanel()
                    .padding(.vertical, 28)
                    .padding(.horizontal, 24)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18, extraBounce: 0), value: store.settingsOpen)
    }
}

private struct SettingsPanel: View {
    @Environment(Store.self) private var store
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState<SettingsToolbarClickWatcher> private var toolbarWatcher = SettingsToolbarClickWatcher()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Settings")
                    .font(SBFont.wordmark)
                    .foregroundStyle(Color.sbInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { store.closeSettings() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .accessibilityLabel("Close Settings")
                .accessibilityIdentifier("settings.close")
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbDivider).frame(height: 1) }

            SettingsView()
        }
        .frame(width: 640)
        .frame(maxHeight: 820)
        .background {
            // The panel's own surface takes clicks on its empty space and on plain text, which would otherwise fall
            // through to the backdrop's tap and close Settings.
            shape.fill(Color.sbCanvas)
                .contentShape(shape)
                .onTapGesture {}
                .accessibilityHidden(true)
        }
        .clipShape(shape)
        .overlay { shape.stroke(contrast == .increased ? Color.sbWire : Color.sbBorder, lineWidth: 1) }
        .shadow(color: Color.sbShadow, radius: 28, y: 14)
        .containerShape(.rect(cornerRadius: 14))
        .onAppear { [weak store] in toolbarWatcher.start(window: { store?.mainWindow }) { store?.closeSettings() } }
        .onDisappear {
            toolbarWatcher.stop()
            // Also reached when the main window closes with Settings up; don't reopen it with the next window.
            store.closeSettings()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("settings.panel")
    }
}

/// Closes Settings on a mouse-down in the main window's toolbar strip. The backdrop covers only the content area,
/// so a click on the toolbar (empty space or any item) would otherwise leave the panel open. The click still goes
/// through to what was clicked.
@MainActor private final class SettingsToolbarClickWatcher {
    private var monitor: Any?
    private var window: (@MainActor () -> NSWindow?)?
    private var onClick: (@MainActor () -> Void)?

    /// `window` is read at each click rather than once: when Settings opens together with a new main window (from the
    /// menu bar with the window closed), the store learns the window only after the panel has appeared.
    func start(window: @escaping @MainActor () -> NSWindow?, onClick: @escaping @MainActor () -> Void) {
        stop()
        self.window = window
        self.onClick = onClick
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let point = event.locationInWindow
            let windowNumber = event.windowNumber
            MainActor.assumeIsolated {
                self?.handleMouseDown(at: point, windowNumber: windowNumber)
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        onClick = nil
    }

    private func handleMouseDown(at point: NSPoint, windowNumber: Int) {
        guard let window = window?(), window.windowNumber == windowNumber else { return }
        // The toolbar strip only: above the content area and inside the window's own frame.
        let size = window.frame.size
        guard point.y > window.contentLayoutRect.maxY, point.y <= size.height,
              point.x >= 0, point.x <= size.width else { return }
        onClick?()
    }
}

// MARK: - Native macOS Sheet Container

private struct SwitchboardSheetContent: View {
    @Environment(Store.self) private var store
    let route: SheetRoute

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: route.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.sbAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(route.title)
                        .font(SBFont.wordmark)
                        .foregroundStyle(Color.sbInk)
                    if let subtitle = route.subtitle {
                        Text(subtitle)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                    }
                }
                Spacer()
                closeButton
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbDivider).frame(height: 1) }

            SheetView(route: route)
                .scrollContentBackground(.hidden)
        }
        .frame(width: route.preferredWidth, height: route.preferredHeight)
        .foregroundStyle(Color.sbInk)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("modal.container")
    }

    @ViewBuilder
    private var closeButton: some View {
        if route.dismissesOnBackdropTap {
            Button("Done") { store.dismissSheet() }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("modal.close")
        } else {
            // Form sheets provide their own Cancel/Submit footer; keep a subtle close icon in the header
            // rather than a misleading "Done" label.
            Button { store.dismissSheet() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .help("Close")
            .accessibilityLabel("Close")
            .accessibilityIdentifier("modal.close")
        }
    }
}

// MARK: - Main Window Reference

/// Reports the NSWindow hosting the Switchboard, so window-specific commands (Find) can tell it apart from other windows.
private struct MainWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowReaderView {
        let view = WindowReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowReaderView, context: Context) {
        nsView.onWindow = onWindow
    }

    final class WindowReaderView: NSView {
        var onWindow: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}

private extension SheetRoute {
    var title: String {
        switch self {
        case .run: "Run container"
        case .pull: "Pull image"
        case .operation(let req): req.operation.title
        case .output(let job): job.title
        case .build: "Build image"
        case .tag: "Tag image"
        case .createNetwork: "Create network"
        case .createVolume: "Create volume"
        case .commit: "Commit to image"
        case .createCluster: "Create Kubernetes cluster"
        case .catalog: "All native commands"
        case .engine: "Apple Container engine"
        case .updates: "Updates"
        }
    }
    var subtitle: String? {
        switch self {
        case .run, .pull, .build, .createNetwork, .createVolume, .createCluster: nil
        case .operation(let req): req.operation.id.isEmpty ? "container <arguments>" : "container " + req.operation.id
        case .tag(let image): image.reference
        case .commit(let c): c.name
        case .catalog: "\(NativeOperation.all.count) verified Apple Container CLI operations"
        case .engine: "Engine, updates, DNS defaults and system commands"
        case .updates: nil
        case .output: nil
        }
    }
    var icon: String {
        switch self {
        case .run: "shippingbox"
        case .pull: "arrow.down.circle"
        case .operation: "terminal"
        case .output: "doc.text"
        case .build: "hammer"
        case .tag: "tag"
        case .createNetwork: "network"
        case .createVolume: "externaldrive"
        case .commit: "camera.viewfinder"
        case .createCluster: "hexagon"
        case .catalog: "terminal"
        case .engine: "cpu"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
    var preferredWidth: CGFloat {
        switch self {
        case .pull, .tag, .commit: 520
        case .createNetwork, .createVolume: 540
        case .run, .build, .createCluster, .updates: 620
        case .engine: 720
        case .operation, .catalog: 760
        case .output: 820
        }
    }
    var preferredHeight: CGFloat {
        switch self {
        case .pull, .tag, .commit: 310
        case .createNetwork, .createVolume: 440
        case .output: 540
        case .updates: 500
        case .engine, .catalog: 640
        case .run, .build, .createCluster, .operation: 680
        }
    }
}

private struct SheetView: View {
    let route: SheetRoute
    var body: some View {
        switch route {
        case .run(let options): RunContainerSheet(options: options)
        case .pull: PullImageSheet()
        case .operation(let request): NativeOperationSheet(request: request)
        case .output(let job): JobOutputSheet(job: job)
        case .build(let options): BuildImageSheet(options: options)
        case .tag(let image): TagImageSheet(image: image)
        case .createNetwork: CreateNetworkSheet()
        case .createVolume: CreateVolumeSheet()
        case .commit(let container): CommitContainerSheet(container: container)
        case .createCluster: CreateClusterSheet()
        case .catalog: CatalogModalView()
        case .engine: EngineModalView()
        case .updates: UpdatesView()
        }
    }
}
