#if canImport(SQLite3)
import Foundation
import SQLite3

/// Read-only access to the stats history the app writes (`StatsDatabase`), for the `arca` command. It opens the
/// file read-only and never creates, migrates or locks it for writing, so it can read while Arca records.
public final class StatsHistoryReader {
    private let db: OpaquePointer

    /// Nil when there is no history file or it can't be read.
    public convenience init?(url: URL = StatsDatabase.defaultURL()) {
        guard let handle = try? Self.openReadOnly(url) else { return nil }
        self.init(handle: handle)
    }

    private init(handle: OpaquePointer) {
        db = handle
    }

    /// Nil when there is no history file; throws when there is one that can't be read.
    public static func open(url: URL = StatsDatabase.defaultURL()) throws -> StatsHistoryReader? {
        guard let handle = try openReadOnly(url) else { return nil }
        return StatsHistoryReader(handle: handle)
    }

    /// Opens a stats database read-only. The database is in WAL mode, and a read-only connection can't create the
    /// `-shm` index the WAL needs: while Arca runs it exists, but after Arca quits (the last connection removes
    /// `-wal` and `-shm`) or for a copied file, every statement would fail. Then nothing writes the file, so it is
    /// opened as immutable instead. Nil when the file doesn't exist.
    static func openReadOnly(_ url: URL) throws -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var lastError = "unknown error"
        func attempt(_ name: String, _ flags: Int32) -> OpaquePointer? {
            var handle: OpaquePointer?
            let opened = sqlite3_open_v2(name, &handle, flags, nil)
            guard opened == SQLITE_OK, let handle else {
                if let handle { lastError = String(cString: sqlite3_errmsg(handle)) }
                sqlite3_close(handle)
                return nil
            }
            sqlite3_busy_timeout(handle, 2000)
            var stmt: OpaquePointer?
            let readable = sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM sqlite_master;", -1, &stmt, nil) == SQLITE_OK
                && sqlite3_step(stmt) == SQLITE_ROW
            if !readable { lastError = String(cString: sqlite3_errmsg(handle)) }
            sqlite3_finalize(stmt)
            if readable { return handle }
            sqlite3_close(handle)
            return nil
        }
        if let handle = attempt(url.path, SQLITE_OPEN_READONLY) { return handle }
        let encoded = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        if let handle = attempt("file:" + encoded + "?immutable=1", SQLITE_OPEN_READONLY | SQLITE_OPEN_URI) { return handle }
        throw ArcaError.message("could not read the stats history at \(url.path): \(lastError).")
    }

    deinit { sqlite3_close(db) }

    /// Every container name with stored history.
    public func containerIDs() -> [String] {
        var out: [String] = []
        query("SELECT container_id FROM stats_containers ORDER BY container_id;") { stmt in
            if let text = sqlite3_column_text(stmt, 0) { out.append(String(cString: text)) }
        }
        return out
    }

    /// The history of `containerID` in `[from, until]`, finest tiers included. Nil when the name has none at all.
    public func history(containerID: String, from: Date, until: Date) -> StatsHistorySet? {
        guard let key = key(for: containerID) else { return nil }
        let start = Int64(from.timeIntervalSince1970.rounded(.down))
        let end = Int64(until.timeIntervalSince1970.rounded(.up))
        var set = StatsHistorySet(containerID: containerID)

        var runs: [Date] = []
        if hasTable("stats_runs") {
            query("SELECT created FROM stats_runs WHERE container_key = ?1 ORDER BY created;", [key]) { stmt in
                runs.append(Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 0))))
            }
        }
        set.runs = runs

        // One earlier sample gives the first sample in the window its network and disk rates.
        let lookback = start - Int64(StatsHistory.defaultMaxRateGap)
        query("""
            SELECT t, cpu_bp, mem_bytes, mem_limit, net_rx, net_tx, blk_read, blk_write, pids
            FROM stats_raw WHERE container_key = ?1 AND t >= ?2 AND t <= ?3 ORDER BY t;
            """, [key, lookback, end]) { stmt in
            set.raw.append(StatsSample(
                containerID: containerID,
                timestamp: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 0))),
                cpuPercent: Self.optionalInt(stmt, 1).map { Double($0) / 100 },
                memoryUsageBytes: UInt64(max(0, sqlite3_column_int64(stmt, 2))),
                memoryLimitBytes: Self.optionalUInt(stmt, 3),
                networkRxBytes: Self.optionalUInt(stmt, 4), networkTxBytes: Self.optionalUInt(stmt, 5),
                blockReadBytes: Self.optionalUInt(stmt, 6), blockWriteBytes: Self.optionalUInt(stmt, 7),
                numProcesses: Self.optionalUInt(stmt, 8)))
        }
        set.minute = buckets(table: "stats_1m", containerID: containerID, key: key, from: start - 60, to: end)
        set.fiveMinute = buckets(table: "stats_5m", containerID: containerID, key: key, from: start - 300, to: end)

        // The newest raw sample; without one, the end of the newest bucket.
        query("""
            SELECT COALESCE(
                (SELECT MAX(t) FROM stats_raw WHERE container_key = ?1),
                (SELECT MAX(t) + 60 FROM stats_1m WHERE container_key = ?1),
                (SELECT MAX(t) + 300 FROM stats_5m WHERE container_key = ?1));
            """, [key]) { stmt in
            if let t = Self.optionalInt(stmt, 0) { set.lastSeen = Date(timeIntervalSince1970: TimeInterval(t)) }
        }
        return set
    }

    /// The largest memory use stored for a name since `since`, across all its runs, and the memory limit of its
    /// newest point (for `--memory auto`).
    public func memoryPeak(containerID: String, since: Date) -> (peak: UInt64, limit: UInt64?)? {
        guard let key = key(for: containerID) else { return nil }
        let start = Int64(since.timeIntervalSince1970.rounded(.down))
        var peak: UInt64?
        query("""
            SELECT MAX(m) FROM (
                SELECT MAX(mem_bytes) AS m FROM stats_raw WHERE container_key = ?1 AND t >= ?2
                UNION ALL SELECT MAX(mem_max) FROM stats_1m WHERE container_key = ?1 AND t >= ?2
                UNION ALL SELECT MAX(mem_max) FROM stats_5m WHERE container_key = ?1 AND t >= ?2);
            """, [key, start]) { stmt in
            peak = Self.optionalUInt(stmt, 0)
        }
        guard let peak else { return nil }
        var limit: UInt64?
        query("""
            SELECT mem_limit FROM (
                SELECT t, mem_limit FROM stats_raw WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL
                UNION ALL SELECT t, mem_limit FROM stats_1m WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL
                UNION ALL SELECT t, mem_limit FROM stats_5m WHERE container_key = ?1 AND t >= ?2 AND mem_limit IS NOT NULL)
            ORDER BY t DESC LIMIT 1;
            """, [key, start]) { stmt in
            limit = Self.optionalUInt(stmt, 0)
        }
        return (peak, limit)
    }

    // MARK: - SQLite helpers

    private func key(for containerID: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM stats_containers WHERE container_id = ?1;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { sqlite3_finalize(stmt); return nil }
        defer { sqlite3_finalize(stmt) }
        _ = containerID.withCString { sqlite3_bind_text(stmt, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    private func hasTable(_ name: String) -> Bool {
        var found = false
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { sqlite3_finalize(stmt); return false }
        defer { sqlite3_finalize(stmt) }
        _ = name.withCString { sqlite3_bind_text(stmt, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        found = sqlite3_step(stmt) == SQLITE_ROW
        return found
    }

    private func buckets(table: String, containerID: String, key: Int64, from: Int64, to: Int64) -> [StatsMinuteBucket] {
        var out: [StatsMinuteBucket] = []
        query("""
            SELECT t, samples, cpu_avg_bp, cpu_max_bp, mem_avg, mem_max, mem_limit,
                   net_rx_bps, net_tx_bps, blk_read_bps, blk_write_bps, pids_avg, pids_max
            FROM \(table) WHERE container_key = ?1 AND t >= ?2 AND t <= ?3 ORDER BY t;
            """, [key, from, to]) { stmt in
            func rate(_ index: Int32) -> Double? { Self.optionalInt(stmt, index).map { Double($0) } }
            out.append(StatsMinuteBucket(
                containerID: containerID, bucketStart: sqlite3_column_int64(stmt, 0),
                sampleCount: Int(max(1, sqlite3_column_int64(stmt, 1))),
                cpuAvg: Self.optionalInt(stmt, 2).map { Double($0) / 100 }, cpuMax: Self.optionalInt(stmt, 3).map { Double($0) / 100 },
                memoryAvgBytes: UInt64(max(0, sqlite3_column_int64(stmt, 4))), memoryMaxBytes: UInt64(max(0, sqlite3_column_int64(stmt, 5))),
                memoryLimitBytes: Self.optionalUInt(stmt, 6), netRxRateAvg: rate(7), netTxRateAvg: rate(8),
                blockReadRateAvg: rate(9), blockWriteRateAvg: rate(10), pidsAvg: rate(11), pidsMax: Self.optionalUInt(stmt, 12)))
        }
        return out
    }

    private func query(_ sql: String, _ bindings: [Int64] = [], row: (OpaquePointer) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { sqlite3_finalize(stmt); return }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in bindings.enumerated() { sqlite3_bind_int64(stmt, Int32(index + 1), value) }
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    }

    private static func optionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, index)
    }

    private static func optionalUInt(_ stmt: OpaquePointer, _ index: Int32) -> UInt64? {
        optionalInt(stmt, index).map { UInt64(max(0, $0)) }
    }
}
#endif
