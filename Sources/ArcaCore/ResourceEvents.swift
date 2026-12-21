import Foundation

/// Integer-backed event kinds stored in `stats_events` and overlaid on Stats charts.
public enum ResourceEventKind: Int32, CaseIterable, Codable, Hashable, Sendable {
    case started = 1
    case restarted = 2
    case exited = 3
    case memoryAtLimit = 4
    case cpuSpike = 5

    public var isEpisodeBand: Bool {
        self == .memoryAtLimit || self == .cpuSpike
    }

    public var isLifecyclePoint: Bool {
        self == .started || self == .restarted || self == .exited
    }
}

/// One persisted container/node lifecycle or resource-pressure event.
/// All persisted fields map directly to compact SQLite `INTEGER` columns.
public struct ResourceEvent: Identifiable, Equatable, Hashable, Sendable {
    public var containerID: String
    /// Start timestamp of the event or episode (persisted as Unix epoch seconds `t`).
    public var timestamp: Date
    public var kind: ResourceEventKind
    /// For `.exited`, the process exit code if known (nil when unavailable).
    public var exitCode: Int32?
    /// For `.memoryAtLimit` and `.cpuSpike`, episode duration in seconds.
    public var durationSeconds: Int?
    /// For `.memoryAtLimit`: peak memory in bytes. For `.cpuSpike`: peak normalized CPU % in basis points (10000 = 100%).
    public var peakValue: Int64?

    public var id: String {
        "\(containerID)|\(Int64(timestamp.timeIntervalSince1970.rounded()))|\(kind.rawValue)"
    }

    public var epochSeconds: Int64 {
        Int64(timestamp.timeIntervalSince1970.rounded())
    }

    public var endTimestamp: Date {
        let dur = max(0, durationSeconds ?? 0)
        return timestamp.addingTimeInterval(TimeInterval(dur))
    }

    public var isNonZeroExit: Bool {
        kind == .exited && (exitCode ?? 0) != 0
    }

    public var sfSymbol: String {
        switch kind {
        case .started: "play.fill"
        case .restarted: "arrow.clockwise"
        case .exited: isNonZeroExit ? "xmark.circle.fill" : "stop.fill"
        case .memoryAtLimit: "memorychip"
        case .cpuSpike: "cpu"
        }
    }

    public var shortTitle: String {
        switch kind {
        case .started: "Started"
        case .restarted: "Restarted"
        case .exited: exitCode.map { "Exited \($0)" } ?? "Exited"
        case .memoryAtLimit: "Memory at limit"
        case .cpuSpike: "CPU spike"
        }
    }

    /// Compact summary for hover tooltips and the Events list (e.g. `"Exited 137 · 14:02"`, `"Memory at limit 3 min, peak 1.0G"`).
    public func summary(timeText: String) -> String {
        switch kind {
        case .started:
            return "Started · \(timeText)"
        case .restarted:
            return "Restarted · \(timeText)"
        case .exited:
            if let code = exitCode {
                return "Exited \(code) · \(timeText)"
            }
            return "Exited · \(timeText)"
        case .memoryAtLimit:
            let dur = Self.formatDuration(durationSeconds ?? 0)
            if let peak = peakValue, peak > 0 {
                return "Memory at limit \(dur), peak \(StatsHistory.formatBytesCompact(Double(peak)))"
            }
            return "Memory at limit \(dur) · \(timeText)"
        case .cpuSpike:
            let dur = Self.formatDuration(durationSeconds ?? 0)
            if let peakBP = peakValue, peakBP > 0 {
                let pct = Int((Double(peakBP) / 100.0).rounded())
                return "CPU spike \(dur), peak \(pct)%"
            }
            return "CPU spike \(dur) · \(timeText)"
        }
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(max(1, s))s" }
        if s < 3_600 { return "\(s / 60) min" }
        let hours = s / 3_600
        let mins = (s % 3_600) / 60
        return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
    }

