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

private enum OrbitFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case running = "Running"
    case sandboxes = "Sandboxes"
    var id: String { rawValue }
}

/// Primary spatial lens: living topology with six differentiated physical archetypes, four orthogonal optical wire
/// styles with shared-resource neighbor hints, and a docked floating Workbench blade.
struct OrbitView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<OrbitFilter> private var filter: OrbitFilter = .all
    @ViewState<String> private var search = ""
    @ViewState<Bool> private var bladeVisible = true

    private var filteredContainers: [ContainerRow] {
        store.containers.filter { c in
            let matchesSearch = search.isEmpty || (c.name + " " + c.image).localizedCaseInsensitiveContains(search)
            guard matchesSearch else { return false }
            switch filter {
            case .all: return true
            case .running: return c.running
            case .sandboxes: return SandboxLease.detect(for: c, markedAgentIDs: store.markedAgentIDs) != nil
            }
        }
    }

    private var graph: TopologyGraph {
        if filter == .all && search.isEmpty { return store.topology }
        var subnets: [String: String] = [:]
        if let raw = store.listing(["network", "list"]), let table = TextTable.parse(raw),
           let nameIdx = table.columns.firstIndex(where: { $0.contains("NAME") }),
           let subIdx = table.columns.firstIndex(where: { $0.contains("SUBNET") || $0.contains("CIDR") || $0.contains("ADDR") }) {
            for row in table.rows where row.indices.contains(nameIdx) && row.indices.contains(subIdx) {
                subnets[row[nameIdx]] = row[subIdx]
            }
        }
        return TopologyGraph.build(
            containers: filteredContainers,
            networkSubnets: subnets,
            markedAgentIDs: store.markedAgentIDs,
            takenOverIDs: store.takenOverIDs,
            snapshots: store.takeoverSnapshots
        )
    }

    private var effectiveTarget: String? {
        if let chosen = store.selectedOrbitTarget,
           graph.workload(id: chosen) != nil || graph.resource(id: chosen) != nil {
            return chosen
        }
        return graph.workloads.first(where: \.isSandbox)?.id ?? graph.workloads.first?.id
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
                        if store.containers.count > 3 || filter != .all || !search.isEmpty || store.containerError != nil || !bladeVisible {
                            orbitFilterBar
                        }
                        if currentGraph.workloads.isEmpty {
                            ContentUnavailableView("No Matching Containers", systemImage: "line.3.horizontal.decrease.circle",
                                                   description: Text("Clear the filter or launch a new workload with ⌘K."))
                                .opticalSlab(radius: 16, elevation: .resting)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            topologyCanvas(graph: currentGraph, focus: focus)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if bladeVisible {
                        WorkbenchBlade(
                            graph: currentGraph,
                            targetID: effectiveTarget,
                            onSelect: { store.selectedOrbitTarget = $0 },
                            onDelete: { container in
                                store.confirm(
                                    title: "Delete “\(container.name)”?",
                                    message: "The container's writable layer is removed. Images and named volumes are kept.",
                                    confirmTitle: container.running ? "Stop and Delete" : "Delete",
                                    destructive: true
                                ) { store.delete(container) }
                            },
                            onClose: { bladeVisible = false }
                        )
                        .frame(width: 344)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: bladeVisible)
                .animation(.easeOut(duration: 0.16), value: effectiveTarget)
            }
        }
        .onChange(of: store.selectedOrbitTarget) { _, newValue in
            if newValue != nil && !bladeVisible { bladeVisible = true }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in
            handleOrbitKey(press, graph: currentGraph)
        }
    }

    private var orbitFilterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(OrbitFilter.allCases) { item in
                    let on = filter == item
                    Button { filter = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(on ? Color.white.opacity(scheme == .dark ? 0.14 : 0.88) : .clear, in: .capsule)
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
                TextField("Filter topology…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .frame(width: 140)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.harborSub) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassEffect(.clear.interactive(), in: .capsule)

            Spacer()

            if let failure = store.containerError {
                Label("Not refreshed", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.harborTakeover)
                    .help(failure)
            }
            if !bladeVisible {
                Button { bladeVisible = true } label: {
                    Label("Workbench", systemImage: "sidebar.trailing")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .opticalHoverPill(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .glassEffect(.clear.interactive(), in: .capsule)
                .accessibilityIdentifier("orbit.showWorkbench")
            }
        }
    }

    private func topologyCanvas(graph: TopologyGraph, focus: TopologyGraph.FocusState) -> some View {
        ScrollView {
            HStack(alignment: .center, spacing: 26) {
                // Column 1: Ingress Port Connector Jacks
                if !graph.ingress.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ColumnSectionLabel("PORTS")
                        ForEach(graph.ingress) { port in
                            PortJackNode(
                                node: port,
                                focused: focus.primaryNodeIDs.contains(port.id),
                                receded: focus.targetID != nil && !focus.primaryNodeIDs.contains(port.id),
                                accent: portAccent(for: port, graph: graph)
                            ) {
                                store.selectedOrbitTarget = port.containerID
                                bladeVisible = true
                            }
                            .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [port.id: $0] }
                        }
                    }
                    .frame(width: 104)
                }

                // Column 2: Magnetic Workload Clusters (Local Containers, Agent Containment Bays)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(graph.clusters) { cluster in
                        clusterView(cluster, graph: graph, focus: focus)
                    }
                }
                .frame(minWidth: 260, maxWidth: 380)

                // Column 3: Topology Resources (Network Bus Spines, Stacked Volume Platters, Etched RO Mount Plates)
                if !graph.resources.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ColumnSectionLabel("TOPOLOGY")
                        ForEach(graph.resources) { resource in
                            resourceNodeView(resource, graph: graph, focus: focus)
                                .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [resource.id: $0] }
                        }
                    }
                    .frame(width: 148)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 420)
            .backgroundPreferenceValue(OrbitAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    OpticalWireCanvas(graph: graph, focus: focus, anchors: anchors, proxy: proxy, dark: scheme == .dark)
                }
                .allowsHitTesting(false)
            }
        }
        .scrollIndicators(.automatic)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit.canvas")
    }

    @ViewBuilder
    private func clusterView(_ cluster: TopologyGraph.WorkloadCluster, graph: TopologyGraph, focus: TopologyGraph.FocusState) -> some View {
        let anyTakenOver = cluster.nodes.contains(where: \.isTakenOver)
        if cluster.group.isSandbox {
            let timedLease = anyTakenOver ? nil : cluster.nodes.compactMap(\.lease).first(where: { $0.expiresAt != nil })
            let lease = timedLease ?? cluster.nodes.first?.lease
            ContainmentBay(title: cluster.group.title, takenOver: anyTakenOver, lease: lease) {
                ForEach(cluster.nodes) { node in
                    workloadSlab(node, index: workloadIndex(node, in: graph), focus: focus)
                }
            }
        } else {
            WorkloadPlinth(title: cluster.group.title, badge: cluster.group.badge) {
                ForEach(cluster.nodes) { node in
                    workloadSlab(node, index: workloadIndex(node, in: graph), focus: focus)
                }
            }
        }
    }

    private func workloadSlab(_ node: TopologyGraph.WorkloadNode, index: Int?, focus: TopologyGraph.FocusState) -> some View {
        let isSelected = focus.targetID == node.id
        let isPrimary = focus.primaryNodeIDs.contains(node.id)
        let isNeighbor = focus.neighborNodeIDs.contains(node.id)
        let elevation: OpticalElevation = isSelected ? .lifted : ((focus.targetID == nil || isPrimary || isNeighbor) ? .resting : .recessed)

        return ComputeSlabNode(
            node: node,
            elevation: elevation,
            isSelected: isSelected,
            isNeighborHint: isNeighbor && !isPrimary,
            busy: store.isBusy(node.id),
            keyHint: index.map { String($0 + 1) },
            showHints: store.showKeyHints
        ) {
            store.selectedOrbitTarget = node.id
            bladeVisible = true
        }
        .anchorPreference(key: OrbitAnchorKey.self, value: .bounds) { [node.id: $0] }
    }

    @ViewBuilder
    private func resourceNodeView(_ resource: TopologyGraph.ResourceNode, graph: TopologyGraph, focus: TopologyGraph.FocusState) -> some View {
        let isSelected = focus.targetID == resource.id
        let isPrimary = focus.primaryNodeIDs.contains(resource.id)
        let receded = focus.targetID != nil && !isPrimary
        let firstNetID = graph.resources.first(where: { $0.kind == .network })?.id
        let firstVolID = graph.resources.first(where: { $0.kind == .volume })?.id
        let hint: String? = switch resource.kind {
        case .network where resource.id == firstNetID: "N"
        case .volume where resource.id == firstVolID: "V"
        default: nil
        }

        switch resource.kind {
        case .network:
            NetworkBusNode(resource: resource, selected: isSelected, receded: receded, keyHint: hint, showHints: store.showKeyHints) {
                store.selectedOrbitTarget = resource.id
                bladeVisible = true
            }
        case .volume:
            VolumeStackNode(resource: resource, selected: isSelected, receded: receded, keyHint: hint, showHints: store.showKeyHints) {
                store.selectedOrbitTarget = resource.id
                bladeVisible = true
            }
        case .readOnlyMount:
            ReadOnlyMountNode(resource: resource, selected: isSelected, receded: receded) {
                store.selectedOrbitTarget = resource.id
                bladeVisible = true
            }
        case .writableMount:
            VolumeStackNode(resource: resource, selected: isSelected, receded: receded, keyHint: nil, showHints: false, isBindMount: true) {
                store.selectedOrbitTarget = resource.id
                bladeVisible = true
            }
        }
    }

    private func workloadIndex(_ node: TopologyGraph.WorkloadNode, in graph: TopologyGraph) -> Int? {
        guard let idx = graph.workloads.firstIndex(where: { $0.id == node.id }), idx < 9 else { return nil }
        return idx
    }

    private func portAccent(for port: TopologyGraph.IngressNode, graph: TopologyGraph) -> Color {
        guard let w = graph.workload(id: port.containerID) else { return .harborLive }
        if w.isTakenOver { return .harborTakeover }
        if w.isSandbox { return .harborAgent }
        return port.running ? .harborLive : .harborSub
    }

    /// Deterministic keyboard navigation matching the visible Key Hints (`1`–`9`, `N`, `V`, `G`, `S`, `T`, `K`, `C`).
    private func handleOrbitKey(_ press: KeyPress, graph: TopologyGraph) -> KeyPress.Result {
        guard press.modifiers.isEmpty,
              !store.commandDeckOpen,
              store.sheet == nil,
              !store.activityExpanded,
              store.confirmation == nil else { return .ignored }
        if let firstResponder = NSApp.keyWindow?.firstResponder, firstResponder is NSText { return .ignored }
        let ch = press.characters.lowercased()
        if let num = Int(ch), (1...9).contains(num), num <= graph.workloads.count {
            store.selectedOrbitTarget = graph.workloads[num - 1].id
            bladeVisible = true
            return .handled
        }
        switch ch {
        case "n":
            let nets = graph.resources.filter { $0.kind == .network }
            guard !nets.isEmpty else { break }
            if let current = store.selectedOrbitTarget, let idx = nets.firstIndex(where: { $0.id == current }) {
                store.selectedOrbitTarget = nets[(idx + 1) % nets.count].id
            } else {
                store.selectedOrbitTarget = nets[0].id
            }
            bladeVisible = true
            return .handled
        case "v":
            let vols = graph.resources.filter { $0.kind == .volume }
            guard !vols.isEmpty else { break }
            if let current = store.selectedOrbitTarget, let idx = vols.firstIndex(where: { $0.id == current }) {
                store.selectedOrbitTarget = vols[(idx + 1) % vols.count].id
            } else {
                store.selectedOrbitTarget = vols[0].id
            }
            bladeVisible = true
            return .handled
        case "g":
            if let id = effectiveTarget, let node = graph.workload(id: id) {
                if node.isTakenOver { store.releaseTakeover(node.container) }
                else { store.takeOver(node.container) }
                return .handled
            }
        case "s":
            if let id = effectiveTarget, let node = graph.workload(id: id), !store.isBusy(id) {
                node.container.running ? store.stop(node.container) : store.start(node.container)
                return .handled
            }
        case "t":
            if let id = effectiveTarget, let node = graph.workload(id: id), node.container.running {
                store.openShell(node.container)
                return .handled
            }
        case "k":
            if let id = effectiveTarget, let node = graph.workload(id: id), !store.isBusy(id) {
                store.present(.commit(node.container))
                return .handled
            }
        case "c":
            store.copyAgentContext(for: effectiveTarget)
            return .handled
        default:
            break
        }
        return .ignored
    }

    private var emptyOrbit: some View {
        VStack(spacing: 18) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.harborSub)
            VStack(spacing: 6) {
                Text("Orbit Space Ready").font(.system(size: 18, weight: .semibold))
                Text("Run a container or let an agent spawn a sandbox. Live ports, networks, volumes and mounts connect here automatically.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.harborSub)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                Button("Run Container") { store.present(.run(RunOptions())) }
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
                    .accessibilityIdentifier("orbit.empty.run")
                Button("Open Command Deck (⌘K)") { store.openCommandDeck() }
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

// MARK: - Four Orthogonal Optical Wire Renderer

private struct OpticalWireCanvas: View {
    let graph: TopologyGraph
    let focus: TopologyGraph.FocusState
    let anchors: [String: Anchor<CGRect>]
    let proxy: GeometryProxy
    let dark: Bool

    var body: some View {
        Canvas { context, _ in
            // Draw dim unfocused edges first, then secondary shared-resource neighbor hints, then primary focused wires on top.
            let ordered = graph.edges.sorted { a, b in
                edgePriority(a) < edgePriority(b)
            }
            for edge in ordered {
                guard let aAnchor = anchors[edge.fromID], let bAnchor = anchors[edge.toID] else { continue }
                let rectA = proxy[aAnchor]
                let rectB = proxy[bAnchor]
                let start = CGPoint(x: rectA.maxX, y: rectA.midY)
                let end = CGPoint(x: rectB.minX, y: rectB.midY)
                let dx = max(24, (end.x - start.x) * 0.5)

                var path = Path()
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: start.x + dx, y: start.y), control2: CGPoint(x: end.x - dx, y: end.y))

                let isPrimary = focus.targetID == nil || focus.primaryEdgeIDs.contains(edge.id)
                let isNeighbor = focus.neighborEdgeIDs.contains(edge.id)

                if !isPrimary && !isNeighbor {
                    let idle = dark ? Color(hex: 0xD2E0FF).opacity(0.14) : Color(hex: 0x26345C).opacity(0.14)
                    context.stroke(path, with: .color(idle), style: strokeStyle(for: edge.kind, emphasized: false))
                    continue
                }

                let wireColor = color(for: edge, isNeighbor: isNeighbor)
                let style = strokeStyle(for: edge.kind, emphasized: isPrimary && !isNeighbor)
                context.stroke(path, with: .color(wireColor.opacity(isNeighbor ? 0.48 : 0.90)), style: style)

                // Terminal geometry encodes connection semantics:
                // - volumeRW: solid filled discs (stateful write dependency)
                // - mountRO: hollow stroked rings (read-only borrow)
                // - ingress: directional chevron/dot on destination
                // - network: crisp socket dot on bus spine
                let dotOpacity = isNeighbor ? 0.55 : 1.0
                switch edge.kind {
                case .volumeRW:
                    fillDot(at: start, radius: 3.0, color: wireColor.opacity(dotOpacity), in: &context)
                    fillDot(at: end, radius: 3.2, color: wireColor.opacity(dotOpacity), in: &context)
                case .mountRO:
                    strokeRing(at: start, radius: 3.0, color: wireColor.opacity(dotOpacity), in: &context)
                    strokeRing(at: end, radius: 3.0, color: wireColor.opacity(dotOpacity), in: &context)
                case .ingress:
                    fillDot(at: start, radius: 2.4, color: wireColor.opacity(dotOpacity), in: &context)
                    drawArrowhead(at: end, color: wireColor.opacity(dotOpacity), in: &context)
                case .network:
                    fillDot(at: start, radius: 2.3, color: wireColor.opacity(dotOpacity), in: &context)
                    fillDot(at: end, radius: 2.8, color: Color.harborBus.opacity(dotOpacity), in: &context)
                }
            }
        }
    }

    private func edgePriority(_ edge: TopologyGraph.Edge) -> Int {
        if focus.primaryEdgeIDs.contains(edge.id) { return 2 }
        if focus.neighborEdgeIDs.contains(edge.id) { return 1 }
        return 0
    }

    private func strokeStyle(for kind: TopologyGraph.WireKind, emphasized: Bool) -> StrokeStyle {
        switch kind {
        case .ingress:
            return StrokeStyle(lineWidth: emphasized ? 1.55 : 1.1, lineCap: .round)
        case .network:
            return StrokeStyle(lineWidth: emphasized ? 1.65 : 1.15, lineCap: .round)
        case .volumeRW:
            return StrokeStyle(lineWidth: emphasized ? 2.25 : 1.35, lineCap: .round)
        case .mountRO:
            return StrokeStyle(lineWidth: emphasized ? 1.45 : 1.05, lineCap: .round, dash: [4, 4])
        }
    }

    private func color(for edge: TopologyGraph.Edge, isNeighbor: Bool) -> Color {
        if let owner = graph.workload(id: edge.containerID) {
            if owner.isTakenOver { return .harborTakeover }
            if owner.isSandbox { return .harborAgent }
        }
        if edge.kind == .network && !isNeighbor { return .harborBus }
        return dark ? Color(hex: 0xE6EEFF) : Color(hex: 0x1E2A4E)
    }

    private func fillDot(at point: CGPoint, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color))
    }

    private func strokeRing(at point: CGPoint, radius: CGFloat, color: Color, in context: inout GraphicsContext) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(dark ? Color(hex: 0x0C101A) : Color(hex: 0xE6EDF7)))
        context.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.4)
    }

    private func drawArrowhead(at point: CGPoint, color: Color, in context: inout GraphicsContext) {
        var arrow = Path()
        arrow.move(to: CGPoint(x: point.x - 5.5, y: point.y - 3.2))
        arrow.addLine(to: point)
        arrow.addLine(to: CGPoint(x: point.x - 5.5, y: point.y + 3.2))
        context.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }
}

