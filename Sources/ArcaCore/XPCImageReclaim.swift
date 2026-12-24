import Foundation
#if canImport(XPC)
import XPC
#endif

/// What "Remove all unused images" really frees, from Apple Container's own image accounting.
///
/// `system df` counts every image no container runs as reclaimable, including the images `image list` hides
/// (the VM init image, and the builder image while no builder exists). Arca never deletes those: its cleanup
/// is `image delete <unused tagged refs>` then `image prune`. So Arca asks the images service the same
/// question `system df` asks, with the images it keeps (in use, plus every hidden image) as the active set;
/// the reply counts shared layers and unpacked snapshots exactly once, the way the service frees them.
/// Read-only: `imageList` and `imageDiskUsage` change nothing.
public enum XPCImageReclaimProtocol {
    public static let machServiceName = "com.apple.container.core.container-core-images"
    public static let routeKey = "com.apple.container.xpc.route"
    public static let errorKey = "com.apple.container.xpc.error"
    public static let listRoute = "imageList"
    public static let diskUsageRoute = "imageDiskUsage"
    public static let descriptionsKey = "imageDescriptions"
    public static let activeReferencesKey = "activeImageReferences"
    public static let reclaimableKey = "reclaimableSize"

    /// One image as the store holds it: its full reference and its index (descriptor) digest.
    public struct StoredImage: Equatable, Sendable {
        public var reference: String
        public var digest: String
        public init(reference: String, digest: String) {
            self.reference = reference
            self.digest = digest
        }
    }

    /// Decodes the `imageDescriptions` JSON (`[{"reference": …, "descriptor": {"digest": …}}]`).
    public static func decodeDescriptions(_ data: Data) throws -> [StoredImage] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw XPCStatsError.unknownShape("imageDescriptions is not a JSON array of objects")
        }
        return try array.map { object in
            guard let reference = object["reference"] as? String, !reference.isEmpty,
                  let descriptor = object["descriptor"] as? [String: Any],
                  let digest = descriptor["digest"] as? String, !digest.isEmpty else {
                throw XPCStatsError.unknownShape("image description without reference or descriptor digest")
            }
            return StoredImage(reference: reference, digest: digest)
        }
    }

    /// References to report as active: every stored image except the listed ones the cleanup deletes.
    /// Matching is by index digest, because `image list` shows short names (`postgres:16`) while the store holds
    /// full ones (`docker.io/library/postgres:16`). A stored image whose digest `image list` never showed is hidden
    /// (init or builder image) and so is kept; a digest that a kept listed image shares stays too.
    public static func keptReferences(stored: [StoredImage], listed: [ImageRow], deleted: Set<String>) -> Set<String> {
        let listedDigests = Set(listed.map(\.digest))
        let keptDigests = Set(listed.filter { !deleted.contains($0.reference) }.map(\.digest))
        return Set(stored.filter { keptDigests.contains($0.digest) || !listedDigests.contains($0.digest) }.map(\.reference))
    }
}

#if canImport(XPC)
/// One-shot read of the bytes Arca's image cleanup frees, over a short-lived connection to the images service.
/// Any failure returns nil, and Arca falls back to `system df`'s figure.
public enum XPCImageReclaimReader {
    /// - Parameters:
    ///   - listed: `image list` rows, as Arca shows them.
    ///   - deleted: references of the listed images the cleanup deletes (unused tagged + untagged).
    public static func reclaimableBytes(listed: [ImageRow], deleted: Set<String>, timeout: TimeInterval = 8) async -> Int64? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "dev.aliver.arca.xpc-image-reclaim", qos: .utility)
            queue.async {
                let conn = XPCImageReclaimProtocol.machServiceName.withCString {
                    xpc_connection_create_mach_service($0, queue, 0)
                }
                xpc_connection_set_event_handler(conn) { _ in }
                xpc_connection_resume(conn)

                var finished = false
                func finish(_ value: Int64?) {
                    guard !finished else { return }
                    finished = true
                    xpc_connection_cancel(conn)
                    continuation.resume(returning: value)
                }
                queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }

                let list = request(route: XPCImageReclaimProtocol.listRoute)
                xpc_connection_send_message_with_reply(conn, list, queue) { reply in
                    guard !finished, let data = payload(reply, key: XPCImageReclaimProtocol.descriptionsKey),
                          let stored = try? XPCImageReclaimProtocol.decodeDescriptions(data) else { return finish(nil) }
                    let kept = XPCImageReclaimProtocol.keptReferences(stored: stored, listed: listed, deleted: deleted)
                    guard let keptData = try? JSONEncoder().encode(kept.sorted()) else { return finish(nil) }
                    let usage = request(route: XPCImageReclaimProtocol.diskUsageRoute)
                    keptData.withUnsafeBytes { buffer in
                        XPCImageReclaimProtocol.activeReferencesKey.withCString { key in
                            xpc_dictionary_set_data(usage, key, buffer.baseAddress!, buffer.count)
                        }
                    }
                    xpc_connection_send_message_with_reply(conn, usage, queue) { reply in
                        guard !finished, isSuccess(reply) else { return finish(nil) }
                        let bytes = XPCImageReclaimProtocol.reclaimableKey.withCString { xpc_dictionary_get_uint64(reply, $0) }
                        finish(Int64(clamping: bytes))
                    }
                }
            }
        }
    }

    private static func request(route: String) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        XPCImageReclaimProtocol.routeKey.withCString { key in
            route.withCString { xpc_dictionary_set_string(message, key, $0) }
        }
        return message
    }

    private static func isSuccess(_ reply: xpc_object_t) -> Bool {
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else { return false }
        let error = XPCImageReclaimProtocol.errorKey.withCString { xpc_dictionary_get_value(reply, $0) }
        return error == nil
    }

    private static func payload(_ reply: xpc_object_t, key: String) -> Data? {
        guard isSuccess(reply) else { return nil }
        var length = 0
        guard let pointer = key.withCString({ xpc_dictionary_get_data(reply, $0, &length) }), length > 0 else { return nil }
        return Data(bytes: pointer, count: length)
    }
}
#endif
