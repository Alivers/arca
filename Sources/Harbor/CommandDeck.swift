import SwiftUI
import HarborCore

/// Floating Command Deck (⌘K): inline argv-safe command launcher (`run`, `pull`, `takeover`, `exec`, `container ...`),
/// instant container/sandbox jump, and searchable gateway to all 67 native Apple Container commands.
struct CommandDeckOverlay: View {
    private struct DeckItem: Identifiable {
        let id: String
        let tag: String
        let tagColor: Color
        let title: String
        let detail: String
        let accessibilityID: String
        let action: () -> Void
    }

    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<String> private var query = ""
    @ViewState<Int> private var selectedIndex = 0
    @FocusState private var focused: Bool

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var intent: CommandDeckParser.Intent { CommandDeckParser.parse(query) }
    private var cliPreview: String? { CommandDeckParser.preview(for: intent) }

    private var matchingWorkloads: [TopologyGraph.WorkloadNode] {
        let q = trimmedQuery
        if q.isEmpty { return Array(store.topology.workloads.prefix(4)) }
        return store.topology.workloads.filter {
            $0.container.name.localizedCaseInsensitiveContains(q) || $0.container.image.localizedCaseInsensitiveContains(q)
        }.prefix(4).map { $0 }
    }

    private var matchingSandboxes: [TopologyGraph.WorkloadNode] {
        let sandboxes = store.topology.workloads.filter(\.isSandbox)
        let q = trimmedQuery
        let filtered = q.isEmpty ? sandboxes : sandboxes.filter { sb in
            sb.container.name.localizedCaseInsensitiveContains(q)
                || (sb.lease?.agentName.localizedCaseInsensitiveContains(q) ?? false)
                || "takeover".localizedCaseInsensitiveContains(q)
                || "release".localizedCaseInsensitiveContains(q)
                || "sandbox".localizedCaseInsensitiveContains(q)
                || "agent".localizedCaseInsensitiveContains(q)
        }
        return Array(filtered.prefix(2))
    }

