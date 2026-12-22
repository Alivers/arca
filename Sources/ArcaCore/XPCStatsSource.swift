#if canImport(XPC)
import Foundation
import XPC

/// Direct `StatsSource` talking to Apple Container's `com.apple.container.apiserver` Mach service
/// via the plain C XPC API (`xpc_connection_create_mach_service`), off the main actor.
///
/// Maintains one long-lived connection (reconnecting on `XPC_ERROR_CONNECTION_INVALID` /
/// `XPC_ERROR_CONNECTION_INTERRUPTED`), enforces a per-request timeout, and derives `cpuUtilization`
/// from consecutive `cpuUsageUsec` counter deltas with zero 2 s CLI wait.
public final class XPCStatsSource: StatsSource, @unchecked Sendable {
    public let serviceName: String
    public let requestTimeout: TimeInterval

    private let queue = DispatchQueue(label: "dev.aliver.arca.xpc-stats", qos: .utility)
    private var connection: xpc_connection_t?
    /// Separate delta trackers per consumer so ~1.5 s Live reads never shorten the 1 s history loop's CPU window.
    private var deltaTrackers: [StatsConsumer: XPCStatsDeltaTracker] = [:]

    public init(
        serviceName: String = XPCStatsProtocol.machServiceName,
        requestTimeout: TimeInterval = 5
    ) {
        self.serviceName = serviceName
        self.requestTimeout = max(0.5, requestTimeout)
    }

    deinit {
        if let connection {
            xpc_connection_cancel(connection)
        }
    }

