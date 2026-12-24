import Foundation
#if canImport(XPC)
import XPC
#endif

/// Decoded result of an Apple Container `containerWait` XPC reply.
public struct ContainerExitResult: Equatable, Sendable {
    public var containerID: String
    public var exitCode: Int32
    public var exitedAt: Date
    /// Signals the engine sent to this run's main process, from its boot log (`BootLog`); empty when it wasn't asked
    /// to stop, or when the log couldn't be read.
    public var engineSignals: [Int32]

    public init(containerID: String, exitCode: Int32, exitedAt: Date, engineSignals: [Int32] = []) {
        self.containerID = containerID
        self.exitCode = exitCode
        self.exitedAt = exitedAt
        self.engineSignals = engineSignals
    }
}

/// Errors raised while waiting on Apple Container's read-only `containerWait` XPC route.
public enum XPCExitWaitError: Error, LocalizedError, Equatable, Sendable {
    case serviceUnavailable(String)
    case serverError(String)
    case unknownShape(String)

    public var errorDescription: String? {
        switch self {
        case .serviceUnavailable(let detail): "XPC apiserver unavailable for exit wait: \(detail)"
        case .serverError(let detail): "XPC containerWait returned an error: \(detail)"
        case .unknownShape(let detail): "Unrecognized XPC containerWait reply shape: \(detail)"
        }
    }
}

/// Pure, cross-platform representation of raw fields extracted from a `containerWait` XPC reply dictionary.
public struct XPCExitWaitReplyFields: Equatable, Sendable {
    public var exitCode: Int64?
    /// `xpc_date_get_value` returns nanoseconds since Unix epoch (1970-01-01T00:00:00Z).
    public var exitedAtNanos: Int64?
    public var exitedAtSeconds: Double?
    public var exitedAtISO8601: String?
    public var errorMessage: String?

    public init(
        exitCode: Int64? = nil,
        exitedAtNanos: Int64? = nil,
        exitedAtSeconds: Double? = nil,
        exitedAtISO8601: String? = nil,
        errorMessage: String? = nil
    ) {
        self.exitCode = exitCode
        self.exitedAtNanos = exitedAtNanos
        self.exitedAtSeconds = exitedAtSeconds
        self.exitedAtISO8601 = exitedAtISO8601
        self.errorMessage = errorMessage
    }
}

/// Apple Container 1.8.0 `com.apple.container.apiserver` read-only `containerWait` XPC wire constants and reply decoder.
public enum XPCExitWaitProtocol {
    public static let machServiceName = "com.apple.container.apiserver"
    public static let routeKey = "com.apple.container.xpc.route"
    public static let routeValue = "containerWait"
    public static let idKey = "id"
    public static let processIdentifierKey = "processIdentifier"
    public static let exitCodeKey = "exitCode"
    public static let exitedAtKey = "exitedAt"
    public static let errorKey = "error"
    public static let xpcErrorKey = "com.apple.container.xpc.error"

    /// Decodes extracted XPC reply fields into a `ContainerExitResult` or typed error.
    public static func decodeReply(
        containerID: String,
        fields: XPCExitWaitReplyFields,
        now: Date = Date()
    ) -> Result<ContainerExitResult, XPCExitWaitError> {
        if let err = fields.errorMessage {
            let trimmed = err.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.serverError(trimmed.isEmpty ? "server error" : trimmed))
        }
        guard let rawCode = fields.exitCode else {
            return .failure(.unknownShape("missing int64 exitCode in containerWait reply"))
        }
        // Upstream answers -1 at once when the runtime has no exit waiter for the process
        // (`RuntimeService.waitForExit`); real exit statuses are 0...255, so -1 is "unknown", never an exit.
        // Reporting it would mark a running container as exited and, after the re-arm, loop exit/restart events.
        guard rawCode >= 0 else {
            return .failure(.unknownShape("no exit status (\(rawCode)) in containerWait reply"))
        }
        let exitedAt: Date
        if let nanos = fields.exitedAtNanos, nanos > 0 {
            exitedAt = Date(timeIntervalSince1970: Double(nanos) / 1_000_000_000.0)
        } else if let secs = fields.exitedAtSeconds, secs.isFinite, secs > 0 {
            exitedAt = Date(timeIntervalSince1970: secs)
        } else if let iso = fields.exitedAtISO8601, let parsed = NativeParser.date(iso) {
            exitedAt = parsed
        } else {
            exitedAt = now
        }
        return .success(ContainerExitResult(
            containerID: containerID,
            exitCode: Int32(clamping: rawCode),
            exitedAt: exitedAt
        ))
    }
}

