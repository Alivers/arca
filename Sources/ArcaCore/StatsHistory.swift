import Foundation

/// How long Arca keeps persisted per-container statistics history: a number of days (Settings → Stats history →
/// Delete after), or off. Stored in the defaults as `off` or `<days>d` (`7d`, the default).
public struct StatsRetention: RawRepresentable, Hashable, Codable, Sendable {
    /// Days of history kept; 0 is off.
    public let days: Int

    /// The days Settings accepts.
    public static let dayRange = 1...365

    public init(days: Int) {
        self.days = days <= 0 ? 0 : min(days, Self.dayRange.upperBound)
    }

    public static let off = StatsRetention(days: 0)
    public static let oneDay = StatsRetention(days: 1)
    public static let sevenDays = StatsRetention(days: 7)
    public static let thirtyDays = StatsRetention(days: 30)

    public var rawValue: String { days == 0 ? "off" : "\(days)d" }

    /// `off` or `<days>d` with days in `dayRange`; anything else is nil.
    public init?(rawValue: String) {
        let text = rawValue.trimmingCharacters(in: .whitespaces).lowercased()
        if text == "off" { self = .off; return }
        guard text.hasSuffix("d"), let days = Int(text.dropLast()), Self.dayRange.contains(days) else { return nil }
        self.init(days: days)
    }

    public var label: String {
        switch days {
        case 0: "Off"
        case 1: "1 day"
        default: "\(days) days"
        }
    }

    public var isEnabled: Bool { days > 0 }

    /// Raw 1 s samples are kept for the last 24 hours (so `arca stats` percentiles over a day are exact; about 5.7 MB per container with a week of history in all, measured by the 7-day probe);
    /// 1-minute buckets for 24 h; 5-minute buckets for the retention period.
    public static let rawRetentionSeconds: TimeInterval = 86_400

    /// 1-minute rollup buckets are kept for the last 24 hours before rolling up into 5-minute buckets.
    public static let minuteTierRetentionSeconds: TimeInterval = 86_400

    /// Stride in seconds for the coarse tier beyond 24 hours.
    public static let fiveMinuteStrideSeconds: Int64 = 300

    /// Retention pruning runs at most once per hour during normal operation.
    public static let pruneIntervalSeconds: TimeInterval = 3_600

    /// Retention duration for rolled-up history buckets.
    public var rollupRetentionSeconds: TimeInterval {
        TimeInterval(days) * 86_400
    }

    /// Timestamp before which raw samples can be pruned.
    public func rawCutoff(now: Date = Date()) -> Date {
        now.addingTimeInterval(-Self.rawRetentionSeconds)
    }

    /// Timestamp before which 1-minute buckets roll up into 5-minute buckets (5-minute aligned).
    public func minuteTierCutoffEpoch(now: Date = Date()) -> Int64 {
        let raw = Int64(floor(now.addingTimeInterval(-Self.minuteTierRetentionSeconds).timeIntervalSince1970))
        return (raw / Self.fiveMinuteStrideSeconds) * Self.fiveMinuteStrideSeconds
    }

    /// Timestamp before which rolled-up buckets can be pruned.
    public func rollupCutoff(now: Date = Date()) -> Date {
        now.addingTimeInterval(-rollupRetentionSeconds)
    }
}

/// Time window selectable in the Deck's Stats tab.
public enum StatsTimeRange: String, CaseIterable, Identifiable, Sendable {
    case live = "Live"
    case oneHour = "1H"
    case sixHours = "6H"
    case twentyFourHours = "24H"
    case sevenDays = "7D"

    public var id: String { rawValue }

    /// History ranges backed by SQLite persistence (everything except Live).
    public static let historyRanges: [StatsTimeRange] = [.oneHour, .sixHours, .twentyFourHours, .sevenDays]

    public var usesHistory: Bool { self != .live }

    public var duration: TimeInterval {
        switch self {
        case .live: 120
        case .oneHour: 3_600
        case .sixHours: 21_600
        case .twentyFourHours: 86_400
        case .sevenDays: 604_800
        }
    }

    public var longLabel: String {
        switch self {
        case .live: "2 minutes"
        case .oneHour: "hour"
        case .sixHours: "6 hours"
        case .twentyFourHours: "24 hours"
        case .sevenDays: "7 days"
        }
    }

    /// Maximum points returned per chart for this range (kept within ~300–600).
    public var maxPoints: Int {
        switch self {
        case .live: 120
        case .oneHour, .twentyFourHours, .sevenDays: 360
        case .sixHours: 365
        }
    }

    /// Aggregation stride in seconds for downsampling (raw or 1-minute buckets).
    public var bucketStrideSeconds: Int64 {
        switch self {
        case .live: 1
        case .oneHour: 10
        case .sixHours: 60
        case .twentyFourHours: 300
        case .sevenDays: 1_800
        }
    }

    /// Minimum interval between consecutive samples that counts as a gap and breaks the chart line.
    public var gapThresholdSeconds: TimeInterval {
        switch self {
        // Live seeds from trailing history samples before appending ~1.5 s samples; 25 s also bridges older 10 s history.
        case .live: 25
        // Raw history samples every 1 s (10 s while Arca reads `container stats`), shown in 10 s buckets, so 30 s stays
        // continuous while real stops break.
        case .oneHour: 30
        case .sixHours: 180
        case .twentyFourHours: 750
        case .sevenDays: 4_500
        }
    }

    /// Narrowest history range that contains `timestamp`, or `.oneHour` if out of range.
    public static func recommendedHistoryRange(for timestamp: Date, now: Date = Date()) -> StatsTimeRange {
        let age = now.timeIntervalSince(timestamp)
        guard age >= 0 else { return .oneHour }
        for range in historyRanges where age <= range.duration {
            return range
        }
        return .sevenDays
    }

    /// Resolves the active range for a stats target given the user's remembered preference,
    /// running state, and most recent recorded sample. Explicit history picks (1H–7D) survive
    /// target switches; Live falls back to the recommended history range on stopped targets with
    /// stored history without overwriting the user's preference.
    public static func resolve(
        preferred: StatsTimeRange?,
        running: Bool,
        latestRecordedDate: Date?,
        now: Date = Date()
    ) -> StatsTimeRange {
        guard let preferred else {
            if running { return .live }
            if let latestRecordedDate { return recommendedHistoryRange(for: latestRecordedDate, now: now) }
            return .oneHour
        }
        if !running && preferred == .live, let latestRecordedDate {
            return recommendedHistoryRange(for: latestRecordedDate, now: now)
        }
        return preferred
    }
}

/// CPU of the 1 s samples between two 10 s batches, so sparklines, CPU spikes and alerts see the average of those
/// seconds (as with 10 s sampling) rather than whichever single second the batch landed on.
public struct StatsCPUWindow: Equatable, Sendable {
    private var sums: [String: (total: Double, count: Int)] = [:]

    public init() {}

    public static func == (lhs: StatsCPUWindow, rhs: StatsCPUWindow) -> Bool {
        lhs.sums.mapValues(\.total) == rhs.sums.mapValues(\.total) && lhs.sums.mapValues(\.count) == rhs.sums.mapValues(\.count)
    }

    /// Adds one tick's CPU readings (rows without one add nothing).
    public mutating func add(_ rows: [ContainerStats]) {
        for row in rows {
            guard let cpu = row.cpuUtilization else { continue }
            let old = sums[row.id] ?? (0, 0)
            sums[row.id] = (old.total + cpu, old.count + 1)
        }
    }

