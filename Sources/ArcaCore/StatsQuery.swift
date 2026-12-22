import Foundation

// `arca stats` (history reads) and `arca usage`: pure parsing, aggregation, summaries and formatting over the
// rows Arca's stats history keeps. Reading the database lives in `StatsHistoryReader`; everything here runs on
// Linux too, so it is covered by ArcaChecks.

/// Which stored tier a row comes from: raw 1 s samples (24 h), 1-minute buckets (24 h) or 5-minute buckets
/// (the rest of the retention).
public enum StatsTier: Int, Comparable, Sendable, CaseIterable {
    case raw = 0, minute, fiveMinute

    public var seconds: Int {
        switch self {
        case .raw: Int(StatsHistory.sampleIntervalSeconds)
        case .minute: 60
        case .fiveMinute: 300
        }
    }

    public var label: String {
        switch self {
        case .raw: "raw samples"
        case .minute: "1-minute averages"
        case .fiveMinute: "5-minute averages"
        }
    }

    public static func < (lhs: StatsTier, rhs: StatsTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One output row: a raw sample or a bucket of them. Averages are weighted by `samples` when rows merge.
public struct StatsRow: Equatable, Sendable {
    public var start: Date
    /// Seconds the row covers.
    public var seconds: Int
    public var samples: Int
    /// Seconds of samples behind the row, the weight of its averages and percentiles: a 1-second sample counts a
    /// tenth of a 10-second one (history from before 1 s sampling, or read while Arca fell back to `container stats`),
    /// so stretches sampled more often don't outweigh the rest.
    public var covered: Int
    /// The coarsest tier that went into the row.
    public var tier: StatsTier
    public var cpuAvg: Double?
    public var cpuMax: Double?
    public var memAvg: UInt64?
    public var memMax: UInt64?
    public var memLimit: UInt64?
    public var netRx: Double?
    public var netTx: Double?
    public var blkRead: Double?
    public var blkWrite: Double?
    public var pidsAvg: Double?
    public var pidsMax: UInt64?

    public init(start: Date, seconds: Int, samples: Int = 1, tier: StatsTier = .raw, cpuAvg: Double? = nil, cpuMax: Double? = nil,
                memAvg: UInt64? = nil, memMax: UInt64? = nil, memLimit: UInt64? = nil, netRx: Double? = nil, netTx: Double? = nil,
                blkRead: Double? = nil, blkWrite: Double? = nil, pidsAvg: Double? = nil, pidsMax: UInt64? = nil, covered: Int? = nil) {
        self.start = start; self.seconds = seconds; self.samples = max(1, samples); self.tier = tier
        // A bucket's samples were at most `maxRawSpacingSeconds` apart and can't cover more than the bucket.
        self.covered = max(1, covered ?? min(self.samples * Int(StatsHistory.maxRawSpacingSeconds), seconds))
        self.cpuAvg = cpuAvg; self.cpuMax = cpuMax ?? cpuAvg
        self.memAvg = memAvg; self.memMax = memMax ?? memAvg; self.memLimit = memLimit
        self.netRx = netRx; self.netTx = netTx; self.blkRead = blkRead; self.blkWrite = blkWrite
        self.pidsAvg = pidsAvg; self.pidsMax = pidsMax ?? pidsAvg.map { UInt64(max(0, $0.rounded())) }
    }

    public init(bucket: StatsMinuteBucket, tier: StatsTier) {
        self.init(start: Date(timeIntervalSince1970: TimeInterval(bucket.bucketStart)), seconds: tier.seconds,
                  samples: bucket.sampleCount, tier: tier, cpuAvg: bucket.cpuAvg, cpuMax: bucket.cpuMax,
                  memAvg: bucket.memoryAvgBytes, memMax: bucket.memoryMaxBytes, memLimit: bucket.memoryLimitBytes,
                  netRx: bucket.netRxRateAvg, netTx: bucket.netTxRateAvg, blkRead: bucket.blockReadRateAvg,
                  blkWrite: bucket.blockWriteRateAvg, pidsAvg: bucket.pidsAvg, pidsMax: bucket.pidsMax)
    }

    /// Raw samples (sorted or not) as one row each, with network and disk rates from consecutive counters. A row
    /// covers the time to the next sample (1 s normally, 10 s in older history or while Arca read `container stats`),
    /// at most `maxRawSpacingSeconds`.
    public static func rows(fromRaw samples: [StatsSample]) -> [StatsRow] {
        let points = StatsHistory.deriveRates(from: samples)
        let full = Int(StatsHistory.maxRawSpacingSeconds)
        func gap(_ a: Int, _ b: Int) -> Int {
            min(full, max(1, Int(points[b].timestamp.timeIntervalSince(points[a].timestamp).rounded())))
        }
        return points.indices.map { index in
            let point = points[index]
            let seconds = index + 1 < points.count ? gap(index, index + 1) : index > 0 ? gap(index - 1, index) : full
            return StatsRow(start: point.timestamp, seconds: seconds, tier: .raw, cpuAvg: point.cpuPercent,
                            memAvg: point.memoryUsageBytes, memLimit: point.memoryLimitBytes, netRx: point.networkRxRate,
                            netTx: point.networkTxRate, blkRead: point.blockReadRate, blkWrite: point.blockWriteRate,
                            pidsAvg: point.numProcesses, pidsMax: point.numProcessesPeak)
        }
    }

    public var end: Date { start.addingTimeInterval(TimeInterval(seconds)) }
}

/// Everything stored for one container name in a time window, finest tier first.
public struct StatsHistorySet: Equatable, Sendable {
    public var containerID: String
    /// Creation dates of the containers that had this name, oldest first (empty for history recorded before
    /// Arca kept them).
    public var runs: [Date]
    public var raw: [StatsSample]
    public var minute: [StatsMinuteBucket]
    public var fiveMinute: [StatsMinuteBucket]
    /// The newest point stored for this name, in or out of the window.
    public var lastSeen: Date?

    public init(containerID: String, runs: [Date] = [], raw: [StatsSample] = [], minute: [StatsMinuteBucket] = [],
                fiveMinute: [StatsMinuteBucket] = [], lastSeen: Date? = nil) {
        self.containerID = containerID; self.runs = runs.sorted(); self.raw = raw; self.minute = minute
        self.fiveMinute = fiveMinute; self.lastSeen = lastSeen
    }

    /// One row per stored point at the finest resolution there is for each moment: raw samples where they
    /// exist, 1-minute buckets before them, 5-minute buckets before those. A bucket that overlaps a finer
    /// tier is left out so no sample counts twice.
    public func finestRows() -> [StatsRow] {
        let rawRows = StatsRow.rows(fromRaw: raw)
        let rawStart = rawRows.first?.start
        let minuteRows = minute.map { StatsRow(bucket: $0, tier: .minute) }
            .filter { rawStart == nil || $0.end <= rawStart! }
            .sorted { $0.start < $1.start }
        let minuteStart = minuteRows.first?.start ?? rawStart
        let fiveRows = fiveMinute.map { StatsRow(bucket: $0, tier: .fiveMinute) }
            .filter { minuteStart == nil || $0.end <= minuteStart! }
            .sorted { $0.start < $1.start }
        return fiveRows + minuteRows + rawRows
    }

    /// The start of the run `selection` keeps, or nil for all of them.
    public func runStart(_ selection: StatsRunSelection) -> Date? {
        selection == .latest ? runs.last : nil
    }
}

/// `--run latest|all`: a container recreated under the same name keeps the name's history; `latest` reads only
/// the newest container's part of it.
public enum StatsRunSelection: String, Equatable, Sendable {
    case latest, all
}

/// Metric groups for `--fields`.
public enum StatsField: String, CaseIterable, Equatable, Sendable {
    case cpu, mem, net, blk, pids

    public static func parseList(_ text: String) throws -> [StatsField] {
        var out: [StatsField] = []
        for part in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !part.isEmpty {
            let name = ["memory": "mem", "network": "net", "disk": "blk", "block": "blk", "io": "blk", "procs": "pids"][part] ?? part
            guard let field = StatsField(rawValue: name) else {
                throw ArcaError.message("“\(part)” is not a field; use \(allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            if !out.contains(field) { out.append(field) }
        }
        guard !out.isEmpty else { throw ArcaError.message("--fields needs at least one of \(allCases.map(\.rawValue).joined(separator: ", ")).") }
        return out.sorted { allCases.firstIndex(of: $0)! < allCases.firstIndex(of: $1)! }
    }
}

public enum StatsOutputFormat: String, Equatable, Sendable {
    case table, csv, json
}

/// A `--since`/`--until` value: a duration back from now (`90m`, `24h`, `7d`) or a local date and time
/// (`2026-12-20`, `2026-12-20T10:00`, `2026-12-20 10:00:30`, `10:00` for today), or an ISO 8601 time with a zone.
public enum StatsTimeSpec: Equatable, Sendable {
    case ago(TimeInterval)
    case local(DateComponents)
    case instant(Date)

    public static func parse(_ text: String) -> StatsTimeSpec? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed == "now" { return .ago(0) }
        if let seconds = StatsQuery.parseDuration(trimmed) { return .ago(seconds) }
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let date = iso.date(from: trimmed) { return .instant(date) }
        }
        let pattern = #"^(?:(\d{4})-(\d{2})-(\d{2}))?(?:[T ]?(\d{1,2}):(\d{2})(?::(\d{2}))?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else { return nil }
        func group(_ index: Int) -> Int? {
            guard let range = Range(match.range(at: index), in: trimmed) else { return nil }
            return Int(trimmed[range])
        }
        var parts = DateComponents()
        parts.year = group(1); parts.month = group(2); parts.day = group(3)
        parts.hour = group(4); parts.minute = group(5); parts.second = group(6)
        // A bare date must be a whole date; a bare time must have hours and minutes.
        guard parts.year != nil || parts.hour != nil else { return nil }
        if parts.year != nil, !(1...12).contains(parts.month ?? 0) || !(1...31).contains(parts.day ?? 0) { return nil }
        if let hour = parts.hour, hour > 23 || (parts.minute ?? 0) > 59 || (parts.second ?? 0) > 59 { return nil }
        return .local(parts)
    }

    public func resolve(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .ago(let seconds): return now.addingTimeInterval(-seconds)
        case .instant(let date): return date
        case .local(var parts):
            if parts.year == nil {
                let today = calendar.dateComponents([.year, .month, .day], from: now)
                parts.year = today.year; parts.month = today.month; parts.day = today.day
            }
            parts.hour = parts.hour ?? 0; parts.minute = parts.minute ?? 0; parts.second = parts.second ?? 0
            parts.calendar = calendar; parts.timeZone = calendar.timeZone
            guard let date = calendar.date(from: parts),
                  calendar.component(.day, from: date) == parts.day else { return nil }
            return date
        }
    }
}

/// Options of `arca stats` when it reads history (with no history options it is `container stats`).
public struct StatsOptions: Equatable, Sendable {
    public var containers: [String] = []
    public var since: StatsTimeSpec?
    public var until: StatsTimeSpec?
    /// Row width in seconds; nil picks one (see `StatsQuery.autoEvery`).
    public var every: TimeInterval?
    public var format: StatsOutputFormat = .table
    public var fields: [StatsField] = StatsField.allCases
    /// Whether `--fields` was given (an overview of every container shows only cpu and mem otherwise).
    public var fieldsGiven = false
    public var summary = false
    public var run: StatsRunSelection = .latest
    /// Also read the exact peaks the kernel keeps in each running container (`memory.peak`, `pids.peak`).
    public var peak = false
    /// Read the engine directly every `interval` instead of the history.
    public var watch = false
    public var interval: TimeInterval = 2
    /// Stop watching (or recording) after this long.
    public var watchFor: TimeInterval?
    /// `--record 1s`: ask Arca to sample these containers every this many seconds into its history (faster than
    /// Settings → Stats history → Sample every).
    public var record: Int?
    /// `--record off`: end recordings (of the containers named, or all).
    public var recordOff = false