// MARK: - Six Distinct Physical Entity Archetypes

private struct ColumnSectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(.system(size: 9, weight: .bold))
            .tracking(1.1)
            .foregroundStyle(Color.harborSub.opacity(0.75))
            .padding(.leading, 4)
    }
}

/// Archetype 1: Optical Port Connector Jack (pill endpoint with glowing socket ring).
private struct PortJackNode: View {
    let node: TopologyGraph.IngressNode
    let focused: Bool
    let receded: Bool
    let accent: Color
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    Text(node.label)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if let url = node.port.url, node.running {
                Button { NSWorkspace.shared.open(url) } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.harborSub)
                        .frame(width: 18, height: 18)
                        .opticalHoverPill(cornerRadius: 999)
                }
                .buttonStyle(.plain)
                .help("Open \(url.absoluteString)")
            }

            Button(action: onSelect) {
                Circle()
                    .fill(focused ? accent : .clear)
                    .frame(width: 7, height: 7)
                    .overlay { Circle().strokeBorder(focused ? accent : Color.harborSub.opacity(0.6), lineWidth: 1.4) }
                    .shadow(color: focused ? accent.opacity(0.7) : .clear, radius: 4)
                    .frame(width: 12, height: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 11).padding(.trailing, 8)
        .frame(height: 32)
        .background(
            Capsule()
                .fill(scheme == .dark ? Color(hex: 0x161A26).opacity(focused ? 0.85 : (hovering ? 0.74 : 0.62))
                                      : Color.white.opacity(focused ? 0.90 : (hovering ? 0.82 : 0.66)))
        )
        .overlay {
            Capsule().strokeBorder(
                focused ? accent.opacity(0.72) : Color.white.opacity(scheme == .dark ? (hovering ? 0.36 : 0.22) : (hovering ? 1.0 : 0.9)),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        }
        .opacity(receded ? 0.45 : 1)
        .contentShape(.capsule)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(node.accessibilityID)
        .accessibilityLabel("Port \(node.port.hostPort) to \(node.port.containerPort)")
    }
}

