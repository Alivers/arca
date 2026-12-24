import Foundation

/// Configurable resource alert rules persisted in `UserDefaults`.
public struct ResourceAlertSettings: Equatable, Codable, Sendable {
    public var masterEnabled: Bool
    public var cpuEnabled: Bool
    public var memoryEnabled: Bool
    public var restartLoopEnabled: Bool
    public var nonZeroExitEnabled: Bool
    /// Normalized CPU threshold in percent of configured CPUs (default 90%).
    public var cpuThresholdPercent: Int
    /// Sustained duration in seconds before CPU alert fires (default 300 s = 5 min).
    public var cpuDurationSeconds: Int
    /// Memory usage threshold in percent of configured memory limit (default 90%).
    public var memoryThresholdPercent: Int
    /// Sustained duration in seconds before Memory alert fires (default 300 s = 5 min).
    public var memoryDurationSeconds: Int

    public static let cpuThresholdChoices: [Int] = [70, 80, 90, 95]
    public static let memoryThresholdChoices: [Int] = [75, 80, 85, 90, 95]
    public static let durationChoicesSeconds: [Int] = [60, 120, 300, 600, 900]

    public static let hysteresisMarginPercent: Double = 10.0
    public static let cooldownSeconds: TimeInterval = 1_800 // 30 minutes
    public static let restartLoopCount: Int = 3
    public static let restartLoopWindowSeconds: TimeInterval = 600 // 10 minutes
    public static let arcaStopGraceSeconds: TimeInterval = 120

    public init(
        masterEnabled: Bool = true,
        cpuEnabled: Bool = true,
        memoryEnabled: Bool = true,
        restartLoopEnabled: Bool = true,
        nonZeroExitEnabled: Bool = true,
        cpuThresholdPercent: Int = 90,
        cpuDurationSeconds: Int = 300,
        memoryThresholdPercent: Int = 90,
        memoryDurationSeconds: Int = 300
    ) {
        self.masterEnabled = masterEnabled
        self.cpuEnabled = cpuEnabled
        self.memoryEnabled = memoryEnabled
        self.restartLoopEnabled = restartLoopEnabled
        self.nonZeroExitEnabled = nonZeroExitEnabled
        self.cpuThresholdPercent = min(100, max(50, cpuThresholdPercent))
        self.cpuDurationSeconds = max(10, cpuDurationSeconds)
        self.memoryThresholdPercent = min(100, max(50, memoryThresholdPercent))
        self.memoryDurationSeconds = max(10, memoryDurationSeconds)
    }

    public static func durationLabel(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        return mins == 1 ? "1 min" : "\(mins) min"
    }
}

/// Which resource alert rule fired.
public enum ResourceAlertRule: String, CaseIterable, Codable, Hashable, Sendable {
    case cpuHigh
    case memoryHigh
    case restartLoop
    case nonZeroExit

    public var label: String {
        switch self {
        case .cpuHigh: "CPU high"
        case .memoryHigh: "Memory high"
        case .restartLoop: "Restart loop"
        case .nonZeroExit: "Non-zero exit"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .cpuHigh: "cpu"
        case .memoryHigh: "memorychip"
        case .restartLoop: "arrow.clockwise.circle"
        case .nonZeroExit: "exclamationmark.triangle"
        }
    }
}

/// An active resource alert surfaced in macOS notifications, the menu bar extra, and the header issues menu.
public struct ResourceAlert: Identifiable, Equatable, Hashable, Sendable {
    public var containerID: String
    public var containerName: String
    public var rule: ResourceAlertRule
    public var triggeredAt: Date
    public var title: String
    public var detail: String

    public var id: String { "\(containerID)|\(rule.rawValue)" }
    public var sfSymbol: String { rule.sfSymbol }

    public init(
        containerID: String,
        containerName: String,
        rule: ResourceAlertRule,
        triggeredAt: Date,
        title: String,
        detail: String
    ) {
        self.containerID = containerID
        self.containerName = containerName
        self.rule = rule
        self.triggeredAt = triggeredAt
        self.title = title
        self.detail = detail
    }
}