    /// Finds the event most relevant to a hover crosshair timestamp:
    /// prefers a lifecycle point event within snap tolerance, otherwise an episode band covering `date`.
    public static func nearest(
        to date: Date,
        in events: [ResourceEvent],
        range: StatsTimeRange
    ) -> ResourceEvent? {
        guard !events.isEmpty else { return nil }
        let snapTolerance = max(range.gapThresholdSeconds * 0.6, range.duration * 0.025)

        var bestPoint: ResourceEvent?
        var bestDist = TimeInterval.greatestFiniteMagnitude
        for event in events where event.kind.isLifecyclePoint {
            let dist = abs(event.timestamp.timeIntervalSince(date))
            if dist <= snapTolerance && dist < bestDist {
                bestDist = dist
                bestPoint = event
            }
        }
        if let bestPoint { return bestPoint }

        // Check if hovering inside (or right on the edge of) an episode band.
        let bandPad = min(snapTolerance * 0.4, 30)
        for event in events where event.kind.isEpisodeBand {
            let lo = event.timestamp.addingTimeInterval(-bandPad)
            let hi = event.endTimestamp.addingTimeInterval(bandPad)
            if date >= lo && date <= hi {
                return event
            }
        }
        return nil
    }

    public init(
        containerID: String,
        timestamp: Date,
        kind: ResourceEventKind,
        exitCode: Int32? = nil,
        durationSeconds: Int? = nil,
        peakValue: Int64? = nil
    ) {
        self.containerID = containerID
        self.timestamp = timestamp
        self.kind = kind
        self.exitCode = exitCode
        self.durationSeconds = durationSeconds.map { max(0, $0) }
        self.peakValue = peakValue
    }
}

/// Pure, cross-platform event detector fed from the existing container list refresh and a stats batch every 10 s.
/// Detects starts/restarts (`startedDate` changes and cumulative counter resets), exits (with or without XPC exit code),
/// memory-at-limit episodes (`>= 95%` of limit), and CPU spike episodes (normalized CPU `>= 90%` sustained `>= 30 s`).
public struct ResourceEventDetector: Sendable {
    public static let memoryAtLimitThresholdPercent: Double = 95.0
    public static let memoryAtLimitClearPercent: Double = 90.0
    public static let cpuSpikeThresholdPercent: Double = 90.0
    public static let cpuSpikeClearPercent: Double = 80.0
    public static let cpuSpikeMinDurationSeconds: TimeInterval = 30.0
    public static let maxContinuousSampleGapSeconds: TimeInterval = 45.0
    public static let restartDedupeWindowSeconds: TimeInterval = 30.0
    public static let exitDedupeWindowSeconds: TimeInterval = 30.0

    private struct ContainerLifecycle {
        var running: Bool
        var startedDate: Date?
        var hasStartedBefore: Bool
        var lastStartEventAt: Date?
        var lastExitEventAt: Date?
        var pendingUncodedExitAt: Date?
    }

    private struct CounterSnapshot {
        var timestamp: Date
        var cpuUsageUsec: UInt64?
        var netRxBytes: UInt64?
        var netTxBytes: UInt64?
    }

    private struct MemoryEpisode {
        var start: Date
        var lastSeen: Date
        var peakBytes: UInt64
    }

    private struct CPUEpisode {
        var start: Date
        var lastSeen: Date
        var peakNormalizedBP: Int64
        var emitted: Bool
    }

    private var seededInitialList = false
    private var lifecycle: [String: ContainerLifecycle] = [:]
    private var counters: [String: CounterSnapshot] = [:]
    private var memoryEpisodes: [String: MemoryEpisode] = [:]
    private var cpuEpisodes: [String: CPUEpisode] = [:]

    public init() {}