/// Live 1-second TTL ticker used only when an agent sandbox has an active countdown lease.
private struct LiveLeaseText: View {
    let lease: SandboxLease?
    let prefix: String
    let fallback: String
    init(lease: SandboxLease?, prefix: String = "", fallback: String) {
        self.lease = lease
        self.prefix = prefix
        self.fallback = fallback
    }
    var body: some View {
        if let lease, lease.expiresAt != nil, !lease.takenOver {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(prefix + lease.remainingLabel(at: ctx.date))
            }
        } else {
            Text(prefix + (lease?.remainingLabel() ?? fallback))
        }
    }
}

/// Live 1-second TTL depletion gauge bar for agent sandboxes.
private struct LiveLeaseGauge: View {
    let lease: SandboxLease
    var body: some View {
        if lease.expiresAt != nil && !lease.takenOver {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                bar(fraction: lease.fractionRemaining(at: ctx.date) ?? 0)
            }
        } else if let fraction = lease.fractionRemaining() {
            bar(fraction: fraction)
        }
    }
    private func bar(fraction: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(lease.takenOver ? Color.harborTakeover : Color.harborAgent)
                    .frame(width: max(4, geo.size.width * fraction))
            }
        }
        .frame(height: 2.5)
        .padding(.top, 2)
    }
}