    public var isRecordRequest: Bool { record != nil || recordOff }

    public init() {}

    /// Options that make `arca stats` read history (or watch) rather than run `container stats`.
    public static let historyFlags: Set<String> = [
        "--since", "--until", "--every", "--summary", "--fields", "--run", "--peak", "--watch", "--interval", "--for", "--record",
    ]

    /// Whether these `stats` arguments are a history read. `--format csv` counts, since `container stats` has no csv.
    public static func wantsHistory(_ arguments: [String]) -> Bool {
        for (index, token) in arguments.enumerated() {
            let (flag, inline) = RunFlags.split(token)
            if historyFlags.contains(flag) { return true }
            if flag == "--format", (inline ?? (index + 1 < arguments.count ? arguments[index + 1] : "")) == "csv" { return true }
        }
        return false
    }

    public static func parse(_ arguments: [String]) throws -> StatsOptions {
        var options = StatsOptions()
        var i = 0
        func value(_ flag: String, _ inline: String?) throws -> String {
            if let inline { return inline }
            guard i + 1 < arguments.count else { throw ArcaError.message("\(flag) needs a value.") }
            i += 1
            return arguments[i]
        }
        func time(_ flag: String, _ text: String) throws -> StatsTimeSpec {
            guard let spec = StatsTimeSpec.parse(text) else {
                throw ArcaError.message("\(flag) takes a duration such as 90m, 24h or 7d, or a time such as 2026-12-20T10:00; “\(text)” is neither.")
            }
            return spec
        }
        func duration(_ flag: String, _ text: String) throws -> TimeInterval {
            guard let seconds = StatsQuery.parseDuration(text) else {
                throw ArcaError.message("\(flag) takes a duration such as 1s, 10s, 1m or 1h; “\(text)” isn't one.")
            }
            return seconds
        }
        while i < arguments.count {
            let token = arguments[i]
            if !token.hasPrefix("-") || token == "-" {
                if !options.containers.contains(token) { options.containers.append(token) }
                i += 1
                continue
            }
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "--since": options.since = try time(flag, try value(flag, inline))
            case "--until": options.until = try time(flag, try value(flag, inline))
            case "--every":
                let text = try value(flag, inline)
                options.every = text == "auto" ? nil : try duration(flag, text)
                if let every = options.every, every < 1 { throw ArcaError.message("--every is at least 1s.") }
            case "--format":
                let text = try value(flag, inline).lowercased()
                guard let format = StatsOutputFormat(rawValue: text) else { throw ArcaError.message("--format is table, csv or json.") }
                options.format = format
            case "--fields": options.fields = try StatsField.parseList(try value(flag, inline)); options.fieldsGiven = true
            case "--summary": options.summary = true
            case "--run":
                let text = try value(flag, inline).lowercased()
                guard let run = StatsRunSelection(rawValue: text) else { throw ArcaError.message("--run is latest or all.") }
                options.run = run
            case "--peak": options.peak = true
            case "--watch": options.watch = true
            case "--interval":
                options.interval = try duration(flag, try value(flag, inline))
                guard options.interval >= 1 else { throw ArcaError.message("--interval is at least 1s.") }
            case "--for": options.watchFor = try duration(flag, try value(flag, inline))
            case "--record":
                let text = try value(flag, inline).lowercased()
                if text == "off" || text == "stop" { options.recordOff = true; break }
                let seconds = try duration(flag, text)
                guard seconds.rounded() == seconds, StatsRecordings.intervals.contains(Int(seconds)) else {
                    throw ArcaError.message("--record takes 1s to 9s (and less than Arca's sampling interval), or off.")
                }
                options.record = Int(seconds)
            case "--no-stream": break
            default: throw ArcaError.message("arca stats doesn't know \(token). See arca stats --help.")
            }
            i += 1
        }
        if options.isRecordRequest {
            let others = arguments.contains { ["--since", "--until", "--every", "--summary", "--fields", "--run", "--peak", "--watch",
                                                "--interval", "--format"].contains(RunFlags.split($0).0) }
            if others { throw ArcaError.message("--record only takes container names and --for.") }
            if options.recordOff, options.watchFor != nil { throw ArcaError.message("--record off takes no --for.") }
            if options.record != nil, options.containers.isEmpty { throw ArcaError.message("--record needs one or more container names.") }
            if let length = options.watchFor, length > StatsRecordings.maxDuration {
                throw ArcaError.message("--for is at most 24h with --record: Arca keeps raw samples for 24 hours.")
            }
            return options
        }
        if options.watch {
            if options.since != nil || options.until != nil || options.every != nil || options.summary {
                throw ArcaError.message("--watch reads the engine as it goes; --since, --until, --every and --summary are for history.")
            }
            if options.containers.isEmpty { throw ArcaError.message("--watch needs one or more container names.") }
        } else if options.watchFor != nil || arguments.contains(where: { RunFlags.split($0).0 == "--interval" }) {
            throw ArcaError.message("--interval goes with --watch, --for with --watch or --record.")
        }
        return options
    }

