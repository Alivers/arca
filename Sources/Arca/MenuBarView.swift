import SwiftUI
import AppKit
import ArcaCore

/// The menu bar extra: a small panel with the engine, what every container takes from the Mac right now, active alerts
/// and each container's state with quick actions, available while the window is closed.
struct MenuBarPanel: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @ViewState<MenuBarLiveModel> private var live = MenuBarLiveModel()

    var body: some View {
        // Only the middle scrolls: the engine, the totals and the footer stay in view however many containers there are.
        CappedHeight(limit: live.maxHeight) {
            VStack(alignment: .leading, spacing: 0) {
                MenuBarHeader()
                MenuBarRule()
                if store.engine.isRunning {
                    MenuBarTotals(live: live)
                    MenuBarRule()
                    MenuBarScroll(openings: live.openings) {
                        if !store.activeAlerts.isEmpty {
                            MenuBarAlerts()
                            MenuBarRule()
                        }
                        MenuBarContainers(live: live)
                    }
                    if store.diskUsage != nil {
                        MenuBarRule()
                        MenuBarDiskLine()
                    }
                } else {
                    MenuBarEngineOff()
                }
                if let summary = store.updateSummary {
                    MenuBarRule()
                    MenuBarUpdateLine(summary: summary)
                }
                MenuBarRule()
                MenuBarFooter()
            }
        }
        .frame(width: 380)
        // Opaque Crisp surface, like the Deck's chrome: the panel's own glass picked up the wallpaper behind the
        // header and totals and drifted off the palette.
        .background(Color.sbWell)
        .background(MenuBarWindowReader { window in live.attach(to: window, store: store) })
        .onAppear {
            store.onOpenMainWindow = { openWindow(id: "main") }
            store.onCloseMenuBarPanel = { dismiss() }
        }
    }
}

/// As tall as its content asks for, up to `limit`; past it the content is given exactly `limit`, so the scroll view in
/// it shrinks and everything else keeps its height.
private struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The panel's scrolling middle. Its edges fade where more rows wait, with a chevron at the bottom one, so a list that
/// goes on never looks cut off; every opening starts at the top again.
private struct MenuBarScroll<Content: View>: View {
    let openings: Int
    @ViewBuilder let content: Content
    @ViewState<ScrollPosition> private var position = ScrollPosition(edge: .top)
    @ViewState<Bool> private var moreAbove = false
    @ViewState<Bool> private var moreBelow = false
    @ViewState<NextPage> private var nextPage = NextPage()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Hidden: Equatable { var above: Bool; var below: Bool }
    /// Where the chevron scrolls to; a plain object, so scrolling doesn't redraw the panel.
    @MainActor private final class NextPage { var y: CGFloat = 0 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
        }
        .scrollPosition($position)
        // With scroll bars always shown, macOS takes their width from the rows only, off the header's and footer's edge.
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Hidden.self) { geometry in
            Hidden(above: geometry.visibleRect.minY > 4, below: geometry.contentSize.height - geometry.visibleRect.maxY > 4)
        } action: { _, hidden in
            moreAbove = hidden.above
            moreBelow = hidden.below
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            // One row of overlap, and the rows the bottom edge covers come fully into view.
            geometry.visibleRect.minY + max(40, geometry.visibleRect.height - 62)
        } action: { _, y in
            nextPage.y = y
        }
        .overlay(alignment: .top) { edge(shown: moreAbove, from: .top) }
        .overlay(alignment: .bottom) { edge(shown: moreBelow, from: .bottom) }
        .overlay(alignment: .bottom) {
            if moreBelow { chevron }
        }
        .onChange(of: openings) { position.scrollTo(edge: .top) }
    }

    private func edge(shown: Bool, from side: UnitPoint) -> some View {
        // The bottom edge is solid behind the chevron, so it never sits on a half-faded row.
        LinearGradient(stops: [.init(color: .sbWell, location: 0), .init(color: .sbWell, location: side == .top ? 0 : 0.4),
                               .init(color: .sbWell.opacity(0), location: 1)],
                       startPoint: side, endPoint: side == .top ? .bottom : .top)
            .frame(height: side == .top ? 14 : 36)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Scrolls on by a page. It takes the clicks of the solid strip it sits on, which would otherwise open the container
    /// whose row is hidden under it.
    private var chevron: some View {
        MenuBarScrollStrip {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { position.scrollTo(y: nextPage.y) }
        }
        .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14)
        .overlay(alignment: .bottom) {
            Image(systemName: "chevron.compact.down")
                .foregroundStyle(Color.sbInk2)
                .padding(.bottom, 2)
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true)
    }
}

