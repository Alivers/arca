import SwiftUI
import AppKit
import Charts
import ArcaCore

enum StatsChartKind: Hashable {
    case cpu, memory, network, processes
}

enum StatsTooltipMode: Equatable {
    case full
    case networkOnly
}

/// Shared Live / 1H / 6H / 24H / 7D range control used by both the Stats tab and Network Overview Traffic.
/// Uses plain value/reference parameters (no closure) so target switches with the same range skip rebuilding the glass segments.
struct StatsRangePicker: View {
    @Environment(Store.self) private var store
    @Binding var selectedRange: StatsTimeRange
    var rememberInStore: Bool = false
    var hoverModel: StatsHoverModel? = nil

    var body: some View {
        SBSegmentedGroup(spacing: 1) {
            ForEach(StatsTimeRange.allCases) { range in
                SBSegmentButton(label: range.rawValue, active: selectedRange == range) {
                    selectedRange = range
                    if rememberInStore { store.preferredStatsRange = range }
                    hoverModel?.clear()
                }
            }
        }
    }
}

/// Small observable hover state read ONLY by `StatsHoverOverlayView` so mouse movement never rebuilds the `Chart` mark hierarchies.
@MainActor @Observable
final class StatsHoverModel {
    var hoveredChart: StatsChartKind? = nil
    var snappedPoint: StatsChartPoint? = nil
    var focusedEvent: ResourceEvent? = nil
    var isPinned = false

    var anchorTimestamp: Date? {
        if isPinned, let ev = focusedEvent { return ev.timestamp }
        return snappedPoint?.timestamp ?? focusedEvent?.timestamp
    }

    func update(date: Date?, chart: StatsChartKind?, in series: StatsSeries, events: [ResourceEvent] = []) {
        guard let date, let chart else {
            if !isPinned { clear() }
            return
        }
        isPinned = false
        let snapLimit = max(series.range.gapThresholdSeconds * 0.5, series.range.duration * 0.015)
        let nearest = series.points.isEmpty ? nil : StatsHistory.nearestPoint(to: date, in: series.points, maxDistance: snapLimit)
        let ev = ResourceEvent.nearest(to: nearest?.timestamp ?? date, in: events, range: series.range)
        if nearest == nil && ev == nil {
            clear(ifChart: chart)
            return
        }
        if hoveredChart != chart { hoveredChart = chart }
        if snappedPoint?.id != nearest?.id { snappedPoint = nearest }
        if focusedEvent?.id != ev?.id { focusedEvent = ev }
    }

    /// Snaps hover directly to a specific marker event (e.g. when hovering a glyph inside a chart's plot area).
    func hoverEvent(_ event: ResourceEvent, chart: StatsChartKind, in series: StatsSeries) {
        if isPinned && focusedEvent?.id == event.id { return }
        isPinned = false
        hoveredChart = chart
        focusedEvent = event
        let snapLimit = max(series.range.gapThresholdSeconds * 0.75, series.range.duration * 0.04)
        snappedPoint = series.points.isEmpty ? nil : StatsHistory.nearestPoint(to: event.timestamp, in: series.points, maxDistance: snapLimit)
    }

    /// Moves and pins the crosshair directly to an event (triggered by clicking an event in the Events list or marker).
    func focus(event: ResourceEvent, in series: StatsSeries) {
        if isPinned && focusedEvent?.id == event.id {
            clear()
            return
        }
        isPinned = true
        focusedEvent = event
        let hasCPUPoints = series.points.contains { $0.cpuPercent != nil }
        hoveredChart = (event.kind == .memoryAtLimit || !hasCPUPoints) ? .memory : .cpu
        let snapLimit = max(series.range.gapThresholdSeconds * 0.75, series.range.duration * 0.04)
        snappedPoint = series.points.isEmpty ? nil : StatsHistory.nearestPoint(to: event.timestamp, in: series.points, maxDistance: snapLimit)
    }

    func updateForSnapshot(fraction: Double?, in series: StatsSeries, events: [ResourceEvent] = []) {
        guard let fraction, !series.points.isEmpty else {
            if hoveredChart != nil || snappedPoint != nil || focusedEvent != nil { clear() }
            return
        }
        isPinned = false
        let span = series.endDate.timeIntervalSince(series.startDate)
        let targetDate = series.startDate.addingTimeInterval(span * fraction)
        let snapLimit = max(series.range.gapThresholdSeconds * 0.5, series.range.duration * 0.05)
        let nearest = StatsHistory.nearestPoint(to: targetDate, in: series.points, maxDistance: snapLimit)
        let ev = ResourceEvent.nearest(to: nearest?.timestamp ?? targetDate, in: events, range: series.range)
        if hoveredChart != .cpu { hoveredChart = .cpu }
        if snappedPoint?.id != nearest?.id { snappedPoint = nearest }
        if focusedEvent?.id != ev?.id { focusedEvent = ev }
    }

    func clear(ifChart chart: StatsChartKind? = nil) {
        if isPinned && chart != nil { return }
        if let chart, hoveredChart != chart { return }
        isPinned = false
        if hoveredChart != nil { hoveredChart = nil }
        if snappedPoint != nil { snappedPoint = nil }
        if focusedEvent != nil { focusedEvent = nil }
    }
}

/// Observable data model read ONLY by the readout strip and chart canvas so ~1.5 s live ticks
/// never re-evaluate `ContainerStatsView` or `StatsRangePicker` (and its Liquid Glass segment buttons).
@MainActor @Observable
private final class StatsChartDataModel {
    var prepared: PreparedStatsSeries
    var rangeEvents: [ResourceEvent] = []
    var historyLoadedOnce = false
    var liveFailure: String? = nil
    var latestRecordedDate: Date? = nil

    @ObservationIgnored var liveSeries: StatsSeries = .empty(range: .live)
    @ObservationIgnored var historySeries: StatsSeries = .empty(range: .oneHour)
    @ObservationIgnored private var preparedScale: (cpuCores: Int?, memoryLimitBytes: UInt64?)? = nil

    init(initialRange: StatsTimeRange) {
        self.prepared = .empty(range: initialRange)
    }

    func rebuildPrepared(selectedRange: StatsTimeRange, cpuCores: Int?, memoryLimitBytes: UInt64?) {
        let active = selectedRange == .live ? liveSeries : historySeries
        // Skip only a rebuild that cannot change anything: both empty, same range, and the same axis scale inputs.
        if active.isEmpty && prepared.series.isEmpty
            && active.range == prepared.series.range
            && rangeEvents.isEmpty && prepared.sortedEventsDescending.isEmpty,
           let scale = preparedScale, scale.cpuCores == cpuCores, scale.memoryLimitBytes == memoryLimitBytes {
            return
        }
        preparedScale = (cpuCores, memoryLimitBytes)
        prepared = PreparedStatsSeries.build(
            series: active,
            events: rangeEvents,
            cpuCores: cpuCores,
            memoryLimitBytes: memoryLimitBytes
        )
    }
}

