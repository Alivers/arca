import SwiftUI
import AppKit
import ArcaCore

// MARK: - Column 01: Compose stacks

/// One compose stack in Column 01: a header (status beads, pending Up changes, Up) over compact one-line service rows on
/// the same 1 pt rail as a network. Selecting the stack opens its topology in the Deck.
struct StackRailSection: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    let filter: ContainerFilter

    var body: some View {
        let folded = store.foldedStacks.contains(stack.name)
        let services = stack.services.filter { service in
            guard let row = service.container else { return filter == .all }
            return store.containerMatches(row, filter: filter)
        }
        let visCtx = store.visualContext
        let groupVis = visCtx.stackState(name: stack.name, memberContainerIDs: stack.containers.map(\.id))
        let plan = store.composePlans[stack.name]
        let engineRunning = store.engine.isRunning
        let liveMetrics = store.liveMetrics

        VStack(alignment: .leading, spacing: 4) {
            StackHeaderRow(
                stack: stack,
                folded: folded,
                visualState: groupVis,
                beads: stack.services.map { beadStatus($0, engineRunning: engineRunning) },
                countText: stack.isDown ? "down" : store.stackCountText(stack),
                changes: stack.isDown ? [] : plan?.changes ?? [],
                needsUp: stack.isDown || !(plan?.isUpToDate ?? true) || store.stackStatusKind(stack) != .ok,
                busy: store.isBusy("stack " + stack.name)
            )

            if !folded {
                if stack.isDown {
                    Text("Down · Up starts \(stack.services.count) service\(stack.services.count == 1 ? "" : "s") from \(fileName)")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .padding(.leading, 22).padding(.vertical, 2)
                } else if services.isEmpty {
                    Text("No services match the current filter")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .padding(.leading, 22).padding(.vertical, 2)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(services.enumerated()), id: \.element.id) { idx, service in
                            if idx > 0 {
                                Rectangle().fill(Color.sbHairline).frame(height: 1)
                            }
                            let vis: SwitchboardRowVisualState = if let row = service.container {
                                visCtx.rowState(
                                    for: .container(row.id),
                                    searchableFields: [service.name, row.name, row.image, row.state, stack.name, "stack"],
                                    labels: row.details?.labels ?? [:]
                                )
                            } else {
                                SwitchboardRowVisualState()
                            }
                            StackServiceRow(
                                stackName: stack.name,
                                service: service,
                                networkKeys: networkKeys(service),
                                health: service.container.flatMap { store.composeHealth[$0.id] },
                                visualState: vis,
                                statusKind: service.container.map { containerStatus($0, engineRunning: engineRunning) } ?? .none,
                                metric: service.container.flatMap { $0.running ? liveMetrics[$0.id] : nil },
                                busy: service.container.map { store.isBusy($0.id) } ?? false
                            )
                        }
                    }
                    .padding(.leading, 18)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(groupVis.isTraced ? Color.sbAccent : Color.sbRail)
                            .frame(width: 1)
                            .padding(.leading, 11)
                            .padding(.vertical, 4)
                    }
                }
            }
        }
        .sbDim(groupVis.opacity)
    }

    private var fileName: String {
        stack.file.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "its compose file"
    }

    /// The network keys of a service on more than one network (`front + back`); one network says nothing new.
    private func networkKeys(_ service: ComposeStackService) -> String {
        guard service.networks.count > 1 else { return "" }
        return service.networks.map { name in stack.networks.first { $0.name == name }?.key ?? name }.joined(separator: " + ")
    }

    private func beadStatus(_ service: ComposeStackService, engineRunning: Bool) -> SBStatusKind {
        guard let row = service.container else { return .none }
        if store.composeHealth[row.id] == .unhealthy { return .bad }
        return containerStatus(row, engineRunning: engineRunning)
    }
}

private func containerStatus(_ container: ContainerRow, engineRunning: Bool) -> SBStatusKind {
    guard engineRunning else { return .idle }
    if SwitchboardFault.containerCauseText(state: container.state) != nil { return .bad }
    return container.running ? .ok : .idle
}

