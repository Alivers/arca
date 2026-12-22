import SwiftUI
import AppKit
import ArcaCore

// MARK: - Deck: compose stack (Topology, Logs, compose.yaml)

extension SwitchboardResourceID {
    var isStack: Bool { if case .stack = self { return true }; return false }
}

/// The Deck's sub-tab names for a stack: its Overview is the topology, its logs are every service's, merged,
/// and Inspect shows the compose file.
func deckTabTitle(_ tab: DeckSubTab, stack: Bool) -> String {
    guard stack else { return tab.rawValue }
    switch tab {
    case .overview: return "Topology"
    case .logsExec: return "Logs"
    case .inspect: return "Compose file"
    case .stats, .files: return tab.rawValue
    }
}

struct StackDeckContent: View {
    @Environment(Store.self) private var store
    let name: String
    let tab: DeckSubTab

    var body: some View {
        if let stack = store.composeStack(name) {
            switch tab {
            case .logsExec: StackLogsPane(stack: stack)
            case .inspect: StackFilePane(stack: stack)
            default: StackTopologyPane(stack: stack)
            }
        } else {
            Text("\(name) is no longer known: its containers are gone and Arca doesn't remember its compose file.")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The Deck header's buttons for a stack.
struct StackDeckButtons: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack

    var body: some View {
        let busy = store.isBusy("stack " + stack.name)
        let plan = store.composePlans[stack.name]
        let changes = plan?.changes.count ?? 0
        HStack(spacing: 5) {
            Button(busy ? "Working…" : (changes > 0 && !stack.isDown ? "Up · \(changes)" : "Up")) { store.stackUp(stack) }
                .buttonStyle(SBButtonStyle(tone: stack.isDown || changes > 0 ? .primary : .normal, compact: true))
                .disabled(busy || stack.project == nil || !store.engine.isRunning)
                .help(stack.project == nil ? (stack.fileProblem ?? "No compose file") : "arca up -d -f \(stack.file ?? "") -p \(stack.name)")
            if !stack.isDown {
                Button("Restart") { store.stackRestart(stack) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy)
                Button("Down") { store.confirmStackDown(stack) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(busy)
            } else if stack.file != nil {
                Button("Forget") { store.forgetStack(stack) }
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    .help("Stop showing this stack; the compose file stays where it is")
            }
        }
        .fixedSize()
    }
}

// MARK: Topology

private struct StackTopologyPane: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack

    var body: some View {
        let layout = ComposeStackLayout.compute(stack)
        HStack(spacing: 0) {
            // The graph stretches to the pane (wider stages, taller rows in Tall) and scrolls once it no longer fits.
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    StackTopologyGraph(stack: stack, layout: layout,
                                       available: CGSize(width: proxy.size.width - 28, height: proxy.size.height - 20))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .scrollIndicators(.automatic)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Rectangle().fill(Color.sbHairline).frame(width: 1)

            StackPlanPanel(stack: stack, plan: store.composePlans[stack.name])
                .frame(width: 290)
        }
    }
}

/// Start stages left to right, network bands top to bottom, depends_on as wires (dashed: waits for completion).
private struct StackTopologyGraph: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    let layout: ComposeStackLayout
    @ViewState<String?> private var hovered: String? = nil

    /// The pane's size; the graph never draws smaller than its minimum stage width and row height.
    var available: CGSize = .zero

    static let gutter: CGFloat = 128
    static let nodeHeight: CGFloat = 28
    static let headerHeight: CGFloat = 22

    private var columnWidth: CGFloat {
        let stages = CGFloat(max(1, layout.stageCount))
        return min(320, max(206, (available.width - Self.gutter) / stages))
    }
    private var nodeWidth: CGFloat { min(250, columnWidth - 30) }
    private var rowHeight: CGFloat {
        let rows = CGFloat(max(1, layout.rowCount))
        return min(64, max(38, (available.height - Self.headerHeight - 4) / rows))
    }

    private var width: CGFloat { Self.gutter + CGFloat(max(1, layout.stageCount)) * columnWidth }
    private var height: CGFloat { Self.headerHeight + CGFloat(max(1, layout.rowCount)) * rowHeight + 4 }

    private func origin(_ node: ComposeStackLayout.Node) -> CGPoint {
        CGPoint(x: Self.gutter + CGFloat(node.stage) * columnWidth,
                y: Self.headerHeight + CGFloat(node.row) * rowHeight + (rowHeight - Self.nodeHeight) / 2)
    }

    /// The service whose wires are drawn in the accent: the hovered node, else the selected container's service.
    private var focusService: String? {
        if let hovered { return hovered }
        if case .container(let id) = store.activeTarget { return stack.service(containerID: id)?.name }
        return nil
    }

    var body: some View {
        let focus = focusService
        ZStack(alignment: .topLeading) {
            // Band backgrounds and labels.
            ForEach(Array(layout.bands.enumerated()), id: \.element.id) { index, band in
                let top = Self.headerHeight + CGFloat(band.firstRow) * rowHeight
                Rectangle()
                    .fill(index.isMultiple(of: 2) ? Color.sbWell : Color.clear)
                    .frame(width: width, height: CGFloat(band.rowCount) * rowHeight)
                    .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                    .overlay(alignment: .bottom) {
                        if index == layout.bands.count - 1 { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                    }
                    .offset(y: top)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        SBIcon(kind: .network, size: 10, color: .sbInk2)
                        Text(band.title)
                            .font(SBFont.secondaryMedium)
                            .foregroundStyle(Color.sbInk)
                            .lineLimit(1)
                    }
                    if !band.detail.isEmpty {
                        Text(band.detail)
                            .font(SBFont.chartAxis)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                    }
                }
                .frame(width: Self.gutter - 12, alignment: .leading)
                .offset(x: 2, y: top + 6)
                .help(band.networks.joined(separator: ", "))
            }

            // Stage titles.
            ForEach(Array(layout.stageTitles.enumerated()), id: \.offset) { index, title in
                Text(title.uppercased())
                    .font(SBFont.microLabel)
                    .tracking(0.5)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: columnWidth - 12, alignment: .leading)
                    .offset(x: Self.gutter + CGFloat(index) * columnWidth, y: 3)
                    .help(title)
            }

            // depends_on wires.
            Canvas { context, _ in
                for edge in layout.edges {
                    guard let from = layout.node(edge.from), let to = layout.node(edge.to) else { continue }
                    let a = origin(from), b = origin(to)
                    let start = CGPoint(x: a.x + nodeWidth, y: a.y + Self.nodeHeight / 2)
                    let end = CGPoint(x: b.x, y: b.y + Self.nodeHeight / 2)
                    var path = Path()
                    path.move(to: start)
                    let bend = max(18, (end.x - start.x) / 2)
                    path.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y))
                    let lit = focus != nil && (edge.from == focus || edge.to == focus)
                    let style = StrokeStyle(lineWidth: lit ? 1.5 : 1, lineCap: .round,
                                            dash: edge.condition == .completed ? [3, 3] : [])
                    context.stroke(path, with: .color(lit ? Color.sbAccent : Color.sbWire), style: style)
                    // Arrow head into the waiting service.
                    var head = Path()
                    head.move(to: CGPoint(x: end.x - 5, y: end.y - 3))
                    head.addLine(to: end)
                    head.addLine(to: CGPoint(x: end.x - 5, y: end.y + 3))
                    context.stroke(head, with: .color(lit ? Color.sbAccent : Color.sbWire), lineWidth: lit ? 1.5 : 1)
                }
            }
            .frame(width: width, height: height)
            .allowsHitTesting(false)

            // Services.
            ForEach(layout.nodes) { node in
                if let service = stack.service(node.service) {
                    StackTopologyNode(
                        stackName: stack.name,
                        service: service,
                        health: service.container.flatMap { store.composeHealth[$0.id] },
                        selected: service.container.map { store.activeTarget == .container($0.id) } ?? false,
                        lit: focus == service.name,
                        waitsFor: service.dependsOn
                    )
                    .frame(width: nodeWidth, height: Self.nodeHeight)
                    .offset(x: origin(node).x, y: origin(node).y)
                    .onHover { inside in
                        if inside { hovered = service.name } else if hovered == service.name { hovered = nil }
                    }
                }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Topology of \(stack.name)")
    }
}