/// Archetype 2A: Architectural Recessed Plinth for local container workloads.
private struct WorkloadPlinth<Content: View>: View {
    let title: String
    let badge: String
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
                Spacer()
                Text(badge)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.white.opacity(dark ? 0.08 : 0.55), in: .capsule)
            }
            .padding(.horizontal, 2)
            content
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(dark ? Color(hex: 0x0E121C).opacity(0.42) : Color.white.opacity(0.32))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(dark ? Color.white.opacity(0.11) : Color(hex: 0x1E2A4E).opacity(0.10), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Archetype 3: Bracketed Optical Containment Bay for Agent Sandboxes (reticle corners + dashed/locked perimeter).
private struct ContainmentBay<Content: View>: View {
    let title: String
    let takenOver: Bool
    let lease: SandboxLease?
    @ViewBuilder var content: Content

    var body: some View {
        let accent: Color = takenOver ? .harborTakeover : .harborAgent
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
                Spacer()
                Group {
                    if takenOver {
                        Text("HUMAN LOCK")
                    } else {
                        LiveLeaseText(lease: lease, fallback: "SANDBOX")
                    }
                }
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(accent.opacity(0.16), in: .capsule)
                .overlay { Capsule().strokeBorder(accent.opacity(0.38), lineWidth: 0.8) }
            }
            .padding(.horizontal, 2)
            content
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(accent.opacity(0.055))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(accent.opacity(takenOver ? 0.55 : 0.36),
                              style: StrokeStyle(lineWidth: 1.1, dash: takenOver ? [] : [5, 4]))
                .allowsHitTesting(false)
        }
        .overlay {
            BayReticleCorners(color: accent).allowsHitTesting(false)
        }
    }
}

