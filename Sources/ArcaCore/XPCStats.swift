import Foundation

/// Errors raised by the direct Apple Container XPC stats client; any of these triggers automatic fallback to `CLIStatsSource`.
public enum XPCStatsError: Error, LocalizedError, Equatable, Sendable {
    case serviceUnavailable(String)
    case timeout(String)
    case serverError(String)
    case unknownShape(String)

    public var errorDescription: String? {
        switch self {
        case .serviceUnavailable(let detail): "XPC apiserver unavailable: \(detail)"
        case .timeout(let id): "Timed out waiting for XPC stats reply for \(id)"
        case .serverError(let detail): "XPC apiserver returned an error: \(detail)"
        case .unknownShape(let detail): "Unrecognized XPC stats reply shape: \(detail)"
        }
    }

    /// Whether this error indicates a transport- or schema-level failure that should latch CLI fallback
    /// until the retry cooldown expires (never true for per-container `.serverError`; `.timeout` latches only after
    /// `FallbackStatsSource.timeoutLatchThreshold` consecutive all-timeout reads).
    public var shouldLatchFallback: Bool {
        switch self {
        case .serviceUnavailable, .unknownShape: true
        case .timeout, .serverError: false
        }
    }
}

/// Apple Container `com.apple.container.apiserver` XPC wire format and pure reply decoder.
public enum XPCStatsProtocol {
    public static let machServiceName = "com.apple.container.apiserver"
    public static let routeKey = "com.apple.container.xpc.route"
    public static let routeValue = "containerStats"
    public static let idKey = "id"
    public static let statisticsKey = "statistics"
    public static let errorKey = "com.apple.container.xpc.error"

    /// Decodes the JSON payload stored under the XPC reply's `statistics` data key (`ContainerResource.ContainerStats`).
    /// Rejects non-objects, missing/mismatched `id`, and replies lacking any recognized metric key so undecodable replies trigger CLI fallback.
    public static func decodeStatistics(_ data: Data, expectedID: String? = nil) throws -> ContainerStats {
        guard !data.isEmpty else {
            throw XPCStatsError.unknownShape("empty statistics payload")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw XPCStatsError.unknownShape("statistics payload is not a JSON object")
        }
        guard let rawID = object["id"] as? String, !rawID.isEmpty else {
            throw XPCStatsError.unknownShape("missing string id")
        }
        if let expectedID, rawID != expectedID {
            throw XPCStatsError.unknownShape("reply id \(rawID) did not match requested \(expectedID)")
        }

        let stats: ContainerStats
        do {
            stats = try JSONDecoder().decode(ContainerStats.self, from: data)
        } catch {
            throw XPCStatsError.unknownShape("JSON decoding failed: \(error.localizedDescription)")
        }

        let hasKnownMetric = stats.cpuUsageUsec != nil
            || stats.memoryUsageBytes != nil
            || stats.memoryLimitBytes != nil
            || stats.networkRxBytes != nil
            || stats.networkTxBytes != nil
            || stats.blockReadBytes != nil
            || stats.blockWriteBytes != nil
            || stats.numProcesses != nil
            || stats.cpuUtilization != nil
        guard hasKnownMetric else {
            throw XPCStatsError.unknownShape("statistics object contained no recognized metric keys")
        }
        return stats
    }
}

/// Computes `cpuUtilization` (1.0 = 100% = 1 core) from consecutive cumulative `cpuUsageUsec` counter readings.
public struct XPCStatsDeltaTracker: Equatable, Sendable {
    public struct Baseline: Equatable, Sendable {
        public var cpuUsageUsec: UInt64
        public var timestamp: Date
        public var lastCPUUtilization: Double?

        public init(cpuUsageUsec: UInt64, timestamp: Date, lastCPUUtilization: Double? = nil) {
            self.cpuUsageUsec = cpuUsageUsec
            self.timestamp = timestamp
            self.lastCPUUtilization = lastCPUUtilization
        }
    }

    public private(set) var baselines: [String: Baseline] = [:]

    public init() {}

