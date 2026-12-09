import SwiftUI
import AppKit
import HarborCore

/// Resource page definitions shared with `Store.prefetchPages`, menu routing, and CLI table helpers.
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

/// Chromeless spatial shell: 3 spatial lenses (`Orbit`, `Artifacts`, `Machines`), top floating Liquid Glass HUD,
/// in-place Engine control cabin, inline morphing Activity pill, Command Deck (`⌘K`), and protected glass modals.
struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Backdrop.self) private var backdrop
    @Environment(\.colorScheme) private var scheme
    @AppStorage(Preference.glassStyle) private var glassStyle = GlassStyle.clear.rawValue
    private struct MirrorKey: Hashable { let dark: Bool; let glass: String; let revision: Int }

    var body: some View {
        ZStack {
            VStack(spacing: 11) {
                TopSpatialHUD()
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(14)

            if store.enginePopoverOpen || store.activityExpanded {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {
                        store.enginePopoverOpen = false
                        store.collapseActivity()
                    }
                    .zIndex(22)
            }

            if store.enginePopoverOpen {
                EngineSpatialPopover()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                    .zIndex(26)
            }

            if store.activityExpanded {
                ActivitySpatialOverlay()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.opacity.combined(with: .offset(y: -6)))
                    .zIndex(26)
            }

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
        .animation(.easeOut(duration: 0.16), value: store.enginePopoverOpen)
        .animation(.easeOut(duration: 0.16), value: store.activityExpanded)
        .animation(.easeOut(duration: 0.16), value: store.activeLens)
        .task(id: MirrorKey(dark: scheme == .dark, glass: glassStyle, revision: backdrop.revision)) {
            await backdrop.renderTextures(dark: scheme == .dark, glass: GlassStyle(rawValue: glassStyle) ?? .clear)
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
        case .artifacts:
            ArtifactsLensView()
        case .machines:
            MachinesLensView()
        }
    }

    private func route(_ page: Page) {
        switch page {
        case .containers:
            store.activeLens = .orbit
        case .images:
            store.activeLens = .artifacts; store.artifactSection = .images
        case .volumes:
            store.activeLens = .artifacts; store.artifactSection = .volumes
        case .networks:
            store.activeLens = .artifacts; store.artifactSection = .networks
        case .build:
            store.activeLens = .artifacts; store.artifactSection = .builder
        case .registries:
            store.activeLens = .artifacts; store.artifactSection = .registries
        case .kubernetes:
            store.activeLens = .machines; store.machineSection = .kubernetes
        case .machines:
            store.activeLens = .machines; store.machineSection = .linux
        case .engine:
            store.present(.engine)
        case .commands:
            store.present(.catalog)
        }
    }
}

// MARK: - Top Floating Liquid Glass HUD