#if canImport(XPC)
/// Best-effort read-only XPC client that waits for running containers' init processes to exit so Arca can record
/// real exit codes (Apple Container 1.8.0 `container list` snapshots omit exit codes).
///
/// Uses its OWN dedicated Mach service connection (completely isolated from `XPCStatsSource`), keeps at most one
/// pending wait per running container, cancels delivery when a container is deleted or Arca quits, and ignores
/// per-container errors so one failing wait never disturbs other waits or stats collection.
public final class XPCExitWaiter: @unchecked Sendable {
    public let serviceName: String

    private struct PendingWait {
        let token: UUID
        let startedDate: Date?
        var stoppedSince: Date?
        /// The run's boot log, opened while it runs because a container run with `--rm` is deleted as it stops.
        var bootLog: FileHandle?
    }

    /// Grace window to keep a pending wait alive after `container list` reports stopped, in case the XPC reply arrives slightly later.
    private static let stoppedGraceSeconds: TimeInterval = 30

    private let queue = DispatchQueue(label: "dev.aliver.arca.xpc-exit-wait", qos: .utility)
    private let onExit: @Sendable (ContainerExitResult) -> Void
    private var connection: xpc_connection_t?
    private var pending: [String: PendingWait] = [:]
    /// Boot logs kept open at most, well below the 256 files a Mac app may have open; others are opened at the exit.
    private static let maxOpenBootLogs = 64
    private var appRoot = ""
    /// Remembers container runs whose `containerWait` returned a server/shape error so we do not re-send every 6 s.
    private var failedRuns: [String: Date?] = [:]
    private var reconnectBlockedUntil: Date = .distantPast
    private var invalidated = false

    public init(
        serviceName: String = XPCExitWaitProtocol.machServiceName,
        onExit: @escaping @Sendable (ContainerExitResult) -> Void
    ) {
        self.serviceName = serviceName
        self.onExit = onExit
    }

    deinit {
        if let connection {
            xpc_connection_cancel(connection)
        }
    }

    /// Arms a wait for each running container that does not already have one for its current run,
    /// and cancels pending waits for containers that have been deleted. `appRoot` is the engine's data folder, where
    /// the boot logs are ("" while it isn't known yet).
    public func sync(
        runningContainers: [(id: String, startedDate: Date?)],
        existingIDs: Set<String>,
        appRoot: String
    ) {
        queue.async { [self] in
            guard !invalidated else { return }
            self.appRoot = appRoot
            let now = Date()
            let runningIDs = Set(runningContainers.map(\.id))

            // Cancel waits immediately for deleted containers; expire stale stopped waits after grace window.
            for id in Array(pending.keys) {
                if !existingIDs.contains(id) {
                    pending.removeValue(forKey: id)
                } else if !runningIDs.contains(id) {
                    if let stoppedAt = pending[id]?.stoppedSince {
                        if now.timeIntervalSince(stoppedAt) > Self.stoppedGraceSeconds {
                            pending.removeValue(forKey: id)
                        }
                    } else {
                        pending[id]?.stoppedSince = now
                    }
                }
            }
            for id in Array(failedRuns.keys) where !runningIDs.contains(id) {
                failedRuns.removeValue(forKey: id)
            }

            guard now >= reconnectBlockedUntil else { return }

            for item in runningContainers {
                if let failedStart = failedRuns[item.id], failedStart == item.startedDate {
                    continue
                }
                failedRuns.removeValue(forKey: item.id)

                if let existing = pending[item.id] {
                    // Same continuous run is already being awaited.
                    if existing.stoppedSince == nil && existing.startedDate == item.startedDate {
                        if existing.bootLog == nil { pending[item.id]?.bootLog = openBootLogLocked(id: item.id) }
                        continue
                    }
                    // Container restarted (either stopped->running or new startedDate): replace wait token.
                    pending.removeValue(forKey: item.id)
                }
                armWaitLocked(id: item.id, startedDate: item.startedDate)
            }
        }
    }