    /// Minimum interval between consecutive samples before updating the CPU delta baseline.
    /// Prevents noisy spikes when the 1 s history loop and the ~1.5 s Live loop overlap within milliseconds.
    public static let defaultMinInterval: TimeInterval = 0.25

    /// Derives fractional core utilization (`1.0` = 100% = 1 fully busy core) from two cumulative microsecond readings.
    /// Returns `nil` when the interval is non-positive or exceeds `maxInterval`, and on a counter reset (container restart),
    /// because the CPU used across a restart is unknown; the reading becomes the new baseline, so the next tick has a value again.
    public static func cpuUtilization(
        earlierUsec: UInt64,
        laterUsec: UInt64,
        interval: TimeInterval,
        maxInterval: TimeInterval = 120
    ) -> Double? {
        guard interval > 0, interval <= maxInterval else { return nil }
        guard laterUsec >= earlierUsec else { return nil }
        let deltaUsec = Double(laterUsec - earlierUsec)
        let elapsedUsec = interval * 1_000_000.0
        guard elapsedUsec > 0 else { return nil }
        return deltaUsec / elapsedUsec
    }

    /// Populates `cpuUtilization` on `raw` from the delta since this container's previous reading, then updates the stored baseline.
    public mutating func apply(
        to raw: ContainerStats,
        at timestamp: Date,
        minInterval: TimeInterval = defaultMinInterval,
        maxInterval: TimeInterval = 120
    ) -> ContainerStats {
        var result = raw
        if let currUsec = raw.cpuUsageUsec {
            if let prev = baselines[raw.id] {
                let dt = timestamp.timeIntervalSince(prev.timestamp)
                if dt >= 0 && dt < minInterval {
                    if result.cpuUtilization == nil {
                        result.cpuUtilization = prev.lastCPUUtilization
                    }
                    return result
                }
                if result.cpuUtilization == nil {
                    result.cpuUtilization = Self.cpuUtilization(
                        earlierUsec: prev.cpuUsageUsec,
                        laterUsec: currUsec,
                        interval: dt,
                        maxInterval: maxInterval
                    )
                }
            }
            baselines[raw.id] = Baseline(
                cpuUsageUsec: currUsec,
                timestamp: timestamp,
                lastCPUUtilization: result.cpuUtilization
            )
        }
        prune(olderThan: timestamp.addingTimeInterval(-3_600))
        return result
    }

    /// Seeds a baseline for `id` (e.g. giving `.live` a read-only copy of `.history`'s latest baseline).
    public mutating func seedBaseline(for id: String, baseline: Baseline) {
        baselines[id] = baseline
    }

    /// Every consumer but `.history` may borrow `.history`'s baseline (`adoptNewer`).
    public static func borrowing(_ consumer: StatsConsumer) -> Bool { consumer != .history }

    /// A consumer whose own baseline is this old has paused (Live closed, a recording ended or its reads failed):
    /// Live reads every ~1.5 s and recordings at most every 9 s while they run.
    public static let pausedAfter: TimeInterval = 12

    /// Takes `baseline` for `id` when there is none yet, or when the one kept is from a pause (older than
    /// `pausedAfter` at `now`) and `baseline` is newer, so the first delta after a pause covers only the time since
    /// `.history`'s last reading. A consumer that is reading on its own keeps its baseline: taking a newer one mid-stream would leave
    /// the time between its own last reading and the borrowed one out of every value it reports.
    public mutating func adoptNewer(_ baseline: Baseline?, for id: String, now: Date) {
        guard let baseline else { return }
        if let own = baselines[id],
           own.timestamp >= baseline.timestamp || now.timeIntervalSince(own.timestamp) < Self.pausedAfter { return }
        baselines[id] = baseline
    }

    /// Removes stale baselines for stopped or deleted containers.
    public mutating func prune(olderThan cutoff: Date) {
        baselines = baselines.filter { $0.value.timestamp >= cutoff }
    }
}

