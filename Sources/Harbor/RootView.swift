import SwiftUI
import AppKit
import HarborCore

/// Resource page definitions shared with `ResourceView`, `Store.prefetchPages` and Library drill-downs.
enum Page: String, CaseIterable, Identifiable {
    case containers, images, networks, volumes, build, machines, kubernetes, engine, registries, commands
    var id: String { rawValue }
    var title: String { switch self {
    case .containers: "Containers"; case .images: "Images"
    case .networks: "Networks"; case .volumes: "Volumes"; case .build: "Builder"
    case .machines: "Linux Machines"; case .kubernetes: "Kubernetes"
    case .engine: "Engine"; case .registries: "Registries"; case .commands: "All Commands"
    } }
    var icon: String { switch self {
    case .containers: "shippingbox"; case .images: "square.3.layers.3d"
    case .networks: "network"; case .volumes: "externaldrive"; case .build: "hammer"
    case .machines: "desktopcomputer"; case .kubernetes: "hexagon"
    case .engine: "cpu"; case .registries: "server.rack"; case .commands: "terminal"
    } }
    var group: String? { switch self {
    case .containers: "Containers"; case .images: "Images"; case .build: "Build"; case .networks: "Networks"
    case .volumes: "Volumes"; case .machines: "Linux Machines"; case .kubernetes: "Kubernetes"; case .registries: "Registries"
    case .engine, .commands: nil
    } }
}

/// Chromeless spatial shell: 2 top-level lenses (`Orbit` and `Library`), floating Liquid Glass HUD capsules,
/// bottom Command Deck (`⌘K`), auto-collapsing optical Activity peek/tray, and unified Spatial Optical modals.
struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Backdrop.self) private var backdrop
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Preference.glassStyle) private var glassStyle = GlassStyle.clear.rawValue
    private struct MirrorKey: Hashable { let dark: Bool; let glass: String; let revision: Int }

    var body: some View {
        ZStack {
            VStack(spacing: 12) {
                TopSpatialHUD()
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                BottomSpatialDock()
            }
            .padding(14)

            // Click-outside scrim only when the full Activity tray is expanded; auto-peek stays non-blocking.
            if store.activityExpanded {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { store.collapseActivity() }
                    .zIndex(24)
            }

            // Auto-collapsing Activity Peek card OR expanded Activity Tray, anchored above the bottom-right pill.
            if store.activityExpanded || store.activityPeeking {
                ActivitySpatialOverlay()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity.combined(with: .offset(y: 8)))
                    .zIndex(25)
            }

            // Unified Spatial Optical Modal overlay (replaces jarring opaque system sheets).
            if let route = store.sheet {
                SpatialModalOverlay(route: route)
                    .transition(.opacity)
                    .zIndex(35)
            }

            if store.commandDeckOpen {
                CommandDeckOverlay()
                    .transition(.opacity)
                    .zIndex(45)
            }

            if let request = store.confirmation {
                SpatialConfirmOverlay(request: request)
                    .transition(.opacity)
                    .zIndex(50)
            }
        }
        .foregroundStyle(Color.harborInk)
        .background { WindowDragArea() }
        .background(alignment: .topLeading) { BackdropView() }
        .background { BackdropTracker(backdrop: backdrop) }
        .clipped()
        .coordinateSpace(.named(Backdrop.space))
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.16), value: store.commandDeckOpen)
        .animation(.easeOut(duration: 0.16), value: store.confirmation?.id)
        .animation(.easeOut(duration: 0.16), value: store.sheet?.id)
        .animation(.easeOut(duration: 0.18), value: store.activityPeeking)
        .animation(.easeOut(duration: 0.18), value: store.activityExpanded)
        .animation(.easeOut(duration: 0.16), value: store.activeLens)
        .animation(.easeOut(duration: 0.16), value: store.libraryFocus)
        .task(id: MirrorKey(dark: scheme == .dark, glass: glassStyle, revision: backdrop.revision)) {
            backdrop.renderMirror(dark: scheme == .dark, glass: GlassStyle(rawValue: glassStyle) ?? .clear)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await store.refresh() }
        }
        .onChange(of: store.requestedPage) { _, requested in
            guard let requested else { return }
            route(requested)
            store.requestedPage = nil
        }
        .dropDestination(for: URL.self) { urls, _ in store.open(urls) }
    }

    @ViewBuilder
    private var stage: some View {
        switch store.activeLens {
        case .orbit:
            OrbitView()
        case .library:
            LibraryView()
        }
    }

    private func route(_ page: Page) {
        switch page {
        case .containers:
            store.activeLens = .orbit; store.libraryFocus = nil
        case .images:
            store.activeLens = .library; store.libraryFocus = .images
        case .engine:
            store.activeLens = .library; store.libraryFocus = .engine
        case .commands:
            store.activeLens = .library; store.libraryFocus = .commands
        case .networks:
            store.activeLens = .library; store.libraryFocus = .networks
        case .volumes:
            store.activeLens = .library; store.libraryFocus = .volumes
        case .build:
            store.activeLens = .library; store.libraryFocus = .build
        case .machines:
            store.activeLens = .library; store.libraryFocus = .machines
        case .kubernetes:
            store.activeLens = .library; store.libraryFocus = .kubernetes
        case .registries:
            store.activeLens = .library; store.libraryFocus = .registries
        }
    }
}