/// Output of one alert-engine evaluation pass.
public struct ResourceAlertEvaluation: Equatable, Sendable {
    /// Currently active alerts (sorted newest first).
    public var activeAlerts: [ResourceAlert]
    /// Alerts that became newly notifiable on this pass (respecting the 30-minute per-rule cooldown).
    public var newlyNotifiable: [ResourceAlert]

    public init(activeAlerts: [ResourceAlert] = [], newlyNotifiable: [ResourceAlert] = []) {
        self.activeAlerts = activeAlerts
        self.newlyNotifiable = newlyNotifiable
    }
}

/// Pure, cross-platform resource alert engine evaluated alongside `ResourceEventDetector` on a stats batch every 10 s
/// batches and container list refreshes (zero extra polling).
public struct ResourceAlertEngine: Sendable {
    private struct AlertKey: Hashable {
        let containerID: String
        let rule: ResourceAlertRule
    }

    private struct BreachState {
        var since: Date
        var lastSeen: Date
    }

    private var cpuBreach: [String: BreachState] = [:]
    private var memoryBreach: [String: BreachState] = [:]
    private var recentStarts: [String: [Date]] = [:]
    private var arcaIssuedStops: [String: Date] = [:]
    private var arcaIssuedStarts: [String: Date] = [:]
    private var activeByKey: [AlertKey: ResourceAlert] = [:]
    private var lastNotifiedAt: [AlertKey: Date] = [:]

    public init() {}

    /// Current active alerts sorted newest first.
    public var activeAlerts: [ResourceAlert] {
        sortedActiveAlerts()
    }

    /// Marks a container stop/kill/delete initiated by Arca itself so its resulting non-zero exit does not alert.
    public mutating func markArcaIssuedStop(containerID: String, at now: Date = Date()) {
        arcaIssuedStops[containerID] = now
    }

    /// Marks several containers (e.g. during `stopEngine` / `restartEngine`) as stopped by Arca.
    public mutating func markArcaIssuedStops(containerIDs: [String], at now: Date = Date()) {
        for id in containerIDs {
            arcaIssuedStops[id] = now
        }
    }

    /// Marks a container start/restart initiated by Arca itself so it does not count towards a restart loop.
    /// Apple Container has no restart policy, so a loop means something outside Arca keeps starting the container;
    /// the user pressing Start or Restart a few times is not one.
    public mutating func markArcaIssuedStart(containerID: String, at now: Date = Date()) {
        arcaIssuedStarts[containerID] = now
    }