    /// Processes the latest container list snapshot from the existing 6 s / 30 s refresh.
    /// The first call seeds baseline state without emitting spurious start events for already-running containers.
    public mutating func ingestContainerList(_ containers: [ContainerRow], at now: Date) -> [ResourceEvent] {
        var emitted: [ResourceEvent] = []
        let currentIDs = Set(containers.map(\.id))

        if !seededInitialList {
            seededInitialList = true
            for ctr in containers {
                lifecycle[ctr.id] = ContainerLifecycle(
                    running: ctr.running,
                    startedDate: ctr.details?.started,
                    hasStartedBefore: ctr.running || ctr.details?.started != nil
                )
            }
            return []
        }

        for ctr in containers {
            if var prev = lifecycle[ctr.id] {
                if !prev.running && ctr.running {
                    // Guard against an in-flight `container list` snapshot captured moments before an XPC exit arrived:
                    // if the reported `startedDate` matches the already-exited run within 1 s, ignore the stale snapshot.
                    let isStalePreExitSnapshot: Bool = {
                        guard let oldStart = prev.startedDate,
                              let newStart = ctr.details?.started,
                              abs(newStart.timeIntervalSince(oldStart)) <= 1.0,
                              let lastExit = prev.lastExitEventAt,
                              lastExit >= oldStart,
                              abs(now.timeIntervalSince(lastExit)) <= Self.exitDedupeWindowSeconds else { return false }
                        return true
                    }()
                    if isStalePreExitSnapshot {
                        lifecycle[ctr.id] = prev
                        continue
                    }
                    let eventTime = ctr.details?.started ?? now
                    let kind: ResourceEventKind = prev.hasStartedBefore ? .restarted : .started
                    if !isDuplicateStart(prev: prev, at: eventTime) {
                        emitted.append(ResourceEvent(containerID: ctr.id, timestamp: eventTime, kind: kind))
                        prev.lastStartEventAt = eventTime
                    }
                    prev.running = true
                    prev.startedDate = ctr.details?.started ?? prev.startedDate
                    prev.hasStartedBefore = true
                    prev.pendingUncodedExitAt = nil
                } else if prev.running && ctr.running {
                    if let newStart = ctr.details?.started,
                       let oldStart = prev.startedDate,
                       abs(newStart.timeIntervalSince(oldStart)) > 1.0 {
                        if !isDuplicateStart(prev: prev, at: newStart) {
                            emitted.append(ResourceEvent(containerID: ctr.id, timestamp: newStart, kind: .restarted))
                            prev.lastStartEventAt = newStart
                        }
                        prev.startedDate = newStart
                        prev.hasStartedBefore = true
                        prev.pendingUncodedExitAt = nil
                        emitted.append(contentsOf: closeEpisodes(for: ctr.id))
                        // Drop old cumulative counter baseline so the next stats tick never double-counts this restart.
                        counters.removeValue(forKey: ctr.id)
                    } else if prev.startedDate == nil, let newStart = ctr.details?.started {
                        prev.startedDate = newStart
                    }
                } else if prev.running && !ctr.running {
                    // Transition running -> stopped/unknown.
                    let alreadyExitedByXPC: Bool = {
                        guard let lastExit = prev.lastExitEventAt else { return false }
                        return abs(now.timeIntervalSince(lastExit)) <= Self.exitDedupeWindowSeconds
                    }()
                    if !alreadyExitedByXPC {
                        emitted.append(ResourceEvent(containerID: ctr.id, timestamp: now, kind: .exited, exitCode: nil))
                        prev.lastExitEventAt = now
                        prev.pendingUncodedExitAt = now
                    }
                    prev.running = false
                    emitted.append(contentsOf: closeEpisodes(for: ctr.id))
                    counters.removeValue(forKey: ctr.id)
                }
                lifecycle[ctr.id] = prev
            } else {
                // Brand new container observed after initial seed.
                let startAt = ctr.details?.started ?? now
                var state = ContainerLifecycle(
                    running: ctr.running,
                    startedDate: ctr.details?.started,
                    hasStartedBefore: ctr.running
                )
                if ctr.running {
                    emitted.append(ResourceEvent(containerID: ctr.id, timestamp: startAt, kind: .started))
                    state.lastStartEventAt = startAt
                }
                lifecycle[ctr.id] = state
            }
        }

        // Clean up deleted containers.
        for knownID in Array(lifecycle.keys) where !currentIDs.contains(knownID) {
            emitted.append(contentsOf: closeEpisodes(for: knownID))
            lifecycle.removeValue(forKey: knownID)
            counters.removeValue(forKey: knownID)
        }

        return emitted
    }

    /// Records a best-effort exit code delivered by `XPCExitWaiter`.
    /// If the container list already recorded an uncoded exit within `exitDedupeWindowSeconds`, reuses that event's
    /// timestamp so SQLite replaces it in place with the exit code; otherwise records a fresh `.exited` event
    /// alongside any finalized CPU/memory episodes. Ignores late exits for containers already removed from `lifecycle`.
    public mutating func recordExit(containerID: String, exitCode: Int32?, exitedAt: Date) -> [ResourceEvent] {
        if seededInitialList && lifecycle[containerID] == nil {
            return []
        }
        var prev = lifecycle[containerID] ?? ContainerLifecycle(
            running: true,
            startedDate: nil,
            hasStartedBefore: true
        )

        // If container list already recorded an uncoded exit moments ago, upgrade it in place at the same timestamp.
        if let pendingAt = prev.pendingUncodedExitAt,
           abs(exitedAt.timeIntervalSince(pendingAt)) <= Self.exitDedupeWindowSeconds,
           let exitCode {
            prev.pendingUncodedExitAt = nil
            prev.running = false
            prev.lastExitEventAt = pendingAt
            lifecycle[containerID] = prev
            return [ResourceEvent(containerID: containerID, timestamp: pendingAt, kind: .exited, exitCode: exitCode)]
        }

        // Ignore duplicate exit deliveries for the same stop.
        if !prev.running, let lastExit = prev.lastExitEventAt,
           abs(exitedAt.timeIntervalSince(lastExit)) <= Self.exitDedupeWindowSeconds {
            return []
        }

        prev.running = false
        prev.lastExitEventAt = exitedAt
        prev.pendingUncodedExitAt = exitCode == nil ? exitedAt : nil
        lifecycle[containerID] = prev
        let closedEpisodes = closeEpisodes(for: containerID)
        counters.removeValue(forKey: containerID)
        return closedEpisodes + [ResourceEvent(containerID: containerID, timestamp: exitedAt, kind: .exited, exitCode: exitCode)]
    }