    /// `rows` with each CPU replaced by the average of the readings added since the last call, then starts over.
    /// A container with no reading in the window keeps the row's own (nil) value.
    public mutating func averaged(_ rows: [ContainerStats]) -> [ContainerStats] {
        defer { sums = [:] }
        return rows.map { row in
            guard let sum = sums[row.id], sum.count > 0 else { return row }
            var out = row
            out.cpuUtilization = sum.total / Double(sum.count)
            return out
        }
    }
}

/// Identifies independent stats consumers so delta trackers (1 s history vs ~1.5 s Live) never disturb each other's baselines.
public enum StatsConsumer: String, Hashable, Sendable {
    case history
    case live
    /// `arca stats --record`: the containers Arca samples faster than its sampling interval for a while.
    case record
    /// The menu bar panel's totals, read about every 2 s while it is open.
    case menuBar
}

/// One raw container or cluster-node sample captured from `StatsSource`.
/// `cpuPercent` is `nil` when no prior delta baseline exists (first sample after launch/start, reset, or gap) so charts never record fake 0% dips.
public struct StatsSample: Equatable, Sendable {
    public var containerID: String
    public var timestamp: Date
    public var cpuPercent: Double?
    public var memoryUsageBytes: UInt64
    public var memoryLimitBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var blockReadBytes: UInt64?
    public var blockWriteBytes: UInt64?
    public var numProcesses: UInt64?

    public init(
        containerID: String,
        timestamp: Date,
        cpuPercent: Double? = nil,
        memoryUsageBytes: UInt64,
        memoryLimitBytes: UInt64? = nil,
        networkRxBytes: UInt64? = nil,
        networkTxBytes: UInt64? = nil,
        blockReadBytes: UInt64? = nil,
        blockWriteBytes: UInt64? = nil,
        numProcesses: UInt64? = nil
    ) {
        self.containerID = containerID
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.memoryUsageBytes = memoryUsageBytes
        self.memoryLimitBytes = memoryLimitBytes.flatMap { $0 > 0 ? $0 : nil }
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.blockReadBytes = blockReadBytes
        self.blockWriteBytes = blockWriteBytes
        self.numProcesses = numProcesses
    }

    public init(from stats: ContainerStats, at timestamp: Date = Date()) {
        self.init(
            containerID: stats.id,
            timestamp: timestamp,
            cpuPercent: stats.cpuPercent,
            memoryUsageBytes: stats.memoryUsageBytes ?? 0,
            memoryLimitBytes: stats.memoryLimitBytes,
            networkRxBytes: stats.networkRxBytes,
            networkTxBytes: stats.networkTxBytes,
            blockReadBytes: stats.blockReadBytes,
            blockWriteBytes: stats.blockWriteBytes,
            numProcesses: stats.numProcesses
        )
    }
}

/// One rolled-up bucket (1-minute or 5-minute, avg + max) stored for the configured retention window.
public struct StatsMinuteBucket: Equatable, Sendable {
    public var containerID: String
    /// Unix epoch seconds aligned to the start of the bucket (`floor(t / stride) * stride`).
    public var bucketStart: Int64
    public var sampleCount: Int
    public var cpuAvg: Double?
    public var cpuMax: Double?
    public var memoryAvgBytes: UInt64
    public var memoryMaxBytes: UInt64
    public var memoryLimitBytes: UInt64?
    public var netRxRateAvg: Double?
    public var netTxRateAvg: Double?
    public var blockReadRateAvg: Double?
    public var blockWriteRateAvg: Double?
    public var pidsAvg: Double?
    public var pidsMax: UInt64?

    public init(
        containerID: String,
        bucketStart: Int64,
        sampleCount: Int,
        cpuAvg: Double? = nil,
        cpuMax: Double? = nil,
        memoryAvgBytes: UInt64,
        memoryMaxBytes: UInt64,
        memoryLimitBytes: UInt64? = nil,
        netRxRateAvg: Double? = nil,
        netTxRateAvg: Double? = nil,
        blockReadRateAvg: Double? = nil,
        blockWriteRateAvg: Double? = nil,
        pidsAvg: Double? = nil,
        pidsMax: UInt64? = nil
    ) {
        self.containerID = containerID
        self.bucketStart = bucketStart
        self.sampleCount = max(1, sampleCount)
        self.cpuAvg = cpuAvg.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.cpuMax = (cpuMax ?? cpuAvg).flatMap { $0.isFinite ? max(0, $0) : nil }
        self.memoryAvgBytes = memoryAvgBytes
        self.memoryMaxBytes = memoryMaxBytes
        self.memoryLimitBytes = memoryLimitBytes.flatMap { $0 > 0 ? $0 : nil }
        self.netRxRateAvg = netRxRateAvg
        self.netTxRateAvg = netTxRateAvg
        self.blockReadRateAvg = blockReadRateAvg
        self.blockWriteRateAvg = blockWriteRateAvg
        self.pidsAvg = pidsAvg
        self.pidsMax = pidsMax
    }
}

/// One chart-ready point with derived rates and contiguous `segmentID` (increments across gaps).
public struct StatsChartPoint: Identifiable, Equatable, Sendable {
    public var timestamp: Date
    public var segmentID: Int
    public var cpuPercent: Double?
    public var cpuPeakPercent: Double?
    public var memoryUsageBytes: UInt64
    public var memoryPeakBytes: UInt64
    public var memoryLimitBytes: UInt64?
    public var networkRxRate: Double?
    public var networkTxRate: Double?
    public var blockReadRate: Double?
    public var blockWriteRate: Double?
    public var numProcesses: Double?
    public var numProcessesPeak: UInt64?

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }

    public init(
        timestamp: Date,
        segmentID: Int = 0,
        cpuPercent: Double? = nil,
        cpuPeakPercent: Double? = nil,
        memoryUsageBytes: UInt64,
        memoryPeakBytes: UInt64? = nil,
        memoryLimitBytes: UInt64? = nil,
        networkRxRate: Double? = nil,
        networkTxRate: Double? = nil,
        blockReadRate: Double? = nil,
        blockWriteRate: Double? = nil,
        numProcesses: Double? = nil,
        numProcessesPeak: UInt64? = nil
    ) {
        self.timestamp = timestamp
        self.segmentID = segmentID
        self.cpuPercent = cpuPercent.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.cpuPeakPercent = (cpuPeakPercent ?? cpuPercent).flatMap { $0.isFinite ? max(0, $0) : nil }
        self.memoryUsageBytes = memoryUsageBytes
        self.memoryPeakBytes = memoryPeakBytes ?? memoryUsageBytes
        self.memoryLimitBytes = memoryLimitBytes.flatMap { $0 > 0 ? $0 : nil }
        self.networkRxRate = networkRxRate
        self.networkTxRate = networkTxRate
        self.blockReadRate = blockReadRate
        self.blockWriteRate = blockWriteRate
        self.numProcesses = numProcesses
        self.numProcessesPeak = numProcessesPeak ?? numProcesses.map { UInt64(max(0, $0.rounded())) }
    }
}

/// Complete chart series returned for a container and time range, including range averages, peaks, and gap metadata.
public struct StatsSeries: Equatable, Sendable {
    public var points: [StatsChartPoint]
    public var range: StatsTimeRange
    public var startDate: Date
    public var endDate: Date
    public var cpuAvg: Double?
    public var cpuPeak: Double?
    public var memoryAvgBytes: UInt64?
    public var memoryPeakBytes: UInt64?
    public var memoryLimitBytes: UInt64?
    public var networkRxAvg: Double?
    public var networkRxPeak: Double?
    public var networkTxAvg: Double?
    public var networkTxPeak: Double?
    public var pidsAvg: Double?
    public var pidsPeak: UInt64?
    public var hasGaps: Bool
    public var singlePointSegments: Set<Int>

