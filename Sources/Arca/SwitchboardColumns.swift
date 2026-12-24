import SwiftUI
import AppKit
import ArcaCore

// MARK: - Three-Column Fluid Switchboard Body + Non-Overlapping Toast

struct SwitchboardColumnsView: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let availableWidth: CGFloat

    private let railWidth: CGFloat = 38
    private let columnGutter: CGFloat = 16
    private let outerPadding: CGFloat = 12

    var body: some View {
        let widths = store.columnLayout.widths(
            totalWidth: Double(availableWidth),
            railWidth: Double(railWidth),
            columnGutter: Double(columnGutter),
            outerPadding: Double(outerPadding)
        )
        ZStack(alignment: .bottomTrailing) {
            HStack(spacing: columnGutter) {
                if store.containersCollapsed {
                    CollapsedColumnRail(
                        column: .containers,
                        label: "01 · Containers (\(store.userContainers.count))",
                        expandSymbol: "chevron.right.2",
                        hasFault: store.containers.contains { store.containerIssueText($0) != nil }
                    )
                        .frame(width: railWidth)
                } else {
                    NetworksContainersColumn()
                        .frame(width: widths.containers)
                }

                if store.storageCollapsed {
                    CollapsedColumnRail(
                        column: .storage,
                        label: "02 · Volumes & Images",
                        expandSymbol: "chevron.right.2",
                        hasFault: false
                    )
                        .frame(width: railWidth)
                } else {
                    VolumesImagesColumn()
                        .frame(width: widths.storage)
                }

                if store.clustersCollapsed {
                    CollapsedColumnRail(
                        column: .clusters,
                        label: "03 · Clusters & VMs",
                        expandSymbol: "chevron.left.2",
                        hasFault: store.clusters.contains { $0.state == .degraded }
                    )
                        .frame(width: railWidth)
                } else {
                    ClustersMachinesColumn()
                        .frame(width: widths.clusters)
                }
            }
            .padding(.horizontal, outerPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.sbCanvas)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0), value: store.containersCollapsed)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0), value: store.storageCollapsed)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0), value: store.clustersCollapsed)

            SwitchboardToastOverlay()
        }
    }
}

/// Isolated toast overlay so showing or clearing a toast never re-evaluates the three columns;
/// animation stays on `SwitchboardShellContent` at the original window-content scope.
private struct SwitchboardToastOverlay: View {
    @Environment(Store.self) private var store