    public static let usage = """
        arca stats — container stats, plus the history Arca records while it runs.

        Usage: arca stats [CONTAINER…]                    the same as container stats (live)
               arca stats [CONTAINER…] [history options]  read Arca's stats history
               arca stats CONTAINER… --watch [--interval 1s] [--for 10m]
                                                         read the engine every interval, in the history formats
               arca stats CONTAINER… --record 1s [--for 6h]
                                                         have Arca sample these more often than its sampling
                                                         interval (Settings → Stats history → Sample every; 1s to
                                                         9s, below that interval) into its history for a while
                                                         (default 1h, at most 24h); Arca must be running. A
                                                         recording outlives an Arca restart: Arca picks it up
                                                         again at launch until it ends.
                                                         --record off [CONTAINER…] ends it early

        History options:
          --since WHEN       start: 90m, 24h, 7d, 2026-12-20, 2026-12-20T10:00 (default 1h)
          --until WHEN       end (default now)
          --every DURATION   row width: 1s, 10s, 1m, 5m, 1h… (default: about 120 rows in a table,
                             every stored point in csv and json)
          --summary          min, avg, max and p95 per metric instead of rows
          --fields LIST      cpu,mem,net,blk,pids (default all)
          --format FORMAT    table, csv or json
          --run latest|all   a container recreated under the same name: only the newest one (default) or all
          --peak             also read the exact memory and process peaks of running containers
                             (container exec CONTAINER cat /sys/fs/cgroup/memory.peak)

        With no CONTAINER: a cpu and mem summary of every container with history in the window (csv and json
        list the rows).
        Arca samples every running container each second (Settings → Stats history → Sample every, 1 to 10 seconds)
        and keeps those samples for 24 hours, then 1-minute and 5-minute averages until they are deleted (after 7
        days by default; Settings → Stats history → Delete after). History is only recorded while Arca
        is running, including from the menu bar.
        """
}

/// Options of `arca usage`.
public struct UsageOptions: Equatable, Sendable {
    public var containers: [String] = []
    public var since: StatsTimeSpec = .ago(7 * 86_400)
    public var format: StatsOutputFormat = .table
    public var run: StatsRunSelection = .latest
    public var peak = false
    public init() {}