// MARK: - Layer 2: Top Floating Liquid Glass HUD

private struct TopSpatialHUD: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let sandboxes = store.topology.workloads.filter(\.isSandbox)
        let takenOverCount = sandboxes.filter(\.isTakenOver).count

        HStack(spacing: 12) {
            // Left capsule: native traffic lights + clickable Engine status pill
            HStack(spacing: 8) {
                WindowControls().frame(width: 54, height: 16)
                Rectangle().fill(Color.white.opacity(scheme == .dark ? 0.14 : 0.45)).frame(width: 1, height: 14)
                Button {
                    store.activeLens = .library
                    store.libraryFocus = .engine
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(engineColor).frame(width: 7, height: 7)
                        Text("Harbor").font(.system(size: 12, weight: .semibold))
                        if let version = store.installedVersion {
                            Text(version).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.harborSub)
                        } else if !store.engine.isRunning {
                            Text(engineLabel).font(.system(size: 10.5)).foregroundStyle(Color.harborSub)
                        }
                        if store.availableUpdate != nil {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.harborAgent)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color.harborSub.opacity(0.6))
                    }
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .opticalHoverPill(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .help("Open Engine status and updates")
                .accessibilityIdentifier("hud.engine")
            }
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 36)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer(minLength: 8)

            // Center capsule: clean 2-lens switcher (Orbit | Library)
            HStack(spacing: 3) {
                ForEach(HarborLens.allCases) { lens in
                    let on = store.activeLens == lens
                    Button {
                        store.activeLens = lens
                        if lens == .library { store.libraryFocus = nil }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: lens == .orbit ? "circle.hexagongrid" : "square.stack.3d.up")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(lens.rawValue).font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .padding(.horizontal, 13).padding(.vertical, 5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.16 : 0.92) : .clear, in: .capsule)
                        .overlay {
                            if on {
                                Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.28 : 0.98), lineWidth: 0.8)
                            }
                        }
                        .opticalHoverPill(cornerRadius: 999, active: on)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hud.lens.\(lens.rawValue.lowercased())")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .frame(height: 36)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer(minLength: 8)

            // Right capsule: Agent status button + Key Hints toggle + Settings + primary Run button
            HStack(spacing: 6) {
                if !sandboxes.isEmpty {
                    let accent: Color = takenOverCount > 0 ? .harborTakeover : .harborAgent
                    Button { store.focusFirstSandbox() } label: {
                        HStack(spacing: 5) {
                            Circle().fill(accent).frame(width: 6.5, height: 6.5)
                            Text(takenOverCount > 0 ? "\(takenOverCount) Taken Over" : "\(sandboxes.count) Agent Lease")
                        }
                    }
                    .buttonStyle(OpticalButtonStyle(tone: .accent(accent), compact: true))
                    .help("Jump to active agent sandbox in Orbit")
                    .accessibilityIdentifier("hud.agentStatus")
                }

                Button { store.showKeyHints.toggle() } label: {
                    Image(systemName: "keyboard")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(store.showKeyHints ? Color.harborInk : Color.harborSub)
                        .frame(width: 28, height: 26)
                        .background(store.showKeyHints ? Color.white.opacity(scheme == .dark ? 0.16 : 0.82) : .clear, in: .capsule)
                        .opticalHoverPill(cornerRadius: 999, active: store.showKeyHints)
                }
                .buttonStyle(.plain)
                .help("Toggle Key Hints (⌘/)")
                .accessibilityIdentifier("hud.keyHints")

                Button { store.present(.settings) } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.harborSub)
                        .frame(width: 28, height: 26)
                        .opticalHoverPill(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
                .accessibilityIdentifier("hud.settings")

                Button { store.present(.run(RunOptions())) } label: {
                    Label("Run", systemImage: "plus")
                }
                .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                .disabled(!store.engine.isRunning)
                .help("Run Container (⌘N)")
                .accessibilityIdentifier("hud.run")
            }
            .padding(.leading, 8).padding(.trailing, 5)
            .frame(height: 36)
            .glassEffect(.clear.interactive(), in: .capsule)
        }
        .background { WindowDragArea() }
    }

    private var engineLabel: String {
        switch store.engine {
        case .checking: "Connecting…"
        case .missingCLI: "Not installed"
        case .stopped: "Stopped"
        case .running: "Running"
        }
    }

    private var engineColor: Color {
        switch store.engine {
        case .running: .harborLive
        case .checking: .harborSub
        case .missingCLI, .stopped: .harborTakeover
        }
    }
}