    var body: some View {
        // Toast lives inside the columns container, structurally above the Trace bar / Deck.
        if let toast = store.toastMessage {
            GlassEffectContainer {
                HStack(spacing: 8) {
                    Circle().fill(Color.sbAccent).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(toast)
                        .font(SBFont.button)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                    Button {
                        store.clearToast()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.sbInk2)
                            .padding(.horizontal, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss status message")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .sbGlassSurface(in: Capsule(), tint: .sbAccentSoft, fallbackFill: .sbSurface, fallbackStroke: .sbAccentLine)
            }
            .shadow(color: Color.sbShadow, radius: 14, y: 6)
            .padding(.trailing, 14).padding(.bottom, 10)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .accessibilityIdentifier("switchboard.toast")
        }
    }
}

// MARK: - Collapsed 38 pt Vertical Rail

private struct CollapsedColumnRail: View {
    @Environment(Store.self) private var store
    let column: SwitchboardColumn
    let label: String
    let expandSymbol: String
    let hasFault: Bool

    var body: some View {
        VStack(spacing: 12) {
            Button { store.toggleColumn(column) } label: {
                Image(systemName: expandSymbol)
                    .font(.system(size: 10, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
            }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .help("Expand \(label)")
                .accessibilityLabel(hasFault ? "Expand \(label), has active fault" : "Expand \(label)")

            SBSectionHeader(label)
                .fixedSize()
                .rotationEffect(.degrees(-90))
                .frame(width: 22, height: 180)

            if hasFault {
                SBStatusGlyph(status: .bad, size: 9)
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sbGlassSurface(
            in: ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true),
            interactive: true,
            fallbackFill: .sbWell,
            fallbackStroke: .sbHairline
        )
        .sbRowTap(cornerRadius: 10) { store.toggleColumn(column) }
        .padding(.vertical, 6)
    }
}

// MARK: - Shared Column Header & Visual Highlight Helpers

private struct ColumnHeaderBar<LeadingExtra: View>: View {
    @Environment(Store.self) private var store
    let column: SwitchboardColumn
    let title: String
    let meta: String
    var shortMeta: String? = nil
    let collapseHelp: String
    @ViewBuilder var leadingExtra: () -> LeadingExtra

    var body: some View {
        HStack(spacing: 8) {
            SBSectionHeader(title)
                .fixedSize()
                .help(meta.isEmpty ? "" : meta)
                .accessibilityValue(meta)

            leadingExtra()

            if !meta.isEmpty {
                ViewThatFits(in: .horizontal) {
                    metaText(meta)
                    if let shortMeta, !shortMeta.isEmpty, shortMeta != meta {
                        metaText(shortMeta)
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .contentShape(.rect)
                .help(meta)
                .accessibilityHidden(true)
            } else {
                Spacer(minLength: 4)
            }

            Button { store.toggleColumn(column) } label: {
                Image(systemName: column == .clusters ? "chevron.right.2" : "chevron.left.2")
                    .font(.system(size: 9.5, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
            }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .fixedSize()
                .help(collapseHelp)
                .accessibilityLabel(collapseHelp)
        }
        .frame(height: 34)
        .background(Color.sbCanvas)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.sbHairline).frame(height: 1)
        }
    }

    private func metaText(_ text: String) -> some View {
        Text(text)
            .font(SBFont.secondary.monospacedDigit())
            .foregroundStyle(Color.sbInk2)
            .contentTransition(.numericText())
            .sbAnimation(value: text)
            .lineLimit(1)
            .fixedSize()
    }
}

private func compactImageDisplayName(_ image: ImageRow) -> String {
    let parts = ImageReference.displayParts(image.reference, digest: image.digest)
    return parts.isDigestBadge ? parts.name : "\(parts.name):\(parts.badge)"
}

private func containerStatusKind(_ container: ContainerRow, engineRunning: Bool) -> SBStatusKind {
    guard engineRunning else { return .idle }
    if SwitchboardFault.containerCauseText(state: container.state) != nil { return .bad }
    return container.running ? .ok : .idle
}

private func clusterStatusKind(_ cluster: ClusterRecord, engineRunning: Bool) -> SBStatusKind {
    guard engineRunning else { return .idle }
    switch cluster.state {
    case .running: return .ok
    case .degraded: return .warn
    case .stopped: return .idle
    }
}

// MARK: - Column 01: Networks & Containers

private struct NetworksContainersColumn: View {
    @Environment(Store.self) private var store

    var body: some View {
        let upCount = store.runningContainersCount
        let totalCount = store.userContainers.count
        let portsCount = store.userContainers.filter { !$0.portMappings.isEmpty }.count

        VStack(spacing: 0) {
            ColumnHeaderBar(
                column: .containers,
                title: "01 · Networks & Containers",
                meta: "\(upCount)/\(totalCount) running",
                shortMeta: "\(upCount)/\(totalCount)",
                collapseHelp: "Collapse Networks & Containers"
            ) {
                SBSegmentedGroup {
                    SBSegmentButton(label: "All \(totalCount)", active: store.containerFilter == .all) { store.containerFilter = .all }
                    SBSegmentButton(label: "Up \(upCount)", active: store.containerFilter == .up) { store.containerFilter = .up }
                    SBSegmentButton(label: "Issues", active: store.containerFilter == .issues) { store.containerFilter = .issues }
                    SBSegmentButton(label: "Ports \(portsCount)", active: store.containerFilter == .ports) { store.containerFilter = .ports }
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // Compose stacks first: their services and networks show here instead of in the network groups.
                    ForEach(visibleStacks) { stack in
                        StackRailSection(stack: stack, filter: store.containerFilter)
                    }

                    ForEach(visibleNetworks) { net in
                        NetworkRailSection(network: net)
                    }

                    if let builder = visibleBuilder {
                        BuilderRow(container: builder)
                    }

                    HStack(spacing: 8) {
                        Button("+ Run container") { store.openCreate(mode: .run) }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        Button("+ New network") { store.present(.createNetwork) }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        Button("+ Compose file") { store.chooseComposeFile() }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .help("Show a compose file as a stack; Up runs arca up -d")
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 8)
                .sbAnimation(value: store.foldedNetworks)
                .sbAnimation(value: store.foldedStacks)
            }
            .scrollIndicators(.automatic)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
        .accessibilityIdentifier("switchboard.col1")
    }

    private var visibleNetworks: [NetworkRecord] {
        let all = store.plainNetworks
        if store.containerFilter == .all { return all }
        let filtered = all.filter { !filteredContainers(on: $0.name).isEmpty }
        // Keep the groups when nothing matches anywhere, so the column never goes blank.
        return filtered.isEmpty && visibleStacks.isEmpty && visibleBuilder == nil ? all : filtered
    }

    private var visibleStacks: [ComposeStack] {
        let all = store.engine.isRunning ? store.composeStacks : []
        if store.containerFilter == .all { return all }
        return all.filter { stack in stack.containers.contains { store.containerMatches($0, filter: store.containerFilter) } }
    }

    /// The builder has one line under the networks. The filters are about the user's containers, so it leaves with them
    /// unless it has an issue to show.
    private var visibleBuilder: ContainerRow? {
        guard store.engine.isRunning, let builder = store.builderContainer else { return nil }
        let shown = store.containerFilter == .all || (store.containerFilter == .issues && matchesFilter(builder))
        return shown ? builder : nil
    }

    private func filteredContainers(on networkName: String) -> [ContainerRow] {
        store.plainContainers(on: networkName).filter { matchesFilter($0) }
    }

    private func matchesFilter(_ c: ContainerRow) -> Bool {
        store.containerMatches(c, filter: store.containerFilter)
    }
}

/// The BuildKit container on one quiet line. Selecting it opens its logs, stats and the rest in the Deck.
private struct BuilderRow: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.container(container.id)
        let vis = store.visualContext.rowState(
            for: id,
            searchableFields: [container.name, container.image, container.state, "builder", "ctr"],
            labels: container.details?.labels ?? [:]
        )
        let issue = store.containerIssueText(container)
        let busy = store.isBusy(container.id) || store.isBusy("builder")
        let note = issue ?? (container.running ? "builder" : "builder · \(container.state.lowercased())")

        HStack(spacing: 6) {
            Button { store.focus(id) } label: {
                HStack(spacing: 6) {
                    // The icon's frame is 14 pt wide; with 2 pt less, the light and the name line up with the container rows.
                    SBIcon(kind: .builder, size: 12, color: vis.highlight.glyphInk).padding(.trailing, -2)
                    SBStatusGlyph(status: containerStatusKind(container, engineRunning: store.engine.isRunning), size: 8.5)
                    Text(container.name)
                        .font(SBFont.rowName)
                        .foregroundStyle(vis.isSelected ? vis.highlight.nameInk : Color.sbInk2)
                        .lineLimit(1)
                    Text(note)
                        .font(SBFont.secondary)
                        .foregroundStyle(issue == nil ? Color.sbInk2 : Color.sbBad)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($rowFocused)
            .focusEffectDisabled()

            if let relation = vis.relation { SBRelationTag(text: relation) }
            if container.running, let metric = store.liveMetrics[container.id] {
                Text(metric.compactLabel)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .fixedSize()
            }
            let showsActions = hovering || rowFocused || actionFocus != nil || vis.isSelected || busy
            // Like a faulted container row, a faulted builder keeps its Logs at rest.
            if showsActions || issue != nil {
                Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .focused($actionFocus, equals: 1)
            }
            if showsActions {
                Button(busy ? "…" : (container.running ? "Stop" : "Start")) {
                    container.running ? store.stop(container) : store.start(container)
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 2)
                .accessibilityLabel(busy ? "Working" : "\(container.running ? "Stop" : "Start") \(container.name)")
                .disabled(busy)
            }
        }
        .frame(minHeight: 22)
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 2)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .help("Runs container build and starts by itself when a build needs it. Not counted among your containers.")
        .contextMenu {
            Button(container.running ? "Stop" : "Start") {
                container.running ? store.stop(container) : store.start(container)
            }
            .disabled(busy)
            Divider()
            Button("Logs + Exec") { store.focus(id, subTab: .logsExec, forceTrace: true) }
            Button("Overview") { store.focus(id, subTab: .overview, forceTrace: true) }
            Button("Stats") { store.focus(id, subTab: .stats, forceTrace: true) }.disabled(!container.running)
            Button("Inspect JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            Divider()
            Button("Delete…", role: .destructive) { store.confirmDelete(container) }.disabled(busy)
        }
        .accessibilityIdentifier("col1.builder")
    }
}

private struct NetworkRailSection: View {
    @Environment(Store.self) private var store
    let network: NetworkRecord

    var body: some View {
        let allMembers = store.plainContainers(on: network.name)
        let members = allMembers.filter(matchesFilter)
        let upInNet = allMembers.filter(\.running).count
        let folded = store.foldedNetworks.contains(network.name)

        let visCtx = store.visualContext
        let netVis = visCtx.networkState(name: network.name, memberContainerIDs: members.map(\.id))

        let railColor: Color = netVis.isTraced ? .sbAccent : .sbRail
        let summaryText = "\(upInNet)/\(allMembers.count) up"
        let ipPoolText = network.ipPoolLabel(used: store.ipv4Leases(on: network))
        let liveNetRate = store.networkLiveRate(for: network.name)
        let rateChipText = NetworkTrafficAggregator.headerRateChip(rxBytesPerSec: liveNetRate.rx, txBytesPerSec: liveNetRate.tx)
        let rateChipHelp = "Live traffic: ↓\(StatsHistory.formatRate(liveNetRate.rx)) ↑\(StatsHistory.formatRate(liveNetRate.tx))"
        let netBusy = !network.isBuiltin && store.isBusy("network " + network.name)
        let engineRunning = store.engine.isRunning
        let imageMetaByID = store.containerImageMeta
        let liveMetrics = store.liveMetrics

        VStack(alignment: .leading, spacing: 4) {
            NetworkHeaderRow(
                network: network,
                folded: folded,
                visualState: netVis,
                summaryText: summaryText,
                ipPoolText: ipPoolText,
                rateChipText: rateChipText,
                rateChipHelp: rateChipHelp,
                busy: netBusy
            )

            if !folded {
                if members.isEmpty {
                    Text(allMembers.isEmpty ? "No containers on \(network.name)" : "No containers match the current filter")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .padding(.leading, 22).padding(.vertical, 4)
                } else {
                    VStack(spacing: 4) {
                        ForEach(members, id: \.id) { ctr in
                            let id = SwitchboardResourceID.container(ctr.id)
                            let netAddress = ctr.details?.networks.first { $0.name == network.name }?.address ?? ""
                            let vis = visCtx.rowState(
                                for: id,
                                searchableFields: [ctr.name, ctr.image, ctr.state, ctr.ports, network.name, netAddress, "ctr"],
                                labels: ctr.details?.labels ?? [:]
                            )
                            let meta = imageMetaByID[ctr.id]
                            ContainerRowCard(
                                container: ctr,
                                networkName: network.name,
                                visualState: vis,
                                statusKind: containerStatusKind(ctr, engineRunning: engineRunning),
                                metric: ctr.running ? liveMetrics[ctr.id] : nil,
                                imageShortName: meta?.shortName ?? "",
                                matchingImageRef: meta?.matchingReference,
                                busy: store.isBusy(ctr.id)
                            )
                        }
                    }
                    .padding(.leading, 18)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(railColor)
                            .frame(width: 1)
                            .padding(.leading, 11)
                            .padding(.vertical, 4)
                    }
                }
            }
        }
        .sbDim(netVis.opacity)
    }

    private func matchesFilter(_ c: ContainerRow) -> Bool {
        store.containerMatches(c, filter: store.containerFilter)
    }
}

/// Isolated network header row taking only Equatable inputs so selection changes between containers on the same network
/// do not re-evaluate `ViewThatFits` when the network's own header state is unchanged.
private struct NetworkHeaderRow: View {
    @Environment(Store.self) private var store
    let network: NetworkRecord
    let folded: Bool
    let visualState: SwitchboardNetworkVisualState
    let summaryText: String
    let ipPoolText: String?
    let rateChipText: String?
    let rateChipHelp: String
    let busy: Bool
    @FocusState private var headerFocused: Bool

    var body: some View {
        let netID = SwitchboardResourceID.network(network.name)
        let netTraced = visualState.isTraced
        let netSelected = visualState.isSelected
        let labelColor: Color = netTraced ? .sbAccent : .sbInk
        let headerBg: Color = netTraced ? .sbAccentSoft : (netSelected ? .sbSelected : .clear)

        // Clean network header line (no dashed box or kind tag)
        HStack(spacing: 6) {
            Button {
                store.toggleNetworkFold(network.name)
            } label: {
                Image(systemName: folded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 10)
            }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .fixedSize()
            .help(folded ? "Expand \(network.name) network" : "Collapse \(network.name) network")
            .accessibilityLabel(folded ? "Expand \(network.name) network" : "Collapse \(network.name) network")

            Button {
                store.selectNetwork(network.name)
            } label: {
                ViewThatFits(in: .horizontal) {
                    if let rateChipText {
                        networkHeaderContent(
                            netTraced: netTraced,
                            labelColor: labelColor,
                            summaryText: summaryText,
                            ipPoolText: ipPoolText,
                            rateChipText: rateChipText,
                            rateChipHelp: rateChipHelp,
                            allowNameTruncation: false
                        )
                    }
                    networkHeaderContent(
                        netTraced: netTraced,
                        labelColor: labelColor,
                        summaryText: summaryText,
                        ipPoolText: ipPoolText,
                        rateChipText: nil,
                        rateChipHelp: nil,
                        allowNameTruncation: false
                    )
                    networkHeaderContent(
                        netTraced: netTraced,
                        labelColor: labelColor,
                        summaryText: summaryText,
                        ipPoolText: nil,
                        rateChipText: nil,
                        rateChipHelp: nil,
                        allowNameTruncation: true
                    )
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($headerFocused)
            .focusEffectDisabled()
            .accessibilityHint("Opens network overview and toggles trace")

            Button("+ Run") {
                store.openCreate(mode: .run, network: network.name)
            }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .fixedSize()
            .help("Run container on \(network.name) network")
        }
        .padding(.horizontal, 2)
        .frame(minHeight: 24)
        .background(headerBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .sbFocusRing(headerFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .sbRowTap { store.selectNetwork(network.name) }
        .contextMenu {
            Button("Overview") { store.focus(netID, subTab: .overview, forceTrace: true) }
            Button("Trace network") { store.traceNetwork(network.name) }
            Button("Inspect network") { store.focus(netID, subTab: .inspect, forceTrace: true) }
            Button("Run container on \(network.name)") { store.openCreate(mode: .run, network: network.name) }
            Divider()
            Button("Create network…") { store.present(.createNetwork) }
            if !network.isBuiltin {
                Button("Delete network…", role: .destructive) {
                    store.confirmDeleteNetwork(network)
                }
                .disabled(busy)
            }
        }
    }

    @ViewBuilder
    private func networkHeaderContent(
        netTraced: Bool,
        labelColor: Color,
        summaryText: String,
        ipPoolText: String?,
        rateChipText: String?,
        rateChipHelp: String?,
        allowNameTruncation: Bool
    ) -> some View {
        HStack(spacing: 6) {
            SBIcon(kind: .network, size: 12, color: netTraced ? .sbAccent : .sbInk2)
            if allowNameTruncation {
                Text(network.name)
                    .font(SBFont.rowName)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(3)
            } else {
                Text(network.name)
                    .font(SBFont.rowName)
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(3)
            }
            if !network.subnet.isEmpty {
                Text(network.subnet)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            if let ipPoolText {
                Text("·")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .accessibilityHidden(true)
                Text(ipPoolText)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            Spacer(minLength: 8)
            if let rateChipText {
                Text(rateChipText)
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Color.sbControlFill, in: Capsule())
                    .fixedSize()
                    .layoutPriority(1)
                    .help(rateChipHelp ?? rateChipText)
            }
            Text(summaryText)
                .font(SBFont.secondary.monospacedDigit())
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(2)
        }
    }
}

private struct ContainerRowCard: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let networkName: String
    let visualState: SwitchboardRowVisualState
    let statusKind: SBStatusKind
    let metric: ContainerMetricSample?
    let imageShortName: String
    let matchingImageRef: String?
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.container(container.id)
        let faultCause = SwitchboardFault.containerCauseText(state: container.state)
        let bad = faultCause != nil
        let netInfo = container.details?.networks.first { $0.name == networkName }
        let (stateOrIP, isMonoIP): (String, Bool) = {
            if let faultCause { return (faultCause, false) }
            if container.running {
                if let addr = netInfo?.address, !addr.isEmpty {
                    let hostOnly = addr.split(separator: "/").first ?? Substring(addr)
                    let short = hostOnly.split(separator: ".").last.map { ".\($0)" } ?? String(hostOnly)
                    return (short, true)
                }
                return ("", false)
            }
            return (container.state.lowercased(), false)
        }()
        let metricText: String = {
            // A faulted row already shows its state in place of the address, so the metric keeps the resources.
            if let metric, container.running { return metric.compactLabel }
            let parts = container.status.components(separatedBy: " · ")
            return parts.prefix(2).joined(separator: " · ")
        }()
        let firstPort = container.portMappings.first(where: { $0.url != nil })
        let mounts = (container.details?.mounts ?? []).filter { $0.kind == "volume" && !$0.source.isEmpty }
        let dnsAlias = netInfo?.aliases.first ?? ""
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected
        let metaItems = buildMetaItems(mounts: mounts, imgShort: imageShortName, matchingImageRef: matchingImageRef, dnsAlias: dnsAlias, containerID: id)

        VStack(alignment: .leading, spacing: 4) {
            // Line 1: Status glyph + SF Pro 13 pt medium name + IP/state + sparkline + metrics + actions
            HStack(spacing: 6) {
                Button {
                    store.focus(id)
                } label: {
                    HStack(spacing: 6) {
                        SBStatusGlyph(status: statusKind, size: 8.5)
                        Text(container.name)
                            .font(SBFont.rowName)
                            .foregroundStyle(vis.highlight.nameInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !stateOrIP.isEmpty {
                            Text(stateOrIP)
                                .font(isMonoIP ? SBFont.monoSmall : (bad ? SBFont.secondaryMedium : SBFont.secondary))
                                .foregroundStyle(bad ? Color.sbBad : Color.sbInk2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($rowFocused)
                .focusEffectDisabled()

                if container.running, let hist = metric?.history, hist.count >= 2 {
                    SBSparkline(points: hist, color: .sbOk)
                }

                if !metricText.isEmpty {
                    Text(metricText)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .fixedSize()
                }

                // Secondary actions appear ONLY on hover, keyboard focus, or selection.
                if showSecondary {
                    HStack(spacing: 4) {
                        if bad {
                            Button("Inspect") { store.focus(id, subTab: .inspect, forceTrace: true) }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .focused($actionFocus, equals: 1)
                            Button(busy ? "…" : "Start") { store.start(container) }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .focused($actionFocus, equals: 2)
                                .accessibilityLabel(busy ? "Working" : "Start \(container.name)")
                                .disabled(busy)
                        } else {
                            Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .focused($actionFocus, equals: 3)
                            if container.running {
                                Button("Shell") { store.openShell(container) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                    .focused($actionFocus, equals: 4)
                                if firstPort != nil {
                                    Button("Stop") { store.stop(container) }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                        .focused($actionFocus, equals: 5)
                                        .disabled(busy)
                                }
                            }
                        }
                    }
                    .fixedSize()
                }

                // Exactly ONE primary action per row by state: Start, Stop, Logs (faulted), or outlined accent port plug.
                primaryActionButton(bad: bad, busy: busy, firstPort: firstPort, id: id, resting: !showSecondary && !busy)
            }
            .frame(minHeight: 22)

            // Line 2: Quiet borderless secondary-grey metadata (priority) with trace relation on the right when tracing.
            if vis.relation != nil || !metaItems.isEmpty {
                HStack(spacing: 5) {
                    if !metaItems.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(Array(metaItems.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Text("·")
                                        .font(SBFont.monoSmall)
                                        .foregroundStyle(Color.sbInk2)
                                        .accessibilityHidden(true)
                                }
                                SBInlineMetaLink(text: item.label, truncation: item.truncation, isLink: vis.isSelected, action: item.action)
                            }
                        }
                        .layoutPriority(1)
                    }
                    Spacer(minLength: 6)
                    if let rel = vis.relation {
                        SBRelationTag(text: rel)
                            .layoutPriority(2)
                    }
                }
                .frame(minHeight: 16)
                .padding(.leading, 14.5)
            }
        }
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 6)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .contextMenu {
            if container.running {
                Button("Stop") { store.stop(container) }.disabled(busy)
                Button("Restart") { store.restart(container) }.disabled(busy)
                Button("Open shell in Terminal") { store.openShell(container) }
            } else {
                Button("Start") { store.start(container) }.disabled(busy)
            }
            Divider()
            Button("Logs + Exec") { store.focus(id, subTab: .logsExec, forceTrace: true) }
            Button("Overview") { store.focus(id, subTab: .overview, forceTrace: true) }
            Button("Stats") { store.focus(id, subTab: .stats, forceTrace: true) }.disabled(!container.running)
            Button("Files") { store.focus(id, subTab: .files, forceTrace: true) }.disabled(!container.running)
            Button("Inspect JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            ForEach(container.portMappings.compactMap(\.url), id: \.self) { url in
                Button("Open \(url.host() ?? "localhost"):\(String(url.port ?? 0))") { store.openPort(url, for: id) }
            }
            Divider()
            Button("Commit to image…") { store.present(.commit(container)) }.disabled(busy)
            Button("Export filesystem…") { store.export(container) }.disabled(busy)
            Button("Copy context JSON") { store.copyAgentContext(for: container.id) }
            Button("Copy ID") { store.copy(container.id) }
            Divider()
            Button("Delete…", role: .destructive) {
                store.confirmDelete(container)
            }.disabled(busy)
        }
        .accessibilityIdentifier("col1.ctr.\(container.name)")
    }

    private struct InlineMetaItem: Identifiable {
        let id: String
        let label: String
        var truncation: Text.TruncationMode = .tail
        let action: () -> Void
    }

    private func buildMetaItems(
        mounts: [ContainerDetails.Mount],
        imgShort: String,
        matchingImageRef: String?,
        dnsAlias: String,
        containerID: SwitchboardResourceID
    ) -> [InlineMetaItem] {
        var items: [InlineMetaItem] = []
        for m in mounts.prefix(2) {
            items.append(InlineMetaItem(
                id: "vol:\(m.source):\(m.destination)",
                label: "\(m.source) \(m.readOnly ? "ro" : "rw")",
                action: { store.focus(.volume(m.source), forceTrace: true) }
            ))
        }
        if !imgShort.isEmpty {
            items.append(InlineMetaItem(
                id: "img:\(imgShort)",
                label: imgShort,
                truncation: .middle,
                action: {
                    if let matchingImageRef {
                        store.focus(.image(matchingImageRef), forceTrace: true)
                    } else {
                        store.focus(containerID, subTab: .overview, rememberSubTab: false, forceTrace: true)
                    }
                }
            ))
        }
        if !dnsAlias.isEmpty {
            items.append(InlineMetaItem(
                id: "dns:\(dnsAlias)",
                label: dnsAlias,
                action: { store.focus(.dns, forceTrace: true) }
            ))
        }
        return items
    }

    @ViewBuilder
    private func primaryActionButton(bad: Bool, busy: Bool, firstPort: PortMapping?, id: SwitchboardResourceID, resting: Bool) -> some View {
        // At rest a healthy row shows only its blue port plug; grey actions wait for hover, focus, or selection
        // (the context menu always has them), so the columns read as names and state, not a wall of buttons.
        // A faulted row keeps its neutral Logs at rest (as on the design canvas): the fault is the one thing
        // worth acting on right away. A busy row keeps its "…" so a job started from the menu stays visible.
        if bad {
            Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 6)
        } else if container.running, let port = firstPort, let url = port.url {
            Button(":\(String(port.hostPort)) ↗") { store.openPort(url, for: id) }
                .buttonStyle(SBButtonStyle(tone: .plug, compact: true))
                .help("Open \(url.absoluteString)")
        } else if resting {
            EmptyView()
        } else if container.running {
            Button(busy ? "…" : "Stop") { store.stop(container) }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 7)
                .accessibilityLabel(busy ? "Working" : "Stop \(container.name)")
                .disabled(busy)
        } else {
            Button(busy ? "…" : "Start") { store.start(container) }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 8)
                .accessibilityLabel(busy ? "Working" : "Start \(container.name)")
                .disabled(busy)
        }
    }
}

// MARK: - Column 03: Clusters & Linux Machines

private struct ClustersMachinesColumn: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            let shortClusterMeta: String = store.totalClusterNodes > 0 || store.machines.isEmpty
                ? "\(store.runningClusterNodes)/\(store.totalClusterNodes) k8s"
                : "\(store.runningMachinesCount)/\(store.machines.count) VM"
            ColumnHeaderBar(
                column: .clusters,
                title: "03 · Clusters & VMs",
                meta: "\(store.runningClusterNodes)/\(store.totalClusterNodes) k8s · \(store.runningMachinesCount)/\(store.machines.count) VM",
                shortMeta: shortClusterMeta,
                collapseHelp: "Collapse Clusters & VMs"
            ) {
                EmptyView()
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // Section 1: Kubernetes Clusters
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            SBSectionHeader("Kubernetes Clusters")
                            Spacer(minLength: 4)
                            if !store.clusters.isEmpty {
                                Button("+ Cluster") { store.present(.createCluster) }
                                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                                    .disabled(!store.engine.isRunning)
                            }
                        }
                        .padding(.horizontal, 2)

                        if store.clusters.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    SBIcon(kind: .cluster, size: 12, color: .sbInk2)
                                    Text("No Kubernetes clusters")
                                        .font(SBFont.rowName)
                                        .foregroundStyle(Color.sbInk)
                                    Spacer()
                                }
                                Text("Create a local cluster via Apple Container's experimental cluster plugin.")
                                    .font(SBFont.secondary)
                                    .foregroundStyle(Color.sbInk2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Create cluster") { store.present(.createCluster) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                    .disabled(!store.engine.isRunning)
                            }
                            .padding(10)
                            .background(Color.sbWell, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true))
                            .containerShape(.rect(cornerRadius: 8))
                        } else {
                            ClustersSectionList(clusters: store.clusters)
                        }
                    }

                    Rectangle().fill(Color.sbHairline).frame(height: 1)

                    // Section 2: Linux Machines
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            SBSectionHeader("Linux Machines")
                            Spacer(minLength: 4)
                            Text("\(store.runningMachinesCount)/\(store.machines.count) running")
                                .font(SBFont.secondary.monospacedDigit())
                                .foregroundStyle(Color.sbInk2)
                                .lineLimit(1)
                            if !store.machines.isEmpty, let op = NativeOperation.named("machine create") {
                                Button("+ VM") { store.present(.operation(NativeRequest(op))) }
                                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                                    .disabled(!store.engine.isRunning)
                            }
                        }
                        .padding(.horizontal, 2)

                        if store.machines.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    SBIcon(kind: .machine, size: 12, color: .sbInk2)
                                    Text("No Linux machines")
                                        .font(SBFont.rowName)
                                        .foregroundStyle(Color.sbInk)
                                    Spacer()
                                }
                                Text("Standalone Linux VMs created with container machine.")
                                    .font(SBFont.secondary)
                                    .foregroundStyle(Color.sbInk2)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let op = NativeOperation.named("machine create") {
                                    Button("Create machine") { store.present(.operation(NativeRequest(op))) }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                        .disabled(!store.engine.isRunning)
                                }
                            }
                            .padding(10)
                            .background(Color.sbWell, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true))
                            .containerShape(.rect(cornerRadius: 8))
                        } else {
                            MachinesSectionList(machines: store.machines)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollIndicators(.automatic)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
        .accessibilityIdentifier("switchboard.col3")
    }
}

private struct ClustersSectionList: View {
    @Environment(Store.self) private var store
    let clusters: [ClusterRecord]