    public init(
        points: [StatsChartPoint],
        range: StatsTimeRange,
        startDate: Date,
        endDate: Date,
        cpuAvg: Double? = nil,
        cpuPeak: Double? = nil,
        memoryAvgBytes: UInt64? = nil,
        memoryPeakBytes: UInt64? = nil,
        memoryLimitBytes: UInt64? = nil,
        networkRxAvg: Double? = nil,
        networkRxPeak: Double? = nil,
        networkTxAvg: Double? = nil,
        networkTxPeak: Double? = nil,
        pidsAvg: Double? = nil,
        pidsPeak: UInt64? = nil,
        hasGaps: Bool = false,
        singlePointSegments: Set<Int> = []
    ) {
        self.points = points
        self.range = range
        self.startDate = startDate
        self.endDate = endDate
        self.cpuAvg = cpuAvg
        self.cpuPeak = cpuPeak
        self.memoryAvgBytes = memoryAvgBytes
        self.memoryPeakBytes = memoryPeakBytes
        self.memoryLimitBytes = memoryLimitBytes
        self.networkRxAvg = networkRxAvg
        self.networkRxPeak = networkRxPeak
        self.networkTxAvg = networkTxAvg
        self.networkTxPeak = networkTxPeak
        self.pidsAvg = pidsAvg
        self.pidsPeak = pidsPeak
        self.hasGaps = hasGaps
        self.singlePointSegments = singlePointSegments
    }

    public var isEmpty: Bool { points.isEmpty }
    public var latest: StatsChartPoint? { points.last }

    public static func empty(range: StatsTimeRange, now: Date = Date()) -> StatsSeries {
        StatsSeries(
            points: [],
            range: range,
            startDate: now.addingTimeInterval(-range.duration),
            endDate: now
        )
    }
}

/// Disk footprint and container count summary for Settings.
public struct StatsStorageSummary: Equatable, Sendable {
    public var sizeBytes: Int64
    public var containerCount: Int

    public init(sizeBytes: Int64 = 0, containerCount: Int = 0) {
        self.sizeBytes = max(0, sizeBytes)
        self.containerCount = max(0, containerCount)
    }

    public var isEmpty: Bool { containerCount == 0 }

    /// Human-readable Settings readout, e.g. `"Stats history: 1.2 MB, 9 containers"`.
    public var label: String {
        guard containerCount > 0 else { return "No stored history" }
        let unit = containerCount == 1 ? "container" : "containers"
        return "Stats history: \(Self.formatSize(sizeBytes)), \(containerCount) \(unit)"
    }

    public static func formatSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let d = Double(bytes)
        if d >= 1_048_576 { return String(format: "%.1f MB", d / 1_048_576) }
        if d >= 1_024 { return "\(Int((d / 1_024).rounded())) KB" }
        return "\(bytes) B"
    }
}

/// Source of point-in-time container statistics.
/// Keeping collection behind this protocol lets the transport be swapped without touching storage or UI.
public protocol StatsSource: Sendable {
    func readStats(ids: [String], consumer: StatsConsumer) async throws -> [ContainerStats]
}

public extension StatsSource {
    func readStats(ids: [String]) async throws -> [ContainerStats] {
        try await readStats(ids: ids, consumer: .history)
    }
}

/// Default CLI `StatsSource` backed by a batched `container stats --format json --no-stream <ids...>` call.
/// If a batched call fails because one ID stopped or disappeared, retries once against a fresh running list
/// and falls back to partial per-ID reads only as a last resort so running containers never lose a tick.
public struct CLIStatsSource: StatsSource, Sendable {
    public let config: RuntimeConfig
    public let timeout: TimeInterval

    public init(config: RuntimeConfig, timeout: TimeInterval = 12) {
        self.config = config
        self.timeout = timeout
    }

    public func readStats(ids: [String], consumer: StatsConsumer = .history) async throws -> [ContainerStats] {
        guard !ids.isEmpty else { return [] }
        do {
            return try await fetchBatch(ids)
        } catch {
            if Task.isCancelled || ids.count <= 1 { throw error }

            // Retry once with IDs still reported running by a fresh `container list --format json`.
            if let listJSON = try? await Runner.checked(config.nativeCommand(["list", "--format", "json"]), timeout: min(timeout, 8)),
               let rows = try? NativeParser.containers(listJSON) {
                let liveSet = Set(rows.filter(\.running).map(\.id))
                let filtered = ids.filter { liveSet.contains($0) }
                if !filtered.isEmpty && filtered.count < ids.count {
                    if let recovered = try? await fetchBatch(filtered) {
                        return recovered
                    }
                }
            }

            // Last resort (e.g. a stopped cluster node not listed by `container list`): read per-ID concurrently and skip failing IDs.
            let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            var partial: [(Int, ContainerStats)] = []
            await withTaskGroup(of: (Int, ContainerStats?).self) { group in
                for id in ids {
                    group.addTask {
                        let row = (try? await fetchBatch([id]))?.first
                        return (order[id] ?? 0, row)
                    }
                }
                for await (idx, row) in group {
                    if let row { partial.append((idx, row)) }
                }
            }
            if !partial.isEmpty {
                return partial.sorted { $0.0 < $1.0 }.map(\.1)
            }
            throw error
        }
    }

    private func fetchBatch(_ ids: [String]) async throws -> [ContainerStats] {
        let output = try await Runner.checked(
            config.nativeCommand(["stats", "--format", "json", "--no-stream"] + ids),
            timeout: timeout
        )
        return try NativeParser.stats(output)
    }
}

/// Pure algorithms and policy for stats history: cadence, rate derivation, 1-minute bucketing, downsampling, gap segmentation, axis ticks, and formatting.
public enum StatsHistory {
    /// Default background and active sampling interval (raw tier for 24 h, then 1-minute / 5-minute rollups); Settings →
    /// Stats history → Sample every sets another (`sampleIntervalRange`). Ticks start just after whole seconds: the raw
    /// table keeps one sample per container per (rounded) second.
    public static let sampleIntervalSeconds: TimeInterval = 1

    /// The whole seconds Settings accepts. Ten at most: sparklines, events and alerts take a batch every 10 s, the 1H
    /// chart breaks its line at 30 s, and a raw row counts at most 10 s.
    public static let sampleIntervalRange = 1...10

    /// Defaults key (Arca's domain, also read by `arca stats --record`) of the sampling interval in whole seconds.
    public static let sampleIntervalKey = "statsSampleInterval"

    /// The stored interval clamped to `sampleIntervalRange`; the default when unset or not a number.
    public static func configuredInterval(_ stored: Any?) -> Int {
        let value = (stored as? Int) ?? (stored as? String).flatMap { Int($0) } ?? Int(sampleIntervalSeconds)
        return min(max(value, sampleIntervalRange.lowerBound), sampleIntervalRange.upperBound)
    }

    /// Sampling interval while stats come from `container stats` (the XPC read failed): each read starts a process
    /// that takes a second or two, so it runs at the old 10 s pace. Also the pace while there is nothing to store each
    /// second (history off, or nothing to sample), so an idle Arca doesn't wake every second.
    public static let fallbackSampleIntervalSeconds: TimeInterval = 10

