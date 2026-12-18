import SwiftUI
import AppKit
import HarborCore

/// Reports the leading X coordinate of the host segmented bar in the window coordinate space.
struct HostBarOriginXKey: PreferenceKey {
    static var defaultValue: CGFloat = 126
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Top-level Switchboard shell: Header + 3 collapsible columns (with non-overlapping toast) +
/// conditional Signal Trace bar + docked bottom Workbench Deck + popovers, modals, and confirmations.
struct RootView: View {
    @Environment(Store.self) private var store
    @AppStorage(Preference.appearance) private var appearanceRaw = AppAppearance.system.rawValue
    @ViewState<CGFloat> private var hostBarOriginX: CGFloat = 126

    private var commandDropdownVisible: Bool {
        guard !store.commandDropdownDismissed else { return false }
        return !CommandDropdownSearch.entries(store: store).isEmpty
    }

    var body: some View {
        let modalPresented = store.sheet != nil || store.confirmation != nil
        let confirmPresented = store.confirmation != nil
        GeometryReader { geo in
            ZStack {
                VStack(spacing: 0) {
                    SwitchboardHeader()

                    if store.engine == .missingCLI || isEngineStopped {
                        EngineSetupView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.sbCanvas)
                    } else {
                        SwitchboardColumnsView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    SeamTraceBar()
                    WorkbenchDeckView(availableHeight: geo.size.height)
                }
                .disabled(modalPresented)
                .allowsHitTesting(!modalPresented)
                .accessibilityHidden(modalPresented)

                // Click-outside dismissal layer for Host Fabric popover, Legend popover, and Command dropdown
                if !modalPresented && (store.hostPopoverOpen || store.legendPopoverOpen || commandDropdownVisible) {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture {
                            store.hostPopoverOpen = false
                            store.legendPopoverOpen = false
                            store.commandStartersOpen = false
                            store.commandSelectedIndex = nil
                            if !store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                // Dismiss the dropdown while keeping the live Switchboard filter active.
                                store.commandDropdownDismissed = true
                            }
                        }
                        .zIndex(20)
                }

                if !modalPresented && store.hostPopoverOpen {
                    let hostLeading = min(max(12, hostBarOriginX), max(12, geo.size.width - 392 - 12))
                    HostFabricPopover()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, hostLeading)
                        .padding(.top, 42)
                        .transition(.opacity)
                        .zIndex(25)
                }

                if !modalPresented && store.legendPopoverOpen {
                    LegendPopover()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.trailing, 12)
                        .padding(.top, 42)
                        .transition(.opacity)
                        .zIndex(26)
                }

                if !modalPresented && commandDropdownVisible {
                    CommandDropdownOverlay()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 42)
                        .transition(.opacity)
                        .zIndex(28)
                }

                if let route = store.sheet {
                    SwitchboardModalOverlay(route: route, obscuredByConfirmation: confirmPresented)
                        .disabled(confirmPresented)
                        .allowsHitTesting(!confirmPresented)
                        .accessibilityHidden(confirmPresented)
                        .transition(.opacity)
                        .zIndex(35)
                }

                if let request = store.confirmation {
                    SwitchboardConfirmOverlay(request: request)
                        .transition(.opacity)
                        .zIndex(45)
                }
            }
            .coordinateSpace(name: "switchboardWindow")
            .onPreferenceChange(HostBarOriginXKey.self) { hostBarOriginX = $0 }
        }
        .foregroundStyle(Color.sbInk)
        .background(Color.sbCanvas)
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.14), value: store.hostPopoverOpen)
        .animation(.easeOut(duration: 0.14), value: store.legendPopoverOpen)
        .animation(.easeOut(duration: 0.14), value: store.sheet?.id)
        .animation(.easeOut(duration: 0.14), value: store.confirmation?.id)
        .animation(.easeOut(duration: 0.14), value: store.toastMessage)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.refresh(includeSlowDue: true) }
        }
        .onAppear {
            (AppAppearance(rawValue: appearanceRaw) ?? .system).apply()
        }
        .onChange(of: appearanceRaw) { _, newValue in
            (AppAppearance(rawValue: newValue) ?? .system).apply()
        }
        .dropDestination(for: URL.self) { urls, _ in store.open(urls) }
        .snapshotHook(store: store)
    }

    private var isEngineStopped: Bool {
        if case .stopped = store.engine { return true }
        return false
    }
}