/// Adaptive CPU, memory, network, and process charts for a container or cluster node,
/// supporting live ~1.5 s sampling and persisted SQLite history (1H / 6H / 24H / 7D).
struct ContainerStatsView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorSchemeContrast) private var contrast

    let targetID: String
    let targetName: String
    let running: Bool
    let cpuCores: Int?
    let memoryLimitBytes: UInt64?
    let isClusterNode: Bool

    init(container: ContainerRow, initialRange: StatsTimeRange = .live) {
        self.targetID = container.id
        self.targetName = container.name
        self.running = container.running
        self.cpuCores = container.details?.cpus ?? StatsHistory.parseCPUs(from: container.status)
        self.memoryLimitBytes = container.details?.memoryLimitBytes
        self.isClusterNode = false
        self._selectedRange = ViewState(initialValue: initialRange)
        self._dataModel = ViewState(initialValue: StatsChartDataModel(initialRange: initialRange))
    }

    init(
        id: String,
        name: String,
        running: Bool,
        cpuCores: Int? = nil,
        memoryLimitBytes: UInt64? = nil,
        isClusterNode: Bool = false,
        initialRange: StatsTimeRange = .live
    ) {
        self.targetID = id
        self.targetName = name
        self.running = running
        self.cpuCores = cpuCores
        self.memoryLimitBytes = memoryLimitBytes
        self.isClusterNode = isClusterNode
        self._selectedRange = ViewState(initialValue: initialRange)
        self._dataModel = ViewState(initialValue: StatsChartDataModel(initialRange: initialRange))
    }

    private struct TargetKey: Hashable {
        let id: String
        let running: Bool
    }

    private struct LiveTaskKey: Hashable {
        let id: String
        let running: Bool
        let isLive: Bool
    }

    private struct HistoryTaskKey: Hashable {
        let id: String
        let range: StatsTimeRange
        let revision: Int
        let retention: StatsRetention
    }

    @ViewState<StatsTimeRange> private var selectedRange: StatsTimeRange
    @ViewState<String> private var loadedTargetID = ""
    @ViewState<StatsChartDataModel> private var dataModel: StatsChartDataModel
    @ViewState<StatsHoverModel> private var hoverModel = StatsHoverModel()

    private var separatorColor: Color { contrast == .increased ? .sbBorder : .sbHairline }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StatsRangePicker(selectedRange: $selectedRange, rememberInStore: true, hoverModel: hoverModel)

                StatsTopBarStatusAndReadouts(
                    dataModel: dataModel,
                    selectedRange: selectedRange,
                    running: running,
                    cpuCores: cpuCores,
                    memoryLimitBytes: memoryLimitBytes
                )
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color.sbWell)

            Rectangle().fill(separatorColor).frame(height: 1)

            StatsChartCanvas(
                dataModel: dataModel,
                hoverModel: hoverModel,
                selectedRange: $selectedRange,
                targetName: targetName,
                running: running,
                cpuCores: cpuCores,
                memoryLimitBytes: memoryLimitBytes,
                isClusterNode: isClusterNode
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: TargetKey(id: targetID, running: running)) {
            await initializeTarget()
        }
        .task(id: LiveTaskKey(id: targetID, running: running, isLive: selectedRange == .live)) {
            await runLiveLoop()
        }
        .task(id: HistoryTaskKey(
            id: targetID,
            range: selectedRange,
            revision: store.statsHistoryRevision,
            retention: store.statsRetention
        )) {
            await refreshHistory()
        }
        .onChange(of: selectedRange) { _, nextRange in
            dataModel.rebuildPrepared(
                selectedRange: nextRange,
                cpuCores: cpuCores,
                memoryLimitBytes: memoryLimitBytes
            )
            syncHoverAfterSeriesChange()
        }
        .onChange(of: store.snapshotStatsRange) { _, overrideRange in
            guard SnapshotMode.isSampleMode, let overrideRange else { return }
            hoverModel.clear()
            selectedRange = overrideRange
        }
        .onChange(of: store.snapshotStatsHoverFraction) { _, frac in
            guard SnapshotMode.isSampleMode else { return }
            hoverModel.updateForSnapshot(fraction: frac, in: dataModel.prepared.series, events: dataModel.rangeEvents)
        }
    }

    private func syncHoverAfterSeriesChange() {
        let active = dataModel.prepared.series
        if SnapshotMode.isSampleMode {
            hoverModel.updateForSnapshot(
                fraction: store.snapshotStatsHoverFraction,
                in: active,
                events: dataModel.rangeEvents
            )
        } else if active.isEmpty {
            hoverModel.clear()
        }
    }

    // MARK: - Data Loading & Live Sampling

    private func initializeTarget() async {
        let targetChanged = loadedTargetID != targetID
        loadedTargetID = targetID
        hoverModel.clear()
        dataModel.liveFailure = nil

        if SnapshotMode.isSampleMode, let overrideRange = store.snapshotStatsRange {
            selectedRange = overrideRange
        } else if running || store.preferredStatsRange?.usesHistory == true {
            selectedRange = StatsTimeRange.resolve(
                preferred: store.preferredStatsRange,
                running: running,
                latestRecordedDate: nil
            )
        }

        if targetChanged {
            dataModel.liveSeries = .empty(range: .live)
            dataModel.historySeries = .empty(range: selectedRange.usesHistory ? selectedRange : .oneHour)
            dataModel.rangeEvents = []
            dataModel.historyLoadedOnce = false
            dataModel.rebuildPrepared(selectedRange: selectedRange, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
            syncHoverAfterSeriesChange()
        }

        let latest = await store.latestStatsTimestamp(containerID: targetID)
        if Task.isCancelled { return }
        dataModel.latestRecordedDate = latest

        let previousRange = selectedRange
        if SnapshotMode.isSampleMode, let overrideRange = store.snapshotStatsRange {
            selectedRange = overrideRange
        } else {
            selectedRange = StatsTimeRange.resolve(
                preferred: store.preferredStatsRange,
                running: running,
                latestRecordedDate: latest
            )
        }
        // A changed range rebuilds through `.onChange(of: selectedRange)`; otherwise rebuild here so a running-state
        // change on the same target still picks up new CPU / memory scale inputs.
        if selectedRange == previousRange {
            dataModel.rebuildPrepared(selectedRange: selectedRange, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
            syncHoverAfterSeriesChange()
        }
    }

    private func refreshHistory() async {
        if !selectedRange.usesHistory {
            guard !SnapshotMode.isSampleMode else { return }
            let now = Date()
            let loadedEvents = await store.queryStatsEvents(
                containerID: targetID,
                from: now.addingTimeInterval(-StatsTimeRange.live.duration),
                to: now,
                range: .live
            )
            if !Task.isCancelled && dataModel.rangeEvents != loadedEvents {
                dataModel.rangeEvents = loadedEvents
                dataModel.rebuildPrepared(selectedRange: selectedRange, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
                syncHoverAfterSeriesChange()
            }
            return
        }
        let loaded = await store.queryStatsHistory(
            containerID: targetID,
            range: selectedRange,
            cpuCores: cpuCores,
            memoryLimitBytes: memoryLimitBytes
        )
        let loadedEvents = await store.queryStatsEvents(
            containerID: targetID,
            from: loaded.startDate,
            to: loaded.endDate,
            range: selectedRange
        )
        if Task.isCancelled { return }
        dataModel.historySeries = loaded
        dataModel.rangeEvents = loadedEvents
        dataModel.historyLoadedOnce = true
        dataModel.rebuildPrepared(selectedRange: selectedRange, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
        syncHoverAfterSeriesChange()
        if loaded.isEmpty {
            dataModel.latestRecordedDate = await store.latestStatsTimestamp(containerID: targetID)
        }
    }

    /// Runs ~1.5 s live sampling ONLY while the Stats tab is visible, the range is Live, and the target is running.
    /// Keeps samples local to this task invocation so target switches can never mix samples across containers.
    private func runLiveLoop() async {
        guard selectedRange == .live, running else { return }
        dataModel.liveFailure = nil
        dataModel.liveSeries = .empty(range: .live)
        dataModel.rebuildPrepared(selectedRange: .live, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)

        if SnapshotMode.isSampleMode {
            let sample = await store.queryStatsHistory(
                containerID: targetID,
                range: .live,
                cpuCores: cpuCores,
                memoryLimitBytes: memoryLimitBytes
            )
            let sampleEvents = await store.queryStatsEvents(
                containerID: targetID,
                from: sample.startDate,
                to: sample.endDate,
                range: .live
            )
            if !Task.isCancelled {
                dataModel.liveSeries = sample
                dataModel.rangeEvents = sampleEvents
                dataModel.rebuildPrepared(selectedRange: .live, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
                syncHoverAfterSeriesChange()
            }
            return
        }

        let activeTargetID = targetID
        var localSamples = await store.recentRawStatsSamples(
            containerID: activeTargetID,
            seconds: StatsTimeRange.live.duration + 15
        )
        if Task.isCancelled { return }
        if !localSamples.isEmpty {
            let now = Date()
            dataModel.liveSeries = StatsHistory.buildSeries(
                fromRaw: localSamples,
                range: .live,
                startDate: now.addingTimeInterval(-StatsTimeRange.live.duration),
                endDate: now
            )
            dataModel.rebuildPrepared(selectedRange: .live, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
            syncHoverAfterSeriesChange()
        }
        let initialNow = Date()
        let initialEvents = await store.queryStatsEvents(
            containerID: activeTargetID,
            from: initialNow.addingTimeInterval(-StatsTimeRange.live.duration),
            to: initialNow,
            range: .live
        )
        if !Task.isCancelled {
            dataModel.rangeEvents = initialEvents
            dataModel.rebuildPrepared(selectedRange: .live, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
            syncHoverAfterSeriesChange()
        }

        while !Task.isCancelled {
            do {
                guard let current = try await store.readLiveStats(id: activeTargetID) else {
                    if Task.isCancelled { return }
                    throw ArcaError.message("No statistics returned for \(targetName).")
                }
                if Task.isCancelled { return }
                let now = Date()
                let cutoff = now.addingTimeInterval(-StatsTimeRange.live.duration)
                if current.memoryUsageBytes != nil {
                    localSamples.append(StatsSample(from: current, at: now))
                }
                localSamples.removeAll { $0.timestamp < cutoff.addingTimeInterval(-15) }
                dataModel.liveSeries = StatsHistory.buildSeries(
                    fromRaw: localSamples,
                    range: .live,
                    startDate: cutoff,
                    endDate: now
                )
                dataModel.liveFailure = nil
                dataModel.rebuildPrepared(selectedRange: .live, cpuCores: cpuCores, memoryLimitBytes: memoryLimitBytes)
                syncHoverAfterSeriesChange()
            } catch {
                if Task.isCancelled { return }
                dataModel.liveFailure = error.localizedDescription
                try? await Task.sleep(for: .seconds(3))
                continue
            }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }
}

/// Top-bar status text and compact inline readouts isolated from `StatsRangePicker`.
private struct StatsTopBarStatusAndReadouts: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let dataModel: StatsChartDataModel
    let selectedRange: StatsTimeRange
    let running: Bool
    let cpuCores: Int?
    let memoryLimitBytes: UInt64?

    private var separatorColor: Color { contrast == .increased ? .sbBorder : .sbHairline }

    var body: some View {
        let activeSeries = dataModel.prepared.series
        let effectiveMemoryLimit = activeSeries.memoryLimitBytes ?? memoryLimitBytes
        let isRangeSummary = selectedRange.usesHistory || !running
        let latest = activeSeries.latest

        let cpuVal: String = {
            if isRangeSummary {
                return activeSeries.cpuAvg.map { "avg \(StatsHistory.formatCPU($0))" } ?? "—"
            }
            return latest?.cpuPercent.map(StatsHistory.formatCPU) ?? "—"
        }()
        let cpuSub: String? = {
            if let peak = activeSeries.cpuPeak {
                if isRangeSummary {
                    return "pk \(StatsHistory.formatCPU(peak))"
                }
                if let cur = latest?.cpuPercent, peak > cur + 2 {
                    return "pk \(StatsHistory.formatCPU(peak))"
                }
            }
            if let cpuCores { return "\(cpuCores)c" }
            return nil
        }()

        let memVal: String = {
            if isRangeSummary {
                return activeSeries.memoryAvgBytes.map { "avg \(StatsHistory.formatBytesCompact(Double($0)))" } ?? "—"
            }
            return latest.map { StatsHistory.formatBytesCompact(Double($0.memoryUsageBytes)) } ?? "—"
        }()
        let memSub: String? = {
            if let limit = effectiveMemoryLimit {
                return "/ \(StatsHistory.formatBytesCompact(Double(limit)))"
            }
            if let peak = activeSeries.memoryPeakBytes, peak > 0 {
                return "pk \(StatsHistory.formatBytesCompact(Double(peak)))"
            }
            return nil
        }()

        let rxVal: String = {
            if isRangeSummary {
                return activeSeries.networkRxAvg.map(StatsHistory.formatRate) ?? "—"
            }
            return latest?.networkRxRate.map(StatsHistory.formatRate) ?? "—"
        }()
        let txVal: String = {
            if isRangeSummary {
                return activeSeries.networkTxAvg.map(StatsHistory.formatRate) ?? "—"
            }
            return latest?.networkTxRate.map(StatsHistory.formatRate) ?? "—"
        }()

        let pidsVal: String = {
            if isRangeSummary {
                return activeSeries.pidsAvg.map { "avg \(Int($0.rounded()))" } ?? "—"
            }
            return latest?.numProcesses.map { String(Int($0.rounded())) } ?? "—"
        }()
        let pidsSub: String? = {
            if let peak = activeSeries.pidsPeak {
                if isRangeSummary {
                    return "pk \(peak)"
                }
                if let cur = latest?.numProcesses, peak > UInt64(cur.rounded()) {
                    return "pk \(peak)"
                }
            }
            return nil
        }()

        Group {
            if !running {
                HStack(spacing: 4) {
                    SBStatusGlyph(status: .idle, size: 7.5, decorative: true)
                    Text("Stopped")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk3)
                }
                .fixedSize()
            } else if activeSeries.hasGaps && selectedRange.usesHistory {
                Text("Gaps: stopped or Arca closed")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            HStack(spacing: 9) {
                inlineReadout(label: "CPU", value: cpuVal, secondary: cpuSub)
                readoutDivider
                inlineReadout(label: "MEM", value: memVal, secondary: memSub)
                readoutDivider
                inlineNetworkReadout(rx: rxVal, tx: txVal, prefixAvg: isRangeSummary && (activeSeries.networkRxAvg != nil || activeSeries.networkTxAvg != nil))
                readoutDivider
                inlineReadout(label: "PIDS", value: pidsVal, secondary: pidsSub)
            }
            .fixedSize()
        }
    }

    private var readoutDivider: some View {
        Rectangle().fill(separatorColor).frame(width: 1, height: 12)
    }

    private func inlineReadout(label: String, value: String, secondary: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(SBFont.microLabel)
                .tracking(0.55)
                .foregroundStyle(Color.sbInk3)
            Text(value)
                .font(SBFont.monoMedium)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
            if let secondary {
                Text(secondary)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk3)
                    .lineLimit(1)
            }
        }
    }

    private func inlineNetworkReadout(rx: String, tx: String, prefixAvg: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("NET")
                .font(SBFont.microLabel)
                .tracking(0.55)
                .foregroundStyle(Color.sbInk3)
            if prefixAvg {
                Text("avg")
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
            }
            Text("↓\(rx)")
                .font(SBFont.monoSmallMedium)
                .foregroundStyle(Color.sbAccent)
                .lineLimit(1)
            Text("↑\(tx)")
                .font(SBFont.monoSmall)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
        }
    }
}

/// Adaptive chart canvas reading pre-filtered `PreparedStatsSeries` from `StatsChartDataModel`.
private struct StatsChartCanvas: View {
    @Environment(Store.self) private var store
    @Environment(\.colorSchemeContrast) private var contrast
    let dataModel: StatsChartDataModel
    let hoverModel: StatsHoverModel
    @Binding var selectedRange: StatsTimeRange
    let targetName: String
    let running: Bool
    let cpuCores: Int?
    let memoryLimitBytes: UInt64?
    let isClusterNode: Bool

    private var lineWidth: CGFloat { contrast == .increased ? 1.75 : 1.25 }
    private var gridColor: Color { contrast == .increased ? .sbBorder : .sbHairline }
    private var separatorColor: Color { contrast == .increased ? .sbBorder : .sbHairline }
    private var limitLineColor: Color { contrast == .increased ? .sbWire : .sbRail }
    private var eventBandColor: Color { contrast == .increased ? .sbChartEventBandContrast : .sbChartEventBand }

    private var areaGradient: LinearGradient {
        LinearGradient(
            colors: [
                contrast == .increased ? Color.sbChartFillContrastTop : Color.sbChartFillTop,
                Color.sbChartFillBottom
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        let prepared = dataModel.prepared
        let activeSeries = prepared.series
        let rangeEvents = dataModel.rangeEvents
        let effectiveMemoryLimit = activeSeries.memoryLimitBytes ?? memoryLimitBytes

        GeometryReader { geo in
            let availH = geo.size.height
            let hasEvents = !rangeEvents.isEmpty
            let showEventsFooter = hasEvents && availH >= 140
            let footerH: CGFloat = showEventsFooter ? (availH >= 285 ? 58 : 25) : 0
            let chartsAvailH = availH - footerH
            // 2x2 grid requires ~110 pt per row (>= 220 pt total) so headers + Y ticks + X labels never clip even at 1120x700.
            let useTwoByTwo = chartsAvailH >= 220

            if selectedRange == .live && !running {
                stoppedLiveEmptyState
                    .frame(width: geo.size.width, height: availH)
            } else if selectedRange == .live, let liveFailure = dataModel.liveFailure, activeSeries.isEmpty {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        SBStatusGlyph(status: .bad, size: 8.5, decorative: true)
                        Text("No live statistics available")
                            .font(SBFont.bodySemibold)
                            .foregroundStyle(Color.sbBad)
                    }
                    Text(liveFailure)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 16)
                .frame(width: geo.size.width, height: availH)
            } else if selectedRange == .live && activeSeries.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sampling live stats for \(targetName)…")
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                }
                .frame(width: geo.size.width, height: availH)
            } else if selectedRange.usesHistory && activeSeries.isEmpty {
                historyEmptyState
                    .frame(width: geo.size.width, height: availH)
            } else if chartsAvailH < 92 {
                ScrollView(.vertical) {
                    compactStripLayout(prepared: prepared, events: rangeEvents, effectiveMemoryLimit: effectiveMemoryLimit)
                        .frame(height: 112)
                }
            } else {
                VStack(spacing: 0) {
                    if useTwoByTwo {
                        twoByTwoLayout(prepared: prepared, events: rangeEvents, effectiveMemoryLimit: effectiveMemoryLimit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        compactStripLayout(prepared: prepared, events: rangeEvents, effectiveMemoryLimit: effectiveMemoryLimit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    if showEventsFooter {
                        Rectangle().fill(separatorColor).frame(height: 1)
                        StatsEventsFooterView(
                            sortedEvents: prepared.sortedEventsDescending,
                            series: activeSeries,
                            hoverModel: hoverModel,
                            compactRow: footerH <= 30
                        )
                        .frame(height: footerH - 1)
                    }
                }
                .frame(width: geo.size.width, height: availH)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var stoppedLiveEmptyState: some View {
        HStack(spacing: 8) {
            Text(isClusterNode
                 ? "Cluster node \(targetName) is stopped. Switch to 1H–7D to inspect stored history (recorded while Arca runs)."
                 : "\(targetName) is stopped. Switch to 1H–7D to inspect stored history (recorded while Arca runs).")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.tail)
            if let latest = dataModel.latestRecordedDate {
                let rec = StatsTimeRange.recommendedHistoryRange(for: latest)
                Button("Show \(rec.rawValue)") {
                    store.preferredStatsRange = rec
                    selectedRange = rec
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
        .padding(.horizontal, 16)
    }

    private var historyEmptyState: some View {
        HStack(spacing: 8) {
            if !store.statsRetention.isEnabled && !SnapshotMode.isSampleMode {
                Text("Stats history is turned off in Settings. Switch to Live or enable retention to record history.")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if !dataModel.historyLoadedOnce {
                ProgressView().controlSize(.small)
                Text("Loading \(selectedRange.rawValue) history…")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
            } else if let latest = dataModel.latestRecordedDate {
                let rec = StatsTimeRange.recommendedHistoryRange(for: latest)
                Text("No stats recorded in the last \(selectedRange.longLabel). History records while Arca is running.")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if rec != selectedRange {
                    Button("Jump to \(rec.rawValue)") {
                        store.preferredStatsRange = rec
                        selectedRange = rec
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
            } else {
                Text("No stats recorded in the last \(selectedRange.longLabel) yet. History records while Arca is running.")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 16)
    }

    /// Tall layout: 2×2 hairline-separated grid filling 100% of available height.
    private func twoByTwoLayout(
        prepared: PreparedStatsSeries,
        events: [ResourceEvent],
        effectiveMemoryLimit: UInt64?
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cpuChart(prepared: prepared, events: events, compact: false)
                Rectangle().fill(separatorColor).frame(width: 1)
                memoryChart(prepared: prepared, events: events, effectiveMemoryLimit: effectiveMemoryLimit, compact: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(separatorColor).frame(height: 1)

            HStack(spacing: 0) {
                StatsNetworkChartView(
                    prepared: prepared,
                    hoverModel: hoverModel,
                    events: events,
                    compact: false,
                    title: "NETWORK",
                    tooltipMode: .full
                )
                Rectangle().fill(separatorColor).frame(width: 1)
                processesChart(prepared: prepared, events: events, compact: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Short / Std layout: 3-column horizontal strip (CPU | Memory | Network), Processes in top readout + tooltip.
    private func compactStripLayout(
        prepared: PreparedStatsSeries,
        events: [ResourceEvent],
        effectiveMemoryLimit: UInt64?
    ) -> some View {
        HStack(spacing: 0) {
            cpuChart(prepared: prepared, events: events, compact: true)
            Rectangle().fill(separatorColor).frame(width: 1)
            memoryChart(prepared: prepared, events: events, effectiveMemoryLimit: effectiveMemoryLimit, compact: true)
            Rectangle().fill(separatorColor).frame(width: 1)
            StatsNetworkChartView(
                prepared: prepared,
                hoverModel: hoverModel,
                events: events,
                compact: true,
                title: "NETWORK",
                tooltipMode: .full
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Individual Charts (Hairline-Separated, Flat Non-Optional Mark Loops)

    private func cpuChart(prepared: PreparedStatsSeries, events: [ResourceEvent], compact: Bool) -> some View {
        let activeSeries = prepared.series
        let xTicks = prepared.xTicks(compact: compact)
        let meta: String = {
            if let cpuCores {
                return compact ? "\(cpuCores)c · \(cpuCores * 100)%" : "\(cpuCores) \(cpuCores == 1 ? "core" : "cores") · \(cpuCores * 100)% max"
            }
            return "100% = 1 core"
        }()

        return chartFrame(title: "CPU", trailing: {
            Text(meta)
                .font(SBFont.chartAxis)
                .foregroundStyle(Color.sbInk3)
                .lineLimit(1)
        }) {
            if prepared.cpuPoints.isEmpty {
                Text("Waiting for CPU delta…")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Chart {
                    ForEach(prepared.cpuSpikeBands) { band in
                        RectangleMark(
                            xStart: .value("Start", band.start),
                            xEnd: .value("End", band.end),
                            yStart: .value("Bottom", 0.0),
                            yEnd: .value("Top", prepared.cpuYMax)
                        )
                        .foregroundStyle(eventBandColor)
                    }
                    ForEach(prepared.visibleLifecycleEvents) { ev in
                        RuleMark(x: .value("Event", ev.timestamp))
                            .foregroundStyle(Color.sbHairline)
                            .lineStyle(StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
                    }
                    ForEach(prepared.cpuPoints) { pt in
                        AreaMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("CPU", pt.value),
                            series: .value("Segment", pt.segmentID)
                        )
                        .foregroundStyle(areaGradient)
                        .interpolationMethod(.linear)

                        LineMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("CPU", pt.value),
                            series: .value("Segment", pt.segmentID)
                        )
                        .foregroundStyle(Color.sbAccent)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.linear)
                    }
                    ForEach(prepared.singleCPUPoints) { pt in
                        PointMark(x: .value("Time", pt.timestamp), y: .value("CPU", pt.value))
                            .symbolSize(16)
                            .foregroundStyle(Color.sbAccent)
                    }
                }
                .chartXScale(domain: activeSeries.startDate...activeSeries.endDate)
                .chartYScale(domain: 0...prepared.cpuYMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: prepared.cpuYTicks) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(gridColor)
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text("\(Int(v.rounded()))%")
                                    .font(SBFont.chartAxis)
                                    .foregroundStyle(Color.sbInk3)
                            }
                        }
                    }
                }
                .chartXAxis { statsXAxisMarks(values: xTicks, series: activeSeries, gridColor: gridColor) }
                .chartOverlay { proxy in
                    StatsHoverOverlayView(
                        proxy: proxy,
                        kind: .cpu,
                        series: activeSeries,
                        events: events,
                        visibleLifecycleEvents: prepared.visibleLifecycleEvents,
                        hoverModel: hoverModel,
                        primaryY: { $0.cpuPercent },
                        secondaryY: nil
                    )
                }
            }
        }
    }

    private func memoryChart(
        prepared: PreparedStatsSeries,
        events: [ResourceEvent],
        effectiveMemoryLimit: UInt64?,
        compact: Bool
    ) -> some View {
        let activeSeries = prepared.series
        let limit = effectiveMemoryLimit.map { Double($0) }
        let xTicks = prepared.xTicks(compact: compact)

        // The limit label lives in the header so it never collides with the event markers drawn along the plot's top edge.
        let headerParts = [
            limit.flatMap { $0 > 0 ? "limit \(StatsHistory.formatBytesCompact($0))" : nil },
            activeSeries.memoryPeakBytes.flatMap { $0 > 0 ? "peak \(StatsHistory.formatBytesCompact(Double($0)))" : nil }
        ].compactMap { $0 }
        return chartFrame(title: "MEMORY", trailing: {
            if !headerParts.isEmpty {
                Text(headerParts.joined(separator: " · "))
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk3)
                    .lineLimit(1)
            }
        }) {
            Chart {
                ForEach(prepared.memoryLimitBands) { band in
                    RectangleMark(
                        xStart: .value("Start", band.start),
                        xEnd: .value("End", band.end),
                        yStart: .value("Bottom", 0.0),
                        yEnd: .value("Top", prepared.memoryYMax)
                    )
                    .foregroundStyle(eventBandColor)
                }
                ForEach(prepared.visibleLifecycleEvents) { ev in
                    RuleMark(x: .value("Event", ev.timestamp))
                        .foregroundStyle(Color.sbHairline)
                        .lineStyle(StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
                }
                ForEach(prepared.memoryPoints) { pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Memory", pt.value),
                        series: .value("Segment", pt.segmentID)
                    )
                    .foregroundStyle(areaGradient)
                    .interpolationMethod(.linear)

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Memory", pt.value),
                        series: .value("Segment", pt.segmentID)
                    )
                    .foregroundStyle(Color.sbAccent)
                    .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
                }
                ForEach(prepared.singleMemoryPoints) { pt in
                    PointMark(x: .value("Time", pt.timestamp), y: .value("Memory", pt.value))
                        .symbolSize(16)
                        .foregroundStyle(Color.sbAccent)
                }
                if let limit, limit > 0 {
                    RuleMark(y: .value("Limit", limit))
                        .foregroundStyle(limitLineColor)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXScale(domain: activeSeries.startDate...activeSeries.endDate)
            .chartYScale(domain: 0...prepared.memoryYMax)
            .chartYAxis {
                AxisMarks(position: .leading, values: prepared.memoryYTicks) { value in
                    if let v = value.as(Double.self), let limit, abs(v - limit) <= prepared.memoryYMax * 0.025 {
                        AxisValueLabel {
                            Text(StatsHistory.formatBytesCompact(v))
                                .font(SBFont.chartAxis)
                                .foregroundStyle(Color.sbInk3)
                        }
                    } else {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(gridColor)
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(StatsHistory.formatBytesCompact(v))
                                    .font(SBFont.chartAxis)
                                    .foregroundStyle(Color.sbInk3)
                            }
                        }
                    }
                }
            }
            .chartXAxis { statsXAxisMarks(values: xTicks, series: activeSeries, gridColor: gridColor) }
            .chartOverlay { proxy in
                StatsHoverOverlayView(
                    proxy: proxy,
                    kind: .memory,
                    series: activeSeries,
                    events: events,
                    visibleLifecycleEvents: prepared.visibleLifecycleEvents,
                    hoverModel: hoverModel,
                    primaryY: { Double($0.memoryUsageBytes) },
                    secondaryY: nil
                )
            }
        }
    }

    private func processesChart(prepared: PreparedStatsSeries, events: [ResourceEvent], compact: Bool) -> some View {
        let activeSeries = prepared.series
        let xTicks = prepared.xTicks(compact: compact)

        return chartFrame(title: "PROCESSES", trailing: {
            if let peak = activeSeries.pidsPeak {
                Text("peak \(peak) pids")
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk3)
                    .lineLimit(1)
            }
        }) {
            if prepared.pidPoints.isEmpty {
                Text("No process count reported")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Chart {
                    ForEach(prepared.pidPoints) { pt in
                        AreaMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("PIDs", pt.value),
                            series: .value("Segment", pt.segmentID)
                        )
                        .foregroundStyle(areaGradient)
                        .interpolationMethod(.linear)

                        LineMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("PIDs", pt.value),
                            series: .value("Segment", pt.segmentID)
                        )
                        .foregroundStyle(Color.sbAccent)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.linear)
                    }
                    ForEach(prepared.singlePIDPoints) { pt in
                        PointMark(x: .value("Time", pt.timestamp), y: .value("PIDs", pt.value))
                            .symbolSize(16)
                            .foregroundStyle(Color.sbAccent)
                    }
                }
                .chartXScale(domain: activeSeries.startDate...activeSeries.endDate)
                .chartYScale(domain: 0...prepared.pidsYMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: prepared.pidsYTicks) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(gridColor)
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text("\(Int(v.rounded()))")
                                    .font(SBFont.chartAxis)
                                    .foregroundStyle(Color.sbInk3)
                            }
                        }
                    }
                }
                .chartXAxis { statsXAxisMarks(values: xTicks, series: activeSeries, gridColor: gridColor) }
                .chartOverlay { proxy in
                    StatsHoverOverlayView(
                        proxy: proxy,
                        kind: .processes,
                        series: activeSeries,
                        events: events,
                        visibleLifecycleEvents: prepared.visibleLifecycleEvents,
                        hoverModel: hoverModel,
                        primaryY: { $0.numProcesses },
                        secondaryY: nil
                    )
                }
            }
        }
    }

    private func chartFrame<Trailing: View, Content: View>(
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(SBFont.microLabel)
                    .tracking(0.6)
                    .foregroundStyle(Color.sbInk3)
                Spacer(minLength: 4)
                trailing()
            }
            .frame(height: 15)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared dual-line In/Out Network throughput Swift Chart reused by both the Stats tab and Network Overview Traffic.
struct StatsNetworkChartView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let prepared: PreparedStatsSeries
    let hoverModel: StatsHoverModel
    var events: [ResourceEvent] = []
    var compact: Bool = true
    var title: String = "NETWORK"
    var emptyLabel: String = "Waiting for rate delta…"
    var tooltipMode: StatsTooltipMode = .full

    init(
        prepared: PreparedStatsSeries,
        hoverModel: StatsHoverModel,
        events: [ResourceEvent] = [],
        compact: Bool = true,
        title: String = "NETWORK",
        emptyLabel: String = "Waiting for rate delta…",
        tooltipMode: StatsTooltipMode = .full
    ) {
        self.prepared = prepared
        self.hoverModel = hoverModel
        self.events = events
        self.compact = compact
        self.title = title
        self.emptyLabel = emptyLabel
        self.tooltipMode = tooltipMode
    }

    init(
        series: StatsSeries,
        hoverModel: StatsHoverModel,
        events: [ResourceEvent] = [],
        compact: Bool = true,
        title: String = "NETWORK",
        emptyLabel: String = "Waiting for rate delta…",
        tooltipMode: StatsTooltipMode = .full
    ) {
        self.prepared = PreparedStatsSeries.build(series: series, events: events)
        self.hoverModel = hoverModel
        self.events = events
        self.compact = compact
        self.title = title
        self.emptyLabel = emptyLabel
        self.tooltipMode = tooltipMode
    }

    private var lineWidth: CGFloat { contrast == .increased ? 1.75 : 1.25 }
    private var gridColor: Color { contrast == .increased ? .sbBorder : .sbHairline }
    private var areaGradient: LinearGradient {
        LinearGradient(
            colors: [
                contrast == .increased ? Color.sbChartFillContrastTop : Color.sbChartFillTop,
                Color.sbChartFillBottom
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        let series = prepared.series
        let xTicks = prepared.xTicks(compact: compact)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(SBFont.microLabel)
                    .tracking(0.6)
                    .foregroundStyle(Color.sbInk3)
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        Rectangle().fill(Color.sbAccent).frame(width: 9, height: 1.5)
                        Text("in").font(SBFont.chartAxis).foregroundStyle(Color.sbInk2)
                    }
                    HStack(spacing: 3) {
                        DashedLegendLine(color: .sbInk2)
                            .frame(width: 9, height: 2)
                        Text("out").font(SBFont.chartAxis).foregroundStyle(Color.sbInk2)
                    }
                }
            }
            .frame(height: 15)

            if !prepared.hasNetworkRatePoints {
                Text(emptyLabel)
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Chart {
                    ForEach(prepared.visibleLifecycleEvents) { ev in
                        RuleMark(x: .value("Event", ev.timestamp))
                            .foregroundStyle(Color.sbHairline)
                            .lineStyle(StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
                    }
                    ForEach(prepared.networkRxPoints) { pt in
                        AreaMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("In", pt.value),
                            series: .value("Series", pt.segmentID * 2)
                        )
                        .foregroundStyle(areaGradient)
                        .interpolationMethod(.linear)

                        LineMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("In", pt.value),
                            series: .value("Series", pt.segmentID * 2)
                        )
                        .foregroundStyle(Color.sbAccent)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.linear)
                    }
                    ForEach(prepared.networkTxPoints) { pt in
                        LineMark(
                            x: .value("Time", pt.timestamp),
                            y: .value("Out", pt.value),
                            series: .value("Series", pt.segmentID * 2 + 1)
                        )
                        .foregroundStyle(Color.sbInk2)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [4, 2]))
                        .interpolationMethod(.linear)
                    }
                    ForEach(prepared.singleNetworkRxPoints) { pt in
                        PointMark(x: .value("Time", pt.timestamp), y: .value("In", pt.value))
                            .symbolSize(16)
                            .foregroundStyle(Color.sbAccent)
                    }
                    ForEach(prepared.singleNetworkTxPoints) { pt in
                        PointMark(x: .value("Time", pt.timestamp), y: .value("Out", pt.value))
                            .symbolSize(14)
                            .foregroundStyle(Color.sbInk2)
                    }
                }
                .chartXScale(domain: series.startDate...series.endDate)
                .chartYScale(domain: 0...prepared.networkYMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: prepared.networkYTicks) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75))
                            .foregroundStyle(gridColor)
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(v <= 0 ? "0" : StatsHistory.formatRate(v))
                                    .font(SBFont.chartAxis)
                                    .foregroundStyle(Color.sbInk3)
                            }
                        }
                    }
                }
                .chartXAxis {
                    statsXAxisMarks(values: xTicks, series: series, gridColor: gridColor)
                }
                .chartOverlay { proxy in
                    StatsHoverOverlayView(
                        proxy: proxy,
                        kind: .network,
                        series: series,
                        events: events,
                        visibleLifecycleEvents: prepared.visibleLifecycleEvents,
                        hoverModel: hoverModel,
                        tooltipMode: tooltipMode,
                        primaryY: { $0.networkRxRate },
                        secondaryY: { $0.networkTxRate }
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shared x-axis marks for both the Stats tab and Network Traffic chart.
/// Anchors edge labels inward (`.topLeading` near the left edge, `.topTrailing` near the right edge) and
/// uses greedy collision resolution so labels never clip at the chart edge or bleed into adjacent column dividers.
@AxisContentBuilder
@MainActor
private func statsXAxisMarks(
    values: [Date],
    series: StatsSeries,
    gridColor: Color
) -> some AxisContent {
    let span = max(1.0, series.endDate.timeIntervalSince(series.startDate))
    AxisMarks(values: values) { value in
        AxisTick(length: 3, stroke: StrokeStyle(lineWidth: 0.75))
            .foregroundStyle(gridColor)
        if let date = value.as(Date.self) {
            let frac = date.timeIntervalSince(series.startDate) / span
            let anchor: UnitPoint = frac < 0.14 ? .topLeading : (frac > 0.84 ? .topTrailing : .top)
            AxisValueLabel(
                anchor: anchor,
                collisionResolution: .greedy(priority: 1, minimumSpacing: 6)
            ) {
                Text(StatsDateFormatting.axisLabel(for: date, range: series.range))
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk3)
            }
        }
    }
}

private struct EventPlotMarkerButton: View {
    let event: ResourceEvent
    let isSelected: Bool
    let tooltip: String
    let onHoverStart: () -> Void
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        let glyphColor: Color = event.isNonZeroExit
            ? .sbBad
            : (isSelected ? .sbAccent : .sbInk2)
        Button(action: action) {
            Image(systemName: event.sfSymbol)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(glyphColor)
                .frame(width: 13, height: 13)
                .background(isSelected ? Color.sbAccentSoft : Color.sbWell, in: Circle())
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(Color.sbAccentLine, lineWidth: 1)
                    }
                }
                .sbFocusRing(isFocused, in: Circle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering in
            if hovering { onHoverStart() }
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

/// Compact "Events (n)" footer below the Stats charts; clicking any event moves the crosshair to its timestamp.
private struct StatsEventsFooterView: View {
    let sortedEvents: [ResourceEvent]
    let series: StatsSeries
    let hoverModel: StatsHoverModel
    let compactRow: Bool

    var body: some View {
        let sorted = sortedEvents
        if compactRow {
            HStack(spacing: 8) {
                Text("EVENTS (\(sorted.count))")
                    .font(SBFont.microLabel)
                    .tracking(0.55)
                    .foregroundStyle(Color.sbInk3)
                    .fixedSize()

                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(sorted) { ev in
                            eventChip(ev)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.sbWell)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("EVENTS (\(sorted.count))")
                        .font(SBFont.microLabel)
                        .tracking(0.55)
                        .foregroundStyle(Color.sbInk3)
                    Spacer()
                    if hoverModel.isPinned {
                        Button("Clear selection") { hoverModel.clear() }
                            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)

                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(sorted) { ev in
                            eventChip(ev)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .scrollIndicators(.never)
                .padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.sbWell)
        }
    }

    private func eventChip(_ ev: ResourceEvent) -> some View {
        let isFocused = hoverModel.focusedEvent?.id == ev.id
        let timeText = StatsDateFormatting.eventTimeLabel(for: ev.timestamp, range: series.range)
        let label = ev.summary(timeText: timeText)
        return EventFooterChipButton(event: ev, label: label, isSelected: isFocused) {
            hoverModel.focus(event: ev, in: series)
        }
    }
}

private struct EventFooterChipButton: View {
    let event: ResourceEvent
    let label: String
    let isSelected: Bool
    let action: () -> Void
    @FocusState private var keyboardFocused: Bool

    var body: some View {
        let glyphColor: Color = event.isNonZeroExit ? .sbBad : (isSelected ? .sbAccent : .sbInk2)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: event.sfSymbol)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(glyphColor)
                    .accessibilityHidden(true)
                Text(label)
                    .font(SBFont.chartAxis)
                    .foregroundStyle(isSelected ? Color.sbAccent : Color.sbInk2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(isSelected ? Color.sbAccentSoft : Color.sbControlFill, in: Capsule())
            .overlay {
                if isSelected {
                    Capsule().strokeBorder(Color.sbAccentLine, lineWidth: 1)
                }
            }
            .sbFocusRing(keyboardFocused, in: Capsule())
        }
        .buttonStyle(.plain)
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .help("Move crosshair to \(label)")
        .accessibilityLabel(label)
    }
}

/// Separate hover overlay layer that reads `StatsHoverModel` without triggering redraws of the underlying `Chart` series.
struct StatsHoverOverlayView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let proxy: ChartProxy
    let kind: StatsChartKind
    let series: StatsSeries
    var events: [ResourceEvent] = []
    var visibleLifecycleEvents: [ResourceEvent]? = nil
    let hoverModel: StatsHoverModel
    var tooltipMode: StatsTooltipMode = .full
    let primaryY: (StatsChartPoint) -> Double?
    let secondaryY: ((StatsChartPoint) -> Double?)?

    private var crosshairColor: Color { contrast == .increased ? .sbWire : .sbBorder }

    var body: some View {
        let lifecycleEvents = visibleLifecycleEvents ?? events.filter {
            $0.kind.isLifecyclePoint && $0.timestamp >= series.startDate && $0.timestamp <= series.endDate
        }
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(.rect)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else { return }
                            let plotRect = geo[plotFrame]
                            let relativeX = location.x - plotRect.minX
                            guard relativeX >= 0, relativeX <= plotRect.width,
                                  let date = proxy.value(atX: relativeX, as: Date.self) else {
                                hoverModel.clear(ifChart: kind)
                                return
                            }
                            hoverModel.update(date: date, chart: kind, in: series, events: events)
                        case .ended:
                            hoverModel.clear(ifChart: kind)
                        }
                    }

                // Event markers positioned with this chart's own ChartProxy x-scale at the top of its plot area
                // so every glyph aligns directly with its RuleMark, shaded bands, and the synced crosshair.
                if let plotFrame = proxy.plotFrame, !lifecycleEvents.isEmpty {
                    let plotRect = geo[plotFrame]
                    ForEach(lifecycleEvents) { ev in
                        if let xInPlot = proxy.position(forX: ev.timestamp),
                           xInPlot >= 0, xInPlot <= plotRect.width {
                            let markerX = min(max(plotRect.minX + 7, plotRect.minX + xInPlot), plotRect.maxX - 7)
                            let tip = ev.summary(timeText: StatsDateFormatting.eventTimeLabel(for: ev.timestamp, range: series.range))
                            EventPlotMarkerButton(
                                event: ev,
                                isSelected: hoverModel.focusedEvent?.id == ev.id,
                                tooltip: tip,
                                onHoverStart: {
                                    hoverModel.hoverEvent(ev, chart: kind, in: series)
                                },
                                action: {
                                    hoverModel.focus(event: ev, in: series)
                                }
                            )
                            .position(x: markerX, y: plotRect.minY + 7)
                        }
                    }
                }

                if let anchorDate = hoverModel.anchorTimestamp,
                   let plotFrame = proxy.plotFrame,
                   let xInPlot = proxy.position(forX: anchorDate) {
                    let plotRect = geo[plotFrame]
                    let anchorX = plotRect.minX + xInPlot

                    Rectangle()
                        .fill(crosshairColor)
                        .frame(width: 1, height: plotRect.height)
                        .position(x: anchorX, y: plotRect.midY)
                        .allowsHitTesting(false)

                    if let hp = hoverModel.snappedPoint, let ptX = proxy.position(forX: hp.timestamp) {
                        let dotX = plotRect.minX + ptX
                        if let yVal = primaryY(hp), let yInPlot = proxy.position(forY: yVal) {
                            Circle()
                                .fill(Color.sbAccent)
                                .frame(width: 5.5, height: 5.5)
                                .position(x: dotX, y: plotRect.minY + yInPlot)
                                .allowsHitTesting(false)
                        }

                        if let yVal2 = secondaryY?(hp), let yInPlot2 = proxy.position(forY: yVal2) {
                            Circle()
                                .fill(Color.sbInk2)
                                .frame(width: 4.5, height: 4.5)
                                .position(x: dotX, y: plotRect.minY + yInPlot2)
                                .allowsHitTesting(false)
                        }
                    }

                    if hoverModel.hoveredChart == kind {
                        let maxAllowedWidth = max(140, geo.size.width - 8)
                        let desiredWidth: CGFloat = hoverModel.focusedEvent != nil ? 216 : 158
                        let tooltipWidth = min(desiredWidth, maxAllowedWidth)
                        let placeLeft = anchorX + 10 + tooltipWidth > geo.size.width - 4
                        let rawX = placeLeft ? anchorX - tooltipWidth - 10 : anchorX + 10
                        let clampedX = min(max(4, rawX), max(4, geo.size.width - tooltipWidth - 4))
                        let markerClearance: CGFloat = (!lifecycleEvents.isEmpty && plotRect.height >= 110) ? 15 : 2
                        let topOffset = max(2, plotRect.minY + markerClearance)

                        hoverTooltip(anchorDate: anchorDate, point: hoverModel.snappedPoint, event: hoverModel.focusedEvent)
                            .frame(width: tooltipWidth, alignment: .leading)
                            .offset(x: clampedX, y: topOffset)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func hoverTooltip(anchorDate: Date, point pt: StatsChartPoint?, event: ResourceEvent?) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            if let event {
                let timeText = StatsDateFormatting.eventTimeLabel(for: event.timestamp, range: series.range)
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: event.sfSymbol)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(event.isNonZeroExit ? Color.sbBad : Color.sbAccent)
                        .padding(.top, 2)
                    Text(event.summary(timeText: timeText))
                        .font(SBFont.secondaryMedium)
                        .foregroundStyle(event.isNonZeroExit ? Color.sbBad : Color.sbInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if pt != nil {
                    Rectangle().fill(Color.sbHairline).frame(height: 1).padding(.vertical, 1)
                }
            }

            if let pt {
                Text(StatsDateFormatting.tooltipLabel(for: pt.timestamp, range: series.range))
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk3)

                switch tooltipMode {
                case .networkOnly:
                    tooltipRow("IN", pt.networkRxRate.map(StatsHistory.formatRate) ?? "—")
                    tooltipRow("OUT", pt.networkTxRate.map(StatsHistory.formatRate) ?? "—")
                    if let rx = pt.networkRxRate, let tx = pt.networkTxRate {
                        tooltipRow("SUM", StatsHistory.formatRate(rx + tx))
                    }
                case .full:
                    if let cpu = pt.cpuPercent {
                        tooltipRow("CPU", StatsHistory.formatCPU(cpu))
                    }
                    tooltipRow("MEM", StatsHistory.formatBytesCompact(Double(pt.memoryUsageBytes)))
                    if pt.networkRxRate != nil || pt.networkTxRate != nil {
                        tooltipRow(
                            "NET",
                            "↓\(pt.networkRxRate.map(StatsHistory.formatRate) ?? "—") ↑\(pt.networkTxRate.map(StatsHistory.formatRate) ?? "—")"
                        )
                    }
                    if let br = pt.blockReadRate, let bw = pt.blockWriteRate, br > 0 || bw > 0 {
                        tooltipRow("BLK", "R \(StatsHistory.formatRate(br)) W \(StatsHistory.formatRate(bw))")
                    }
                    if let pids = pt.numProcesses {
                        tooltipRow("PIDS", "\(Int(pids.rounded()))")
                    }
                }
            } else if event == nil {
                Text(StatsDateFormatting.tooltipLabel(for: anchorDate, range: series.range))
                    .font(SBFont.chartAxis)
                    .foregroundStyle(Color.sbInk3)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(contrast == .increased ? Color.sbWire : Color.sbBorder, lineWidth: 1)
        }
        .shadow(color: Color.sbControlShadow, radius: 4, y: 1)
    }

    private func tooltipRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(SBFont.chartAxis)
                .foregroundStyle(Color.sbInk3)
                .frame(width: 28, alignment: .leading)
            Text(value)
                .font(SBFont.monoSmallMedium)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

struct DashedLegendLine: View {
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height / 2))
            p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
        }
        .accessibilityHidden(true)
    }
}