    /// The stats loop's interval: the configured one (1 s by default) only while the XPC read works, the history is on
    /// and there is something to sample; otherwise 10 s (sparklines, rates, events and alerts only take a batch every
    /// 10 s anyway).
    public static func sampleInterval(usingCLI: Bool, retention: StatsRetention, sampling: Bool,
                                      configured: Int = Int(sampleIntervalSeconds)) -> TimeInterval {
        usingCLI || !retention.isEnabled || !sampling ? fallbackSampleIntervalSeconds
            : TimeInterval(min(max(configured, sampleIntervalRange.lowerBound), sampleIntervalRange.upperBound))
    }

    /// Row sparklines, network rates, resource events and alerts take one batch per this many seconds, as before
    /// 1 s sampling, so their windows, thresholds and main-thread work stay the same.
    public static let derivedIntervalSeconds: TimeInterval = 10

    /// The widest spacing of raw samples a raw row counts as covered (the fallback pace, and all history recorded
    /// before 1 s sampling).
    public static let maxRawSpacingSeconds: TimeInterval = 10

    /// The next tick after `now` for a loop running every `interval` seconds: just past a whole second, so stamps never
    /// round onto the second of the previous sample.
    public static func nextTick(after now: Date, interval: TimeInterval) -> Date {
        Date(timeIntervalSince1970: (now.timeIntervalSince1970 + max(1, interval)).rounded(.down) + 0.02)
    }

    /// Whether the derived (10 s) work is due: none ran yet, or `derivedIntervalSeconds` passed. Batches are stamped
    /// after the read, so there is slack: half a second below the 10 s pace (so with Sample every at 3 s the derived
    /// work runs every 12 s, not every 9), and half the interval at it (`container stats` takes a second or two, give or
    /// take, and a fixed small slack would skip every batch that came back a little sooner than the last one).
    public static func derivedDue(last: Date?, now: Date, interval: TimeInterval = sampleIntervalSeconds) -> Bool {
        guard let last else { return true }
        let slack = interval >= derivedIntervalSeconds ? interval / 2 : min(0.5, interval / 2)
        return now.timeIntervalSince(last) >= derivedIntervalSeconds - slack
    }

    /// Maximum interval between consecutive raw samples across which a cumulative byte counter delta is converted to a rate.
    public static let defaultMaxRateGap: TimeInterval = 60

    /// Whether a collection tick should run.
    /// Runs whenever the engine is running and Arca is active (for sparklines + history), or in menu-bar background mode when retention is enabled.
    public static func shouldSample(
        engineRunning: Bool,
        isActive: Bool,
        menuBarExtraEnabled: Bool,
        retention: StatsRetention
    ) -> Bool {
        guard engineRunning else { return false }
        if isActive { return true }
        return menuBarExtraEnabled && retention.isEnabled
    }

