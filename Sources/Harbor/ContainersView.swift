import SwiftUI
import AppKit
import HarborCore

enum OrbitSort: String, CaseIterable, Identifiable {
    case state = "Running First"
    case name = "Name"
    case image = "Image"
    case created = "Newest First"
    var id: String { rawValue }

    func ordered(_ rows: [ContainerRow]) -> [ContainerRow] {
        switch self {
        case .state: rows.sorted { ($0.running ? 0 : 1, $0.name) < ($1.running ? 0 : 1, $1.name) }
        case .name: rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .image: rows.sorted { ($0.image, $0.name) < ($1.image, $1.name) }
        case .created: rows.sorted { ($0.details?.created ?? .distantPast) > ($1.details?.created ?? .distantPast) }
        }
    }
}

enum BladeTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case logs = "Logs"
    case stats = "Stats"
    case files = "Files"
    case inspect = "Inspect"
    var id: String { rawValue }
}

/// Shared right-click context menu for container nodes in Topology and Matrix modes.
struct ContainerContextMenuItems: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let isSandbox: Bool
    let onOpenTab: (BladeTab) -> Void
    let onDelete: () -> Void

    var body: some View {
        let busy = store.isBusy(container.id)
        if container.running {
            Button("Stop") { store.stop(container) }.disabled(busy)
            Button("Restart") { store.restart(container) }.disabled(busy)
            Button("Open Shell in Terminal") { store.openShell(container) }
        } else {
            Button("Start") { store.start(container) }.disabled(busy)
        }
        Divider()
        Button("Show Overview") { onOpenTab(.overview) }
        Button("Show Logs") { onOpenTab(.logs) }
        Button("Show Stats") { onOpenTab(.stats) }.disabled(!container.running)
        Button("Browse Files") { onOpenTab(.files) }.disabled(!container.running)
        ForEach(container.portMappings.compactMap(\.url), id: \.self) { url in
            Link("Open \(url.host() ?? "localhost"):\(url.port ?? 0)", destination: url)
        }
        Divider()
        if isSandbox {
            Button("Snapshot Sandbox") { store.snapshotSandbox(container) }.disabled(busy)
        }
        Button("Commit to Image…") { store.present(.commit(container)) }.disabled(busy)
        Button("Export Filesystem…") { store.export(container) }.disabled(busy)
        Button(isSandbox ? "Unmark Agent Sandbox" : "Mark as Agent Sandbox") { store.toggleAgentMark(container) }
        Button("Copy Context JSON") { store.copyAgentContext(for: container.id) }
        Button("Copy ID") { store.copy(container.id) }
        Divider()
        Button("Delete…", role: .destructive) { onDelete() }.disabled(busy)
    }
}

// MARK: - Docked Floating 5-Tab Workbench Blade