/// Precision corner calibration ticks drawn around an Agent Containment Bay.
private struct BayReticleCorners: View {
    let color: Color
    var body: some View {
        Canvas { context, size in
            let len: CGFloat = 8
            var path = Path()
            // Top-left
            path.move(to: CGPoint(x: 1, y: len)); path.addLine(to: CGPoint(x: 1, y: 1)); path.addLine(to: CGPoint(x: len, y: 1))
            // Top-right
            path.move(to: CGPoint(x: size.width - len, y: 1)); path.addLine(to: CGPoint(x: size.width - 1, y: 1)); path.addLine(to: CGPoint(x: size.width - 1, y: len))
            // Bottom-left
            path.move(to: CGPoint(x: 1, y: size.height - len)); path.addLine(to: CGPoint(x: 1, y: size.height - 1)); path.addLine(to: CGPoint(x: len, y: size.height - 1))
            // Bottom-right
            path.move(to: CGPoint(x: size.width - len, y: size.height - 1)); path.addLine(to: CGPoint(x: size.width - 1, y: size.height - 1)); path.addLine(to: CGPoint(x: size.width - 1, y: size.height - len))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Archetype 2B: Thick Sculptural 3D Compute Glass Monolith representing one container.
private struct ComputeSlabNode: View {
    let node: TopologyGraph.WorkloadNode
    let elevation: OpticalElevation
    let isSelected: Bool
    let isNeighborHint: Bool
    let busy: Bool
    let keyHint: String?
    let showHints: Bool
    let onSelect: () -> Void
    @ViewState<Bool> private var hovering = false

    private var accentColor: Color? {
        if node.isTakenOver { return .harborTakeover }
        if node.isSandbox { return .harborAgent }
        if isNeighborHint { return .harborBus }
        return nil
    }

    private var jewelColor: Color {
        if node.isTakenOver { return .harborTakeover }
        if node.isSandbox { return .harborAgent }
        return node.container.running ? .harborLive : .harborSub.opacity(0.6)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(jewelColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: node.container.running ? jewelColor.opacity(0.75) : .clear, radius: 4)
                    Text(node.container.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else if isNeighborHint {
                        Text("SHARED")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.harborBus)
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Color.harborBus.opacity(0.14), in: .capsule)
                    } else {
                        Text(node.container.state.uppercased())
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(node.container.running ? jewelColor : Color.harborSub)
                    }
                }
                HStack(spacing: 8) {
                    Text(node.container.image)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let lease = node.lease {
                        LiveLeaseText(lease: lease, fallback: "AGENT")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(node.isTakenOver ? Color.harborTakeover : Color.harborAgent)
                    } else {
                        Text(node.container.status)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                            .lineLimit(1)
                    }
                }
                // Live TTL depletion gauge bar on Agent Sandboxes.
                if let lease = node.lease, lease.fractionRemaining() != nil {
                    LiveLeaseGauge(lease: lease)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .opticalSlab(radius: 11, elevation: elevation, accent: isSelected || node.isSandbox || isNeighborHint ? accentColor : nil)
            .overlay {
                if hovering && !isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.42), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showHints, let keyHint {
                    KeyHintBadge(key: keyHint).offset(x: 5, y: -6)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(node.accessibilityID)
        .accessibilityLabel("\(node.container.name), \(node.container.state), \(node.isSandbox ? "agent sandbox" : "container")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Archetype 4: Network Optical Bus Rail (cyan routing spine, visually distinct from compute slabs).
private struct NetworkBusNode: View {
    let resource: TopologyGraph.ResourceNode
    let selected: Bool
    let receded: Bool
    let keyHint: String?
    let showHints: Bool
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false

    var body: some View {
        let dark = scheme == .dark
        let shape = UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 5, bottomTrailingRadius: 12, topTrailingRadius: 12, style: .continuous)
        Button(action: onSelect) {
            HStack(spacing: 0) {
                Rectangle().fill(Color.harborBus).frame(width: 3.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NET BUS")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.harborBus)
                    Text(resource.name)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                    if !resource.detail.isEmpty {
                        Text(resource.detail)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                Spacer(minLength: 0)
            }
            .background(
                LinearGradient(
                    colors: [Color.harborBus.opacity(dark ? 0.16 : 0.12),
                             dark ? Color(hex: 0x161A26).opacity(hovering ? 0.84 : 0.72) : Color.white.opacity(hovering ? 0.88 : 0.75)],
                    startPoint: .leading, endPoint: .trailing
                ),
                in: shape
            )
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.harborBus.opacity(selected ? 0.85 : (hovering ? 0.62 : 0.35)), lineWidth: selected ? 1.4 : 1)
            }
            .opacity(receded ? 0.48 : 1)
            .offset(y: selected ? -3 : 0)
            .overlay(alignment: .topTrailing) {
                if showHints, let keyHint {
                    KeyHintBadge(key: keyHint).offset(x: 5, y: -6)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(resource.accessibilityID)
        .accessibilityLabel("Network \(resource.name), \(resource.attachedContainerIDs.count) containers")
    }
}

/// Archetype 5: Stacked Glass Storage Platters (3-tier disk silhouette for persistent Volumes).
private struct VolumeStackNode: View {
    let resource: TopologyGraph.ResourceNode
    let selected: Bool
    let receded: Bool
    let keyHint: String?
    let showHints: Bool
    var isBindMount: Bool = false
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(isBindMount ? "RW MOUNT" : "VOLUME")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.harborSub)
                    Spacer()
                    Text("\(resource.attachedContainerIDs.count) ref\(resource.attachedContainerIDs.count == 1 ? "" : "s")")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                }
                Text(resource.name)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.harborInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(dark ? 0.10 : 0.4))
                        Capsule().fill(Color.harborDisk).frame(width: geo.size.width * 0.46)
                    }
                }
                .frame(height: 3)
                .padding(.top, 2)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(dark ? Color(hex: 0x1A1F2E).opacity(hovering ? 0.92 : 0.84) : Color.white.opacity(hovering ? 0.92 : 0.82), in: shape)
            .overlay {
                shape.strokeBorder(selected ? Color.harborDisk : Color.white.opacity(dark ? (hovering ? 0.45 : 0.25) : (hovering ? 1.0 : 0.92)), lineWidth: selected ? 1.4 : 1)
            }
            // Two physical stacked platter plates visible beneath the top plate.
            .background {
                ZStack {
                    shape.fill(dark ? Color(hex: 0x121622) : Color(hex: 0xDDE5F2))
                        .overlay { shape.strokeBorder(Color.white.opacity(dark ? 0.20 : 0.7), lineWidth: 0.8) }
                        .padding(.horizontal, 5)
                        .offset(y: 7)
                    shape.fill(dark ? Color(hex: 0x161B29) : Color(hex: 0xE7EDF8))
                        .overlay { shape.strokeBorder(Color.white.opacity(dark ? 0.28 : 0.85), lineWidth: 0.8) }
                        .padding(.horizontal, 2.5)
                        .offset(y: 3.5)
                }
                .allowsHitTesting(false)
            }
            .padding(.bottom, 7)
            .opacity(receded ? 0.48 : 1)
            .offset(y: selected ? -3 : 0)
            .overlay(alignment: .topTrailing) {
                if showHints, let keyHint {
                    KeyHintBadge(key: keyHint).offset(x: 5, y: -6)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(resource.accessibilityID)
        .accessibilityLabel("Volume \(resource.name), \(resource.attachedContainerIDs.count) references")
    }
}

/// Archetype 6: Flat Dashed Etched Glass Plate (low-Z immutable read-only mount).
private struct ReadOnlyMountNode: View {
    let resource: TopologyGraph.ResourceNode
    let selected: Bool
    let receded: Bool
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme
    @ViewState<Bool> private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("MOUNT")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.7)
                        .foregroundStyle(Color.harborSub.opacity(0.8))
                    Spacer()
                    Text("RO")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.harborSub.opacity(0.35), lineWidth: 0.8) }
                }
                Text(resource.name)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Color.white.opacity(scheme == .dark ? (hovering ? 0.08 : 0.03) : (hovering ? 0.56 : 0.36)), in: shape)
            .overlay {
                shape.strokeBorder(
                    selected ? Color.harborInk.opacity(0.6) : Color.harborSub.opacity(hovering ? 0.56 : 0.32),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
            .opacity(receded ? 0.42 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
        .accessibilityIdentifier(resource.accessibilityID)
        .accessibilityLabel("Read-only mount \(resource.name)")
    }
}

// MARK: - Docked Floating Optical Workbench Blade

private enum BladeTab: String, CaseIterable, Identifiable {
    case logs = "Logs"
    case files = "Files"
    case stats = "Stats"
    case inspect = "Inspect"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .logs: "text.alignleft"
        case .files: "folder"
        case .stats: "waveform.path.ecg"
        case .inspect: "curlybraces"
        }
    }
}