private struct TopSpatialHUD: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let sandboxes = store.topology.workloads.filter(\.isSandbox)
        let running = store.runningJobs
        let latest = running.first ?? store.banner

        HStack(spacing: 12) {
            // Left capsule: native traffic lights + in-place Engine cabin trigger
            HStack(spacing: 8) {
                WindowControls().frame(width: 54, height: 16)
                Rectangle().fill(Color.white.opacity(scheme == .dark ? 0.14 : 0.45)).frame(width: 1, height: 14)
                Button { store.toggleEnginePopover() } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(engineColor)
                            .frame(width: 7.5, height: 7.5)
                            .shadow(color: store.engine.isRunning ? engineColor.opacity(0.65) : .clear, radius: 4)
                        Text("Harbor").font(.system(size: 12, weight: .semibold))
                        if let version = store.installedVersion {
                            Text(version).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.harborSub)
                        } else if !store.engine.isRunning {
                            Text(engineLabel).font(.system(size: 11)).foregroundStyle(Color.harborSub)
                        }
                        if store.availableUpdate != nil {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.harborAgent)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.harborSub.opacity(0.75))
                            .rotationEffect(.degrees(store.enginePopoverOpen ? 180 : 0))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(store.enginePopoverOpen ? Color.white.opacity(scheme == .dark ? 0.14 : 0.82) : .clear, in: .capsule)
                    .opticalHoverPill(cornerRadius: 999, active: store.enginePopoverOpen)
                }
                .buttonStyle(.plain)
                .help("Engine status, updates and system controls")
                .accessibilityIdentifier("hud.engine")
            }
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 36)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer(minLength: 8)

            // Center capsule: 3 unified spatial lenses (Orbit | Artifacts | Machines)
            HStack(spacing: 3) {
                ForEach(HarborLens.allCases) { lens in
                    let on = store.activeLens == lens
                    Button { store.activeLens = lens } label: {
                        HStack(spacing: 5) {
                            Image(systemName: lens.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(lens.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .padding(.horizontal, 13).padding(.vertical, 5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.16 : 0.92) : .clear, in: .capsule)
                        .overlay {
                            if on {
                                Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.26 : 0.98), lineWidth: 0.8)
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

            // Right capsule: optional Sandbox pill + ⌘K + inline morphing Activity + contextual Primary CTA
            HStack(spacing: 6) {
                if !sandboxes.isEmpty {
                    Button { store.focusFirstSandbox() } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Color.harborAgent).frame(width: 6.5, height: 6.5)
                            Text("\(sandboxes.count) Sandbox\(sandboxes.count == 1 ? "" : "es")")
                        }
                    }
                    .buttonStyle(OpticalButtonStyle(tone: .accent(.harborAgent), compact: true, capsule: true))
                    .help("Focus active agent sandbox in Orbit")
                    .accessibilityIdentifier("hud.agentStatus")
                }

                Button { store.openCommandDeck() } label: {
                    Text("⌘K")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.harborInk)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.white.opacity(scheme == .dark ? 0.08 : 0.65), in: .capsule)
                        .opticalHoverPill(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .help("Open Command Deck (⌘K)")
                .accessibilityIdentifier("hud.commandDeck")

                Button { store.toggleActivity() } label: {
                    HStack(spacing: 6) {
                        if let active = running.first {
                            ProgressView().controlSize(.mini)
                            Text(active.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: 140)
                            if running.count > 1 {
                                Text("+\(running.count - 1)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Color.harborSub)
                            }
                        } else if let job = latest {
                            JobStatusIcon(status: job.status)
                            Text(job.status == .failed ? "\(job.title) failed" : job.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(job.status == .failed ? Color.harborDanger : Color.harborInk)
                                .lineLimit(1)
                                .frame(maxWidth: 140)
                        } else {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color.harborSub)
                            Text("Idle")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.harborSub)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4.5)
                    .background(
                        store.activityExpanded
                            ? Color.white.opacity(scheme == .dark ? 0.16 : 0.85)
                            : ((latest?.status == .failed && running.isEmpty) ? Color.harborDanger.opacity(0.16) : .clear),
                        in: .capsule
                    )
                    .opticalHoverPill(cornerRadius: 999, active: store.activityExpanded)
                }
                .buttonStyle(.plain)
                .help("Recent background jobs and command output")
                .accessibilityIdentifier("hud.activity")

                contextualPrimaryAction
            }
            .padding(.leading, 8).padding(.trailing, 5)
            .frame(height: 36)
            .glassEffect(.clear.interactive(), in: .capsule)
        }
        .background { WindowDragArea() }
    }

    @ViewBuilder
    private var contextualPrimaryAction: some View {
        let info = primarySpec
        Button(action: info.action) {
            Label(info.label, systemImage: info.icon)
        }
        .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true, capsule: true))
        .disabled(!store.engine.isRunning)
        .help(info.help)
        .accessibilityIdentifier("hud.primaryAction")
    }

    private var primarySpec: (label: String, icon: String, help: String, action: () -> Void) {
        switch store.activeLens {
        case .orbit:
            return ("Run", "plus", "Run Container (⌘N)", { store.present(.run(RunOptions())) })
        case .artifacts:
            switch store.artifactSection {
            case .images:
                return ("Pull", "arrow.down", "Pull Image (⇧⌘P)", { store.present(.pull) })
            case .volumes:
                return ("Create", "plus", "Create Volume", { store.present(.createVolume) })
            case .networks:
                return ("Create", "plus", "Create Network", { store.present(.createNetwork) })
            case .builder:
                return ("Build", "hammer", "Build Image (⇧⌘B)", { store.present(.build(BuildOptions())) })
            case .registries:
                return ("Log In", "person.badge.key", "Log In to Registry", {
                    if let op = NativeOperation.named("registry login") {
                        store.present(.operation(NativeRequest(op)))
                    }
                })
            }
        case .machines:
            switch store.machineSection {
            case .kubernetes:
                return ("Create", "plus", "Create Kubernetes Cluster", { store.present(.createCluster) })
            case .linux:
                return ("Create", "plus", "Create Linux Machine", {
                    if let op = NativeOperation.named("machine create") {
                        store.present(.operation(NativeRequest(op)))
                    }
                })
            }
        }
    }

    private var engineLabel: String {
        switch store.engine {
        case .checking: "Connecting…"
        case .missingCLI: "Setup"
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

// MARK: - In-Place Engine Floating Control Cabin

private struct EngineSpatialPopover: View {
    @Environment(Store.self) private var store

    var body: some View {
        let busy = store.isBusy("engine")
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(store.engine.isRunning ? Color.harborLive : Color.harborTakeover)
                    .frame(width: 9, height: 9)
                    .shadow(color: store.engine.isRunning ? Color.harborLive.opacity(0.7) : .clear, radius: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Container" + (store.installedVersion.map { " \($0)" } ?? ""))
                        .font(.system(size: 13, weight: .bold))
                    Text(statusHeadline)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.harborSub)
                }
                Spacer()
                if store.engine.isRunning {
                    Button("Stop") {
                        store.enginePopoverOpen = false
                        store.confirm(
                            title: "Stop Apple Container?",
                            message: "All running containers stop with it.",
                            confirmTitle: "Stop Engine",
                            destructive: true
                        ) { store.stopEngine() }
                    }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .disabled(busy)
                } else if store.engine.isInstalled {
                    Button(busy ? "Starting…" : "Start") {
                        store.startEngine()
                    }
                    .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                    .disabled(busy)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("CLI").font(.system(size: 11)).foregroundStyle(Color.harborSub)
                    Spacer()
                    Text(store.config.container)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                HStack {
                    Text("Workloads").font(.system(size: 11)).foregroundStyle(Color.harborSub)
                    Spacer()
                    Text("\(store.containers.filter(\.running).count) running · \(store.images.count) images")
                        .font(.system(size: 11, design: .monospaced))
                }
            }
            .spatialWell(radius: 10, padding: 10)

            if let update = store.availableUpdate {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.harborAgent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Release \(update.version) available")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Open Engine Details to update safely")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.harborSub)
                    }
                    Spacer()
                    Button("View") { store.present(.engine) }
                        .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                }
                .spatialWell(radius: 10, padding: 10)
            }

            HStack(spacing: 6) {
                quickOp("Status", id: "system status")
                quickOp("Disk", id: "system df")
                quickOp("Logs", id: "system logs")
                quickOp("DNS", id: "system dns list")
            }

            Divider().opacity(0.22)

            HStack(spacing: 6) {
                Button {
                    store.present(.engine)
                } label: {
                    Label("Engine", systemImage: "cpu")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))

                Button {
                    store.present(.catalog)
                } label: {
                    Label("All \(NativeOperation.all.count) CLI", systemImage: "terminal")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))

                Button {
                    store.present(.settings)
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            }
        }
        .padding(14)
        .frame(width: 348)
        .opticalSlab(radius: 16, elevation: .lifted)
        .padding(.leading, 14)
        .padding(.top, 56)
        .onExitCommand { store.enginePopoverOpen = false }
        .accessibilityIdentifier("engine.popover")
    }

    @ViewBuilder
    private func quickOp(_ label: String, id: String) -> some View {
        if let op = NativeOperation.named(id) {
            Button(label) {
                store.present(.operation(NativeRequest(op)))
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .frame(maxWidth: .infinity)
        }
    }

    private var statusHeadline: String {
        switch store.engine {
        case .checking: "Connecting to runtime…"
        case .missingCLI: "CLI not installed yet"
        case .stopped: "Engine stopped"
        case .running: "Engine running on Apple silicon"
        }
    }
}