// MARK: - Switchboard Modal Overlay (Form Backdrop-Tap Protection)

private struct SwitchboardModalOverlay: View {
    @Environment(Store.self) private var store
    let route: SheetRoute
    let obscuredByConfirmation: Bool
    @FocusState private var closeButtonFocused: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.sbScrim
                    .ignoresSafeArea()
                    .onTapGesture {
                        if route.dismissesOnBackdropTap { store.dismissSheet() }
                    }
                    .accessibilityHidden(true)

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
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.sbWell)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.sbDivider).frame(height: 1) }

                    SheetView(route: route)
                        .scrollContentBackground(.hidden)
                }
                .frame(maxWidth: min(route.preferredWidth, geo.size.width - 48),
                       maxHeight: min(route.preferredHeight, geo.size.height - 64))
                .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.sbBorder, lineWidth: 1)
                }
                .shadow(color: Color.sbShadow, radius: 24, y: 12)
                .contentShape(.rect)
                .onExitCommand { store.dismissSheet() }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("modal.container")
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                focusModalChrome()
            }
            .onChange(of: route.id) { _, _ in
                focusModalChrome()
            }
            .onChange(of: obscuredByConfirmation) { wasObscured, nowObscured in
                if wasObscured && !nowObscured {
                    focusModalChrome()
                }
            }
        }
    }

    private func focusModalChrome() {
        Task { @MainActor in
            closeButtonFocused = true
            if case .settings = route {
                clearFieldEditorSelection()
                try? await Task.sleep(for: .milliseconds(60))
                if case .settings = store.sheet, store.confirmation == nil {
                    clearFieldEditorSelection()
                }
            }
        }
    }

    private func clearFieldEditorSelection() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
            window.makeFirstResponder(window.contentView)
        }
    }

    @ViewBuilder
    private var closeButton: some View {
        let base = Button("ESC ×") { store.dismissSheet() }
            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            .focused($closeButtonFocused)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("modal.close")
        if route.dismissesOnBackdropTap {
            base.keyboardShortcut(.cancelAction)
        } else {
            base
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
        case .settings: "Settings"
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
        case .settings: "Appearance, menu bar, notifications, update check, and CLI path"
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
        case .settings: "slider.horizontal.3"
        case .catalog: "terminal"
        case .engine: "cpu"
        }
    }
    var preferredWidth: CGFloat {
        switch self {
        case .pull, .tag, .commit: 520
        case .createNetwork, .createVolume: 540
        case .run, .build, .createCluster: 620
        case .settings: 640
        case .engine: 720
        case .operation, .catalog: 760
        case .output: 820
        }
    }
    var preferredHeight: CGFloat {
        switch self {
        case .pull, .tag, .commit: 310
        case .createNetwork, .createVolume: 440
        case .output, .settings: 540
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
        case .settings: SettingsView()
        case .catalog: CatalogModalView()
        case .engine: EngineModalView()
        }
    }
}

// MARK: - Switchboard Confirmation Overlay

private struct SwitchboardConfirmOverlay: View {
    @Environment(Store.self) private var store
    let request: ConfirmationRequest
    @FocusState private var cancelFocused: Bool

    var body: some View {
        ZStack {
            Color.sbScrim
                .ignoresSafeArea()
                .onTapGesture { store.dismissConfirmation() }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.sbInk2)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(request.title)
                            .font(SBFont.wordmark)
                            .foregroundStyle(Color.sbInk)
                        Text(request.message)
                            .font(SBFont.body)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)

                Rectangle().fill(Color.sbDivider).frame(height: 1)

                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel", role: .cancel) { store.dismissConfirmation() }
                        .buttonStyle(SBButtonStyle(tone: .normal))
                        .focused($cancelFocused)
                        .keyboardShortcut(.cancelAction)
                    Button(request.confirmTitle) {
                        let run = request.action
                        store.dismissConfirmation()
                        run()
                    }
                    .buttonStyle(SBButtonStyle(tone: request.destructive ? .normal : .primary))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(12)
                .background(Color.sbWell)
            }
            .frame(maxWidth: 420)
            .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.sbBorder, lineWidth: 1)
            }
            .shadow(color: Color.sbShadow, radius: 22, y: 10)
            .contentShape(.rect)
            .onExitCommand { store.dismissConfirmation() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("confirm.overlay")
        }
        .onAppear {
            Task { @MainActor in cancelFocused = true }
        }
    }
}