    public static func parse(_ arguments: [String]) throws -> UsageOptions {
        var options = UsageOptions()
        var i = 0
        while i < arguments.count {
            let token = arguments[i]
            if !token.hasPrefix("-") { if !options.containers.contains(token) { options.containers.append(token) }; i += 1; continue }
            let (flag, inline) = RunFlags.split(token)
            func value() throws -> String {
                if let inline { return inline }
                guard i + 1 < arguments.count else { throw ArcaError.message("\(flag) needs a value.") }
                i += 1
                return arguments[i]
            }
            switch flag {
            case "--since":
                let text = try value()
                guard let spec = StatsTimeSpec.parse(text) else { throw ArcaError.message("--since takes a duration such as 7d or a date; “\(text)” is neither.") }
                options.since = spec
            case "--format":
                guard let format = StatsOutputFormat(rawValue: try value().lowercased()), format != .csv else {
                    throw ArcaError.message("arca usage --format is table or json.")
                }
                options.format = format
            case "--run":
                guard let run = StatsRunSelection(rawValue: try value().lowercased()) else { throw ArcaError.message("--run is latest or all.") }
                options.run = run
            case "--peak": options.peak = true
            default: throw ArcaError.message("arca usage doesn't know \(token). See arca usage --help.")
            }
            i += 1
        }
        return options
    }

    public static let usage = """
        arca usage — how much memory each container uses against what it was given.

        Usage: arca usage [CONTAINER…] [--since 7d] [--peak] [--run latest|all] [--format table|json]

        For each container with history: its memory limit, the peak and p95 of its memory use, a suggested limit
        (peak × 1.25, rounded up to 256 MiB, at least 512 MiB) and what that would free. A container's memory is
        fixed when it is created and Linux doesn't hand used memory back to macOS, so a new limit means creating
        the container again (arca run --memory SIZE, or --memory auto to use this suggestion).
        Peaks come from the raw samples (one a second by default); --peak also reads the exact peak each running container's kernel keeps.
        The memory figures include the page cache, which grows until it fills the limit, so a peak at 90 % of the
        limit or more keeps the limit (shown as near limit) instead of growing it; with --peak, the suggestion is
        based on the memory each running container uses without cache.
        """
}

// MARK: - Queries

public enum StatsQuery {
    /// `10s`, `90m`, `24h`, `7d`, `2w` (a bare number is seconds).
    public static func parseDuration(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        // Up to a hundred years; also keeps `inf` and `1e30` out of the whole seconds and dates made from this later.
        func checked(_ seconds: TimeInterval) -> TimeInterval? { seconds > 0 && seconds <= 3_153_600_000 ? seconds : nil }
        if let seconds = Double(trimmed) { return checked(seconds) }
        guard let unit = trimmed.last, let number = Double(trimmed.dropLast()) else { return nil }
        switch unit {
        case "s": return checked(number)
        case "m": return checked(number * 60)
        case "h": return checked(number * 3600)
        case "d": return checked(number * 86_400)
        case "w": return checked(number * 604_800)
        default: return nil
        }
    }

    /// `10s`, `1m`, `90m`, `6h`, `2d`.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s % 86_400 == 0 { return "\(s / 86_400)d" }
        if s % 3600 == 0 { return "\(s / 3600)h" }
        if s % 60 == 0 { return "\(s / 60)m" }
        return "\(s)s"
    }

    /// Row widths a table picks from.
    public static let everySteps: [Int] = [1, 2, 5, 10, 60, 300, 900, 1800, 3600, 3 * 3600, 6 * 3600, 86_400]

    /// The narrowest step no finer than `finest` that fits the window in about `maxRows` rows.
    /// `finestSeconds` is the spacing of the finest raw rows (10 s in history from before 1 s sampling).
    public static func autoEvery(window: TimeInterval, finest: StatsTier, finestSeconds: Int? = nil, maxRows: Int = 120) -> Int {
        let floor = finest == .raw ? max(1, finestSeconds ?? finest.seconds) : finest.seconds
        for step in everySteps where step >= floor && window / Double(step) <= Double(maxRows) { return step }
        return everySteps.last!
    }

    /// Rows inside `[from, until)` and, for `--run latest`, from the newest run's creation on.
    public static func window(_ rows: [StatsRow], from: Date, until: Date, runStart: Date?) -> [StatsRow] {
        let lower = max(from, runStart ?? from)
        return rows.filter { $0.start >= lower && $0.start < until }
    }

    /// Merges rows into `every`-second buckets aligned to local time (so hourly and daily rows start on the
    /// hour and at midnight). Averages are weighted by the seconds of samples behind each row (`covered`); maxima are
    /// the largest maximum.
    public static func aggregate(_ rows: [StatsRow], every: Int, timeZone: TimeZone = .current) -> [StatsRow] {
        guard every > 0, !rows.isEmpty else { return rows }
        var groups: [Int64: [StatsRow]] = [:]
        for row in rows {
            let t = Int64(row.start.timeIntervalSince1970.rounded(.down))
            let offset = Int64(timeZone.secondsFromGMT(for: row.start))
            let start = Int64((Double(t + offset) / Double(every)).rounded(.down)) * Int64(every) - offset
            groups[start, default: []].append(row)
        }
        return groups.keys.sorted().map { start in
            merge(groups[start]!, start: Date(timeIntervalSince1970: TimeInterval(start)), seconds: every)
        }
    }

    static func merge(_ rows: [StatsRow], start: Date, seconds: Int) -> StatsRow {
        func weighted(_ value: (StatsRow) -> Double?) -> Double? {
            var sum = 0.0, weight = 0.0
            for row in rows { if let v = value(row) { sum += v * Double(row.covered); weight += Double(row.covered) } }
            return weight > 0 ? sum / weight : nil
        }
        let memAvg = weighted { $0.memAvg.map { Double($0) } }
        return StatsRow(
            start: start, seconds: max(seconds, rows.map(\.seconds).max() ?? seconds),
            samples: rows.reduce(0) { $0 + $1.samples }, tier: rows.map(\.tier).max() ?? .raw,
            cpuAvg: weighted(\.cpuAvg), cpuMax: rows.compactMap(\.cpuMax).max(),
            memAvg: memAvg.map { UInt64($0.rounded()) }, memMax: rows.compactMap(\.memMax).max(),
            memLimit: rows.last(where: { $0.memLimit != nil })?.memLimit,
            netRx: weighted(\.netRx), netTx: weighted(\.netTx), blkRead: weighted(\.blkRead), blkWrite: weighted(\.blkWrite),
            pidsAvg: weighted(\.pidsAvg), pidsMax: rows.compactMap(\.pidsMax).max(), covered: rows.reduce(0) { $0 + $1.covered })
    }

    /// The sample-weighted `p` percentile (0…1) of `values`: the smallest value with at least `p` of the weight at
    /// or below it.
    public static func percentile(_ values: [(value: Double, weight: Int)], _ p: Double) -> Double? {
        let sorted = values.filter { $0.weight > 0 && $0.value.isFinite }.sorted { $0.value < $1.value }
        let total = sorted.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        let target = p * Double(total)
        var seen = 0
        for item in sorted {
            seen += item.weight
            if Double(seen) >= target { return item.value }
        }
        return sorted.last?.value
    }
}