/// The clickable strip under the chevron. An AppKit view, because scroll wheel events over a SwiftUI gesture that lies on
/// top of a scroll view never reach that scroll view; this one hands them on.
private struct MenuBarScrollStrip: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> StripView {
        let view = StripView()
        view.toolTip = "Scroll down"
        view.action = action
        return view
    }

    func updateNSView(_ view: StripView, context: Context) { view.action = action }

    final class StripView: NSView {
        var action: () -> Void = {}
        private weak var scrollView: NSScrollView?

        override func mouseDown(with event: NSEvent) {}

        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
        }

        override func scrollWheel(with event: NSEvent) {
            if scrollView?.window == nil { scrollView = scrollViewBelow() }
            if let scrollView { scrollView.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }

        /// The scroll view this strip lies on: the nearest one in the view tree that covers it.
        private func scrollViewBelow() -> NSScrollView? {
            let strip = convert(bounds, to: nil)
            let centre = NSPoint(x: strip.midX, y: strip.midY)
            func search(_ view: NSView) -> NSScrollView? {
                if let found = view as? NSScrollView, found.convert(found.bounds, to: nil).contains(centre) { return found }
                return view.subviews.lazy.compactMap(search).first
            }
            var ancestor = superview
            while let view = ancestor {
                if let found = search(view) { return found }
                ancestor = view.superview
            }
            return nil
        }
    }
}

/// The status item: Arca's mark (its box yellow while a resource alert is active, red while a container has an issue)
/// with the number of alerts and issues beside it, and optionally the CPU and memory of every running container, from
/// the stats loop's 10 s figures.
struct MenuBarLabel: View {
    let store: Store
    let colour: Bool
    let showsUsage: Bool

    var body: some View {
        let issues = store.engine.isRunning ? store.containers.filter { store.containerIssueText($0) != nil }.count : 0
        let alerts = store.activeAlerts.count
        let tone: ArcaMark.Tone = issues > 0 ? .bad : (alerts > 0 ? .warn : .normal)
        let attention = issues + alerts
        // `liveMetrics` only moves in the background while stats history is on; without it the numbers would freeze.
        let usage = showsUsage && store.engine.isRunning && store.statsRetention.isEnabled ? usageText : nil
        let text = [usage, attention > 0 ? "\(attention)" : nil].compactMap { $0 }.joined(separator: "  ")
        HStack(spacing: 4) {
            Image(nsImage: ArcaMark.menuBarImage(colour: colour, tone: tone))
                .renderingMode(colour ? .original : .template)
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(issues: issues, alerts: alerts, usage: usage))
    }

    private var usageText: String? {
        let running = Set(store.containers.filter(\.running).map(\.id))
        let samples = store.liveMetrics.filter { running.contains($0.key) }.map(\.value)
        guard !samples.isEmpty else { return nil }
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let cpu = samples.compactMap(\.cpuPercent).reduce(0, +) / cores
        let memory = samples.reduce(0) { $0 + $1.memoryBytes }
        return "\(StatsHistory.formatCPU(cpu)) \(StatsHistory.formatBytesCompact(Double(memory)))"
    }

    private func accessibilityText(issues: Int, alerts: Int, usage: String?) -> String {
        var parts = ["Arca"]
        if issues > 0 { parts.append(issues == 1 ? "1 container issue" : "\(issues) container issues") }
        if alerts > 0 { parts.append(alerts == 1 ? "1 active alert" : "\(alerts) active alerts") }
        if let usage { parts.append(usage) }
        return parts.joined(separator: ", ")
    }
}

/// Reads the running containers about every 2 s while the panel is open (it becomes key when it opens and resigns key
/// when it closes), so the totals are live without any work while it is closed.
@MainActor @Observable final class MenuBarLiveModel {
    private(set) var stats: [String: ContainerStats] = [:]
    private(set) var rates: [String: LiveNetworkRate] = [:]
    /// The tallest the panel may get on the screen it opens on.
    private(set) var maxHeight = MenuBarLiveModel.height(on: NSScreen.main)
    /// Counts the panel's openings.
    private(set) var openings = 0
    @ObservationIgnored private var counters: [String: (at: Date, rx: UInt64?, tx: UInt64?)] = [:]
    /// False until the first reading since the panel opened: a CPU value kept from an earlier opening could be hours old.
    @ObservationIgnored private var carriesCPU = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var window: NSWindow?

