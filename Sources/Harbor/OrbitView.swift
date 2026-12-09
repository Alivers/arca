import SwiftUI
import AppKit
import HarborCore

/// Collects exact node bounding rects inside Orbit's named coordinate space so the optical wire canvas stays aligned.
private struct OrbitAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum OrbitFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case running = "Running"
    case stopped = "Stopped"
    case sandboxes = "Sandboxes"
    var id: String { rawValue }
}

enum OrbitMode: String, CaseIterable, Identifiable {
    case topology = "Topology"
    case matrix = "Matrix"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .topology: "point.3.connected.trianglepath.dotted"
        case .matrix: "square.grid.2x2"
        }
    }
}

/// Primary spatial lens: compact intrinsic-width nodes floating directly on an open coordinate field so generous
/// negative space belongs to sweeping Bezier optical wires, paired with a spatial Matrix batch mode and a 5-tab Workbench blade.
struct OrbitView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<OrbitFilter> private var filter: OrbitFilter = .all
    @ViewState<OrbitMode> private var mode: OrbitMode = .topology
    @ViewState<OrbitSort> private var sort: OrbitSort = .state
    @ViewState<String> private var search = ""
    @ViewState<Bool> private var bladeVisible = true
    @ViewState<Bool> private var expandStopped = false
    @ViewState<BladeTab> private var requestedTab: BladeTab = .overview
    @ViewState<Set<String>> private var matrixSelection: Set<String> = []
    @ViewState<String?> private var matrixAnchor: String?

    private var hasAnySandboxes: Bool {
        store.containers.contains { SandboxLease.detect(for: $0, markedAgentIDs: store.markedAgentIDs) != nil }
    }

    private var availableFilters: [OrbitFilter] {
        hasAnySandboxes ? OrbitFilter.allCases : [.all, .running, .stopped]
    }

    private var matchingContainers: [ContainerRow] {
        store.containers.filter { c in
            let matchesSearch = search.isEmpty || (c.name + " " + c.image).localizedCaseInsensitiveContains(search)
            guard matchesSearch else { return false }
            switch filter {
            case .all: return true
            case .running: return c.running
            case .stopped: return !c.running
            case .sandboxes: return SandboxLease.detect(for: c, markedAgentIDs: store.markedAgentIDs) != nil
            }
        }
    }

    /// In Topology mode, stopped containers collapse into a quiet bottom-left pill unless expanded or explicitly filtered.
    private var topologyVisibleContainers: [ContainerRow] {
        if filter == .stopped || expandStopped || !search.isEmpty {
            return matchingContainers
        }
        let active = matchingContainers.filter { $0.running || $0.id == store.selectedOrbitTarget }
        return active.isEmpty ? matchingContainers : active
    }

    private var collapsedStoppedContainers: [ContainerRow] {
        guard mode == .topology, filter != .stopped, !expandStopped, search.isEmpty else { return [] }
        let visibleIDs = Set(topologyVisibleContainers.map(\.id))
        return matchingContainers.filter { !$0.running && !visibleIDs.contains($0.id) }
    }

    private var graph: TopologyGraph {
        buildGraph(for: mode == .topology ? topologyVisibleContainers : matchingContainers)
    }

    private func buildGraph(for rows: [ContainerRow]) -> TopologyGraph {
        var subnets: [String: String] = [:]
        if let raw = store.listing(["network", "list"]), let table = TextTable.parse(raw),
           let nameIdx = table.columns.firstIndex(where: { $0.contains("NAME") }),
           let subIdx = table.columns.firstIndex(where: { $0.contains("SUBNET") || $0.contains("CIDR") || $0.contains("ADDR") }) {
            for row in table.rows where row.indices.contains(nameIdx) && row.indices.contains(subIdx) {
                subnets[row[nameIdx]] = row[subIdx]
            }
        }
        return TopologyGraph.build(
            containers: rows,
            networkSubnets: subnets,
            markedAgentIDs: store.markedAgentIDs,
            takenOverIDs: store.takenOverIDs,
            snapshots: store.takeoverSnapshots
        )
    }

    private var effectiveTarget: String? {
        let fullGraph = store.topology
        if let chosen = store.selectedOrbitTarget,
           fullGraph.workload(id: chosen) != nil || fullGraph.resource(id: chosen) != nil {
            return chosen
        }
        return graph.workloads.first?.id ?? fullGraph.workloads.first?.id
    }

    var body: some View {
        let currentGraph = graph
        let focus = currentGraph.focus(on: effectiveTarget)

        Group {
            if !store.engine.isRunning {
                EngineSetupView()
            } else if store.containers.isEmpty {
                emptyOrbit
            } else {
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 10) {
                        orbitToolbar
                        if matchingContainers.isEmpty {
                            ContentUnavailableView(
                                "No Matching Containers",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("Clear the filter or launch a workload with ⌘N or ⌘K.")
                            )
                            .opticalSlab(radius: 16, elevation: .resting)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if mode == .topology {
                            openTopologyField(graph: currentGraph, focus: focus)
                        } else {
                            spatialMatrixField
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if bladeVisible {
                        WorkbenchBlade(
                            graph: store.topology,
                            targetID: effectiveTarget,
                            tab: $requestedTab,
                            onSelect: { id in
                                store.selectedOrbitTarget = id
                                matrixSelection = [id]
                            },
                            onDelete: confirmDeleteOne,
                            onClose: { bladeVisible = false }
                        )
                        .frame(width: 348)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.16), value: bladeVisible)
                .animation(.easeOut(duration: 0.16), value: mode)
                .animation(.easeOut(duration: 0.14), value: effectiveTarget)
                .animation(.easeOut(duration: 0.16), value: expandStopped)
            }
        }
        .onChange(of: hasAnySandboxes) { _, exists in
            if !exists && filter == .sandboxes { filter = .all }
        }
        .onChange(of: store.selectedOrbitTarget) { _, newValue in
            if let newValue {
                if !bladeVisible { bladeVisible = true }
                if matrixSelection.count <= 1 { matrixSelection = [newValue] }
            }
        }
        .onChange(of: store.containers.map(\.id)) { _, ids in
            matrixSelection.formIntersection(ids)
        }
    }

    // MARK: - Top Arena Sub-Bar

    private var orbitToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(availableFilters) { item in
                    let on = filter == item
                    Button { filter = item } label: {
                        Text(filterLabel(item))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                            .padding(.horizontal, 10).padding(.vertical, 4.5)
                            .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.90) : .clear, in: .capsule)
                            .opticalHoverPill(cornerRadius: 999, active: on)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("orbit.filter.\(item.rawValue.lowercased())")
                }
            }
            .padding(3)
            .glassEffect(.clear.interactive(), in: .capsule)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.harborSub)
                TextField("Filter…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .frame(width: 120)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.harborSub)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer()

            if let failure = store.containerError {
                Label("Not refreshed", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.harborTakeover)
                    .help(failure)
            }

            if mode == .matrix {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(OrbitSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .glassEffect(.clear.interactive(), in: .capsule)
                .help("Sort containers")
            }

            HStack(spacing: 3) {
                ForEach(OrbitMode.allCases) { item in
                    let on = mode == item
                    Button { mode = item } label: {
                        HStack(spacing: 4) {
                            Image(systemName: item.icon).font(.system(size: 10.5, weight: .semibold))
                            Text(item.rawValue).font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .padding(.horizontal, 10).padding(.vertical, 4.5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.90) : .clear, in: .capsule)
                        .opticalHoverPill(cornerRadius: 999, active: on)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("orbit.mode.\(item.rawValue.lowercased())")
                }
            }
            .padding(3)
            .glassEffect(.clear.interactive(), in: .capsule)

            Button { bladeVisible.toggle() } label: {
                Image(systemName: "sidebar.trailing")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(bladeVisible ? Color.harborInk : Color.harborSub)
                    .padding(.horizontal, 9).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .glassEffect(.clear.interactive(), in: .capsule)
            .keyboardShortcut("i", modifiers: [.command, .option])
            .help("Toggle Workbench inspector (⌥⌘I)")
            .accessibilityIdentifier("orbit.toggleWorkbench")
        }
    }

    private func filterLabel(_ item: OrbitFilter) -> String {
        switch item {
        case .all: return "All (\(store.containers.count))"
        case .running: return "Running (\(store.containers.filter(\.running).count))"
        case .stopped: return "Stopped (\(store.containers.filter { !$0.running }.count))"
        case .sandboxes:
            let count = store.containers.filter { SandboxLease.detect(for: $0, markedAgentIDs: store.markedAgentIDs) != nil }.count
            return "Sandboxes (\(count))"
        }
    }

    // MARK: - Mode 1: Free-Floating Open-Wire Topology Field

    private func openTopologyField(graph: TopologyGraph, focus: TopologyGraph.FocusState) -> some View {
        let hiddenStopped = collapsedStoppedContainers

        return ZStack(alignment: .bottom) {
            GeometryReader { geo in
                ScrollView {
                    HStack(alignment: .center, spacing: 0) {
                        if !graph.ingress.isEmpty {
                            VStack(alignment: .trailing, spacing: 14) {
                                ForEach(graph.ingress) { port in
                                    CompactPortPill(
                                        node: port,
                                        focused: focus.primaryNodeIDs.contains(port.id),
                                        receded: focus.targetID != nil && !focus.primaryNodeIDs.contains(port.id),
                                        accent: portAccent(for: port, graph: graph)
                                    ) {
                                        selectContainer(port.containerID, tab: .overview)
                                    }
                                    .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [port.id: $0] }
                                }
                            }
                            Spacer(minLength: 52)
                        } else {
                            Spacer(minLength: 16)
                        }

                        // Compact, content-hugging container chips (no bloated outer wrapper boxes!)
                        VStack(alignment: .center, spacing: 12) {
                            ForEach(graph.workloads) { node in
                                let isSelected = focus.targetID == node.id
                                let isPrimary = focus.primaryNodeIDs.contains(node.id)
                                let isNeighbor = focus.neighborNodeIDs.contains(node.id)
                                let elevation: OpticalElevation = isSelected
                                    ? .lifted
                                    : ((focus.targetID == nil || isPrimary || isNeighbor) ? .resting : .recessed)

                                CompactContainerChip(
                                    node: node,
                                    elevation: elevation,
                                    isSelected: isSelected,
                                    isNeighborHint: isNeighbor && !isPrimary,
                                    busy: store.isBusy(node.id),
                                    onSelect: { selectContainer(node.id, tab: .overview) },
                                    onOpenTab: { tab in selectContainer(node.id, tab: tab) },
                                    onDelete: { confirmDeleteOne(node.container) }
                                )
                                .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [node.id: $0] }
                            }
                        }

                        if !graph.resources.isEmpty {
                            Spacer(minLength: 56)
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(graph.resources) { resource in
                                    let isSelected = focus.targetID == resource.id
                                    let isPrimary = focus.primaryNodeIDs.contains(resource.id)
                                    let receded = focus.targetID != nil && !isPrimary
                                    CompactResourceChip(
                                        resource: resource,
                                        selected: isSelected,
                                        receded: receded
                                    ) {
                                        store.selectedOrbitTarget = resource.id
                                        bladeVisible = true
                                    }
                                    .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [resource.id: $0] }
                                }
                            }
                        } else {
                            Spacer(minLength: 16)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 54)
                    .frame(minWidth: geo.size.width, minHeight: max(geo.size.height - 8, 340))
                    .backgroundPreferenceValue(OrbitAnchorKey.self) { anchors in
                        GeometryReader { proxy in
                            OpticalWireCanvas(graph: graph, focus: focus, anchors: anchors, proxy: proxy, dark: scheme == .dark)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .scrollIndicators(.automatic)
            }

            // Quiet bottom bar: compact collapsed-stopped pill on the left, subtle hint on the right
            HStack(spacing: 10) {
                if !hiddenStopped.isEmpty {
                    Button { expandStopped = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold))
                            Text("\(hiddenStopped.count) Stopped")
                                .font(.system(size: 11, weight: .semibold))
                            Text("· Expand")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Color.harborSub)
                        }
                        .padding(.horizontal, 11).padding(.vertical, 5.5)
                        .opticalHoverPill(cornerRadius: 999)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.clear.interactive(), in: .capsule)
                    .accessibilityIdentifier("orbit.stopped.expand")
                } else if expandStopped && store.containers.contains(where: { !$0.running }) && filter != .stopped {
                    Button { expandStopped = false } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold))
                            Text("Hide Stopped")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 11).padding(.vertical, 5.5)
                        .opticalHoverPill(cornerRadius: 999)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.clear.interactive(), in: .capsule)
                    .accessibilityIdentifier("orbit.stopped.collapse")
                }

                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit.canvas")
    }

    // MARK: - Mode 2: Spatial Matrix View (Multi-Select Batch Cleanup Without Leaving Orbit)

    private var spatialMatrixField: some View {
        let ordered = sort.ordered(matchingContainers)
        let selectedRows = ordered.filter { matrixSelection.contains($0.id) }

        return VStack(spacing: 10) {
            if selectedRows.count > 1 {
                HStack(spacing: 10) {
                    Text("\(selectedRows.count) Selected")
                        .font(.system(size: 12, weight: .bold))
                    Text("⌘/⇧ multi-select")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                    Spacer()
                    let stopped = selectedRows.filter { !$0.running && !store.isBusy($0.id) }
                    let running = selectedRows.filter { $0.running && !store.isBusy($0.id) }
                    if !stopped.isEmpty {
                        Button("Start \(stopped.count)") { stopped.forEach { store.start($0) } }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    }
                    if !running.isEmpty {
                        Button("Stop \(running.count)") { running.forEach { store.stop($0) } }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        Button("Restart \(running.count)") { running.forEach { store.restart($0) } }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    }
                    Button("Delete \(selectedRows.count)") { confirmDeleteBatch(selectedRows) }
                        .buttonStyle(OpticalButtonStyle(tone: .destructive, compact: true))
                    Button("Clear") { matrixSelection = [] }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                }
                .padding(.horizontal, 13).padding(.vertical, 9)
                .opticalSlab(radius: 12, elevation: .lifted, accent: .harbor)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 235, maximum: 360), spacing: 10)], spacing: 10) {
                    ForEach(ordered) { container in
                        let chosen = matrixSelection.contains(container.id) || (matrixSelection.isEmpty && effectiveTarget == container.id)
                        MatrixContainerTile(
                            container: container,
                            isSelected: chosen,
                            isSandbox: SandboxLease.detect(for: container, markedAgentIDs: store.markedAgentIDs) != nil,
                            busy: store.isBusy(container.id),
                            onClick: { handleMatrixClick(container, in: ordered) },
                            onOpenTab: { tab in selectContainer(container.id, tab: tab) },
                            onDelete: {
                                let targets = matrixSelection.contains(container.id) && selectedRows.count > 1 ? selectedRows : [container]
                                confirmDeleteBatch(targets)
                            },
                            batchTargets: matrixSelection.contains(container.id) && selectedRows.count > 1 ? selectedRows : [container]
                        )
                    }
                }
                .padding(4)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("orbit.matrix")
    }

    private func handleMatrixClick(_ item: ContainerRow, in ordered: [ContainerRow]) {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if matrixSelection.contains(item.id) { matrixSelection.remove(item.id) }
            else { matrixSelection.insert(item.id) }
            matrixAnchor = item.id
            if matrixSelection.count == 1, let single = matrixSelection.first {
                store.selectedOrbitTarget = single
            }
        } else if modifiers.contains(.shift),
                  let anchor = matrixAnchor ?? effectiveTarget,
                  let from = ordered.firstIndex(where: { $0.id == anchor }),
                  let to = ordered.firstIndex(where: { $0.id == item.id }) {
            matrixSelection = Set(ordered[min(from, to)...max(from, to)].map(\.id))
        } else {
            matrixSelection = [item.id]
            matrixAnchor = item.id
            store.selectedOrbitTarget = item.id
            bladeVisible = true
        }
    }

    private func selectContainer(_ id: String, tab: BladeTab) {
        requestedTab = tab
        store.selectedOrbitTarget = id
        matrixSelection = [id]
        bladeVisible = true
    }

    private func confirmDeleteOne(_ container: ContainerRow) {
        confirmDeleteBatch([container])
    }

    private func confirmDeleteBatch(_ targets: [ContainerRow]) {
        guard !targets.isEmpty else { return }
        let anyRunning = targets.contains(where: \.running)
        store.confirm(
            title: targets.count == 1 ? "Delete “\(targets[0].name)”?" : "Delete \(targets.count) containers?",
            message: "Writable container layers are removed. Images and named volumes are kept.",
            confirmTitle: anyRunning ? "Stop and Delete" : "Delete",
            destructive: true
        ) {
            targets.forEach { store.delete($0) }
            matrixSelection.subtract(targets.map(\.id))
        }
    }

    private func portAccent(for port: TopologyGraph.IngressNode, graph: TopologyGraph) -> Color {
        guard let w = graph.workload(id: port.containerID) else { return .harborLive }
        if w.isSandbox { return .harborAgent }
        return port.running ? .harborLive : .harborSub
    }

    private var emptyOrbit: some View {
        VStack(spacing: 18) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.harborSub)
            VStack(spacing: 6) {
                Text("Orbit Space Ready").font(.system(size: 18, weight: .semibold))
                Text("Run a container or pull an OCI image. Live ports, networks, volumes and mounts wire together here automatically.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.harborSub)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                Button("Run Container") { store.present(.run(RunOptions())) }
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
                    .accessibilityIdentifier("orbit.empty.run")
                Button("Command Deck (⌘K)") { store.openCommandDeck() }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                    .accessibilityIdentifier("orbit.empty.commandDeck")
                Button("Pull Image") { store.present(.pull) }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                    .accessibilityIdentifier("orbit.empty.pull")
            }
        }
        .padding(32)
        .opticalSlab(radius: 18, elevation: .lifted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Sweeping Bezier Optical Wire Renderer

private struct OpticalWireCanvas: View {
    let graph: TopologyGraph
    let focus: TopologyGraph.FocusState
    let anchors: [String: Anchor<CGRect>]
    let proxy: GeometryProxy
    let dark: Bool

    var body: some View {
        Canvas { context, _ in
            let ordered = graph.edges.sorted { edgePriority($0) < edgePriority($1) }
            for edge in ordered {
                guard let aAnchor = anchors[edge.fromID], let bAnchor = anchors[edge.toID] else { continue }
                let rectA = proxy[aAnchor]
                let rectB = proxy[bAnchor]
                let start = CGPoint(x: rectA.maxX, y: rectA.midY)
                let end = CGPoint(x: rectB.minX, y: rectB.midY)
                let dx = max(28, (end.x - start.x) * 0.52)

                var path = Path()
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))

                let isDefaultNet = edge.toID == "net:default"
                let isPrimary = focus.targetID == nil || focus.primaryEdgeIDs.contains(edge.id)
                let isNeighbor = focus.neighborEdgeIDs.contains(edge.id)

                if !isPrimary && !isNeighbor {
                    let idleAlpha = isDefaultNet ? 0.08 : 0.16
                    let idle = dark ? Color(hex: 0xC8D8FF).opacity(idleAlpha) : Color(hex: 0x22325C).opacity(idleAlpha)
                    context.stroke(path, with: .color(idle), style: strokeStyle(for: edge.kind, emphasized: false))
                    continue
                }

                let wireColor = color(for: edge, isNeighbor: isNeighbor)
                let defaultMuted = isDefaultNet && focus.targetID != "net:default"
                let strokeAlpha = isNeighbor ? 0.38 : (defaultMuted ? 0.42 : 0.94)
                let style = strokeStyle(for: edge.kind, emphasized: isPrimary && !isNeighbor && !defaultMuted)

                // Soft luminous optical halo under primary focused wires.
                if isPrimary && !isNeighbor && !defaultMuted && focus.targetID != nil {
                    var glowStyle = style
                    glowStyle.lineWidth += 4.5
                    context.stroke(path, with: .color(wireColor.opacity(dark ? 0.20 : 0.16)), style: glowStyle)
                }

                context.stroke(path, with: .color(wireColor.opacity(strokeAlpha)), style: style)

                let dotOpacity = isNeighbor ? 0.48 : (defaultMuted ? 0.48 : 1.0)
                switch edge.kind {
                case .volumeRW:
                    fillDot(at: start, radius: 3.0, color: wireColor.opacity(dotOpacity), in: &context)
                    fillDot(at: end, radius: 3.2, color: wireColor.opacity(dotOpacity), in: &context)
                case .mountRO:
                    strokeRing(at: start, radius: 2.9, color: wireColor.opacity(dotOpacity), in: &context)
                    strokeRing(at: end, radius: 2.9, color: wireColor.opacity(dotOpacity), in: &context)
                case .ingress:
                    fillDot(at: start, radius: 2.5, color: wireColor.opacity(dotOpacity), in: &context)
                    drawArrowhead(at: end, color: wireColor.opacity(dotOpacity), in: &context)
                case .network:
                    fillDot(at: start, radius: 2.4, color: wireColor.opacity(dotOpacity), in: &context)
                    fillDot(at: end, radius: 2.9, color: Color.harborBus.opacity(dotOpacity), in: &context)
                }
            }
        }
    }

    private func edgePriority(_ edge: TopologyGraph.Edge) -> Int {
        if focus.primaryEdgeIDs.contains(edge.id) { return edge.toID == "net:default" ? 2 : 3 }
        if focus.neighborEdgeIDs.contains(edge.id) { return 1 }
        return 0
    }

    private func strokeStyle(for kind: TopologyGraph.WireKind, emphasized: Bool) -> StrokeStyle {
        switch kind {
        case .ingress:
            return StrokeStyle(lineWidth: emphasized ? 1.85 : 1.15, lineCap: .round)
        case .network:
            return StrokeStyle(lineWidth: emphasized ? 1.80 : 1.15, lineCap: .round)
        case .volumeRW:
            return StrokeStyle(lineWidth: emphasized ? 2.30 : 1.30, lineCap: .round)
        case .mountRO:
            return StrokeStyle(lineWidth: emphasized ? 1.65 : 1.10, lineCap: .round, dash: [4.5, 3.5])
        }
    }

    private func color(for edge: TopologyGraph.Edge, isNeighbor: Bool) -> Color {
        switch edge.kind {
        case .ingress:
            if let owner = graph.workload(id: edge.containerID), owner.isSandbox { return .harborAgent }
            return .harborLive
        case .network:
            return .harborBus
        case .volumeRW:
            return .harborDisk
        case .mountRO:
            return isNeighbor ? .harborSub : .harbor
        }
    }

    private func fillDot(at point: CGPoint, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color))
    }

    private func strokeRing(at point: CGPoint, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(dark ? Color(hex: 0x090D18) : Color(hex: 0xEEF2FB)))
        context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.5)
    }

    private func drawArrowhead(at point: CGPoint, color: Color, in context: inout GraphicsContext) {
        var arrow = Path()
        arrow.move(to: CGPoint(x: point.x - 5.5, y: point.y - 3.2))
        arrow.addLine(to: point)
        arrow.addLine(to: CGPoint(x: point.x - 5.5, y: point.y + 3.2))
        context.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }
}

