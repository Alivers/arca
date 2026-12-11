import SwiftUI
import AppKit
import HarborCore

// MARK: - Lens 2: Artifacts (Images, Volumes, Networks, Builder, Registries)

struct ArtifactsLensView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<String> private var imageSearch = ""

    var body: some View {
        @Bindable var bindableStore = store
        Group {
            if !store.engine.isRunning {
                EngineSetupView()
            } else {
                VStack(spacing: 11) {
                    artifactsSubbar
                    Group {
                        switch store.artifactSection {
                        case .images:
                            SpatialImagesStage(search: $imageSearch)
                        case .volumes:
                            SpatialResourceStage(page: .volumes)
                        case .networks:
                            SpatialResourceStage(page: .networks)
                        case .builder:
                            SpatialResourceStage(page: .build)
                        case .registries:
                            SpatialResourceStage(page: .registries)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .animation(.easeOut(duration: 0.15), value: store.artifactSection)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifacts.lens")
    }

    private var artifactsSubbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(ArtifactSection.allCases) { section in
                    let on = store.artifactSection == section
                    Button { store.artifactSection = section } label: {
                        HStack(spacing: 5) {
                            Image(systemName: section.icon).font(.system(size: 10.5, weight: .semibold))
                            Text(sectionLabel(section)).font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .padding(.horizontal, 11).padding(.vertical, 4.5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.90) : .clear, in: .capsule)
                        .opticalHoverPill(cornerRadius: 999, active: on)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("artifacts.tab.\(section.rawValue.lowercased())")
                }
            }
            .padding(3)
            .glassEffect(.clear.interactive(), in: .capsule)

            if store.artifactSection == .images {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.harborSub)
                    TextField("Filter images…", text: $imageSearch)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .frame(width: 140)
                    if !imageSearch.isEmpty {
                        Button { imageSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.harborSub)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassEffect(.clear.interactive(), in: .capsule)
            }

            Spacer()

            if store.artifactSection == .images {
                HStack(spacing: 2) {
                    Button { store.present(.build(BuildOptions())) } label: {
                        Label("Build", systemImage: "hammer")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .opticalHoverPill(cornerRadius: 999)
                    }
                    .buttonStyle(.plain)
                    .help("Build Image from Dockerfile (⇧⌘B)")

                    Menu {
                        Button("Load Archive…") { store.loadImages() }
                        Divider()
                        Button("Remove Dangling Images…") { confirmPruneImages(all: false) }
                        Button("Remove All Unused Images…") { confirmPruneImages(all: true) }
                        Divider()
                        NativeActionsMenu(group: "Images")
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 6)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("Image archives and cleanup")
                }
                .padding(.horizontal, 3)
                .glassEffect(.clear.interactive(), in: .capsule)
            } else if let group = currentPage.group {
                HStack(spacing: 2) {
                    Button {
                        Task { try? await store.readListing(currentPage.listing) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .help("Reload")

                    Menu {
                        NativeActionItems(group: group)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 6)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("All native \(group.lowercased()) commands")
                }
                .padding(.horizontal, 3)
                .glassEffect(.clear.interactive(), in: .capsule)
            }
        }
    }

    private var currentPage: Page {
        switch store.artifactSection {
        case .images: .images
        case .volumes: .volumes
        case .networks: .networks
        case .builder: .build
        case .registries: .registries
        }
    }

    private func sectionLabel(_ section: ArtifactSection) -> String {
        switch section {
        case .images:
            return "Images (\(store.images.count))"
        case .volumes:
            return "Volumes (\(tableCount(["volume", "list"])))"
        case .networks:
            return "Networks (\(tableCount(["network", "list"])))"
        case .builder:
            return "Builder"
        case .registries:
            let n = tableCount(["registry", "list"])
            return n > 0 ? "Registries (\(n))" : "Registries"
        }
    }

    private func tableCount(_ args: [String]) -> Int {
        guard let raw = store.listing(args), let table = TextTable.parse(raw) else { return 0 }
        return table.rows.filter { !($0.first ?? "").isEmpty }.count
    }

    private func confirmPruneImages(all: Bool) {
        store.confirm(
            title: all ? "Remove all unused images?" : "Remove dangling images?",
            message: all ? "Every image no container uses is deleted, including ones you pulled but have not run yet."
                         : "Untagged images left behind by builds and pulls are deleted.",
            confirmTitle: "Remove",
            destructive: true
        ) { store.pruneImages(all: all) }
    }
}

// MARK: - Lens 3: Machines (Kubernetes Cluster Topology & Linux VMs)

private struct K8sAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct MachinesLensView: View {
    private enum K8sViewMode: String, CaseIterable, Identifiable {
        case topology = "Topology"
        case nodes = "Nodes Table"
        var id: String { rawValue }
    }

    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<K8sViewMode> private var k8sMode: K8sViewMode = .topology

    var body: some View {
        Group {
            if !store.engine.isRunning {
                EngineSetupView()
            } else {
                VStack(spacing: 11) {
                    machinesSubbar
                    Group {
                        switch store.machineSection {
                        case .kubernetes:
                            kubernetesStage
                        case .linux:
                            SpatialResourceStage(page: .machines)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .animation(.easeOut(duration: 0.15), value: store.machineSection)
                .animation(.easeOut(duration: 0.15), value: k8sMode)
            }
        }
        .task(id: "\(store.changeCount) \(store.engine.isRunning) \(store.machineSection.rawValue)") {
            try? await store.readListing(Self.clusterJSON)
            try? await store.readListing(Self.clusterNodes)
            try? await store.readListing(["machine", "list"])
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("machines.lens")
    }

    private var machinesSubbar: some View {
        let group = store.machineSection == .kubernetes ? "Kubernetes" : "Linux Machines"
        return HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(MachineSection.allCases) { section in
                    let on = store.machineSection == section
                    Button { store.machineSection = section } label: {
                        HStack(spacing: 5) {
                            Image(systemName: section.icon).font(.system(size: 10.5, weight: .semibold))
                            Text(section.rawValue).font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .padding(.horizontal, 12).padding(.vertical, 4.5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.90) : .clear, in: .capsule)
                        .opticalHoverPill(cornerRadius: 999, active: on)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("machines.tab.\(section.rawValue.lowercased())")
                }
            }
            .padding(3)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer()

            if store.machineSection == .kubernetes {
                HStack(spacing: 3) {
                    ForEach(K8sViewMode.allCases) { item in
                        let on = k8sMode == item
                        Button { k8sMode = item } label: {
                            Text(item.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                                .padding(.horizontal, 10).padding(.vertical, 4.5)
                                .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.90) : .clear, in: .capsule)
                                .opticalHoverPill(cornerRadius: 999, active: on)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .glassEffect(.clear.interactive(), in: .capsule)
            }

            HStack(spacing: 2) {
                Button {
                    Task {
                        if store.machineSection == .kubernetes {
                            try? await store.readListing(Self.clusterJSON)
                            try? await store.readListing(Self.clusterNodes)
                        } else {
                            try? await store.readListing(["machine", "list"])
                        }
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .help("Reload")

                Menu {
                    NativeActionItems(group: group)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("All native \(group.lowercased()) commands")
            }
            .padding(.horizontal, 3)
            .glassEffect(.clear.interactive(), in: .capsule)
        }
    }

    // MARK: - Spatial Kubernetes Cluster Topology

    /// Cluster records with their derived state (`running`, `degraded`, `stopped`) and per-node state.
    static let clusterJSON = ["cluster", "list", "--format", "json"]
    /// The node table, which also carries each node's CPUs and memory from its live container.
    static let clusterNodes = ["cluster", "list", "--nodes"]

    private var clusters: Result<[ClusterRecord], Error>? {
        guard let raw = store.listing(Self.clusterJSON) else { return nil }
        return Result { try NativeParser.clusters(raw) }
    }
    /// `4 CPU · 4 GB` per node name, from the `--nodes` table.
    private var nodeSpecs: [String: String] {
        guard let table = store.listing(Self.clusterNodes).flatMap(TextTable.parse) else { return [:] }
        var specs: [String: String] = [:]
        for row in table.rows where row.count >= 6 {
            let parts = [row[4].isEmpty ? "" : "\(row[4]) CPU", row[5]].filter { !$0.isEmpty }
            if !parts.isEmpty { specs[row[1]] = parts.joined(separator: " · ") }
        }
        return specs
    }

    @ViewBuilder
    private var kubernetesStage: some View {
        if k8sMode == .nodes {
            SpatialResourceStage(page: .kubernetes, forceClusterNodes: true)
        } else if case .failure(let error)? = clusters {
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundStyle(Color.harborTakeover)
                .padding(20)
                .opticalSlab(radius: 14, elevation: .resting)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if (try? clusters?.get())?.isEmpty ?? true {
            VStack(spacing: 16) {
                Image(systemName: "hexagon")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Color.harborSub)
                VStack(spacing: 6) {
                    Text("No Kubernetes Clusters").font(.system(size: 17, weight: .semibold))
                    Text("Create a local Kubernetes cluster with Apple Container's experimental cluster plugin. Enable Share local image store to run locally built images without pushing to a registry.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.harborSub)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                Button("Create Cluster") { store.present(.createCluster) }
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
            }
            .padding(32)
            .opticalSlab(radius: 18, elevation: .resting)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 28) {
                        let specs = nodeSpecs
                        ForEach((try? clusters?.get()) ?? []) { cluster in
                            clusterTopologyRow(cluster, specs: specs)
                        }
                        if let note = Page.kubernetes.note {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.harborSub)
                                .frame(maxWidth: 680, alignment: .leading)
                                .padding(.top, 8)
                        }
                    }
                    .padding(20)
                    .frame(minWidth: geo.size.width, minHeight: max(geo.size.height - 16, 300))
                }
            }
        }
    }

    private func stateColor(_ state: ClusterRecord.State) -> Color {
        switch state { case .running: .harborLive; case .degraded: .harborTakeover; case .stopped: .harborSub }
    }

    /// Commands that leave a node's lifecycle alone, which the CLI allows on cluster nodes (start, stop, kill and
    /// delete report a node as not found; `cluster delete` removes the nodes).
    @ViewBuilder private func nodeActions(_ node: ClusterRecord.Node) -> some View {
        let name = Command.quote(node.name)
        if let op = NativeOperation.named("logs") {
            Button("Logs") { store.present(.operation(NativeRequest(op, arguments: "-n 300 " + name))) }
        }
        if let op = NativeOperation.named("inspect") {
            Button("Inspect") { store.present(.operation(NativeRequest(op, arguments: name))) }
        }
        if let op = NativeOperation.named("stats") {
            Button("Stats") { store.present(.operation(NativeRequest(op, arguments: "--no-stream " + name))) }
        }
        if node.running, let op = NativeOperation.named("exec") {
            Button("Shell in Terminal") { store.present(.operation(NativeRequest(op, arguments: "--interactive --tty \(name) /bin/bash"))) }
        }
        Button("Copy Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.name, forType: .string)
        }
    }

    private func clusterTopologyRow(_ cluster: ClusterRecord, specs: [String: String]) -> some View {
        let controlPlane = cluster.controlPlane
        let workers = cluster.workers
        let cpID = "k8s:\(cluster.name):cp"

        return HStack(alignment: .center, spacing: 0) {
            Spacer(minLength: 16)

            // Cluster Control Plane Node
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(stateColor(cluster.state))
                        .frame(width: 7.5, height: 7.5)
                    Text(cluster.name)
                        .font(.system(size: 13, weight: .bold))
                    Spacer(minLength: 6)
                    Text(cluster.kubernetesVersion)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                }
                Text("\(controlPlane?.roleText ?? "control-plane") · \(cluster.stateText)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(cluster.state == .degraded ? Color.harborTakeover : Color.harborSub)
                if let node = controlPlane, let spec = specs[node.name] {
                    Text(spec)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.harborBus)
                }
                if let ports = controlPlane?.ports, !ports.isEmpty {
                    Text(ports.joined(separator: ", "))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 5) {
                    Text(cluster.networkText)
                    if cluster.sharedImageStore {
                        Label("Shared images", systemImage: "square.stack.3d.up")
                            .help("Created with --shared-image-store: nodes can pull from this Mac's image store. " + ClusterOptions.sharedImageStoreWarning)
                    }
                    if cluster.removeWhenStopped { Text("--rm") }
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.harborSub)
                HStack(spacing: 6) {
                    if let op = NativeOperation.named("cluster write-config") {
                        Button("kubeconfig") {
                            store.present(.operation(NativeRequest(op, arguments: op.example(naming: cluster.name))))
                        }
                        .buttonStyle(MiniButtonStyle())
                    }
                    if let op = NativeOperation.named("cluster delete") {
                        Button("Delete") {
                            store.present(.operation(NativeRequest(op, arguments: op.example(naming: cluster.name))))
                        }
                        .buttonStyle(OpticalButtonStyle(tone: .destructive, compact: true))
                    }
                }
                .padding(.top, 2)
            }
            .padding(12)
            .frame(width: 224, alignment: .leading)
            .opticalSlab(radius: 13, elevation: .lifted, accent: .harborBus)
            .contextMenu { if let controlPlane { nodeActions(controlPlane) } }
            .anchorPreference(key: K8sAnchorKey.self, value: .bounds) { [cpID: $0] }

            if !workers.isEmpty {
                Spacer(minLength: 72)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(workers) { worker in
                        let wID = "k8s:\(cluster.name):\(worker.name)"
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(worker.running ? Color.harborLive : Color.harborSub)
                                    .frame(width: 6.5, height: 6.5)
                                Text(worker.name)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                            }
                            Text([worker.state, specs[worker.name] ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Color.harborSub)
                        }
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .frame(width: 186, alignment: .leading)
                        .opticalSlab(radius: 11, elevation: .resting)
                        .contextMenu { nodeActions(worker) }
                        .anchorPreference(key: K8sAnchorKey.self, value: .bounds) { [wID: $0] }
                    }
                }
            }

            Spacer(minLength: 16)
        }
        .backgroundPreferenceValue(K8sAnchorKey.self) { anchors in
            GeometryReader { proxy in
                Canvas { context, _ in
                    guard let cpAnchor = anchors[cpID] else { return }
                    let cpRect = proxy[cpAnchor]
                    let start = CGPoint(x: cpRect.maxX, y: cpRect.midY)
                    for worker in workers {
                        let wID = "k8s:\(cluster.name):\(worker.name)"
                        guard let wAnchor = anchors[wID] else { continue }
                        let wRect = proxy[wAnchor]
                        let end = CGPoint(x: wRect.minX, y: wRect.midY)
                        let dx = max(24, (end.x - start.x) * 0.52)
                        var path = Path()
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))
                        context.stroke(path, with: .color(Color.harborBus.opacity(0.20)), style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                        context.stroke(path, with: .color(Color.harborBus.opacity(0.90)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}
