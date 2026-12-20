#if canImport(SQLite3)
import Foundation
import SQLite3

/// Off-main-actor SQLite WAL persistence for per-container statistics history.
///
/// Raw ~6 s samples are buffered in memory, flushed in batched transactions about every 60 s
/// (and synchronously on app termination), rolled up into 1-minute avg/max buckets, and pruned
/// at most hourly according to the user's `StatsRetention` setting.
public final class StatsDatabase: @unchecked Sendable {
    public let url: URL
    public let flushInterval: TimeInterval
    public let maxBufferedSamples: Int

    private let queue = DispatchQueue(label: "dev.local.harbor.stats-db", qos: .utility)
    private var db: OpaquePointer?
    private var buffer: [StatsSample] = []
    private var lastFlush: Date = .distantPast
    private var lastPrune: Date = .distantPast

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static func defaultURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Harbor", isDirectory: true)
            .appendingPathComponent("stats.sqlite")
    }

    public init(
        url: URL = StatsDatabase.defaultURL(),
        flushInterval: TimeInterval = 60,
        maxBufferedSamples: Int = 500
    ) {
        self.url = url
        self.flushInterval = max(1, flushInterval)
        self.maxBufferedSamples = max(10, maxBufferedSamples)
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Async API (All SQLite work runs on the background serial queue)

    /// Appends samples to the in-memory buffer and flushes to SQLite when due (~every 60 s or buffer full).
    public func record(_ samples: [StatsSample], retention: StatsRetention, now: Date = Date()) async {
        guard retention.isEnabled, !samples.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if lastFlush == .distantPast { lastFlush = now }
                buffer.append(contentsOf: samples)
                if now.timeIntervalSince(lastFlush) >= flushInterval || buffer.count >= maxBufferedSamples {
                    flushLocked(now: now, retention: retention)
                }
                continuation.resume()
            }
        }
    }

    /// Forces an immediate batched flush of all buffered samples and runs hourly pruning if due.
    public func flush(retention: StatsRetention, now: Date = Date()) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                flushLocked(now: now, retention: retention)
                continuation.resume()
            }
        }
    }

    /// Called once on `NSApplication.willTerminateNotification` to persist pending samples before exit.
    public func flushSynchronouslyForTermination(retention: StatsRetention, now: Date = Date()) {
        queue.sync { [self] in
            if retention.isEnabled {
                flushLocked(now: now, retention: retention)
            }
            if let db {
                sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
                sqlite3_close_v2(db)
                self.db = nil
            }
        }
    }

    /// Applies an updated retention setting, pruning expired rows immediately when enabled.
    public func applyRetention(_ retention: StatsRetention, now: Date = Date()) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if !retention.isEnabled {
                    buffer.removeAll(keepingCapacity: false)
                } else {
                    flushLocked(now: now, retention: retention)
                    pruneLocked(now: now, retention: retention)
                }
                continuation.resume()
            }
        }
    }

    /// Deletes all stored raw samples and 1-minute buckets and reclaims disk space.
    public func clearAll() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                buffer.removeAll(keepingCapacity: false)
                guard openIfNeededLocked() else {
                    continuation.resume()
                    return
                }
                _ = execLocked("DELETE FROM stats_raw; DELETE FROM stats_1m;")
                _ = execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
                _ = execLocked("VACUUM;")
                continuation.resume()
            }
        }
    }

    /// Queries chart-ready history for `containerID` over `range`, merging any unflushed buffered samples.
    public func query(
        containerID: String,
        range: StatsTimeRange,
        now: Date = Date()
    ) async -> StatsSeries {
        await withCheckedContinuation { (continuation: CheckedContinuation<StatsSeries, Never>) in
            queue.async { [self] in
                let series = queryLocked(containerID: containerID, range: range, now: now)
                continuation.resume(returning: series)
            }
        }
    }

    /// Returns raw samples (persisted + buffered) within the trailing `seconds` window for seamless Live seeding.
    public func recentRawSamples(
        containerID: String,
        within seconds: TimeInterval,
        now: Date = Date()
    ) async -> [StatsSample] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[StatsSample], Never>) in
            queue.async { [self] in
                let startEpoch = now.addingTimeInterval(-seconds).timeIntervalSince1970
                let endEpoch = now.timeIntervalSince1970
                let buffered = buffer.filter {
                    $0.containerID == containerID &&
                    $0.timestamp.timeIntervalSince1970 >= startEpoch &&
                    $0.timestamp.timeIntervalSince1970 <= endEpoch
                }
                guard openIfNeededLocked() else {
                    continuation.resume(returning: buffered.sorted { $0.timestamp < $1.timestamp })
                    return
                }
                let persisted = fetchRawLocked(containerID: containerID, from: startEpoch, to: endEpoch, exclusiveEnd: false)
                continuation.resume(returning: mergeRawSamples(persisted: persisted, buffered: buffered))
            }
        }
    }

    /// Returns the most recent timestamp recorded for `containerID` across buffer, raw samples, and 1-minute buckets.
    public func latestTimestamp(containerID: String) async -> Date? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Date?, Never>) in
            queue.async { [self] in
                let latest = latestTimestampLocked(containerID: containerID)
                continuation.resume(returning: latest)
            }
        }
    }

    /// Total bytes on disk across the SQLite database and its WAL/SHM sidecar files.
    public func databaseSizeBytes() async -> Int64 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int64, Never>) in
            queue.async { [self] in
                let fm = FileManager.default
                let paths = [url.path, url.path + "-wal", url.path + "-shm"]
                let total = paths.reduce(Int64(0)) { sum, path in
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    return sum + size
                }
                continuation.resume(returning: total)
            }
        }
    }

    /// Testing / diagnostics helper: returns row counts in `(raw, buckets)` without exposing SQLite pointers.
    public func rowCounts() async -> (raw: Int, buckets: Int) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(Int, Int), Never>) in
            queue.async { [self] in
                guard openIfNeededLocked() else {
                    continuation.resume(returning: (0, 0))
                    return
                }
                let raw = scalarIntLocked("SELECT COUNT(*) FROM stats_raw;") ?? 0
                let buckets = scalarIntLocked("SELECT COUNT(*) FROM stats_1m;") ?? 0
                continuation.resume(returning: (raw, buckets))
            }
        }
    }

    // MARK: - Private Serialized SQLite Operations

    private func openIfNeededLocked() -> Bool {
        if db != nil { return true }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return false
        }
        db = handle

        _ = execLocked("PRAGMA journal_mode = WAL;")
        _ = execLocked("PRAGMA synchronous = NORMAL;")
        _ = execLocked("PRAGMA busy_timeout = 5000;")
        _ = execLocked("PRAGMA temp_store = MEMORY;")

        let schema = """
        CREATE TABLE IF NOT EXISTS stats_raw (
            container_id TEXT NOT NULL,
            timestamp REAL NOT NULL,
            cpu_percent REAL NOT NULL,
            memory_usage_bytes INTEGER NOT NULL,
            memory_limit_bytes INTEGER,
            net_rx_bytes INTEGER,
            net_tx_bytes INTEGER,
            block_read_bytes INTEGER,
            block_write_bytes INTEGER,
            num_processes INTEGER,
            PRIMARY KEY (container_id, timestamp)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_raw_time ON stats_raw (timestamp);

        CREATE TABLE IF NOT EXISTS stats_1m (
            container_id TEXT NOT NULL,
            bucket_start INTEGER NOT NULL,
            sample_count INTEGER NOT NULL,
            cpu_avg REAL NOT NULL,
            cpu_max REAL NOT NULL,
            mem_avg_bytes INTEGER NOT NULL,
            mem_max_bytes INTEGER NOT NULL,
            mem_limit_bytes INTEGER,
            net_rx_rate_avg REAL,
            net_rx_rate_max REAL,
            net_tx_rate_avg REAL,
            net_tx_rate_max REAL,
            block_read_rate_avg REAL,
            block_write_rate_avg REAL,
            pids_avg REAL,
            pids_max INTEGER,
            PRIMARY KEY (container_id, bucket_start)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_1m_time ON stats_1m (bucket_start);
        """
        guard execLocked(schema) else {
            sqlite3_close_v2(handle)
            db = nil
            return false
        }
        return true
    }

    @discardableResult
    private func execLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func scalarIntLocked(_ sql: String) -> Int? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func flushLocked(now: Date, retention: StatsRetention) {
        guard openIfNeededLocked() else { return }

        if !buffer.isEmpty {
            let batch = buffer
            buffer.removeAll(keepingCapacity: true)
            lastFlush = now

            if execLocked("BEGIN IMMEDIATE TRANSACTION;") {
                let inserted = insertRawBatchLocked(batch)
                if inserted {
                    // Roll up every touched (container_id, minute_bucket) from `stats_raw` so 1-minute buckets
                    // stay exact and idempotent even across mid-minute flushes or app restarts.
                    var touched: Set<BucketKey> = []
                    for sample in batch {
                        touched.insert(BucketKey(containerID: sample.containerID, bucketStart: StatsHistory.minuteBucketStart(for: sample.timestamp)))
                    }
                    upsertMinuteBucketsLocked(touched)
                    _ = execLocked("COMMIT;")
                } else {
                    _ = execLocked("ROLLBACK;")
                }
            }
        }

        if retention.isEnabled && now.timeIntervalSince(lastPrune) >= StatsRetention.pruneIntervalSeconds {
            pruneLocked(now: now, retention: retention)
        }
    }

    private struct BucketKey: Hashable {
        let containerID: String
        let bucketStart: Int64
    }

    private func insertRawBatchLocked(_ batch: [StatsSample]) -> Bool {
        guard let db else { return false }
        let sql = """
        INSERT OR REPLACE INTO stats_raw (
            container_id, timestamp, cpu_percent, memory_usage_bytes, memory_limit_bytes,
            net_rx_bytes, net_tx_bytes, block_read_bytes, block_write_bytes, num_processes
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }

        for sample in batch {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, index: 1, value: sample.containerID)
            sqlite3_bind_double(stmt, 2, sample.timestamp.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 3, sample.cpuPercent)
            sqlite3_bind_int64(stmt, 4, clampToInt64(sample.memoryUsageBytes))
            bindOptionalUInt64(stmt, index: 5, value: sample.memoryLimitBytes)
            bindOptionalUInt64(stmt, index: 6, value: sample.networkRxBytes)
            bindOptionalUInt64(stmt, index: 7, value: sample.networkTxBytes)
            bindOptionalUInt64(stmt, index: 8, value: sample.blockReadBytes)
            bindOptionalUInt64(stmt, index: 9, value: sample.blockWriteBytes)
            bindOptionalUInt64(stmt, index: 10, value: sample.numProcesses)
            if sqlite3_step(stmt) != SQLITE_DONE { return false }
        }
        return true
    }

    private func upsertMinuteBucketsLocked(_ keys: Set<BucketKey>) {
        guard let db, !keys.isEmpty else { return }
        let upsertSQL = """
        INSERT OR REPLACE INTO stats_1m (
            container_id, bucket_start, sample_count, cpu_avg, cpu_max,
            mem_avg_bytes, mem_max_bytes, mem_limit_bytes,
            net_rx_rate_avg, net_rx_rate_max, net_tx_rate_avg, net_tx_rate_max,
            block_read_rate_avg, block_write_rate_avg, pids_avg, pids_max
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16);
        """
        var upsertStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, upsertSQL, -1, &upsertStmt, nil) == SQLITE_OK, let upsertStmt else { return }
        defer { sqlite3_finalize(upsertStmt) }

        for key in keys {
            let contextStart = Double(key.bucketStart) - StatsHistory.defaultMaxRateGap
            let bucketEnd = Double(key.bucketStart + 60)
            let samples = fetchRawLocked(containerID: key.containerID, from: contextStart, to: bucketEnd, exclusiveEnd: true)
            guard let bucket = StatsHistory.rollupMinute(
                containerID: key.containerID,
                bucketStart: key.bucketStart,
                samplesIncludingContext: samples
            ) else { continue }

            sqlite3_reset(upsertStmt)
            sqlite3_clear_bindings(upsertStmt)
            bindText(upsertStmt, index: 1, value: bucket.containerID)
            sqlite3_bind_int64(upsertStmt, 2, bucket.bucketStart)
            sqlite3_bind_int64(upsertStmt, 3, Int64(bucket.sampleCount))
            sqlite3_bind_double(upsertStmt, 4, bucket.cpuAvg)
            sqlite3_bind_double(upsertStmt, 5, bucket.cpuMax)
            sqlite3_bind_int64(upsertStmt, 6, clampToInt64(bucket.memoryAvgBytes))
            sqlite3_bind_int64(upsertStmt, 7, clampToInt64(bucket.memoryMaxBytes))
            bindOptionalUInt64(upsertStmt, index: 8, value: bucket.memoryLimitBytes)
            bindOptionalDouble(upsertStmt, index: 9, value: bucket.netRxRateAvg)
            bindOptionalDouble(upsertStmt, index: 10, value: bucket.netRxRateMax)
            bindOptionalDouble(upsertStmt, index: 11, value: bucket.netTxRateAvg)
            bindOptionalDouble(upsertStmt, index: 12, value: bucket.netTxRateMax)
            bindOptionalDouble(upsertStmt, index: 13, value: bucket.blockReadRateAvg)
            bindOptionalDouble(upsertStmt, index: 14, value: bucket.blockWriteRateAvg)
            bindOptionalDouble(upsertStmt, index: 15, value: bucket.pidsAvg)
            bindOptionalUInt64(upsertStmt, index: 16, value: bucket.pidsMax)
            _ = sqlite3_step(upsertStmt)
        }
    }

    private func pruneLocked(now: Date, retention: StatsRetention) {
        guard openIfNeededLocked(), let db else { return }
        lastPrune = now
        guard retention.isEnabled else { return }

        let rawCutoff = retention.rawCutoff(now: now).timeIntervalSince1970
        let rollupCutoff = Int64(floor(retention.rollupCutoff(now: now).timeIntervalSince1970))

        var rawStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM stats_raw WHERE timestamp < ?1;", -1, &rawStmt, nil) == SQLITE_OK, let rawStmt {
            sqlite3_bind_double(rawStmt, 1, rawCutoff)
            _ = sqlite3_step(rawStmt)
            sqlite3_finalize(rawStmt)
        }

        var bucketStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM stats_1m WHERE bucket_start < ?1;", -1, &bucketStmt, nil) == SQLITE_OK, let bucketStmt {
            sqlite3_bind_int64(bucketStmt, 1, rollupCutoff)
            _ = sqlite3_step(bucketStmt)
            sqlite3_finalize(bucketStmt)
        }
    }

    private func queryLocked(containerID: String, range: StatsTimeRange, now: Date) -> StatsSeries {
        let startDate = now.addingTimeInterval(-range.duration)
        let endDate = now
        let bufferedForTarget = buffer.filter { $0.containerID == containerID }

        guard openIfNeededLocked() else {
            if bufferedForTarget.isEmpty { return .empty(range: range, now: now) }
            return StatsHistory.buildSeries(fromRaw: bufferedForTarget, range: range, startDate: startDate, endDate: endDate)
        }

        if range == .live || range == .oneHour {
            let lookback = startDate.addingTimeInterval(-StatsHistory.defaultMaxRateGap)
            var raw = fetchRawLocked(
                containerID: containerID,
                from: lookback.timeIntervalSince1970,
                to: endDate.timeIntervalSince1970,
                exclusiveEnd: false
            )
            if !bufferedForTarget.isEmpty {
                raw = mergeRawSamples(persisted: raw, buffered: bufferedForTarget)
            }
            if !raw.isEmpty {
                return StatsHistory.buildSeries(fromRaw: raw, range: range, startDate: startDate, endDate: endDate)
            }
            // Fallback to 1-minute buckets if raw samples inside the hour were already pruned.
            let fallbackBuckets = fetchDownsampledBucketsLocked(
                containerID: containerID,
                from: Int64(floor(startDate.timeIntervalSince1970)),
                to: Int64(ceil(endDate.timeIntervalSince1970)),
                stride: 60
            )
            if !fallbackBuckets.isEmpty {
                return StatsHistory.buildSeries(fromBuckets: fallbackBuckets, range: range, startDate: startDate, endDate: endDate)
            }
            return .empty(range: range, now: now)
        }

        let stride = max(Int64(60), range.bucketStrideSeconds)
        var buckets = fetchDownsampledBucketsLocked(
            containerID: containerID,
            from: Int64(floor(startDate.timeIntervalSince1970)),
            to: Int64(ceil(endDate.timeIntervalSince1970)),
            stride: stride
        )

        if !bufferedForTarget.isEmpty, let earliestBuffered = bufferedForTarget.map(\.timestamp).min() {
            // Pull a brief raw lookback so buffered samples derive accurate rates at the boundary.
            let contextRaw = fetchRawLocked(
                containerID: containerID,
                from: earliestBuffered.timeIntervalSince1970 - StatsHistory.defaultMaxRateGap,
                to: endDate.timeIntervalSince1970,
                exclusiveEnd: false
            )
            let mergedRaw = mergeRawSamples(persisted: contextRaw, buffered: bufferedForTarget)
            let bufferedBuckets = StatsHistory.rollupAllMinutes(containerID: containerID, samples: mergedRaw)
            if let minAligned = bufferedBuckets.map({ ($0.bucketStart / stride) * stride }).min() {
                // Keep all earlier SQL-downsampled strides, and merge exact 1-minute persisted rows for the touched tail
                // so partial-stride buffered samples never overwrite earlier minutes in the same stride bucket.
                buckets.removeAll { $0.bucketStart >= minAligned }
                let tailPersisted = fetchDownsampledBucketsLocked(
                    containerID: containerID,
                    from: max(Int64(floor(startDate.timeIntervalSince1970)), minAligned),
                    to: Int64(ceil(endDate.timeIntervalSince1970)),
                    stride: 60
                )
                var mergedTail: [Int64: StatsMinuteBucket] = [:]
                for b in tailPersisted where b.bucketStart >= minAligned { mergedTail[b.bucketStart] = b }
                for b in bufferedBuckets where b.bucketStart >= minAligned { mergedTail[b.bucketStart] = b }
                buckets.append(contentsOf: mergedTail.values)
            }
        }

        return StatsHistory.buildSeries(fromBuckets: buckets, range: range, startDate: startDate, endDate: endDate)
    }

    private func mergeRawSamples(persisted: [StatsSample], buffered: [StatsSample]) -> [StatsSample] {
        var byTime: [Double: StatsSample] = [:]
        byTime.reserveCapacity(persisted.count + buffered.count)
        for s in persisted { byTime[s.timestamp.timeIntervalSince1970] = s }
        for s in buffered { byTime[s.timestamp.timeIntervalSince1970] = s }
        return byTime.values.sorted { $0.timestamp < $1.timestamp }
    }

    private func fetchRawLocked(containerID: String, from startEpoch: Double, to endEpoch: Double, exclusiveEnd: Bool) -> [StatsSample] {
        guard let db else { return [] }
        let cmp = exclusiveEnd ? "<" : "<="
        let sql = """
        SELECT timestamp, cpu_percent, memory_usage_bytes, memory_limit_bytes,
               net_rx_bytes, net_tx_bytes, block_read_bytes, block_write_bytes, num_processes
        FROM stats_raw
        WHERE container_id = ?1 AND timestamp >= ?2 AND timestamp \(cmp) ?3
        ORDER BY timestamp ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: containerID)
        sqlite3_bind_double(stmt, 2, startEpoch)
        sqlite3_bind_double(stmt, 3, endEpoch)

        var rows: [StatsSample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = sqlite3_column_double(stmt, 0)
            let cpu = sqlite3_column_double(stmt, 1)
            let mem = UInt64(max(0, sqlite3_column_int64(stmt, 2)))
            rows.append(StatsSample(
                containerID: containerID,
                timestamp: Date(timeIntervalSince1970: ts),
                cpuPercent: cpu,
                memoryUsageBytes: mem,
                memoryLimitBytes: readOptionalUInt64(stmt, index: 3),
                networkRxBytes: readOptionalUInt64(stmt, index: 4),
                networkTxBytes: readOptionalUInt64(stmt, index: 5),
                blockReadBytes: readOptionalUInt64(stmt, index: 6),
                blockWriteBytes: readOptionalUInt64(stmt, index: 7),
                numProcesses: readOptionalUInt64(stmt, index: 8)
            ))
        }
        return rows
    }

    private func fetchDownsampledBucketsLocked(containerID: String, from startEpoch: Int64, to endEpoch: Int64, stride: Int64) -> [StatsMinuteBucket] {
        guard let db else { return [] }
        let effectiveStride = max(Int64(60), stride)
        let sql = """
        SELECT
            (bucket_start / ?1) * ?1 AS b_start,
            SUM(sample_count) AS cnt,
            SUM(cpu_avg * sample_count) / SUM(sample_count) AS cpu_avg,
            MAX(cpu_max) AS cpu_max,
            CAST(ROUND(SUM(CAST(mem_avg_bytes AS REAL) * sample_count) / SUM(sample_count)) AS INTEGER) AS mem_avg,
            MAX(mem_max_bytes) AS mem_max,
            MAX(mem_limit_bytes) AS mem_limit,
            CASE WHEN SUM(CASE WHEN net_rx_rate_avg IS NOT NULL THEN sample_count ELSE 0 END) > 0
                 THEN SUM(CASE WHEN net_rx_rate_avg IS NOT NULL THEN net_rx_rate_avg * sample_count ELSE 0 END)
                      / SUM(CASE WHEN net_rx_rate_avg IS NOT NULL THEN sample_count ELSE 0 END)
                 ELSE NULL END AS rx_avg,
            MAX(net_rx_rate_max) AS rx_max,
            CASE WHEN SUM(CASE WHEN net_tx_rate_avg IS NOT NULL THEN sample_count ELSE 0 END) > 0
                 THEN SUM(CASE WHEN net_tx_rate_avg IS NOT NULL THEN net_tx_rate_avg * sample_count ELSE 0 END)
                      / SUM(CASE WHEN net_tx_rate_avg IS NOT NULL THEN sample_count ELSE 0 END)
                 ELSE NULL END AS tx_avg,
            MAX(net_tx_rate_max) AS tx_max,
            CASE WHEN SUM(CASE WHEN block_read_rate_avg IS NOT NULL THEN sample_count ELSE 0 END) > 0
                 THEN SUM(CASE WHEN block_read_rate_avg IS NOT NULL THEN block_read_rate_avg * sample_count ELSE 0 END)
                      / SUM(CASE WHEN block_read_rate_avg IS NOT NULL THEN sample_count ELSE 0 END)
                 ELSE NULL END AS br_avg,
            CASE WHEN SUM(CASE WHEN block_write_rate_avg IS NOT NULL THEN sample_count ELSE 0 END) > 0
                 THEN SUM(CASE WHEN block_write_rate_avg IS NOT NULL THEN block_write_rate_avg * sample_count ELSE 0 END)
                      / SUM(CASE WHEN block_write_rate_avg IS NOT NULL THEN sample_count ELSE 0 END)
                 ELSE NULL END AS bw_avg,
            CASE WHEN SUM(CASE WHEN pids_avg IS NOT NULL THEN sample_count ELSE 0 END) > 0
                 THEN SUM(CASE WHEN pids_avg IS NOT NULL THEN pids_avg * sample_count ELSE 0 END)
                      / SUM(CASE WHEN pids_avg IS NOT NULL THEN sample_count ELSE 0 END)
                 ELSE NULL END AS pids_avg,
            MAX(pids_max) AS pids_max
        FROM stats_1m
        WHERE container_id = ?2 AND bucket_start >= ?3 AND bucket_start <= ?4
        GROUP BY b_start
        ORDER BY b_start ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, effectiveStride)
        bindText(stmt, index: 2, value: containerID)
        sqlite3_bind_int64(stmt, 3, startEpoch - 60)
        sqlite3_bind_int64(stmt, 4, endEpoch)

        var rows: [StatsMinuteBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(StatsMinuteBucket(
                containerID: containerID,
                bucketStart: sqlite3_column_int64(stmt, 0),
                sampleCount: max(1, Int(sqlite3_column_int64(stmt, 1))),
                cpuAvg: sqlite3_column_double(stmt, 2),
                cpuMax: sqlite3_column_double(stmt, 3),
                memoryAvgBytes: UInt64(max(0, sqlite3_column_int64(stmt, 4))),
                memoryMaxBytes: UInt64(max(0, sqlite3_column_int64(stmt, 5))),
                memoryLimitBytes: readOptionalUInt64(stmt, index: 6),
                netRxRateAvg: readOptionalDouble(stmt, index: 7),
                netRxRateMax: readOptionalDouble(stmt, index: 8),
                netTxRateAvg: readOptionalDouble(stmt, index: 9),
                netTxRateMax: readOptionalDouble(stmt, index: 10),
                blockReadRateAvg: readOptionalDouble(stmt, index: 11),
                blockWriteRateAvg: readOptionalDouble(stmt, index: 12),
                pidsAvg: readOptionalDouble(stmt, index: 13),
                pidsMax: readOptionalUInt64(stmt, index: 14)
            ))
        }
        return rows
    }

    private func latestTimestampLocked(containerID: String) -> Date? {
        var latest: Double? = buffer
            .filter { $0.containerID == containerID }
            .map { $0.timestamp.timeIntervalSince1970 }
            .max()

        guard openIfNeededLocked(), let db else {
            return latest.map { Date(timeIntervalSince1970: $0) }
        }

        func maxQuery(_ sql: String) -> Double? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: containerID)
            guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return nil }
            return sqlite3_column_double(stmt, 0)
        }

        if let rawMax = maxQuery("SELECT MAX(timestamp) FROM stats_raw WHERE container_id = ?1;") {
            latest = max(latest ?? rawMax, rawMax)
        }
        if let bucketMax = maxQuery("SELECT MAX(bucket_start) FROM stats_1m WHERE container_id = ?1;") {
            latest = max(latest ?? bucketMax, bucketMax)
        }
        return latest.map { Date(timeIntervalSince1970: $0) }
    }

    // MARK: - Binding & Column Helpers

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        _ = value.withCString { cstr in
            sqlite3_bind_text(stmt, index, cstr, -1, Self.sqliteTransient)
        }
    }

    private func bindOptionalUInt64(_ stmt: OpaquePointer, index: Int32, value: UInt64?) {
        if let value {
            sqlite3_bind_int64(stmt, index, clampToInt64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value, value.isFinite {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readOptionalUInt64(_ stmt: OpaquePointer, index: Int32) -> UInt64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return UInt64(max(0, sqlite3_column_int64(stmt, index)))
    }

    private func readOptionalDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        let v = sqlite3_column_double(stmt, index)
        return v.isFinite ? v : nil
    }

    private func clampToInt64(_ value: UInt64) -> Int64 {
        value > UInt64(Int64.max) ? Int64.max : Int64(value)
    }
}
#endif