    var body: some View {
        let visCtx = store.visualContext
        let engineRunning = store.engine.isRunning
        let nodeSpecs = store.clusterNodeSpecs
        VStack(alignment: .leading, spacing: 12) {
            ForEach(clusters) { cluster in
                let id = SwitchboardResourceID.cluster(cluster.name)
                let clusterVis = visCtx.rowState(
                    for: id,
                    searchableFields: [cluster.name, cluster.kubernetesVersion, cluster.stateText, "clu", "k8s"]
                )
                let clusterTraced = clusterVis.highlight == .tracedOrigin || clusterVis.highlight == .traced
                VStack(alignment: .leading, spacing: 4) {
                    ClusterHeaderRow(
                        cluster: cluster,
                        visualState: clusterVis,
                        statusKind: clusterStatusKind(cluster, engineRunning: engineRunning),
                        busy: store.isBusy("cluster " + cluster.name)
                    )

                    // Nodes as plain rows under a thin 1 pt secondary left rail (matching networks)
                    VStack(spacing: 4) {
                        ForEach(cluster.nodes, id: \.id) { node in
                            let nodeID = SwitchboardResourceID.clusterNode(cluster: cluster.name, node: node.name)
                            let nodeVis = visCtx.rowState(
                                for: nodeID,
                                searchableFields: [node.name, cluster.name, node.roleText, node.state, "node"]
                            )
                            let nodeStatus: SBStatusKind = engineRunning ? (node.running ? .ok : .bad) : .idle
                            ClusterNodeRow(
                                clusterName: cluster.name,
                                node: node,
                                spec: nodeSpecs[node.name] ?? "",
                                statusKind: nodeStatus,
                                visualState: nodeVis
                            )
                        }
                    }
                    .padding(.leading, 20)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(clusterTraced ? Color.sbAccent : Color.sbRail)
                            .frame(width: 1)
                            .padding(.leading, 13)
                            .padding(.vertical, 4)
                    }

                    Text("Nodes support logs, stats, inspect & shell only")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .padding(.leading, 29)
                        .padding(.top, 2)
                }
            }
        }
    }
}