private struct StackTopologyNode: View {
    @Environment(Store.self) private var store
    let stackName: String
    let service: ComposeStackService
    let health: ComposeHealth?
    let selected: Bool
    let lit: Bool
    let waitsFor: [ComposeService.Dependency]

    var body: some View {
        let row = service.container
        let status: SBStatusKind = {
            guard let row else { return .idle }
            if SwitchboardFault.containerCauseText(state: row.state) != nil || (row.running && health == .unhealthy) { return .bad }
            return row.running ? .ok : .idle
        }()
        let detail: String = {
            guard let row else { return "not created" }
            if let cause = SwitchboardFault.containerCauseText(state: row.state) { return cause }
            if !row.running { return row.state.lowercased() }
            if let health { return health.rawValue }
            return row.portMappings.first.map { ":\(String($0.hostPort))" } ?? ""
        }()
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button {
            if let row { store.focus(.container(row.id)) }
        } label: {
            HStack(spacing: 6) {
                SBStatusGlyph(status: status, size: 7.5, decorative: true)
                    .opacity(row == nil ? 0.4 : 1)
                Text(service.name)
                    .font(SBFont.bodyMedium)
                    .foregroundStyle(row == nil ? Color.sbInk2 : Color.sbInk)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(detail)
                    .font(SBFont.chartAxis)
                    .foregroundStyle(status == .bad ? Color.sbBad : Color.sbInk2)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? Color.sbSelected : Color.sbSurface, in: shape)
            .overlay {
                shape.strokeBorder(lit || selected ? Color.sbAccentLine : Color.sbBorder,
                                   style: StrokeStyle(lineWidth: 1, dash: row == nil ? [3, 2] : []))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(row == nil)
        .help(helpText(row))
        .contextMenu {
            if let row {
                Button("Logs + Exec") { store.focus(.container(row.id), subTab: .logsExec, forceTrace: true) }
                Button("Overview") { store.focus(.container(row.id), subTab: .overview, forceTrace: true) }
                if row.running { Button("Open shell in Terminal") { store.openShell(row) } }
            }
        }
        .accessibilityLabel("\(service.name), \(detail.isEmpty ? (row?.state ?? "") : detail)")
    }

    private func helpText(_ row: ContainerRow?) -> String {
        var lines = ["\(service.name) · \(service.image)"]
        if let row { lines.append("container \(row.name)") } else { lines.append("container \(service.containerName) (not created)") }
        if !waitsFor.isEmpty {
            lines.append("waits for " + waitsFor.map { dep in
                switch dep.condition {
                case .started: dep.service
                case .healthy: dep.service + " (healthy)"
                case .completed: dep.service + " (completed)"
                }
            }.joined(separator: ", "))
        }
        if service.hasHealthcheck { lines.append("health checked by Arca every \(Int(service.healthcheck.map { ComposeHealth.probeInterval($0) } ?? 10)) s") }
        return lines.joined(separator: "\n")
    }
}

// MARK: Up plan

private struct StackPlanPanel: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    let plan: ComposeStackPlan?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SBSectionHeader("Up plan")
                    Spacer()
                    if let plan, plan.problem == nil {
                        Text(plan.isUpToDate ? "up to date" : "\(plan.changes.count) pending")
                            .font(SBFont.secondary)
                            .foregroundStyle(plan.isUpToDate ? Color.sbInk2 : Color.sbAccent)
                    }
                }
                if let problem = stack.fileProblem {
                    message(problem, bad: true)
                } else if stack.project == nil {
                    message("Arca can't read this stack's compose file, so it shows the containers by their labels only.", bad: false)
                }
                if let problem = plan?.problem {
                    message(problem, bad: true)
                }
                if let plan {
                    ForEach(plan.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(item.action.rawValue)
                                .font(SBFont.monoSmallMedium)
                                .foregroundStyle(item.action == .keep || item.action == .rerun ? Color.sbInk2 : Color.sbAccent)
                                .frame(width: 62, alignment: .leading)
                            Text(item.service)
                                .font(SBFont.bodyMedium)
                                .foregroundStyle(Color.sbInk)
                                .lineLimit(1)
                            Text(item.reason)
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbInk2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(item.reason)
                            Spacer(minLength: 0)
                        }
                    }
                    if !plan.resources.isEmpty {
                        Text("creates " + plan.resources.joined(separator: ", "))
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(plan.notes.enumerated()), id: \.offset) { _, note in
                        Text(note)
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Health: Apple Container keeps no health state, so Arca runs each healthcheck with container exec while it is open.")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    private func message(_ text: String, bad: Bool) -> some View {
        Text(text)
            .font(SBFont.secondary)
            .foregroundStyle(bad ? Color.sbBad : Color.sbInk2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Logs

/// The last 200 lines of every service, merged by time and prefixed with the service; read again every 5 s.
private struct StackLogsPane: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    @ViewState<[ComposeStackLogs.Line]> private var lines: [ComposeStackLogs.Line] = []
    @ViewState<String> private var filter = ""
    @ViewState<Int> private var reload = 0
    /// The stack `lines` were read for.
    @ViewState<String?> private var linesStack: String? = nil
    private var loaded: Bool { linesStack == stack.name }

    var body: some View {
        let read = loaded ? lines : []
        let width = stack.services.map(\.name.count).max() ?? 4
        let shown = filter.isEmpty ? read : read.filter { $0.text.localizedCaseInsensitiveContains(filter) || $0.service == filter }
        let text = shown.map { $0.service.padding(toLength: width, withPad: " ", startingAt: 0) + " | " + $0.text }.joined(separator: "\n")
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                TextField("Filter, or a service name", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .font(SBFont.secondary)
                    .frame(maxWidth: 260)
                Text("last 200 lines per service · \(stack.containers.count) container\(stack.containers.count == 1 ? "" : "s")")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                Spacer()
                Button("Reload") { reload += 1 }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            OutputPanel(text: text, source: AnyHashable(stack.name + "|" + filter), followsEnd: true,
                        placeholder: stack.isDown ? "\(stack.name) is down." : !loaded ? "" : read.isEmpty ? "No output." : "No lines match “\(filter)”.")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .task(id: stack.name + "#\(reload)") {
            while !Task.isCancelled {
                let current = store.composeStack(stack.name) ?? stack
                let fresh = await store.stackLogs(current)
                if Task.isCancelled { return }
                if fresh != lines { lines = fresh }
                if linesStack != current.name { linesStack = current.name }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

// MARK: Compose file

private struct StackFileKey: Equatable {
    var file: String?
    var project: ComposeProject?
    var problem: String?
}

private struct StackFilePane: View {
    @Environment(Store.self) private var store
    let stack: ComposeStack
    @ViewState<String> private var text = ""

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if let file = stack.file {
                    Text(abbreviatedPath(file))
                        .font(SBFont.monoMedium)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(file)
                }
                if let problem = stack.fileProblem {
                    Text(problem)
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbBad)
                        .lineLimit(1)
                }
                Spacer()
                if let file = stack.file {
                    Button("Open in editor") { store.openComposeFileInEditor(file) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Show in Finder") { store.reveal(file) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
            }
            OutputPanel(text: text, source: AnyHashable(stack.file ?? stack.name), followsEnd: false,
                        placeholder: stack.file == nil ? "No compose file label on \(stack.name)'s containers." : "Can't read the file.",
                        showLineChrome: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        // Keyed by the parsed project too, so an edit to the file (read again on the next refresh) shows here.
        .task(id: StackFileKey(file: stack.file, project: stack.project, problem: stack.fileProblem)) {
            guard let file = stack.file else { text = ""; return }
            if SnapshotMode.isSampleMode { text = SnapshotSampleData.composeYAML; return }
            text = await Task.detached(priority: .userInitiated) {
                (try? String(contentsOf: URL(fileURLWithPath: file), encoding: .utf8)) ?? ""
            }.value
        }
    }
}