    /// Deduplicated list of running target IDs to pass to one batched `StatsSource.readStats(ids:)` call.
    public static func targetIDs(
        containers: [ContainerRow],
        clusters: [ClusterRecord],
        includeClusterNodes: Bool
    ) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for ctr in containers where ctr.running && seen.insert(ctr.id).inserted {
            ids.append(ctr.id)
        }
        if includeClusterNodes {
            for clu in clusters {
                for node in clu.nodes where node.running && seen.insert(node.name).inserted {
                    ids.append(node.name)
                }
            }
        }
        return ids
    }

    /// Floors `timestamp` to its 60-second bucket start in Unix epoch seconds.
    public static func minuteBucketStart(for timestamp: Date) -> Int64 {
        Int64(floor(timestamp.timeIntervalSince1970 / 60.0)) * 60
    }

    /// Derives bytes/sec from two consecutive cumulative counter readings, returning `nil` across gaps and on a counter reset
    /// (container restart), so a restart shows as a gap rather than a fake 0 B/s reading.
    public static func deriveRate(
        earlier: UInt64?,
        later: UInt64?,
        interval: TimeInterval,
        maxGap: TimeInterval = defaultMaxRateGap
    ) -> Double? {
        guard let a = earlier, let b = later, interval > 0, interval <= maxGap, b >= a else { return nil }
        return Double(b - a) / interval
    }

    /// Converts sorted raw samples into `StatsChartPoint`s with cumulative network and block I/O rates derived.
    public static func deriveRates(
        from rawSamples: [StatsSample],
        maxRateGap: TimeInterval = defaultMaxRateGap
    ) -> [StatsChartPoint] {
        let sorted = rawSamples.sorted { $0.timestamp < $1.timestamp }
        var result: [StatsChartPoint] = []
        result.reserveCapacity(sorted.count)
        var previous: StatsSample?

        for sample in sorted {
            var rxRate: Double?
            var txRate: Double?
            var blkReadRate: Double?
            var blkWriteRate: Double?
            if let prev = previous {
                let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
                rxRate = deriveRate(earlier: prev.networkRxBytes, later: sample.networkRxBytes, interval: dt, maxGap: maxRateGap)
                txRate = deriveRate(earlier: prev.networkTxBytes, later: sample.networkTxBytes, interval: dt, maxGap: maxRateGap)
                blkReadRate = deriveRate(earlier: prev.blockReadBytes, later: sample.blockReadBytes, interval: dt, maxGap: maxRateGap)
                blkWriteRate = deriveRate(earlier: prev.blockWriteBytes, later: sample.blockWriteBytes, interval: dt, maxGap: maxRateGap)
            }
            result.append(StatsChartPoint(
                timestamp: sample.timestamp,
                cpuPercent: sample.cpuPercent,
                cpuPeakPercent: sample.cpuPercent,
                memoryUsageBytes: sample.memoryUsageBytes,
                memoryPeakBytes: sample.memoryUsageBytes,
                memoryLimitBytes: sample.memoryLimitBytes,
                networkRxRate: rxRate,
                networkTxRate: txRate,
                blockReadRate: blkReadRate,
                blockWriteRate: blkWriteRate,
                numProcesses: sample.numProcesses.map { Double($0) },
                numProcessesPeak: sample.numProcesses
            ))
            previous = sample
        }
        return result
    }

    /// Rolls up all samples in `[bucketStart, bucketStart + 60)` into one `StatsMinuteBucket`.
    /// `samplesIncludingContext` may include preceding samples (within `maxRateGap`) so the first sample in the minute derives a rate.
    public static func rollupMinute(
        containerID: String,
        bucketStart: Int64,
        samplesIncludingContext: [StatsSample],
        maxRateGap: TimeInterval = defaultMaxRateGap
    ) -> StatsMinuteBucket? {
        let withRates = deriveRates(from: samplesIncludingContext, maxRateGap: maxRateGap)
        let lo = TimeInterval(bucketStart)
        let hi = TimeInterval(bucketStart + 60)
        let inBucket = withRates.filter {
            let t = $0.timestamp.timeIntervalSince1970
            return t >= lo && t < hi
        }
        guard !inBucket.isEmpty else { return nil }
        return makeMinuteBucket(containerID: containerID, bucketStart: bucketStart, points: inBucket)
    }

    /// Rolls up an arbitrary array of raw samples for one container into sorted 1-minute buckets.
    public static func rollupAllMinutes(
        containerID: String,
        samples: [StatsSample],
        maxRateGap: TimeInterval = defaultMaxRateGap
    ) -> [StatsMinuteBucket] {
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        guard !sorted.isEmpty else { return [] }
        let withRates = deriveRates(from: sorted, maxRateGap: maxRateGap)
        var grouped: [Int64: [StatsChartPoint]] = [:]
        for pt in withRates {
            grouped[minuteBucketStart(for: pt.timestamp), default: []].append(pt)
        }
        return grouped.keys.sorted().compactMap { start -> StatsMinuteBucket? in
            guard let pts = grouped[start], !pts.isEmpty else { return nil }
            return makeMinuteBucket(containerID: containerID, bucketStart: start, points: pts)
        }
    }

    private static func makeMinuteBucket(
        containerID: String,
        bucketStart: Int64,
        points: [StatsChartPoint]
    ) -> StatsMinuteBucket {
        let count = points.count
        let cpus = points.compactMap(\.cpuPercent)
        let cpuPeaks = points.compactMap(\.cpuPeakPercent)
        let memSum = points.reduce(0.0) { $0 + Double($1.memoryUsageBytes) }
        let memAvg = UInt64((memSum / Double(count)).rounded())
        let memMax = points.map(\.memoryPeakBytes).max() ?? 0
        let memLimit = points.compactMap(\.memoryLimitBytes).max()
        let rxRates = points.compactMap(\.networkRxRate)
        let txRates = points.compactMap(\.networkTxRate)
        let blkRead = points.compactMap(\.blockReadRate)
        let blkWrite = points.compactMap(\.blockWriteRate)
        let pids = points.compactMap(\.numProcesses)

        return StatsMinuteBucket(
            containerID: containerID,
            bucketStart: bucketStart,
            sampleCount: count,
            cpuAvg: cpus.isEmpty ? nil : cpus.reduce(0, +) / Double(cpus.count),
            cpuMax: cpuPeaks.max(),
            memoryAvgBytes: memAvg,
            memoryMaxBytes: memMax,
            memoryLimitBytes: memLimit,
            netRxRateAvg: rxRates.isEmpty ? nil : rxRates.reduce(0, +) / Double(rxRates.count),
            netTxRateAvg: txRates.isEmpty ? nil : txRates.reduce(0, +) / Double(txRates.count),
            blockReadRateAvg: blkRead.isEmpty ? nil : blkRead.reduce(0, +) / Double(blkRead.count),
            blockWriteRateAvg: blkWrite.isEmpty ? nil : blkWrite.reduce(0, +) / Double(blkWrite.count),
            pidsAvg: pids.isEmpty ? nil : pids.reduce(0, +) / Double(pids.count),
            pidsMax: points.compactMap(\.numProcessesPeak).max()
        )
    }

    /// Downsamples chart points into time-aligned buckets so the output has at most `maxPoints` entries.
    public static func downsamplePoints(
        _ points: [StatsChartPoint],
        strideSeconds: TimeInterval,
        maxPoints: Int
    ) -> [StatsChartPoint] {
        let sorted = points.sorted { $0.timestamp < $1.timestamp }
        guard sorted.count > maxPoints, maxPoints > 0 else { return sorted }

        let span = max(1, sorted.last!.timestamp.timeIntervalSince(sorted.first!.timestamp))
        // Use maxPoints - 1 so epoch-aligned bins cannot exceed maxPoints by 1 when the span straddles boundaries.
        let minStrideForCap = ceil(span / Double(max(1, maxPoints - 1)))
        let effectiveStride = max(1, max(strideSeconds, minStrideForCap))

        var buckets: [(key: Int64, items: [StatsChartPoint])] = []
        for pt in sorted {
            let key = Int64(floor(pt.timestamp.timeIntervalSince1970 / effectiveStride))
            if buckets.last?.key == key {
                buckets[buckets.count - 1].items.append(pt)
            } else {
                buckets.append((key, [pt]))
            }
        }

        return buckets.map { _, items in
            let n = Double(items.count)
            let avgTime = items.reduce(0.0) { $0 + $1.timestamp.timeIntervalSince1970 } / n
            let cpus = items.compactMap(\.cpuPercent)
            let cpuPeaks = items.compactMap(\.cpuPeakPercent)
            let memAvg = UInt64((items.reduce(0.0) { $0 + Double($1.memoryUsageBytes) } / n).rounded())
            let memPeak = items.map(\.memoryPeakBytes).max() ?? memAvg
            let memLimit = items.compactMap(\.memoryLimitBytes).max()
            let rx = items.compactMap(\.networkRxRate)
            let tx = items.compactMap(\.networkTxRate)
            let br = items.compactMap(\.blockReadRate)
            let bw = items.compactMap(\.blockWriteRate)
            let pids = items.compactMap(\.numProcesses)
            let pidsPeak = items.compactMap(\.numProcessesPeak).max()
            return StatsChartPoint(
                timestamp: Date(timeIntervalSince1970: avgTime),
                cpuPercent: cpus.isEmpty ? nil : cpus.reduce(0, +) / Double(cpus.count),
                cpuPeakPercent: cpuPeaks.max(),
                memoryUsageBytes: memAvg,
                memoryPeakBytes: memPeak,
                memoryLimitBytes: memLimit,
                networkRxRate: rx.isEmpty ? nil : rx.reduce(0, +) / Double(rx.count),
                networkTxRate: tx.isEmpty ? nil : tx.reduce(0, +) / Double(tx.count),
                blockReadRate: br.isEmpty ? nil : br.reduce(0, +) / Double(br.count),
                blockWriteRate: bw.isEmpty ? nil : bw.reduce(0, +) / Double(bw.count),
                numProcesses: pids.isEmpty ? nil : pids.reduce(0, +) / Double(pids.count),
                numProcessesPeak: pidsPeak
            )
        }
    }

    /// Downsamples rolled-up buckets into `strideSeconds`-aligned buckets using sample-count weighting.
    public static func downsampleBuckets(
        _ buckets: [StatsMinuteBucket],
        strideSeconds: Int64,
        maxPoints: Int
    ) -> [StatsMinuteBucket] {
        let sorted = buckets.sorted { $0.bucketStart < $1.bucketStart }
        guard !sorted.isEmpty, maxPoints > 0 else { return [] }

        let span = max(60, (sorted.last!.bucketStart - sorted.first!.bucketStart) + 60)
        // Use maxPoints - 1 so epoch-aligned bins cannot exceed maxPoints by 1 when the span straddles boundaries.
        let minStrideForCap = Int64(ceil(Double(span) / Double(max(1, maxPoints - 1))))
        let effectiveStride = max(60, max(strideSeconds, minStrideForCap))

        if effectiveStride <= 60 && sorted.count <= maxPoints {
            return sorted
        }

        var grouped: [(start: Int64, items: [StatsMinuteBucket])] = []
        for bucket in sorted {
            let aligned = (bucket.bucketStart / effectiveStride) * effectiveStride
            if grouped.last?.start == aligned {
                grouped[grouped.count - 1].items.append(bucket)
            } else {
                grouped.append((aligned, [bucket]))
            }
        }

        return grouped.map { start, items in
            let containerID = items[0].containerID
            let totalWeight = Double(items.reduce(0) { $0 + max(1, $1.sampleCount) })
            let totalSamples = items.reduce(0) { $0 + max(1, $1.sampleCount) }

            func weightedOptional(_ extract: (StatsMinuteBucket) -> Double?) -> Double? {
                var sum = 0.0
                var weight = 0.0
                for item in items {
                    if let v = extract(item) {
                        let w = Double(max(1, item.sampleCount))
                        sum += v * w
                        weight += w
                    }
                }
                return weight > 0 ? sum / weight : nil
            }

            let memAvg = UInt64((items.reduce(0.0) { $0 + Double($1.memoryAvgBytes) * Double(max(1, $1.sampleCount)) } / totalWeight).rounded())
            let memMax = items.map(\.memoryMaxBytes).max() ?? memAvg
            let memLimit = items.compactMap(\.memoryLimitBytes).max()

            return StatsMinuteBucket(
                containerID: containerID,
                bucketStart: start,
                sampleCount: totalSamples,
                cpuAvg: weightedOptional(\.cpuAvg),
                cpuMax: items.compactMap(\.cpuMax).max(),
                memoryAvgBytes: memAvg,
                memoryMaxBytes: memMax,
                memoryLimitBytes: memLimit,
                netRxRateAvg: weightedOptional(\.netRxRateAvg),
                netTxRateAvg: weightedOptional(\.netTxRateAvg),
                blockReadRateAvg: weightedOptional(\.blockReadRateAvg),
                blockWriteRateAvg: weightedOptional(\.blockWriteRateAvg),
                pidsAvg: weightedOptional(\.pidsAvg),
                pidsMax: items.compactMap(\.pidsMax).max()
            )
        }
    }

    /// Assigns monotonic `segmentID`s so consecutive points separated by more than `gapThreshold` never connect.
    public static func segment(
        _ points: [StatsChartPoint],
        gapThreshold: TimeInterval
    ) -> (points: [StatsChartPoint], hasGaps: Bool, singlePointSegments: Set<Int>) {
        let sorted = points.sorted { $0.timestamp < $1.timestamp }
        guard !sorted.isEmpty else { return ([], false, []) }

        var out: [StatsChartPoint] = []
        out.reserveCapacity(sorted.count)
        var currentSegment = 0
        var counts: [Int: Int] = [:]

        for (index, var pt) in sorted.enumerated() {
            if index > 0 {
                let dt = pt.timestamp.timeIntervalSince(sorted[index - 1].timestamp)
                if dt > gapThreshold {
                    currentSegment += 1
                }
            }
            pt.segmentID = currentSegment
            counts[currentSegment, default: 0] += 1
            out.append(pt)
        }

        let singles = Set(counts.compactMap { $0.value == 1 ? $0.key : nil })
        return (out, currentSegment > 0, singles)
    }

    /// Builds a chart-ready `StatsSeries` from raw samples (including optional pre-window lookback samples for boundary rates).
    public static func buildSeries(
        fromRaw samples: [StatsSample],
        range: StatsTimeRange,
        startDate: Date,
        endDate: Date,
        maxRateGap: TimeInterval = defaultMaxRateGap
    ) -> StatsSeries {
        let lookbackStart = startDate.addingTimeInterval(-maxRateGap)
        let relevant = samples.filter { $0.timestamp >= lookbackStart && $0.timestamp <= endDate }
        let withRates = deriveRates(from: relevant, maxRateGap: maxRateGap)
            .filter { $0.timestamp >= startDate && $0.timestamp <= endDate }
        let downsampled = downsamplePoints(
            withRates,
            strideSeconds: TimeInterval(range.bucketStrideSeconds),
            maxPoints: range.maxPoints
        )
        return finalizeSeries(downsampled, range: range, startDate: startDate, endDate: endDate)
    }

    /// Builds a chart-ready `StatsSeries` from rolled-up (or already SQL-downsampled) buckets.
    public static func buildSeries(
        fromBuckets buckets: [StatsMinuteBucket],
        range: StatsTimeRange,
        startDate: Date,
        endDate: Date
    ) -> StatsSeries {
        let stride = max(Int64(60), range.bucketStrideSeconds)
        let startEpoch = Int64(floor(startDate.timeIntervalSince1970))
        let endEpoch = Int64(ceil(endDate.timeIntervalSince1970))
        let inWindow = buckets.filter { $0.bucketStart + stride >= startEpoch && $0.bucketStart <= endEpoch }
        let downsampled = downsampleBuckets(
            inWindow,
            strideSeconds: stride,
            maxPoints: range.maxPoints
        )
        let points = downsampled.map { bucket -> StatsChartPoint in
            let midpoint = min(endDate.timeIntervalSince1970, Double(bucket.bucketStart) + Double(stride) / 2.0)
            let ts = max(startDate.timeIntervalSince1970, midpoint)
            return StatsChartPoint(
                timestamp: Date(timeIntervalSince1970: ts),
                cpuPercent: bucket.cpuAvg,
                cpuPeakPercent: bucket.cpuMax,
                memoryUsageBytes: bucket.memoryAvgBytes,
                memoryPeakBytes: bucket.memoryMaxBytes,
                memoryLimitBytes: bucket.memoryLimitBytes,
                networkRxRate: bucket.netRxRateAvg,
                networkTxRate: bucket.netTxRateAvg,
                blockReadRate: bucket.blockReadRateAvg,
                blockWriteRate: bucket.blockWriteRateAvg,
                numProcesses: bucket.pidsAvg,
                numProcessesPeak: bucket.pidsMax
            )
        }
        return finalizeSeries(points, range: range, startDate: startDate, endDate: endDate)
    }

    public static func finalizeSeries(
        _ points: [StatsChartPoint],
        range: StatsTimeRange,
        startDate: Date,
        endDate: Date
    ) -> StatsSeries {
        let segmented = segment(points, gapThreshold: range.gapThresholdSeconds)
        let pts = segmented.points
        // Do not count the leading edge before a container's first sample as a gap (a young container or fresh install has no downtime before it existed).
        let hasTrailingGap: Bool = {
            guard let last = pts.last else { return false }
            return endDate.timeIntervalSince(last.timestamp) > range.gapThresholdSeconds
        }()

        let cpus = pts.compactMap(\.cpuPercent)
        let cpuPeaks = pts.compactMap(\.cpuPeakPercent)
        let memAvg: UInt64? = pts.isEmpty ? nil : UInt64((pts.reduce(0.0) { $0 + Double($1.memoryUsageBytes) } / Double(pts.count)).rounded())
        let rxValues = pts.compactMap(\.networkRxRate)
        let txValues = pts.compactMap(\.networkTxRate)
        let pidValues = pts.compactMap(\.numProcesses)

        return StatsSeries(
            points: pts,
            range: range,
            startDate: startDate,
            endDate: endDate,
            cpuAvg: cpus.isEmpty ? nil : cpus.reduce(0, +) / Double(cpus.count),
            cpuPeak: cpuPeaks.max(),
            memoryAvgBytes: memAvg,
            memoryPeakBytes: pts.map(\.memoryPeakBytes).max(),
            memoryLimitBytes: pts.compactMap(\.memoryLimitBytes).max(),
            networkRxAvg: rxValues.isEmpty ? nil : rxValues.reduce(0, +) / Double(rxValues.count),
            networkRxPeak: rxValues.max(),
            networkTxAvg: txValues.isEmpty ? nil : txValues.reduce(0, +) / Double(txValues.count),
            networkTxPeak: txValues.max(),
            pidsAvg: pidValues.isEmpty ? nil : pidValues.reduce(0, +) / Double(pidValues.count),
            pidsPeak: pts.compactMap(\.numProcessesPeak).max(),
            hasGaps: segmented.hasGaps || hasTrailingGap,
            singlePointSegments: segmented.singlePointSegments
        )
    }

    /// Computes clean wall-clock-aligned x-axis ticks for each range:
    /// - `Live`: every 30 s (`:00` / `:30`; 60 s in compact)
    /// - `1H`: every 15 min (`:00`, `:15`, `:30`, `:45`; 20 min in compact)
    /// - `6H`: every 2 hours on even hours (`00:00`, `02:00`, …)
    /// - `24H`: every 6 hours (`00:00`, `06:00`, `12:00`, `18:00`)
    /// - `7D`: every day at local midnight (`00:00`; every 2 days in compact if needed, or daily short weekday)
    public static func xAxisTicks(
        from start: Date,
        to end: Date,
        range: StatsTimeRange,
        compact: Bool = false,
        calendar: Calendar = .current
    ) -> [Date] {
        guard end > start else { return [] }
        let startSec = start.timeIntervalSince1970
        let endSec = end.timeIntervalSince1970

        switch range {
        case .live:
            return alignedEpochTicks(startSec: startSec, endSec: endSec, stepSeconds: compact ? 60 : 30)
        case .oneHour:
            return alignedEpochTicks(startSec: startSec, endSec: endSec, stepSeconds: 900)
        case .sixHours:
            return alignedLocalHourTicks(from: start, to: end, hourStep: 2, calendar: calendar)
        case .twentyFourHours:
            return alignedLocalHourTicks(from: start, to: end, hourStep: 6, calendar: calendar)
        case .sevenDays:
            var day = calendar.startOfDay(for: start)
            if day < start, let next = calendar.date(byAdding: .day, value: 1, to: day) {
                day = next
            }
            var ticks: [Date] = []
            while day <= end {
                ticks.append(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            return ticks
        }
    }

    private static func alignedEpochTicks(startSec: TimeInterval, endSec: TimeInterval, stepSeconds: TimeInterval) -> [Date] {
        var t = ceil(startSec / stepSeconds) * stepSeconds
        var ticks: [Date] = []
        while t <= endSec {
            ticks.append(Date(timeIntervalSince1970: t))
            t += stepSeconds
        }
        return ticks
    }

    private static func alignedLocalHourTicks(from start: Date, to end: Date, hourStep: Int, calendar: Calendar) -> [Date] {
        let dayStart = calendar.startOfDay(for: start)
        let startHour = calendar.component(.hour, from: start)
        let remainder = startHour % hourStep
        let candidateHour = remainder == 0 ? startHour : startHour + (hourStep - remainder)
        var current = calendar.date(byAdding: .hour, value: candidateHour, to: dayStart) ?? start
        if current < start, let next = calendar.date(byAdding: .hour, value: hourStep, to: current) {
            current = next
        }
        var ticks: [Date] = []
        while current <= end {
            ticks.append(current)
            guard let next = calendar.date(byAdding: .hour, value: hourStep, to: current) else { break }
            current = next
        }
        return ticks
    }

    /// Computes clean binary-round Memory y-axis ticks (e.g. `0 / 256M / 512M` or `0 / 512M / 1.0G`)
    /// with slight headroom above `topTick` when needed so the dashed memory limit hairline renders cleanly at its exact byte value.
    public static func memoryAxisScale(peakBytes: Double, limitBytes: Double?) -> (domainMax: Double, ticks: [Double]) {
        let target = max(peakBytes * 1.1, limitBytes ?? 0, 16 * 1_048_576)
        let mb = 1_048_576.0
        let gb = 1_073_741_824.0
        let niceTops: [Double] = [
            16 * mb, 32 * mb, 64 * mb, 128 * mb, 256 * mb, 512 * mb,
            1 * gb, 2 * gb, 4 * gb, 8 * gb, 16 * gb, 32 * gb, 64 * gb, 128 * gb
        ]
        let topTick: Double = niceTops.first(where: { $0 >= target }) ?? (ceil(target / (64 * gb)) * 64 * gb)
        let domainMax = max(topTick * 1.04, (limitBytes ?? 0) * 1.04)
        return (domainMax, [0, topTick / 2.0, topTick])
    }

    /// Binary search for the point nearest `date` within `maxDistance` (returns `nil` inside gaps).
    public static func nearestPoint(
        to date: Date,
        in points: [StatsChartPoint],
        maxDistance: TimeInterval
    ) -> StatsChartPoint? {
        guard !points.isEmpty else { return nil }
        let target = date.timeIntervalSince1970
        var lo = 0
        var hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].timestamp.timeIntervalSince1970 < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var best = points[lo]
        var bestDist = abs(best.timestamp.timeIntervalSince1970 - target)
        if lo > 0 {
            let prev = points[lo - 1]
            let prevDist = abs(prev.timestamp.timeIntervalSince1970 - target)
            if prevDist < bestDist {
                best = prev
                bestDist = prevDist
            }
        }
        return bestDist <= maxDistance ? best : nil
    }

    /// Parses a leading CPU core count from specs like `"2 CPU · 512 MB"` or `"4 CPU · 4 GB"`.
    public static func parseCPUs(from spec: String) -> Int? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"^\d+(?=\s*CPU\b)"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        guard let value = Int(trimmed[range]), value > 0 else { return nil }
        return value
    }

    /// Compact memory/byte formatter for chart axes and readouts (`0`, `128M`, `512M`, `1.0G`).
    public static func formatBytesCompact(_ bytes: Double) -> String {
        if !bytes.isFinite || bytes <= 0 { return "0" }
        if bytes >= 1_073_741_824 {
            let g = bytes / 1_073_741_824
            return g >= 10 ? "\(Int(g.rounded()))G" : String(format: "%.1fG", g)
        }
        if bytes >= 1_048_576 {
            let m = bytes / 1_048_576
            return m >= 10 ? "\(Int(m.rounded()))M" : String(format: "%.1fM", m)
        }
        if bytes >= 1_024 {
            return "\(Int((bytes / 1_024).rounded()))K"
        }
        return "\(Int(bytes.rounded()))B"
    }

    /// Compact throughput formatter (`0 B/s`, `24K/s`, `1.4M/s`, `2.1G/s`).
    public static func formatRate(_ bytesPerSecond: Double) -> String {
        if !bytesPerSecond.isFinite || bytesPerSecond <= 0 { return "0 B/s" }
        if bytesPerSecond >= 1_000_000_000 { return String(format: "%.1fG/s", bytesPerSecond / 1_000_000_000) }
        if bytesPerSecond >= 1_000_000 {
            let m = bytesPerSecond / 1_000_000
            return m >= 10 ? "\(Int(m.rounded()))M/s" : String(format: "%.1fM/s", m)
        }
        if bytesPerSecond >= 1_000 { return "\(Int((bytesPerSecond / 1_000).rounded()))K/s" }
        return "\(Int(bytesPerSecond.rounded())) B/s"
    }

    /// Compact CPU percentage formatter (`0%`, `4.2%`, `27.4%`, `184%`).
    public static func formatCPU(_ percent: Double) -> String {
        guard percent.isFinite && percent >= 0 else { return "0%" }
        if percent >= 100 { return "\(Int(percent.rounded()))%" }
        if percent > 0 { return String(format: "%.1f%%", percent) }
        return "0%"
    }
}