    /// Evaluates lifecycle events (starts, restarts, exits) and updates active/notifiable alerts.
    /// `requestedStops` are the containers whose exit in `events` the engine was asked for, by Arca or any other
    /// program (`BootLog.isRequestedStop`), which is no failure whatever the exit code.
    public mutating func evaluateEvents(
        _ events: [ResourceEvent],
        containers: [ContainerRow],
        settings: ResourceAlertSettings,
        requestedStops: Set<String> = [],
        at now: Date
    ) -> ResourceAlertEvaluation {
        let byID = Dictionary(uniqueKeysWithValues: containers.map { ($0.id, $0) })
        let existingIDs = Set(byID.keys)
        pruneMissingContainers(existingIDs: existingIDs, at: now)

        // Clear sustained/exit alerts for containers whose runtime state resolved them.
        for ctr in containers {
            if ctr.running {
                let exitKey = AlertKey(containerID: ctr.id, rule: .nonZeroExit)
                if let existingExit = activeByKey[exitKey] {
                    // Only clear a non-zero exit alert if the container actually started AFTER the exit
                    // (or, if startedDate is unknown, after the stale-poll window has passed).
                    let restartedAfterExit: Bool = if let started = ctr.details?.started {
                        started > existingExit.triggeredAt
                    } else {
                        now.timeIntervalSince(existingExit.triggeredAt) > ResourceEventDetector.exitDedupeWindowSeconds
                    }
                    if restartedAfterExit {
                        activeByKey.removeValue(forKey: exitKey)
                    }
                }
            } else {
                cpuBreach.removeValue(forKey: ctr.id)
                memoryBreach.removeValue(forKey: ctr.id)
                activeByKey.removeValue(forKey: AlertKey(containerID: ctr.id, rule: .cpuHigh))
                activeByKey.removeValue(forKey: AlertKey(containerID: ctr.id, rule: .memoryHigh))
            }
        }

        // Always record start timestamps for existing containers even if temporarily toggled off, pruned to 10-minute window.
        let windowCutoff = now.addingTimeInterval(-ResourceAlertSettings.restartLoopWindowSeconds)
        for event in events where existingIDs.contains(event.containerID) {
            switch event.kind {
            case .started, .restarted:
                let issuedByArca = arcaIssuedStarts[event.containerID].map {
                    abs(event.timestamp.timeIntervalSince($0)) <= ResourceAlertSettings.arcaStopGraceSeconds
                } ?? false
                if !issuedByArca {
                    var list = recentStarts[event.containerID] ?? []
                    list.append(event.timestamp)
                    list.removeAll { $0 < windowCutoff }
                    recentStarts[event.containerID] = list
                }
                // Container started again, so any old non-zero exit alert clears.
                activeByKey.removeValue(forKey: AlertKey(containerID: event.containerID, rule: .nonZeroExit))
            case .exited:
                cpuBreach.removeValue(forKey: event.containerID)
                memoryBreach.removeValue(forKey: event.containerID)
                activeByKey.removeValue(forKey: AlertKey(containerID: event.containerID, rule: .cpuHigh))
                activeByKey.removeValue(forKey: AlertKey(containerID: event.containerID, rule: .memoryHigh))
            case .memoryAtLimit, .cpuSpike:
                break
            }
        }

        // Prune expired start windows and clear resolved restart-loop alerts.
        for id in Array(recentStarts.keys) {
            let trimmed = (recentStarts[id] ?? []).filter { $0 >= windowCutoff }
            if trimmed.isEmpty {
                recentStarts.removeValue(forKey: id)
            } else {
                recentStarts[id] = trimmed
            }
            if trimmed.count < ResourceAlertSettings.restartLoopCount {
                activeByKey.removeValue(forKey: AlertKey(containerID: id, rule: .restartLoop))
            }
        }

        // Prune expired Arca-stop markers.
        arcaIssuedStops = arcaIssuedStops.filter {
            now.timeIntervalSince($0.value) <= ResourceAlertSettings.arcaStopGraceSeconds
        }
        arcaIssuedStarts = arcaIssuedStarts.filter {
            now.timeIntervalSince($0.value) <= ResourceAlertSettings.arcaStopGraceSeconds
        }

        applyDisabledRules(settings: settings)
        guard settings.masterEnabled else {
            return ResourceAlertEvaluation(activeAlerts: [], newlyNotifiable: [])
        }

        var newlyNotifiable: [ResourceAlert] = []

        // Rule: Restart loop (>= 3 starts within 10 min).
        if settings.restartLoopEnabled {
            for (id, starts) in recentStarts where starts.count >= ResourceAlertSettings.restartLoopCount {
                let name = byID[id]?.name ?? id
                let alert = ResourceAlert(
                    containerID: id,
                    containerName: name,
                    rule: .restartLoop,
                    triggeredAt: starts.last ?? now,
                    title: "\(name): Restart loop",
                    detail: "\(starts.count) starts in 10 min"
                )
                if let notify = activate(alert, at: now) {
                    newlyNotifiable.append(notify)
                }
            }
        }

        // Rule: Non-zero exit (unexpected exit with code != 0, no stop asked for, container still exists).
        if settings.nonZeroExitEnabled {
            for event in events where event.kind == .exited && existingIDs.contains(event.containerID) {
                guard let code = event.exitCode, code != 0, !requestedStops.contains(event.containerID) else { continue }
                if let stoppedAt = arcaIssuedStops[event.containerID],
                   abs(event.timestamp.timeIntervalSince(stoppedAt)) <= ResourceAlertSettings.arcaStopGraceSeconds {
                    continue
                }
                let name = byID[event.containerID]?.name ?? event.containerID
                let alert = ResourceAlert(
                    containerID: event.containerID,
                    containerName: name,
                    rule: .nonZeroExit,
                    triggeredAt: event.timestamp,
                    title: "\(name): Exited with code \(code)",
                    detail: "Unexpected exit (code \(code))"
                )
                if let notify = activate(alert, at: now) {
                    newlyNotifiable.append(notify)
                }
            }
        }

        return ResourceAlertEvaluation(
            activeAlerts: sortedActiveAlerts(),
            newlyNotifiable: newlyNotifiable
        )
    }