// MARK: - Layer 2: Bottom Floating Command Deck & Activity Pill

private struct BottomSpatialDock: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let running = store.runningJobs
        let latest = running.first ?? store.banner ?? store.jobs.first

        HStack(spacing: 12) {
            Button { store.openCommandDeck() } label: {
                HStack(spacing: 8) {
                    Text("⌘K")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.harborInk)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(scheme == .dark ? 0.28 : 0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text("run, takeover, exec, pull, 67 commands…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.harborInk.opacity(0.78))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("OPEN")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                }
                .frame(maxWidth: 400)
                .frame(height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, capsule: true))
            .accessibilityIdentifier("dock.commandDeck")

            Spacer(minLength: 8)

            Button {
                store.commandDeckOpen = false
                if store.activityExpanded {
                    store.collapseActivity()
                } else {
                    store.activityPeeking = false
                    store.activityExpanded = true
                }
            } label: {
                HStack(spacing: 8) {
                    if let active = running.first {
                        ProgressView().controlSize(.mini)
                        Text(active.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.harborInk).lineLimit(1)
                        if running.count > 1 {
                            Text("+\(running.count - 1)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.harborSub)
                        }
                    } else if let job = latest {
                        JobStatusIcon(status: job.status)
                        Text(job.status == .failed ? "\(job.title) failed" : job.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(job.status == .failed ? Color.harborDanger : Color.harborInk)
                            .lineLimit(1)
                    } else {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.harborInk.opacity(0.85))
                        Text("Activity").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.harborInk)
                    }
                    Image(systemName: store.activityExpanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.harborSub)
                }
                .frame(height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: (latest?.status == .failed && running.isEmpty) ? .destructive : .neutral, capsule: true))
            .frame(maxWidth: 340, alignment: .trailing)
            .accessibilityIdentifier("dock.activity")
        }
    }
}

// MARK: - Auto-Collapsing Optical Activity Peek & Expanded Tray

private struct ActivitySpatialOverlay: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            if store.activityExpanded {
                ActivityList()
                    .frame(width: 390)
                    .opticalSlab(radius: 16, elevation: .lifted)
                    .padding(.trailing, 14)
                    .padding(.bottom, 58)
                    .onExitCommand { store.collapseActivity() }
                    .accessibilityIdentifier("activity.tray")
            } else if let job = store.runningJobs.first ?? store.banner ?? store.jobs.first {
                // Compact auto-collapsing peek card: pauses timer while hovered, folds back down after 3.5s.
                HStack(spacing: 10) {
                    JobStatusIcon(status: job.status)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.status == .failed ? "\(job.title) failed" : job.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(job.status == .failed ? Color.harborDanger : Color.harborInk)
                            .lineLimit(1)
                        Text(job.isRunning ? "Running in background…" : "Auto-collapses in a moment")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                    }
                    Spacer(minLength: 6)
                    if !job.output.isEmpty {
                        Button("Output") {
                            store.collapseActivity()
                            store.present(.output(job))
                        }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    }
                    Button { store.collapseActivity() } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .help("Collapse")
                }
                .padding(.horizontal, 13).padding(.vertical, 10)
                .frame(width: 356)
                .opticalSlab(radius: 14, elevation: .lifted, accent: job.status == .failed ? .harborDanger : nil)
                .padding(.trailing, 14)
                .padding(.bottom, 58)
                .onHover { store.activityHovering = $0 }
                .onDisappear { store.activityHovering = false }
                .accessibilityIdentifier("activity.peek")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

