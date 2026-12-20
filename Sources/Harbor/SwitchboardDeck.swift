import SwiftUI
import AppKit
import HarborCore

// MARK: - Docked Bottom Workbench Deck

struct WorkbenchDeckView: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let availableHeight: CGFloat
    @ViewState<SwitchboardResourceID?> private var hoveredTabID: SwitchboardResourceID? = nil

    private var deckHeightPx: CGFloat {
        switch store.deckHeight {
        case .min: return 34
        case .std: return min(296, max(246, floor(availableHeight * 0.34)))
        case .tall: return min(420, max(330, floor(availableHeight * 0.48)))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            deckTabBar

            if store.deckHeight != .min {
                Group {
                    switch store.deckMode {
                    case .resource:
                        ResourceDeckContent()
                    case .changes:
                        ChangesDeckContent()
                    case .disk:
                        DiskDeckContent()
                    case .create:
                        CreateDeckContent()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.sbWell)
            }
        }
        .frame(height: deckHeightPx)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0), value: store.deckHeight)
        .sbChromeMaterial(fallback: .sbWell)
        .overlay(alignment: .top) {
            if store.activeTrace == nil {
                Rectangle().fill(Color.sbDivider).frame(height: 1)
            }
        }
        .accessibilityIdentifier("switchboard.deck")
    }

    private var deckTabBar: some View {
        let tabs = store.pinnedTabs
        let selectedTabID: SwitchboardResourceID? = store.deckMode == .resource ? store.activeTarget : nil
        let changesActive = store.deckMode == .changes && store.deckHeight != .min
        let diskActive = store.deckMode == .disk && store.deckHeight != .min
        let createActive = store.deckMode == .create && store.deckHeight != .min
        return HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal) {
                HStack(alignment: .center, spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tabID in
                        let isSelected = selectedTabID == tabID
                        let isHovered = hoveredTabID == tabID
                        let nextID: SwitchboardResourceID? = index + 1 < tabs.count ? tabs[index + 1] : nil
                        let showTrailingDivider = nextID != nil
                            && !isSelected && !isHovered
                            && nextID != selectedTabID && nextID != hoveredTabID
                        PinnedTabItem(
                            target: tabID,
                            isSelected: isSelected,
                            isHovered: isHovered,
                            showClose: tabs.count > 1,
                            showTrailingDivider: showTrailingDivider
                        ) { hovering in
                            if hovering {
                                hoveredTabID = tabID
                            } else if hoveredTabID == tabID {
                                hoveredTabID = nil
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollEdgeEffectStyle(.soft, for: [.leading, .trailing])
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .center, spacing: 4) {
                Button {
                    store.openUtility(.changes)
                } label: {
                    HStack(spacing: 5) {
                        if store.unseenChangeCount > 0 {
                            Circle()
                                .fill(changesActive ? Color.sbOnFill : Color.sbAccent)
                                .frame(width: 5.5, height: 5.5)
                                .accessibilityHidden(true)
                        }
                        Text("Changes")
                    }
                }
                .buttonStyle(SBButtonStyle(tone: changesActive ? .primary : .normal, compact: true))
                .accessibilityLabel(store.unseenChangeCount > 0 ? "Changes, \(store.unseenChangeCount) unseen" : "Changes")
                .accessibilityAddTraits(changesActive ? .isSelected : [])

                Button("Disk") {
                    store.openUtility(.disk)
                }
                .buttonStyle(SBButtonStyle(tone: diskActive ? .primary : .normal, compact: true))
                .accessibilityAddTraits(diskActive ? .isSelected : [])

                Button("New") {
                    store.openUtility(.create)
                }
                .buttonStyle(SBButtonStyle(tone: createActive ? .primary : .normal, compact: true))
                .accessibilityAddTraits(createActive ? .isSelected : [])

                Rectangle().fill(Color.sbHairline).frame(width: 1, height: 14).padding(.horizontal, 2)

                SBSegmentedGroup(spacing: 1) {
                    ForEach(DeckHeight.allCases) { preset in
                        SBSegmentButton(label: preset.rawValue, active: store.deckHeight == preset) {
                            store.deckHeight = preset
                        }
                    }
                }
            }
            .fixedSize()
        }
        .padding(.trailing, 12)
        .frame(height: 34)
        // The whole Deck already sits on `sbChromeMaterial`; a second layer here would tint the tab bar differently.
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.sbDivider).frame(height: 1)
        }
        .onChange(of: store.pinnedTabs) { _, newTabs in
            if let hovered = hoveredTabID, !newTabs.contains(hovered) {
                hoveredTabID = nil
            }
        }
    }
}

private struct PinnedTabItem: View {
    @Environment(Store.self) private var store
    let target: SwitchboardResourceID
    let isSelected: Bool
    let isHovered: Bool
    let showClose: Bool
    let showTrailingDivider: Bool
    let onHoverChanged: (Bool) -> Void
    @ViewState<Bool> private var closeHovering = false
    @FocusState private var tabFocused: Bool
    @FocusState private var closeFocused: Bool

    private var tagFill: Color {
        if isSelected { return .sbAccentSoft }
        if isHovered { return .sbSurface }
        return .sbControlFill
    }

    private var tagForeground: Color {
        isSelected ? .sbAccent : .sbInk2
    }

    private func activateTab() {
        store.focus(target, noTrace: !store.traceActive)
    }