struct WorkbenchBlade: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let graph: TopologyGraph
    let targetID: String?
    @Binding var tab: BladeTab
    let onSelect: (String) -> Void
    let onDelete: (ContainerRow) -> Void
    let onClose: () -> Void
    @ViewState<String> private var latestLogSnapshot = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let id = targetID, let node = graph.workload(id: id) {
                containerBlade(node)
            } else if let id = targetID, let resource = graph.resource(id: id) {
                resourceBlade(resource)
            } else {
                ContentUnavailableView(
                    "Select a Node",
                    systemImage: "scope",
                    description: Text("Pick any container, port, network or volume in Orbit to inspect details, live logs, stats and files.")
                )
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
        let jewel: Color = node.isSandbox ? .harborAgent : (c.running ? .harborLive : .harborSub)

        // Header: clean container name + optional SANDBOX badge (never labels normal containers HUMAN)
        HStack(spacing: 8) {
            Circle().fill(jewel).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(c.name)
                        .font(.system(size: 13.5, weight: .bold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    if node.isSandbox {
                        Text("SANDBOX")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.harborAgent)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.harborAgent.opacity(0.15), in: .capsule)
                    }
                }
                Text(subtitle(for: node))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .help("Hide Workbench (⌥⌘I)")
            .accessibilityIdentifier("workbench.close")
        }
        .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 9)

        Divider().opacity(0.22)

        // Honest Sandbox Lease Bar (only when container carries agent lease metadata or user mark)
        if let lease = node.lease {
            sandboxBanner(container: c, lease: lease, busy: busy)
                .padding(.horizontal, 11).padding(.top, 9)
        }

        // Primary everyday action bar: Start/Stop, Restart, Shell, More (⋯)
        HStack(spacing: 6) {
            Button {
                c.running ? store.stop(c) : store.start(c)
            } label: {
                Label(c.running ? "Stop" : "Start", systemImage: c.running ? "stop.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpticalButtonStyle(tone: c.running ? .neutral : .accent(.harborLive), compact: true))
            .disabled(busy)
            .accessibilityIdentifier("action.toggle.\(c.name)")

            Button { store.restart(c) } label: {
                Label("Restart", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .disabled(!c.running || busy)
            .accessibilityIdentifier("action.restart.\(c.name)")

            Button { store.openShell(c) } label: {
                Label("Shell", systemImage: "terminal")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .disabled(!c.running || busy)
            .accessibilityIdentifier("action.exec.\(c.name)")

            Menu {
                Button("Commit to Image…") { store.present(.commit(c)) }.disabled(busy)
                Button("Export Filesystem…") { store.export(c) }.disabled(busy)
                Divider()
                Button("Copy Context JSON (⇧⌘C)") { store.copyAgentContext(for: c.id, recentLogs: latestLogSnapshot) }
                Button("Copy Container ID") { store.copy(c.id) }
                Button(node.isSandbox ? "Unmark Agent Sandbox" : "Mark as Agent Sandbox") { store.toggleAgentMark(c) }
                Divider()
                Button("Delete Container…", role: .destructive) { onDelete(c) }.disabled(busy)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 18)
            }
            .menuStyle(.button)
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .menuIndicator(.hidden)
            .help("More container actions")
            .accessibilityIdentifier("workbench.more.\(c.name)")
        }
        .padding(.horizontal, 11).padding(.vertical, 9)

        Divider().opacity(0.20)

        // 5 Segmented Tabs: Overview | Logs | Stats | Files | Inspect
        HStack(spacing: 2) {
            ForEach(BladeTab.allCases) { item in
                let on = tab == item
                Button { tab = item } label: {
                    Text(item.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(on ? Color.white.opacity(scheme == .dark ? 0.15 : 0.88) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opticalHoverPill(cornerRadius: 7, active: on)
                .accessibilityIdentifier("workbench.tab.\(item.rawValue.lowercased())")
            }
        }
        .padding(3)
        .background(Color.black.opacity(scheme == .dark ? 0.22 : 0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.top, 8)

        Group {
            switch tab {
            case .overview:
                BladeOverviewView(container: c) {
                    tab = .logs
                }
            case .logs:
                BladeLogsView(container: c, latestText: $latestLogSnapshot)
            case .stats:
                ContainerStatsView(container: c)
            case .files:
                ContainerFilesView(container: c)
            case .inspect:
                BladeInspectView(container: c, graph: graph, recentLogs: latestLogSnapshot)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sandboxBanner(container: ContainerRow, lease: SandboxLease, busy: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(lease.displayOrigin)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.harborAgent)
                    SandboxTTLBadge(lease: lease)
                }
                if let snap = lease.snapshotReference {
                    Text("Last snapshot: \(snap)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button("Snapshot") { store.snapshotSandbox(container) }
                .buttonStyle(OpticalButtonStyle(tone: .accent(.harborAgent), compact: true))
                .disabled(busy)
                .help("Commit a point-in-time OCI snapshot image of this sandbox")
            Button {
                store.copyAgentContext(for: container.id, recentLogs: latestLogSnapshot)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            .help("Copy structured diagnostic JSON")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.harborAgent.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.harborAgent.opacity(0.32), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func resourceBlade(_ resource: TopologyGraph.ResourceNode) -> some View {
        let dependents = graph.dependents(ofResource: resource.id)
        let titleTag: String = switch resource.kind {
        case .network: "NETWORK BUS"
        case .volume: "PERSISTENT VOLUME"
        case .readOnlyMount: "READ-ONLY MOUNT"
        case .writableMount: "WRITABLE MOUNT"
        }

        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(titleTag).font(.system(size: 10, weight: .bold)).foregroundStyle(Color.harborSub)
                Text(resource.name).font(.system(size: 14, weight: .bold, design: .monospaced)).lineLimit(1)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
            }
            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
        }
        .padding(.horizontal, 13).padding(.top, 12).padding(.bottom, 9)

        Divider().opacity(0.22)

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !resource.detail.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(resource.kind == .network ? "Subnet / Gateway" : "Source / References")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.harborSub)
                        Text(resource.detail)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .spatialWell(radius: 10, padding: 10)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Attached Containers (\(dependents.count))")
                        .font(.system(size: 11.5, weight: .semibold))
                    ForEach(dependents) { dep in
                        let edge = graph.edges.first { $0.containerID == dep.id && $0.toID == resource.id }
                        Button { onSelect(dep.id) } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(dep.isSandbox ? Color.harborAgent : (dep.container.running ? Color.harborLive : Color.harborSub))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dep.container.name).font(.system(size: 12, weight: .semibold))
                                    if let label = edge?.label, !label.isEmpty {
                                        Text(label).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.harborSub)
                                    }
                                }
                                Spacer()
                                Text(edge?.kind == .mountRO ? "RO" : (edge?.kind == .volumeRW ? "RW" : "NET"))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color.harborSub)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.white.opacity(scheme == .dark ? 0.08 : 0.65), in: .capsule)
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
                        Button("Inspect JSON") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                            .buttonStyle(MiniButtonStyle())
                        Button("Manage Networks") { store.activeLens = .artifacts; store.artifactSection = .networks }
                            .buttonStyle(MiniButtonStyle())
                    } else if resource.kind == .volume, let op = NativeOperation.named("volume inspect") {
                        Button("Inspect JSON") { store.present(.operation(NativeRequest(op, arguments: op.example(naming: resource.name)))) }
                            .buttonStyle(MiniButtonStyle())
                        Button("Manage Volumes") { store.activeLens = .artifacts; store.artifactSection = .volumes }
                            .buttonStyle(MiniButtonStyle())
                    } else if resource.detail.hasPrefix("/") {
                        Button("Reveal in Finder") { store.reveal(resource.detail) }
                            .buttonStyle(MiniButtonStyle())
                    }
                }
            }
            .padding(12)
        }
    }

    private func subtitle(for node: TopologyGraph.WorkloadNode) -> String {
        let state = node.container.state.capitalized
        let addr = node.container.details?.networks.first(where: { !$0.address.isEmpty })?.address ?? ""
        return addr.isEmpty ? state : "\(state) · \(addr)"
    }
}