/// Pre-filtered points, axis scales, x-axis ticks, and clamped event overlays derived once per series/events update
/// so Swift Charts view bodies iterate flat non-optional arrays without per-render filtering or string allocations.
public struct PreparedStatsSeries: Equatable, Sendable {
    public struct PointValue: Identifiable, Equatable, Sendable {
        public var id: Date
        public var timestamp: Date
        public var value: Double
        public var segmentID: Int

        public init(timestamp: Date, value: Double, segmentID: Int) {
            self.id = timestamp
            self.timestamp = timestamp
            self.value = value
            self.segmentID = segmentID
        }
    }

    public struct EventBand: Identifiable, Equatable, Sendable {
        public var id: String
        public var start: Date
        public var end: Date

        public init(id: String, start: Date, end: Date) {
            self.id = id
            self.start = start
            self.end = end
        }
    }

    public var series: StatsSeries
    public var cpuPoints: [PointValue]
    public var singleCPUPoints: [PointValue]
    public var memoryPoints: [PointValue]
    public var singleMemoryPoints: [PointValue]
    public var networkRxPoints: [PointValue]
    public var singleNetworkRxPoints: [PointValue]
    public var networkTxPoints: [PointValue]
    public var singleNetworkTxPoints: [PointValue]
    public var pidPoints: [PointValue]
    public var singlePIDPoints: [PointValue]