    var body: some View {
        let status = store.statusKind(for: target)
        let title = store.displayName(for: target)

        HStack(spacing: 0) {
            Button(action: activateTab) {
                HStack(spacing: 5) {
                    if status != .none { SBStatusGlyph(status: status, size: 8) }
                    SBTag(text: target.code, fill: tagFill, foreground: tagForeground)
                    Text(title)
                        .font(SBFont.rowName)
                        .foregroundStyle(isSelected || isHovered ? Color.sbInk : Color.sbInk2)
                        .lineLimit(1)
                }
                .padding(.leading, 10)
                .padding(.trailing, showClose ? 4 : 10)
                .frame(height: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused($tabFocused)
            .focusEffectDisabled()
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if showClose {
                Button {
                    store.closePinnedTab(target)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(closeHovering || closeFocused ? Color.sbInk : (isSelected || isHovered ? Color.sbInk2 : Color.sbPlaceholder))
                        .frame(width: 18, height: 18)
                        .background(
                            closeHovering ? Color.sbControlHover : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .sbFocusRing(closeFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($closeFocused)
                .focusEffectDisabled()
                .onHover { closeHovering = $0 }
                .padding(.trailing, 6)
                .accessibilityLabel("Close \(title) tab")
            }
        }
        .frame(height: 34)
        .background(isSelected ? Color.sbSelected : (isHovered ? Color.sbControlFill : Color.clear))
        .sbFocusRing(tabFocused, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle().fill(Color.sbHairline).frame(width: 1)
            }
        }
        .overlay(alignment: .trailing) {
            if isSelected {
                Rectangle().fill(Color.sbHairline).frame(width: 1)
            } else if showTrailingDivider {
                Rectangle().fill(Color.sbDivider).frame(width: 1, height: 16)
            }
        }
        .overlay(alignment: .bottom) {
            if isSelected {
                Rectangle().fill(Color.sbFill).frame(height: 2)
            } else if isHovered {
                Rectangle().fill(Color.sbRail).frame(height: 2)
            }
        }
        .sbRowTap(cornerRadius: 0, activateTab)
        .onHover(perform: onHoverChanged)
    }
}

// MARK: - Resource Mode (Header + Sub-tabs: Logs+Exec, Overview, Stats, Files, Inspect)

private struct ResourceDeckContent: View {
    @Environment(Store.self) private var store
    @ViewState<Bool> private var confirmRemove = false

    private var availableSubTabs: [DeckSubTab] {
        store.activeTarget.supportedDeckTabs
    }

    private var effectiveSubTab: DeckSubTab {
        availableSubTabs.contains(store.deckSubTab) ? store.deckSubTab : (availableSubTabs.first ?? .overview)
    }

    var body: some View {
        let target = store.activeTarget
        VStack(spacing: 0) {
            resourceActionBar(target: target)

            if let notice = resourceNotice(for: target) {
                HStack(spacing: 8) {
                    Text(notice.tag)
                        .font(SBFont.monoSmallMedium)
                        .foregroundStyle(notice.color)
                        .fixedSize()
                    Text(notice.message)
                        .font(SBFont.secondary)
                        .foregroundStyle(notice.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 4)
                .frame(minHeight: 26)
                .background(notice.bg)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(notice.line).frame(height: 1)
                }
            }

            Group {
                switch effectiveSubTab {
                case .logsExec:
                    DeckLogsAndExecSplit(target: target)
                case .overview:
                    DeckOverviewPane(target: target)
                case .stats:
                    DeckStatsPane(target: target)
                case .files:
                    DeckFilesPane(target: target)
                case .inspect:
                    DeckInspectPane(target: target)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: store.activeTarget) { _, _ in confirmRemove = false }
    }

    private func resourceActionBar(target: SwitchboardResourceID) -> some View {
        let status = store.statusKind(for: target)
        let stateLabel = resourceStateText(for: target)
        let subLabel = resourceSubtitle(for: target)
        let isTracingThis = store.traceActive && store.tracedTarget == target
        let targetName = store.displayName(for: target)

        return HStack(spacing: 8) {
            SBIcon(kind: store.iconKind(for: target), size: 13, color: .sbInk2)
            SBTag(text: target.code)
            Text(targetName)
                .font(SBFont.deckTitle)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
                .truncationMode(.middle)

            if status != .none {
                HStack(spacing: 4) {
                    SBStatusGlyph(status: status, size: 8.5, decorative: true)
                    Text(stateLabel)
                        .font(SBFont.secondaryMedium)
                        .foregroundStyle(stateColor(for: status))
                }
                .fixedSize()
            }

            if !subLabel.isEmpty {
                Text(subLabel)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            resourceButtons(for: target)

            if isTracingThis {
                Button {
                    store.clearTrace()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 10.5, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)
                        Text("Tracing")
                    }
                    .font(SBFont.buttonCompact)
                    .foregroundStyle(Color.sbAccent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Color.sbAccentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("Clear active signal trace")
                .accessibilityLabel("Clear trace")
                .accessibilityIdentifier("deck.traceButton")
            } else {
                Button {
                    store.traceActiveResource()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 10.5, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)
                        Text("Trace")
                    }
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .fixedSize()
                .help("Trace \(targetName) connections across columns")
                .accessibilityLabel("Trace \(targetName)")
                .accessibilityIdentifier("deck.traceButton")
            }

            Spacer(minLength: 4)

            SBSegmentedGroup {
                ForEach(availableSubTabs) { tab in
                    SBSegmentButton(label: tab.rawValue, active: effectiveSubTab == tab) {
                        store.deckSubTab = tab
                        if tab == .logsExec { store.deckExecOutputTarget = nil }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Color.sbSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.sbHairline).frame(height: 1)
        }
    }

    @ViewBuilder
    private func resourceButtons(for target: SwitchboardResourceID) -> some View {
        HStack(spacing: 5) {
            switch target {
            case .container(let id):
                if let c = store.containers.first(where: { $0.id == id }) {
                    let busy = store.isBusy(c.id)
                    let bad = SwitchboardFault.isFaultedState(c.state)
                    if c.running, let port = c.portMappings.first(where: { $0.url != nil }), let url = port.url {
                        Button("Open :\(String(port.hostPort)) ↗") { store.openPort(url, for: target) }
                            .buttonStyle(SBButtonStyle(tone: .plug, compact: true))
                    }
                    Button(c.running ? "Stop" : "Start") {
                        c.running ? store.stop(c) : store.start(c)
                    }
                    .buttonStyle(SBButtonStyle(tone: (!c.running && !bad) ? .primary : .normal, compact: true))
                    .disabled(busy)

                    if confirmRemove {
                        inlineConfirm(label: "Remove \(c.name)?") {
                            confirmRemove = false
                            store.delete(c)
                        }
                    } else {
                        Button("Remove") { confirmRemove = true }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .disabled(busy)
                    }
                }
            case .clusterNode(let cluName, _):
                // Strictly Apple Container 1.8.0: NO node start/stop/restart/delete.
                let busy = store.isBusy("cluster " + cluName)
                Button("Write kubeconfig") { store.writeKubeconfig(cluster: cluName) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy)
            case .cluster(let name):
                let busy = store.isBusy("cluster " + name)
                Button("Write kubeconfig") { store.writeKubeconfig(cluster: name) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy)
                if confirmRemove {
                    inlineConfirm(label: "Delete \(name)?") {
                        confirmRemove = false
                        store.deleteCluster(name)
                    }
                } else {
                    Button("Delete") { confirmRemove = true }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(busy)
                }
            case .machine(let name):
                if let vm = store.machines.first(where: { $0.name == name }) {
                    let busy = store.isBusy("machine " + name)
                    Button(vm.running ? "Stop machine" : "Start machine") {
                        vm.running ? store.stopMachine(name) : store.openMachineInTerminal(name)
                    }
                    .buttonStyle(SBButtonStyle(tone: vm.running ? .normal : .primary, compact: true))
                    .disabled(busy)
                }
            case .image(let ref):
                if let img = store.images.first(where: { ImageReference.sameImage($0.reference, ref) }) {
                    let busy = store.isBusy("image " + img.reference)
                    Button("Run container") { store.openCreate(mode: .run, image: img.reference) }
                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                    Button("Tag") { store.present(.tag(img)) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    if confirmRemove {
                        inlineConfirm(label: "Delete image?") {
                            confirmRemove = false
                            store.delete(img)
                        }
                    } else {
                        Button("Delete") { confirmRemove = true }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .disabled(busy)
                    }
                }
            case .unusedImages:
                let pruneBusy = store.isBusy("prune-images") || store.isBusy("prune-all")
                Button("Prune all unused") {
                    store.confirm(title: "Prune all unused images?", message: "Runs container image prune --all. Active images stay protected.", confirmTitle: "Prune images", destructive: true) {
                        store.pruneImages(all: true)
                    }
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .disabled(store.imageCatalog.unused.isEmpty || pruneBusy || !store.engine.isRunning)
            case .volume(let name):
                let busy = store.isBusy("volume " + name)
                if confirmRemove {
                    inlineConfirm(label: "Delete \(name)?") {
                        confirmRemove = false
                        store.deleteVolume(name)
                    }
                } else {
                    Button("Delete volume") { confirmRemove = true }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(busy)
                }
            case .engine:
                Button("Engine & DNS") { store.present(.engine) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                Button("All \(NativeOperation.all.count) CLI") { store.present(.catalog) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            case .builder:
                let running = store.builderStatus?.running == true
                let busy = store.isBusy("builder")
                let debug = running && store.builderStatus?.debug == true
                Button(running ? "Stop builder" : "Start builder") {
                    running ? store.stopBuilder() : store.startBuilder()
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .disabled(busy || !store.engine.isRunning)
                // `[build] debug` turns debug on for every start, so only config.toml can turn it off then.
                Button(debug ? "Turn off debug" : "Debug endpoints") { store.setBuilderDebug(!debug) }
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    .disabled(busy || !store.engine.isRunning || (debug && store.builderDebugDefault))
                    .help(debug && store.builderDebugDefault
                          ? "Debug is on because config.toml sets [build] debug. Turn it off in Engine."
                          : "builder start --debug: pprof on port 10000 and BuildKit debug on port 10001, without authentication.")
            case .dns:
                Button("Edit defaults") { store.present(.engine) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            case .registry(let host):
                let activeHost = host.isEmpty ? (store.registries.first?.hostname ?? "") : host
                let hasSavedLogin = !activeHost.isEmpty && store.registries.contains(where: { $0.hostname == activeHost })
                if let op = NativeOperation.named("registry login") {
                    Button(hasSavedLogin ? "Add registry…" : "Log in") { store.present(.operation(NativeRequest(op))) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
                if hasSavedLogin {
                    let busy = store.isBusy("registry " + activeHost)
                    Button(busy ? "Logging out…" : "Log out") {
                        store.confirmLogoutRegistry(activeHost)
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy || !store.engine.isRunning)
                }
            case .network(let name):
                Button("+ Run here") { store.openCreate(mode: .run, network: name) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
        .fixedSize()
    }

    private func inlineConfirm(label: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Text(label).font(SBFont.secondaryMedium).foregroundStyle(Color.sbInk)
            Button("Cancel") { confirmRemove = false }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            // Inline confirms are all destructive (remove/delete), so they stay neutral; blue is for safe "go" actions.
            Button("Confirm", action: action)
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.sbControlFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.sbBorder, lineWidth: 1)
        }
    }

    private func stateColor(for status: SBStatusKind) -> Color {
        switch status {
        case .ok: .sbOk
        case .warn: .sbWarn
        case .bad: .sbBad
        case .idle, .none: .sbInk2
        }
    }

    private func resourceStateText(for target: SwitchboardResourceID) -> String {
        if !store.engine.isRunning {
            switch target {
            case .engine:
                switch store.engine {
                case .checking: return "connecting"
                case .missingCLI: return "not installed"
                case .stopped, .running: return "stopped"
                }
            case .builder, .container, .cluster, .clusterNode, .machine:
                return "unknown"
            default:
                return ""
            }
        }
        switch target {
        case .engine: return "running"
        case .builder: return store.builderStatus?.state ?? "stopped"
        case .container(let id): return store.containers.first { $0.id == id }?.state ?? "stopped"
        case .cluster(let name): return store.clusters.first { $0.name == name }?.stateText ?? "stopped"
        case .clusterNode(let clu, let node):
            return store.clusters.first { $0.name == clu }?.nodes.first { $0.name == node }?.state ?? "stopped"
        case .machine(let name): return store.machines.first { $0.name == name }?.state ?? "stopped"
        default: return ""
        }
    }

    private func resourceSubtitle(for target: SwitchboardResourceID) -> String {
        switch target {
        case .container(let id):
            guard let c = store.containers.first(where: { $0.id == id }) else { return "" }
            let net = c.details?.networks.first
            let parts = [net.map { "net \($0.name)" }, net.flatMap { $0.address.isEmpty ? nil : $0.address }, c.status].compactMap { $0 }
            return parts.joined(separator: " · ")
        case .engine:
            return [store.installedVersion, store.systemStatus?.hostArch, store.systemStatus?.hostOS].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .builder:
            return store.builderStatus?.summary ?? "BuildKit"
        case .volume(let name):
            return store.volumeSummaries.first { $0.volume.name == name }?.mountSummary ?? ""
        case .image(let ref):
            return store.images.first { ImageReference.sameImage($0.reference, ref) }?.size ?? ""
        case .cluster(let name):
            return store.clusters.first { $0.name == name }?.kubernetesVersion ?? ""
        case .clusterNode(let clu, let node):
            let addr = store.clusters.first { $0.name == clu }?.nodes.first { $0.name == node }?.addresses.first ?? ""
            return [clu, addr].filter { !$0.isEmpty }.joined(separator: " · ")
        case .machine(let name):
            return store.machines.first { $0.name == name }?.metaSummary ?? ""
        case .network(let name):
            return store.effectiveNetworks.first { $0.name == name }?.subnet ?? ""
        case .dns:
            return "~/.config/container/config.toml"
        case .registry:
            return "macOS Keychain"
        case .unusedImages:
            return "\(store.imageCatalog.unused.count) unreferenced images"
        }
    }

    private func resourceNotice(for target: SwitchboardResourceID) -> (tag: String, message: String, color: Color, bg: Color, line: Color)? {
        switch target {
        case .clusterNode:
            return ("K8S NODE", "Cluster nodes in Apple Container support logs, stats, inspect, and shell only (no node start/stop/restart).", .sbInk2, .sbWell, .sbHairline)
        default:
            return nil
        }
    }
}

// MARK: - Sub-Tab 1: Full-Width Logs + Single-Line Exec Input Underneath

private struct DeckLogsAndExecSplit: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let target: SwitchboardResourceID

    @ViewState<String> private var logText = ""
    @ViewState<String> private var logFilter = ""
    @ViewState<Bool> private var followLogs = false
    @ViewState<Int> private var reloadToken = 0
    @ViewState<UUID> private var logSource = UUID()

    @ViewState<String> private var execDraft = ""
    @ViewState<Bool> private var execBusy = false
    @FocusState private var filterFocused: Bool
    @FocusState private var execFocused: Bool

    private static let execOutputEnd = "deck.execOutputEnd"

    private var showingExecOutput: Bool { store.deckExecOutputTarget == target }

    private struct LogKey: Hashable {
        let id: SwitchboardResourceID
        let follow: Bool
        let reload: Int
        let engineRunning: Bool
    }

    private var execStatus: SwitchboardExecStatus {
        let ctrRunning: Bool = if case .container(let id) = target {
            store.containers.first { $0.id == id }?.running == true
        } else { false }
        let nodeRunning: Bool = if case .clusterNode(let clu, let node) = target {
            store.clusters.first { $0.name == clu }?.nodes.first { $0.name == node }?.running == true
        } else { false }
        let vmRunning: Bool = if case .machine(let name) = target {
            store.machines.first { $0.name == name }?.running == true
        } else { false }
        return SwitchboardExecStatus.evaluate(
            target: target,
            engineRunning: store.engine.isRunning,
            containerRunning: ctrRunning,
            nodeRunning: nodeRunning,
            machineRunning: vmRunning
        )
    }

    private var canExec: Bool { execStatus.available }

    private var logCommandArgs: [String]? {
        switch target {
        case .container(let id):
            return ["logs", "-n", "300"] + (followLogs ? ["--follow"] : []) + [id]
        case .clusterNode(_, let node):
            return ["logs", "-n", "300"] + (followLogs ? ["--follow"] : []) + [node]
        case .builder:
            let bid = store.builderStatus?.id ?? "buildkit"
            return ["logs", "-n", "300"] + (followLogs ? ["--follow"] : []) + [bid]
        case .machine(let name):
            return ["machine", "logs", "-n", "300"] + (followLogs ? ["--follow"] : []) + [name]
        case .engine:
            return ["system", "logs", "--last", "5m"] + (followLogs ? ["--follow"] : [])
        case .cluster(let name):
            if let cp = store.clusters.first(where: { $0.name == name })?.controlPlane {
                return ["logs", "-n", "200"] + (followLogs ? ["--follow"] : []) + [cp.name]
            }
            return nil
        default:
            return nil
        }
    }

    private var logCommandPreview: String {
        guard let args = logCommandArgs else { return "no live log stream for \(target.code)" }
        return "container " + args.map(Command.quote).joined(separator: " ")
    }

    private var filteredLogText: String {
        let q = logFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return logText }
        return logText.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.localizedCaseInsensitiveContains(q) }
            .joined(separator: "\n")
    }

    private var execPresets: [String] {
        switch target {
        case .clusterNode: return ["crictl ps", "uptime", "df -h"]
        case .machine: return ["uname -a", "uptime", "df -h"]
        default: return ["ps", "env", "df -h", "uptime"]
        }
    }

    private var execPlaceholder: String {
        let hints = execPresets.prefix(3).joined(separator: ", ")
        return "Run in \(store.displayName(for: target)) · \(hints)"
    }

    var body: some View {
        let entries = Array((store.execHistory[target] ?? []).suffix(6))

        VStack(spacing: 0) {
            // Top bar for Logs or temporary Command Output
            HStack(spacing: 6) {
                if showingExecOutput {
                    Button {
                        store.deckExecOutputTarget = nil
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .semibold))
                                .accessibilityHidden(true)
                            Text("Back to logs")
                        }
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .accessibilityIdentifier("deck.backToLogs")

                    Text("Command output · \(store.displayName(for: target))")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let latest = entries.last {
                        Button {
                            store.copy(latest.output)
                            store.showToast("Copied command output")
                        } label: {
                            Image(systemName: "doc.on.doc").font(.system(size: 11))
                        }
                        .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                        .help("Copy latest output")
                        .accessibilityLabel("Copy latest output")
                    }
                } else {
                    Text("$").font(SBFont.monoSmallMedium).foregroundStyle(Color.sbAccent)
                    Text(logCommandPreview)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !entries.isEmpty {
                        Button("Command output") { store.deckExecOutputTarget = target }
                            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                            .help("Show recent command output")
                    }
                    TextField(
                        "Filter logs",
                        text: $logFilter,
                        prompt: Text("Filter logs…").foregroundStyle(Color.sbPlaceholder)
                    )
                    .textFieldStyle(.plain)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk)
                    .focused($filterFocused)
                    .help("Filter logs (⌘F)")
                    .padding(.horizontal, 6).frame(width: 132, height: 21)
                    .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1)
                    }
                    .sbFocusRing(filterFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Button(followLogs ? "FOLLOW" : "TAIL") { followLogs.toggle() }
                        .buttonStyle(SBButtonStyle(tone: followLogs ? .primary : .normal, compact: true))
                        .help("Toggle streaming follow (--follow)")
                        .disabled(!store.engine.isRunning)
                    Button { reloadToken += 1 } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11)) }
                        .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                        .help("Reload logs")
                        .accessibilityLabel("Reload logs")
                        .disabled(!store.engine.isRunning)
                    Button { store.copy(filteredLogText); store.showToast("Copied logs") } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    .help("Copy logs")
                    .accessibilityLabel("Copy logs")
                    .disabled(filteredLogText.isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.sbWell)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            // Full-width Logs or temporary Command Output
            if showingExecOutput {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if entries.isEmpty && !execBusy {
                                Text("No command output yet.")
                                    .font(SBFont.secondary)
                                    .foregroundStyle(Color.sbInk2)
                            } else {
                                // Oldest first, like a terminal: the input line sits below this
                                // list, and the view scrolls to the newest entry (see below).
                                ForEach(entries) { entry in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("> \(entry.command)")
                                                .font(SBFont.monoMedium)
                                                .foregroundStyle(Color.sbAccent)
                                            if entry.exitCode != 0 {
                                                HStack(spacing: 4) {
                                                    SBStatusGlyph(status: .bad, size: 8, decorative: true)
                                                    Text(SwitchboardFault.exitLabel(entry.exitCode))
                                                        .font(SBFont.secondaryMedium)
                                                        .foregroundStyle(Color.sbBad)
                                                }
                                            }
                                        }
                                        Text(entry.output)
                                            .font(SBFont.mono)
                                            .foregroundStyle(Color.sbInk)
                                            .textSelection(.enabled)
                                            .padding(.leading, 9)
                                            .overlay(alignment: .leading) {
                                                Rectangle().fill(Color.sbRail).frame(width: 1)
                                            }
                                    }
                                }
                            }
                            if execBusy {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text("Running command…")
                                        .font(SBFont.secondary)
                                        .foregroundStyle(Color.sbInk2)
                                }
                            }
                            Color.clear.frame(height: 0).id(Self.execOutputEnd)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    // Open at the newest entry. Unlike `scrollTo` in `onAppear`, this does not
                    // depend on the content having been laid out yet.
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.sbWell)
                    .onChange(of: entries.last?.id) { _, _ in
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(Self.execOutputEnd, anchor: .bottom) }
                    }
                    .onChange(of: execBusy) { _, _ in
                        proxy.scrollTo(Self.execOutputEnd, anchor: .bottom)
                    }
                }
            } else {
                LogTextView(
                    text: filteredLogText,
                    source: "\(logSource.uuidString):\(logFilter)",
                    followsEnd: true,
                    showLineChrome: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.sbWell)
                .overlay {
                    if !store.engine.isRunning {
                        Text("Engine is stopped — start Apple Container to stream logs.")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                    } else if filteredLogText.isEmpty {
                        Text("No log output for \(store.displayName(for: target)).")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                    }
                }
            }

            // Single Exec input line directly under the logs
            if canExec {
                HStack(spacing: 7) {
                    Text(">")
                        .font(SBFont.monoMedium)
                        .foregroundStyle(Color.sbAccent)
                        .accessibilityHidden(true)
                    TextField(
                        "Command",
                        text: $execDraft,
                        prompt: Text(execPlaceholder).foregroundStyle(Color.sbPlaceholder)
                    )
                    .textFieldStyle(.plain)
                    .font(SBFont.mono)
                    .foregroundStyle(Color.sbInk)
                    .focused($execFocused)
                    .disabled(execBusy)
                    .onSubmit { runExec(execDraft) }
                    .accessibilityIdentifier("deck.execInput")

                    Menu {
                        ForEach(execPresets, id: \.self) { cmd in
                            Button(cmd) { runExec(cmd) }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Probes")
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(execBusy)
                    .help("Quick probe commands")

                    if execBusy {
                        ProgressView().controlSize(.mini)
                    }

                    Button("Run ↵") { runExec(execDraft) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(execBusy || execDraft.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button("Terminal ↗") { openTerminal() }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .help("Open interactive shell in Terminal.app")
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Color.sbSurface)
                .overlay(alignment: .top) { Rectangle().fill(execFocused ? Color.sbAccent : Color.sbHairline).frame(height: execFocused ? 1.5 : 1) }
            } else {
                HStack(spacing: 6) {
                    Text(execStatus.unavailableMessage)
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Color.sbSurface)
                .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
            }
        }
        .onChange(of: store.findRequest) { _, request in
            guard request.command == .focus else { return }
            if showingExecOutput {
                store.deckExecOutputTarget = nil
                // The filter field only exists once the logs are back on screen.
                Task { @MainActor in filterFocused = true }
            } else {
                filterFocused = true
            }
        }
        .task(id: LogKey(id: target, follow: followLogs, reload: reloadToken, engineRunning: store.engine.isRunning)) {
            await loadLogs()
        }
    }

    private func runExec(_ cmd: String) {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canExec, !execBusy else { return }
        execDraft = ""
        store.deckExecOutputTarget = target
        execBusy = true
        Task {
            defer { execBusy = false }
            await store.runInlineExec(for: target, rawCommand: trimmed)
        }
    }

    private func openTerminal() {
        switch target {
        case .container(let id):
            if let c = store.containers.first(where: { $0.id == id }) { store.openShell(c) }
        case .clusterNode(_, let node):
            store.openNodeShell(node)
        case .machine(let name):
            store.openMachineInTerminal(name)
        default: break
        }
    }

    private static let kept = 1_000_000
    private func loadLogs() async {
        logText = ""; logSource = UUID()
        guard store.engine.isRunning else { return }
        if SnapshotMode.isSampleMode {
            logText = SnapshotSampleData.logs(for: target)
            return
        }
        guard let args = logCommandArgs else { return }
        let (chunks, sink) = AsyncStream.makeStream(of: String.self)
        let reader = Task {
            for await chunk in chunks {
                logText += chunk
                if logText.utf16.count > Self.kept {
                    logText = "[Earlier lines dropped]\n" + String(logText.suffix(Self.kept / 2))
                }
            }
        }
        let command = store.config.nativeCommand(args)
        let limit: UInt64 = followLogs ? 256 * 1_048_576 : Runner.outputLimit
        do { _ = try await Runner.run(command, timeout: followLogs ? 86_400 : 20, outputLimit: limit) { sink.yield($0) } }
        catch { if !Task.isCancelled { sink.yield("\n" + error.localizedDescription + "\n") } }
        sink.finish(); await reader.value
    }
}

// MARK: - Sub-Tab 2: Overview (Masked Env Toggle + Mounts + Connected Neighbors)

private struct DeckOverviewPane: View {
    private struct OverviewRow: Identifiable {
        let key: String
        let value: String
        var valueColor: Color = .sbInk
        var meterFraction: Double? = nil
        var helpText: String? = nil
        var id: String { key }
    }

    @Environment(Store.self) private var store
    let target: SwitchboardResourceID
    @ViewState<Bool> private var showEnvValues = false

    var body: some View {
        if case .network(let netName) = target {
            NetworkOverviewPane(networkName: netName)
        } else {
            standardOverviewBody
        }
    }

    @ViewBuilder
    private var standardOverviewBody: some View {
        let trace = SwitchboardTrace.compute(
            origin: target,
            containers: store.containers,
            networks: store.networks,
            volumes: store.volumes,
            images: store.images,
            clusters: store.clusters,
            machines: store.machines,
            builder: store.builderStatus,
            dnsDomains: store.dnsDomains,
            registries: store.registries
        )

        ScrollView {
            HStack(alignment: .top, spacing: 16) {
                // Column 1: Runtime details
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SBSectionHeader("Runtime details")
                        Spacer(minLength: 0)
                    }
                    .frame(height: 22)
                    ForEach(leftRows(for: target)) { row in
                        overviewRowView(row)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Column 2: Limits & Environment (masked with Show/Hide toggle) or resource-specific list
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SBSectionHeader(middleTitle(for: target))
                        Spacer()
                        if hasEnv(for: target) {
                            Button(showEnvValues ? "Hide values" : "Show values") {
                                showEnvValues.toggle()
                            }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        }
                    }
                    .frame(height: 22)

                    if target == .unusedImages {
                        ForEach(store.imageCatalog.unused) { img in
                            HStack(spacing: 6) {
                                Text(store.displayName(for: .image(img.reference)))
                                    .font(SBFont.rowName)
                                    .foregroundStyle(Color.sbInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(img.size).font(SBFont.monoSmall).foregroundStyle(Color.sbInk2)
                                Button("Run") { store.openCreate(mode: .run, image: img.reference) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                            .padding(.vertical, 3)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                        }
                    } else if case .registry = target, !store.registries.isEmpty {
                        ForEach(store.registries) { reg in
                            let busy = store.isBusy("registry " + reg.hostname)
                            HStack(spacing: 8) {
                                Text(reg.hostname)
                                    .font(SBFont.rowName)
                                    .foregroundStyle(Color.sbInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(reg.username.isEmpty ? "authenticated" : reg.username)
                                    .font(SBFont.monoSmall)
                                    .foregroundStyle(Color.sbInk2)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button(busy ? "Logging out…" : "Log out") {
                                    store.confirmLogoutRegistry(reg.hostname)
                                }
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .disabled(busy || !store.engine.isRunning)
                            }
                            .padding(.vertical, 3)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                        }
                    } else {
                        ForEach(middleRows(for: target), id: \.0) { row in
                            overviewKVRow(key: row.0, value: row.1, valueColor: row.2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Column 3: Connected on Switchboard + extra actions
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SBSectionHeader("Connected on Switchboard")
                        Spacer(minLength: 0)
                    }
                    .frame(height: 22)

                    if trace.links.isEmpty {
                        Text("No direct links detected.")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                    } else {
                        FlowWrap(spacing: 5) {
                            ForEach(trace.links) { link in
                                let parts = link.readableParts
                                SBPillButton(active: false) {
                                    store.focus(link.id, forceTrace: true)
                                } label: {
                                    HStack(spacing: 4) {
                                        SBIcon(kind: store.iconKind(for: link.id), size: 11, color: .sbInk2)
                                        if !parts.prefix.isEmpty {
                                            Text(parts.prefix).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                                        }
                                        Text(parts.target).font(SBFont.monoSmall).foregroundStyle(Color.sbInk)
                                        if !parts.suffix.isEmpty {
                                            Text(parts.suffix).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    extraActions(for: target)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onChange(of: target) { _, _ in showEnvValues = false }
    }

    @ViewBuilder
    private func overviewRowView(_ row: OverviewRow) -> some View {
        let base = HStack(alignment: .top, spacing: 8) {
            HStack(spacing: 4) {
                Text(row.key)
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if row.helpText != nil {
                    Image(systemName: "info.circle")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color.sbInk2)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 100, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text(row.value)
                    .font(SBFont.mono)
                    .foregroundStyle(row.valueColor)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHint(row.helpText ?? "")
                if let fraction = row.meterFraction {
                    SBUsageBar(fraction: fraction)
                }
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

        if let helpText = row.helpText {
            base.help(helpText)
        } else {
            base
        }
    }

    private func overviewKVRow(key: String, value: String, valueColor: Color = .sbInk) -> some View {
        overviewRowView(OverviewRow(key: key, value: value, valueColor: valueColor))
    }

    private func hasEnv(for target: SwitchboardResourceID) -> Bool {
        guard case .container(let id) = target,
              let env = store.containers.first(where: { $0.id == id })?.details?.environment else { return false }
        return !env.isEmpty
    }

    private func middleTitle(for target: SwitchboardResourceID) -> String {
        switch target {
        case .container: "Limits & environment"
        case .volume: "Mounts & driver"
        case .network: "Members"
        case .unusedImages: "Unreferenced images"
        default: "Configuration"
        }
    }

    private func leftRows(for target: SwitchboardResourceID) -> [OverviewRow] {
        let name = store.displayName(for: target)
        switch target {
        case .container(let id):
            guard store.engine.isRunning, let c = store.containers.first(where: { $0.id == id }) else {
                return [
                    .init(key: "name", value: name),
                    .init(key: "kind", value: "CTR"),
                    .init(key: "state", value: store.engine.isRunning ? "stopped" : "unknown", valueColor: .sbInk2)
                ]
            }
            let net = c.details?.networks.first
            return [
                .init(key: "name", value: c.name),
                .init(key: "kind", value: "CTR"),
                .init(key: "state", value: c.state, valueColor: c.running ? .sbOk : (SwitchboardFault.isFaultedState(c.state) ? .sbBad : .sbInk2)),
                .init(key: "address", value: net?.address.isEmpty == false ? net!.address : "—"),
                .init(key: "network", value: net?.name ?? "default"),
                .init(key: "platform", value: c.details?.platform.isEmpty == false ? c.details!.platform : "linux/arm64", valueColor: .sbInk2)
            ]
        case .volume(let vName):
            let summary = store.volumeSummaries.first { $0.volume.name == vName }
            let driverParts = [summary?.volume.driver, summary?.volume.format].compactMap { $0 }.filter { !$0.isEmpty }
            let kindLabel = driverParts.isEmpty ? "VOL" : "VOL (\(driverParts.joined(separator: " / ")))"
            return [
                .init(key: "name", value: vName),
                .init(key: "kind", value: kindLabel),
                .init(key: "status", value: summary?.isMounted == true ? "mounted" : "unused", valueColor: summary?.isMounted == true ? .sbOk : .sbInk2),
                .init(key: "summary", value: summary?.mountSummary ?? "—"),
                .init(
                    key: "used",
                    value: summary?.volume.usageSummary ?? "—",
                    valueColor: summary?.volume.usedBytes != nil ? .sbInk : .sbInk2,
                    meterFraction: summary?.volume.usageFraction,
                    helpText: VolumeRecord.allocatedBlocksNote
                )
            ]
        case .network(let netName):
            let net = store.effectiveNetworks.first { $0.name == netName }
            let leaseCount = net.map(store.ipv4Leases(on:)) ?? 0
            let ipsUsedValue: String = {
                if let total = net?.usableIPv4Hosts { return "\(leaseCount) / \(total)" }
                return "\(leaseCount)"
            }()
            let ipv6Text = net?.ipv6Subnet.isEmpty == false ? net!.ipv6Subnet : "—"
            let pluginText = net?.plugin.isEmpty == false ? net!.plugin : "—"
            let createdText = net?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "—"
            let builtin = net?.isBuiltin ?? (netName == "default")
            return [
                .init(key: "mode", value: net?.mode.isEmpty == false ? net!.mode : "—"),
                .init(key: "IPv4 subnet", value: net?.subnet.isEmpty == false ? net!.subnet : "—"),
                .init(key: "gateway", value: net?.gateway.isEmpty == false ? net!.gateway : "—"),
                .init(key: "IPv6 subnet", value: ipv6Text, valueColor: ipv6Text == "—" ? .sbInk2 : .sbInk),
                .init(
                    key: "IPs used",
                    value: ipsUsedValue,
                    valueColor: .sbInk,
                    meterFraction: net?.ipPoolFraction(used: leaseCount)
                ),
                .init(key: "created", value: createdText, valueColor: .sbInk2),
                .init(key: "plugin", value: pluginText, valueColor: .sbInk2),
                .init(key: "builtin", value: builtin ? "yes" : "no", valueColor: .sbInk2)
            ]
        case .image(let ref):
            let img = store.images.first { ImageReference.sameImage($0.reference, ref) }
            return [
                .init(key: "reference", value: img?.reference ?? ref),
                .init(key: "kind", value: "IMG"),
                .init(key: "size", value: img?.size ?? "—"),
                .init(key: "digest", value: ImageReference.shortDigest(img?.digest ?? ""), valueColor: .sbInk2),
                .init(key: "created", value: img?.created?.formatted(date: .abbreviated, time: .shortened) ?? "—", valueColor: .sbInk2)
            ]
        case .engine:
            return [
                .init(key: "runtime", value: "Apple Container"),
                .init(key: "version", value: store.installedVersion ?? "—"),
                .init(key: "state", value: store.engine.isRunning ? "running" : "stopped", valueColor: store.engine.isRunning ? .sbOk : .sbBad),
                .init(key: "host", value: store.systemStatus?.hostOS ?? "macOS 27", valueColor: .sbInk2),
                .init(key: "cli", value: store.config.container, valueColor: .sbInk2)
            ]
        case .builder:
            let b = store.engine.isRunning ? store.builderStatus : nil
            let bState = store.engine.isRunning ? (b?.state ?? "stopped") : "unknown"
            return [
                .init(key: "name", value: b?.id ?? "buildkit"),
                .init(key: "kind", value: "BLD (BuildKit)"),
                .init(key: "state", value: bState, valueColor: b?.running == true ? .sbOk : .sbInk2),
                .init(key: "resources", value: b.map { "\($0.cpus) CPU · \(SystemDiskUsage.formatCompact($0.memoryBytes))" } ?? "—"),
                .init(key: "image", value: b?.image ?? "—", valueColor: .sbInk2),
                b?.running == true && b?.debug == true
                    ? .init(key: "debug", value: "on · pprof \(b?.ip ?? ""):10000 · BuildKit :10001 · no auth", valueColor: .sbWarn)
                    : .init(key: "debug", value: store.builderDebugDefault ? "on at next start ([build] debug)" : "off", valueColor: .sbInk2)
            ]
        default:
            return [
                .init(key: "name", value: name),
                .init(key: "kind", value: target.code)
            ]
        }
    }

    private func middleRows(for target: SwitchboardResourceID) -> [(String, String, Color)] {
        switch target {
        case .container(let id):
            guard let c = store.containers.first(where: { $0.id == id }) else { return [] }
            var rows: [(String, String, Color)] = [
                ("resources", c.status, .sbInk),
                ("image", c.image, .sbInk)
            ]
            if let d = c.details {
                if !d.command.isEmpty {
                    rows.append(("cmd", d.command.map(Command.quote).joined(separator: " "), .sbInk2))
                }
                for entry in d.environment {
                    let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                    let k = parts.first ?? entry
                    let v = parts.count > 1 ? parts[1] : ""
                    rows.append((k, showEnvValues ? v : "••••••••", showEnvValues ? .sbInk : .sbInk2))
                }
            }
            return rows
        case .volume(let vName):
            guard let summary = store.volumeSummaries.first(where: { $0.volume.name == vName }) else { return [] }
            var rows: [(String, String, Color)] = [
                ("driver", summary.volume.driver, .sbInk),
                ("attached", summary.mountSummary, .sbInk)
            ]
            if !summary.volume.source.isEmpty { rows.append(("source", summary.volume.source, .sbInk2)) }
            for m in summary.mounts {
                rows.append((m.containerName, "\(m.destination) (\(m.readOnly ? "ro" : "rw"))", .sbInk))
            }
            return rows
        case .dns:
            return [
                ("domain", store.dnsDefaults.domain.isEmpty ? "default" : store.dnsDefaults.domain, .sbInk),
                ("nameservers", store.dnsDefaults.nameservers.isEmpty ? "macOS system" : store.dnsDefaults.nameservers.joined(separator: ", "), .sbInk),
                ("config", ContainerDNSDefaults.configFile().path, .sbInk2)
            ]
        case .registry:
            if store.registries.isEmpty {
                return [("logins", "None configured", .sbInk2), ("cli", "container registry login <host>", .sbAccent)]
            }
            return store.registries.map { ($0.hostname, $0.username.isEmpty ? "authenticated" : $0.username, .sbInk) }
        default:
            return [
                ("platform", "linux/arm64 (Apple Container \(store.installedVersion ?? ReleaseVersion.minimumSupported))", .sbInk2),
                ("inspect", inspectCommandString(for: target), .sbAccent)
            ]
        }
    }

    @ViewBuilder
    private func extraActions(for target: SwitchboardResourceID) -> some View {
        switch target {
        case .container(let id):
            if let c = store.containers.first(where: { $0.id == id }) {
                HStack(spacing: 6) {
                    Button("Commit to image") { store.present(.commit(c)) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Export tar") { store.export(c) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Copy context") { store.copyAgentContext(for: c.id) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
                .padding(.top, 4)
            }
        case .image(let ref):
            if let img = store.images.first(where: { ImageReference.sameImage($0.reference, ref) }) {
                HStack(spacing: 6) {
                    Button("Save archive") { store.save([img]) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Copy ref") { store.copy(img.reference); store.showToast("Copied \(img.reference)") }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
                .padding(.top, 4)
            }
        default:
            EmptyView()
        }
    }
}

private struct NetworkOverviewPane: View {
    @Environment(Store.self) private var store
    @Environment(\.colorSchemeContrast) private var contrast
    let networkName: String

    private struct QueryKey: Hashable {
        let networkName: String
        let range: StatsTimeRange
        let revision: Int
        let memberIDs: [String]
    }

    @ViewState<StatsTimeRange> private var selectedRange: StatsTimeRange = .oneHour
    @ViewState<NetworkTrafficSummary> private var summary: NetworkTrafficSummary = .empty(networkName: "", range: .oneHour)
    @ViewState<StatsHoverModel> private var hoverModel = StatsHoverModel()

    private var separatorColor: Color { contrast == .increased ? .sbBorder : .sbHairline }

    var body: some View {
        let net = store.effectiveNetworks.first { $0.name == networkName }
        let leaseCount = net.map(store.ipv4Leases(on:)) ?? 0
        let members = store.containers(on: networkName)
        let memberIDs = members.map(\.id)
        let liveRate = store.networkLiveRate(for: networkName)
        let displayLiveRx = SnapshotMode.isSampleMode ? (liveRate.rx > 0 ? liveRate.rx : summary.liveRxRate) : liveRate.rx
        let displayLiveTx = SnapshotMode.isSampleMode ? (liveRate.tx > 0 ? liveRate.tx : summary.liveTxRate) : liveRate.tx

        HStack(spacing: 0) {
            // Left column: Network runtime details
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    SBSectionHeader("Runtime details")
                        .frame(height: 20)
                    detailRow("mode", net?.mode.isEmpty == false ? net!.mode : "—")
                    detailRow("IPv4 subnet", net?.subnet.isEmpty == false ? net!.subnet : "—")
                    detailRow("gateway", net?.gateway.isEmpty == false ? net!.gateway : "—")
                    detailRow("IPv6 subnet", net?.ipv6Subnet.isEmpty == false ? net!.ipv6Subnet : "—", muted: net?.ipv6Subnet.isEmpty ?? true)
                    detailRow(
                        "IPs used",
                        net?.usableIPv4Hosts.map { "\(leaseCount) / \($0)" } ?? "\(leaseCount)",
                        meterFraction: net?.ipPoolFraction(used: leaseCount)
                    )
                    detailRow("created", net?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "—", muted: true)
                    detailRow("plugin", net?.plugin.isEmpty == false ? net!.plugin : "—", muted: true)
                    detailRow("builtin", (net?.isBuiltin ?? (networkName == "default")) ? "yes" : "no", muted: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .frame(minWidth: 230, idealWidth: 270, maxWidth: 310)

            Rectangle().fill(separatorColor).frame(width: 1)

            // Middle column: Aggregated Traffic chart (reuses Stats tab's range picker, chart, and crosshair)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    SBSectionHeader("Traffic")
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("↓\(StatsHistory.formatRate(displayLiveRx))")
                            .font(SBFont.monoSmallMedium)
                            .foregroundStyle(Color.sbAccent)
                        Text("↑\(StatsHistory.formatRate(displayLiveTx))")
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                    }
                    .fixedSize()
                    .help("Live combined rate across running members on \(networkName)")
                    Spacer(minLength: 6)
                    StatsRangePicker(selectedRange: $selectedRange) { _ in
                        hoverModel.clear()
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.sbWell)

                Rectangle().fill(separatorColor).frame(height: 1)

                StatsNetworkChartView(
                    series: summary.series,
                    hoverModel: hoverModel,
                    compact: true,
                    title: "THROUGHPUT (\(selectedRange.rawValue))",
                    emptyLabel: members.isEmpty
                        ? "No containers attached to \(networkName)."
                        : (!store.statsRetention.isEnabled && !SnapshotMode.isSampleMode
                           ? "Stats history is turned off in Settings. Enable retention to chart network traffic."
                           : "No traffic recorded in the last \(selectedRange.longLabel)."),
                    tooltipMode: .networkOnly
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(separatorColor).frame(width: 1)

            // Right column: Top talkers sorted by traffic in the selected range
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    SBSectionHeader("Top talkers")
                    Spacer(minLength: 4)
                    if summary.totalBytes > 0 {
                        Text("↓\(StatsHistory.formatBytesCompact(summary.totalRxBytes)) ↑\(StatsHistory.formatBytesCompact(summary.totalTxBytes))")
                            .font(SBFont.chartAxis)
                            .foregroundStyle(Color.sbInk3)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Color.sbWell)

                Rectangle().fill(separatorColor).frame(height: 1)

                ScrollView {
                    if summary.topTalkers.isEmpty && members.isEmpty {
                        Text("No containers attached to \(networkName).")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    } else {
                        let list = summary.topTalkers.isEmpty
                            ? members.map {
                                NetworkTrafficMember(
                                    containerID: $0.id,
                                    containerName: $0.name,
                                    running: $0.running,
                                    networkCount: NetworkTrafficAggregator.networkCount(for: $0)
                                )
                            }
                            : summary.topTalkers
                        VStack(spacing: 0) {
                            ForEach(list) { talker in
                                let ctr = members.first { $0.id == talker.containerID }
                                NetworkTalkerRow(
                                    member: talker,
                                    container: ctr,
                                    networkName: networkName,
                                    networkTotalBytes: summary.totalBytes
                                )
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            }
            .frame(minWidth: 240, idealWidth: 310, maxWidth: 370)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: QueryKey(
            networkName: networkName,
            range: selectedRange,
            revision: store.statsHistoryRevision,
            memberIDs: memberIDs
        )) {
            if SnapshotMode.isSampleMode, let override = store.snapshotNetworkRange, selectedRange != override {
                selectedRange = override
                return
            }
            let loaded = await store.queryNetworkTraffic(networkName: networkName, range: selectedRange)
            if !Task.isCancelled {
                summary = loaded
            }
        }
        .onChange(of: store.snapshotNetworkRange) { _, next in
            guard SnapshotMode.isSampleMode, let next else { return }
            hoverModel.clear()
            selectedRange = next
        }
        .onChange(of: networkName) { _, _ in
            hoverModel.clear()
        }
    }

    private func detailRow(_ key: String, _ value: String, muted: Bool = false, meterFraction: Double? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(value)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(muted ? Color.sbInk2 : Color.sbInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let meterFraction {
                    SBUsageBar(fraction: meterFraction)
                }
            }
        }
        .padding(.vertical, 3)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }
}

private struct NetworkTalkerRow: View {
    @Environment(Store.self) private var store
    let member: NetworkTrafficMember
    let container: ContainerRow?
    let networkName: String
    let networkTotalBytes: Double
    @ViewState<Bool> private var hovering = false
    @FocusState private var rowFocused: Bool

    var body: some View {
        let id = SwitchboardResourceID.container(member.containerID)
        let attachment = container?.details?.networks.first { $0.name == networkName }
        let ipv4 = attachment?.address.isEmpty == false ? attachment!.address : "—"
        let share = member.share(of: networkTotalBytes)
        let bytesLabel: String = member.totalBytes > 0
            ? "↓\(StatsHistory.formatBytesCompact(member.rxBytes)) ↑\(StatsHistory.formatBytesCompact(member.txBytes))"
            : "0 B"
        let infoTooltip: String = {
            var lines: [String] = ["\(member.containerName) (\(member.running ? "running" : "stopped"))"]
            if ipv4 != "—" { lines.append("IPv4: \(ipv4)") }
            if let mac = attachment?.macAddress, !mac.isEmpty { lines.append("MAC: \(mac)") }
            if let host = attachment?.hostname, !host.isEmpty { lines.append("Hostname: \(host)") }
            if let sharedTip = member.sharedNetworksTooltip { lines.append(sharedTip) }
            return lines.joined(separator: "\n")
        }()

        Button {
            store.focus(id, forceTrace: true)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    SBStatusGlyph(status: store.statusKind(for: id), size: 7.5, decorative: true)
                    Text(member.containerName)
                        .font(SBFont.rowName)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let sharedLabel = member.sharedNetworksLabel {
                        Text(sharedLabel)
                            .font(SBFont.chartAxis)
                            .foregroundStyle(Color.sbInk3)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .frame(height: 15)
                            .background(Color.sbControlFill, in: Capsule())
                            .fixedSize()
                            .help(member.sharedNetworksTooltip ?? sharedLabel)
                    }
                    Spacer(minLength: 4)
                    Text(bytesLabel)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(member.totalBytes > 0 ? Color.sbInk : Color.sbInk3)
                        .lineLimit(1)
                        .fixedSize()
                }
                HStack(spacing: 6) {
                    SBUsageBar(fraction: share)
                        .frame(maxWidth: .infinity)
                    Text(ipv4)
                        .font(SBFont.chartAxis)
                        .foregroundStyle(Color.sbInk3)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.leading, 12.5)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
            .background(hovering ? Color.sbHover : Color.clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .sbFocusRing(rowFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($rowFocused)
        .focusEffectDisabled()
        .help(infoTooltip)
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }
}

// MARK: - Sub-Tab 3: Stats

private struct DeckStatsPane: View {
    @Environment(Store.self) private var store
    let target: SwitchboardResourceID

    var body: some View {
        switch target {
        case .container(let id):
            let ctr = store.containers.first { $0.id == id }
            ContainerStatsView(
                id: id,
                name: ctr?.name ?? id,
                running: store.engine.isRunning && (ctr?.running == true),
                cpuCores: store.configuredCPUs(for: target),
                memoryLimitBytes: store.configuredMemoryLimitBytes(for: target),
                isClusterNode: false
            )
        case .clusterNode(let cluName, let nodeName):
            let node = store.clusters.first { $0.name == cluName }?.nodes.first { $0.name == nodeName }
            ContainerStatsView(
                id: nodeName,
                name: nodeName,
                running: store.engine.isRunning && (node?.running == true),
                cpuCores: store.configuredCPUs(for: target),
                memoryLimitBytes: nil,
                isClusterNode: true
            )
        default:
            Text("Statistics are available for containers and Kubernetes cluster nodes.")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Sub-Tab 4: Files

private struct DeckFilesPane: View {
    @Environment(Store.self) private var store
    let target: SwitchboardResourceID

    var body: some View {
        if case .container(let id) = target, let c = store.containers.first(where: { $0.id == id }) {
            ContainerFilesView(container: c)
                .padding(.horizontal, 12).padding(.vertical, 8)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("$ container copy <id>:<path> ./ · browsed via ls -1Ap on running containers")
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .padding(.bottom, 4)
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

                    switch target {
                    case .engine, .dns:
                        let cfg = ContainerDNSDefaults.configFile()
                        fileRow(path: cfg.path, detail: "DNS defaults (container.dns)", actionLabel: "Reveal") {
                            store.reveal(cfg.path)
                        }
                        if let root = store.systemStatus?.appRoot, !root.isEmpty {
                            fileRow(path: root, detail: "Apple Container application root", actionLabel: "Reveal") {
                                store.reveal(root)
                            }
                        }
                    case .volume(let name):
                        if let summary = store.volumeSummaries.first(where: { $0.volume.name == name }) {
                            if !summary.volume.source.isEmpty {
                                fileRow(path: summary.volume.source, detail: summary.mountSummary, actionLabel: "Reveal") {
                                    store.reveal(summary.volume.source)
                                }
                            }
                            ForEach(summary.mounts, id: \.containerID) { m in
                                fileRow(path: "\(m.containerName):\(m.destination)", detail: m.readOnly ? "read-only mount" : "read-write mount", actionLabel: "Browse") {
                                    store.focus(.container(m.containerID), subTab: .files, forceTrace: true)
                                }
                            }
                        }
                    default:
                        Text("Select a running container to browse, download, or upload files with container copy.")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }

    private func fileRow(path: String, detail: String, actionLabel: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(path).font(SBFont.monoMedium).foregroundStyle(Color.sbInk).lineLimit(1).truncationMode(.middle)
            Text(detail).font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1)
            Spacer()
            Button(actionLabel, action: action).buttonStyle(SBButtonStyle(tone: .normal, compact: true))
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }
}

// MARK: - Sub-Tab 5: Inspect JSON

private func inspectCommandArgs(for target: SwitchboardResourceID) -> [String] {
    switch target {
    case .container(let id): return ["inspect", id]
    case .clusterNode(_, let node): return ["inspect", node]
    case .image(let ref): return ["image", "inspect", ref]
    case .volume(let name): return ["volume", "inspect", name]
    case .network(let name): return ["network", "inspect", name]
    case .machine(let name): return ["machine", "inspect", name]
    case .cluster: return ["cluster", "list", "--format", "json"]
    case .builder: return ["builder", "status", "--format", "json"]
    case .dns: return ["system", "property", "list", "--format", "json"]
    case .registry: return ["registry", "list", "--format", "json"]
    case .engine: return ["system", "status", "--format", "json"]
    case .unusedImages: return ["image", "list", "--format", "json"]
    }
}

private func inspectCommandString(for target: SwitchboardResourceID) -> String {
    "container " + inspectCommandArgs(for: target).map(Command.quote).joined(separator: " ")
}

private struct DeckInspectPane: View {
    @Environment(Store.self) private var store
    let target: SwitchboardResourceID
    @ViewState<String> private var rawJSON = ""
    @ViewState<Bool> private var agentBundle = false
    @ViewState<Int?> private var currentMatch: Int? = nil
    @FocusState private var searchFocused: Bool

    private var isContainer: Bool {
        if case .container = target { return true }
        return false
    }

    private var query: String { store.inspectQuery }

    private var displayedJSON: String {
        if agentBundle, case .container(let id) = target {
            return store.topology.agentContextJSON(for: id)
        }
        return rawJSON
    }

    var body: some View {
        let json = displayedJSON
        let matches = TextSearch.ranges(of: query, in: json)
        let current = Self.resolved(currentMatch, count: matches.count)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("$ " + inspectCommandString(for: target))
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if isContainer {
                    SBSegmentedGroup {
                        SBSegmentButton(label: "Raw JSON", active: !agentBundle) { agentBundle = false }
                        SBSegmentButton(label: "Agent context", active: agentBundle) { agentBundle = true }
                    }
                }
                searchField(matchCount: matches.count, current: current)
                Button("Copy JSON") {
                    store.copy(json)
                    store.showToast("Copied JSON for \(store.displayName(for: target))")
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.sbWell)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            LogTextView(
                text: json,
                source: "\(target.id):\(agentBundle)",
                followsEnd: false,
                showLineChrome: false,
                highlights: matches,
                currentHighlight: current
            )
            .overlay {
                if json.isEmpty {
                    Text("Reading JSON…")
                        .font(SBFont.mono)
                        .foregroundStyle(Color.sbInk2)
                }
            }

            if let current, let path = JSONPath.at(utf16Offset: matches[current].location, in: json) {
                matchPathBar(path)
            }
        }
        .background(Color.sbWell)
        // The query lives in the Store, so it stays across resources and sub-tabs.
        .onChange(of: target) { _, _ in agentBundle = false; currentMatch = nil }
        .onChange(of: store.inspectQuery) { _, _ in currentMatch = nil }
        .onChange(of: store.findRequest) { _, request in
            switch request.command {
            case .focus: searchFocused = true
            case .next: step(1)
            case .previous: step(-1)
            }
        }
        .task(id: "\(target.id):\(store.changeCount)") {
            rawJSON = ""
            if SnapshotMode.isSampleMode {
                rawJSON = SnapshotSampleData.inspectJSON(for: target)
                return
            }
            guard store.engine.isRunning else { rawJSON = "Engine is not running."; return }
            do {
                let text = try await store.read(inspectCommandArgs(for: target), timeout: 15)
                rawJSON = JSONText.pretty(text)
            } catch {
                rawJSON = error.localizedDescription
            }
        }
    }

    /// The stored match index if it is still valid, else the first match.
    private static func resolved(_ index: Int?, count: Int) -> Int? {
        index.flatMap { $0 >= 0 && $0 < count ? $0 : nil } ?? (count == 0 ? nil : 0)
    }

    /// Steps from the state at the moment of the key press. Values captured in a render can be stale here: the
    /// field's `onSubmit` closure is not always refreshed between presses, so Return after Shift-Return stepped
    /// from an older index.
    private func step(_ delta: Int) {
        let count = TextSearch.ranges(of: store.inspectQuery, in: displayedJSON).count
        currentMatch = TextSearch.step(Self.resolved(currentMatch, count: count), by: delta, count: count)
    }

    private func searchField(matchCount: Int, current: Int?) -> some View {
        @Bindable var bindable = store
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.sbPlaceholder)
                .accessibilityHidden(true)
            TextField("Search JSON", text: $bindable.inspectQuery, prompt: Text("Search JSON").foregroundStyle(Color.sbPlaceholder))
                .textFieldStyle(.plain)
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk)
                .focused($searchFocused)
                .onSubmit { step(1); searchFocused = true }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    step(-1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    // Esc while an input method is composing (e.g. Pinyin) cancels the composition, not the query.
                    let editor = NSApp.keyWindow?.firstResponder as? NSTextView
                    guard !query.isEmpty, editor?.hasMarkedText() != true else { return .ignored }
                    // Clear through the field editor: right after a cancelled composition, setting the binding alone
                    // left the old text in the field while the search itself was empty.
                    if let editor {
                        editor.selectAll(nil)
                        editor.deleteBackward(nil)
                    }
                    store.inspectQuery = ""
                    return .handled
                }
                .accessibilityIdentifier("deck.inspectSearch")
            if !trimmed.isEmpty {
                Text(matchLabel(count: matchCount, current: current))
                    .font(SBFont.monoSmall.monospacedDigit())
                    .foregroundStyle(Color.sbInk2)
                    .fixedSize()
                Button { step(-1) } label: {
                    Image(systemName: "chevron.up").font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .disabled(matchCount == 0)
                .help("Previous match (⇧⌘G)")
                .accessibilityLabel("Previous match")
                Button { step(1) } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .disabled(matchCount == 0)
                .help("Next match (⌘G or ↩)")
                .accessibilityLabel("Next match")
            }
        }
        .padding(.leading, 6).padding(.trailing, trimmed.isEmpty ? 6 : 1)
        .frame(width: trimmed.isEmpty ? 150 : 236, height: 21)
        .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color.sbHairline, lineWidth: 1)
        }
        .sbFocusRing(searchFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .help("Search JSON (⌘F)")
    }

    private func matchLabel(count: Int, current: Int?) -> String {
        guard count > 0, let current else { return "No matches" }
        let total = count >= TextSearch.defaultLimit ? "\(count)+" : "\(count)"
        return "\(current + 1) of \(total)"
    }

    /// Where the current match sits, as a jq path, so a hit deep in a long document still says what it belongs to.
    private func matchPathBar(_ path: String) -> some View {
        HStack(spacing: 6) {
            Text("Match in")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
            Text(path)
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                store.copy(path)
                store.showToast("Copied path \(path)")
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 10.5))
            }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .help("Copy jq path")
            .accessibilityLabel("Copy jq path")
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(Color.sbWell)
        .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }
}

// MARK: - Utility Mode 1: Changes ("Since Last Visit")

private struct ChangesDeckContent: View {
    @Environment(Store.self) private var store

    var body: some View {
        let unseen = store.unseenChangeCount
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Since your last visit (\(store.lastVisitTimeLabel))")
                    .font(SBFont.bodySemibold)
                    .foregroundStyle(Color.sbInk)
                Text("\(unseen) new · \(store.changes.count) total")
                    .font(SBFont.secondary.monospacedDigit())
                    .foregroundStyle(Color.sbInk2)
                Spacer()
                if store.jobs.contains(where: { !$0.isRunning }) {
                    Button("Clear finished jobs") { store.clearFinishedJobs() }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
                Button("Mark all seen") { store.markAllChangesSeen() }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(unseen == 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Color.sbSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            if store.changes.isEmpty && store.jobs.isEmpty {
                VStack(spacing: 6) {
                    Text("No changes recorded since \(store.lastVisitTimeLabel)")
                        .font(SBFont.bodyMedium)
                        .foregroundStyle(Color.sbInk)
                    Text("Container starts, stops, builds, pulls, prunes, and runtime state transitions appear here with their exact CLI commands.")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        // Active in-flight jobs first
                        ForEach(store.runningJobs) { job in
                            HStack(spacing: 9) {
                                ProgressView().controlSize(.mini).frame(width: 14)
                                Text(job.title).font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                                Text("$ " + (job.cliPreview.isEmpty ? job.title : job.cliPreview))
                                    .font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Output") { store.present(.output(job)) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                Button("Cancel") { job.cancel() }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                            .padding(.horizontal, 6).padding(.vertical, 5)
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                        }

                        let firstEarlierIdx = store.changes.firstIndex { !$0.isNew }
                        ForEach(Array(store.changes.enumerated()), id: \.element.id) { idx, ev in
                            if let firstEarlierIdx, idx == firstEarlierIdx {
                                HStack(spacing: 10) {
                                    Rectangle().fill(Color.sbAccentLine).frame(height: 1)
                                    SBSectionHeader("Earlier · before last visit (\(store.lastVisitTimeLabel))", color: .sbAccent)
                                        .fixedSize()
                                    Rectangle().fill(Color.sbAccentLine).frame(height: 1)
                                }
                                .padding(.vertical, 6)
                            }
                            changeRow(ev)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            }
        }
    }

    private func changeRow(_ ev: ChangeEvent) -> some View {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return HStack(spacing: 9) {
            Text(fmt.string(from: ev.time))
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk2)
                .frame(width: 40, alignment: .leading)
            let toneLabel: String = switch ev.tone {
            case .ok: "Succeeded"
            case .bad: "Failed"
            case .warn: "Warning"
            case .idle, .none: "Info"
            }
            SBStatusGlyph(status: ev.tone, size: 8.5, label: toneLabel)
            if ev.isNew {
                Text("NEW")
                    .font(SBFont.secondaryMedium)
                    .foregroundStyle(Color.sbAccent)
                    .padding(.horizontal, 5).frame(height: 16)
                    .background(Color.sbAccentSoft, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            Text(ev.text)
                .font(SBFont.body)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
                .frame(maxWidth: 280, alignment: .leading)
            Text("$ " + ev.cliCommand)
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let jobID = ev.jobID, let job = store.jobs.first(where: { $0.id == jobID }) {
                Button("Output") { store.present(.output(job)) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            if ev.canRerun, let parsed = SwitchboardCommandParser.parse(ev.cliCommand, context: store.commandContext) {
                Button("Run again") { store.executeCommand(parsed) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            if let target = ev.target {
                Button("Focus") { store.focus(target, forceTrace: true) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                if target.hasLiveLogs {
                    Button("Logs") { store.focus(target, subTab: .logsExec, forceTrace: true) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }
}

// MARK: - Utility Mode 2: Disk Space & Safe Cleanup (`container system df`)

private struct DiskDeckContent: View {
    @Environment(Store.self) private var store

    var body: some View {
        let df = store.diskUsage ?? SystemDiskUsage()
        let activeStr = SystemDiskUsage.formatCompact(df.activeBytes)
        let reclaimBytes = store.totalReclaimableBytes
        let reclaimStr = store.formattedReclaimableBytes()
        let bld = store.engine.isRunning ? store.builderStatus : nil
        let bldExists = bld != nil
        let bldStateText = store.engine.isRunning ? (bld?.state ?? "none") : "engine stopped"
        let bldStatusKind: SBStatusKind = bld?.running == true ? .ok : (bldExists ? .idle : .none)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Disk space & safe cleanup")
                    .font(SBFont.bodySemibold)
                    .foregroundStyle(Color.sbInk)
                Text("$ container system df · \(activeStr) active · \(reclaimStr) reclaimable")
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)

                GeometryReader { geo in
                    let w = max(geo.size.width, 0)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.sbControlFill)
                        HStack(spacing: 0) {
                            Rectangle().fill(Color.sbInk2).frame(width: w * df.activeFraction)
                            Rectangle().fill(Color.sbAccent).frame(width: w * df.reclaimableFraction)
                            Spacer(minLength: 0)
                        }
                        .clipShape(Capsule())
                    }
                }
                .frame(width: 140, height: 6)
                .accessibilityHidden(true)

                Text("In-use data stays protected")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)

                Spacer(minLength: 4)

                let canPruneAny = reclaimBytes > 0
                    || !store.imageCatalog.unused.isEmpty
                    || store.volumeSummaries.contains(where: { !$0.isMounted })
                    || store.containers.contains(where: { !$0.running })
                let pruneAllBusy = store.isBusy("prune-all")

                Button("Prune all safe (\(reclaimStr))") {
                    store.confirm(
                        title: "Prune unused images, volumes, and stopped containers?",
                        message: "Runs prune, volume prune, and image prune --all. Active containers, mounted volumes, and in-use images stay protected.",
                        confirmTitle: "Prune all",
                        destructive: true
                    ) { store.pruneAllSafe() }
                }
                .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                .disabled(!canPruneAny || pruneAllBusy || !store.engine.isRunning)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Color.sbSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    diskCard(
                        title: "Unused images",
                        size: SystemDiskUsage.formatCompact(df.images.reclaimable),
                        hasReclaimable: df.images.reclaimable > 0 || !store.imageCatalog.unused.isEmpty,
                        busy: store.isBusy("prune-images") || store.isBusy("prune-all"),
                        detail: df.images.reclaimable > 0
                            ? "\(max(store.imageCatalog.unused.count, df.images.total - df.images.active)) unreferenced images. Active images stay protected."
                            : "No unused images on disk.",
                        cmd: "container image prune --all",
                        buttonLabel: "Prune images"
                    ) {
                        store.confirm(title: "Prune unused images?", message: "Removes all unreferenced images (container image prune --all).", confirmTitle: "Prune images", destructive: true) {
                            store.pruneImages(all: true)
                        }
                    }

                    diskCard(
                        title: "Unattached volumes",
                        size: SystemDiskUsage.formatCompact(df.volumes.reclaimable),
                        hasReclaimable: df.volumes.reclaimable > 0 || store.volumeSummaries.contains(where: { !$0.isMounted }),
                        busy: store.isBusy("prune-volumes") || store.isBusy("prune-all"),
                        detail: store.volumeSummaries.contains(where: { !$0.isMounted })
                            ? "Unattached local volumes. Mounted volumes stay protected."
                            : "All volumes are mounted.",
                        cmd: "container volume prune",
                        buttonLabel: "Prune volumes"
                    ) {
                        store.confirm(title: "Prune unattached volumes?", message: "Removes volumes with no container references.", confirmTitle: "Prune volumes", destructive: true) {
                            store.pruneVolumes()
                        }
                    }

                    diskCard(
                        title: "BuildKit builder",
                        size: nil,
                        stateBadge: (bldStatusKind, bldStateText),
                        hasReclaimable: bldExists,
                        busy: store.isBusy("builder"),
                        detail: bldExists
                            ? "Deletes the BuildKit builder container and its layer cache; recreated on next build."
                            : (store.engine.isRunning ? "No builder instance configured." : "Start the engine to inspect or delete the builder."),
                        cmd: "container builder delete --force",
                        buttonLabel: "Delete builder"
                    ) {
                        store.confirm(title: "Delete BuildKit builder?", message: "Deletes the builder container and its cached layers. It recreates automatically on the next build.", confirmTitle: "Delete builder", destructive: true) {
                            store.deleteBuilder(force: true)
                        }
                    }

                    diskCard(
                        title: "Stopped containers",
                        size: SystemDiskUsage.formatCompact(df.containers.reclaimable),
                        hasReclaimable: df.containers.reclaimable > 0 || store.containers.contains(where: { !$0.running }),
                        busy: store.isBusy("prune-containers") || store.isBusy("prune-all"),
                        detail: df.containers.reclaimable > 0
                            ? "Writable filesystems left by stopped containers. Running containers stay untouched."
                            : "No stopped container layers.",
                        cmd: "container prune",
                        buttonLabel: "Prune stopped"
                    ) {
                        store.confirm(title: "Prune stopped containers?", message: "Removes all stopped containers and frees their writable rootfs layers.", confirmTitle: "Prune stopped", destructive: true) {
                            store.pruneStoppedContainers()
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
    }

    private func diskCard(
        title: String,
        size: String?,
        stateBadge: (SBStatusKind, String)? = nil,
        hasReclaimable: Bool,
        busy: Bool,
        detail: String,
        cmd: String,
        buttonLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(title).font(SBFont.bodySemibold).foregroundStyle(Color.sbInk).lineLimit(1)
                Spacer()
                if let size {
                    Text(size).font(SBFont.monoMedium).foregroundStyle(hasReclaimable ? Color.sbAccent : Color.sbOk)
                } else if let (kind, label) = stateBadge {
                    HStack(spacing: 4) {
                        if kind != .none { SBStatusGlyph(status: kind, size: 8, decorative: true) }
                        Text(label)
                            .font(SBFont.secondaryMedium)
                            .foregroundStyle(kind == .ok ? Color.sbOk : Color.sbInk2)
                    }
                    .fixedSize()
                }
            }
            Text(detail)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Text("$ " + cmd)
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            HStack {
                Spacer()
                Button(buttonLabel, action: action)
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(!hasReclaimable || busy || !store.engine.isRunning)
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.sbSurface, in: shape)
        .overlay {
            shape.stroke(
                hasReclaimable ? Color.sbBorder : Color.sbHairline,
                style: hasReclaimable ? StrokeStyle(lineWidth: 1, dash: [4, 3]) : StrokeStyle(lineWidth: 1)
            )
        }
        .clipShape(shape)
        .containerShape(.rect(cornerRadius: 8))
    }
}

// MARK: - Utility Mode 3: New (Run / Pull / Build With Live Exact CLI Preview)

private struct CreateDeckContent: View {
    private enum Field: Hashable {
        case image, name, hostPort, containerPort, volume, cpus, memory, env, pullRef, buildFolder, buildCommand
    }

    @Environment(Store.self) private var store
    @FocusState private var focusedField: Field?

    private var runDraft: SwitchboardRunDraft {
        SwitchboardRunDraft(
            image: store.runDraftImage,
            name: store.runDraftName,
            hostPort: store.runDraftHostPort,
            containerPort: store.runDraftContainerPort,
            network: store.runDraftNetwork,
            volume: store.runDraftVolume,
            cpus: store.runDraftCPUs,
            memory: store.runDraftMemory,
            env: store.runDraftEnv
        )
    }

    private var buildDraft: SwitchboardBuildDraft {
        SwitchboardBuildDraft(folder: store.buildDraftFolder, command: store.buildDraftCommand)
    }

    private var validationProblem: String? {
        guard store.engine.isRunning else { return "Start the Apple Container engine first." }
        switch store.createSubMode {
        case .run:
            return runDraft.problem
        case .pull:
            let ref = store.pullDraftRef.trimmingCharacters(in: .whitespacesAndNewlines)
            return ImageReference.isValid(ref) ? nil : "Enter an OCI image reference, e.g. alpine:3.21."
        case .build:
            return buildDraft.problem
        }
    }

    private var cliPreviewTokens: [String] {
        switch store.createSubMode {
        case .run:
            return runDraft.previewTokens()
        case .pull:
            let ref = store.pullDraftRef.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["container", "image", "pull", ref.isEmpty ? "<image>" : Command.quote(ref)]
        case .build:
            return buildDraft.previewTokens()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SBSegmentedGroup {
                    ForEach(CreateSubMode.allCases) { mode in
                        SBSegmentButton(label: mode.rawValue, active: store.createSubMode == mode) {
                            store.createSubMode = mode
                        }
                    }
                }

                Text("Switchboard stays live above while you configure ports, mounts, env & limits")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button("Advanced form") {
                    switch store.createSubMode {
                    case .run: store.present(.run(runDraft.runOptions()))
                    case .pull: store.present(.pull)
                    case .build: store.present(.build(buildDraft.buildOptions() ?? BuildOptions(context: buildDraft.resolvedFolder)))
                    }
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))

                Button("Back to resource") { store.deckMode = .resource }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Color.sbSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            GeometryReader { geo in
                let previewW = min(440, max(310, floor(geo.size.width * 0.35)))
                ScrollView {
                    HStack(alignment: .top, spacing: 14) {
                        // Left: Form inputs (~65%)
                        VStack(alignment: .leading, spacing: 8) {
                            switch store.createSubMode {
                            case .run:
                                runFormFields()
                            case .pull:
                                pullFormFields()
                            case .build:
                                buildFormFields()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Right: Exact Apple Container CLI command preview (~35%)
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                SBSectionHeader("Exact Apple Container command")
                                SBCommandTokensView(tokens: cliPreviewTokens, color: .sbInk)
                            }

                            Spacer(minLength: 4)

                            HStack(spacing: 8) {
                                if let problem = validationProblem {
                                    Text(problem)
                                        .font(SBFont.secondary)
                                        .foregroundStyle(Color.sbWarn)
                                        .lineLimit(2)
                                } else {
                                    Text(readyHint)
                                        .font(SBFont.secondary)
                                        .foregroundStyle(Color.sbInk2)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 4)
                                Button(submitTitle) { submit() }
                                    .buttonStyle(SBButtonStyle(tone: .primary))
                                    .disabled(validationProblem != nil)
                            }
                        }
                        .padding(11)
                        .frame(width: previewW, alignment: .leading)
                        .background(Color.sbWell, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true))
                        .overlay {
                            ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
                                .stroke(Color.sbHairline, lineWidth: 1)
                        }
                        .clipShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true))
                        .containerShape(.rect(cornerRadius: 8))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            }
        }
    }

    private func runFormFields() -> some View {
        @Bindable var bindable = store
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                deckField(label: "Image", focused: focusedField == .image) {
                    HStack(spacing: 4) {
                        TextField("Image", text: $bindable.runDraftImage, prompt: Text("nginx:alpine").foregroundStyle(Color.sbPlaceholder))
                            .textFieldStyle(.plain)
                            .font(SBFont.mono)
                            .foregroundStyle(Color.sbInk)
                            .focused($focusedField, equals: .image)
                        if !store.images.isEmpty {
                            Menu {
                                ForEach(store.images) { img in
                                    Button(img.reference) { store.runDraftImage = img.reference }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(Color.sbInk2)
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Choose local image")
                        }
                    }
                }
                deckField(label: "Container name", focused: focusedField == .name) {
                    TextField("Container name", text: $bindable.runDraftName, prompt: Text("edge-proxy").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                        .focused($focusedField, equals: .name)
                }
                deckField(label: "Host : container port", focused: focusedField == .hostPort || focusedField == .containerPort) {
                    HStack(spacing: 4) {
                        TextField("Host port", text: $bindable.runDraftHostPort, prompt: Text("8080").foregroundStyle(Color.sbPlaceholder))
                            .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .hostPort)
                        Text(":").font(SBFont.monoMedium).foregroundStyle(Color.sbInk2)
                        TextField("Container port", text: $bindable.runDraftContainerPort, prompt: Text("80").foregroundStyle(Color.sbPlaceholder))
                            .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                            .focused($focusedField, equals: .containerPort)
                            .onSubmit { if validationProblem == nil { submit() } }
                    }
                }
                .frame(maxWidth: 180)
                .onAppear {
                    if store.pendingContainerPortFocus {
                        store.pendingContainerPortFocus = false
                        Task { @MainActor in focusedField = .containerPort }
                    }
                }
                .onChange(of: store.runContainerPortFocusRequest) { _, _ in
                    store.pendingContainerPortFocus = false
                    Task { @MainActor in focusedField = .containerPort }
                }
            }

            HStack(spacing: 8) {
                deckField(label: "Volume mount (name:/path:mode)", focused: focusedField == .volume) {
                    HStack(spacing: 4) {
                        TextField("Volume mount", text: $bindable.runDraftVolume, prompt: Text("app-config:/etc/app:ro").foregroundStyle(Color.sbPlaceholder))
                            .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                            .focused($focusedField, equals: .volume)
                        if !store.volumes.isEmpty {
                            Menu {
                                ForEach(store.volumes) { vol in
                                    Button(vol.name) { store.runDraftVolume = "\(vol.name):/data:rw" }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(Color.sbInk2)
                            }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Choose named volume")
                        }
                    }
                }
                deckField(label: "CPUs", focused: focusedField == .cpus) {
                    TextField("CPUs", text: $bindable.runDraftCPUs, prompt: Text("2").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                        .focused($focusedField, equals: .cpus)
                }
                .frame(width: 84)
                deckField(label: "Memory", focused: focusedField == .memory) {
                    TextField("Memory", text: $bindable.runDraftMemory, prompt: Text("512m").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                        .focused($focusedField, equals: .memory)
                }
                .frame(width: 100)
            }

            HStack(alignment: .bottom, spacing: 10) {
                deckField(label: "Environment variables (KEY=VAL, comma-separated)", focused: focusedField == .env) {
                    TextField("Environment", text: $bindable.runDraftEnv, prompt: Text("NODE_ENV=development, LOG_LEVEL=debug").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                        .focused($focusedField, equals: .env)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Network").font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    HStack(spacing: 4) {
                        ForEach(store.effectiveNetworks.prefix(4)) { net in
                            SBPillButton(active: store.runDraftNetwork == net.name) {
                                store.runDraftNetwork = net.name
                            } label: {
                                Text(net.name)
                            }
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    private func pullFormFields() -> some View {
        @Bindable var bindable = store
        return HStack(alignment: .bottom, spacing: 12) {
            deckField(label: "OCI image reference", focused: focusedField == .pullRef) {
                TextField("Image reference", text: $bindable.pullDraftRef, prompt: Text("alpine:3.21").foregroundStyle(Color.sbPlaceholder))
                    .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                    .focused($focusedField, equals: .pullRef)
                    .onSubmit { if validationProblem == nil { submit() } }
            }
            Text("Pulls linux/arm64 into Apple Container using macOS Keychain credentials.")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .padding(.bottom, 5)
        }
    }

    private func buildFormFields() -> some View {
        @Bindable var bindable = store
        let notes = buildDraft.notes
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                deckField(label: "Project folder", focused: focusedField == .buildFolder) {
                    HStack(spacing: 6) {
                        TextField("Project folder", text: $bindable.buildDraftFolder, prompt: Text("~/code/app").foregroundStyle(Color.sbPlaceholder))
                            .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                            .focused($focusedField, equals: .buildFolder)
                        Button("Choose…") { chooseBuildFolder() }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    }
                }
                if !store.recentBuilds.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Recent").font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                        Menu {
                            ForEach(store.recentBuilds) { recent in
                                Button("\(recent.tag) · \(URL(fileURLWithPath: recent.options.context).lastPathComponent)") {
                                    store.buildDraftFolder = recent.options.context
                                    store.buildDraftCommand = BuildCommandLine.render(recent.options, folder: recent.options.context)
                                }
                            }
                        } label: {
                            Text(store.recentBuilds[0].tag).font(SBFont.monoSmall).foregroundStyle(Color.sbInk).lineLimit(1)
                        }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                        .padding(.horizontal, 8).frame(height: 27)
                        .background(Color.sbControlFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .help("Load a build Harbor ran before. ⌘K rebuild runs the newest one again.")
                    }
                    .frame(maxWidth: 200, alignment: .leading)
                }
            }
            deckField(label: "Build command (docker build, buildx build or container build; paths are relative to the folder)", focused: focusedField == .buildCommand) {
                TextField("Build command", text: $bindable.buildDraftCommand,
                          prompt: Text(buildDraft.resolvedFolder.isEmpty ? "docker build -t app:dev ." : SwitchboardBuildDraft.defaultCommand(for: buildDraft.resolvedFolder))
                            .foregroundStyle(Color.sbPlaceholder))
                    .textFieldStyle(.plain).font(SBFont.mono).foregroundStyle(Color.sbInk)
                    .focused($focusedField, equals: .buildCommand)
                    .onSubmit { if validationProblem == nil { submit() } }
            }
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(notes, id: \.self) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            SBStatusGlyph(status: .warn, size: 8, decorative: true)
                            Text(note).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func chooseBuildFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose the project folder"
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        if !buildDraft.resolvedFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: buildDraft.resolvedFolder) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.buildDraftFolder = url.path
        // A new project gets its own default tag rather than the previous project's command.
        store.buildDraftCommand = ""
    }

    private func deckField<Content: View>(label: String, focused: Bool, @ViewBuilder content: () -> Content) -> some View {
        DeckFieldBox(label: label, focused: focused, content: content())
    }

    private var readyHint: String {
        switch store.createSubMode {
        case .run:
            let cpus = store.runDraftCPUs.trimmingCharacters(in: .whitespaces)
            let mem = store.runDraftMemory.trimmingCharacters(in: .whitespaces)
            return "Attaches to \(store.runDraftNetwork) · \(cpus.isEmpty ? "2" : cpus) CPU / \(mem.isEmpty ? "512m" : mem)"
        case .pull: return "Adds OCI image to Column 02"
        case .build:
            guard let options = buildDraft.buildOptions() else { return "Builds via BuildKit" }
            if let reason = options.terminalReason() { return reason + " Builds in Terminal." }
            let platforms = options.platform.isEmpty ? "arm64" : options.platform.replacingOccurrences(of: "linux/", with: "")
            return "Builds via BuildKit (\(platforms))" + (options.push ? ", then pushes" : "")
        }
    }

    private var submitTitle: String {
        if store.createSubMode == .build, buildDraft.buildOptions()?.terminalReason() != nil { return "Build in Terminal ↗" }
        return store.createSubMode.rawValue
    }

    private func submit() {
        switch store.createSubMode {
        case .run:
            do {
                guard runDraft.problem == nil else { return }
                try store.runContainer(runDraft.runOptions())
                store.deckMode = .resource
            } catch {
                store.report("Run container", error)
                store.showToast(error.localizedDescription)
            }
        case .pull:
            let ref = store.pullDraftRef.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ImageReference.isValid(ref) else { return }
            store.pull(ref)
            store.deckMode = .resource
        case .build:
            do {
                guard let options = buildDraft.buildOptions() else { return }
                try store.build(options, folder: buildDraft.resolvedFolder)
                store.deckMode = .resource
            } catch {
                store.report("Build image", error)
                store.showToast(error.localizedDescription)
            }
        }
    }
}

private struct DeckFieldBox<Content: View>: View {
    let label: String
    let focused: Bool
    let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(5)), isUniform: true)
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1)
            content
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(Color.sbWell, in: shape)
                .overlay {
                    shape.stroke(contrast == .increased ? Color.sbWire : Color.sbBorder, lineWidth: 1)
                }
                .clipShape(shape)
                .sbFocusRing(focused, in: shape)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