    /// Evaluates one stats batch (one every 10 s) for sustained CPU high and Memory high alerts (with hysteresis and cooldown).
    public mutating func evaluateStats(
        _ rows: [ContainerStats],
        containers: [ContainerRow],
        cpuCoresByID: [String: Int],
        memoryLimitByID: [String: UInt64],
        settings: ResourceAlertSettings,
        at now: Date
    ) -> ResourceAlertEvaluation {
        let byID = Dictionary(uniqueKeysWithValues: containers.map { ($0.id, $0) })
        applyDisabledRules(settings: settings)
        guard settings.masterEnabled else {
            return ResourceAlertEvaluation(activeAlerts: [], newlyNotifiable: [])
        }

        let cpuThreshold = Double(settings.cpuThresholdPercent)
        let cpuClear = cpuThreshold - ResourceAlertSettings.hysteresisMarginPercent
        let cpuMinDuration = TimeInterval(settings.cpuDurationSeconds)

        let memThreshold = Double(settings.memoryThresholdPercent)
        let memClear = memThreshold - ResourceAlertSettings.hysteresisMarginPercent
        let memMinDuration = TimeInterval(settings.memoryDurationSeconds)

        var newlyNotifiable: [ResourceAlert] = []

        for stat in rows {
            let id = stat.id
            // Only evaluate container alerts for containers present in `containers` (skip cluster nodes / deleted IDs).
            guard let container = byID[id] else { continue }
            let name = container.name

            // Rule: CPU high (normalized CPU >= threshold for >= duration; clears at threshold - 10).
            if settings.cpuEnabled, let rawCPU = stat.cpuPercent, rawCPU.isFinite {
                let cores = max(1, cpuCoresByID[id] ?? 1)
                let normalized = rawCPU / Double(cores)
                let key = AlertKey(containerID: id, rule: .cpuHigh)

                if var breach = cpuBreach[id] {
                    if now.timeIntervalSince(breach.lastSeen) > ResourceEventDetector.maxContinuousSampleGapSeconds {
                        cpuBreach.removeValue(forKey: id)
                        activeByKey.removeValue(forKey: key)
                    } else if activeByKey[key] != nil {
                        if normalized < cpuClear {
                            cpuBreach.removeValue(forKey: id)
                            activeByKey.removeValue(forKey: key)
                        } else {
                            breach.lastSeen = now
                            cpuBreach[id] = breach
                            let dur = ResourceEvent.formatDuration(Int(now.timeIntervalSince(breach.since).rounded()))
                            activeByKey[key]?.detail = "\(Int(normalized.rounded()))% of \(cores) CPU for \(dur)"
                        }
                    } else if normalized >= cpuThreshold {
                        breach.lastSeen = now
                        cpuBreach[id] = breach
                        if now.timeIntervalSince(breach.since) >= cpuMinDuration {
                            let dur = ResourceEvent.formatDuration(Int(now.timeIntervalSince(breach.since).rounded()))
                            let alert = ResourceAlert(
                                containerID: id,
                                containerName: name,
                                rule: .cpuHigh,
                                triggeredAt: now,
                                title: "\(name): CPU high",
                                detail: "\(Int(normalized.rounded()))% of \(cores) CPU for \(dur)"
                            )
                            if let notify = activate(alert, at: now) {
                                newlyNotifiable.append(notify)
                            }
                        }
                    } else {
                        cpuBreach.removeValue(forKey: id)
                    }
                }

                if cpuBreach[id] == nil && normalized >= cpuThreshold {
                    cpuBreach[id] = BreachState(since: now, lastSeen: now)
                }
            }

            // Rule: Memory high (>= threshold of limit for >= duration; clears at threshold - 10).
            // Ignore zero limits reported in stats so configured container limits still apply.
            let statLimit = stat.memoryLimitBytes.flatMap { $0 > 0 ? $0 : nil }
            let cfgLimit = memoryLimitByID[id].flatMap { $0 > 0 ? $0 : nil }
            if settings.memoryEnabled, let mem = stat.memoryUsageBytes, let limit = statLimit ?? cfgLimit, limit > 0 {
                let pct = (Double(mem) / Double(limit)) * 100.0
                let key = AlertKey(containerID: id, rule: .memoryHigh)

                if var breach = memoryBreach[id] {
                    if now.timeIntervalSince(breach.lastSeen) > ResourceEventDetector.maxContinuousSampleGapSeconds {
                        memoryBreach.removeValue(forKey: id)
                        activeByKey.removeValue(forKey: key)
                    } else if activeByKey[key] != nil {
                        if pct < memClear {
                            memoryBreach.removeValue(forKey: id)
                            activeByKey.removeValue(forKey: key)
                        } else {
                            breach.lastSeen = now
                            memoryBreach[id] = breach
                            let dur = ResourceEvent.formatDuration(Int(now.timeIntervalSince(breach.since).rounded()))
                            activeByKey[key]?.detail = "\(StatsHistory.formatBytesCompact(Double(mem))) / \(StatsHistory.formatBytesCompact(Double(limit))) (\(Int(pct.rounded()))%) for \(dur)"
                        }
                    } else if pct >= memThreshold {
                        breach.lastSeen = now
                        memoryBreach[id] = breach
                        if now.timeIntervalSince(breach.since) >= memMinDuration {
                            let dur = ResourceEvent.formatDuration(Int(now.timeIntervalSince(breach.since).rounded()))
                            let alert = ResourceAlert(
                                containerID: id,
                                containerName: name,
                                rule: .memoryHigh,
                                triggeredAt: now,
                                title: "\(name): Memory high",
                                detail: "\(StatsHistory.formatBytesCompact(Double(mem))) / \(StatsHistory.formatBytesCompact(Double(limit))) (\(Int(pct.rounded()))%) for \(dur)"
                            )
                            if let notify = activate(alert, at: now) {
                                newlyNotifiable.append(notify)
                            }
                        }
                    } else {
                        memoryBreach.removeValue(forKey: id)
                    }
                }

                if memoryBreach[id] == nil && pct >= memThreshold {
                    memoryBreach[id] = BreachState(since: now, lastSeen: now)
                }
            }
        }

        // Clear stale CPU/memory breaches for containers that missed samples beyond the continuous gap threshold.
        for (id, breach) in cpuBreach where now.timeIntervalSince(breach.lastSeen) > ResourceEventDetector.maxContinuousSampleGapSeconds {
            cpuBreach.removeValue(forKey: id)
            activeByKey.removeValue(forKey: AlertKey(containerID: id, rule: .cpuHigh))
        }
        for (id, breach) in memoryBreach where now.timeIntervalSince(breach.lastSeen) > ResourceEventDetector.maxContinuousSampleGapSeconds {
            memoryBreach.removeValue(forKey: id)
            activeByKey.removeValue(forKey: AlertKey(containerID: id, rule: .memoryHigh))
        }

        // Also re-check restart-loop window expiration on stats ticks so resolved loops clear promptly.
        let windowCutoff = now.addingTimeInterval(-ResourceAlertSettings.restartLoopWindowSeconds)
        for id in Array(recentStarts.keys) {
            let trimmed = (recentStarts[id] ?? []).filter { $0 >= windowCutoff }
            if trimmed.isEmpty {
                recentStarts.removeValue(forKey: id)
            } else {
                recentStarts[id] = trimmed
            }
            if trimmed.count < ResourceAlertSettings.restartLoopCount {
                activeByKey.removeValue(forKey: AlertKey(containerID: id, rule: .restartLoop))
            }
        }

        return ResourceAlertEvaluation(
            activeAlerts: sortedActiveAlerts(),
            newlyNotifiable: newlyNotifiable
        )
    }