    private var matchingOperations: [NativeOperation] {
        let q = trimmedQuery
        if q.isEmpty { return [] }
        return NativeOperation.all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.id.localizedCaseInsensitiveContains(q) || $0.group.localizedCaseInsensitiveContains(q)
        }.prefix(6).map { $0 }
    }

    private var items: [DeckItem] {
        var list: [DeckItem] = []
        if let preview = cliPreview {
            let raw = query
            list.append(DeckItem(
                id: "intent",
                tag: "EXEC",
                tagColor: .harborLive,
                title: preview,
                detail: "no modal",
                accessibilityID: "commandDeck.runIntent"
            ) {
                store.executeInlineCommand(raw)
                close()
            })
        }

        if trimmedQuery.isEmpty {
            appendSandboxItems(into: &list)
            appendWorkloadItems(into: &list)
            list.append(DeckItem(id: "global:run", tag: "FORM", tagColor: .harborSub, title: "Run Container…", detail: "⌘N", accessibilityID: "commandDeck.formRun") {
                close(); store.present(.run(RunOptions()))
            })
            list.append(DeckItem(id: "global:artifacts", tag: "LENS", tagColor: .harborSub, title: "Switch to Artifacts (Images, Volumes, Networks, Builder)", detail: "⌘2", accessibilityID: "commandDeck.artifacts") {
                store.activeLens = .artifacts; close()
            })
            list.append(DeckItem(id: "global:machines", tag: "LENS", tagColor: .harborSub, title: "Switch to Machines (Kubernetes & Linux VMs)", detail: "⌘3", accessibilityID: "commandDeck.machines") {
                store.activeLens = .machines; close()
            })
            list.append(DeckItem(id: "global:catalog", tag: "CLI", tagColor: .harborSub, title: "Browse All \(NativeOperation.all.count) Native Commands…", detail: "Catalog", accessibilityID: "commandDeck.catalog") {
                close(); store.present(.catalog)
            })
            list.append(DeckItem(id: "global:topology", tag: "EXPORT", tagColor: .harborAgent, title: "Copy Full Topology JSON", detail: "JSON", accessibilityID: "commandDeck.copyTopology") {
                store.copyAgentContext(for: nil); close()
            })
        } else {
            appendWorkloadItems(into: &list)
            appendSandboxItems(into: &list)
            for op in matchingOperations {
                list.append(DeckItem(
                    id: "op:\(op.id)",
                    tag: op.group.uppercased(),
                    tagColor: .harborSub,
                    title: "\(op.title) — container \(op.id)",
                    detail: "CLI",
                    accessibilityID: "commandDeck.op.\(op.id)"
                ) {
                    close(); store.present(.operation(NativeRequest(op)))
                })
            }
        }
        return list
    }

    private func appendSandboxItems(into list: inout [DeckItem]) {
        for sb in matchingSandboxes {
            list.append(DeckItem(
                id: "sb:\(sb.id)",
                tag: "SNAPSHOT",
                tagColor: .harborAgent,
                title: "Snapshot sandbox \(sb.container.name) to local image",
                detail: sb.lease?.remainingLabel() ?? "SANDBOX",
                accessibilityID: "commandDeck.snapshot.\(sb.container.name)"
            ) {
                store.snapshotSandbox(sb.container)
                close()
            })
        }
    }

    private func appendWorkloadItems(into list: inout [DeckItem]) {
        for node in matchingWorkloads {
            list.append(DeckItem(
                id: "focus:\(node.id)",
                tag: "ORBIT",
                tagColor: node.container.running ? .harborLive : .harborSub,
                title: "Focus \(node.container.name)",
                detail: node.container.image,
                accessibilityID: "commandDeck.focus.\(node.container.name)"
            ) {
                store.activeLens = .orbit
                store.selectedOrbitTarget = node.id
                close()
            })
        }
    }

    var body: some View {
        let currentItems = items
        ZStack(alignment: .top) {
            Color.black.opacity(scheme == .dark ? 0.48 : 0.22)
                .ignoresSafeArea()
                .onTapGesture { close() }

            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    // Input row
                    HStack(spacing: 10) {
                        Text("❯")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.harborAgent)
                        TextField("run, pull, exec, snapshot, or search containers & 67 commands…", text: $query)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5, design: .monospaced))
                            .focused($focused)
                            .onSubmit { submit(items: currentItems) }
                            .onKeyPress(.downArrow) {
                                guard !currentItems.isEmpty else { return .ignored }
                                selectedIndex = (selectedIndex + 1) % currentItems.count
                                proxy.scrollTo(currentItems[selectedIndex].id, anchor: .center)
                                return .handled
                            }
                            .onKeyPress(.upArrow) {
                                guard !currentItems.isEmpty else { return .ignored }
                                selectedIndex = (selectedIndex - 1 + currentItems.count) % currentItems.count
                                proxy.scrollTo(currentItems[selectedIndex].id, anchor: .center)
                                return .handled
                            }
                            .accessibilityIdentifier("commandDeck.input")
                        Button("ESC") { close() }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            .accessibilityIdentifier("commandDeck.close")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)

                    // Live exact CLI preview (zero shell eval)
                    if let preview = cliPreview {
                        HStack {
                            Text(preview)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.harborLive)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text("⏎ Run")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.harborSub)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(Color.black.opacity(scheme == .dark ? 0.36 : 0.06))
                    }

                    Divider().opacity(0.25)

                    if currentItems.isEmpty {
                        Text("No matching containers or commands.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.harborSub)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(currentItems.enumerated()), id: \.element.id) { index, item in
                                    DeckRowView(
                                        tag: item.tag,
                                        tagColor: item.tagColor,
                                        title: item.title,
                                        detail: item.detail,
                                        selected: index == clampedIndex(in: currentItems),
                                        action: item.action
                                    )
                                    .id(item.id)
                                    .accessibilityIdentifier(item.accessibilityID)
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 310)
                    }
                }
                .frame(width: 560)
                .contentShape(.rect)
                .opticalSlab(radius: 17, elevation: .lifted)
                .padding(.top, 76)
            }
        }
        .onAppear { selectedIndex = 0; focused = true }
        .onChange(of: query) { _, _ in selectedIndex = 0 }
        .onExitCommand { close() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("commandDeck.overlay")
    }

    private func clampedIndex(in currentItems: [DeckItem]) -> Int {
        guard !currentItems.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), currentItems.count - 1)
    }

    private func submit(items currentItems: [DeckItem]) {
        guard !currentItems.isEmpty else {
            if case .search = intent { return }
            store.executeInlineCommand(query)
            close()
            return
        }
        currentItems[clampedIndex(in: currentItems)].action()
    }

    private func close() {
        query = ""
        selectedIndex = 0
        store.commandDeckOpen = false
    }

    private struct DeckRowView: View {
        let tag: String
        let tagColor: Color
        let title: String
        let detail: String
        let selected: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var scheme
        @ViewState<Bool> private var hovering = false

        var body: some View {
            let dark = scheme == .dark
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            Button(action: action) {
                HStack(spacing: 10) {
                    Text(tag)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tagColor)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(tagColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .frame(width: 72, alignment: .center)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(rowFill(dark: dark), in: shape)
                .overlay {
                    if selected {
                        shape.strokeBorder(Color.harbor.opacity(dark ? 0.55 : 0.45), lineWidth: 1)
                    } else if hovering {
                        shape.strokeBorder(Color.white.opacity(dark ? 0.16 : 0.78), lineWidth: 0.8)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.08), value: hovering)
        }

        private func rowFill(dark: Bool) -> Color {
            if selected { return Color.harbor.opacity(dark ? 0.22 : 0.14) }
            if hovering { return Color.white.opacity(dark ? 0.10 : 0.72) }
            return Color.white.opacity(dark ? 0.04 : 0.42)
        }
    }
}