    /// Reads stats for all requested container / node IDs concurrently over the single long-lived XPC connection.
    /// Per-ID server errors (e.g. a container that stopped since the last list) are skipped so healthy containers
    /// keep their partial results; transport/schema failures propagate to trigger CLI fallback.
    public func readStats(ids: [String], consumer: StatsConsumer = .history) async throws -> [ContainerStats] {
        guard !ids.isEmpty else { return [] }
        if ids.count == 1 {
            do {
                return [try await fetchOne(id: ids[0], consumer: consumer)]
            } catch let error as XPCStatsError {
                if case .serverError = error { return [] }
                throw error
            }
        }

        let order = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var succeeded: [(Int, ContainerStats)] = []
        var transportFailure: XPCStatsError?
        var timeoutFailure: XPCStatsError?

        await withTaskGroup(of: (Int, Result<ContainerStats, Error>).self) { group in
            for id in ids {
                group.addTask { [self] in
                    do {
                        let row = try await self.fetchOne(id: id, consumer: consumer)
                        return (order[id] ?? 0, .success(row))
                    } catch {
                        return (order[id] ?? 0, .failure(error))
                    }
                }
            }
            for await (idx, outcome) in group {
                switch outcome {
                case .success(let row):
                    succeeded.append((idx, row))
                case .failure(let error):
                    if let xpcError = error as? XPCStatsError {
                        switch xpcError {
                        case .serviceUnavailable, .unknownShape:
                            if transportFailure == nil { transportFailure = xpcError }
                        case .timeout:
                            if timeoutFailure == nil { timeoutFailure = xpcError }
                        case .serverError:
                            // Stale/stopped container ID: skip without failing healthy siblings or latching fallback.
                            break
                        }
                    }
                }
            }
        }

        try Task.checkCancellation()
        if let transportFailure {
            throw transportFailure
        }
        if !succeeded.isEmpty {
            return succeeded.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if let timeoutFailure {
            throw timeoutFailure
        }
        return []
    }

    /// Drops the current XPC connection and clears CPU delta baselines (e.g. after engine restart).
    public func reset() {
        queue.async { [self] in
            dropConnectionLocked(matching: nil)
            deltaTrackers.removeAll(keepingCapacity: false)
        }
    }

    /// Cancels the long-lived XPC connection cleanly on app termination.
    public func invalidate() {
        queue.sync { [self] in
            dropConnectionLocked(matching: nil)
        }
    }

    // MARK: - Private Serialized XPC Transport

    /// Tracks cancellation state for one in-flight XPC request; all access occurs strictly on `queue`.
    private final class RequestCancelBox: @unchecked Sendable {
        var cancelled = false
        var cancelAction: (() -> Void)?

        func cancel() {
            cancelled = true
            let action = cancelAction
            cancelAction = nil
            action?()
        }
    }

    private func fetchOne(id: String, consumer: StatsConsumer) async throws -> ContainerStats {
        try Task.checkCancellation()
        let cancelBox = RequestCancelBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if cancelBox.cancelled || Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    sendLocked(id: id, consumer: consumer, allowReconnect: true, cancelBox: cancelBox) { result in
                        continuation.resume(with: result)
                    }
                }
            }
        } onCancel: { [queue] in
            queue.async { cancelBox.cancel() }
        }
    }

    private func connectionLocked() -> xpc_connection_t {
        if let existing = connection { return existing }
        let conn = serviceName.withCString { name in
            xpc_connection_create_mach_service(name, queue, 0)
        }
        xpc_connection_set_event_handler(conn) { [weak self] event in
            guard let self else { return }
            if xpc_get_type(event) == XPC_TYPE_ERROR,
               xpc_equal(event, XPC_ERROR_CONNECTION_INVALID) || xpc_equal(event, XPC_ERROR_CONNECTION_INTERRUPTED) {
                self.dropConnectionLocked(matching: conn)
            }
        }
        xpc_connection_resume(conn)
        connection = conn
        return conn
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

    private func sendLocked(
        id: String,
        consumer: StatsConsumer,
        allowReconnect: Bool,
        cancelBox: RequestCancelBox,
        completion: @escaping (Result<ContainerStats, Error>) -> Void
    ) {
        guard !cancelBox.cancelled else {
            completion(.failure(CancellationError()))
            return
        }
        let conn = connectionLocked()
        let request = xpc_dictionary_create(nil, nil, 0)
        XPCStatsProtocol.routeKey.withCString { key in
            XPCStatsProtocol.routeValue.withCString { value in
                xpc_dictionary_set_string(request, key, value)
            }
        }
        XPCStatsProtocol.idKey.withCString { key in
            id.withCString { value in
                xpc_dictionary_set_string(request, key, value)
            }
        }

        // Both the reply handler, cancellation handler, and timeout work item execute on the same serial `queue`,
        // so `finished` guarantees single-shot completion without extra locks.
        var finished = false
        // A timeout fails only this request: cancelling the shared connection would also abort every sibling request
        // in flight. A dead connection is still dropped by its event handler, and repeated all-timeout reads latch the
        // CLI fallback in `FallbackStatsSource`.
        let timeoutWork = DispatchWorkItem {
            guard !finished else { return }
            finished = true
            cancelBox.cancelAction = nil
            completion(.failure(XPCStatsError.timeout(id)))
        }
        cancelBox.cancelAction = {
            guard !finished else { return }
            finished = true
            timeoutWork.cancel()
            completion(.failure(CancellationError()))
        }
        queue.asyncAfter(deadline: .now() + requestTimeout, execute: timeoutWork)

        xpc_connection_send_message_with_reply(conn, request, queue) { [weak self] reply in
            guard !finished else { return }
            finished = true
            timeoutWork.cancel()
            cancelBox.cancelAction = nil

            guard let self else {
                completion(.failure(XPCStatsError.serviceUnavailable("stats source deallocated")))
                return
            }

            let replyType = xpc_get_type(reply)
            if replyType == XPC_TYPE_ERROR {
                let isReconnectable = xpc_equal(reply, XPC_ERROR_CONNECTION_INTERRUPTED)
                    || xpc_equal(reply, XPC_ERROR_CONNECTION_INVALID)
                self.dropConnectionLocked(matching: conn)
                if allowReconnect && isReconnectable && !cancelBox.cancelled {
                    self.sendLocked(id: id, consumer: consumer, allowReconnect: false, cancelBox: cancelBox, completion: completion)
                    return
                }
                let desc = Self.errorDescription(from: reply)
                completion(.failure(XPCStatsError.serviceUnavailable(desc)))
                return
            }

            guard replyType == XPC_TYPE_DICTIONARY else {
                completion(.failure(XPCStatsError.unknownShape("reply was not an XPC dictionary")))
                return
            }

            if let serverError = Self.extractServerError(from: reply) {
                completion(.failure(XPCStatsError.serverError(serverError)))
                return
            }

            var length = 0
            let rawPointer = XPCStatsProtocol.statisticsKey.withCString { key in
                xpc_dictionary_get_data(reply, key, &length)
            }
            guard let rawPointer, length > 0 else {
                completion(.failure(XPCStatsError.unknownShape("missing statistics data in reply")))
                return
            }

            let payload = Data(bytes: rawPointer, count: length)
            do {
                let decoded = try XPCStatsProtocol.decodeStatistics(payload, expectedID: id)
                let withCPU = self.applyDeltaLocked(decoded, consumer: consumer, at: Date())
                completion(.success(withCPU))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func applyDeltaLocked(_ raw: ContainerStats, consumer: StatsConsumer, at now: Date) -> ContainerStats {
        var tracker = deltaTrackers[consumer] ?? XPCStatsDeltaTracker()
        // Live and recordings borrow a read-only copy of `.history`'s baseline when they have none or theirs is from a
        // pause, so their first tick (or the first one of a later recording) is the CPU since `.history`'s last reading,
        // not since their own last reading minutes ago; `.history`'s baseline is untouched.
        tracker.adoptNewer(XPCStatsDeltaTracker.borrowing(consumer) ? deltaTrackers[.history]?.baselines[raw.id] : nil,
                           for: raw.id, now: now)
        let updated = tracker.apply(to: raw, at: now)
        deltaTrackers[consumer] = tracker
        return updated
    }

    private static func errorDescription(from errorObject: xpc_object_t) -> String {
        if let cstr = xpc_dictionary_get_string(errorObject, XPC_ERROR_KEY_DESCRIPTION) {
            return String(cString: cstr)
        }
        return "XPC connection error"
    }

    private static func extractServerError(from reply: xpc_object_t) -> String? {
        for key in [XPCStatsProtocol.errorKey, "error"] {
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