    /// Applies updated settings immediately (clearing any alerts for newly disabled rules).
    public mutating func applySettings(_ settings: ResourceAlertSettings) -> [ResourceAlert] {
        applyDisabledRules(settings: settings)
        return sortedActiveAlerts()
    }

    /// Clears all transient breaches and active alerts (e.g. when the engine stops).
    public mutating func reset() {
        cpuBreach.removeAll(keepingCapacity: false)
        memoryBreach.removeAll(keepingCapacity: false)
        recentStarts.removeAll(keepingCapacity: false)
        arcaIssuedStops.removeAll(keepingCapacity: false)
        arcaIssuedStarts.removeAll(keepingCapacity: false)
        activeByKey.removeAll(keepingCapacity: false)
    }

    // MARK: - Private Helpers

    private mutating func activate(_ alert: ResourceAlert, at now: Date) -> ResourceAlert? {
        let key = AlertKey(containerID: alert.containerID, rule: alert.rule)
        let wasActive = activeByKey[key] != nil
        activeByKey[key] = alert

        // Only consider notifying on transition to active (or a fresh non-zero exit).
        if wasActive && alert.rule != .nonZeroExit {
            return nil
        }

        if let lastSent = lastNotifiedAt[key],
           now.timeIntervalSince(lastSent) < ResourceAlertSettings.cooldownSeconds {
            return nil
        }
        lastNotifiedAt[key] = now
        return alert
    }