// MARK: - Human-First Overview Tab + Docked Quick Exec Prompt

private struct BladeOverviewView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let container: ContainerRow
    let onSwitchToLogs: () -> Void
    @ViewState<Bool> private var showEnvValues = false
    @ViewState<String> private var quickCommand = ""
    @ViewState<String?> private var quickResult: String?
    @ViewState<Bool> private var execBusy = false

    var body: some View {
        let details = container.details
        VStack(spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    InfoSection {
                        InfoRow("State") { StateBadge(state: container.state, running: container.running) }
                        InfoRow("Image") {
                            Text(container.image)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        InfoRow("Resources") { Text(container.status).font(.system(size: 11.5, design: .monospaced)) }
                        InfoRow("Ports") {
                            if container.portMappings.isEmpty {
                                Text("None").foregroundStyle(Color.harborSub)
                            } else {
                                VStack(alignment: .trailing, spacing: 3) {
                                    PortLinks(mappings: container.portMappings, limit: 6, running: container.running)
                                }
                            }
                        }
                        if let started = details?.started, container.running {
                            InfoRow("Started") { Text(started, format: .relative(presentation: .named)) }
                                .help(started.formatted())
                        } else if let created = details?.created {
                            InfoRow("Created") { Text(created, format: .relative(presentation: .named)) }
                                .help(created.formatted())
                        }
                        if let platform = details?.platform, !platform.isEmpty {
                            InfoRow("Platform", text: platform)
                        }
                    }

                    if let details {
                        if !details.networks.isEmpty {
                            InfoSection("Networks") {
                                ForEach(details.networks, id: \.self) { network in
                                    InfoRow(network.name) {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(network.address.isEmpty ? "Attached" : network.address)
                                                .font(.system(size: 11, design: .monospaced))
                                                .textSelection(.enabled)
                                            ForEach(network.aliases, id: \.self) { alias in
                                                Text(alias)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(Color.harborSub)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if !details.mounts.isEmpty {
                            InfoSection("Storage & Mounts") {
                                ForEach(details.mounts, id: \.self) { mount in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Image(systemName: mount.kind == "volume" ? "externaldrive" : mount.kind == "bind" ? "folder" : "memorychip")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Color.harborSub)
                                            Text(mount.destination)
                                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                            Spacer()
                                            Text(mount.readOnly ? "RO" : "RW")
                                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(Color.harborSub)
                                        }
                                        Text(mount.kind == "tmpfs" ? "tmpfs" : mount.source)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(Color.harborSub)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                            .help(mount.source)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }

                        if !details.command.isEmpty || !details.workingDirectory.isEmpty || !details.user.isEmpty {
                            InfoSection("Process") {
                                if !details.command.isEmpty {
                                    InfoRow("Cmd") {
                                        Text(details.command.map(Command.quote).joined(separator: " "))
                                            .font(.system(size: 11, design: .monospaced))
                                            .lineLimit(2)
                                            .textSelection(.enabled)
                                    }
                                }
                                if !details.workingDirectory.isEmpty {
                                    InfoRow("Workdir") {
                                        Text(details.workingDirectory)
                                            .font(.system(size: 11, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                }
                                if !details.user.isEmpty {
                                    InfoRow("User") {
                                        Text(details.user).font(.system(size: 11, design: .monospaced))
                                    }
                                }
                            }
                        }

                        if !details.environment.isEmpty {
                            InfoSection(title: "Environment (\(details.environment.count))") {
                                ForEach(details.environment, id: \.self) { entry in
                                    let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
                                    InfoRow(parts.first ?? entry) {
                                        Text(showEnvValues ? (parts.count > 1 ? parts[1] : "") : "••••••••")
                                            .font(.system(size: 11, design: .monospaced))
                                            .lineLimit(2)
                                            .textSelection(.enabled)
                                    }
                                }
                            } accessory: {
                                Button(showEnvValues ? "Hide" : "Show") { showEnvValues.toggle() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.harborText)
                            }
                        }

                        if !details.labels.isEmpty {
                            InfoSection("Labels") {
                                ForEach(details.labels.keys.sorted(), id: \.self) { key in
                                    InfoRow(key) {
                                        Text(details.labels[key] ?? "")
                                            .font(.system(size: 11, design: .monospaced))
                                            .lineLimit(1)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }

                    if let quickResult {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Quick Exec Output")
                                    .font(.system(size: 11, weight: .semibold))
                                Spacer()
                                Button("Open Logs") { onSwitchToLogs() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Color.harborText)
                                Button { self.quickResult = nil } label: {
                                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.harborSub)
                            }
                            Text(quickResult)
                                .font(.system(size: 10.5, design: .monospaced))
                                .lineLimit(8)
                                .textSelection(.enabled)
                        }
                        .spatialWell(radius: 9, padding: 9)
                    }
                }
            }
            .scrollIndicators(.automatic)

            InlineExecBar(
                container: container,
                commandText: $quickCommand,
                running: execBusy,
                onSubmit: runQuickExec
            )
        }
        .onChange(of: container.id) { _, _ in
            quickResult = nil
            showEnvValues = false
        }
    }

    private func runQuickExec() {
        let trimmed = quickCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, container.running, !execBusy else { return }
        guard let parts = try? ArgumentTokenizer.split(trimmed), !parts.isEmpty else {
            quickResult = "Invalid quoting in arguments."
            return
        }
        quickCommand = ""
        let targetID = container.id
        let cmd = store.config.nativeCommand(["exec", targetID] + parts)
        execBusy = true
        Task {
            defer { execBusy = false }
            do {
                let res = try await Runner.run(cmd, timeout: 30)
                guard container.id == targetID else { return }
                let out = res.combined.trimmingCharacters(in: .whitespacesAndNewlines)
                quickResult = out.isEmpty ? "(exit \(res.status), no output)" : out
            } catch {
                guard container.id == targetID else { return }
                quickResult = error.localizedDescription
            }
        }
    }
}

/// Shared inline `harbor ❯` argv-safe one-shot exec bar docked at the foot of Overview and Logs.
struct InlineExecBar: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let container: ContainerRow
    @Binding var commandText: String
    let running: Bool
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("harbor ❯")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(container.running ? Color.harborLive : Color.harborSub)
            TextField(container.running ? "exec command (e.g. uname -a)" : "start container to exec", text: $commandText)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .disabled(!container.running || running)
                .onSubmit(onSubmit)
            if running {
                ProgressView().controlSize(.mini)
            }
            Button { store.openShell(container) } label: {
                Image(systemName: "apple.terminal")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.harborSub)
                    .frame(width: 22, height: 20)
                    .opticalHoverPill(cornerRadius: 5)
            }
            .buttonStyle(.plain)
            .disabled(!container.running)
            .help("Open interactive shell in Terminal")
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Color.black.opacity(scheme == .dark ? 0.32 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.12 : 0.68), lineWidth: 0.8)
        }
    }
}

// MARK: - Streaming Logs + Inline Exec

private struct BladeLogsView: View {
    @Environment(Store.self) private var store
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

            InlineExecBar(
                container: container,
                commandText: $inlineCommand,
                running: execRunning,
                onSubmit: runInlineExec
            )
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

// MARK: - Raw Inspect JSON & Agent Bundle Tab

private struct BladeInspectView: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let graph: TopologyGraph
    let recentLogs: String
    @ViewState<Bool> private var showAgentBundle = false
    @ViewState<String> private var rawJSON = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Format", selection: $showAgentBundle) {
                    Text("Raw Inspect").tag(false)
                    Text("Agent Bundle").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                Spacer()
                Button("Copy") {
                    store.copy(showAgentBundle ? graph.agentContextJSON(for: container.id, recentLogs: recentLogs) : rawJSON)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            }
            OutputPanel(
                text: showAgentBundle ? graph.agentContextJSON(for: container.id, recentLogs: recentLogs) : rawJSON,
                source: "\(container.id):\(showAgentBundle)",
                followsEnd: false,
                placeholder: "Reading inspect JSON…",
                showLineChrome: false
            )
        }
        .task(id: container.id) {
            rawJSON = ""
            do { rawJSON = JSONText.pretty(try await store.read(["inspect", container.id])) }
            catch { rawJSON = error.localizedDescription }
        }
    }
}
