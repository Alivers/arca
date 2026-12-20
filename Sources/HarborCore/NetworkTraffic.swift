import Foundation

/// Per-member traffic breakdown for a network in a selected time range.
public struct NetworkTrafficMember: Identifiable, Equatable, Sendable {
    public var containerID: String
    public var containerName: String
    public var running: Bool
    /// Number of networks this container is attached to (>= 1).
    public var networkCount: Int
    /// Estimated total bytes received during the selected time range.
    public var rxBytes: Double
    /// Estimated total bytes transmitted during the selected time range.
    public var txBytes: Double
    /// Most recent observed receive rate (bytes/s), if running and sampled.
    public var latestRxRate: Double?
    /// Most recent observed transmit rate (bytes/s), if running and sampled.
    public var latestTxRate: Double?

    public var id: String { containerID }
    public var totalBytes: Double { max(0, rxBytes) + max(0, txBytes) }
    public var isMultiNetwork: Bool { networkCount > 1 }

    /// Tooltip explaining Apple Container's per-container interface counter when attached to multiple networks.
    public var sharedNetworksLabel: String? {
        guard networkCount > 1 else { return nil }
        return "shared by \(networkCount) networks"
    }

    public var sharedNetworksTooltip: String? {
        guard networkCount > 1 else { return nil }
        return "Shared by \(networkCount) networks — Apple Container reports one combined interface counter per container, so full traffic is attributed to each network."
    }

    public func share(of networkTotalBytes: Double) -> Double {
        guard networkTotalBytes > 0, totalBytes > 0 else { return 0 }
        return min(1, max(0, totalBytes / networkTotalBytes))
    }

    public init(
        containerID: String,
        containerName: String,
        running: Bool,
        networkCount: Int = 1,
        rxBytes: Double = 0,
        txBytes: Double = 0,
        latestRxRate: Double? = nil,
        latestTxRate: Double? = nil
    ) {
        self.containerID = containerID
        self.containerName = containerName
        self.running = running
        self.networkCount = max(1, networkCount)
        self.rxBytes = max(0, rxBytes)
        self.txBytes = max(0, txBytes)
        self.latestRxRate = latestRxRate
        self.latestTxRate = latestTxRate
    }
}

/// Aggregated traffic series, live throughput, and sorted top talkers for one network.
public struct NetworkTrafficSummary: Equatable, Sendable {
    public var networkName: String
    public var series: StatsSeries
    public var liveRxRate: Double
    public var liveTxRate: Double
    public var totalRxBytes: Double
    public var totalTxBytes: Double
    public var topTalkers: [NetworkTrafficMember]

    public var totalBytes: Double { totalRxBytes + totalTxBytes }
    public var liveCombinedRate: Double { liveRxRate + liveTxRate }
    public var hasMultiNetworkMembers: Bool { topTalkers.contains(where: \.isMultiNetwork) }

    public init(
        networkName: String,
        series: StatsSeries,
        liveRxRate: Double = 0,
        liveTxRate: Double = 0,
        totalRxBytes: Double = 0,
        totalTxBytes: Double = 0,
        topTalkers: [NetworkTrafficMember] = []
    ) {
        self.networkName = networkName
        self.series = series
        self.liveRxRate = max(0, liveRxRate)
        self.liveTxRate = max(0, liveTxRate)
        self.totalRxBytes = max(0, totalRxBytes)
        self.totalTxBytes = max(0, totalTxBytes)
        self.topTalkers = topTalkers
    }

    public static func empty(networkName: String, range: StatsTimeRange, now: Date = Date()) -> NetworkTrafficSummary {
        NetworkTrafficSummary(networkName: networkName, series: .empty(range: range, now: now))
    }
}

/// Pure per-network traffic aggregation derived from existing container stats tiers (no extra tables or polling).
public enum NetworkTrafficAggregator {
    /// Minimum combined live rate (bytes/s) before Column 01's network header displays a rate chip (> 1 KB/s).
    public static let headerChipThresholdBytesPerSec: Double = 1_024

    /// Returns all containers configured on `networkName`, including stopped containers so history stays intact.
    public static func members(of networkName: String, in containers: [ContainerRow]) -> [ContainerRow] {
        containers.filter { ctr in
            let nets = ctr.details?.networks.map(\.name) ?? []
            if nets.isEmpty { return networkName == "default" }
            return nets.contains(networkName)
        }
    }

    /// Number of distinct networks configured on `container` (at least 1, defaulting to `default`).
    public static func networkCount(for container: ContainerRow) -> Int {
        let names = Set((container.details?.networks.map(\.name) ?? []).filter { !$0.isEmpty })
        return max(1, names.count)
    }