// MARK: - Summary

/// `--summary`: one line per metric.
public struct StatsSummary: Equatable, Sendable {
    public enum Metric: String, CaseIterable, Sendable {
        case cpu, mem, netRx = "net_rx", netTx = "net_tx", blkRead = "blk_read", blkWrite = "blk_write", pids

        public var field: StatsField {
            switch self {
            case .cpu: .cpu
            case .mem: .mem
            case .netRx, .netTx: .net
            case .blkRead, .blkWrite: .blk
            case .pids: .pids
            }
        }

        public var label: String {
            switch self {
            case .cpu: "cpu"
            case .mem: "mem"
            case .netRx: "net rx"
            case .netTx: "net tx"
            case .blkRead: "blk read"
            case .blkWrite: "blk write"
            case .pids: "pids"
            }
        }

        /// Value and largest value of one row for this metric.
        func values(_ row: StatsRow) -> (Double, Double)? {
            switch self {
            case .cpu: return row.cpuAvg.map { ($0, row.cpuMax ?? $0) }
            case .mem: return row.memAvg.map { (Double($0), Double(row.memMax ?? $0)) }
            case .netRx: return row.netRx.map { ($0, $0) }
            case .netTx: return row.netTx.map { ($0, $0) }
            case .blkRead: return row.blkRead.map { ($0, $0) }
            case .blkWrite: return row.blkWrite.map { ($0, $0) }
            case .pids: return row.pidsAvg.map { ($0, row.pidsMax.map { Double($0) } ?? $0) }
            }
        }

        public func format(_ value: Double) -> String {
            switch self {
            case .cpu: StatsHistory.formatCPU(value)
            case .mem: StatsHistory.formatBytesCompact(value)
            case .netRx, .netTx, .blkRead, .blkWrite: StatsHistory.formatRate(value)
            case .pids: value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
            }
        }
    }

    public struct Line: Equatable, Sendable {
        public var metric: Metric
        public var min: Double
        public var avg: Double
        public var max: Double
        public var p95: Double
    }

    public var containerID: String
    public var from: Date?
    public var until: Date?
    public var samples: Int
    /// The coarsest tier the summary used. Anything but `.raw` makes min and p95 figures of averages.
    public var tier: StatsTier
    public var memLimit: UInt64?
    public var lines: [Line]

    public static func make(containerID: String, rows: [StatsRow], fields: [StatsField] = StatsField.allCases) -> StatsSummary {
        var lines: [Line] = []
        for metric in Metric.allCases where fields.contains(metric.field) {
            var weighted: [(value: Double, weight: Int)] = []
            var peak = -Double.infinity, low = Double.infinity, sum = 0.0, weight = 0
            for row in rows {
                guard let (value, max) = metric.values(row) else { continue }
                weighted.append((value, row.covered))
                peak = Swift.max(peak, max); low = Swift.min(low, value)
                sum += value * Double(row.covered); weight += row.covered
            }
            guard weight > 0, let p95 = StatsQuery.percentile(weighted, 0.95) else { continue }
            lines.append(Line(metric: metric, min: low, avg: sum / Double(weight), max: peak, p95: p95))
        }
        return StatsSummary(containerID: containerID, from: rows.first?.start, until: rows.last?.end,
                            samples: rows.reduce(0) { $0 + $1.samples }, tier: rows.map(\.tier).max() ?? .raw,
                            memLimit: rows.last(where: { $0.memLimit != nil })?.memLimit, lines: lines)
    }

    public func line(_ metric: Metric) -> Line? { lines.first { $0.metric == metric } }
}

/// What a running container's kernel reports about its memory (cgroup v2): the exact peaks since it started
/// (`memory.peak`, `pids.peak`), and how much of the memory in use right now is the page cache.
///
/// Apple Container's memory figure is `memory.current`, which counts the page cache: a container that reads or
/// writes files fills its VM's free memory with cache, so its peak sits near its limit even when the memory it
/// actually needs (anonymous memory) is small. Sizing advice uses `workingSetBytes` when it is known.
public struct CgroupPeaks: Equatable, Sendable {
    public var memoryBytes: UInt64?
    public var pids: UInt64?
    /// `memory.current` now.
    public var currentBytes: UInt64?
    /// `anon` in `memory.stat` (process memory that isn't file cache).
    public var anonBytes: UInt64?
    /// `inactive_file` in `memory.stat` (cache the kernel would drop first).
    public var inactiveFileBytes: UInt64?

    public init(memoryBytes: UInt64? = nil, pids: UInt64? = nil, currentBytes: UInt64? = nil, anonBytes: UInt64? = nil,
                inactiveFileBytes: UInt64? = nil) {
        self.memoryBytes = memoryBytes; self.pids = pids; self.currentBytes = currentBytes
        self.anonBytes = anonBytes; self.inactiveFileBytes = inactiveFileBytes
    }

    /// Memory in use without page cache: `anon`, or `memory.current − inactive_file` when `anon` is missing.
    public var workingSetBytes: UInt64? {
        if let anonBytes { return anonBytes }
        guard let currentBytes, let inactiveFileBytes else { return nil }
        return currentBytes > inactiveFileBytes ? currentBytes - inactiveFileBytes : 0
    }

    /// The command that reads them: one `cat` (needs `cat` in the image).
    public static func command(container: String) -> [String] {
        ["exec", container, "cat", "/sys/fs/cgroup/memory.peak", "/sys/fs/cgroup/pids.peak", "/sys/fs/cgroup/memory.current",
         "/sys/fs/cgroup/memory.stat"]
    }

    /// Parses `cat`'s output: the three numbers, one per line, then `memory.stat`'s `key value` lines.
    public static func parse(_ output: String) -> CgroupPeaks? {
        var numbers: [UInt64] = []
        var stat: [String: UInt64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            if parts.count == 1, let value = UInt64(parts[0]) { numbers.append(value) }
            else if parts.count == 2, let value = UInt64(parts[1]) { stat[String(parts[0])] = value }
        }
        guard let memory = numbers.first else { return nil }
        return CgroupPeaks(memoryBytes: memory, pids: numbers.count > 1 ? numbers[1] : nil,
                           currentBytes: numbers.count > 2 ? numbers[2] : nil, anonBytes: stat["anon"],
                           inactiveFileBytes: stat["inactive_file"])
    }
}

