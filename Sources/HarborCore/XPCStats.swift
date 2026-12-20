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
    /// Prevents noisy spikes when the 10 s background loop and the ~1.5 s Live loop overlap within milliseconds.
    public static let defaultMinInterval: TimeInterval = 0.25

    /// Derives fractional core utilization (`1.0` = 100% = 1 fully busy core) from two cumulative microsecond readings.
    /// Returns `nil` when the interval is non-positive or exceeds `maxInterval`, and `0` on counter reset (container restart).
    public static func cpuUtilization(
        earlierUsec: UInt64,
        laterUsec: UInt64,
        interval: TimeInterval,
        maxInterval: TimeInterval = 120
    ) -> Double? {
        guard interval > 0, interval <= maxInterval else { return nil }
        guard laterUsec >= earlierUsec else { return 0 }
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

    /// Removes stale baselines for stopped or deleted containers.
    public mutating func prune(olderThan cutoff: Date) {
        baselines = baselines.filter { $0.value.timestamp >= cutoff }
    }

    /// Clears all stored baselines (for example, after an engine restart).
    public mutating func reset() {
        baselines.removeAll(keepingCapacity: false)
    }
}

/// Wraps the primary XPC `StatsSource` with a minimal fallback to `CLIStatsSource` when the XPC service
/// is unreachable or a reply cannot be decoded. Logs the fallback once.
public final class FallbackStatsSource: StatsSource, @unchecked Sendable {
    private let primary: any StatsSource
    private let fallback: @Sendable () -> any StatsSource
    private let onFallback: @Sendable (String) -> Void
    private let onPrimaryReset: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var latchedFallback = false
    private var didLogFallback = false

    public init(
        primary: any StatsSource,
        fallback: @escaping @Sendable () -> any StatsSource,
        onPrimaryReset: (@Sendable () -> Void)? = nil,
        onFallback: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
    ) {
        self.primary = primary
        self.fallback = fallback
        self.onPrimaryReset = onPrimaryReset
        self.onFallback = onFallback
    }

    public var isUsingFallback: Bool {
        lock.lock()
        defer { lock.unlock() }
        return latchedFallback
    }

    public func readStats(ids: [String]) async throws -> [ContainerStats] {
        guard !ids.isEmpty else { return [] }

        if isUsingFallback {
            return try await fallback().readStats(ids: ids)
        }

        do {
            return try await primary.readStats(ids: ids)
        } catch {
            if Task.isCancelled { throw error }
            latchAndLogFallback("Harbor stats: falling back to CLI source (\(error.localizedDescription)).")
            return try await fallback().readStats(ids: ids)
        }
    }

    /// Clears a latched fallback and resets the primary transport (e.g. after the Apple Container engine restarts).
    public func reset() {
        lock.lock()
        latchedFallback = false
        lock.unlock()
        onPrimaryReset?()
    }

    private func latchAndLogFallback(_ message: String) {
        let shouldLog: Bool
        lock.lock()
        latchedFallback = true
        shouldLog = !didLogFallback
        didLogFallback = true
        lock.unlock()
        if shouldLog { onFallback(message) }
    }
}