    /// Formats the compact Column 01 network header chip (`↓18K/s ↑4K/s`), or `nil` when combined rate is <= 1 KB/s.
    public static func headerRateChip(rxBytesPerSec: Double, txBytesPerSec: Double) -> String? {
        let rx = rxBytesPerSec.isFinite ? max(0, rxBytesPerSec) : 0
        let tx = txBytesPerSec.isFinite ? max(0, txBytesPerSec) : 0
        guard rx + tx > headerChipThresholdBytesPerSec else { return nil }
        return "↓\(compactRateToken(rx)) ↑\(compactRateToken(tx))"
    }

    /// Compact rate token for dense header chips (`0`, `420B/s`, `24K/s`, `1.4M/s`).
    public static func compactRateToken(_ bytesPerSec: Double) -> String {
        if !bytesPerSec.isFinite || bytesPerSec < 1 { return "0" }
        if bytesPerSec >= 1_000_000_000 { return String(format: "%.1fG/s", bytesPerSec / 1_000_000_000) }
        if bytesPerSec >= 1_000_000 {
            let m = bytesPerSec / 1_000_000
            return m >= 10 ? "\(Int(m.rounded()))M/s" : String(format: "%.1fM/s", m)
        }
        if bytesPerSec >= 1_000 { return "\(Int((bytesPerSec / 1_000).rounded()))K/s" }
        return "\(Int(bytesPerSec.rounded()))B/s"
    }

    /// Sums member containers' network rx/tx rates per aligned time bucket and computes top talkers for `range`.
    /// Containers attached to multiple networks are attributed in full to each network and carry `networkCount > 1`.
    public static func aggregate(
        networkName: String,
        members: [ContainerRow],
        memberSeries: [String: StatsSeries],
        liveRates: [String: (rx: Double?, tx: Double?)] = [:],
        range: StatsTimeRange,
        startDate: Date,
        endDate: Date
    ) -> NetworkTrafficSummary {
        guard !members.isEmpty else {
            return .empty(networkName: networkName, range: range, now: endDate)
        }

        let stride = max(Int64(10), range.bucketStrideSeconds)
        let strideDouble = Double(stride)

        // Bucket index -> (rxSum, rxAny, txSum, txAny)
        var aggregatedBuckets: [Int64: (rx: Double, hasRx: Bool, tx: Double, hasTx: Bool)] = [:]
        var talkers: [NetworkTrafficMember] = []
        talkers.reserveCapacity(members.count)

        var liveRxTotal = 0.0
        var liveTxTotal = 0.0
        var totalRxBytes = 0.0
        var totalTxBytes = 0.0

        for member in members {
            let series = memberSeries[member.id]
            let live = liveRates[member.id]
            let memberLiveRx = member.running ? live?.rx : nil
            let memberLiveTx = member.running ? live?.tx : nil
            if let r = memberLiveRx, r.isFinite, r > 0 { liveRxTotal += r }
            if let t = memberLiveTx, t.isFinite, t > 0 { liveTxTotal += t }

            var memberRxBytes = 0.0
            var memberTxBytes = 0.0

            if let series, !series.points.isEmpty {
                // First collapse multiple samples from the same container within one stride bucket (average per member),
                // then sum across distinct members so no member is double-counted inside a bucket.
                var perBucket: [Int64: (rxSum: Double, rxCount: Int, txSum: Double, txCount: Int)] = [:]
                for pt in series.points {
                    let ts = pt.timestamp.timeIntervalSince1970
                    guard ts >= startDate.timeIntervalSince1970 - strideDouble,
                          ts <= endDate.timeIntervalSince1970 + strideDouble else { continue }
                    let key = Int64(floor(ts / strideDouble)) * stride
                    var entry = perBucket[key] ?? (0, 0, 0, 0)
                    if let rx = pt.networkRxRate, rx.isFinite, rx >= 0 {
                        entry.rxSum += rx
                        entry.rxCount += 1
                    }
                    if let tx = pt.networkTxRate, tx.isFinite, tx >= 0 {
                        entry.txSum += tx
                        entry.txCount += 1
                    }
                    perBucket[key] = entry
                }

                for (key, entry) in perBucket where entry.rxCount > 0 || entry.txCount > 0 {
                    var agg = aggregatedBuckets[key] ?? (0, false, 0, false)
                    if entry.rxCount > 0 {
                        agg.rx += entry.rxSum / Double(entry.rxCount)
                        agg.hasRx = true
                    }
                    if entry.txCount > 0 {
                        agg.tx += entry.txSum / Double(entry.txCount)
                        agg.hasTx = true
                    }
                    aggregatedBuckets[key] = agg
                }

                let integrated = integrateBytes(in: series, strideSeconds: strideDouble)
                memberRxBytes = integrated.rx
                memberTxBytes = integrated.tx
            }

            totalRxBytes += memberRxBytes
            totalTxBytes += memberTxBytes

            talkers.append(NetworkTrafficMember(
                containerID: member.id,
                containerName: member.name,
                running: member.running,
                networkCount: networkCount(for: member),
                rxBytes: memberRxBytes,
                txBytes: memberTxBytes,
                latestRxRate: memberLiveRx,
                latestTxRate: memberLiveTx
            ))
        }

        let sortedKeys = aggregatedBuckets.keys.sorted()
        let rawPoints: [StatsChartPoint] = sortedKeys.compactMap { key in
            guard let agg = aggregatedBuckets[key], agg.hasRx || agg.hasTx else { return nil }
            let midpoint = Double(key) + strideDouble / 2.0
            let clamped = min(endDate.timeIntervalSince1970, max(startDate.timeIntervalSince1970, midpoint))
            return StatsChartPoint(
                timestamp: Date(timeIntervalSince1970: clamped),
                memoryUsageBytes: 0,
                networkRxRate: agg.hasRx ? agg.rx : nil,
                networkTxRate: agg.hasTx ? agg.tx : nil
            )
        }

        let downsampled = StatsHistory.downsamplePoints(
            rawPoints,
            strideSeconds: strideDouble,
            maxPoints: range.maxPoints
        )
        let combinedSeries = StatsHistory.finalizeSeries(
            downsampled,
            range: range,
            startDate: startDate,
            endDate: endDate
        )

        talkers.sort { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            let lhsLive = (lhs.latestRxRate ?? 0) + (lhs.latestTxRate ?? 0)
            let rhsLive = (rhs.latestRxRate ?? 0) + (rhs.latestTxRate ?? 0)
            if lhsLive != rhsLive { return lhsLive > rhsLive }
            if lhs.running != rhs.running { return lhs.running }
            return lhs.containerName.localizedStandardCompare(rhs.containerName) == .orderedAscending
        }

        return NetworkTrafficSummary(
            networkName: networkName,
            series: combinedSeries,
            liveRxRate: liveRxTotal,
            liveTxRate: liveTxTotal,
            totalRxBytes: totalRxBytes,
            totalTxBytes: totalTxBytes,
            topTalkers: talkers
        )
    }