// MARK: - Compact Content-Hugging Spatial Nodes

/// Compact Ingress Port Connector Pill.
private struct CompactPortPill: View {
    let node: TopologyGraph.IngressNode
    let focused: Bool
    let receded: Bool
    let accent: Color
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                Text(node.label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.harborInk)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            if let url = node.port.url, node.running {
                Button { NSWorkspace.shared.open(url) } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(focused ? accent : Color.harborSub)
                }
                .buttonStyle(.plain)
                .help("Open \(url.absoluteString)")
            }

            Circle()
                .fill(focused && node.running ? accent : .clear)
                .frame(width: 6.5, height: 6.5)
                .overlay { Circle().strokeBorder(focused ? accent : Color.harborSub.opacity(0.65), lineWidth: 1.4) }
                .shadow(color: focused && node.running ? accent.opacity(0.7) : .clear, radius: 4)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            Capsule().fill(scheme == .dark ? Color(hex: 0x161D31).opacity(focused ? 0.92 : 0.78)
                                           : Color.white.opacity(focused ? 0.95 : 0.84))
        )
        .overlay {
            Capsule().strokeBorder(
                focused ? accent.opacity(0.80) : Color.white.opacity(scheme == .dark ? (hovering ? 0.32 : 0.16) : 0.90),
                lineWidth: 1
            )
        }
        .shadow(color: focused ? accent.opacity(0.20) : .black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 7, y: 3)
        .opacity(receded ? 0.44 : 1)
        .onHover { hovering = $0 }
        .accessibilityIdentifier(node.accessibilityID)
    }
}

