import Foundation

// `arca stats CONTAINER… --record 1s --for 6h`: the CLI can't sample on its own once it exits, so it asks the app.
// The request is a shared preference in Arca's defaults domain; the CLI posts a distributed notification, the app
// re-reads the list, starts sampling those containers every `interval` seconds into its stats history (instead of
// at its sampling interval, Settings → Stats history → Sample every), and answers with an acknowledgement the CLI
// waits for. Recordings end by themselves at `until`. With the default 1 s interval there is nothing to record.

/// One container sampled more often than Arca's sampling interval until `until`.
public struct StatsRecording: Codable, Equatable, Sendable {
    public var containerID: String
    /// Seconds between samples (1…9).
    public var interval: Int
    public var until: Date

    public init(containerID: String, interval: Int, until: Date) {
        self.containerID = containerID; self.interval = interval; self.until = until
    }
}

/// The app's answer to a change of the list: `token` is the one the CLI sent with its notification.
public struct StatsRecordingAck: Codable, Equatable, Sendable {
    public var token: String
    /// Why the app records nothing (stats history off, engine stopped); nil when it records.
    public var problem: String?
    /// What the app records now.
    public var recordings: [StatsRecording]

    public init(token: String, problem: String? = nil, recordings: [StatsRecording] = []) {
        self.token = token; self.problem = problem; self.recordings = recordings
    }
}

public enum StatsRecordings {
    /// JSON `[StatsRecording]` in Arca's defaults (`CLIDefaults.suiteName`).
    public static let key = "statsRecordings"
    /// JSON `StatsRecordingAck`, written by the app.
    public static let ackKey = "statsRecordingsAck"
    /// Distributed notification the CLI posts after changing `key`; its object is the token the ack repeats.
    public static let notification = "dev.aliver.arca.statsRecordings"
    /// Sample intervals `--record` takes; only those below the sampling interval set in Arca do anything (the
    /// interval is at most 10 s).
    public static let intervals = 1...9
    public static let defaultDuration: TimeInterval = 3600
    /// Raw samples are kept for 24 hours, so a longer recording would only feed the 1-minute averages.
    public static let maxDuration: TimeInterval = 86_400

    public static func decode(_ text: String?) -> [StatsRecording] {
        guard let text, let data = text.data(using: .utf8) else { return [] }
        return (try? decoder.decode([StatsRecording].self, from: data)) ?? []
    }

    public static func encode(_ recordings: [StatsRecording]) -> String {
        (try? encoder.encode(recordings)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    public static func decodeAck(_ text: String?) -> StatsRecordingAck? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? decoder.decode(StatsRecordingAck.self, from: data)
    }

    public static func encodeAck(_ ack: StatsRecordingAck) -> String {
        (try? encoder.encode(ack)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The recordings that haven't ended at `now`.
    public static func active(_ recordings: [StatsRecording], now: Date) -> [StatsRecording] {
        recordings.filter { $0.until > now }
    }

    /// `recordings` with `added` in place of any recording of the same container; ended ones are dropped.
    public static func adding(_ added: [StatsRecording], to recordings: [StatsRecording], now: Date) -> [StatsRecording] {
        let ids = Set(added.map(\.containerID))
        return active(recordings, now: now).filter { !ids.contains($0.containerID) } + added
    }

    /// `recordings` without those of `containerIDs` (all of them when it is empty); ended ones are dropped.
    public static func removing(_ containerIDs: [String], from recordings: [StatsRecording], now: Date) -> [StatsRecording] {
        guard !containerIDs.isEmpty else { return [] }
        let ids = Set(containerIDs)
        return active(recordings, now: now).filter { !ids.contains($0.containerID) }
    }

    /// The interval each recorded container is sampled at (the shortest, if it is listed twice). Recordings at or
    /// above `below` (the sampling interval set in Arca, which may have changed since) are left out.
    public static func intervals(_ recordings: [StatsRecording], now: Date, below: Int = 10) -> [String: Int] {
        var out: [String: Int] = [:]
        for recording in active(recordings, now: now) where recording.interval < below {
            out[recording.containerID] = min(out[recording.containerID] ?? Int.max, max(intervals.lowerBound, recording.interval))
        }
        return out
    }

    /// Which containers are due for a sample at `now`, given when each was last sampled. A container is due once its
    /// interval has passed (with 100 ms of slack, so a 1 s loop that wakes a little early doesn't skip a beat).
    public static func due(_ intervals: [String: Int], lastSampled: [String: Date], now: Date) -> [String] {
        intervals.keys.sorted().filter { id in
            guard let last = lastSampled[id] else { return true }
            return now.timeIntervalSince(last) >= Double(intervals[id]!) - 0.1
        }
    }

    /// The containers the main loop (every `every` seconds) leaves to the recording loop: recorded ones that loop
    /// sampled within the last `every` seconds. A recorded container whose fast reads fail (or haven't started yet)
    /// stays in the main loop's samples, so the history has no gap while a recording can't read.
    public static func leftToRecording(_ intervals: [String: Int], lastSampled: [String: Date], now: Date,
                                       every: TimeInterval = 10) -> Set<String> {
        Set(intervals.keys.filter { id in lastSampled[id].map { now.timeIntervalSince($0) <= every } ?? false })
    }

    /// `--record` and `--for` for the containers named.
    public static func requests(_ containerIDs: [String], interval: Int, duration: TimeInterval?, now: Date) -> [StatsRecording] {
        let until = now.addingTimeInterval(duration ?? defaultDuration)
        return containerIDs.map { StatsRecording(containerID: $0, interval: interval, until: until) }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