    /// Integrates bytes over contiguous chart segments so gaps never inflate totals.
    private static func integrateBytes(in series: StatsSeries, strideSeconds: Double) -> (rx: Double, tx: Double) {
        let pts = series.points
        guard !pts.isEmpty else { return (0, 0) }
        var rxTotal = 0.0
        var txTotal = 0.0
        let maxStep = max(strideSeconds, series.range.gapThresholdSeconds)

        var index = 0
        while index < pts.count {
            let seg = pts[index].segmentID
            var end = index + 1
            while end < pts.count && pts[end].segmentID == seg {
                end += 1
            }
            if end - index == 1 {
                let p = pts[index]
                if let r = p.networkRxRate, r.isFinite, r > 0 { rxTotal += r * strideSeconds }
                if let t = p.networkTxRate, t.isFinite, t > 0 { txTotal += t * strideSeconds }
            } else {
                for i in index..<(end - 1) {
                    let a = pts[i]
                    let b = pts[i + 1]
                    let dt = min(maxStep, max(0, b.timestamp.timeIntervalSince(a.timestamp)))
                    guard dt > 0 else { continue }
                    if let rAvg = averageOptional(a.networkRxRate, b.networkRxRate), rAvg > 0 {
                        rxTotal += rAvg * dt
                    }
                    if let tAvg = averageOptional(a.networkTxRate, b.networkTxRate), tAvg > 0 {
                        txTotal += tAvg * dt
                    }
                }
            }
            index = end
        }
        return (rxTotal, txTotal)
    }

    private static func averageOptional(_ a: Double?, _ b: Double?) -> Double? {
        switch (a, b) {
        case (let x?, let y?) where x.isFinite && y.isFinite: return (x + y) / 2.0
        case (let x?, nil) where x.isFinite: return x
        case (nil, let y?) where y.isFinite: return y
        default: return nil
        }
    }
}