private struct StackHeaderRow: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    let folded: Bool
    let visualState: SwitchboardNetworkVisualState
    let beads: [SBStatusKind]
    let countText: String
    /// What Up would do besides keeping services (the same count as the Deck's `Up · N` and its plan).
    let changes: [ComposeStackPlan.Item]
    let needsUp: Bool
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var headerFocused: Bool
    /// Keeps the hover-revealed buttons on screen while one of them has keyboard focus (see `ContainerRowCard`).
    @FocusState private var actionFocus: Int?

    var body: some View {
        let traced = visualState.isTraced
        let headerBg: Color = traced ? .sbAccentSoft : (visualState.isSelected ? .sbSelected : .clear)
        let showSecondary = hovering || headerFocused || actionFocus != nil || visualState.isSelected

        HStack(spacing: 6) {
            Button {
                store.toggleStackFold(stack.name)
            } label: {
                Image(systemName: folded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 10)
            }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .fixedSize()
            .accessibilityLabel(folded ? "Expand stack \(stack.name)" : "Collapse stack \(stack.name)")

            Button {
                store.selectStack(stack.name)
            } label: {
                HStack(spacing: 6) {
                    SBIcon(kind: .stack, size: 12, color: traced ? .sbAccent : .sbInk2)
                    Text(stack.name)
                        .font(SBFont.rowName)
                        .foregroundStyle(traced ? Color.sbAccent : Color.sbInk)
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(3)
                    if let file = stack.file {
                        Text(abbreviatedPath(file))
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(file)
                    }
                    if stack.fileProblem != nil {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.sbInk2)
                            .help(stack.fileProblem ?? "")
                            .accessibilityLabel("Compose file problem")
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 3) {
                        ForEach(Array(beads.enumerated()), id: \.offset) { _, status in
                            SBStatusGlyph(status: status == .none ? .idle : status, size: 6, decorative: true)
                                .opacity(status == .none ? 0.35 : 1)
                        }
                    }
                    .fixedSize()
                    .accessibilityHidden(true)
                    if !changes.isEmpty {
                        Text("\(changes.count) pending")
                            .font(SBFont.chartAxis)
                            .foregroundStyle(Color.sbAccent)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(Color.sbAccentSoft, in: Capsule())
                            .fixedSize()
                            .help("Up would " + changes.map { "\($0.action.rawValue) \($0.service)" }.joined(separator: ", "))
                    }
                    Text(countText)
                        .font(SBFont.secondary.monospacedDigit())
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($headerFocused)
            .focusEffectDisabled()
            .accessibilityHint("Opens the stack's topology and toggles trace")

            if showSecondary && !stack.isDown {
                HStack(spacing: 4) {
                    Button("Restart") { store.stackRestart(stack) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 1)
                        .disabled(busy)
                    Button("Down") { store.confirmStackDown(stack) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .focused($actionFocus, equals: 2)
                        .disabled(busy)
                }
                .fixedSize()
            }
            if needsUp {
                Button(busy ? "…" : "Up") { store.stackUp(stack) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy || stack.project == nil || !store.engine.isRunning)
                    .accessibilityLabel(busy ? "Working" : "Up \(stack.name)")
                    .help(stack.project == nil ? (stack.fileProblem ?? "No compose file") : "arca up -d")
                    .fixedSize()
            }
        }
        .padding(.horizontal, 2)
        .frame(minHeight: 24)
        .background(headerBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .sbFocusRing(headerFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .sbRowTap { store.selectStack(stack.name) }
        .onHover { hovering = $0 }
        .contextMenu { StackMenuItems(stack: stack, busy: busy) }
        .accessibilityIdentifier("col1.stack.\(stack.name)")
    }
}

/// The stack's actions, shared by its Column 01 header and the Deck.
struct StackMenuItems: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    let busy: Bool

    var body: some View {
        let target = SwitchboardResourceID.stack(stack.name)
        Button("Up") { store.stackUp(stack) }.disabled(busy || stack.project == nil)
        if !stack.isDown {
            Button("Restart") { store.stackRestart(stack) }.disabled(busy)
            Button("Down…") { store.confirmStackDown(stack) }.disabled(busy)
        }
        Divider()
        Button("Topology") { store.focus(target, subTab: .overview, forceTrace: true) }
        Button("Logs") { store.focus(target, subTab: .logsExec, forceTrace: true) }.disabled(stack.isDown)
        Button("Compose file") { store.focus(target, subTab: .inspect, forceTrace: true) }.disabled(stack.file == nil)
        if let file = stack.file {
            Divider()
            Button("Open in editor") { store.openComposeFileInEditor(file) }
            Button("Show in Finder") { store.reveal(file) }
            Button("Copy path") { store.copy(file) }
        }
        if stack.isDown {
            Divider()
            Button("Forget stack") { store.forgetStack(stack) }
        }
    }
}

func abbreviatedPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

/// A compose service in one line: LED, service name, its DNS name, health, networks when it spans several, load,
/// and one primary action. A service whose container doesn't exist yet stays as a hollow line.
private struct StackServiceRow: View {
    @Environment(Store.self) private var store
    let stackName: String
    let service: ComposeStackService
    let networkKeys: String
    let health: ComposeHealth?
    let visualState: SwitchboardRowVisualState
    let statusKind: SBStatusKind
    let metric: ContainerMetricSample?
    let busy: Bool
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool
    @FocusState private var actionFocus: Int?

    var body: some View {
        let row = service.container
        let faultCause = row.flatMap { SwitchboardFault.containerCauseText(state: $0.state) }
        let vis = visualState
        let showSecondary = hovering || rowFocused || actionFocus != nil || vis.isSelected
        let stateText: String = {
            guard let row else { return "not created" }
            if let faultCause { return faultCause }
            if service.isOrphan { return "not in file" }
            if !row.running { return row.state.lowercased() }
            return health?.rawValue ?? ""
        }()
        let stateIsBad = faultCause != nil || health == .unhealthy && row?.running == true

        HStack(spacing: 6) {
            Button {
                if let row { store.focus(.container(row.id)) } else { store.focus(.stack(stackName), subTab: .overview) }
            } label: {
                HStack(spacing: 6) {
                    SBStatusGlyph(status: statusKind == .none ? .idle : statusKind, size: 8.5)
                        .opacity(row == nil ? 0.4 : 1)
                    Text(service.name)
                        .font(SBFont.rowName)
                        .foregroundStyle(row == nil ? Color.sbInk2 : vis.highlight.nameInk)
                        .lineLimit(1)
                        .layoutPriority(2)
                    Text("\(service.name).\(stackName)")
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("DNS name of \(service.name) on its first network")
                    if !stateText.isEmpty {
                        Text(stateText)
                            .font(stateIsBad ? SBFont.secondaryMedium : SBFont.secondary)
                            .foregroundStyle(stateIsBad ? Color.sbBad : Color.sbInk2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($rowFocused)
            .focusEffectDisabled()

            if !networkKeys.isEmpty {
                Text(networkKeys)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
                    .help("On networks \(service.networks.joined(separator: ", "))")
            }
            if let row, row.running, let hist = metric?.history, hist.count >= 2 {
                SBSparkline(points: hist, color: .sbOk)
            }
            if let metric, row?.running == true {
                Text(metric.compactLabel)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .contentTransition(.numericText())
                    .sbAnimation(value: metric.compactLabel)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let row {
                if showSecondary {
                    HStack(spacing: 4) {
                        Button("Logs") { store.focus(.container(row.id), subTab: .logsExec, forceTrace: true) }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .focused($actionFocus, equals: 1)
                        if row.running {
                            Button("Shell") { store.openShell(row) }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .focused($actionFocus, equals: 2)
                        }
                    }
                    .fixedSize()
                }
                primaryAction(row, bad: faultCause != nil)
            }
            if let rel = vis.relation {
                SBRelationTag(text: rel)
            }
        }
        .frame(minHeight: 22)
        .sbListRow(highlight: vis.highlight, hovering: hovering, focused: rowFocused, verticalPadding: 5)
        .sbRowTap {
            if let row { store.focus(.container(row.id)) } else { store.focus(.stack(stackName), subTab: .overview) }
        }
        .sbDim(vis.opacity)
        .onHover { hovering = $0 }
        .contextMenu {
            if let row {
                if row.running {
                    Button("Stop") { store.stop(row) }.disabled(busy)
                    Button("Restart") { store.restart(row) }.disabled(busy)
                    Button("Open shell in Terminal") { store.openShell(row) }
                } else {
                    Button("Start") { store.start(row) }.disabled(busy)
                }
                Divider()
                Button("Logs + Exec") { store.focus(.container(row.id), subTab: .logsExec, forceTrace: true) }
                Button("Overview") { store.focus(.container(row.id), subTab: .overview, forceTrace: true) }
                Button("Stats") { store.focus(.container(row.id), subTab: .stats, forceTrace: true) }.disabled(!row.running)
                Button("Files") { store.focus(.container(row.id), subTab: .files, forceTrace: true) }.disabled(!row.running)
                Button("Inspect JSON") { store.focus(.container(row.id), subTab: .inspect, forceTrace: true) }
                ForEach(row.portMappings.compactMap(\.url), id: \.self) { url in
                    Button("Open \(url.host() ?? "localhost"):\(String(url.port ?? 0))") { store.openPort(url, for: .container(row.id)) }
                }
                Divider()
                Button("Copy ID") { store.copy(row.id) }
            }
            Button("Stack topology") { store.focus(.stack(stackName), subTab: .overview, forceTrace: true) }
        }
        .accessibilityIdentifier("col1.stack.\(stackName).\(service.name)")
    }

    @ViewBuilder
    private func primaryAction(_ row: ContainerRow, bad: Bool) -> some View {
        let id = SwitchboardResourceID.container(row.id)
        if bad {
            Button("Logs") { store.focus(id, subTab: .logsExec, forceTrace: true) }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
        } else if row.running, let port = row.portMappings.first(where: { $0.url != nil }), let url = port.url {
            Button(":\(String(port.hostPort)) ↗") { store.openPort(url, for: id) }
                .buttonStyle(SBButtonStyle(tone: .plug, compact: true))
                .help("Open \(url.absoluteString)")
        } else if !row.running {
            Button(busy ? "…" : "Start") { store.start(row) }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .accessibilityLabel(busy ? "Working" : "Start \(service.name)")
                .disabled(busy)
        }
    }
}