private struct ClusterHeaderRow: View {
    @Environment(Store.self) private var store
    let cluster: ClusterRecord
    let visualState: SwitchboardRowVisualState
    let statusKind: SBStatusKind
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.cluster(cluster.name)
        let degraded = cluster.state == .degraded
        let vis = visualState
        let stateColor: Color = cluster.state == .running ? .sbOk : (degraded ? .sbWarn : .sbInk2)

        // Cluster header block (no outer card box; degraded summary stays here)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    store.focus(id)
                } label: {
                    HStack(spacing: 6) {
                        SBStatusGlyph(status: statusKind, size: 8.5)
                        Text(cluster.name)
                            .font(SBFont.rowName)
                            .foregroundStyle(vis.highlight.nameInk)
                            .lineLimit(1)
                        if !cluster.kubernetesVersion.isEmpty {
                            Text(cluster.kubernetesVersion)
                                .font(SBFont.monoSmall)
                                .foregroundStyle(Color.sbInk2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($rowFocused)
                .focusEffectDisabled()

                if hovering || rowFocused || actionFocus != nil || vis.isSelected {
                    Button("Delete") {
                        store.confirmDeleteCluster(cluster.name)
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .focused($actionFocus, equals: 1)
                    .disabled(busy)

                    Button("Kubeconfig") { store.writeKubeconfig(cluster: cluster.name) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 2)
                        .disabled(busy)
                }
            }
            .frame(minHeight: 22)

            HStack(spacing: 0) {
                Text(cluster.stateText)
                    .font(degraded ? SBFont.secondaryMedium : SBFont.secondary)
                    .foregroundStyle(stateColor)
                    .lineLimit(1)
                    .fixedSize()
                if cluster.sharedImageStore {
                    Text(" · shared store")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 14.5)

            if let rel = vis.relation {
                SBRelationTag(text: rel)
                    .padding(.leading, 14.5)
            }
        }
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 5)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Write kubeconfig") { store.writeKubeconfig(cluster: cluster.name) }.disabled(busy)
            Button("Inspect cluster JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            Divider()
            Button("Delete cluster…", role: .destructive) {
                store.confirmDeleteCluster(cluster.name)
            }.disabled(busy)
        }
    }
}

private struct ClusterNodeRow: View {
    @Environment(Store.self) private var store
    let clusterName: String
    let node: ClusterRecord.Node
    let spec: String
    let statusKind: SBStatusKind
    let visualState: SwitchboardRowVisualState
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.clusterNode(cluster: clusterName, node: node.name)
        let faulted = !node.running
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected
        let address = node.addresses.first ?? ""
        let numericMeta = [spec, address].filter { !$0.isEmpty }.joined(separator: " · ")
        // Nodes sit under their cluster header, so workers drop the repeated `<cluster>-` prefix (`worker-1`);
        // full name and role stay in the tooltip, trace bar, and every command.
        let shortName = ClusterRecord.shortNodeName(node.name, in: clusterName)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    store.focus(id)
                } label: {
                    HStack(spacing: 6) {
                        SBStatusGlyph(status: statusKind, size: 8.5)
                        Text(shortName)
                            .font(SBFont.rowName)
                            .foregroundStyle(vis.highlight.nameInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                            .help("\(node.name) (\(node.roleText))")
                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($rowFocused)
                .focusEffectDisabled()

                if showSecondary && node.running {
                    Button("Shell") { store.openNodeShell(node.name) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 1)
                }
                // A stopped node keeps its neutral Logs at rest; a healthy node shows it on hover, focus, or selection.
                if showSecondary || faulted {
                    Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 2)
                }
            }
            .frame(minHeight: 22)

            if !numericMeta.isEmpty || !node.state.isEmpty {
                HStack(spacing: 4) {
                    if !numericMeta.isEmpty {
                        Text(numericMeta)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                    }
                    if !numericMeta.isEmpty && !node.state.isEmpty {
                        Text("·")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .accessibilityHidden(true)
                    }
                    if !node.state.isEmpty {
                        Text(node.state)
                            .font(faulted ? SBFont.secondaryMedium : SBFont.secondary)
                            .foregroundStyle(faulted ? Color.sbBad : Color.sbInk2)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 15)
                .padding(.leading, 14.5)
            }

            if let rel = vis.relation {
                SBRelationTag(text: rel)
                    .padding(.leading, 14.5)
            }
        }
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 5)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        // Cluster nodes ONLY allow logs, inspect, stats, and shell (never start/stop/restart/delete).
        .contextMenu {
            Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
            Button("Inspect") { store.focus(id, subTab: .inspect, forceTrace: true) }
            Button("Stats") { store.focus(id, subTab: .stats, forceTrace: true) }
            if node.running {
                Button("Shell in Terminal") { store.openNodeShell(node.name) }
            }
            Divider()
            Button("Copy name") { store.copy(node.name) }
        }
    }
}