// MARK: - Top-Right Anchored Optical Activity Tray

private struct ActivitySpatialOverlay: View {
    @Environment(Store.self) private var store

    var body: some View {
        ActivityList()
            .frame(width: 384)
            .opticalSlab(radius: 16, elevation: .lifted)
            .padding(.trailing, 14)
            .padding(.top, 56)
            .onExitCommand { store.collapseActivity() }
            .accessibilityIdentifier("activity.tray")
    }
}

// MARK: - Unified Spatial Optical Modal Overlay (With Form Backdrop-Tap Protection)

private struct SpatialModalOverlay: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let route: SheetRoute

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(scheme == .dark ? 0.50 : 0.24)
                    .ignoresSafeArea()
                    .onTapGesture {
                        if route.dismissesOnBackdropTap { store.dismissSheet() }
                    }

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: route.icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.harbor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(route.title).font(.system(size: 14, weight: .bold))
                            if let subtitle = route.subtitle {
                                Text(subtitle).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.harborSub)
                            }
                        }
                        Spacer()
                        Button { store.dismissSheet() } label: {
                            HStack(spacing: 4) {
                                Text("ESC").font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                            }
                        }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        .accessibilityIdentifier("modal.close")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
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
        case .catalog: "All Native Commands"
        case .engine: "Apple Container Engine"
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
        case .catalog: "\(NativeOperation.all.count) verified Apple Container CLI operations"
        case .engine: "Runtime lifecycle, updates and system operations"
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
        case .output, .settings: 560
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

/// Unified in-window confirmation prompt matching `SpatialModalOverlay`'s optical glass styling.
private struct SpatialConfirmOverlay: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let request: ConfirmationRequest

    var body: some View {
        let accent: Color = request.destructive ? .harborDanger : .harbor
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