@MainActor
enum StatsDateFormatting {
    private static let hhmm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let hhmmss: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let weekdayOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    private static let weekdayHHmm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE HH:mm"
        return f
    }()

    static func axisLabel(for date: Date, range: StatsTimeRange) -> String {
        switch range {
        case .live:
            return hhmmss.string(from: date)
        case .oneHour, .sixHours:
            return hhmm.string(from: date)
        case .twentyFourHours:
            return weekdayHHmm.string(from: date)
        case .sevenDays:
            return weekdayOnly.string(from: date)
        }
    }

    static func tooltipLabel(for date: Date, range: StatsTimeRange) -> String {
        switch range {
        case .live, .oneHour:
            return hhmmss.string(from: date)
        case .sixHours:
            return hhmm.string(from: date)
        case .twentyFourHours, .sevenDays:
            return weekdayHHmm.string(from: date)
        }
    }

    static func eventTimeLabel(for date: Date, range: StatsTimeRange) -> String {
        switch range {
        case .live:
            return hhmmss.string(from: date)
        case .oneHour, .sixHours:
            return hhmm.string(from: date)
        case .twentyFourHours, .sevenDays:
            return weekdayHHmm.string(from: date)
        }
    }
}

/// File browser for a running container: lists folders via `ls -1Ap`, downloads and uploads via `container copy`.
struct ContainerFilesView: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<String> private var path = "/"
    @ViewState<String> private var typedPath = "/"
    @ViewState<[ContainerFiles.Entry]> private var entries: [ContainerFiles.Entry] = []
    /// The container and folder `entries` came from. While the next folder is read the rows shown are still this one's,
    /// so everything they do uses this path, never the one being opened.
    @ViewState<Listing?> private var listed: Listing?
    @ViewState<String?> private var failure: String?
    @ViewState<Bool> private var loading = false
    @ViewState<Set<String>> private var selection: Set<String> = []
    @ViewState<Bool> private var dropTargeted = false

    private struct Listing: Equatable {
        var container: String
        var path: String
    }

    private var wanted: Listing { Listing(container: container.id, path: path) }
    private var shownEntries: [ContainerFiles.Entry] { listed?.container == container.id ? entries : [] }
    private var shownPath: String { listed?.path ?? path }

    var body: some View {
        if !container.running {
            Text("Start \(container.name) to browse files with container copy.")
                .font(SBFont.body)
                .foregroundStyle(Color.sbInk2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button { go(ContainerFiles.parent(of: path)) } label: { Image(systemName: "chevron.up").font(.system(size: 11)) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(path == "/")
                        .help("Enclosing folder")
                        .accessibilityLabel("Enclosing folder")
                    SBFormTextField("Path", text: $typedPath, monospaced: true)
                        .onSubmit { go(typedPath) }
                    Button("Reload") { Task { await load() } }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Upload…") { upload() }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }

                if let failure {
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            SBStatusGlyph(status: .warn, size: 8.5, decorative: true)
                            Text("Cannot list \(path)").font(SBFont.bodySemibold).foregroundStyle(Color.sbWarn)
                        }
                        Text(failure + " — distroless/scratch images without ls cannot be browsed; Download still works for a known path.")
                            .font(SBFont.secondary).foregroundStyle(Color.sbInk2).multilineTextAlignment(.center)
                        if path != "/" {
                            Button("Download \(URL(fileURLWithPath: path).lastPathComponent)") {
                                store.download(path, from: container)
                            }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if shownEntries.isEmpty, loading || listed != wanted {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    Spacer(minLength: 0)
                } else if shownEntries.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.sbInk2)
                            .accessibilityHidden(true)
                        Text("Empty folder · drop files here or click Upload… to copy into \(path)")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(dropTargeted ? Color.sbAccentSoft : Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.sbAccentLine, lineWidth: 1)
                        }
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        store.upload(urls, to: path, in: container); return true
                    } isTargeted: { dropTargeted = $0 }
                    Spacer(minLength: 0)
                } else {
                    SelectableRows(items: shownEntries, selection: $selection, rowHeight: 26, onOpen: open, onDelete: nil) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                .font(.system(size: 11.5))
                                .foregroundStyle(entry.isDirectory ? Color.sbAccent : Color.sbInk2)
                            Text(entry.name)
                                .font(SBFont.mono)
                                .foregroundStyle(Color.sbInk)
                                .lineLimit(1)
                            Spacer()
                            if !entry.isDirectory {
                                Button("Download") { store.download(ContainerFiles.join(shownPath, entry.name), from: container) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                        }
                    } menu: { chosen in
                        if let entry = chosen.first {
                            if entry.isDirectory { Button("Open") { go(ContainerFiles.join(shownPath, entry.name)) } }
                            Button("Download…") { store.download(ContainerFiles.join(shownPath, entry.name), from: container) }
                            Button("Copy path") { store.copy(ContainerFiles.join(shownPath, entry.name)) }
                        }
                    }
                    .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(dropTargeted ? Color.sbAccent : Color.sbHairline, lineWidth: dropTargeted ? 1.5 : 1)
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        store.upload(urls, to: path, in: container); return true
                    } isTargeted: { dropTargeted = $0 }
                }
            }
            .task(id: "\(container.id) \(path) \(store.changeCount)") { await load() }
        }
    }

    private func go(_ target: String) {
        guard let normalized = ContainerFiles.normalize(target) else { typedPath = path; return }
        selection = []; path = normalized; typedPath = normalized
    }

    private func open(_ entry: ContainerFiles.Entry) {
        if entry.isDirectory { go(ContainerFiles.join(shownPath, entry.name)) }
        else { store.download(ContainerFiles.join(shownPath, entry.name), from: container) }
    }

    private func load() async {
        guard !SnapshotMode.isSampleMode else { return }
        let request = wanted
        loading = true; defer { if request == wanted { loading = false } }
        do {
            let output = try await store.read(ContainerFiles.listArguments(container: request.container, path: request.path), timeout: 15)
            // Reload isn't cancelled by opening another folder, so check that this one is still wanted.
            guard !Task.isCancelled, request == wanted else { return }
            entries = ContainerFiles.parse(output); listed = request; failure = nil
        } catch {
            guard !Task.isCancelled, request == wanted else { return }
            entries = []; listed = request; failure = error.localizedDescription
        }
    }

    private func upload() {
        let panel = NSOpenPanel(); panel.title = "Upload to \(path)"
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        store.upload(panel.urls, to: path, in: container)
    }
}