    /// Processes one stats batch (one every 10 s) alongside container/node resource limits.
    /// Emits counter-reset restarts, memory-at-limit episodes, and sustained CPU spike episodes.
    public mutating func ingestStats(
        _ rows: [ContainerStats],
        cpuCoresByID: [String: Int],
        memoryLimitByID: [String: UInt64],
        at now: Date
    ) -> [ResourceEvent] {
        var emitted: [ResourceEvent] = []

        for stat in rows {
            let id = stat.id

            // 1) Detect cumulative counter resets (container restarted between polls).
            if let prevCounter = counters[id] {
                let dt = now.timeIntervalSince(prevCounter.timestamp)
                let cpuReset = prevCounter.cpuUsageUsec.flatMap { p in stat.cpuUsageUsec.map { $0 < p } } ?? false
                let rxReset = prevCounter.netRxBytes.flatMap { p in stat.networkRxBytes.map { $0 < p } } ?? false
                let txReset = prevCounter.netTxBytes.flatMap { p in stat.networkTxBytes.map { $0 < p } } ?? false

                if dt > Self.maxContinuousSampleGapSeconds {
                    emitted.append(contentsOf: closeEpisodes(for: id))
                } else if cpuReset || rxReset || txReset {
                    var state = lifecycle[id] ?? ContainerLifecycle(running: true, startedDate: nil, hasStartedBefore: true)
                    if !isDuplicateStart(prev: state, at: now) {
                        emitted.append(ResourceEvent(containerID: id, timestamp: now, kind: .restarted))
                        state.lastStartEventAt = now
                        state.hasStartedBefore = true
                        state.running = true
                        lifecycle[id] = state
                    }
                    emitted.append(contentsOf: closeEpisodes(for: id))
                }
            }
            counters[id] = CounterSnapshot(
                timestamp: now,
                cpuUsageUsec: stat.cpuUsageUsec,
                netRxBytes: stat.networkRxBytes,
                netTxBytes: stat.networkTxBytes
            )

            // 2) Memory at limit episode (>= 95% of limit; clears below 90%).
            // Ignore zero/unknown limits in stats so we fall back to the configured limit when available.
            let statLimit = stat.memoryLimitBytes.flatMap { $0 > 0 ? $0 : nil }
            let cfgLimit = memoryLimitByID[id].flatMap { $0 > 0 ? $0 : nil }
            if let mem = stat.memoryUsageBytes, let limit = statLimit ?? cfgLimit, limit > 0 {
                let pct = (Double(mem) / Double(limit)) * 100.0
                if var ep = memoryEpisodes[id] {
                    if now.timeIntervalSince(ep.lastSeen) > Self.maxContinuousSampleGapSeconds {
                        emitted.append(makeMemoryEvent(id: id, episode: ep))
                        memoryEpisodes.removeValue(forKey: id)
                    } else if pct < Self.memoryAtLimitClearPercent {
                        ep.lastSeen = now
                        emitted.append(makeMemoryEvent(id: id, episode: ep))
                        memoryEpisodes.removeValue(forKey: id)
                    } else {
                        ep.lastSeen = now
                        ep.peakBytes = max(ep.peakBytes, mem)
                        memoryEpisodes[id] = ep
                        emitted.append(makeMemoryEvent(id: id, episode: ep))
                    }
                }
                if memoryEpisodes[id] == nil && pct >= Self.memoryAtLimitThresholdPercent {
                    let ep = MemoryEpisode(start: now, lastSeen: now, peakBytes: mem)
                    memoryEpisodes[id] = ep
                    emitted.append(makeMemoryEvent(id: id, episode: ep))
                }
            }

            // 3) CPU spike episode (normalized CPU >= 90% sustained >= 30 s; clears below 80%).
            if let rawCPU = stat.cpuPercent, rawCPU.isFinite {
                let cores = max(1, cpuCoresByID[id] ?? 1)
                let normalized = rawCPU / Double(cores)
                let normalizedBP = Int64((normalized * 100.0).rounded())

                if var ep = cpuEpisodes[id] {
                    if now.timeIntervalSince(ep.lastSeen) > Self.maxContinuousSampleGapSeconds {
                        if ep.emitted {
                            emitted.append(makeCPUEvent(id: id, episode: ep))
                        }
                        cpuEpisodes.removeValue(forKey: id)
                    } else if !ep.emitted {
                        if normalized >= Self.cpuSpikeThresholdPercent {
                            ep.lastSeen = now
                            ep.peakNormalizedBP = max(ep.peakNormalizedBP, normalizedBP)
                            if now.timeIntervalSince(ep.start) >= Self.cpuSpikeMinDurationSeconds {
                                ep.emitted = true
                                emitted.append(makeCPUEvent(id: id, episode: ep))
                            }
                            cpuEpisodes[id] = ep
                        } else {
                            // Dropped below 90% before reaching 30 s: discard without emitting.
                            cpuEpisodes.removeValue(forKey: id)
                        }
                    } else {
                        // Already emitted: stay active until normalized CPU drops below 80% hysteresis floor.
                        if normalized < Self.cpuSpikeClearPercent {
                            ep.lastSeen = now
                            emitted.append(makeCPUEvent(id: id, episode: ep))
                            cpuEpisodes.removeValue(forKey: id)
                        } else {
                            ep.lastSeen = now
                            ep.peakNormalizedBP = max(ep.peakNormalizedBP, normalizedBP)
                            cpuEpisodes[id] = ep
                            emitted.append(makeCPUEvent(id: id, episode: ep))
                        }
                    }
                }

                if cpuEpisodes[id] == nil && normalized >= Self.cpuSpikeThresholdPercent {
                    cpuEpisodes[id] = CPUEpisode(
                        start: now,
                        lastSeen: now,
                        peakNormalizedBP: normalizedBP,
                        emitted: false
                    )
                }
            }
        }

        return emitted
    }