private struct WorkbenchBlade: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let graph: TopologyGraph
    let targetID: String?
    let onSelect: (String) -> Void
    let onDelete: (ContainerRow) -> Void
    let onClose: () -> Void
    @ViewState<BladeTab> private var tab: BladeTab = .logs
    @ViewState<String> private var latestLogSnapshot = ""
    @ViewState<Bool> private var copiedContext = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let id = targetID, let node = graph.workload(id: id) {
                containerBlade(node)
            } else if let id = targetID, let resource = graph.resource(id: id) {
                resourceBlade(resource)
            } else {
                ContentUnavailableView("Select a Node", systemImage: "scope",
                                       description: Text("Pick any container, port, network or volume in Orbit to inspect live logs, files and dependencies."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .opticalSlab(radius: 16, elevation: .lifted)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit.workbench")
    }

    @ViewBuilder
    private func containerBlade(_ node: TopologyGraph.WorkloadNode) -> some View {
        let c = node.container
        let busy = store.isBusy(c.id)
        let jewel: Color = node.isTakenOver ? .harborTakeover : (node.isSandbox ? .harborAgent : (c.running ? .harborLive : .harborSub))

        // Header: status badge is read-only, while actions sit inside an explicit bordered menu button.
        HStack(spacing: 8) {
            Circle().fill(jewel).frame(width: 7.5, height: 7.5)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(c.name).font(.system(size: 13.5, weight: .bold)).lineLimit(1).textSelection(.enabled)
                    Text(node.isTakenOver ? "LOCKED" : (node.isSandbox ? "SANDBOX" : "HUMAN"))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(jewel)
                        .padding(.horizontal, 5.5).padding(.vertical, 2)
                        .background(jewel.opacity(0.14), in: .capsule)
                }
                Text(subtitle(for: node)).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.harborSub).lineLimit(1)
            }
            Spacer(minLength: 4)
            Menu {
                Button(node.isSandbox ? "Unmark Agent Sandbox" : "Mark as Agent Sandbox") { store.toggleAgentMark(c) }
                if c.running { Button("Restart Container") { store.restart(c) }.disabled(busy) }
                Button("Commit to Image…") { store.present(.commit(c)) }.disabled(busy)
                Button("Export Filesystem…") { store.export(c) }.disabled(busy)
                Divider()
                Button("Delete Container…", role: .destructive) { onDelete(c) }.disabled(busy)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 22)
            }
            .menuStyle(.button)
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .menuIndicator(.hidden)
            .help("More container actions")
            .accessibilityIdentifier("workbench.more.\(c.name)")

            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .help("Hide workbench")
            .accessibilityIdentifier("workbench.close")
        }
        .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 9)

        Divider().opacity(0.25)

        // Hero Sandbox Takeover Module
        if let lease = node.lease {
            takeoverBanner(container: c, lease: lease)
                .padding(.horizontal, 11).padding(.top, 9)
        }

        // Tactile, non-duplicate zero-hover action bar (Start/Stop, Exec, Snap, Copy Context)
        HStack(spacing: 6) {
            BladeActionButton(
                title: c.running ? "Stop" : "Start",
                systemImage: c.running ? "stop.fill" : "play.fill",
                key: "S",
                tone: c.running ? .neutral : .accent(.harborLive),
                showHint: store.showKeyHints,
                disabled: busy
            ) {
                c.running ? store.stop(c) : store.start(c)
            }
            .accessibilityIdentifier("action.toggle.\(c.name)")

            BladeActionButton(
                title: "Exec",
                systemImage: "terminal",
                key: "T",
                tone: .neutral,
                showHint: store.showKeyHints,
                disabled: !c.running || busy
            ) {
                store.openShell(c)
            }
            .accessibilityIdentifier("action.exec.\(c.name)")

            BladeActionButton(
                title: "Snap",
                systemImage: "camera.viewfinder",
                key: "K",
                tone: .neutral,
                showHint: store.showKeyHints,
                disabled: busy
            ) {
                store.present(.commit(c))
            }
            .accessibilityIdentifier("action.snapshot.\(c.name)")

            BladeActionButton(
                title: copiedContext ? "Copied" : "Copy",
                systemImage: copiedContext ? "checkmark" : "doc.on.doc",
                key: "C",
                tone: copiedContext ? .accent(.harborLive) : .accent(.harborAgent),
                showHint: store.showKeyHints,
                disabled: false
            ) {
                store.copyAgentContext(for: c.id, recentLogs: latestLogSnapshot)
                copiedContext = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copiedContext = false }
            }
            .help("Copy structured Agent context bundle (⌘⇧C)")
            .accessibilityIdentifier("action.context.\(c.name)")
        }
        .padding(.horizontal, 11).padding(.vertical, 9)

        Divider().opacity(0.22)

        // Tactile segmented pill tabs (Logs / Files / Stats / Inspect)
        HStack(spacing: 3) {
            ForEach(BladeTab.allCases) { item in
                let on = tab == item
                Button { tab = item } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 9.5, weight: .semibold))
                        Text(item.rawValue).font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(on ? Color.white.opacity(scheme == .dark ? 0.14 : 0.85) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        if on {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.24 : 0.95), lineWidth: 0.8)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opticalHoverPill(cornerRadius: 7, active: on)
                .accessibilityIdentifier("workbench.tab.\(item.rawValue.lowercased())")
            }
        }
        .padding(3)
        .background(Color.black.opacity(scheme == .dark ? 0.24 : 0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.top, 8)

        // Body
        Group {
            switch tab {
            case .logs:
                BladeLogsView(container: c, latestText: $latestLogSnapshot)
            case .files:
                ContainerFilesView(container: c)
            case .stats:
                ContainerStatsView(container: c)
            case .inspect:
                BladeInspectView(container: c, graph: graph, recentLogs: latestLogSnapshot)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func takeoverBanner(container: ContainerRow, lease: SandboxLease) -> some View {
        let taken = lease.takenOver
        let accent: Color = taken ? .harborTakeover : .harborAgent
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(taken ? "Human Takeover Active" : "Agent holds live lease")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                Group {
                    if taken {
                        Text(lease.snapshotReference.map { "TTL frozen · \($0)" } ?? "TTL frozen · ready for exec")
                    } else {
                        LiveLeaseText(lease: lease, prefix: "\(lease.displayOrigin) · ", fallback: "AGENT")
                    }
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(Color.harborSub)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if taken {
                Button {
                    store.releaseTakeover(container, recentLogs: latestLogSnapshot)
                } label: {
                    HStack(spacing: 4) {
                        if store.showKeyHints { KeyHintBadge(key: "G", inline: true) }
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 9.5, weight: .bold))
                        Text("Release")
                    }
                }
                .buttonStyle(OpticalButtonStyle(tone: .accent(.harborTakeover), compact: true))
                .help("Release sandbox lock and copy structured handoff context for the agent")
                .accessibilityIdentifier("action.release.\(container.name)")
            } else {
                Menu {
                    Button("Take Over (Freeze TTL)") { store.takeOver(container, createSnapshot: false) }
                    Button("Take Over + Commit Snapshot") { store.takeOver(container, createSnapshot: true) }
                } label: {
                    HStack(spacing: 4) {
                        if store.showKeyHints { KeyHintBadge(key: "G", inline: true) }
                        Image(systemName: "hand.raised.fill").font(.system(size: 9.5, weight: .bold))
                        Text("Take Over")
                    }
                } primaryAction: {
                    store.takeOver(container, createSnapshot: false)
                }
                .buttonStyle(OpticalButtonStyle(tone: .accent(.harborAgent), compact: true))
                .help("Take human ownership of this sandbox and freeze auto-cleanup TTL")
                .accessibilityIdentifier("action.takeover.\(container.name)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(accent.opacity(0.36), lineWidth: 1) }
    }

    /// Dedicated Resource Blast-Radius Blade when a network, volume or mount is focused in Orbit.
    @ViewBuilder
    private func resourceBlade(_ resource: TopologyGraph.ResourceNode) -> some View {
        let dependents = graph.dependents(ofResource: resource.id)
        let titleTag: String = switch resource.kind {
        case .network: "NETWORK BUS"
        case .volume: "VOLUME"
        case .readOnlyMount: "READ-ONLY MOUNT"
        case .writableMount: "WRITABLE MOUNT"
        }
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(titleTag).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(Color.harborSub)
                Text(resource.name).font(.system(size: 14, weight: .bold, design: .monospaced)).lineLimit(1)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 20, height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .help("Hide workbench")
            .accessibilityIdentifier("workbench.close")
        }
        .padding(.horizontal, 13).padding(.top, 12).padding(.bottom, 9)

        Divider().opacity(0.25)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !resource.detail.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Path / Subnet").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.harborSub)
                        Text(resource.detail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.black.opacity(scheme == .dark ? 0.24 : 0.04), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Blast Radius · \(dependents.count) Attached Container\(dependents.count == 1 ? "" : "s")")
                        .font(.system(size: 11, weight: .semibold))
                    ForEach(dependents) { dep in
                        let edge = graph.edges.first { $0.containerID == dep.id && $0.toID == resource.id }
                        Button { onSelect(dep.id) } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(dep.isSandbox ? Color.harborAgent : (dep.container.running ? Color.harborLive : Color.harborSub))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dep.container.name).font(.system(size: 11.5, weight: .semibold))
                                    if let label = edge?.label, !label.isEmpty {
                                        Text(label).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(Color.harborSub)
                                    }
                                }
                                Spacer()
                                Text(edge?.kind == .mountRO ? "RO" : (edge?.kind == .volumeRW ? "RW" : "NET"))
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(edge?.kind == .volumeRW ? Color.harborTakeover : Color.harborSub)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.white.opacity(scheme == .dark ? 0.08 : 0.6), in: .capsule)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color.white.opacity(scheme == .dark ? 0.05 : 0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .opticalHoverPill(cornerRadius: 9)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    if resource.kind == .network, let op = NativeOperation.named("network inspect") {
                        Button("Inspect Network") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                            .buttonStyle(MiniButtonStyle())
                    } else if resource.kind == .volume, let op = NativeOperation.named("volume inspect") {
                        Button("Inspect Volume") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                            .buttonStyle(MiniButtonStyle())
                    }
                    Button("Copy Topology JSON") { store.copyAgentContext(for: nil) }
                        .buttonStyle(MiniButtonStyle())
                }
            }
            .padding(12)
        }
    }

    private func subtitle(for node: TopologyGraph.WorkloadNode) -> String {
        let addr = node.container.details?.networks.first(where: { !$0.address.isEmpty })?.address ?? ""
        if let lease = node.lease {
            return addr.isEmpty ? lease.displayOrigin : "\(lease.agentName) · \(addr)"
        }
        return addr.isEmpty ? node.container.image : "\(node.container.image) · \(addr)"
    }
}

