#if canImport(SQLite3)
import Foundation
import SQLite3

/// Off-main-actor SQLite WAL persistence for per-container statistics history.
///
/// Compact integer-only schema (schema version 5):
/// - `stats_containers(id INTEGER PRIMARY KEY AUTOINCREMENT, container_id TEXT NOT NULL UNIQUE)`
/// - `stats_raw(container_key, t, ...)` WITHOUT ROWID — raw 1 s samples for the last 24 hours; all INTEGER columns
///   (nullable CPU in basis points of a core, bytes & cumulative counters as integers).
/// - `stats_1m(container_key, t, ...)` WITHOUT ROWID — 1-minute rollups for the last 24 hours; all INTEGER columns.
/// - `stats_5m(container_key, t, ...)` WITHOUT ROWID — 5-minute rollups older than 24 hours up to retention; all INTEGER columns.
/// - `stats_events(container_key, t, kind, ...)` WITHOUT ROWID — resource and lifecycle events (v4).
/// - `stats_runs(container_key, created)` WITHOUT ROWID — creation dates seen for each container name, so a container
///   recreated under the same name can be told apart from the earlier one (v5).
///
/// Uses `PRAGMA auto_vacuum = INCREMENTAL` set before table creation, `PRAGMA incremental_vacuum` after hourly pruning,
/// WAL mode with a passive checkpoint after flushes, default `page_size`, batched transactions (~every 60 s and on quit),
/// and reused prepared statements.
public final class StatsDatabase: @unchecked Sendable {
    public static let schemaVersion: Int32 = 5

    public let url: URL
    public let flushInterval: TimeInterval
    public let maxBufferedSamples: Int

    private let queue = DispatchQueue(label: "dev.aliver.arca.stats-db", qos: .utility)
    private var db: OpaquePointer?
    private var buffer: [StatsSample] = []
    private var eventBuffer: [String: ResourceEvent] = [:]
    private var lastFlush: Date = .distantPast
    private var lastPrune: Date = .distantPast
    private var containerKeyCache: [String: Int64] = [:]
    /// Creation dates (epoch seconds) waiting to be written to `stats_runs`, and the ones already written.
    private struct RunKey: Hashable { let containerID: String; let created: Int64 }
    private var runBuffer: Set<RunKey> = []
    private var recordedRuns: [String: Int64] = [:]