    /// Resets transient episode & counter state (for example, when the engine stops).
    public mutating func reset() {
        seededInitialList = false
        lifecycle.removeAll(keepingCapacity: false)
        counters.removeAll(keepingCapacity: false)
        memoryEpisodes.removeAll(keepingCapacity: false)
        cpuEpisodes.removeAll(keepingCapacity: false)
    }

    // MARK: - Private Helpers

    private func isDuplicateStart(prev: ContainerLifecycle, at time: Date) -> Bool {
        guard let last = prev.lastStartEventAt else { return false }
        return abs(time.timeIntervalSince(last)) <= Self.restartDedupeWindowSeconds
    }

    private mutating func closeEpisodes(for id: String) -> [ResourceEvent] {
        var out: [ResourceEvent] = []
        if let memEp = memoryEpisodes.removeValue(forKey: id) {
            out.append(makeMemoryEvent(id: id, episode: memEp))
        }
        if let cpuEp = cpuEpisodes.removeValue(forKey: id), cpuEp.emitted {
            out.append(makeCPUEvent(id: id, episode: cpuEp))
        }
        return out
    }

    private func makeMemoryEvent(id: String, episode: MemoryEpisode) -> ResourceEvent {
        let dur = max(0, Int(episode.lastSeen.timeIntervalSince(episode.start).rounded()))
        return ResourceEvent(
            containerID: id,
            timestamp: episode.start,
            kind: .memoryAtLimit,
            durationSeconds: dur,
            peakValue: episode.peakBytes > UInt64(Int64.max) ? Int64.max : Int64(episode.peakBytes)
        )
    }

    private func makeCPUEvent(id: String, episode: CPUEpisode) -> ResourceEvent {
        let dur = max(0, Int(episode.lastSeen.timeIntervalSince(episode.start).rounded()))
        return ResourceEvent(
            containerID: id,
            timestamp: episode.start,
            kind: .cpuSpike,
            durationSeconds: dur,
            peakValue: episode.peakNormalizedBP
        )
    }
}