private struct MachinesSectionList: View {
    @Environment(Store.self) private var store
    let machines: [MachineRecord]

    var body: some View {
        let visCtx = store.visualContext
        let engineRunning = store.engine.isRunning
        VStack(spacing: 4) {
            ForEach(machines, id: \.id) { vm in
                let id = SwitchboardResourceID.machine(vm.name)
                let vis = visCtx.rowState(for: id, searchableFields: [vm.name, vm.state, vm.ip, "vm", "machine"])
                let status: SBStatusKind = engineRunning && vm.running ? .ok : .idle
                MachineRowCard(
                    machine: vm,
                    statusKind: status,
                    visualState: vis,
                    busy: store.isBusy("machine " + vm.name)
                )
            }
        }
    }
}

private struct MachineRowCard: View {
    @Environment(Store.self) private var store
    let machine: MachineRecord
    let statusKind: SBStatusKind
    let visualState: SwitchboardRowVisualState
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.machine(machine.name)
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    store.focus(id)
                } label: {
                    HStack(spacing: 6) {
                        SBStatusGlyph(status: statusKind, size: 8.5)
                        Text(machine.name)
                            .font(SBFont.rowName)
                            .foregroundStyle(vis.highlight.nameInk)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($rowFocused)
                .focusEffectDisabled()

                if showSecondary {
                    Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 1)
                    if machine.running {
                        Button("Shell") { store.openMachineInTerminal(machine.name) }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .focused($actionFocus, equals: 2)
                    }
                }

                // Single primary action by state (Stop when running, Start when stopped), shown on hover,
                // focus, or selection like every other grey row action.
                if showSecondary || busy {
                    Button(busy ? "…" : (machine.running ? "Stop" : "Start")) {
                        machine.running ? store.stopMachine(machine.name) : store.openMachineInTerminal(machine.name)
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .focused($actionFocus, equals: 3)
                    .accessibilityLabel(busy ? "Working" : (machine.running ? "Stop \(machine.name)" : "Start \(machine.name)"))
                    .disabled(busy)
                }
            }
            .frame(minHeight: 22)

            let numericSpec = machine.specSummary
            let trailingState = machine.stateSuffix

            if !numericSpec.isEmpty || trailingState != nil {
                HStack(spacing: 4) {
                    if !numericSpec.isEmpty {
                        Text(numericSpec)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                    }
                    if !numericSpec.isEmpty, trailingState != nil {
                        Text("·")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .accessibilityHidden(true)
                    }
                    if let trailingState {
                        Text(trailingState)
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 15)
                .padding(.leading, 14.5)
            }

            if let rel = vis.relation {
                SBRelationTag(text: rel)
                    .padding(.leading, 14.5)
            }
        }
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 5)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Run or open shell in Terminal") { store.openMachineInTerminal(machine.name) }
            Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
            Button("Inspect") { store.focus(id, subTab: .inspect, forceTrace: true) }
            if machine.running {
                Button("Stop") { store.stopMachine(machine.name) }.disabled(busy)
            }
            if let op = NativeOperation.named("machine set-default") {
                Button("Set default") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: machine.name)))) }
            }
            Divider()
            Button("Delete…", role: .destructive) {
                store.confirmDeleteMachine(machine.name)
            }.disabled(busy)
        }
    }
}

