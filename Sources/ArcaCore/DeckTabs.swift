import Foundation

/// What Arca knows for certain about which resources exist, from list reads that succeeded.
/// A `nil` field means that list was not read, or its read failed: nothing about that kind is known.
public struct SwitchboardInventory: Equatable, Sendable {
    /// Container IDs from `container list --all`.
    public var containers: Set<String>?
    /// Image references from `image list` (compared with `ImageReference.sameImage`).
    public var images: [String]?
    /// Whether Column 02 has an unused-images group (needs both the image and the container list).
    public var hasUnusedImages: Bool?
    public var networks: Set<String>?
    public var volumes: Set<String>?
    /// Cluster name → node names, from `cluster list --format json`.
    public var clusters: [String: Set<String>]?
    public var machines: Set<String>?
    /// Saved registry logins, by hostname.
    public var registries: Set<String>?
    /// Compose stacks Switchboard shows (running ones and remembered files that are down).
    public var stacks: Set<String>?

    public init(
        containers: Set<String>? = nil,
        images: [String]? = nil,
        hasUnusedImages: Bool? = nil,
        networks: Set<String>? = nil,
        volumes: Set<String>? = nil,
        clusters: [String: Set<String>]? = nil,
        machines: Set<String>? = nil,
        registries: Set<String>? = nil,
        stacks: Set<String>? = nil
    ) {
        self.containers = containers; self.images = images; self.hasUnusedImages = hasUnusedImages
        self.networks = networks; self.volumes = volumes; self.clusters = clusters
        self.machines = machines; self.registries = registries; self.stacks = stacks
    }

    /// `true` when the resource is listed, `false` when its list was read and it is not there,
    /// `nil` when its list is unknown or the target is not a listed resource (engine, builder, DNS,
    /// the generic registries tab): those never count as gone.
    public func contains(_ target: SwitchboardResourceID) -> Bool? {
        switch target {
        case .engine, .builder, .dns:
            return nil
        case .registry(let host):
            if host.isEmpty { return nil }
            return registries.map { $0.contains(host) }
        case .container(let id):
            return containers.map { $0.contains(id) }
        case .image(let ref):
            return images.map { $0.contains { ImageReference.sameImage($0, ref) } }
        case .unusedImages:
            return hasUnusedImages
        case .network(let name):
            return networks.map { $0.contains(name) }
        case .volume(let name):
            return volumes.map { $0.contains(name) }
        case .cluster(let name):
            return clusters.map { $0[name] != nil }
        case .clusterNode(let cluster, let node):
            return clusters.map { $0[cluster]?.contains(node) == true }
        case .machine(let name):
            return machines.map { $0.contains(name) }
        case .stack(let name):
            return stacks.map { $0.contains(name) }
        }
    }

    /// Lays the lists known in `newer` over this one; lists `newer` does not know keep their last known value.
    public func merging(_ newer: SwitchboardInventory) -> SwitchboardInventory {
        SwitchboardInventory(
            containers: newer.containers ?? containers,
            images: newer.images ?? images,
            hasUnusedImages: newer.hasUnusedImages ?? hasUnusedImages,
            networks: newer.networks ?? networks,
            volumes: newer.volumes ?? volumes,
            clusters: newer.clusters ?? clusters,
            machines: newer.machines ?? machines,
            registries: newer.registries ?? registries,
            stacks: newer.stacks ?? stacks
        )
    }
}

/// Decides when a deck tab's resource is gone, from successive list reads, so its tab can close by itself
/// (whether it was deleted in Arca or with the `container` CLI).
///
/// - A tab whose resource has been listed since it was pinned closes on the first successful read without it.
/// - A tab whose resource was never listed (pinned from an old Changes entry, or just before a create shows up)
///   closes only after `unseenMissLimit` successful reads in a row without it.
/// - Failed or skipped reads (`nil` in the inventory), a stopped engine and stopped resources never close anything.
public struct SwitchboardDeckTabTracker: Equatable, Sendable {
    public static let unseenMissLimit = 2

    private var seen: Set<SwitchboardResourceID> = []
    private var misses: [SwitchboardResourceID: Int] = [:]

    public init() {}

    /// Starts over for a tab that is (re)pinned, so an earlier sighting of the same resource does not count.
    public mutating func reset(_ target: SwitchboardResourceID) {
        seen.remove(target)
        misses[target] = nil
    }

    /// Feeds one pass of list reads and returns the watched targets whose resource is gone, in `watched` order.
    public mutating func gone(among watched: [SwitchboardResourceID], in inventory: SwitchboardInventory) -> [SwitchboardResourceID] {
        let watchedSet = Set(watched)
        seen.formIntersection(watchedSet)
        misses = misses.filter { watchedSet.contains($0.key) }
        var result: [SwitchboardResourceID] = []
        for target in watched {
            switch inventory.contains(target) {
            case .none:
                continue
            case .some(true):
                seen.insert(target)
                misses[target] = nil
            case .some(false):
                let count = (misses[target] ?? 0) + 1
                if seen.contains(target) || count >= Self.unseenMissLimit {
                    result.append(target)
                    seen.remove(target)
                    misses[target] = nil
                } else {
                    misses[target] = count
                }
            }
        }
        return result
    }
}

/// The deck tab row: which tabs stay and which one shows after some close.
public enum SwitchboardDeckTabs {
    /// Removes `closing` from `pinned`. When the active tab closes, the tab that was to its right takes over
    /// (like closing a browser tab), else the nearest one to its left, else the engine tab, which is pinned again.
    public static func close(
        _ closing: Set<SwitchboardResourceID>,
        pinned: [SwitchboardResourceID],
        active: SwitchboardResourceID
    ) -> (pinned: [SwitchboardResourceID], active: SwitchboardResourceID) {
        let remaining = pinned.filter { !closing.contains($0) }
        guard !remaining.isEmpty else { return ([.engine], .engine) }
        guard closing.contains(active) else { return (remaining, active) }
        guard let index = pinned.firstIndex(of: active) else { return (remaining, remaining[0]) }
        if let right = pinned[(index + 1)...].first(where: { !closing.contains($0) }) {
            return (remaining, right)
        }
        if let left = pinned[..<index].last(where: { !closing.contains($0) }) {
            return (remaining, left)
        }
        return (remaining, remaining[0])
    }
}