/// Wraps the primary XPC `StatsSource` with a minimal fallback to `CLIStatsSource` when the XPC service
/// is unreachable or a reply cannot be decoded. Logs the fallback once and retries XPC after `retryInterval` (~5 min).
public final class FallbackStatsSource: StatsSource, @unchecked Sendable {
    public static let defaultRetryInterval: TimeInterval = 300
    /// Consecutive reads in which every requested ID timed out before fallback latches. The apiserver sends no reply at
    /// all for a route it does not know, so a renamed or removed `containerStats` route shows up only as timeouts.
    public static let timeoutLatchThreshold = 3

    private let primary: any StatsSource
    private let fallback: @Sendable () -> any StatsSource
    private let onFallback: @Sendable (String) -> Void
    private let onPrimaryReset: (@Sendable () -> Void)?
    private let retryInterval: TimeInterval
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var latchedFallbackAt: Date? = nil
    private var didLogFallback = false
    private var consecutiveTimeouts = 0

    public init(
        primary: any StatsSource,
        fallback: @escaping @Sendable () -> any StatsSource,
        retryInterval: TimeInterval = FallbackStatsSource.defaultRetryInterval,
        now: @escaping @Sendable () -> Date = { Date() },
        onPrimaryReset: (@Sendable () -> Void)? = nil,
        onFallback: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
    ) {
        self.primary = primary
        self.fallback = fallback
        self.retryInterval = max(1, retryInterval)
        self.now = now
        self.onPrimaryReset = onPrimaryReset
        self.onFallback = onFallback
    }

    public var isUsingFallback: Bool {
        let currentTime = now()
        lock.lock()
        defer { lock.unlock() }
        guard let latchedAt = latchedFallbackAt else { return false }
        return currentTime.timeIntervalSince(latchedAt) < retryInterval
    }

    public func readStats(ids: [String], consumer: StatsConsumer = .history) async throws -> [ContainerStats] {
        guard !ids.isEmpty else { return [] }

        let currentTime = now()
        let shouldUseFallbackNow: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard let latchedAt = latchedFallbackAt else { return false }
            if currentTime.timeIntervalSince(latchedAt) >= retryInterval {
                // Retry cooldown expired: un-latch and probe XPC again.
                latchedFallbackAt = nil
                return false
            }
            return true
        }()

        if shouldUseFallbackNow {
            return try await fallback().readStats(ids: ids, consumer: consumer)
        }

        do {
            let rows = try await primary.readStats(ids: ids, consumer: consumer)
            clearTimeoutCount()
            return rows
        } catch {
            if Task.isCancelled { throw error }
            let xpcError = error as? XPCStatsError
            if case .serverError = xpcError {
                // Per-ID server error (e.g. container stopped/not found) is not an XPC transport failure.
                throw error
            }
            var shouldLatch = xpcError?.shouldLatchFallback ?? true
            if case .timeout = xpcError, countTimeoutReachesThreshold() {
                shouldLatch = true
            }
            recordFallback(latch: shouldLatch, at: now(), message: "Arca stats: falling back to CLI source (\(error.localizedDescription)).")
            return try await fallback().readStats(ids: ids, consumer: consumer)
        }
    }

    /// Clears a latched fallback and resets the primary transport (e.g. after the Apple Container engine restarts).
    public func reset() {
        lock.lock()
        latchedFallbackAt = nil
        consecutiveTimeouts = 0
        lock.unlock()
        onPrimaryReset?()
    }

    private func clearTimeoutCount() {
        lock.lock()
        consecutiveTimeouts = 0
        lock.unlock()
    }

    /// Counts one all-timeout read; returns true (and restarts the count) once `timeoutLatchThreshold` is reached.
    private func countTimeoutReachesThreshold() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        consecutiveTimeouts += 1
        guard consecutiveTimeouts >= Self.timeoutLatchThreshold else { return false }
        consecutiveTimeouts = 0
        return true
    }

    private func recordFallback(latch: Bool, at timestamp: Date, message: String) {
        let shouldLog: Bool
        lock.lock()
        if latch { latchedFallbackAt = timestamp }
        shouldLog = !didLogFallback
        didLogFallback = true
        lock.unlock()
        if shouldLog { onFallback(message) }
    }
}