    /// Cancels the wait for one container (for example, when deleted).
    public func cancelWait(for containerID: String) {
        queue.async { [self] in
            pending.removeValue(forKey: containerID)
            failedRuns.removeValue(forKey: containerID)
        }
    }

    /// Drops the waiter's connection and pending waits (e.g. after engine stop/restart).
    public func reset() {
        queue.async { [self] in
            pending.removeAll(keepingCapacity: false)
            failedRuns.removeAll(keepingCapacity: false)
            reconnectBlockedUntil = .distantPast
            dropConnectionLocked(matching: nil)
        }
    }

    /// Cancels the dedicated XPC connection cleanly on app termination.
    public func invalidate() {
        queue.sync { [self] in
            invalidated = true
            pending.removeAll(keepingCapacity: false)
            failedRuns.removeAll(keepingCapacity: false)
            dropConnectionLocked(matching: nil)
        }
    }

    // MARK: - Private Serialized XPC Transport

    private func connectionLocked() -> xpc_connection_t {
        if let existing = connection { return existing }
        let conn = serviceName.withCString { name in
            xpc_connection_create_mach_service(name, queue, 0)
        }
        xpc_connection_set_event_handler(conn) { [weak self] event in
            guard let self else { return }
            if xpc_get_type(event) == XPC_TYPE_ERROR,
               xpc_equal(event, XPC_ERROR_CONNECTION_INVALID) || xpc_equal(event, XPC_ERROR_CONNECTION_INTERRUPTED) {
                self.handleConnectionDropLocked(matching: conn)
            }
        }
        xpc_connection_resume(conn)
        connection = conn
        return conn
    }

    private func handleConnectionDropLocked(matching target: xpc_connection_t) {
        guard let current = connection, xpc_equal(current, target) else { return }
        dropConnectionLocked(matching: target)
        pending.removeAll(keepingCapacity: false)
        // Brief backoff so a stopped or unreachable apiserver never causes tight reconnect loops.
        reconnectBlockedUntil = Date().addingTimeInterval(5)
    }

    private func dropConnectionLocked(matching target: xpc_connection_t?) {
        if let target {
            if let current = connection, xpc_equal(current, target) {
                connection = nil
            }
            xpc_connection_cancel(target)
        } else if let current = connection {
            connection = nil
            xpc_connection_cancel(current)
        }
    }

    private func openBootLogLocked(id: String) -> FileHandle? {
        guard !appRoot.isEmpty, pending.values.count(where: { $0.bootLog != nil }) < Self.maxOpenBootLogs else { return nil }
        return FileHandle(forReadingAtPath: BootLog.path(appRoot: appRoot, id: id))
    }

    private func armWaitLocked(id: String, startedDate: Date?) {
        guard !invalidated else { return }
        let token = UUID()
        pending[id] = PendingWait(token: token, startedDate: startedDate, stoppedSince: nil, bootLog: openBootLogLocked(id: id))

        let conn = connectionLocked()
        let request = xpc_dictionary_create(nil, nil, 0)
        XPCExitWaitProtocol.routeKey.withCString { key in
            XPCExitWaitProtocol.routeValue.withCString { value in
                xpc_dictionary_set_string(request, key, value)
            }
        }
        XPCExitWaitProtocol.idKey.withCString { key in
            id.withCString { value in
                xpc_dictionary_set_string(request, key, value)
            }
        }
        XPCExitWaitProtocol.processIdentifierKey.withCString { key in
            id.withCString { value in
                xpc_dictionary_set_string(request, key, value)
            }
        }

        xpc_connection_send_message_with_reply(conn, request, queue) { [weak self] reply in
            guard let self, !self.invalidated else { return }
            guard let wait = self.pending[id], wait.token == token else { return }
            self.pending.removeValue(forKey: id)

            let replyType = xpc_get_type(reply)
            if replyType == XPC_TYPE_ERROR {
                if xpc_equal(reply, XPC_ERROR_CONNECTION_INVALID) || xpc_equal(reply, XPC_ERROR_CONNECTION_INTERRUPTED) {
                    self.handleConnectionDropLocked(matching: conn)
                }
                return
            }

            guard replyType == XPC_TYPE_DICTIONARY else {
                self.failedRuns[id] = startedDate
                return
            }
            let fields = Self.extractFields(from: reply)
            switch XPCExitWaitProtocol.decodeReply(containerID: id, fields: fields, now: Date()) {
            case .success(var result):
                if result.exitCode != 0,
                   let log = wait.bootLog ?? FileHandle(forReadingAtPath: BootLog.path(appRoot: self.appRoot, id: id)) {
                    result.engineSignals = BootLog.engineSignals(in: BootLog.tail(log), containerID: id)
                }
                self.onExit(result)
            case .failure:
                // Per-container server errors or unrecognized replies drop only this wait (never other waits)
                // and remember this run so sync does not re-send `containerWait` every 6 s.
                self.failedRuns[id] = startedDate
            }
        }
    }