    public var cpuYMax: Double
    public var cpuYTicks: [Double]
    public var memoryYMax: Double
    public var memoryYTicks: [Double]
    public var networkYMax: Double
    public var networkYTicks: [Double]
    public var pidsYMax: Double
    public var pidsYTicks: [Double]

    public var compactXTicks: [Date]
    public var regularXTicks: [Date]

    public var cpuSpikeBands: [EventBand]
    public var memoryLimitBands: [EventBand]
    public var visibleLifecycleEvents: [ResourceEvent]
    public var sortedEventsDescending: [ResourceEvent]

    public var hasNetworkRatePoints: Bool { !networkRxPoints.isEmpty || !networkTxPoints.isEmpty }

    public func xTicks(compact: Bool) -> [Date] {
        compact ? compactXTicks : regularXTicks
    }

    public static func build(
        series: StatsSeries,
        events: [ResourceEvent] = [],
        cpuCores: Int? = nil,
        memoryLimitBytes: UInt64? = nil
    ) -> PreparedStatsSeries {
        let count = series.points.count
        var cpuPoints: [PointValue] = []
        var singleCPUPoints: [PointValue] = []
        var memoryPoints: [PointValue] = []
        var singleMemoryPoints: [PointValue] = []
        var networkRxPoints: [PointValue] = []
        var singleNetworkRxPoints: [PointValue] = []
        var networkTxPoints: [PointValue] = []
        var singleNetworkTxPoints: [PointValue] = []
        var pidPoints: [PointValue] = []
        var singlePIDPoints: [PointValue] = []

        cpuPoints.reserveCapacity(count)
        memoryPoints.reserveCapacity(count)
        networkRxPoints.reserveCapacity(count)
        networkTxPoints.reserveCapacity(count)
        pidPoints.reserveCapacity(count)

        let singles = series.singlePointSegments
        for pt in series.points {
            let isSingle = singles.contains(pt.segmentID)
            let ts = pt.timestamp
            let seg = pt.segmentID

            if let cpu = pt.cpuPercent {
                let v = PointValue(timestamp: ts, value: cpu, segmentID: seg)
                cpuPoints.append(v)
                if isSingle { singleCPUPoints.append(v) }
            }

            let memV = PointValue(timestamp: ts, value: Double(pt.memoryUsageBytes), segmentID: seg)
            memoryPoints.append(memV)
            if isSingle { singleMemoryPoints.append(memV) }

            if let rx = pt.networkRxRate {
                let v = PointValue(timestamp: ts, value: rx, segmentID: seg)
                networkRxPoints.append(v)
                if isSingle { singleNetworkRxPoints.append(v) }
            }
            if let tx = pt.networkTxRate {
                let v = PointValue(timestamp: ts, value: tx, segmentID: seg)
                networkTxPoints.append(v)
                if isSingle { singleNetworkTxPoints.append(v) }
            }

            if let pids = pt.numProcesses {
                let v = PointValue(timestamp: ts, value: pids, segmentID: seg)
                pidPoints.append(v)
                if isSingle { singlePIDPoints.append(v) }
            }
        }

        let coreCeiling = Double(max(1, cpuCores ?? 1)) * 100.0
        let cpuPeakTarget = ceil(((series.cpuPeak ?? 0) * 1.1) / 50.0) * 50.0
        let cpuYMax = max(coreCeiling, cpuPeakTarget, 100)
        let cpuYTicks: [Double] = [0, cpuYMax / 2, cpuYMax]

        let effectiveMemLimit = (series.memoryLimitBytes ?? memoryLimitBytes).map(Double.init)
        let memPeak = Double(series.memoryPeakBytes ?? 0)
        let memScale = StatsHistory.memoryAxisScale(peakBytes: memPeak, limitBytes: effectiveMemLimit)

        let maxRate = max(series.networkRxPeak ?? 0, series.networkTxPeak ?? 0)
        let networkYMax = max(maxRate * 1.15, 1_024)
        let networkYTicks: [Double] = [0, networkYMax / 2, networkYMax]

        let pidsPeak = Double(series.pidsPeak ?? 0)
        let pidsYMax = max(ceil(pidsPeak * 1.25 / 2.0) * 2.0, 4)
        let pidsYTicks: [Double] = [0, pidsYMax / 2, pidsYMax]

        let compactXTicks = StatsHistory.xAxisTicks(from: series.startDate, to: series.endDate, range: series.range, compact: true)
        let regularXTicks = StatsHistory.xAxisTicks(from: series.startDate, to: series.endDate, range: series.range, compact: false)

        let minBandWidth = max(10.0, series.range.duration * 0.012)
        var cpuSpikeBands: [EventBand] = []
        var memoryLimitBands: [EventBand] = []
        var visibleLifecycleEvents: [ResourceEvent] = []

        for ev in events {
            if ev.kind.isLifecyclePoint {
                if ev.timestamp >= series.startDate && ev.timestamp <= series.endDate {
                    visibleLifecycleEvents.append(ev)
                }
            } else if ev.kind == .cpuSpike || ev.kind == .memoryAtLimit {
                let start = max(series.startDate, ev.timestamp)
                let rawEnd = max(ev.endTimestamp, ev.timestamp.addingTimeInterval(minBandWidth))
                let end = min(series.endDate, rawEnd)
                if end > start {
                    let band = EventBand(id: ev.id, start: start, end: end)
                    if ev.kind == .cpuSpike {
                        cpuSpikeBands.append(band)
                    } else {
                        memoryLimitBands.append(band)
                    }
                }
            }
        }

        let sortedEventsDescending = events.sorted { $0.timestamp > $1.timestamp }

        return PreparedStatsSeries(
            series: series,
            cpuPoints: cpuPoints,
            singleCPUPoints: singleCPUPoints,
            memoryPoints: memoryPoints,
            singleMemoryPoints: singleMemoryPoints,
            networkRxPoints: networkRxPoints,
            singleNetworkRxPoints: singleNetworkRxPoints,
            networkTxPoints: networkTxPoints,
            singleNetworkTxPoints: singleNetworkTxPoints,
            pidPoints: pidPoints,
            singlePIDPoints: singlePIDPoints,
            cpuYMax: cpuYMax,
            cpuYTicks: cpuYTicks,
            memoryYMax: memScale.domainMax,
            memoryYTicks: memScale.ticks,
            networkYMax: networkYMax,
            networkYTicks: networkYTicks,
            pidsYMax: pidsYMax,
            pidsYTicks: pidsYTicks,
            compactXTicks: compactXTicks,
            regularXTicks: regularXTicks,
            cpuSpikeBands: cpuSpikeBands,
            memoryLimitBands: memoryLimitBands,
            visibleLifecycleEvents: visibleLifecycleEvents,
            sortedEventsDescending: sortedEventsDescending
        )
    }

    public static func empty(range: StatsTimeRange, now: Date = Date()) -> PreparedStatsSeries {
        build(series: .empty(range: range, now: now))
    }
}