// MARK: - Output

public enum StatsFormatter {
    /// The csv/json column names for `fields`, after `container,time,seconds,samples`.
    public static func columns(_ fields: [StatsField]) -> [String] {
        var out: [String] = []
        for field in fields {
            switch field {
            case .cpu: out += ["cpu_avg", "cpu_max"]
            case .mem: out += ["mem_avg", "mem_max", "mem_limit"]
            case .net: out += ["net_rx_bps", "net_tx_bps"]
            case .blk: out += ["blk_read_bps", "blk_write_bps"]
            case .pids: out += ["pids_avg", "pids_max"]
            }
        }
        return out
    }

    static func number(_ value: Double?, decimals: Int = 2) -> String {
        guard let value, value.isFinite else { return "" }
        if value.rounded() == value, abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.\(decimals)f", value)
    }

    static func values(_ row: StatsRow, _ fields: [StatsField]) -> [String] {
        var out: [String] = []
        for field in fields {
            switch field {
            case .cpu: out += [number(row.cpuAvg), number(row.cpuMax)]
            case .mem: out += [row.memAvg.map(String.init) ?? "", row.memMax.map(String.init) ?? "", row.memLimit.map(String.init) ?? ""]
            case .net: out += [number(row.netRx, decimals: 0), number(row.netTx, decimals: 0)]
            case .blk: out += [number(row.blkRead, decimals: 0), number(row.blkWrite, decimals: 0)]
            case .pids: out += [number(row.pidsAvg), row.pidsMax.map(String.init) ?? ""]
            }
        }
        return out
    }

    /// ISO 8601 with the local offset, to the second.
    public static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    public static func csvHeader(_ fields: [StatsField]) -> String {
        (["container", "time", "seconds", "samples"] + columns(fields)).joined(separator: ",")
    }

    public static func csvLine(container: String, row: StatsRow, fields: [StatsField], timeZone: TimeZone = .current) -> String {
        ([csvField(container), timestamp(row.start, timeZone: timeZone), String(row.seconds), String(row.samples)]
            + values(row, fields)).joined(separator: ",")
    }