    private static func extractFields(from reply: xpc_object_t) -> XPCExitWaitReplyFields {
        let errorMessage = extractError(from: reply)
        let exitCode = extractExitCode(from: reply)
        let (nanos, secs, iso) = extractExitedAt(from: reply)
        return XPCExitWaitReplyFields(
            exitCode: exitCode,
            exitedAtNanos: nanos,
            exitedAtSeconds: secs,
            exitedAtISO8601: iso,
            errorMessage: errorMessage
        )
    }

    private static func extractExitCode(from reply: xpc_object_t) -> Int64? {
        let val: xpc_object_t? = XPCExitWaitProtocol.exitCodeKey.withCString { xpc_dictionary_get_value(reply, $0) }
        guard let val else { return nil }
        let type = xpc_get_type(val)
        if type == XPC_TYPE_INT64 {
            return xpc_int64_get_value(val)
        }
        if type == XPC_TYPE_UINT64 {
            return Int64(clamping: xpc_uint64_get_value(val))
        }
        return nil
    }

    private static func extractExitedAt(from reply: xpc_object_t) -> (nanos: Int64?, secs: Double?, iso: String?) {
        let val: xpc_object_t? = XPCExitWaitProtocol.exitedAtKey.withCString { xpc_dictionary_get_value(reply, $0) }
        guard let val else { return (nil, nil, nil) }
        let type = xpc_get_type(val)
        if type == XPC_TYPE_DATE {
            return (xpc_date_get_value(val), nil, nil)
        }
        if type == XPC_TYPE_DOUBLE {
            return (nil, xpc_double_get_value(val), nil)
        }
        if type == XPC_TYPE_INT64 {
            return (nil, Double(xpc_int64_get_value(val)), nil)
        }
        if type == XPC_TYPE_STRING, let ptr = xpc_string_get_string_ptr(val) {
            return (nil, nil, String(cString: ptr))
        }
        return (nil, nil, nil)
    }

    private static func extractError(from reply: xpc_object_t) -> String? {
        for key in [XPCExitWaitProtocol.errorKey, XPCExitWaitProtocol.xpcErrorKey] {
            let value: xpc_object_t? = key.withCString { xpc_dictionary_get_value(reply, $0) }
            guard let value else { continue }
            let type = xpc_get_type(value)
            if type == XPC_TYPE_STRING, let ptr = xpc_string_get_string_ptr(value) {
                let text = String(cString: ptr)
                return text.isEmpty ? "server error" : text
            }
            if type == XPC_TYPE_DATA {
                let len = xpc_data_get_length(value)
                if len > 0, let ptr = xpc_data_get_bytes_ptr(value) {
                    let data = Data(bytes: ptr, count: len)
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        return text
                    }
                }
                return "server error (\(len) bytes)"
            }
            if type == XPC_TYPE_DICTIONARY {
                if let msg = xpc_dictionary_get_string(value, "message") {
                    return String(cString: msg)
                }
                if let desc = xpc_dictionary_get_string(value, "description") {
                    return String(cString: desc)
                }
                return "server error"
            }
            return "server error"
        }
        return nil
    }
}
#endif