    private mutating func applyDisabledRules(settings: ResourceAlertSettings) {
        if !settings.masterEnabled {
            activeByKey.removeAll(keepingCapacity: true)
            cpuBreach.removeAll(keepingCapacity: true)
            memoryBreach.removeAll(keepingCapacity: true)
            return
        }
        if !settings.cpuEnabled {
            cpuBreach.removeAll(keepingCapacity: true)
            activeByKey = activeByKey.filter { $0.key.rule != .cpuHigh }
        }
        if !settings.memoryEnabled {
            memoryBreach.removeAll(keepingCapacity: true)
            activeByKey = activeByKey.filter { $0.key.rule != .memoryHigh }
        }
        if !settings.restartLoopEnabled {
            activeByKey = activeByKey.filter { $0.key.rule != .restartLoop }
        }
        if !settings.nonZeroExitEnabled {
            activeByKey = activeByKey.filter { $0.key.rule != .nonZeroExit }
        }
    }

    private mutating func pruneMissingContainers(existingIDs: Set<String>, at now: Date) {
        let staleKeys = activeByKey.keys.filter { !existingIDs.contains($0.containerID) }
        for key in staleKeys {
            activeByKey.removeValue(forKey: key)
        }
        cpuBreach = cpuBreach.filter { existingIDs.contains($0.key) }
        memoryBreach = memoryBreach.filter { existingIDs.contains($0.key) }
        let windowCutoff = now.addingTimeInterval(-ResourceAlertSettings.restartLoopWindowSeconds)
        recentStarts = recentStarts.filter { existingIDs.contains($0.key) && $0.value.contains(where: { $0 >= windowCutoff }) }
    }

    private func sortedActiveAlerts() -> [ResourceAlert] {
        activeByKey.values.sorted { lhs, rhs in
            if lhs.triggeredAt != rhs.triggeredAt { return lhs.triggeredAt > rhs.triggeredAt }
            return lhs.id < rhs.id
        }
    }
}