    static func csvField(_ text: String) -> String {
        text.contains(",") || text.contains("\"") || text.contains("\n") ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    public static func jsonObject(container: String, row: StatsRow, fields: [StatsField], timeZone: TimeZone = .current) -> [String: Any] {
        var object: [String: Any] = ["container": container, "time": timestamp(row.start, timeZone: timeZone),
                                     "seconds": row.seconds, "samples": row.samples]
        for (key, value) in zip(columns(fields), values(row, fields)) where !value.isEmpty {
            object[key] = Double(value).map { jsonNumber($0) } ?? value
        }
        return object
    }

    /// A whole number as an integer, anything else with two decimals (a plain `Double` prints as 26.710000000000001).
    public static func jsonNumber(_ value: Double) -> Any {
        guard value.isFinite else { return NSNull() }
        if value.rounded() == value, abs(value) < 1e15 { return Int64(value) }
        return NSDecimalNumber(string: String(format: "%.2f", value))
    }

    public static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// One JSON object per line (`--watch --format json`).
    public static func jsonLine(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The table header for rows of `fields`.
    public static func tableHeader(_ fields: [StatsField], container: Bool) -> [String] {
        var out = (container ? ["CONTAINER"] : []) + ["TIME"]
        for field in fields {
            switch field {
            case .cpu: out += ["CPU", "CPU MAX"]
            case .mem: out += ["MEM", "MEM MAX", "LIMIT"]
            case .net: out += ["NET RX", "NET TX"]
            case .blk: out += ["READ", "WRITE"]
            case .pids: out += ["PIDS", "PIDS MAX"]
            }
        }
        return out
    }

    public static func tableCells(_ row: StatsRow, fields: [StatsField], container: String?, timeFormat: String,
                                  timeZone: TimeZone = .current) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = timeFormat
        var out = (container.map { [$0] } ?? []) + [formatter.string(from: row.start)]
        func bytes(_ v: UInt64?) -> String { v.map { StatsHistory.formatBytesCompact(Double($0)) } ?? "-" }
        func rate(_ v: Double?) -> String { v.map(StatsHistory.formatRate) ?? "-" }
        for field in fields {
            switch field {
            case .cpu: out += [row.cpuAvg.map(StatsHistory.formatCPU) ?? "-", row.cpuMax.map(StatsHistory.formatCPU) ?? "-"]
            case .mem: out += [bytes(row.memAvg), bytes(row.memMax), bytes(row.memLimit)]
            case .net: out += [rate(row.netRx), rate(row.netTx)]
            case .blk: out += [rate(row.blkRead), rate(row.blkWrite)]
            case .pids: out += [row.pidsAvg.map { StatsSummary.Metric.pids.format($0) } ?? "-", row.pidsMax.map(String.init) ?? "-"]
            }
        }
        return out
    }

    /// `HH:mm:ss` within one day, `MM-dd HH:mm` across days.
    public static func timeFormat(from: Date, until: Date, every: Int) -> String {
        let longWindow = until.timeIntervalSince(from) > 86_400
        if longWindow { return every >= 86_400 ? "yyyy-MM-dd" : "MM-dd HH:mm" }
        return every < 60 ? "HH:mm:ss" : "HH:mm"
    }

    /// Left-aligned text columns, numbers right-aligned, two spaces apart.
    public static func table(_ header: [String], _ rows: [[String]], rightAlignFrom: Int = 1) -> String {
        let widths = header.indices.map { column in
            ([header[column]] + rows.map { column < $0.count ? $0[column] : "" }).map(\.count).max() ?? 0
        }
        return ([header] + rows).map { row($0, widths: widths, rightAlignFrom: rightAlignFrom) }.joined(separator: "\n")
    }

    /// One table line with fixed column widths (`--watch` prints rows as they come).
    public static func row(_ cells: [String], widths: [Int], rightAlignFrom: Int = 1) -> String {
        let line = cells.enumerated().map { column, cell in
            let pad = String(repeating: " ", count: max(0, (column < widths.count ? widths[column] : 0) - cell.count))
            if column == cells.count - 1 && column < rightAlignFrom { return cell }
            return column >= rightAlignFrom ? pad + cell : cell + pad
        }.joined(separator: "  ")
        return String(line.reversed().drop(while: { $0 == " " }).reversed())
    }

    public static func summaryTable(_ summaries: [StatsSummary], peaks: [String: CgroupPeaks] = [:]) -> String {
        var rows: [[String]] = []
        for summary in summaries {
            for line in summary.lines {
                var cells = [summary.containerID, line.metric.label, line.metric.format(line.min), line.metric.format(line.avg),
                             line.metric.format(line.max), line.metric.format(line.p95)]
                if line.metric == .mem {
                    let peak = peaks[summary.containerID]?.memoryBytes
                    let workingSet = peaks[summary.containerID]?.workingSetBytes
                    cells.append([summary.memLimit.map { "limit " + StatsHistory.formatBytesCompact(Double($0)) },
                                  peak.map { "exact peak " + StatsHistory.formatBytesCompact(Double($0)) },
                                  workingSet.map { "without cache now " + StatsHistory.formatBytesCompact(Double($0)) }]
                        .compactMap { $0 }.joined(separator: ", "))
                } else if line.metric == .pids, let peak = peaks[summary.containerID]?.pids {
                    cells.append("exact peak \(peak)")
                } else {
                    cells.append("")
                }
                rows.append(cells)
            }
        }
        return table(["CONTAINER", "METRIC", "MIN", "AVG", "MAX", "P95", ""], rows, rightAlignFrom: 2)
    }

    /// `--summary --format csv`: one line per container and metric, numbers as in the row csv (no exponents).
    public static func summaryCSV(_ summaries: [StatsSummary]) -> String {
        var lines = ["container,metric,min,avg,max,p95,samples,resolution"]
        for summary in summaries {
            for line in summary.lines {
                lines.append(([csvField(summary.containerID), line.metric.rawValue]
                    + [line.min, line.avg, line.max, line.p95].map { number($0) }
                    + [String(summary.samples), summary.tier.label]).joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func summaryJSON(_ summary: StatsSummary, peak: CgroupPeaks?, timeZone: TimeZone = .current) -> [String: Any] {
        var metrics: [String: Any] = [:]
        for line in summary.lines {
            metrics[line.metric.rawValue] = ["min": jsonNumber(line.min), "avg": jsonNumber(line.avg), "max": jsonNumber(line.max),
                                             "p95": jsonNumber(line.p95)]
        }
        var object: [String: Any] = ["container": summary.containerID, "samples": summary.samples,
                                     "resolution": summary.tier.label, "metrics": metrics]
        if let from = summary.from { object["from"] = timestamp(from, timeZone: timeZone) }
        if let until = summary.until { object["until"] = timestamp(until, timeZone: timeZone) }
        if let limit = summary.memLimit { object["mem_limit"] = limit }
        if let peak = peak?.memoryBytes { object["mem_peak_exact"] = peak }
        if let peak = peak?.pids { object["pids_peak_exact"] = peak }
        if let workingSet = peak?.workingSetBytes { object["mem_without_cache"] = workingSet }
        return object
    }
}

// MARK: - Usage and memory advice

/// The memory limit Arca suggests for a container: its peak × 1.25, rounded up to 256 MiB, at least 512 MiB.
///
/// The sampled memory includes the page cache, which grows until it fills the limit, so a peak at 90 % or more of
/// the limit says nothing about what the container needs. Advice then never grows the limit (that would only make
/// room for more cache, run after run); it keeps the limit, or follows the memory without cache when `--peak`
/// read it.
public enum MemoryAdvice {
    public static let step: UInt64 = 256 << 20
    public static let minimum: UInt64 = 512 << 20
    public static let headroom = 1.25
    /// A peak at or above this share of the limit may be page cache.
    public static let nearLimitShare = 0.9

    public static func isNearLimit(peakBytes: UInt64, limitBytes: UInt64?) -> Bool {
        guard let limitBytes, limitBytes > 0 else { return false }
        return Double(peakBytes) >= Double(limitBytes) * nearLimitShare
    }

    /// The suggested limit and whether the peak was near the limit. `workingSetBytes` (memory without cache, read from
    /// the running container) takes precedence over the peak when known.
    public static func advise(peakBytes: UInt64, limitBytes: UInt64?, workingSetBytes: UInt64? = nil) -> (bytes: UInt64, nearLimit: Bool) {
        let near = isNearLimit(peakBytes: peakBytes, limitBytes: limitBytes)
        let basis = workingSetBytes ?? peakBytes
        if workingSetBytes == nil, near, let limitBytes { return (limitBytes, true) }
        let bytes = suggest(peakBytes: basis)
        // A limit set below the 512 MiB floor on purpose isn't raised just to reach the floor.
        if let limitBytes, limitBytes < minimum, bytes == minimum, Double(basis) * headroom <= Double(limitBytes) {
            return (limitBytes, near)
        }
        return (bytes, near)
    }

    public static func suggest(peakBytes: UInt64) -> UInt64 {
        let wanted = Double(peakBytes) * headroom
        let steps = UInt64((wanted / Double(step)).rounded(.up))
        return max(minimum, steps * step)
    }

    /// As `container --memory` takes it: `768m`, `2g`.
    public static func flag(_ bytes: UInt64) -> String {
        bytes % (1 << 30) == 0 ? "\(bytes >> 30)g" : "\(bytes >> 20)m"
    }

    /// What `--memory auto` resolved to.
    public struct Resolution: Equatable, Sendable {
        public var memory: String
        public var peakBytes: UInt64
        public var window: TimeInterval
        /// The peak was near the limit (maybe page cache), so the limit was kept rather than grown.
        public var keptLimit: Bool
        public init(memory: String, peakBytes: UInt64, window: TimeInterval, keptLimit: Bool = false) {
            self.memory = memory; self.peakBytes = peakBytes; self.window = window; self.keptLimit = keptLimit
        }

        /// The note `arca run` prints.
        public func note(name: String) -> String {
            let peak = StatsHistory.formatBytesCompact(Double(peakBytes))
            if keptLimit {
                return "--memory auto: \(memory), the same as before: \(name) peaked at \(peak), near its limit, which may be page cache rather than need (arca usage \(name) --peak shows the memory without cache)."
            }
            return "--memory auto: \(memory) (\(name) peaked at \(peak) in the last \(StatsQuery.formatDuration(window)); × 1.25, rounded up to 256 MiB)."
        }

        /// The Run form's tooltip for its suggestion button.
        public func formNote(name: String) -> String {
            let peak = StatsHistory.formatBytesCompact(Double(peakBytes))
            if keptLimit {
                return "Use \(memory), the limit \(name) had: it peaked at \(peak), near that limit, which may be page cache rather than need."
            }
            return "Use \(memory): \(name) peaked at \(peak) in the last \(StatsQuery.formatDuration(window)), × 1.25, rounded up to 256 MiB."
        }
    }

    /// `--memory auto` from a name's stored peak and limit (any run of that name, over `window`).
    public static func resolve(peakBytes: UInt64?, limitBytes: UInt64? = nil, window: TimeInterval = 7 * 86_400) -> Resolution? {
        guard let peakBytes, peakBytes > 0 else { return nil }
        let advice = advise(peakBytes: peakBytes, limitBytes: limitBytes)
        return Resolution(memory: flag(advice.bytes), peakBytes: peakBytes, window: window, keptLimit: advice.nearLimit)
    }
}

/// One line of `arca usage`.
public struct UsageLine: Equatable, Sendable {
    public var containerID: String
    public var limitBytes: UInt64?
    /// The larger of the sampled peak and the exact peak, when read.
    public var peakBytes: UInt64
    public var peakIsExact: Bool
    public var p95Bytes: UInt64
    public var cpuP95: Double?
    public var suggestedBytes: UInt64
    /// Memory without page cache, read from the running container (`--peak`).
    public var workingSetBytes: UInt64?
    /// The peak was at 90 % or more of the limit, which may be page cache.
    public var nearLimit: Bool
    public var samples: Int
    public var tier: StatsTier

    /// Positive: memory a smaller limit would free. Negative: the limit is tighter than the suggestion.
    public var savingBytes: Int64? {
        limitBytes.map { Int64(clamping: $0) - Int64(clamping: suggestedBytes) }
    }

    public static func make(summary: StatsSummary, cgroup: CgroupPeaks? = nil) -> UsageLine? {
        guard let mem = summary.line(.mem) else { return nil }
        let sampled = UInt64(max(0, mem.max))
        let exactPeak = cgroup?.memoryBytes
        let peak = max(sampled, exactPeak ?? 0)
        let workingSet = cgroup?.workingSetBytes
        let advice = MemoryAdvice.advise(peakBytes: peak, limitBytes: summary.memLimit, workingSetBytes: workingSet)
        return UsageLine(containerID: summary.containerID, limitBytes: summary.memLimit, peakBytes: peak,
                         peakIsExact: (exactPeak ?? 0) >= sampled && exactPeak != nil, p95Bytes: UInt64(max(0, mem.p95)),
                         cpuP95: summary.line(.cpu)?.p95, suggestedBytes: advice.bytes, workingSetBytes: workingSet,
                         nearLimit: advice.nearLimit, samples: summary.samples, tier: summary.tier)
    }
}

public enum UsageReport {
    public static func table(_ lines: [UsageLine]) -> String {
        func bytes(_ value: UInt64?) -> String { value.map { StatsHistory.formatBytesCompact(Double($0)) } ?? "-" }
        let showWorkingSet = lines.contains { $0.workingSetBytes != nil }
        let rows = lines.map { line -> [String] in
            let change: String
            switch line.savingBytes {
            case _ where line.nearLimit && line.workingSetBytes == nil: change = "near limit (incl. cache)"
            case nil: change = "-"
            case let saving? where saving > 0: change = "frees " + StatsHistory.formatBytesCompact(Double(saving))
            case let saving? where saving < 0: change = "+" + StatsHistory.formatBytesCompact(Double(-saving)) + " needed"
            default: change = "fits"
            }
            return [line.containerID, bytes(line.limitBytes), bytes(line.peakBytes) + (line.peakIsExact ? " (exact)" : ""),
                    bytes(line.p95Bytes)] + (showWorkingSet ? [bytes(line.workingSetBytes)] : [])
                + [line.cpuP95.map(StatsHistory.formatCPU) ?? "-", MemoryAdvice.flag(line.suggestedBytes), change]
        }
        let header = ["CONTAINER", "LIMIT", "PEAK", "P95"] + (showWorkingSet ? ["NO CACHE"] : []) + ["CPU P95", "SUGGEST", "CHANGE"]
        var out = StatsFormatter.table(header, rows)
        let freed = lines.compactMap(\.savingBytes).filter { $0 > 0 }.reduce(Int64(0), +)
        if freed > 0 {
            out += "\n\nThe suggested limits would free \(StatsHistory.formatBytesCompact(Double(freed))) in total."
        }
        if let example = lines.first(where: { ($0.savingBytes ?? 0) != 0 }) {
            out += "\nMemory is fixed when a container is created, so a new limit means creating it again, e.g."
            out += "\n  arca run --memory \(MemoryAdvice.flag(example.suggestedBytes)) --name \(example.containerID) …   (or --memory auto)"
        }
        if lines.contains(where: { !$0.peakIsExact }) {
            out += "\nPeaks come from the raw samples (one a second by default) and can miss shorter bursts; --peak reads the exact peak of running containers."
        }
        out += "\nPEAK and P95 include the page cache, which grows to fill the limit; a peak near the limit keeps the limit."
        if showWorkingSet {
            out += "\nNO CACHE is the memory in use now without page cache (anon); where it is known, SUGGEST is based on it."
        } else {
            out += "\n--peak also reads the memory each running container uses without cache and suggests from that."
        }
        return out
    }

    public static func json(_ lines: [UsageLine]) -> [[String: Any]] {
        lines.map { line in
            var object: [String: Any] = ["container": line.containerID, "peak_bytes": line.peakBytes, "peak_exact": line.peakIsExact,
                                         "p95_bytes": line.p95Bytes, "suggested_bytes": line.suggestedBytes,
                                         "suggested_memory": MemoryAdvice.flag(line.suggestedBytes), "samples": line.samples,
                                         "resolution": line.tier.label]
            if let limit = line.limitBytes { object["limit_bytes"] = limit }
            if let saving = line.savingBytes { object["saving_bytes"] = saving }
            if let cpu = line.cpuP95 { object["cpu_p95"] = StatsFormatter.jsonNumber(cpu) }
            if let workingSet = line.workingSetBytes { object["without_cache_bytes"] = workingSet }
            object["near_limit"] = line.nearLimit
            return object
        }
    }
}

// MARK: - Watch

/// Turns consecutive engine reads into rows: rates come from the counters of the previous read of each container.
public struct StatsWatchState: Sendable {
    private var previous: [String: StatsSample] = [:]
    public init() {}

    /// `interval` is the row width (the time between reads).
    public mutating func ingest(_ stats: [ContainerStats], at time: Date, interval: TimeInterval = 0) -> [(String, StatsRow)] {
        stats.map { stat in
            let sample = StatsSample(from: stat, at: time)
            let rows = StatsRow.rows(fromRaw: [previous[stat.id], sample].compactMap { $0 })
            previous[stat.id] = sample
            var row = rows.last!
            row.seconds = Int(interval.rounded())
            return (stat.id, row)
        }
    }
}