private struct BladeActionButton: View {
    let title: String
    let systemImage: String
    let key: String
    var tone: OpticalButtonStyle.Tone = .neutral
    let showHint: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if showHint { KeyHintBadge(key: key, inline: true) }
                Image(systemName: systemImage).font(.system(size: 9.5, weight: .semibold))
                Text(title).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(OpticalButtonStyle(tone: tone, compact: true))
        .disabled(disabled)
    }
}

/// Streaming logs + inline quick exec command bar inside the Workbench blade.
private struct BladeLogsView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let container: ContainerRow
    @Binding var latestText: String
    @ViewState<Bool> private var follow = false
    @ViewState<String> private var text = ""
    @ViewState<UUID> private var source = UUID()
    @ViewState<Int> private var reloads = 0
    @ViewState<String> private var inlineCommand = ""
    @ViewState<Bool> private var execRunning = false
    @ViewState<Bool> private var copiedLogs = false

    private struct Request: Hashable { let id: String; let follow: Bool; let reloads: Int }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Toggle("Follow", isOn: $follow).toggleStyle(.switch).controlSize(.mini)
                Spacer()
                Button { reloads += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .help("Reload logs")
                Button {
                    store.copy(text)
                    copiedLogs = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copiedLogs = false }
                } label: {
                    Image(systemName: copiedLogs ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copiedLogs ? Color.harborLive : Color.harborInk)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                .help("Copy logs")
            }

            OutputPanel(text: text, source: source, placeholder: "No log output.")
                .accessibilityIdentifier("workbench.logs.output")

            // Inline one-shot exec command input (argv split via ArgumentTokenizer, zero shell evaluation).
            HStack(spacing: 6) {
                Text("harbor ❯")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.harborLive)
                TextField("exec command (e.g. ls -la /app)", text: $inlineCommand)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .disabled(!container.running || execRunning)
                    .onSubmit(runInlineExec)
                if execRunning {
                    ProgressView().controlSize(.mini)
                }
                Button { store.openShell(container) } label: {
                    Image(systemName: "apple.terminal")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.harborSub)
                        .frame(width: 22, height: 20)
                        .opticalHoverPill(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .disabled(!container.running)
                .help("Open interactive shell in Terminal")
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.black.opacity(scheme == .dark ? 0.34 : 0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(scheme == .dark ? 0.12 : 0.6), lineWidth: 0.8) }
        }
        .task(id: Request(id: container.id, follow: follow, reloads: reloads)) { await load() }
    }

    private func runInlineExec() {
        let trimmed = inlineCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, container.running, !execRunning else { return }
        let parts: [String]
        do {
            parts = try ArgumentTokenizer.split(trimmed)
        } catch {
            text += "\n❯ \(trimmed)\n\(error.localizedDescription)\n"
            latestText = text
            return
        }
        guard !parts.isEmpty else { return }
        inlineCommand = ""
        let targetID = container.id
        let cmd = store.config.nativeCommand(["exec", targetID] + parts)
        execRunning = true
        Task {
            defer { execRunning = false }
            text += "\n❯ \(trimmed)\n"
            do {
                let result = try await Runner.run(cmd, timeout: 30)
                guard container.id == targetID else { return }
                text += result.combined + (result.combined.hasSuffix("\n") ? "" : "\n")
            } catch {
                guard container.id == targetID else { return }
                text += error.localizedDescription + "\n"
            }
            latestText = text
        }
    }

    private static let kept = 1_000_000
    private func load() async {
        text = ""; latestText = ""; source = UUID()
        let (chunks, sink) = AsyncStream.makeStream(of: String.self)
        let reader = Task {
            for await chunk in chunks {
                text += chunk
                if text.utf16.count > Self.kept { text = "[Earlier lines dropped]\n" + String(text.suffix(Self.kept / 2)) }
                latestText = text
            }
        }
        let command = store.config.nativeCommand(["logs", "-n", "300"] + (follow ? ["--follow"] : []) + [container.id])
        let limit: UInt64 = follow ? 256 * 1_048_576 : Runner.outputLimit
        do { _ = try await Runner.run(command, timeout: follow ? 86_400 : 30, outputLimit: limit) { sink.yield($0) } }
        catch { if !Task.isCancelled { sink.yield("\n" + error.localizedDescription + "\n") } }
        sink.finish(); await reader.value
    }
}

/// Structured Agent Context + raw `container inspect` JSON toggle.
private struct BladeInspectView: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let graph: TopologyGraph
    let recentLogs: String
    @ViewState<Bool> private var showRawInspect = false
    @ViewState<String> private var rawJSON = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Format", selection: $showRawInspect) {
                    Text("Agent Bundle").tag(false)
                    Text("Raw Inspect").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                Spacer()
                Button("Copy") {
                    store.copy(showRawInspect ? rawJSON : graph.agentContextJSON(for: container.id, recentLogs: recentLogs))
                }
                .buttonStyle(MiniButtonStyle())
            }
            let content = showRawInspect ? rawJSON : graph.agentContextJSON(for: container.id, recentLogs: recentLogs)
            OutputPanel(text: content, source: "\(container.id)-\(showRawInspect)", followsEnd: false, placeholder: "Loading…")
        }
        .task(id: "\(container.id)-\(showRawInspect)") {
            guard showRawInspect else { return }
            rawJSON = ""
            do { rawJSON = JSONText.pretty(try await store.read(["inspect", container.id])) }
            catch { rawJSON = error.localizedDescription }
        }
    }
}