    // Reused prepared statements (finalized before closing `db`).
    private var stmtSelectContainerKey: OpaquePointer?
    private var stmtInsertContainerKey: OpaquePointer?
    private var stmtInsertRaw: OpaquePointer?
    private var stmtSelectRawRange: OpaquePointer?
    private var stmtUpsert1m: OpaquePointer?
    private var stmtRollup1mTo5m: OpaquePointer?
    private var stmtPruneRaw: OpaquePointer?
    private var stmtPrune1m: OpaquePointer?
    private var stmtPrune5m: OpaquePointer?
    private var stmtPruneEvents: OpaquePointer?
    private var stmtPruneContainers: OpaquePointer?
    private var stmtQueryDownsampled: OpaquePointer?
    private var stmtQuery1mExactRange: OpaquePointer?
    private var stmtMaxRawTime: OpaquePointer?
    private var stmtMax1mTime: OpaquePointer?
    private var stmtMax5mTime: OpaquePointer?
    private var stmtInsertEvent: OpaquePointer?
    private var stmtSelectEventsRange: OpaquePointer?
    private var stmtInsertRun: OpaquePointer?
    private var stmtPruneRuns: OpaquePointer?
    private var stmtPruneOrphanRuns: OpaquePointer?

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static func defaultURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(LegacyMigration.currentFolderName, isDirectory: true)
            .appendingPathComponent("stats.sqlite")
    }

    public init(
        url: URL = StatsDatabase.defaultURL(),
        flushInterval: TimeInterval = 60,
        maxBufferedSamples: Int = 2_000
    ) {
        self.url = url
        self.flushInterval = max(1, flushInterval)
        self.maxBufferedSamples = max(10, maxBufferedSamples)
    }

    deinit {
        finalizeStatementsLocked()
        if let db {
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Async API (All SQLite work runs off the main actor on `queue`)

    /// Appends samples to the in-memory buffer and flushes to SQLite when due (~every 60 s or buffer full).
    /// `runs` maps sampled container ids to their creation dates, so history can be split per run of a name.
    public func record(_ samples: [StatsSample], runs: [String: Date] = [:], retention: StatsRetention, now: Date = Date()) async {
        guard retention.isEnabled, !samples.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if lastFlush == .distantPast { lastFlush = now }
                buffer.append(contentsOf: samples)
                for (id, created) in runs {
                    let epoch = Int64(created.timeIntervalSince1970.rounded(.down))
                    if recordedRuns[id] != epoch { runBuffer.insert(RunKey(containerID: id, created: epoch)) }
                }
                if now.timeIntervalSince(lastFlush) >= flushInterval || buffer.count >= maxBufferedSamples {
                    flushLocked(now: now, retention: retention)
                }
                continuation.resume()
            }
        }
    }

    /// Forces an immediate batched flush of all buffered samples, runs hourly tiering/pruning if due, and checkpoints WAL.
    public func flush(retention: StatsRetention, now: Date = Date()) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                flushLocked(now: now, retention: retention)
                continuation.resume()
            }
        }
    }

    /// Called once on `NSApplication.willTerminateNotification` to persist pending samples without running
    /// pruning or vacuum, bounded by `timeout` so app termination never stalls on the main thread.
    public func flushSynchronouslyForTermination(
        retention: StatsRetention,
        now: Date = Date(),
        timeout: TimeInterval = 0.5
    ) {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            if retention.isEnabled {
                flushLocked(now: now, retention: retention, allowPrune: false)
            }
            closeLocked(checkpointMode: SQLITE_CHECKPOINT_PASSIVE)
            done.signal()
        }
        _ = done.wait(timeout: .now() + max(0.05, timeout))
    }

    /// Applies an updated retention setting: `.off` clears all stored history; enabled retentions flush and prune immediately.
    public func applyRetention(_ retention: StatsRetention, now: Date = Date()) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if !retention.isEnabled {
                    clearAllLocked()
                } else {
                    flushLocked(now: now, retention: retention, allowPrune: false)
                    rollupAndPruneLocked(now: now, retention: retention)
                }
                continuation.resume()
            }
        }
    }

    /// Deletes all stored stats history across all tiers and reclaims disk space.
    public func clearAll() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                clearAllLocked()
                continuation.resume()
            }
        }
    }

    /// Appends resource events to the in-memory event buffer (deduplicated by `(containerID, t, kind)`) and flushes when due.
    public func recordEvents(_ events: [ResourceEvent], retention: StatsRetention, now: Date = Date()) async {
        guard retention.isEnabled, !events.isEmpty else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if lastFlush == .distantPast { lastFlush = now }
                for event in events {
                    eventBuffer[event.id] = event
                }
                if now.timeIntervalSince(lastFlush) >= flushInterval || eventBuffer.count >= 100 {
                    flushLocked(now: now, retention: retention)
                }
                continuation.resume()
            }
        }
    }

    /// Queries persisted and buffered events overlapping `[startDate, endDate]` for `containerID`.
    public func queryEvents(
        containerID: String,
        from startDate: Date,
        to endDate: Date
    ) async -> [ResourceEvent] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[ResourceEvent], Never>) in
            queue.async { [self] in
                let result = queryEventsLocked(containerID: containerID, from: startDate, to: endDate)
                continuation.resume(returning: result)
            }
        }
    }

    /// Queries chart-ready history for several containers in one serialized database pass (used for per-network traffic).
    public func queryMultiple(
        containerIDs: [String],
        range: StatsTimeRange,
        now: Date = Date()
    ) async -> [String: StatsSeries] {
        guard !containerIDs.isEmpty else { return [:] }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[String: StatsSeries], Never>) in
            queue.async { [self] in
                var out: [String: StatsSeries] = [:]
                out.reserveCapacity(containerIDs.count)
                for id in containerIDs {
                    out[id] = queryLocked(containerID: id, range: range, now: now)
                }
                continuation.resume(returning: out)
            }
        }
    }

    /// Diagnostics / testing helper: returns persisted row count in `stats_events`.
    public func eventRowCount() async -> Int {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            queue.async { [self] in
                guard openIfNeededLocked() else {
                    continuation.resume(returning: 0)
                    return
                }
                continuation.resume(returning: scalarIntLocked("SELECT COUNT(*) FROM stats_events;") ?? 0)
            }
        }
    }

    private func clearAllLocked() {
        buffer.removeAll(keepingCapacity: false)
        eventBuffer.removeAll(keepingCapacity: false)
        runBuffer.removeAll(keepingCapacity: false)
        recordedRuns.removeAll(keepingCapacity: false)
        containerKeyCache.removeAll(keepingCapacity: false)
        guard openIfNeededLocked() else { return }
        _ = execLocked("DELETE FROM stats_raw; DELETE FROM stats_1m; DELETE FROM stats_5m; DELETE FROM stats_events; DELETE FROM stats_runs; DELETE FROM stats_containers;")
        _ = execLocked("PRAGMA incremental_vacuum;")
        checkpointLocked(mode: SQLITE_CHECKPOINT_TRUNCATE)
        _ = execLocked("VACUUM;")
        checkpointLocked(mode: SQLITE_CHECKPOINT_TRUNCATE)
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
                let startEpoch = Int64(floor(now.addingTimeInterval(-seconds).timeIntervalSince1970))
                let endEpoch = Int64(ceil(now.timeIntervalSince1970))
                let buffered = buffer.filter {
                    $0.containerID == containerID &&
                    Int64($0.timestamp.timeIntervalSince1970.rounded()) >= startEpoch &&
                    Int64($0.timestamp.timeIntervalSince1970.rounded()) <= endEpoch
                }
                guard openIfNeededLocked(), let key = lookupContainerKeyLocked(containerID) else {
                    continuation.resume(returning: buffered.sorted { $0.timestamp < $1.timestamp })
                    return
                }
                let persisted = fetchRawLocked(containerID: containerID, containerKey: key, from: startEpoch, to: endEpoch + 1)
                continuation.resume(returning: mergeRawSamples(persisted: persisted, buffered: buffered))
            }
        }
    }

    /// Returns the most recent timestamp recorded for `containerID` across buffer and all tiers.
    public func latestTimestamp(containerID: String) async -> Date? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Date?, Never>) in
            queue.async { [self] in
                let latest = latestTimestampLocked(containerID: containerID)
                continuation.resume(returning: latest)
            }
        }
    }

    /// The largest memory sample of `containerID` since `since` in every tier (unflushed samples included), with the
    /// newest memory limit seen: what the Run form's memory suggestion and `arca run --memory auto` start from.
    public func memoryPeak(containerID: String, since: Date) async -> (peak: UInt64, limit: UInt64?)? {
        await withCheckedContinuation { (continuation: CheckedContinuation<(peak: UInt64, limit: UInt64?)?, Never>) in
            queue.async { [self] in
                let buffered = buffer.filter { $0.containerID == containerID && $0.timestamp >= since }
                var peak = buffered.map(\.memoryUsageBytes).max()
                var limit: (t: Int64, bytes: UInt64)? = buffered.max { $0.timestamp < $1.timestamp }
                    .flatMap { sample in sample.memoryLimitBytes.map { (Int64(sample.timestamp.timeIntervalSince1970), $0) } }
                if openIfNeededLocked(), let db, let key = lookupContainerKeyLocked(containerID) {
                    let start = Int64(since.timeIntervalSince1970.rounded(.down))
                    func each(_ sql: String, _ row: (OpaquePointer) -> Void) {
                        var stmt: OpaquePointer?
                        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
                        defer { sqlite3_finalize(stmt) }
                        sqlite3_bind_int64(stmt, 1, key)
                        sqlite3_bind_int64(stmt, 2, start)
                        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
                    }
                    each("""
                        SELECT MAX(m) FROM (
                            SELECT MAX(mem_bytes) AS m FROM stats_raw WHERE container_key = ?1 AND t >= ?2
                            UNION ALL SELECT MAX(mem_max) FROM stats_1m WHERE container_key = ?1 AND t >= ?2
                            UNION ALL SELECT MAX(mem_max) FROM stats_5m WHERE container_key = ?1 AND t >= ?2);
                        """) { stmt in
                        guard sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return }
                        let stored = UInt64(max(0, sqlite3_column_int64(stmt, 0)))
                        peak = max(peak ?? 0, stored)
                    }
                    each("""
                        SELECT t, mem_limit FROM (
                            SELECT t, mem_limit FROM stats_raw WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL
                            UNION ALL SELECT t, mem_limit FROM stats_1m WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL
                            UNION ALL SELECT t, mem_limit FROM stats_5m WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL)
                        ORDER BY t DESC LIMIT 1;
                        """) { stmt in
                        let t = sqlite3_column_int64(stmt, 0), bytes = UInt64(max(0, sqlite3_column_int64(stmt, 1)))
                        if limit == nil || t > limit!.t { limit = (t, bytes) }
                    }
                }
                guard let peak, peak > 0 else { continuation.resume(returning: nil); return }
                continuation.resume(returning: (peak, limit?.bytes))
            }
        }
    }

    /// Returns total bytes on disk (DB + WAL/SHM) and the count of distinct containers with stored history.
    public func storageSummary() async -> StatsStorageSummary {
        await withCheckedContinuation { (continuation: CheckedContinuation<StatsStorageSummary, Never>) in
            queue.async { [self] in
                let bytes = fileFootprintBytesLocked()
                var ids = Set(buffer.map(\.containerID))
                ids.formUnion(eventBuffer.values.map(\.containerID))
                if openIfNeededLocked() {
                    let storedCount = scalarIntLocked("SELECT COUNT(*) FROM stats_containers;") ?? 0
                    if ids.isEmpty {
                        continuation.resume(returning: StatsStorageSummary(sizeBytes: bytes, containerCount: storedCount))
                        return
                    }
                    // Include any buffered container not yet flushed to `stats_containers`.
                    for id in ids where lookupContainerKeyLocked(id) != nil {
                        ids.remove(id)
                    }
                    continuation.resume(returning: StatsStorageSummary(sizeBytes: bytes, containerCount: storedCount + ids.count))
                    return
                }
                continuation.resume(returning: StatsStorageSummary(sizeBytes: bytes, containerCount: ids.count))
            }
        }
    }

    /// Diagnostics / testing helper: returns row counts across `(raw, minute1m, minute5m, containers)`.
    public func tierRowCounts() async -> (raw: Int, m1: Int, m5: Int, containers: Int) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(Int, Int, Int, Int), Never>) in
            queue.async { [self] in
                guard openIfNeededLocked() else {
                    continuation.resume(returning: (0, 0, 0, 0))
                    return
                }
                let raw = scalarIntLocked("SELECT COUNT(*) FROM stats_raw;") ?? 0
                let m1 = scalarIntLocked("SELECT COUNT(*) FROM stats_1m;") ?? 0
                let m5 = scalarIntLocked("SELECT COUNT(*) FROM stats_5m;") ?? 0
                let containers = scalarIntLocked("SELECT COUNT(*) FROM stats_containers;") ?? 0
                continuation.resume(returning: (raw, m1, m5, containers))
            }
        }
    }

    /// Diagnostics / testing helper: returns the active SQLite `auto_vacuum` mode (`2` = `INCREMENTAL`).
    public func autoVacuumMode() async -> Int {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            queue.async { [self] in
                guard openIfNeededLocked() else {
                    continuation.resume(returning: 0)
                    return
                }
                continuation.resume(returning: scalarIntLocked("PRAGMA auto_vacuum;") ?? 0)
            }
        }
    }

    // MARK: - Schema Initialization & Statement Lifecycle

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

        _ = execLocked("PRAGMA busy_timeout = 5000;")
        _ = execLocked("PRAGMA temp_store = MEMORY;")

        let currentVersion = Int32(scalarIntLocked("PRAGMA user_version;") ?? 0)
        if currentVersion < 3 {
            // Drop any legacy v1/v2 tables and establish `auto_vacuum = INCREMENTAL` before creating compact tables.
            // Existing v3/v4 databases migrate in place by adding `stats_events` and `stats_runs` without losing samples.
            _ = execLocked("DROP TABLE IF EXISTS stats_raw; DROP TABLE IF EXISTS stats_1m; DROP TABLE IF EXISTS stats_5m; DROP TABLE IF EXISTS stats_events; DROP TABLE IF EXISTS stats_containers;")
            _ = execLocked("PRAGMA auto_vacuum = INCREMENTAL;")
            let pageCount = scalarIntLocked("PRAGMA page_count;") ?? 0
            if pageCount > 0 {
                _ = execLocked("VACUUM;")
            }
        } else {
            _ = execLocked("PRAGMA auto_vacuum = INCREMENTAL;")
        }

        _ = execLocked("PRAGMA journal_mode = WAL;")
        _ = execLocked("PRAGMA synchronous = NORMAL;")

        let schema = """
        CREATE TABLE IF NOT EXISTS stats_containers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            container_id TEXT NOT NULL UNIQUE
        );

        CREATE TABLE IF NOT EXISTS stats_raw (
            container_key INTEGER NOT NULL,
            t INTEGER NOT NULL,
            cpu_bp INTEGER,
            mem_bytes INTEGER NOT NULL,
            mem_limit INTEGER,
            net_rx INTEGER,
            net_tx INTEGER,
            blk_read INTEGER,
            blk_write INTEGER,
            pids INTEGER,
            PRIMARY KEY (container_key, t)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_raw_t ON stats_raw (t);

        CREATE TABLE IF NOT EXISTS stats_1m (
            container_key INTEGER NOT NULL,
            t INTEGER NOT NULL,
            samples INTEGER NOT NULL,
            cpu_avg_bp INTEGER,
            cpu_max_bp INTEGER,
            mem_avg INTEGER NOT NULL,
            mem_max INTEGER NOT NULL,
            mem_limit INTEGER,
            net_rx_bps INTEGER,
            net_tx_bps INTEGER,
            blk_read_bps INTEGER,
            blk_write_bps INTEGER,
            pids_avg INTEGER,
            pids_max INTEGER,
            PRIMARY KEY (container_key, t)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_1m_t ON stats_1m (t);

        CREATE TABLE IF NOT EXISTS stats_5m (
            container_key INTEGER NOT NULL,
            t INTEGER NOT NULL,
            samples INTEGER NOT NULL,
            cpu_avg_bp INTEGER,
            cpu_max_bp INTEGER,
            mem_avg INTEGER NOT NULL,
            mem_max INTEGER NOT NULL,
            mem_limit INTEGER,
            net_rx_bps INTEGER,
            net_tx_bps INTEGER,
            blk_read_bps INTEGER,
            blk_write_bps INTEGER,
            pids_avg INTEGER,
            pids_max INTEGER,
            PRIMARY KEY (container_key, t)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_5m_t ON stats_5m (t);

        CREATE TABLE IF NOT EXISTS stats_events (
            container_key INTEGER NOT NULL,
            t INTEGER NOT NULL,
            kind INTEGER NOT NULL,
            val INTEGER,
            dur INTEGER,
            peak INTEGER,
            PRIMARY KEY (container_key, t, kind)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_stats_events_t ON stats_events (t);

        CREATE TABLE IF NOT EXISTS stats_runs (
            container_key INTEGER NOT NULL,
            created INTEGER NOT NULL,
            PRIMARY KEY (container_key, created)
        ) WITHOUT ROWID;
        """
        guard execLocked(schema),
              execLocked("PRAGMA user_version = \(Self.schemaVersion);"),
              prepareStatementsLocked() else {
            closeLocked(checkpointMode: nil)
            return false
        }
        return true
    }

    private func prepareStatementsLocked() -> Bool {
        guard let db else { return false }
        finalizeStatementsLocked()

        func prepare(_ sql: String, into target: inout OpaquePointer?) -> Bool {
            sqlite3_prepare_v2(db, sql, -1, &target, nil) == SQLITE_OK
        }

        let ok = prepare("SELECT id FROM stats_containers WHERE container_id = ?1;", into: &stmtSelectContainerKey)
            && prepare("INSERT OR IGNORE INTO stats_containers (container_id) VALUES (?1);", into: &stmtInsertContainerKey)
            && prepare("""
                INSERT OR REPLACE INTO stats_raw (
                    container_key, t, cpu_bp, mem_bytes, mem_limit, net_rx, net_tx, blk_read, blk_write, pids
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
                """, into: &stmtInsertRaw)
            && prepare("""
                SELECT t, cpu_bp, mem_bytes, mem_limit, net_rx, net_tx, blk_read, blk_write, pids
                FROM stats_raw
                WHERE container_key = ?1 AND t >= ?2 AND t < ?3
                ORDER BY t ASC;
                """, into: &stmtSelectRawRange)
            && prepare("""
                INSERT OR REPLACE INTO stats_1m (
                    container_key, t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                    net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14);
                """, into: &stmtUpsert1m)
            && prepare("""
                INSERT OR REPLACE INTO stats_5m (
                    container_key, t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                    net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
                )
                SELECT
                    container_key,
                    (t / 300) * 300 AS b_start,
                    SUM(samples),
                    CASE WHEN SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN CAST(cpu_avg_bp AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    MAX(cpu_max_bp),
                    CAST(ROUND(SUM(CAST(mem_avg AS REAL) * samples) / SUM(samples)) AS INTEGER),
                    MAX(mem_max),
                    MAX(mem_limit),
                    CASE WHEN SUM(CASE WHEN net_rx_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN net_rx_bps IS NOT NULL THEN CAST(net_rx_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN net_rx_bps IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    CASE WHEN SUM(CASE WHEN net_tx_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN net_tx_bps IS NOT NULL THEN CAST(net_tx_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN net_tx_bps IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    CASE WHEN SUM(CASE WHEN blk_read_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN blk_read_bps IS NOT NULL THEN CAST(blk_read_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN blk_read_bps IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    CASE WHEN SUM(CASE WHEN blk_write_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN blk_write_bps IS NOT NULL THEN CAST(blk_write_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN blk_write_bps IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    CASE WHEN SUM(CASE WHEN pids_avg IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN CAST(ROUND(SUM(CASE WHEN pids_avg IS NOT NULL THEN CAST(pids_avg AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN pids_avg IS NOT NULL THEN samples ELSE 0 END)) AS INTEGER)
                         ELSE NULL END,
                    MAX(pids_max)
                FROM stats_1m
                WHERE t < ?1 AND t >= ?2
                GROUP BY container_key, b_start;
                """, into: &stmtRollup1mTo5m)
            && prepare("DELETE FROM stats_raw WHERE t < ?1;", into: &stmtPruneRaw)
            && prepare("DELETE FROM stats_1m WHERE t < ?1;", into: &stmtPrune1m)
            && prepare("DELETE FROM stats_5m WHERE t < ?1;", into: &stmtPrune5m)
            && prepare("DELETE FROM stats_events WHERE t < ?1 AND (t + COALESCE(dur, 0)) < ?1;", into: &stmtPruneEvents)
            && prepare("""
                DELETE FROM stats_containers
                WHERE NOT EXISTS (SELECT 1 FROM stats_raw WHERE stats_raw.container_key = stats_containers.id)
                  AND NOT EXISTS (SELECT 1 FROM stats_1m WHERE stats_1m.container_key = stats_containers.id)
                  AND NOT EXISTS (SELECT 1 FROM stats_5m WHERE stats_5m.container_key = stats_containers.id)
                  AND NOT EXISTS (SELECT 1 FROM stats_events WHERE stats_events.container_key = stats_containers.id);
                """, into: &stmtPruneContainers)
            && prepare("""
                SELECT
                    (t / ?1) * ?1 AS b_start,
                    SUM(samples) AS cnt,
                    CASE WHEN SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN CAST(cpu_avg_bp AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN cpu_avg_bp IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS cpu_bp_avg,
                    MAX(cpu_max_bp) AS cpu_bp_max,
                    CAST(ROUND(SUM(CAST(mem_avg AS REAL) * samples) / SUM(samples)) AS INTEGER) AS mem_avg,
                    MAX(mem_max) AS mem_max,
                    MAX(mem_limit) AS mem_limit,
                    CASE WHEN SUM(CASE WHEN net_rx_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN net_rx_bps IS NOT NULL THEN CAST(net_rx_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN net_rx_bps IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS rx_avg,
                    CASE WHEN SUM(CASE WHEN net_tx_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN net_tx_bps IS NOT NULL THEN CAST(net_tx_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN net_tx_bps IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS tx_avg,
                    CASE WHEN SUM(CASE WHEN blk_read_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN blk_read_bps IS NOT NULL THEN CAST(blk_read_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN blk_read_bps IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS br_avg,
                    CASE WHEN SUM(CASE WHEN blk_write_bps IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN blk_write_bps IS NOT NULL THEN CAST(blk_write_bps AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN blk_write_bps IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS bw_avg,
                    CASE WHEN SUM(CASE WHEN pids_avg IS NOT NULL THEN samples ELSE 0 END) > 0
                         THEN SUM(CASE WHEN pids_avg IS NOT NULL THEN CAST(pids_avg AS REAL) * samples ELSE 0 END)
                              / SUM(CASE WHEN pids_avg IS NOT NULL THEN samples ELSE 0 END)
                         ELSE NULL END AS pids_avg,
                    MAX(pids_max) AS pids_max
                FROM (
                    SELECT t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                           net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
                    FROM stats_5m
                    WHERE container_key = ?2 AND t >= ?3 AND t <= ?4
                    UNION ALL
                    SELECT t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                           net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
                    FROM stats_1m
                    WHERE container_key = ?2 AND t >= ?3 AND t <= ?4
                )
                GROUP BY b_start
                ORDER BY b_start ASC;
                """, into: &stmtQueryDownsampled)
            && prepare("""
                SELECT t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                       net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
                FROM stats_1m
                WHERE container_key = ?1 AND t >= ?2 AND t <= ?3
                ORDER BY t ASC;
                """, into: &stmtQuery1mExactRange)
            && prepare("SELECT MAX(t) FROM stats_raw WHERE container_key = ?1;", into: &stmtMaxRawTime)
            && prepare("SELECT MAX(t) FROM stats_1m WHERE container_key = ?1;", into: &stmtMax1mTime)
            && prepare("SELECT MAX(t) FROM stats_5m WHERE container_key = ?1;", into: &stmtMax5mTime)
            && prepare("""
                INSERT OR REPLACE INTO stats_events (
                    container_key, t, kind, val, dur, peak
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6);
                """, into: &stmtInsertEvent)
            && prepare("""
                SELECT t, kind, val, dur, peak
                FROM stats_events
                WHERE container_key = ?1 AND (t + COALESCE(dur, 0)) >= ?2 AND t <= ?3
                ORDER BY t ASC, kind ASC;
                """, into: &stmtSelectEventsRange)
            && prepare("INSERT OR IGNORE INTO stats_runs (container_key, created) VALUES (?1, ?2);", into: &stmtInsertRun)
            // Runs older than the retention go, except each container's newest one (it still names the current run).
            && prepare("""
                DELETE FROM stats_runs
                WHERE created < ?1
                  AND created < (SELECT MAX(r.created) FROM stats_runs r WHERE r.container_key = stats_runs.container_key);
                """, into: &stmtPruneRuns)
            && prepare("""
                DELETE FROM stats_runs
                WHERE NOT EXISTS (SELECT 1 FROM stats_containers WHERE stats_containers.id = stats_runs.container_key);
                """, into: &stmtPruneOrphanRuns)

        if !ok { finalizeStatementsLocked() }
        return ok
    }

    private func finalizeStatementsLocked() {
        let stmts: [OpaquePointer?] = [
            stmtSelectContainerKey, stmtInsertContainerKey, stmtInsertRaw, stmtSelectRawRange,
            stmtUpsert1m, stmtRollup1mTo5m, stmtPruneRaw, stmtPrune1m, stmtPrune5m, stmtPruneEvents,
            stmtPruneContainers, stmtQueryDownsampled, stmtQuery1mExactRange,
            stmtMaxRawTime, stmtMax1mTime, stmtMax5mTime, stmtInsertEvent, stmtSelectEventsRange,
            stmtInsertRun, stmtPruneRuns, stmtPruneOrphanRuns
        ]
        for stmt in stmts {
            if let stmt { sqlite3_finalize(stmt) }
        }
        stmtSelectContainerKey = nil; stmtInsertContainerKey = nil; stmtInsertRaw = nil
        stmtSelectRawRange = nil; stmtUpsert1m = nil; stmtRollup1mTo5m = nil
        stmtPruneRaw = nil; stmtPrune1m = nil; stmtPrune5m = nil; stmtPruneEvents = nil
        stmtPruneContainers = nil; stmtQueryDownsampled = nil; stmtQuery1mExactRange = nil
        stmtMaxRawTime = nil; stmtMax1mTime = nil; stmtMax5mTime = nil
        stmtInsertEvent = nil; stmtSelectEventsRange = nil
        stmtInsertRun = nil; stmtPruneRuns = nil; stmtPruneOrphanRuns = nil
    }

    private func closeLocked(checkpointMode: Int32?) {
        if let mode = checkpointMode {
            checkpointLocked(mode: mode)
        }
        finalizeStatementsLocked()
        containerKeyCache.removeAll(keepingCapacity: false)
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    @discardableResult
    private func execLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func checkpointLocked(mode: Int32) {
        guard let db else { return }
        sqlite3_wal_checkpoint_v2(db, nil, mode, nil, nil)
    }

    private func scalarIntLocked(_ sql: String) -> Int? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    // MARK: - Container Integer Key Lookup

    private func lookupContainerKeyLocked(_ containerID: String) -> Int64? {
        if let cached = containerKeyCache[containerID] { return cached }
        guard let stmt = stmtSelectContainerKey else { return nil }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        bindText(stmt, index: 1, value: containerID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let key = sqlite3_column_int64(stmt, 0)
        containerKeyCache[containerID] = key
        return key
    }

    private func ensureContainerKeyLocked(_ containerID: String) -> Int64? {
        if let existing = lookupContainerKeyLocked(containerID) { return existing }
        guard let insert = stmtInsertContainerKey else { return nil }
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        bindText(insert, index: 1, value: containerID)
        guard sqlite3_step(insert) == SQLITE_DONE else { return nil }
        return lookupContainerKeyLocked(containerID)
    }

    // MARK: - Batched Flush, Tiered Rollup, Pruning & Incremental Vacuum

    private struct BucketKey: Hashable {
        let containerID: String
        let containerKey: Int64
        let bucketStart: Int64
    }

    private func flushLocked(now: Date, retention: StatsRetention, allowPrune: Bool = true) {
        guard openIfNeededLocked() else { return }

        var didWrite = false
        if !buffer.isEmpty || !eventBuffer.isEmpty || !runBuffer.isEmpty {
            let batch = buffer
            let eventsBatch = Array(eventBuffer.values)
            let runsBatch = runBuffer
            if execLocked("BEGIN IMMEDIATE TRANSACTION;") {
                var touched: Set<BucketKey> = []
                let samplesOK = batch.isEmpty || insertRawBatchLocked(batch, touched: &touched)
                let eventsOK = eventsBatch.isEmpty || insertEventsBatchLocked(eventsBatch)
                let runsOK = runsBatch.isEmpty || insertRunsLocked(runsBatch)
                if samplesOK && eventsOK && runsOK {
                    if !touched.isEmpty {
                        upsertMinuteBucketsLocked(touched)
                    }
                    if execLocked("COMMIT;") {
                        buffer.removeAll(keepingCapacity: true)
                        eventBuffer.removeAll(keepingCapacity: true)
                        for run in runsBatch { recordedRuns[run.containerID] = max(recordedRuns[run.containerID] ?? run.created, run.created) }
                        runBuffer.removeAll(keepingCapacity: true)
                        lastFlush = now
                        didWrite = true
                    } else {
                        _ = execLocked("ROLLBACK;")
                    }
                } else {
                    _ = execLocked("ROLLBACK;")
                }
            }
            // Bound memory if repeated disk errors prevent committing.
            let maxRetained = maxBufferedSamples * 2
            if buffer.count > maxRetained {
                buffer.removeFirst(buffer.count - maxRetained)
            }
            if eventBuffer.count > 500 {
                eventBuffer.removeAll(keepingCapacity: true)
            }
            if runBuffer.count > 500 {
                runBuffer.removeAll(keepingCapacity: true)
            }
        }

        let didPrune: Bool
        if allowPrune && retention.isEnabled && now.timeIntervalSince(lastPrune) >= StatsRetention.pruneIntervalSeconds {
            rollupAndPruneLocked(now: now, retention: retention)
            didPrune = true
        } else {
            didPrune = false
        }

        if didWrite || didPrune {
            checkpointLocked(mode: SQLITE_CHECKPOINT_PASSIVE)
        }
    }

    private func insertRawBatchLocked(_ batch: [StatsSample], touched: inout Set<BucketKey>) -> Bool {
        guard let stmt = stmtInsertRaw else { return false }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        for sample in batch {
            guard let key = ensureContainerKeyLocked(sample.containerID) else { return false }
            let sec = Int64(sample.timestamp.timeIntervalSince1970.rounded())

            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, key)
            sqlite3_bind_int64(stmt, 2, sec)
            bindOptionalCPUBasisPoints(stmt, index: 3, percent: sample.cpuPercent)
            sqlite3_bind_int64(stmt, 4, clampToInt64(sample.memoryUsageBytes))
            bindOptionalUInt64(stmt, index: 5, value: sample.memoryLimitBytes)
            bindOptionalUInt64(stmt, index: 6, value: sample.networkRxBytes)
            bindOptionalUInt64(stmt, index: 7, value: sample.networkTxBytes)
            bindOptionalUInt64(stmt, index: 8, value: sample.blockReadBytes)
            bindOptionalUInt64(stmt, index: 9, value: sample.blockWriteBytes)
            bindOptionalUInt64(stmt, index: 10, value: sample.numProcesses)
            if sqlite3_step(stmt) != SQLITE_DONE { return false }

            touched.insert(BucketKey(
                containerID: sample.containerID,
                containerKey: key,
                bucketStart: (sec / 60) * 60
            ))
        }
        return true
    }

    private func insertRunsLocked(_ runs: Set<RunKey>) -> Bool {
        guard let stmt = stmtInsertRun else { return false }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        for run in runs {
            guard let key = ensureContainerKeyLocked(run.containerID) else { return false }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, key)
            sqlite3_bind_int64(stmt, 2, run.created)
            if sqlite3_step(stmt) != SQLITE_DONE { return false }
        }
        return true
    }

    private func upsertMinuteBucketsLocked(_ keys: Set<BucketKey>) {
        guard let stmt = stmtUpsert1m, !keys.isEmpty else { return }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        for key in keys {
            let contextStart = key.bucketStart - Int64(StatsHistory.defaultMaxRateGap)
            let bucketEnd = key.bucketStart + 60
            let samples = fetchRawLocked(containerID: key.containerID, containerKey: key.containerKey, from: contextStart, to: bucketEnd)
            guard let bucket = StatsHistory.rollupMinute(
                containerID: key.containerID,
                bucketStart: key.bucketStart,
                samplesIncludingContext: samples
            ) else { continue }

            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, key.containerKey)
            sqlite3_bind_int64(stmt, 2, bucket.bucketStart)
            sqlite3_bind_int64(stmt, 3, Int64(bucket.sampleCount))
            bindOptionalCPUBasisPoints(stmt, index: 4, percent: bucket.cpuAvg)
            bindOptionalCPUBasisPoints(stmt, index: 5, percent: bucket.cpuMax)
            sqlite3_bind_int64(stmt, 6, clampToInt64(bucket.memoryAvgBytes))
            sqlite3_bind_int64(stmt, 7, clampToInt64(bucket.memoryMaxBytes))
            bindOptionalUInt64(stmt, index: 8, value: bucket.memoryLimitBytes)
            bindOptionalRateInt64(stmt, index: 9, value: bucket.netRxRateAvg)
            bindOptionalRateInt64(stmt, index: 10, value: bucket.netTxRateAvg)
            bindOptionalRateInt64(stmt, index: 11, value: bucket.blockReadRateAvg)
            bindOptionalRateInt64(stmt, index: 12, value: bucket.blockWriteRateAvg)
            bindOptionalRateInt64(stmt, index: 13, value: bucket.pidsAvg)
            bindOptionalUInt64(stmt, index: 14, value: bucket.pidsMax)
            _ = sqlite3_step(stmt)
        }
    }

    /// Hourly tiering & pruning:
    /// 1) Rolls up `stats_1m` older than 24 h into `stats_5m` (if within retention),
    /// 2) Prunes `stats_raw` (> 24 h), `stats_1m` (> 24 h), `stats_5m` (> retention), old runs, and orphan container keys,
    /// 3) Runs `PRAGMA incremental_vacuum` to reclaim freed pages without blocking the whole DB.
    private func rollupAndPruneLocked(now: Date, retention: StatsRetention) {
        guard openIfNeededLocked() else { return }
        lastPrune = now
        guard retention.isEnabled else { return }

        let rawCutoff = Int64(floor(retention.rawCutoff(now: now).timeIntervalSince1970))
        let retentionCutoff = Int64(floor(retention.rollupCutoff(now: now).timeIntervalSince1970))
        // If retention is <= 1 day, everything older than retentionCutoff is pruned directly without needing 5m rows.
        let minuteCutoff = max(retentionCutoff, retention.minuteTierCutoffEpoch(now: now))

        guard execLocked("BEGIN IMMEDIATE TRANSACTION;") else { return }

        if minuteCutoff > retentionCutoff, let rollup = stmtRollup1mTo5m {
            sqlite3_reset(rollup)
            sqlite3_clear_bindings(rollup)
            sqlite3_bind_int64(rollup, 1, minuteCutoff)
            sqlite3_bind_int64(rollup, 2, retentionCutoff)
            _ = sqlite3_step(rollup)
            sqlite3_reset(rollup)
        }

        if let pruneRaw = stmtPruneRaw {
            sqlite3_reset(pruneRaw); sqlite3_clear_bindings(pruneRaw)
            sqlite3_bind_int64(pruneRaw, 1, rawCutoff)
            _ = sqlite3_step(pruneRaw)
            sqlite3_reset(pruneRaw)
        }
        if let prune1m = stmtPrune1m {
            sqlite3_reset(prune1m); sqlite3_clear_bindings(prune1m)
            sqlite3_bind_int64(prune1m, 1, minuteCutoff)
            _ = sqlite3_step(prune1m)
            sqlite3_reset(prune1m)
        }
        if let prune5m = stmtPrune5m {
            sqlite3_reset(prune5m); sqlite3_clear_bindings(prune5m)
            sqlite3_bind_int64(prune5m, 1, retentionCutoff)
            _ = sqlite3_step(prune5m)
            sqlite3_reset(prune5m)
        }
        if let pruneEvents = stmtPruneEvents {
            sqlite3_reset(pruneEvents); sqlite3_clear_bindings(pruneEvents)
            sqlite3_bind_int64(pruneEvents, 1, retentionCutoff)
            _ = sqlite3_step(pruneEvents)
            sqlite3_reset(pruneEvents)
        }
        if let pruneRuns = stmtPruneRuns {
            sqlite3_reset(pruneRuns); sqlite3_clear_bindings(pruneRuns)
            sqlite3_bind_int64(pruneRuns, 1, retentionCutoff)
            _ = sqlite3_step(pruneRuns)
            sqlite3_reset(pruneRuns)
        }
        if let pruneContainers = stmtPruneContainers {
            sqlite3_reset(pruneContainers)
            _ = sqlite3_step(pruneContainers)
            sqlite3_reset(pruneContainers)
            containerKeyCache.removeAll(keepingCapacity: true)
        }
        if let pruneOrphanRuns = stmtPruneOrphanRuns {
            sqlite3_reset(pruneOrphanRuns)
            _ = sqlite3_step(pruneOrphanRuns)
            sqlite3_reset(pruneOrphanRuns)
            // Written again on the next sample (INSERT OR IGNORE), so a pruned run is never lost for a live container.
            recordedRuns.removeAll(keepingCapacity: true)
        }

        _ = execLocked("COMMIT;")
        _ = execLocked("PRAGMA incremental_vacuum;")
        checkpointLocked(mode: SQLITE_CHECKPOINT_TRUNCATE)
    }

    // MARK: - Queries

    private func queryLocked(containerID: String, range: StatsTimeRange, now: Date) -> StatsSeries {
        let startDate = now.addingTimeInterval(-range.duration)
        let endDate = now
        let bufferedForTarget = buffer.filter { $0.containerID == containerID }

        guard openIfNeededLocked(), let containerKey = lookupContainerKeyLocked(containerID) else {
            if bufferedForTarget.isEmpty { return .empty(range: range, now: now) }
            return StatsHistory.buildSeries(fromRaw: bufferedForTarget, range: range, startDate: startDate, endDate: endDate)
        }

        let startEpoch = Int64(floor(startDate.timeIntervalSince1970))
        let endEpoch = Int64(ceil(endDate.timeIntervalSince1970))

        if range == .live || range == .oneHour {
            let lookbackEpoch = startEpoch - Int64(StatsHistory.defaultMaxRateGap)
            var raw = fetchRawLocked(containerID: containerID, containerKey: containerKey, from: lookbackEpoch, to: endEpoch + 1)
            if !bufferedForTarget.isEmpty {
                raw = mergeRawSamples(persisted: raw, buffered: bufferedForTarget)
            }
            if !raw.isEmpty {
                return StatsHistory.buildSeries(fromRaw: raw, range: range, startDate: startDate, endDate: endDate)
            }
            let fallbackBuckets = fetchDownsampledBucketsLocked(
                containerID: containerID,
                containerKey: containerKey,
                from: startEpoch - 60,
                to: endEpoch,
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
            containerKey: containerKey,
            from: startEpoch - stride,
            to: endEpoch,
            stride: stride
        )

        if !bufferedForTarget.isEmpty, let earliestBuffered = bufferedForTarget.map(\.timestamp).min() {
            let earliestBufferedMinute = StatsHistory.minuteBucketStart(for: earliestBuffered)
            let contextStart = Int64(floor(earliestBuffered.timeIntervalSince1970)) - Int64(StatsHistory.defaultMaxRateGap)
            let contextRaw = fetchRawLocked(containerID: containerID, containerKey: containerKey, from: contextStart, to: endEpoch + 1)
            let mergedRaw = mergeRawSamples(persisted: contextRaw, buffered: bufferedForTarget)
            // Context lookback samples are ONLY for boundary rate derivation; never overwrite persisted minutes earlier than `earliestBufferedMinute`.
            let bufferedBuckets = StatsHistory.rollupAllMinutes(containerID: containerID, samples: mergedRaw)
                .filter { $0.bucketStart >= earliestBufferedMinute }
            if let minAligned = bufferedBuckets.map({ ($0.bucketStart / stride) * stride }).min() {
                buckets.removeAll { $0.bucketStart >= minAligned }
                let tailPersisted = fetchExact1mLocked(
                    containerID: containerID,
                    containerKey: containerKey,
                    from: max(startEpoch, minAligned),
                    to: endEpoch
                )
                var mergedTail: [Int64: StatsMinuteBucket] = [:]
                for b in tailPersisted where b.bucketStart >= minAligned { mergedTail[b.bucketStart] = b }
                for b in bufferedBuckets where b.bucketStart >= earliestBufferedMinute { mergedTail[b.bucketStart] = b }
                buckets.append(contentsOf: mergedTail.values)
            }
        }

        return StatsHistory.buildSeries(fromBuckets: buckets, range: range, startDate: startDate, endDate: endDate)
    }

    private func insertEventsBatchLocked(_ batch: [ResourceEvent]) -> Bool {
        guard let stmt = stmtInsertEvent else { return false }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        for event in batch {
            guard let key = ensureContainerKeyLocked(event.containerID) else { return false }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, key)
            sqlite3_bind_int64(stmt, 2, event.epochSeconds)
            sqlite3_bind_int64(stmt, 3, Int64(event.kind.rawValue))
            if let code = event.exitCode {
                sqlite3_bind_int64(stmt, 4, Int64(code))
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            if let dur = event.durationSeconds {
                sqlite3_bind_int64(stmt, 5, Int64(max(0, dur)))
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            if let peak = event.peakValue {
                sqlite3_bind_int64(stmt, 6, peak)
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            if sqlite3_step(stmt) != SQLITE_DONE { return false }
        }
        return true
    }

    private func queryEventsLocked(containerID: String, from startDate: Date, to endDate: Date) -> [ResourceEvent] {
        let startEpoch = Int64(floor(startDate.timeIntervalSince1970))
        let endEpoch = Int64(ceil(endDate.timeIntervalSince1970))

        var byID: [String: ResourceEvent] = [:]

        if openIfNeededLocked(), let key = lookupContainerKeyLocked(containerID), let stmt = stmtSelectEventsRange {
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            sqlite3_bind_int64(stmt, 1, key)
            sqlite3_bind_int64(stmt, 2, startEpoch)
            sqlite3_bind_int64(stmt, 3, endEpoch)

            while sqlite3_step(stmt) == SQLITE_ROW {
                let t = sqlite3_column_int64(stmt, 0)
                let kindRaw = Int32(sqlite3_column_int64(stmt, 1))
                guard let kind = ResourceEventKind(rawValue: kindRaw) else { continue }
                let exitCode: Int32? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Int32(clamping: sqlite3_column_int64(stmt, 2))
                let dur: Int? = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int(max(0, sqlite3_column_int64(stmt, 3)))
                let peak: Int64? = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 4)
                let ev = ResourceEvent(
                    containerID: containerID,
                    timestamp: Date(timeIntervalSince1970: TimeInterval(t)),
                    kind: kind,
                    exitCode: exitCode,
                    durationSeconds: dur,
                    peakValue: peak
                )
                byID[ev.id] = ev
            }
        }

        // Merge any buffered (not yet flushed) events overlapping `[startEpoch, endEpoch]`.
        for ev in eventBuffer.values where ev.containerID == containerID {
            let evEnd = ev.epochSeconds + Int64(max(0, ev.durationSeconds ?? 0))
            if evEnd >= startEpoch && ev.epochSeconds <= endEpoch {
                byID[ev.id] = ev
            }
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            return lhs.kind.rawValue < rhs.kind.rawValue
        }
    }

    private func mergeRawSamples(persisted: [StatsSample], buffered: [StatsSample]) -> [StatsSample] {
        var bySec: [Int64: StatsSample] = [:]
        bySec.reserveCapacity(persisted.count + buffered.count)
        for s in persisted { bySec[Int64(s.timestamp.timeIntervalSince1970.rounded())] = s }
        for s in buffered { bySec[Int64(s.timestamp.timeIntervalSince1970.rounded())] = s }
        return bySec.values.sorted { $0.timestamp < $1.timestamp }
    }

    private func fetchRawLocked(containerID: String, containerKey: Int64, from startEpoch: Int64, to exclusiveEndEpoch: Int64) -> [StatsSample] {
        guard let stmt = stmtSelectRawRange else { return [] }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        sqlite3_bind_int64(stmt, 1, containerKey)
        sqlite3_bind_int64(stmt, 2, startEpoch)
        sqlite3_bind_int64(stmt, 3, exclusiveEndEpoch)

        var rows: [StatsSample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let t = sqlite3_column_int64(stmt, 0)
            let cpuPercent = readOptionalInt64AsDouble(stmt, index: 1).map { $0 / 100.0 }
            let mem = UInt64(max(0, sqlite3_column_int64(stmt, 2)))
            rows.append(StatsSample(
                containerID: containerID,
                timestamp: Date(timeIntervalSince1970: TimeInterval(t)),
                cpuPercent: cpuPercent,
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

    private func fetchDownsampledBucketsLocked(
        containerID: String,
        containerKey: Int64,
        from startEpoch: Int64,
        to endEpoch: Int64,
        stride: Int64
    ) -> [StatsMinuteBucket] {
        guard let stmt = stmtQueryDownsampled else { return [] }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        sqlite3_bind_int64(stmt, 1, max(Int64(60), stride))
        sqlite3_bind_int64(stmt, 2, containerKey)
        sqlite3_bind_int64(stmt, 3, startEpoch)
        sqlite3_bind_int64(stmt, 4, endEpoch)

        var rows: [StatsMinuteBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(StatsMinuteBucket(
                containerID: containerID,
                bucketStart: sqlite3_column_int64(stmt, 0),
                sampleCount: max(1, Int(sqlite3_column_int64(stmt, 1))),
                cpuAvg: readOptionalDouble(stmt, index: 2).map { $0 / 100.0 },
                cpuMax: readOptionalInt64AsDouble(stmt, index: 3).map { $0 / 100.0 },
                memoryAvgBytes: UInt64(max(0, sqlite3_column_int64(stmt, 4))),
                memoryMaxBytes: UInt64(max(0, sqlite3_column_int64(stmt, 5))),
                memoryLimitBytes: readOptionalUInt64(stmt, index: 6),
                netRxRateAvg: readOptionalDouble(stmt, index: 7),
                netTxRateAvg: readOptionalDouble(stmt, index: 8),
                blockReadRateAvg: readOptionalDouble(stmt, index: 9),
                blockWriteRateAvg: readOptionalDouble(stmt, index: 10),
                pidsAvg: readOptionalDouble(stmt, index: 11),
                pidsMax: readOptionalUInt64(stmt, index: 12)
            ))
        }
        return rows
    }

    private func fetchExact1mLocked(containerID: String, containerKey: Int64, from startEpoch: Int64, to endEpoch: Int64) -> [StatsMinuteBucket] {
        guard let stmt = stmtQuery1mExactRange else { return [] }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        sqlite3_bind_int64(stmt, 1, containerKey)
        sqlite3_bind_int64(stmt, 2, startEpoch)
        sqlite3_bind_int64(stmt, 3, endEpoch)

        var rows: [StatsMinuteBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(StatsMinuteBucket(
                containerID: containerID,
                bucketStart: sqlite3_column_int64(stmt, 0),
                sampleCount: max(1, Int(sqlite3_column_int64(stmt, 1))),
                cpuAvg: readOptionalInt64AsDouble(stmt, index: 2).map { $0 / 100.0 },
                cpuMax: readOptionalInt64AsDouble(stmt, index: 3).map { $0 / 100.0 },
                memoryAvgBytes: UInt64(max(0, sqlite3_column_int64(stmt, 4))),
                memoryMaxBytes: UInt64(max(0, sqlite3_column_int64(stmt, 5))),
                memoryLimitBytes: readOptionalUInt64(stmt, index: 6),
                netRxRateAvg: readOptionalInt64AsDouble(stmt, index: 7),
                netTxRateAvg: readOptionalInt64AsDouble(stmt, index: 8),
                blockReadRateAvg: readOptionalInt64AsDouble(stmt, index: 9),
                blockWriteRateAvg: readOptionalInt64AsDouble(stmt, index: 10),
                pidsAvg: readOptionalInt64AsDouble(stmt, index: 11),
                pidsMax: readOptionalUInt64(stmt, index: 12)
            ))
        }
        return rows
    }

    private func latestTimestampLocked(containerID: String) -> Date? {
        var latest: Int64? = buffer
            .filter { $0.containerID == containerID }
            .map { Int64($0.timestamp.timeIntervalSince1970.rounded()) }
            .max()

        guard openIfNeededLocked(), let key = lookupContainerKeyLocked(containerID) else {
            return latest.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }

        for stmt in [stmtMaxRawTime, stmtMax1mTime, stmtMax5mTime] {
            guard let stmt else { continue }
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            sqlite3_bind_int64(stmt, 1, key)
            if sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                let value = sqlite3_column_int64(stmt, 0)
                latest = max(latest ?? value, value)
            }
        }
        return latest.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    private func fileFootprintBytesLocked() -> Int64 {
        let fm = FileManager.default
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        return paths.reduce(Int64(0)) { sum, path in
            let attrs = try? fm.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    // MARK: - Binding & Column Helpers

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        _ = value.withCString { cstr in
            sqlite3_bind_text(stmt, index, cstr, -1, Self.sqliteTransient)
        }
    }

    private func bindOptionalCPUBasisPoints(_ stmt: OpaquePointer, index: Int32, percent: Double?) {
        if let percent, percent.isFinite, percent >= 0 {
            let bp = (percent * 100.0).rounded()
            let clamped = bp >= Double(Int64.max) ? Int64.max : Int64(bp)
            sqlite3_bind_int64(stmt, index, max(0, clamped))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalUInt64(_ stmt: OpaquePointer, index: Int32, value: UInt64?) {
        if let value {
            sqlite3_bind_int64(stmt, index, clampToInt64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalRateInt64(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value, value.isFinite, value >= 0 {
            let rounded = value.rounded()
            let clamped = rounded >= Double(Int64.max) ? Int64.max : Int64(rounded)
            sqlite3_bind_int64(stmt, index, clamped)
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

    private func readOptionalInt64AsDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Double(sqlite3_column_int64(stmt, index))
    }

    private func clampToInt64(_ value: UInt64) -> Int64 {
        value > UInt64(Int64.max) ? Int64.max : Int64(value)
    }
}

extension StatsDatabase {
    /// When each container was last seen running in the stats history (its newest sample, bucket end or event),
    /// keyed by container id. Opens the file read-only and never creates or migrates it, so the `arca` command
    /// can read the app's history while the app writes. Empty when there is no readable history.
    public static func lastActivity(url: URL = defaultURL()) -> [String: Date] {
        guard let db = try? StatsHistoryReader.openReadOnly(url) else { return [:] }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT c.container_id, MAX(a.t) FROM stats_containers c JOIN (
                SELECT container_key AS k, MAX(t) AS t FROM stats_raw GROUP BY container_key
                UNION ALL SELECT container_key, MAX(t) + 60 FROM stats_1m GROUP BY container_key
                UNION ALL SELECT container_key, MAX(t) + 300 FROM stats_5m GROUP BY container_key
                UNION ALL SELECT container_key, MAX(t + COALESCE(dur, 0)) FROM stats_events GROUP BY container_key
            ) a ON a.k = c.id GROUP BY c.container_id;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { sqlite3_finalize(stmt); return [:] }
        defer { sqlite3_finalize(stmt) }
        var result: [String: Date] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let text = sqlite3_column_text(stmt, 0) else { continue }
            result[String(cString: text)] = Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 1)))
        }
        return result
    }
}
#endif