    func attach(to window: NSWindow, store: Store) {
        guard self.window !== window else { return }
        self.window = window
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self, weak store] _ in
                MainActor.assumeIsolated { if let store { self?.start(store) } }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        ]
        if window.isKeyWindow || window.isVisible { start(store) }
    }

    private static func height(on screen: NSScreen?) -> CGFloat {
        MenuBarList.panelHeight(visibleHeight: Double(screen?.visibleFrame.height ?? 800))
    }

    private func start(_ store: Store) {
        // The panel can open on another display than last time, or the Dock may have moved.
        let height = Self.height(on: window?.screen ?? NSScreen.main)
        if maxHeight != height { maxHeight = height }
        guard loop == nil else { return }
        openings += 1
        // Counters from an earlier opening would turn the time the panel was closed into one averaged rate.
        counters = [:]
        carriesCPU = false
        // The background list read runs every 30 s; read once now so the panel opens on current state.
        Task { await store.refresh(backgroundOnly: true) }
        // `system df` is read only while the window is active; launched to the menu bar, Arca may never have read it.
        if store.diskUsage == nil { Task { await store.refreshSlow(.df) } }
        loop = Task { [weak self, weak store] in
            while !Task.isCancelled {
                guard let self, let store else { return }
                await self.read(store)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
    }

    private func read(_ store: Store) async {
        let ids = store.containers.filter(\.running).map(\.id)
        let reply = await store.readMenuBarStats(ids: ids)
        // The panel closed during the read: `start` resets the counters for the next opening.
        guard !Task.isCancelled else { return }
        guard let rows = reply else {
            if ids.isEmpty, !stats.isEmpty { stats = [:]; rates = [:]; counters = [:] }
            return
        }
        let now = Date()
        var nextStats: [String: ContainerStats] = [:]
        var nextRates: [String: LiveNetworkRate] = [:]
        for row in rows {
            var row = row
            // A read without a CPU baseline keeps the previous value rather than flashing a dash.
            if row.cpuUtilization == nil, carriesCPU { row.cpuUtilization = stats[row.id]?.cpuUtilization }
            nextStats[row.id] = row
            if counters[row.id] == nil, let seeded = store.liveNetworkRates[row.id] {
                // First read of an opening: the stats loop's last 10 s rate until two of these reads give one.
                nextRates[row.id] = seeded
            }
            if let previous = counters[row.id] {
                let interval = now.timeIntervalSince(previous.at)
                nextRates[row.id] = LiveNetworkRate(
                    rx: StatsHistory.deriveRate(earlier: previous.rx, later: row.networkRxBytes, interval: interval),
                    tx: StatsHistory.deriveRate(earlier: previous.tx, later: row.networkTxBytes, interval: interval)
                )
            }
            counters[row.id] = (now, row.networkRxBytes, row.networkTxBytes)
        }
        for id in counters.keys where nextStats[id] == nil { counters[id] = nil }
        if stats != nextStats { stats = nextStats }
        if rates != nextRates { rates = nextRates }
        carriesCPU = true
    }

    struct Totals: Equatable {
        var cpuPercent: Double?
        var memoryBytes: UInt64
        var memoryLimitBytes: UInt64
        var rx: Double?
        var tx: Double?
    }

    var totals: Totals {
        let rows = Array(stats.values)
        let cpu = rows.compactMap(\.cpuPercent)
        let rateRows = Array(rates.values)
        return Totals(
            cpuPercent: cpu.isEmpty ? nil : cpu.reduce(0, +),
            memoryBytes: rows.reduce(0) { $0 + ($1.memoryUsageBytes ?? 0) },
            memoryLimitBytes: rows.reduce(0) { $0 + ($1.memoryLimitBytes ?? 0) },
            rx: rateRows.isEmpty ? nil : rateRows.reduce(0) { $0 + ($1.rx ?? 0) },
            tx: rateRows.isEmpty ? nil : rateRows.reduce(0) { $0 + ($1.tx ?? 0) }
        )
    }
}

/// Hands the panel's window to the live model once the view is in it.
private struct MenuBarWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowView(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowView: NSView {
        let onWindow: @MainActor (NSWindow) -> Void
        init(onWindow: @escaping @MainActor (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}

private struct MenuBarRule: View {
    var body: some View {
        Rectangle().fill(Color.sbHairline).frame(height: 1).padding(.horizontal, 12)
    }
}

/// Opens the main window in front, for actions that continue there (closing Settings, so what they open isn't hidden
/// under its backdrop; the gear reopens it right after).
@MainActor private func showMainWindow(_ store: Store) {
    store.closeSettings()
    store.showMainWindow()
}

// MARK: - Header

private struct MenuBarHeader: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 10) {
            ArcaMarkView()
            VStack(alignment: .leading, spacing: 1) {
                Text("Arca").font(SBFont.nameBold).foregroundStyle(Color.sbInk)
                HStack(spacing: 5) {
                    SBStatusGlyph(status: engineStatus, size: 7.5, decorative: true)
                    Text(engineLine).font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if store.engine.isRunning {
                Button { confirmStopEngine(store) } label: { Image(systemName: "stop.circle") }
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    .disabled(store.isBusy("engine"))
                    .help("Stop engine")
                    .accessibilityLabel("Stop engine")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var engineStatus: SBStatusKind {
        switch store.engine {
        case .running: .ok
        case .checking: .idle
        case .stopped, .missingCLI: .bad
        }
    }

    private var engineLine: String {
        let version = store.installedVersion.map { "Apple Container \($0)" } ?? "Apple Container"
        switch store.engine {
        case .checking: return "\(version) · connecting…"
        case .missingCLI: return "Apple Container isn't installed"
        case .stopped: return "\(version) · stopped"
        case .running: return "\(version) · running"
        }
    }
}

/// The same question as the Engine page: stopping the engine stops every container.
@MainActor private func confirmStopEngine(_ store: Store) {
    NSApp.activate()
    let alert = NSAlert()
    alert.messageText = "Stop Apple Container?"
    let running = store.containers.filter(\.running).map { $0.isBuilder ? "\($0.name) (builder)" : $0.name }
    alert.informativeText = running.isEmpty ? "No containers are running."
        : "These stop with it:\n" + running.prefix(8).joined(separator: "\n") + (running.count > 8 ? "\nand \(running.count - 8) more" : "")
    // Cancel first: it is the default (Return), and the neutral Stop button is never red, like the window's confirms.
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Stop engine")
    if alert.runModal() == .alertSecondButtonReturn { store.stopEngine() }
}

private struct MenuBarEngineOff: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch store.engine {
            case .missingCLI:
                Text("Install Apple Container to run containers.").font(SBFont.body).foregroundStyle(Color.sbInk2)
                Button("Set up in Arca") { showMainWindow(store) }
                    .buttonStyle(SBButtonStyle(tone: .primary))
            case .stopped:
                Text("The engine is stopped. Containers stay stopped until you start them.").font(SBFont.body).foregroundStyle(Color.sbInk2)
                Button(store.isBusy("engine") ? "Starting…" : "Start engine") { store.startEngine() }
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .disabled(store.isBusy("engine"))
            case .checking, .running:
                Text("Connecting to Apple Container…").font(SBFont.body).foregroundStyle(Color.sbInk2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

// MARK: - Totals

/// CPU, memory and network of every running container together, against the whole Mac.
private struct MenuBarTotals: View {
    let live: MenuBarLiveModel
    private let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    private let physicalMemory = ProcessInfo.processInfo.physicalMemory

    var body: some View {
        let totals = live.totals
        HStack(alignment: .top, spacing: 14) {
            tile(
                title: "CPU",
                // Cores, like the rows' percentages (100% is one core) add up to, with the share of the Mac below.
                value: totals.cpuPercent.map { String(format: "%.1f cores", $0 / 100) } ?? "—",
                detail: totals.cpuPercent.map { "\(StatsHistory.formatCPU($0 / cores)) of \(Int(cores)) cores" } ?? "of \(Int(cores)) cores",
                fraction: totals.cpuPercent.map { $0 / (cores * 100) }
            )
            tile(
                title: "Memory",
                value: StatsHistory.formatBytesCompact(Double(totals.memoryBytes)),
                detail: totals.memoryLimitBytes > 0
                    ? "\(StatsHistory.formatBytesCompact(Double(totals.memoryLimitBytes))) given of \(StatsHistory.formatBytesCompact(Double(physicalMemory)))"
                    : "of \(StatsHistory.formatBytesCompact(Double(physicalMemory)))",
                shortDetail: "of \(StatsHistory.formatBytesCompact(Double(physicalMemory)))",
                fraction: Double(totals.memoryBytes) / Double(max(physicalMemory, 1))
            )
            tile(
                title: "Network",
                value: "↓ " + (totals.rx.map(StatsHistory.formatRate) ?? "—"),
                detail: "↑ " + (totals.tx.map(StatsHistory.formatRate) ?? "—"),
                fraction: nil
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// `shortDetail` stands in where many containers make `detail` too long for the tile.
    private func tile(title: String, value: String, detail: String, shortDetail: String? = nil, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            SBSectionHeader(title)
            Text(value).font(SBFont.metric).foregroundStyle(Color.sbInk).lineLimit(1).minimumScaleFactor(0.75)
            ViewThatFits(in: .horizontal) {
                Text(detail)
                if let shortDetail { Text(shortDetail) }
            }
            .font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1).minimumScaleFactor(0.85)
            if let fraction {
                SBUsageBar(fraction: fraction).frame(height: 3).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Alerts

private struct MenuBarAlerts: View {
    @Environment(Store.self) private var store
    @ViewState<Bool> private var showAll = false
    /// Alerts shown before the rest fold behind a "more" row, so they never push the containers out of view.
    private let limit = 3

    var body: some View {
        let alerts = store.activeAlerts
        // Folding away a single alert would only swap its row for another.
        let folds = alerts.count > limit + 1
        VStack(alignment: .leading, spacing: 2) {
            SBSectionHeader("Alerts").padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
            ForEach(folds && !showAll ? Array(alerts.prefix(limit)) : alerts) { alert in
                MenuBarRow {
                    showMainWindow(store)
                    store.focus(.container(alert.containerID), subTab: .stats, forceTrace: true)
                } content: { _ in
                    Image(systemName: alert.sfSymbol).foregroundStyle(Color.sbWarn).frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        // Real alert titles start with the container's name already.
                        Text(alert.title.hasPrefix(alert.containerName) ? alert.title : "\(alert.containerName) · \(alert.title)")
                            .font(SBFont.bodyMedium).foregroundStyle(Color.sbInk).lineLimit(1)
                        Text(alert.detail).font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right").font(SBFont.secondary).foregroundStyle(Color.sbInk3)
                }
                .help("Open Stats")
            }
            if folds {
                MenuBarRow(compact: true) { showAll.toggle() } content: { _ in
                    MenuBarFoldChevron(open: showAll)
                    Text(showAll ? "Show fewer alerts" : "\(alerts.count - limit) more alerts").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk2)
                    Spacer()
                }
            }
        }
        .padding(.bottom, 8)
        .sbAnimation(value: showAll)
    }
}

// MARK: - Containers

private struct MenuBarContainers: View {
    @Environment(Store.self) private var store
    let live: MenuBarLiveModel
    @ViewState<Bool> private var showStopped = false
    /// Stacks the user folded or unfolded; the others follow `MenuBarList.opensByDefault`.
    @ViewState<[String: Bool]> private var openStacks = [:]
    /// Containers that had an issue since the panel opened; they keep their place once it clears.
    @ViewState<Set<String>> private var recentIssues = []

    var body: some View {
        // One that failed isn't running, but it is the row to see, so it never hides among the stopped ones.
        let issues = Set(store.containers.filter { store.containerIssueText($0) != nil }.map(\.id))
        let list = MenuBarList(containers: store.containers, issues: issues, recent: recentIssues)
        VStack(alignment: .leading, spacing: list.isCompact ? 0 : 2) {
            HStack {
                SBSectionHeader("Containers")
                Spacer()
                Text(summary(issues: issues.count))
                    .font(SBFont.secondary).foregroundStyle(Color.sbInk2).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            if list.groups.isEmpty {
                Text("No running containers").font(SBFont.body).foregroundStyle(Color.sbInk2)
                    .padding(.horizontal, 14).padding(.vertical, 4)
            }
            ForEach(list.groups) { group in
                switch group {
                case .container(let row):
                    MenuBarContainerRow(container: row, stats: live.stats[row.id], rate: live.rates[row.id], compact: list.isCompact)
                case .stack(let stack):
                    let open = openStacks[stack.name] ?? list.opensByDefault(stack)
                    MenuBarStackRow(stack: stack, live: live, open: open) { openStacks[stack.name] = !open }
                    if open {
                        ForEach(stack.rows) { row in
                            MenuBarContainerRow(container: row, stats: live.stats[row.id], rate: live.rates[row.id], compact: list.isCompact, inStack: true)
                        }
                    }
                }
            }
            if !list.stopped.isEmpty {
                MenuBarRow(compact: list.isCompact) { showStopped.toggle() } content: { _ in
                    MenuBarFoldChevron(open: showStopped)
                    Text("Stopped (\(list.stopped.count))").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk2)
                    Spacer()
                }
                .accessibilityLabel(showStopped ? "Hide stopped containers" : "Show stopped containers")
                if showStopped {
                    ForEach(list.stopped) { row in MenuBarContainerRow(container: row, stats: nil, rate: nil, compact: true) }
                }
            }
            if let builder = list.builder {
                MenuBarContainerRow(container: builder, stats: live.stats[builder.id], rate: live.rates[builder.id], compact: true)
            }
        }
        .padding(.bottom, 8)
        .sbAnimation(value: showStopped)
        .sbAnimation(value: openStacks)
        .onChange(of: issues, initial: true) { _, now in recentIssues.formUnion(now) }
        .onChange(of: live.openings) { recentIssues = issues }
    }

    private func summary(issues: Int) -> String {
        let running = store.runningContainersCount
        let stopped = store.userContainers.count - running
        var parts = ["\(running) running"]
        if issues > 0 { parts.append(issues == 1 ? "1 issue" : "\(issues) issues") }
        if stopped > 0 { parts.append("\(stopped) stopped") }
        return parts.joined(separator: " · ")
    }
}

private struct MenuBarFoldChevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(SBFont.secondaryMedium)
            .rotationEffect(.degrees(open ? 90 : 0))
            .foregroundStyle(Color.sbInk2)
            .frame(width: 14)
    }
}

/// The columns at a row's right end, the same in every row, so the numbers line up down the list and a row's name keeps
/// its width when hovering swaps the port plug for the actions.
private struct MenuBarTrailing<Accessory: View>: View {
    var cpuPercent: Double?
    var memoryBytes: UInt64?
    var help = ""
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 6) {
            if let memoryBytes {
                HStack(spacing: 6) {
                    Text(cpuPercent.map(StatsHistory.formatCPU) ?? "—").frame(width: 42, alignment: .trailing)
                    // Five characters, like the "1024M" of a container at a 1 GB limit, take all of 34 pt.
                    Text(StatsHistory.formatBytesCompact(Double(memoryBytes))).frame(width: 36, alignment: .trailing)
                }
                // On the numbers only: the port plug and the hover buttons have their own.
                .help(help)
            }
            // An overlay on a fixed space: a frame around an empty accessory takes no room, and the numbers would move over.
            Color.clear.frame(width: 70, height: 22).overlay(alignment: .trailing) { accessory }
        }
        .font(SBFont.monoSmall)
        .foregroundStyle(Color.sbInk2)
        .lineLimit(1)
    }
}

/// A compose stack's header: its light, how many services are up and what they use together. Clicking it shows or hides
/// the services.
private struct MenuBarStackRow: View {
    @Environment(Store.self) private var store
    let stack: MenuBarList.Stack
    let live: MenuBarLiveModel
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        let compose = store.composeStack(stack.name)
        let stats = stack.rows.compactMap { live.stats[$0.id] }
        let cpu = stats.compactMap(\.cpuPercent)
        let busy = store.isBusy("stack " + stack.name)
        let count = compose.map(store.stackCountText) ?? "\(stack.rows.count(where: \.running))/\(stack.rows.count) up"
        MenuBarRow(compact: true, action: toggle) { hovering in
            MenuBarFoldChevron(open: open)
            SBStatusGlyph(status: compose.map(store.stackStatusKind) ?? (stack.hasIssue ? .bad : .ok), size: 8.5, decorative: true)
                .frame(width: 14)
            Text(stack.name).font(SBFont.bodySemibold).foregroundStyle(Color.sbInk)
                .lineLimit(1).truncationMode(.middle)
                .help(stack.name)
            Spacer(minLength: 0)
            MenuBarTrailing(
                cpuPercent: cpu.isEmpty ? nil : cpu.reduce(0, +),
                memoryBytes: stats.isEmpty ? nil : stats.reduce(0) { $0 + ($1.memoryUsageBytes ?? 0) },
                help: stats.isEmpty ? "" : "CPU and memory of \(stack.name)'s containers together"
            ) {
                if busy {
                    ProgressView().controlSize(.small)
                } else if hovering {
                    HStack(spacing: 0) {
                        if let compose {
                            MenuBarIconButton(symbol: "arrow.clockwise", title: "Restart stack", subject: stack.name) { store.stackRestart(compose) }
                        }
                        MenuBarIconButton(symbol: "macwindow", title: "Open in Arca", subject: stack.name) { openInArca() }
                    }
                } else {
                    // In the ports' column, so the name gets the width.
                    Text(count).font(SBFont.secondary.monospacedDigit())
                }
            }
        }
        .contextMenu {
            Button("Open in Arca") { openInArca() }
            Button("Logs") { showMainWindow(store); store.focus(.stack(stack.name), subTab: .logsExec) }
            if let compose {
                Divider()
                Button("Restart stack") { store.stackRestart(compose) }.disabled(busy)
            }
        }
        .accessibilityLabel("Stack \(stack.name), \(count)\(stack.hasIssue ? ", has an issue" : "")")
        .accessibilityHint(open ? "Hides its containers" : "Shows its containers")
    }

    private func openInArca() {
        showMainWindow(store)
        store.focus(.stack(stack.name))
    }
}

private struct MenuBarIconButton: View {
    let symbol: String
    let title: String
    let subject: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 13) }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .help(title)
            .accessibilityLabel("\(title) \(subject)")
    }
}

/// One container: its status light (green while running and healthy, yellow while its healthcheck is still starting,
/// red with the cause when it has an issue), name and image or state, live CPU and memory, its port, and on hover the
/// actions. Clicking it opens the container in Arca. A `compact` row is one line without the image, which its tooltip
/// has; an issue always keeps its second line, because the cause is what to read.
private struct MenuBarContainerRow: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    let stats: ContainerStats?
    let rate: LiveNetworkRate?
    let compact: Bool
    var inStack = false

    var body: some View {
        let issue = store.containerIssueText(container)
        let busy = store.isBusy(container.id)
        let starting = container.running && store.composeHealth[container.id] == .starting
        let oneLine = compact && issue == nil
        MenuBarRow(compact: oneLine) {
            showMainWindow(store)
            store.focus(.container(container.id))
        } content: { hovering in
            SBStatusGlyph(status: status(issue: issue), size: 8.5, label: statusLabel(issue: issue))
                .frame(width: 14)
                .padding(.leading, inStack ? 22 : 0)
            if oneLine {
                Text(MenuBarList.title(of: container, inStack: inStack)).font(SBFont.bodyMedium)
                    .foregroundStyle(container.running ? Color.sbInk : Color.sbInk2)
                    .lineLimit(1).truncationMode(.middle)
                    .help("\(container.name)\n\(secondLine(issue: nil))")
                if container.isBuilder {
                    Text("builder").font(SBFont.secondary).foregroundStyle(Color.sbInk2).fixedSize()
                        .help("Runs container build. Not counted among your containers.")
                }
                if starting {
                    Text("starting").font(SBFont.secondary).foregroundStyle(Color.sbWarn).fixedSize()
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(MenuBarList.title(of: container, inStack: inStack)).font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                        .lineLimit(1).truncationMode(.middle)
                    Text(secondLine(issue: issue)).font(SBFont.secondary)
                        .foregroundStyle(issue != nil ? Color.sbBad : (starting ? Color.sbWarn : Color.sbInk2))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            // The numbers stay while the pointer is on the row; the actions take the port plug's place.
            let shown = container.running ? stats : nil
            MenuBarTrailing(cpuPercent: shown?.cpuPercent, memoryBytes: shown.map { $0.memoryUsageBytes ?? 0 }, help: shown.map(usageHelp) ?? "") {
                if hovering || busy {
                    actions(busy: busy)
                } else if container.running, let port = container.portMappings.first(where: { $0.url != nil }), let url = port.url {
                    Button(":\(String(port.hostPort)) ↗") { NSWorkspace.shared.open(url) }
                        .buttonStyle(SBButtonStyle(tone: .plug, compact: true))
                        .fixedSize()
                        .help("Open \(url.absoluteString)")
                }
            }
        }
        .contextMenu { menu }
    }

    @ViewBuilder private func actions(busy: Bool) -> some View {
        HStack(spacing: 0) {
            if busy {
                ProgressView().controlSize(.small)
            } else if container.running {
                iconButton("terminal", "Open shell in Terminal") { store.openShell(container) }
                iconButton("arrow.clockwise", "Restart") { store.restart(container) }
                iconButton("stop.fill", "Stop") { store.stop(container) }
            } else {
                iconButton("play.fill", "Start") { store.start(container) }
            }
        }
    }

    private func iconButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        MenuBarIconButton(symbol: symbol, title: title, subject: container.name, action: action)
    }

    @ViewBuilder private var menu: some View {
        Button("Open in Arca") { showMainWindow(store); store.focus(.container(container.id)) }
        Button("Logs") { showMainWindow(store); store.focus(.container(container.id), subTab: .logsExec) }
        if container.running {
            Button("Stats") { showMainWindow(store); store.focus(.container(container.id), subTab: .stats) }
            ForEach(container.portMappings.compactMap(\.url), id: \.self) { url in
                Button("Open \(url.host() ?? "localhost"):\(url.port ?? 0)") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("Open shell in Terminal") { store.openShell(container) }
            Button("Restart") { store.restart(container) }
                .disabled(store.isBusy(container.id))
            Button("Stop") { store.stop(container) }
                .disabled(store.isBusy(container.id))
        } else {
            Divider()
            Button("Start") { store.start(container) }
                .disabled(store.isBusy(container.id))
        }
    }

    private func status(issue: String?) -> SBStatusKind {
        if issue != nil { return .bad }
        guard container.running else { return .idle }
        return store.composeHealth[container.id] == .starting ? .warn : .ok
    }

    private func statusLabel(issue: String?) -> String {
        if let issue { return issue }
        guard container.running else { return "Stopped" }
        switch store.composeHealth[container.id] {
        case .starting: return "Starting"
        case .healthy: return "Running, healthy"
        default: return "Running"
        }
    }

    private func secondLine(issue: String?) -> String {
        if let issue { return issue }
        let image = ImageReference.displayParts(container.image, digest: "").name
        if container.running, store.composeHealth[container.id] == .starting { return "starting · \(image)" }
        if container.running, store.composeHealth[container.id] == .healthy { return "healthy · \(image)" }
        return container.running ? image : "stopped · \(image)"
    }

    private func usageHelp(_ stats: ContainerStats) -> String {
        var lines = ["CPU \(stats.cpuPercent.map(StatsHistory.formatCPU) ?? "—") (100% is one core)"]
        let used = StatsHistory.formatBytesCompact(Double(stats.memoryUsageBytes ?? 0))
        if let limit = stats.memoryLimitBytes, limit > 0 {
            lines.append("Memory \(used) of \(StatsHistory.formatBytesCompact(Double(limit)))")
        } else {
            lines.append("Memory \(used)")
        }
        if let rate {
            lines.append("Network ↓ \(StatsHistory.formatRate(rate.rx ?? 0)) ↑ \(StatsHistory.formatRate(rate.tx ?? 0))")
        }
        return lines.joined(separator: "\n")
    }
}

/// A full-width panel row with the hover fill; `content` learns whether the pointer is on it.
private struct MenuBarRow<Content: View>: View {
    var compact = false
    let action: () -> Void
    @ViewBuilder let content: (Bool) -> Content
    @ViewState<Bool> private var hovering = false

    var body: some View {
        HStack(spacing: 8) { content(hovering) }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 2 : 5)
            .frame(maxWidth: .infinity, minHeight: compact ? 26 : 34, alignment: .leading)
            .background(hovering ? Color.sbHover : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onTapGesture(perform: action)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
            .padding(.horizontal, 6)
    }
}

// MARK: - Disk and footer

private struct MenuBarDiskLine: View {
    @Environment(Store.self) private var store

    var body: some View {
        let overview = store.diskOverviewCore
        MenuBarRow {
            showMainWindow(store)
            store.openDiskDeck()
        } content: { _ in
            Image(systemName: "internaldrive").foregroundStyle(Color.sbInk2).frame(width: 14)
            Text("Arca uses \(DiskOverview.formatBytes(overview.totalBytes))").font(SBFont.body).foregroundStyle(Color.sbInk).lineLimit(1)
            if overview.reclaimableBytes > 0 {
                Text("· \(DiskOverview.formatBytes(overview.reclaimableBytes)) reclaimable")
                    .font(SBFont.body).foregroundStyle(Color.sbInk2).lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(SBFont.secondary).foregroundStyle(Color.sbInk3)
        }
        .help("Open Disk in Arca")
        .padding(.vertical, 4)
    }
}

/// Shown only while there is an update; opens the Updates sheet.
private struct MenuBarUpdateLine: View {
    @Environment(Store.self) private var store
    let summary: String

    var body: some View {
        MenuBarRow {
            showMainWindow(store)
            store.present(.updates)
        } content: { _ in
            Image(systemName: "arrow.down.circle").foregroundStyle(Color.sbAccent).frame(width: 14)
            Text(summary).font(SBFont.bodyMedium).foregroundStyle(Color.sbInk).lineLimit(1)
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(SBFont.secondary).foregroundStyle(Color.sbInk3)
        }
        .help("Open Updates in Arca")
        .padding(.vertical, 4)
    }
}

private struct MenuBarFooter: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 6) {
            if store.engine.isRunning {
                Button { showMainWindow(store); store.present(.run(RunOptions())) } label: {
                    Label("Run container", systemImage: "plus")
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            Spacer(minLength: 6)
            Button("Open Arca") { showMainWindow(store) }
                .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
            Button { showMainWindow(store); store.openSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .help("Settings")
                .accessibilityLabel("Settings")
            Button { store.requestQuit() } label: { Image(systemName: "power") }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                .help("Quit Arca")
                .accessibilityLabel("Quit Arca")
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