// MARK: - Unified Spatial Optical Modal Overlay (No Abrupt System Gray Sheets)

private struct SpatialModalOverlay: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let route: SheetRoute

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(scheme == .dark ? 0.50 : 0.24)
                    .ignoresSafeArea()
                    .onTapGesture { store.dismissSheet() }

                VStack(spacing: 0) {
                    // Unified spatial modal header bar
                    HStack(spacing: 10) {
                        Image(systemName: route.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.harborAgent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(route.title).font(.system(size: 13.5, weight: .bold))
                            if let subtitle = route.subtitle {
                                Text(subtitle).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.harborSub)
                            }
                        }
                        Spacer()
                        Button { store.dismissSheet() } label: {
                            HStack(spacing: 4) {
                                Text("ESC").font(.system(size: 9, weight: .bold, design: .monospaced))
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                        }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        .accessibilityIdentifier("modal.close")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Color.white.opacity(scheme == .dark ? 0.04 : 0.45))

                    Divider().opacity(0.24)

                    SheetView(route: route)
                        .scrollContentBackground(.hidden)
                }
                .frame(maxWidth: min(route.preferredWidth, geo.size.width - 48),
                       maxHeight: min(route.preferredHeight, geo.size.height - 64))
                .contentShape(.rect)
                .opticalSlab(radius: 18, elevation: .lifted)
                .onExitCommand { store.dismissSheet() }
                .accessibilityIdentifier("modal.container")
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private extension SheetRoute {
    var title: String {
        switch self {
        case .run: "Run Container"
        case .pull: "Pull Image"
        case .operation(let req): req.operation.title
        case .output(let job): job.title
        case .build: "Build Image"
        case .tag: "Tag Image"
        case .createNetwork: "Create Network"
        case .createVolume: "Create Volume"
        case .commit: "Commit to Image"
        case .createCluster: "Create Kubernetes Cluster"
        case .settings: "Settings"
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
        case .settings: "Appearance, background behavior and CLI path"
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
        }
    }
    var preferredWidth: CGFloat {
        switch self {
        case .pull, .tag, .commit: 520
        case .createNetwork, .createVolume: 540
        case .run, .build, .createCluster: 620
        case .settings: 640
        case .operation: 760
        case .output: 820
        }
    }
    var preferredHeight: CGFloat {
        switch self {
        case .pull, .tag, .commit: 310
        case .createNetwork, .createVolume: 460
        case .output, .settings: 560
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
        }
    }
}

/// Unified in-window confirmation prompt matching `SpatialModalOverlay`'s optical glass styling and click-outside dismissal.
private struct SpatialConfirmOverlay: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let request: ConfirmationRequest

    var body: some View {
        let accent: Color = request.destructive ? .harborDanger : .harborAgent
        ZStack {
            Color.black.opacity(scheme == .dark ? 0.52 : 0.26)
                .ignoresSafeArea()
                .onTapGesture { store.dismissConfirmation() }

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: request.destructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 28, height: 28)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(request.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.harborInk)
                        Text(request.message)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.harborSub)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)

                Divider().opacity(0.24)

                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel", role: .cancel) { store.dismissConfirmation() }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral))
                        .keyboardShortcut(.cancelAction)
                    Button(request.confirmTitle) {
                        let run = request.action
                        store.dismissConfirmation()
                        run()
                    }
                    .buttonStyle(OpticalButtonStyle(tone: request.destructive ? .destructive : .primary))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(14)
            }
            .frame(maxWidth: 420)
            .contentShape(.rect)
            .opticalSlab(radius: 16, elevation: .lifted, accent: accent)
            .onExitCommand { store.dismissConfirmation() }
            .accessibilityIdentifier("confirm.overlay")
        }
    }
}