// MARK: - Column 02: Volumes & Images

private struct VolumesImagesColumn: View {
    @Environment(Store.self) private var store

    var body: some View {
        let volSummaries = store.volumeSummaries
        let mountedVols = volSummaries.filter(\.isMounted).count
        let unusedVols = volSummaries.count - mountedVols
        let imgCat = store.imageCatalog

        VStack(spacing: 0) {
            ColumnHeaderBar(
                column: .storage,
                title: "02 · Volumes & Images",
                meta: "\(volSummaries.count) vol · \(store.images.count) img",
                collapseHelp: "Collapse Volumes & Images"
            ) {
                EmptyView()
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // Section 1: Volumes (independently foldable; plain mounted rows, dashed outline only on unused)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Button {
                                store.volumesFolded.toggle()
                            } label: {
                                Image(systemName: store.volumesFolded ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: 10)
                            }
                            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                            .help(store.volumesFolded ? "Expand Volumes" : "Collapse Volumes")
                            .accessibilityLabel(store.volumesFolded ? "Expand Volumes" : "Collapse Volumes")

                            SBSectionHeader(VolumeRecord.sectionHeader(for: volSummaries.map(\.volume)))
                                .fixedSize()

                            let totalUsed = VolumeRecord.totalUsedBytes(in: volSummaries.map(\.volume))
                            ViewThatFits(in: .horizontal) {
                                volumesHeaderMeta(mounted: mountedVols, unused: unusedVols, totalUsed: totalUsed, allowTruncation: false)
                                volumesHeaderMeta(mounted: mountedVols, unused: unusedVols, totalUsed: nil, allowTruncation: false)
                                volumesHeaderMeta(mounted: mountedVols, unused: unusedVols, totalUsed: nil, allowTruncation: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)

                            if !volSummaries.isEmpty {
                                Button("+") { store.present(.createVolume) }
                                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                                    .help("Create volume")
                                    .accessibilityLabel("Create volume")
                                    .disabled(!store.engine.isRunning)
                            }
                        }
                        .padding(.horizontal, 2)

                        if !store.volumesFolded {
                            if volSummaries.isEmpty {
                                HStack(spacing: 6) {
                                    SBIcon(kind: .volume, size: 11.5, color: .sbInk2)
                                    Text("No named volumes")
                                        .font(SBFont.rowName)
                                        .foregroundStyle(Color.sbInk2)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Button("Create") { store.present(.createVolume) }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                        .disabled(!store.engine.isRunning)
                                }
                                .padding(10)
                                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            } else {
                                VolumesSectionList(summaries: volSummaries)
                            }
                        }
                    }

                    Rectangle().fill(Color.sbHairline).frame(height: 1)

                    // Section 2: Images (independently foldable; plain active rows, dashed outline only on unused)
                    VStack(alignment: .leading, spacing: 6) {
                        let imgReclaim = store.diskOverviewCore.images.reclaimableBytes
                        let pruneDisabled = store.isBusy("prune-images") || store.isBusy("prune-all") || !store.engine.isRunning
                        HStack(spacing: 6) {
                            Button {
                                store.imagesFolded.toggle()
                            } label: {
                                Image(systemName: store.imagesFolded ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: 10)
                            }
                            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                            .help(store.imagesFolded ? "Expand Images" : "Collapse Images")
                            .accessibilityLabel(store.imagesFolded ? "Expand Images" : "Collapse Images")

                            SBSectionHeader("Images · ARM64")
                                .fixedSize()

                            Spacer(minLength: 4)

                            if !imgCat.unused.isEmpty || imgReclaim > 0 {
                                let reclaimText = imgReclaim > 0
                                    ? "Prune \(SystemDiskUsage.formatCompact(imgReclaim))"
                                    : "Prune"
                                Button(reclaimText) {
                                    store.confirmRemoveUnusedImages()
                                }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .lineLimit(1)
                                .fixedSize()
                                .disabled(pruneDisabled)
                            }

                            Button("+") { store.openCreate(mode: .pull) }
                                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                                .help("Pull image")
                                .accessibilityLabel("Pull image")
                                .disabled(!store.engine.isRunning)
                        }
                        .padding(.horizontal, 2)

                        if let warning = store.imageWarning {
                            Text(warning)
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbWarn)
                                .lineLimit(2)
                                .padding(.horizontal, 2)
                        }

                        if !store.imagesFolded {
                            if store.images.isEmpty {
                                HStack(spacing: 6) {
                                    SBIcon(kind: .image, size: 11.5, color: .sbInk2)
                                    Text("No local OCI images")
                                        .font(SBFont.rowName)
                                        .foregroundStyle(Color.sbInk2)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Button("Pull") { store.openCreate(mode: .pull) }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                        .disabled(!store.engine.isRunning)
                                }
                                .padding(10)
                                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            } else {
                                ImagesSectionList(
                                    catalog: imgCat,
                                    reclaimBytes: imgReclaim,
                                    pruneDisabled: pruneDisabled
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
                .sbAnimation(value: store.volumesFolded)
                .sbAnimation(value: store.imagesFolded)
                .sbAnimation(value: store.unusedImagesExpanded)
            }
            .scrollIndicators(.automatic)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
        .accessibilityIdentifier("switchboard.col2")
    }

    @ViewBuilder
    private func volumesHeaderMeta(mounted: Int, unused: Int, totalUsed: Int64?, allowTruncation: Bool) -> some View {
        HStack(spacing: 4) {
            if allowTruncation {
                Text("\(mounted) mounted · \(unused) unused")
                    .font(SBFont.secondary.monospacedDigit())
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("\(mounted) mounted · \(unused) unused")
                    .font(SBFont.secondary.monospacedDigit())
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let totalUsed {
                Text("·")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .accessibilityHidden(true)
                Text(VolumeRecord.formatUsedBytes(totalUsed))
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

private struct VolumesSectionList: View {
    @Environment(Store.self) private var store
    let summaries: [SwitchboardVolumeSummary]

    var body: some View {
        let visCtx = store.visualContext
        VStack(spacing: 4) {
            ForEach(summaries, id: \.volume.id) { summary in
                let vol = summary.volume
                let id = SwitchboardResourceID.volume(vol.name)
                let vis = visCtx.rowState(for: id, searchableFields: [vol.name, summary.mountSummary, "vol"])
                VolumePillRow(
                    summary: summary,
                    visualState: vis,
                    busy: store.isBusy("volume " + vol.name)
                )
            }
        }
    }
}

private struct ImagesSectionList: View {
    @Environment(Store.self) private var store
    let catalog: SwitchboardImageCatalog
    let reclaimBytes: Int64
    let pruneDisabled: Bool

    var body: some View {
        let visCtx = store.visualContext
        let expanded = store.unusedImagesExpanded
        VStack(spacing: 4) {
            ForEach(catalog.active, id: \.id) { entry in
                let img = entry.image
                let id = SwitchboardResourceID.image(img.reference)
                let displayName = compactImageDisplayName(img)
                let vis = visCtx.rowState(
                    for: id,
                    searchableFields: [img.reference, displayName, entry.usageDetail, "img"]
                )
                ImageCompactCard(
                    entry: entry,
                    displayName: displayName,
                    visualState: vis,
                    busy: store.isBusy("image " + img.reference)
                )
            }

            if !catalog.unused.isEmpty {
                let unusedVis = visCtx.rowState(
                    for: .unusedImages,
                    searchableFields: catalog.unused.map(\.reference) + ["unused", "img"]
                )
                let unusedHelp = catalog.unused.map(compactImageDisplayName).joined(separator: ", ")
                VStack(alignment: .leading, spacing: 4) {
                    UnusedImagesGroupRow(
                        unusedCount: catalog.unused.count,
                        unusedHelp: unusedHelp,
                        reclaimBytes: reclaimBytes,
                        expanded: expanded,
                        pruneDisabled: pruneDisabled,
                        visualState: unusedVis
                    )

                    if expanded {
                        VStack(spacing: 4) {
                            ForEach(catalog.unused) { img in
                                let id = SwitchboardResourceID.image(img.reference)
                                let displayName = compactImageDisplayName(img)
                                let vis = visCtx.rowState(
                                    for: id,
                                    searchableFields: [img.reference, displayName, "img", "unused"]
                                )
                                UnusedImageItemRow(
                                    image: img,
                                    displayName: displayName,
                                    visualState: vis,
                                    busy: store.isBusy("image " + img.reference)
                                )
                            }
                        }
                        .padding(.leading, 12)
                    }
                }
                .padding(.top, catalog.active.isEmpty ? 0 : 4)
            }
        }
    }
}

/// Single-line Volume row: plain when mounted, dashed outline when unused. Mount summary stays in tooltip, selection, and trace.
private struct VolumePillRow: View {
    @Environment(Store.self) private var store
    let summary: SwitchboardVolumeSummary
    let visualState: SwitchboardRowVisualState
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let vol = summary.volume
        let id = SwitchboardResourceID.volume(vol.name)
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected

        HStack(spacing: 6) {
            Button {
                store.focus(id)
            } label: {
                HStack(spacing: 6) {
                    SBIcon(kind: .volume, size: 11.5, color: vis.highlight.glyphInk)
                    Text(vol.name)
                        .font(SBFont.rowName)
                        .foregroundStyle(vis.highlight.nameInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let rel = vis.relation {
                        SBRelationTag(text: rel)
                    }
                    Spacer(minLength: 4)
                    if !summary.isMounted {
                        Text("unused")
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk3)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Text(vol.usedLabel)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($rowFocused)
            .focusEffectDisabled()

            if !summary.isMounted && (showSecondary || busy) {
                Button(busy ? "…" : "Delete") {
                    store.confirmDeleteVolume(vol.name)
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 1)
                .accessibilityLabel(busy ? "Deleting \(vol.name)" : "Delete volume \(vol.name)")
                .disabled(busy)
            } else if showSecondary, let firstMount = summary.mounts.first {
                Button("Files") {
                    store.focus(.container(firstMount.containerID), subTab: .files, forceTrace: true)
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .focused($actionFocus, equals: 2)
            }
        }
        .frame(minHeight: 24)
        .sbListRow(dashedUnused: !summary.isMounted, highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 4)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .help(vol.usedBytes != nil ? "\(vol.name) — \(summary.mountSummary) · \(vol.usageSummary)" : "\(vol.name) — \(summary.mountSummary)")
        .contextMenu {
            Button("Overview") { store.focus(id, subTab: .overview, forceTrace: true) }
            Button("Inspect JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            if let first = summary.mounts.first {
                Button("Open container \(first.containerName)") { store.focus(.container(first.containerID), forceTrace: true) }
            }
            Divider()
            Button("Delete volume…", role: .destructive) {
                store.confirmDeleteVolume(vol.name)
            }.disabled(busy || summary.isMounted)
        }
    }
}

/// Compact single-line OCI image row (plain when active, secondary Run action on hover/focus/selection).
private struct ImageCompactCard: View {
    @Environment(Store.self) private var store
    let entry: SwitchboardImageCatalog.ActiveEntry
    let displayName: String
    let visualState: SwitchboardRowVisualState
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let img = entry.image
        let id = SwitchboardResourceID.image(img.reference)
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected

        HStack(spacing: 6) {
            Button {
                store.focus(id)
            } label: {
                HStack(spacing: 6) {
                    SBIcon(kind: .image, size: 11.5, color: vis.highlight.glyphInk)
                    Text(displayName)
                        .font(SBFont.rowName)
                        .foregroundStyle(vis.highlight.nameInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let rel = vis.relation {
                        SBRelationTag(text: rel)
                    }
                    Spacer(minLength: 4)
                    SBImageUsageChip(
                        label: entry.chipLabel,
                        running: entry.hasRunningUser,
                        isNumeric: entry.isNumericChip,
                        accessibilityText: entry.usageAccessibilityLabel
                    )
                    Text(img.size)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($rowFocused)
            .focusEffectDisabled()

            if showSecondary && !entry.usedByCluster {
                Button("Run") { store.openCreate(mode: .run, image: img.reference) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .focused($actionFocus, equals: 1)
            }
        }
        .frame(minHeight: 24)
        .sbListRow(dashedUnused: false, highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 4)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .help("\(img.reference) — \(entry.usageDetail)")
        .contextMenu {
            Button("Run container") { store.openCreate(mode: .run, image: img.reference) }
            Button("Run container (advanced)…") { store.present(.run(RunOptions(image: img.reference))) }
            Divider()
            Button("Tag…") { store.present(.tag(img)) }
            Button("Push…") {
                store.confirmPush(img)
            }.disabled(busy)
            Button("Save archive…") { store.save([img]) }
            Button("Inspect JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            Button("Copy reference") { store.copy(img.reference) }
            Divider()
            Button("Delete…", role: .destructive) {
                store.confirmDelete(img)
            }.disabled(busy)
        }
    }
}

/// Groups all unused images behind one compact dashed row with a Prune action (with optional click-to-expand).
private struct UnusedImagesGroupRow: View {
    @Environment(Store.self) private var store
    let unusedCount: Int
    let unusedHelp: String
    let reclaimBytes: Int64
    let expanded: Bool
    let pruneDisabled: Bool
    let visualState: SwitchboardRowVisualState
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let vis = visualState
        let sizeText = reclaimBytes > 0 ? SystemDiskUsage.formatCompact(reclaimBytes) : ""

        HStack(spacing: 6) {
            Button {
                store.unusedImagesExpanded.toggle()
                store.focus(.unusedImages, noTrace: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(Color.sbInk2)
                        .frame(width: 10)
                    SBIcon(kind: .image, size: 11.5, color: vis.highlight.glyphInk)
                    Text("+\(unusedCount) unused \(unusedCount == 1 ? "image" : "images")")
                        .font(SBFont.rowName)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !sizeText.isEmpty {
                        Text(sizeText)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($rowFocused)
            .focusEffectDisabled()

            if hovering || rowFocused || actionFocus != nil || vis.isSelected {
                Button("Prune") { store.confirmRemoveUnusedImages() }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .focused($actionFocus, equals: 1)
                    .disabled(pruneDisabled)
            }
        }
        .frame(minHeight: 24)
        .sbListRow(dashedUnused: true, highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 4)
        .sbRowTap {
            store.unusedImagesExpanded.toggle()
            store.focus(.unusedImages, noTrace: true)
        }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .help(unusedHelp)
        // Prune is hover-only on the row, so the menu keeps it one right-click (or VO-Shift-M) away.
        .contextMenu {
            Button(expanded ? "Hide unused images" : "Show unused images") {
                store.unusedImagesExpanded.toggle()
                store.focus(.unusedImages, noTrace: true)
            }
            Divider()
            Button("Remove unused images…") { store.confirmRemoveUnusedImages() }
                .disabled(pruneDisabled)
        }
    }
}

private struct UnusedImageItemRow: View {
    @Environment(Store.self) private var store
    let image: ImageRow
    let displayName: String
    let visualState: SwitchboardRowVisualState
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    /// Set while one of the hover-revealed action buttons has keyboard focus, so tabbing from the row
    /// onto its actions keeps them on screen instead of removing the button that is taking focus.
    @FocusState private var actionFocus: Int?

    var body: some View {
        let id = SwitchboardResourceID.image(image.reference)
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    store.focus(id)
                } label: {
                    HStack(spacing: 6) {
                        SBIcon(kind: .image, size: 11.5, color: vis.highlight.glyphInk)
                        Text(displayName)
                            .font(SBFont.rowName)
                            .foregroundStyle(vis.highlight.nameInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(image.size)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($rowFocused)
                .focusEffectDisabled()

                if showSecondary {
                    Button("Run") { store.openCreate(mode: .run, image: image.reference) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 1)
                }
            }
            .frame(minHeight: 22)

            if let rel = vis.relation {
                SBRelationTag(text: rel).padding(.leading, 17.5)
            }
        }
        .sbListRow(dashedUnused: true, highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 4)
        .sbRowTap { store.focus(id) }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .help(image.reference)
        .contextMenu {
            Button("Run container") { store.openCreate(mode: .run, image: image.reference) }
            Button("Tag…") { store.present(.tag(image)) }
            Button("Save archive…") { store.save([image]) }
            Button("Inspect JSON") { store.focus(id, subTab: .inspect, forceTrace: true) }
            Button("Copy reference") { store.copy(image.reference) }
            Divider()
            Button("Delete…", role: .destructive) {
                store.confirmDelete(image)
            }.disabled(busy)
        }
    }
}

// MARK: - Conditional Signal Trace Bar (Visible Only While Tracing; Shapes Legend Lives in Header Popover)

struct SeamTraceBar: View {
    @Environment(Store.self) private var store
    @ViewState<Bool> private var showAllLinks = false

    private static let chipAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .regular)]
    private static let moreChipAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]
    private static var pieceWidthCache: [String: CGFloat] = [:]
    private static var moreWidthCache: [Int: CGFloat] = [:]

    var body: some View {
        if let trace = store.activeTrace {
            let widths = trace.links.map { Double(Self.chipWidth(for: $0)) }
            let moreW = Double(Self.moreChipWidth(maxCount: trace.links.count))
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(Color.sbAccent).frame(width: 6.5, height: 6.5)
                        .accessibilityHidden(true)
                    SBSectionHeader("Signal Trace", color: .sbAccent)
                        .fixedSize()
                    SBTag(text: trace.origin.code)
                    Text(trace.originName)
                        .font(SBFont.rowName)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                        .fixedSize()

                    if trace.links.isEmpty {
                        Text("No linked neighbors on Switchboard")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    } else {
                        GeometryReader { proxy in
                            let visibleCount = SwitchboardTraceBarLayout.visibleCount(
                                itemWidths: widths,
                                availableWidth: Double(proxy.size.width),
                                moreChipWidth: moreW,
                                spacing: 5
                            )
                            let visibleLinks = Array(trace.links.prefix(visibleCount))
                            let hiddenCount = max(0, trace.links.count - visibleCount)

                            HStack(spacing: 5) {
                                ForEach(visibleLinks) { link in
                                    traceLinkChip(link)
                                }
                                if hiddenCount > 0 {
                                    SBMicroChip(kind: .plain) {
                                        showAllLinks.toggle()
                                    } label: {
                                        Text("+\(hiddenCount) more")
                                            .font(SBFont.secondaryMedium)
                                            .foregroundStyle(Color.sbAccent)
                                    }
                                    .fixedSize()
                                    .popover(isPresented: $showAllLinks, arrowEdge: .top) {
                                        allLinksPopover(trace: trace)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                        .frame(height: 22)
                        .frame(maxWidth: .infinity)
                    }

                    Button("Clear trace") {
                        showAllLinks = false
                        store.clearTrace()
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .sbGlassSurface(
                    in: Capsule(),
                    tint: .sbAccentSoft,
                    fallbackFill: .sbWell,
                    fallbackStroke: .sbDivider
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(height: 38)
            .background(Color.sbCanvas)
            .onChange(of: trace.origin) { _, _ in showAllLinks = false }
            .accessibilityIdentifier("switchboard.seamBar")
        }
    }

    private func traceLinkChip(_ link: SwitchboardTrace.Link) -> some View {
        let parts = link.readableParts
        return SBMicroChip(kind: .plain) {
            store.focus(link.id, forceTrace: true)
        } label: {
            HStack(spacing: 4) {
                if !parts.prefix.isEmpty {
                    Text(parts.prefix).foregroundStyle(Color.sbAccent)
                }
                Text(parts.target).foregroundStyle(Color.sbInk)
                if !parts.suffix.isEmpty {
                    Text(parts.suffix).foregroundStyle(Color.sbInk2)
                }
            }
        }
        .fixedSize()
    }

    private func allLinksPopover(trace: SwitchboardTrace.Result) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SBSectionHeader("Linked to \(trace.originName)")
                Spacer(minLength: 8)
                Text("\(trace.links.count)")
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
            }
            Rectangle().fill(Color.sbHairline).frame(height: 1)
            if trace.links.count > 14 {
                ScrollView { allLinksList(trace.links) }.frame(height: 380)
            } else {
                allLinksList(trace.links)
            }
        }
        .padding(10)
        .frame(minWidth: 260, maxWidth: 360)
        .background(Color.sbSurface)
    }

    private func allLinksList(_ links: [SwitchboardTrace.Link]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(links) { link in
                let parts = link.readableParts
                Button {
                    showAllLinks = false
                    store.focus(link.id, forceTrace: true)
                } label: {
                    HStack(spacing: 6) {
                        SBTag(text: link.id.code)
                        if !parts.prefix.isEmpty {
                            Text(parts.prefix)
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbAccent)
                        }
                        Text(parts.target)
                            .font(SBFont.bodyMedium)
                            .foregroundStyle(Color.sbInk)
                            .lineLimit(1)
                        if !parts.suffix.isEmpty {
                            Text(parts.suffix)
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbInk2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private static func measuredPieceWidth(_ piece: String) -> CGFloat {
        if let cached = pieceWidthCache[piece] { return cached }
        let width = ceil((piece as NSString).size(withAttributes: chipAttrs).width)
        if pieceWidthCache.count >= 512 { pieceWidthCache.removeAll(keepingCapacity: true) }
        pieceWidthCache[piece] = width
        return width
    }

    private static func chipWidth(for link: SwitchboardTrace.Link) -> CGFloat {
        let parts = link.readableParts
        var textW: CGFloat = 0
        var count = 0
        if !parts.prefix.isEmpty { textW += measuredPieceWidth(parts.prefix); count += 1 }
        if !parts.target.isEmpty { textW += measuredPieceWidth(parts.target); count += 1 }
        if !parts.suffix.isEmpty { textW += measuredPieceWidth(parts.suffix); count += 1 }
        let gaps = CGFloat(max(0, count - 1)) * 4
        return textW + gaps + 14
    }

    private static func moreChipWidth(maxCount: Int) -> CGFloat {
        if let cached = moreWidthCache[maxCount] { return cached }
        let label = "+\(maxCount) more"
        let width = ceil((label as NSString).size(withAttributes: moreChipAttrs).width) + 16
        if moreWidthCache.count >= 64 { moreWidthCache.removeAll(keepingCapacity: true) }
        moreWidthCache[maxCount] = width
        return width
    }
}
