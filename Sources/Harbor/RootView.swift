import SwiftUI
import AppKit
import HarborCore

/// Top-level Switchboard shell: unified macOS 27 Toolbar + 3 collapsible columns (with non-overlapping toast) +
/// conditional Signal Trace bar + docked bottom Workbench Deck + native popovers, sheets, and alerts.
struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Preference.appearance) private var appearanceRaw = AppAppearance.system.rawValue

    var body: some View {
        @Bindable var bindable = store
        SwitchboardShellContent()
            .foregroundStyle(Color.sbInk)
            .background(Color.sbCanvas)
            .background(MainWindowReader { store.mainWindow = $0 })
            .toolbar { SwitchboardToolbar() }
            .sheet(item: $bindable.sheet) { route in
                SwitchboardSheetContent(route: route)
                    .environment(store)
                    .interactiveDismissDisabled(!route.dismissesOnBackdropTap)
                    .modifier(ConfirmationAlertModifier(active: true))
            }
            .modifier(ConfirmationAlertModifier(active: store.sheet == nil))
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
                                store.commandStartersOpen = false
                                store.commandSelectedIndex = nil
                                if !store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    // Dismiss the dropdown while keeping the live Switchboard filter active.
                                    store.commandDropdownDismissed = true
                                }
                                NSApp.keyWindow?.makeFirstResponder(nil)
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

/// Reports the NSWindow hosting the Switchboard, so window-specific commands (Find) can tell it apart from Settings.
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

// MARK: - Native macOS Confirmation Alert

private struct ConfirmationAlertModifier: ViewModifier {
    @Environment(Store.self) private var store
    let active: Bool

    func body(content: Content) -> some View {
        // Only clear the request this alert was shown for, so a follow-up confirmation raised by the
        // action survives SwiftUI writing `false` back after the button runs.
        let shownID = store.confirmation?.id
        let isPresented = Binding<Bool>(
            get: { active && store.confirmation != nil },
            set: { presented in
                if !presented, let shownID, store.confirmation?.id == shownID { store.dismissConfirmation() }
            }
        )
        content.alert(
            store.confirmation?.title ?? "",
            isPresented: isPresented,
            presenting: store.confirmation
        ) { request in
            // Destructive confirms make Cancel the default (blue, Return) so the destructive button stays neutral grey,
            // as the HIG asks; safe confirms keep the confirm button as the default.
            Button("Cancel", role: .cancel) { store.dismissConfirmation() }
                .keyboardShortcut(request.destructive ? .defaultAction : nil)
            // No `.destructive` role: AppKit would draw it in red, and Harbor keeps destructive confirms neutral.
            Button(request.confirmTitle) {
                let run = request.action
                store.dismissConfirmation()
                run()
            }
        } message: { request in
            Text(request.message)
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
        }
    }
    var subtitle: String? {
        switch self {
        case .run: "container run --detach"
        case .pull: "container image pull"
        case .operation(let req): req.operation.id.isEmpty ? "container <arguments>" : "container " + req.operation.id
        case .build: "container build"
        case .tag(let image): image.reference
        case .createNetwork: "container network create"
        case .createVolume: "container volume create"
        case .commit(let c): c.name
        case .createCluster: "container cluster create"
        case .catalog: "\(NativeOperation.all.count) verified Apple Container CLI operations"
        case .engine: "Engine, updates, DNS defaults and system commands"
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
        }
    }
    var preferredWidth: CGFloat {
        switch self {
        case .pull, .tag, .commit: 520
        case .createNetwork, .createVolume: 540
        case .run, .build, .createCluster: 620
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
        }
    }
}