/// Compact, tight Container Chip (`192pt`, zero bloated `1fr` internal padding, inline hover actions & full context menu).
private struct CompactContainerChip: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let node: TopologyGraph.WorkloadNode
    let elevation: OpticalElevation
    let isSelected: Bool
    let isNeighborHint: Bool
    let busy: Bool
    let onSelect: () -> Void
    let onOpenTab: (BladeTab) -> Void
    let onDelete: () -> Void
    @ViewState<Bool> private var hovering = false

    private var jewelColor: Color {
        if node.isSandbox { return .harborAgent }
        return node.container.running ? .harborLive : .harborSub.opacity(0.6)
    }

    private var accentColor: Color? {
        if isSelected { return node.isSandbox ? .harborAgent : .harbor }
        if isNeighborHint { return .harborBus }
        return nil
    }

    private var shortImage: String {
        let parts = ImageReference.displayParts(node.container.image, digest: "")
        return parts.badge.isEmpty || parts.isDigestBadge ? parts.name : "\(parts.name):\(parts.badge)"
    }

    var body: some View {
        let c = node.container
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(jewelColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: c.running ? jewelColor.opacity(0.75) : .clear, radius: 4)
                    Text(c.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else if hovering {
                        HStack(spacing: 3) {
                            if c.running {
                                Button { store.openShell(c) } label: {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .frame(width: 20, height: 18)
                                        .background(Color.white.opacity(scheme == .dark ? 0.12 : 0.75), in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .help("Open Shell")
                            }
                            Button { c.running ? store.stop(c) : store.start(c) } label: {
                                Image(systemName: c.running ? "stop.fill" : "play.fill")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(c.running ? Color.harborInk : Color.harborLive)
                                    .frame(width: 20, height: 18)
                                    .background(Color.white.opacity(scheme == .dark ? 0.12 : 0.75), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .help(c.running ? "Stop" : "Start")
                        }
                    } else if let lease = node.lease {
                        SandboxTTLBadge(lease: lease)
                    } else if !c.running {
                        Text("Stopped")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.harborSub)
                    }
                }

                Text(shortImage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(width: 196, alignment: .leading)
            .opticalSlab(radius: 11, elevation: elevation, accent: accentColor)
            .overlay {
                if node.isSandbox && !isSelected {
                    shape.strokeBorder(Color.harborAgent.opacity(0.52), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .allowsHitTesting(false)
                } else if hovering && !isSelected {
                    shape.strokeBorder(Color.harbor.opacity(0.45), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            ContainerContextMenuItems(
                container: c,
                isSandbox: node.isSandbox,
                onOpenTab: onOpenTab,
                onDelete: onDelete
            )
        }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(node.accessibilityID)
    }
}

/// Compact live lease badge shown on Agent Sandbox nodes.
struct SandboxTTLBadge: View {
    let lease: SandboxLease
    var body: some View {
        Group {
            if lease.expiresAt != nil, !lease.takenOver {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(compactLabel(at: ctx.date))
                }
            } else {
                Text(compactLabel(at: .now))
            }
        }
        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        .foregroundStyle(Color.harborAgent)
        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
        .background(Color.harborAgent.opacity(0.15), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func compactLabel(at date: Date) -> String {
        guard let rem = lease.remaining(at: date) else { return "SANDBOX" }
        let total = Int(rem.rounded())
        if total <= 0 { return "0:00" }
        if total >= 3600 { return "\(total / 3600)h" }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Compact Resource Node (Network Bus, Volume, or Mount — zero fake capacity bars!).
private struct CompactResourceChip: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let resource: TopologyGraph.ResourceNode
    let selected: Bool
    let receded: Bool
    let onSelect: () -> Void
    @ViewState<Bool> private var hovering = false

    private var accent: Color {
        switch resource.kind {
        case .network: resource.isDefaultNetwork ? .harborSub : .harborBus
        case .volume, .writableMount: .harborDisk
        case .readOnlyMount: .harborSub
        }
    }

    private var kindLabel: String {
        switch resource.kind {
        case .network: "NETWORK"
        case .volume: "VOLUME"
        case .writableMount: "MOUNT"
        case .readOnlyMount: "MOUNT"
        }
    }

    private var modeLabel: String {
        switch resource.kind {
        case .network: "\(resource.attachedContainerIDs.count)"
        case .volume: "\(resource.hasWritableAttachment ? "RW" : "RO") · \(resource.attachedContainerIDs.count)"
        case .writableMount: "RW"
        case .readOnlyMount: "RO"
        }
    }

    var body: some View {
        let dark = scheme == .dark
        let isRO = resource.kind == .readOnlyMount
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Button(action: onSelect) {
            HStack(spacing: 0) {
                if !isRO {
                    Rectangle().fill(accent).frame(width: 3)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(kindLabel)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(isRO ? Color.harborSub : accent)
                        Spacer(minLength: 4)
                        Text(modeLabel)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                    }
                    Text(resource.name)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isRO ? Color.harborSub : Color.harborInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
            }
            .frame(width: 146, alignment: .leading)
            .background(
                dark ? Color(hex: 0x161D31).opacity(isRO ? 0.55 : 0.88)
                     : Color.white.opacity(isRO ? 0.65 : 0.90),
                in: shape
            )
            .clipShape(shape)
            .overlay {
                if isRO {
                    shape.strokeBorder(
                        selected ? Color.harbor : Color.harborSub.opacity(hovering ? 0.55 : 0.34),
                        style: StrokeStyle(lineWidth: selected ? 1.3 : 1, dash: [4, 3])
                    )
                } else {
                    shape.strokeBorder(
                        selected ? accent : Color.white.opacity(dark ? (hovering ? 0.30 : 0.15) : 0.88),
                        lineWidth: selected ? 1.35 : 1
                    )
                }
            }
            .shadow(color: selected ? accent.opacity(0.24) : .black.opacity(dark ? 0.24 : 0.06), radius: 8, y: 3)
            .opacity(receded ? (resource.isDefaultNetwork ? 0.32 : 0.45) : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Focus Attached Containers") { onSelect() }
            if resource.kind == .network {
                if let op = NativeOperation.named("network inspect") {
                    Button("Inspect Network…") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                }
                Button("Open Networks in Artifacts") { store.activeLens = .artifacts; store.artifactSection = .networks }
                if !resource.isDefaultNetwork, let op = NativeOperation.named("network delete") {
                    Divider()
                    Button("Delete Network…", role: .destructive) { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                }
            } else if resource.kind == .volume {
                if let op = NativeOperation.named("volume inspect") {
                    Button("Inspect Volume…") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                }
                Button("Open Volumes in Artifacts") { store.activeLens = .artifacts; store.artifactSection = .volumes }
                if let op = NativeOperation.named("volume delete") {
                    Divider()
                    Button("Delete Volume…", role: .destructive) { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                }
            } else if resource.detail.hasPrefix("/") {
                Button("Reveal in Finder") { store.reveal(resource.detail) }
                Button("Copy Host Path") { store.copy(resource.detail) }
            }
        }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(resource.accessibilityID)
    }
}

// MARK: - Matrix Tile

private struct MatrixContainerTile: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let isSelected: Bool
    let isSandbox: Bool
    let busy: Bool
    let onClick: () -> Void
    let onOpenTab: (BladeTab) -> Void
    let onDelete: () -> Void
    let batchTargets: [ContainerRow]
    @ViewState<Bool> private var hovering = false

    var body: some View {
        let jewel: Color = isSandbox ? .harborAgent : (container.running ? .harborLive : .harborSub.opacity(0.6))

        Button(action: onClick) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Circle().fill(jewel).frame(width: 7.5, height: 7.5)
                    Text(container.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        PortLinks(mappings: container.portMappings, limit: 1, running: container.running)
                        Button { container.running ? store.stop(container) : store.start(container) } label: {
                            Image(systemName: container.running ? "stop.fill" : "play.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(container.running ? Color.harborSub : Color.harborLive)
                                .frame(width: 22, height: 20)
                        }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    }
                }
                HStack(spacing: 6) {
                    Text(container.image)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(container.running ? "Running" : container.state.capitalized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(container.running ? jewel : Color.harborSub)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .opticalSlab(radius: 12, elevation: isSelected ? .lifted : .resting, accent: isSelected ? (isSandbox ? .harborAgent : .harbor) : nil)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if batchTargets.count > 1 {
                let stopped = batchTargets.filter { !$0.running && !store.isBusy($0.id) }
                let running = batchTargets.filter { $0.running && !store.isBusy($0.id) }
                Button("Start \(stopped.count) Containers") { stopped.forEach { store.start($0) } }.disabled(stopped.isEmpty)
                Button("Stop \(running.count) Containers") { running.forEach { store.stop($0) } }.disabled(running.isEmpty)
                Button("Restart \(running.count) Containers") { running.forEach { store.restart($0) } }.disabled(running.isEmpty)
                Divider()
                Button("Delete \(batchTargets.count) Containers…", role: .destructive) { onDelete() }
            } else {
                ContainerContextMenuItems(container: container, isSandbox: isSandbox, onOpenTab: onOpenTab, onDelete: onDelete)
            }
        }
    }
}
