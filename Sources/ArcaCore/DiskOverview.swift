import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: - Host Disk Capacity & Per-Bundle Allocated Size Scanner

/// Free and total capacity of the macOS volume holding Apple Container's `appRoot`.
public struct HostDiskCapacity: Equatable, Sendable {
    public var availableBytes: Int64
    public var totalBytes: Int64

    public init(availableBytes: Int64, totalBytes: Int64) {
        self.availableBytes = max(0, availableBytes)
        self.totalBytes = max(0, totalBytes)
    }

    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }
}

/// Off-main filesystem scan of `<appRoot>/containers/*` bundle sizes, Linux machine disks
/// (`DiskStorageScanner.machinesPath`) and host volume capacity.
public struct DiskStorageSnapshot: Equatable, Sendable {
    public var bundleSizes: [String: Int64]
    /// Allocated bytes of each Linux machine's own folder (`<appRoot>/plugin-state/machine-apiserver/machines/<name>`:
    /// its `rootfs.ext4` disk, config and logs), by machine name. A running machine also has a container bundle
    /// `<name>-<6 hex>` in `bundleSizes`.
    public var machineSizes: [String: Int64]
    public var hostDisk: HostDiskCapacity?

    public init(bundleSizes: [String: Int64] = [:], machineSizes: [String: Int64] = [:], hostDisk: HostDiskCapacity? = nil) {
        self.bundleSizes = bundleSizes
        self.machineSizes = machineSizes
        self.hostDisk = hostDisk
    }
}

/// Walks `<appRoot>/containers/*` and the machine service's `machines/*` off the main thread to read real allocated
/// sizes and host disk capacity.
public enum DiskStorageScanner {
    /// Where Apple Container 1.8.0 keeps Linux machines, relative to the app root: the machine API server is a plugin and
    /// its `MachinesService` roots at `PluginStateRoot(plugin: "machine-apiserver")`, i.e. `<appRoot>/plugin-state/
    /// machine-apiserver`, with one folder per machine under `machines/`.
    public static let machinesPath = "plugin-state/machine-apiserver/machines"

    /// Reads allocated sizes of every bundle directory under `<appRoot>/containers` and every machine folder under
    /// `<appRoot>/plugin-state/machine-apiserver/machines`, and the free/total capacity of the volume holding `appRoot`.
    /// Safe to call from a detached utility task.
    public static func scan(appRoot: String) -> DiskStorageSnapshot {
        let trimmed = appRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return DiskStorageSnapshot() }

        let rootURL = URL(fileURLWithPath: trimmed, isDirectory: true)
        let host = hostDiskCapacity(for: rootURL)
        let containersURL = rootURL.appendingPathComponent("containers", isDirectory: true)
        let sizes = scanBundleDirectory(containersURL)
        let machines = scanBundleDirectory(rootURL.appendingPathComponent(machinesPath, isDirectory: true))
        return DiskStorageSnapshot(bundleSizes: sizes, machineSizes: machines, hostDisk: host)
    }

    /// Scans immediate subdirectories of `containersURL` and maps each bundle directory name to its
    /// total allocated bytes on disk.
    public static func scanBundleDirectory(_ containersURL: URL) -> [String: Int64] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: containersURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var result: [String: Int64] = [:]
        for child in children {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            result[child.lastPathComponent] = bundleAllocatedBytes(at: child)
        }
        return result
    }

    /// Sums `.totalFileAllocatedSizeKey` (falling back to `.fileAllocatedSizeKey`) for all regular files
    /// inside a container bundle directory. Bundles hold only a few files, so this walk stays bounded by
    /// mount point, depth, and entry count to guarantee it never traverses huge or mounted trees.
    public static func bundleAllocatedBytes(at bundleURL: URL, maxDepth: Int = 4, maxEntries: Int = 4096) -> Int64 {
        let fm = FileManager.default
        #if canImport(Darwin)
        let rootVolumeID = (try? bundleURL.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .volumeIdentifierKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey
        ]
        guard let enumerator = fm.enumerator(at: bundleURL, includingPropertiesForKeys: keys, options: []) else {
            return 0
        }
        var total: Int64 = 0
        var visited = 0
        let keySet = Set(keys)
        for case let fileURL as URL in enumerator {
            visited += 1
            if visited > maxEntries { break }
            guard let values = try? fileURL.resourceValues(forKeys: keySet) else { continue }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if let rootVolumeID, let itemVolumeID = values.volumeIdentifier, !rootVolumeID.isEqual(itemVolumeID) {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true {
                if enumerator.level >= maxDepth { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if let allocated = values.totalFileAllocatedSize {
                total += Int64(max(0, allocated))
            } else if let allocated = values.fileAllocatedSize {
                total += Int64(max(0, allocated))
            }
        }
        return total
        #else
        var rootStat = stat()
        let hasRootDev = lstat(bundleURL.path, &rootStat) == 0
        guard let enumerator = fm.enumerator(at: bundleURL, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey], options: []) else {
            return 0
        }
        var total: Int64 = 0
        var visited = 0
        for case let fileURL as URL in enumerator {
            visited += 1
            if visited > maxEntries { break }
            var st = stat()
            guard lstat(fileURL.path, &st) == 0 else { continue }
            if hasRootDev && st.st_dev != rootStat.st_dev {
                if (st.st_mode & S_IFMT) == S_IFDIR { enumerator.skipDescendants() }
                continue
            }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                if enumerator.level >= maxDepth { enumerator.skipDescendants() }
                continue
            }
            if fileType == S_IFREG {
                total += Int64(max(0, st.st_blocks)) * 512
            }
        }
        return total
        #endif
    }

    /// Reads free (for important usage) and total capacity of the volume holding `url`.
    public static func hostDiskCapacity(for url: URL) -> HostDiskCapacity? {
        #if canImport(Darwin)
        var probe = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? probe.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else {
            return nil
        }
        let available = values.volumeAvailableCapacityForImportantUsage ?? 0
        return HostDiskCapacity(availableBytes: max(0, available), totalBytes: Int64(total))
        #else
        return nil
        #endif
    }
}

// MARK: - Disk Overview Breakdown Model

/// Complete disk usage breakdown built from `container system df`, runtime resources, and per-bundle sizes.
/// Corrects `system df`'s container reclaimable overcounting by separating the BuildKit cache (`buildkit` bundle)
/// and read-only machine/cluster-node bundles from user containers.
public struct DiskOverview: Equatable, Sendable {
    public enum CategoryKind: String, CaseIterable, Identifiable, Sendable {
        case images
        case volumes
        case containers
        case buildCache
        case machinesAndNodes

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .images: "Images"
            case .volumes: "Volumes"
            case .containers: "Containers"
            case .buildCache: "Build cache"
            case .machinesAndNodes: "Machines & cluster nodes"
            }
        }

        public var shortTitle: String {
            switch self {
            case .images: "Images"
            case .volumes: "Volumes"
            case .containers: "Containers"
            case .buildCache: "Build cache"
            case .machinesAndNodes: "VMs & nodes"
            }
        }
    }

    public enum ItemState: Equatable, Hashable, Sendable {
        case inUse(String)
        case unused
        case dangling
        case unattached
        case stopped
        case buildCache(running: Bool)
        case protected(String)

        /// True when the item can be cleaned up from the Disk overview.
        public var isReclaimable: Bool {
            switch self {
            case .unused, .dangling, .unattached, .stopped, .buildCache:
                return true
            case .inUse, .protected:
                return false
            }
        }

        /// True when the item accepts a selection checkbox for selective deletion (`image delete`, `volume delete`, `delete`).
        /// Dangling images stay out of per-item `image delete` because Apple Container 1.8.0's `ClientImage.get(names:)`
        /// parses references through `Reference.parse` and annotation lookup, whereas `image prune` deletes untagged
        /// images directly and cleans up orphaned blobs.
        public var isSelectable: Bool {
            switch self {
            case .unused, .unattached, .stopped:
                return true
            case .dangling, .buildCache, .inUse, .protected:
                return false
            }
        }

        public var label: String {
            switch self {
            case .inUse(let reason): return reason
            case .unused: return "unused"
            case .dangling: return "dangling"
            case .unattached: return "unattached"
            case .stopped: return "stopped"
            case .buildCache(let running): return running ? "running · cache" : "stopped · cache"
            case .protected(let reason): return reason
            }
        }
    }

    public struct Item: Identifiable, Equatable, Hashable, Sendable {
        /// Exact CLI identifier passed to delete commands (image ref, volume name, container ID, or bundle ID).
        public var id: String
        /// Compact human-readable name shown in the Disk overview list.
        public var name: String
        /// Allocated or manifest byte size, or nil when unknown.
        public var bytes: Int64?
        public var state: ItemState

        public var isReclaimable: Bool { state.isReclaimable }
        public var isSelectable: Bool { state.isSelectable }

        public init(id: String, name: String, bytes: Int64?, state: ItemState) {
            self.id = id; self.name = name; self.bytes = bytes; self.state = state
        }
    }

    public struct CategoryBreakdown: Identifiable, Equatable, Sendable {
        public var kind: CategoryKind
        public var totalBytes: Int64
        public var inUseBytes: Int64
        public var reclaimableBytes: Int64
        /// True when reclaimable items exist but their byte total cannot be determined without overstating
        /// (e.g. `bundleSizes` is missing while `df.containers.reclaimable` also includes a stopped builder/VM/node).
        public var reclaimableSizeUnknown: Bool
        public var items: [Item]

        public var id: CategoryKind { kind }
        public var reclaimableItems: [Item] { items.filter(\.isReclaimable) }
        public var selectableItems: [Item] { items.filter(\.isSelectable) }
        public var danglingItems: [Item] { items.filter { $0.state == .dangling } }
        public var hasReclaimable: Bool { reclaimableBytes > 0 || !reclaimableItems.isEmpty }

        public init(
            kind: CategoryKind,
            totalBytes: Int64,
            inUseBytes: Int64,
            reclaimableBytes: Int64,
            reclaimableSizeUnknown: Bool = false,
            items: [Item]
        ) {
            self.kind = kind
            self.totalBytes = max(0, totalBytes)
            self.inUseBytes = max(0, inUseBytes)
            self.reclaimableBytes = max(0, reclaimableBytes)
            self.reclaimableSizeUnknown = reclaimableSizeUnknown
            self.items = items
        }
    }

    public var images: CategoryBreakdown
    public var volumes: CategoryBreakdown
    public var containers: CategoryBreakdown
    public var buildCache: CategoryBreakdown
    public var machinesAndNodes: CategoryBreakdown
    public var hostDisk: HostDiskCapacity?

    /// Volumes currently mounted only by stopped user containers; deleting those containers makes these unattached.
    public var volumesFreedByDeletingStoppedContainers: [Item]
    /// Images currently referenced only by stopped user containers; deleting those containers makes these unused.
    public var imagesFreedByDeletingStoppedContainers: [Item]
    /// Quiet explanation when `system df` reports more images or bytes than `image list` displays
    /// (hidden builder/init infra images, unpacked snapshots, or orphaned content store blobs).
    public var imagesUnlistedNote: String?

    public var categories: [CategoryBreakdown] {
        [images, volumes, containers, buildCache, machinesAndNodes]
    }

    public func category(_ kind: CategoryKind) -> CategoryBreakdown {
        switch kind {
        case .images: images
        case .volumes: volumes
        case .containers: containers
        case .buildCache: buildCache
        case .machinesAndNodes: machinesAndNodes
        }
    }

    /// Total space used by Apple Container across all five categories.
    public var totalBytes: Int64 {
        images.totalBytes + volumes.totalBytes + containers.totalBytes + buildCache.totalBytes + machinesAndNodes.totalBytes
    }

    /// Corrected safe-reclaimable total (unused images + unattached volumes + stopped user containers).
    /// Excludes the BuildKit cache (cleared separately) and machines/cluster nodes (never offered for cleanup).
    public var reclaimableBytes: Int64 {
        images.reclaimableBytes + volumes.reclaimableBytes + containers.reclaimableBytes
    }

    /// Non-safe-reclaimable space (in-use images/volumes/containers, BuildKit cache, and machines/cluster nodes).
    public var activeBytes: Int64 {
        max(0, totalBytes - reclaimableBytes)
    }

    public var activeFraction: Double {
        let total = Double(max(1, totalBytes))
        return min(1, max(0, Double(activeBytes) / total))
    }

    public var reclaimableFraction: Double {
        let total = Double(max(1, totalBytes))
        return min(1, max(0, Double(reclaimableBytes) / total))
    }

    public var canPruneAllSafe: Bool {
        !safePruneCommands().isEmpty
    }

    // MARK: - Builder

    public static func build(
        diskUsage: SystemDiskUsage?,
        containers: [ContainerRow],
        volumes: [VolumeRecord],
        images: [ImageRow],
        clusters: [ClusterRecord],
        machines: [MachineRecord],
        builder: BuilderStatus?,
        bundleSizes: [String: Int64],
        machineSizes: [String: Int64] = [:],
        hostDisk: HostDiskCapacity? = nil,
        imagesFreedByCleanup: Int64? = nil
    ) -> DiskOverview {
        let builderID = (builder?.id.isEmpty == false ? builder!.id : "buildkit")
        let clusterNodeNames = Set(clusters.flatMap(\.nodes).map(\.name))
        let machineNames = Set(machines.map(\.name))

        var builderIDs: Set<String> = [builderID]
        for ctr in containers where ctr.details?.labels["com.apple.container.resource.role"] == "builder" {
            builderIDs.insert(ctr.id)
        }

        // Partition containers: exclude builder, cluster nodes, and machine containers from user containers.
        // Apple Container marks machine and cluster-node containers with `com.apple.container.plugin`
        // (`machine` / `cluster`), not with the resource role label; `container list` already hides them,
        // so this is a second line of defence.
        let userContainers = containers.filter { ctr in
            let role = ctr.details?.labels["com.apple.container.resource.role"]
            let plugin = ctr.details?.labels["com.apple.container.plugin"]
            if builderIDs.contains(ctr.id) || role == "builder" { return false }
            if clusterNodeNames.contains(ctr.id) || plugin == "cluster" { return false }
            if machineNames.contains(ctr.id) || plugin == "machine" { return false }
            return true
        }
        let userContainerIDs = Set(userContainers.map(\.id))

        let stoppedUserContainers = userContainers.filter { $0.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stopped" }
        let stoppedUserIDs = Set(stoppedUserContainers.map(\.id))

        // 1. Images
        let imageCatalog = SwitchboardImageCatalog.build(images: images, containers: containers, clusters: clusters, builder: builder)
        var imageItems: [Item] = []
        var imagesFreedByStopped: [Item] = []

        for entry in imageCatalog.active {
            let display = compactImageName(entry.image)
            var reasons: [String] = []
            if !entry.containers.isEmpty {
                reasons.append(entry.containers.map(\.name).joined(separator: ", "))
            }
            if entry.usedByBuilder { reasons.append("builder") }
            if entry.usedByCluster {
                let clusterList = clusters.map(\.name)
                reasons.append(clusterList.isEmpty ? "cluster" : clusterList.joined(separator: ", "))
            }
            let reason = reasons.isEmpty ? "in use" : "used by " + reasons.joined(separator: ", ")
            let item = Item(
                id: entry.image.reference,
                name: display,
                bytes: entry.image.sizeBytes,
                state: .inUse(reason)
            )
            imageItems.append(item)

            if !entry.usedByBuilder && !entry.usedByCluster && !entry.containers.isEmpty {
                let matchingUserIDs = containers
                    .filter { ImageReference.sameImage($0.image, entry.image.reference) }
                    .map(\.id)
                if !matchingUserIDs.isEmpty && matchingUserIDs.allSatisfy({ stoppedUserIDs.contains($0) }) {
                    imagesFreedByStopped.append(item)
                }
            }
        }
        for img in imageCatalog.unused {
            imageItems.append(Item(
                id: img.reference,
                name: compactImageName(img),
                bytes: img.sizeBytes,
                state: img.isDangling ? .dangling : .unused
            ))
        }
        imageItems = sortBySize(imageItems)
        imagesFreedByStopped = sortBySize(imagesFreedByStopped)

        // Images share layers, so trust `system df` for category totals when available; fall back to summing known variant sizes.
        let imagesTotal: Int64
        let imagesReclaimable: Int64
        let listedImagesSum = images.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes ?? 0) }
        let listedUnusedSum = imageCatalog.unused.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes ?? 0) }
        var imagesUnlistedNote: String? = nil
        if let df = diskUsage {
            imagesTotal = max(0, df.images.sizeInBytes)
            // `df` counts the images `image list` hides (init image, idle builder image) as reclaimable, but the cleanup
            // keeps them; the images service's own figure for what the cleanup deletes replaces it when Arca could read it.
            let dfReclaimable = max(0, df.images.reclaimable)
            imagesReclaimable = min(imagesTotal, imagesFreedByCleanup.map { min(dfReclaimable, max(0, $0)) } ?? dfReclaimable)
            let hiddenInfraCount = max(0, df.images.total - images.count)
            let unlistedReclaimable = imagesReclaimable > listedUnusedSum + 50_000_000
            let unlistedTotal = imagesTotal > listedImagesSum + 50_000_000
            if unlistedReclaimable || (hiddenInfraCount > 0 && unlistedTotal) {
                var notes: [String] = []
                if unlistedReclaimable { notes.append("orphaned blobs / unpacked layers") }
                if hiddenInfraCount > 0 {
                    notes.append("\(hiddenInfraCount) system image\(hiddenInfraCount == 1 ? "" : "s") hidden by image list")
                }
                imagesUnlistedNote = "Total includes " + notes.joined(separator: " and ") + "."
            }
        } else {
            imagesTotal = listedImagesSum
            imagesReclaimable = listedUnusedSum
        }
        let imagesBreakdown = CategoryBreakdown(
            kind: .images,
            totalBytes: imagesTotal,
            inUseBytes: max(0, imagesTotal - imagesReclaimable),
            reclaimableBytes: imagesReclaimable,
            items: imageItems
        )

        // 2. Volumes
        let volSummaries = SwitchboardVolumeSummary.build(volumes: volumes, containers: containers)
        var volumeItems: [Item] = []
        var volumesFreedByStopped: [Item] = []
        for summary in volSummaries {
            if summary.isMounted {
                var seen = Set<String>()
                let names = summary.mounts.map(\.containerName).filter { seen.insert($0).inserted }
                let item = Item(
                    id: summary.volume.name,
                    name: summary.volume.name,
                    bytes: summary.volume.usedBytes,
                    state: .inUse("used by " + names.joined(separator: ", "))
                )
                volumeItems.append(item)
                if !summary.mounts.isEmpty && summary.mounts.allSatisfy({ stoppedUserIDs.contains($0.containerID) }) {
                    volumesFreedByStopped.append(item)
                }
            } else {
                volumeItems.append(Item(
                    id: summary.volume.name,
                    name: summary.volume.name,
                    bytes: summary.volume.usedBytes,
                    state: .unattached
                ))
            }
        }
        volumeItems = sortBySize(volumeItems)
        volumesFreedByStopped = sortBySize(volumesFreedByStopped)

        let unattachedSummaries = volSummaries.filter { !$0.isMounted }
        let allVolumesHaveKnownBytes = !volSummaries.isEmpty && volSummaries.allSatisfy { $0.volume.usedBytes != nil }
        let allUnattachedHaveKnownBytes = unattachedSummaries.allSatisfy { $0.volume.usedBytes != nil }

        let volumesTotal: Int64
        if allVolumesHaveKnownBytes {
            volumesTotal = volSummaries.reduce(Int64(0)) { $0 + max(0, $1.volume.usedBytes ?? 0) }
        } else if let df = diskUsage {
            volumesTotal = max(0, df.volumes.sizeInBytes)
        } else {
            volumesTotal = volSummaries.reduce(Int64(0)) { $0 + max(0, $1.volume.usedBytes ?? 0) }
        }

        let volumesReclaimable: Int64
        if !volSummaries.isEmpty && allUnattachedHaveKnownBytes {
            volumesReclaimable = unattachedSummaries.reduce(Int64(0)) { $0 + max(0, $1.volume.usedBytes ?? 0) }
        } else if let df = diskUsage {
            volumesReclaimable = min(volumesTotal, max(0, df.volumes.reclaimable))
        } else {
            volumesReclaimable = unattachedSummaries.reduce(Int64(0)) { $0 + max(0, $1.volume.usedBytes ?? 0) }
        }
        let volumesBreakdown = CategoryBreakdown(
            kind: .volumes,
            totalBytes: volumesTotal,
            inUseBytes: max(0, volumesTotal - volumesReclaimable),
            reclaimableBytes: volumesReclaimable,
            items: volumeItems
        )

        // 3. Containers (user containers only)
        var containerItems: [Item] = []
        for ctr in userContainers {
            let lower = ctr.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let state: ItemState
            if lower == "running" {
                state = .inUse("running")
            } else if lower == "stopping" {
                state = .inUse("stopping")
            } else if lower == "stopped" {
                state = .stopped
            } else {
                state = .protected("state \(lower.isEmpty ? "unknown" : lower)")
            }
            containerItems.append(Item(
                id: ctr.id,
                name: ctr.name,
                bytes: bundleSizes[ctr.id],
                state: state
            ))
        }
        containerItems = sortBySize(containerItems)

        let hasBundleData = !bundleSizes.isEmpty
        let containersTotal: Int64
        let containersReclaimable: Int64
        var containersReclaimableUnknown = false
        if hasBundleData {
            containersTotal = userContainers.reduce(Int64(0)) { $0 + max(0, bundleSizes[$1.id] ?? 0) }
            containersReclaimable = stoppedUserContainers.reduce(Int64(0)) { $0 + max(0, bundleSizes[$1.id] ?? 0) }
            if !stoppedUserContainers.isEmpty && stoppedUserContainers.contains(where: { bundleSizes[$0.id] == nil }) {
                containersReclaimableUnknown = true
            }
        } else if let df = diskUsage {
            containersTotal = max(0, df.containers.sizeInBytes)
            // When runtime inventory is known and no user containers are stopped, do not overstate reclaimable with stopped builder/VMs/nodes.
            let hasKnownRuntimeInventory = !userContainers.isEmpty || builder != nil || !clusters.isEmpty || !machines.isEmpty || df.containers.total == 0
            // `df.containers.reclaimable` also includes stopped builder, cluster nodes, machines, and faulted user containers.
            let dfIncludesNonUserOrFaulted = (builder.map { !$0.running } ?? false)
                || clusters.flatMap(\.nodes).contains(where: { !$0.running })
                || machines.contains(where: { !$0.running })
                || userContainers.contains {
                    let s = $0.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return s != "running" && s != "stopped"
                }
            if stoppedUserContainers.isEmpty && hasKnownRuntimeInventory {
                containersReclaimable = 0
            } else if !stoppedUserContainers.isEmpty && dfIncludesNonUserOrFaulted {
                // Avoid overstating stopped user container bytes when df lumps stopped builder/VMs/nodes into the same figure.
                containersReclaimable = 0
                containersReclaimableUnknown = true
            } else {
                containersReclaimable = min(containersTotal, max(0, df.containers.reclaimable))
            }
        } else {
            containersTotal = 0
            containersReclaimable = 0
            containersReclaimableUnknown = !stoppedUserContainers.isEmpty
        }
        let containersBreakdown = CategoryBreakdown(
            kind: .containers,
            totalBytes: containersTotal,
            inUseBytes: max(0, containersTotal - containersReclaimable),
            reclaimableBytes: containersReclaimable,
            reclaimableSizeUnknown: containersReclaimableUnknown,
            items: containerItems
        )

        // 4. Build cache (`buildkit` bundle)
        let buildCacheBytes = builderIDs.reduce(Int64(0)) { $0 + max(0, bundleSizes[$1] ?? 0) }
        let hasBuildBundle = builderIDs.contains { bundleSizes[$0] != nil }
        let hasBuilder = builder != nil || hasBuildBundle
        var buildCacheItems: [Item] = []
        if hasBuilder {
            buildCacheItems.append(Item(
                id: builderID,
                name: builderID,
                bytes: hasBuildBundle ? buildCacheBytes : nil,
                state: .buildCache(running: builder?.running ?? false)
            ))
        }
        let buildCacheBreakdown = CategoryBreakdown(
            kind: .buildCache,
            totalBytes: buildCacheBytes,
            inUseBytes: 0,
            reclaimableBytes: buildCacheBytes,
            items: buildCacheItems
        )

        // 5. Machines & cluster nodes (remaining bundles, read-only, never reclaimable)
        var protectedItems: [Item] = []
        var consumedBundleIDs = userContainerIDs.union(builderIDs)

        for cluster in clusters {
            for node in cluster.nodes {
                consumedBundleIDs.insert(node.name)
                let label = "cluster \(cluster.name) · \(node.state.lowercased())"
                protectedItems.append(Item(
                    id: node.name,
                    name: node.name,
                    bytes: bundleSizes[node.name],
                    state: .protected(label)
                ))
            }
        }
        // A Linux machine is its folder under `<appRoot>/plugin-state/machine-apiserver/machines/<name>` (the `rootfs.ext4`
        // disk) plus, while it runs, the container bundle `<name>-<6 hex>` the machine service boots it in. Folders of
        // machines the list doesn't name (it failed, or the machine service isn't up) still count.
        var machineStates: [String: String] = [:]
        for machine in machines { machineStates[machine.name] = machineStates[machine.name] ?? machine.state.lowercased() }
        for name in machineSizes.keys where machineStates[name] == nil { machineStates[name] = "" }
        for name in machineStates.keys.sorted() {
            guard consumedBundleIDs.insert(name).inserted else { continue }
            var parts: [Int64] = []
            if let folder = machineSizes[name] { parts.append(folder) }
            if let bytes = bundleSizes[name] { parts.append(bytes) }
            for bundleID in bundleSizes.keys where machineName(ofBundle: bundleID) == name {
                guard consumedBundleIDs.insert(bundleID).inserted, let bytes = bundleSizes[bundleID] else { continue }
                parts.append(bytes)
            }
            let state = machineStates[name] ?? ""
            protectedItems.append(Item(
                id: name,
                name: name,
                bytes: parts.isEmpty ? nil : parts.reduce(0) { $0 + max(0, $1) },
                state: .protected(state.isEmpty ? "Linux machine" : "Linux machine · \(state)")
            ))
        }
        for (bundleID, bytes) in bundleSizes where !consumedBundleIDs.contains(bundleID) {
            protectedItems.append(Item(
                id: bundleID,
                name: bundleID,
                bytes: bytes,
                state: .protected("protected bundle")
            ))
        }
        protectedItems = sortBySize(protectedItems)

        let machinesTotal = protectedItems.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
        let machinesBreakdown = CategoryBreakdown(
            kind: .machinesAndNodes,
            totalBytes: machinesTotal,
            inUseBytes: machinesTotal,
            reclaimableBytes: 0,
            items: protectedItems
        )

        return DiskOverview(
            images: imagesBreakdown,
            volumes: volumesBreakdown,
            containers: containersBreakdown,
            buildCache: buildCacheBreakdown,
            machinesAndNodes: machinesBreakdown,
            hostDisk: hostDisk,
            volumesFreedByDeletingStoppedContainers: volumesFreedByStopped,
            imagesFreedByDeletingStoppedContainers: imagesFreedByStopped,
            imagesUnlistedNote: imagesUnlistedNote
        )
    }

    /// The machine a container bundle belongs to: the machine service names a running machine's container
    /// `<name>-<6 lowercase hex>` (`MachineConfiguration.containerUUIDLength` in 1.8.0). Nil for any other bundle.
    public static func machineName(ofBundle bundleID: String) -> String? {
        guard let dash = bundleID.lastIndex(of: "-") else { return nil }
        let name = bundleID[..<dash], suffix = bundleID[bundleID.index(after: dash)...]
        guard !name.isEmpty, suffix.count == 6, suffix.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return String(name)
    }

    // MARK: - Selection & Exact Argv Builders (No Shell Evaluation)

    /// Returns the selectable items in `kind` matching `selectedIDs`, preserving the category's sorted order.
    public func selectedItems(in kind: CategoryKind, selectedIDs: Set<String>) -> [Item] {
        guard !selectedIDs.isEmpty else { return [] }
        return category(kind).selectableItems.filter { selectedIDs.contains($0.id) }
    }

    /// Total known bytes for the selected items in `kind`, or nil if none of the selected items have known sizes.
    public func selectedBytes(in kind: CategoryKind, selectedIDs: Set<String>) -> Int64? {
        let picked = selectedItems(in: kind, selectedIDs: selectedIDs)
        var sum: Int64 = 0
        var anyKnown = false
        for item in picked {
            if let b = item.bytes {
                sum += max(0, b)
                anyKnown = true
            }
        }
        return anyKnown ? sum : nil
    }

    /// Exact `container` argv array to delete the selected reclaimable items in `kind`, or nil when nothing valid is selected.
    public func selectedDeleteArguments(in kind: CategoryKind, selectedIDs: Set<String>) -> [String]? {
        let picked = selectedItems(in: kind, selectedIDs: selectedIDs)
        guard !picked.isEmpty else { return nil }
        let ids = picked.map(\.id)
        switch kind {
        case .images:
            return ["image", "delete"] + ids
        case .volumes:
            return ["volume", "delete"] + ids
        case .containers:
            return ["delete"] + ids
        case .buildCache, .machinesAndNodes:
            return nil
        }
    }

    /// Exact `container` argv array for the whole-category cleanup action.
    /// Containers always delete stopped user containers explicitly by ID (`delete <ids>`) rather than
    /// `container prune`, so a stopped BuildKit builder and its cache are never wiped by accident.
    /// Images prune only dangling images and orphaned layers here; `unusedImageCommands()` removes the unused tagged ones.
    public func wholeCategoryArguments(for kind: CategoryKind) -> [String]? {
        switch kind {
        case .images:
            return ["image", "prune"]
        case .volumes:
            return ["volume", "prune"]
        case .containers:
            let stoppedIDs = containers.selectableItems.map(\.id)
            return stoppedIDs.isEmpty ? nil : ["delete"] + stoppedIDs
        case .buildCache:
            return buildCache.items.isEmpty ? nil : ["builder", "delete", "--force"]
        case .machinesAndNodes:
            return nil
        }
    }

    /// Exact `container` argv arrays for "Remove all unused" images: the unused tagged images by reference, then
    /// `image prune` for dangling images and orphaned layers. Never `image prune --all`, which in Apple Container 1.8.0
    /// also deletes the hidden init (`vminit`) image and, without a builder, the builder image.
    public func unusedImageCommands() -> [[String]] {
        let refs = images.selectableItems.map(\.id)
        guard !refs.isEmpty || images.hasReclaimable else { return [] }
        return (refs.isEmpty ? [] : [["image", "delete"] + refs]) + [["image", "prune"]]
    }

    /// Exact sequence of `container` argv arrays for "Prune all safe":
    /// stopped user containers by ID, unattached volumes, then the listed unused images by reference and
    /// `image prune` for dangling images and orphaned blobs — never deletes the builder.
    ///
    /// Deliberately not `image prune --all`: in Apple Container 1.8.0 that deletes every image no container
    /// references, which includes the hidden init image (`vminit`, re-downloaded on the next container start)
    /// and the builder image whenever no `buildkit` container exists. `image delete` skips both infra images.
    /// The commands run in order and stop at the first failure, so images are only deleted after their stopped
    /// containers are gone.
    public func safePruneCommands() -> [[String]] {
        var commands: [[String]] = []
        let stoppedIDs = containers.selectableItems.map(\.id)
        if !stoppedIDs.isEmpty {
            commands.append(["delete"] + stoppedIDs)
        }
        if volumes.hasReclaimable || !volumesFreedByDeletingStoppedContainers.isEmpty {
            commands.append(["volume", "prune"])
        }
        var seenRefs = Set<String>()
        let imageRefs = (images.selectableItems + imagesFreedByDeletingStoppedContainers)
            .map(\.id)
            .filter { seenRefs.insert($0).inserted }
        if !imageRefs.isEmpty {
            commands.append(["image", "delete"] + imageRefs)
        }
        if images.hasReclaimable || !imageRefs.isEmpty {
            commands.append(["image", "prune"])
        }
        return commands
    }

    // MARK: - Formatting & Confirmation Helpers

    public static func formatCommand(_ arguments: [String]) -> String {
        "container " + arguments.map(Command.quote).joined(separator: " ")
    }

    /// Decimal `.file` byte count matching `container system df`, Finder, and `VolumeRecord.formatUsedBytes`.
    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Exact comma-grouped byte count for tooltips (`1,800,000,000 bytes`).
    public static func formatExactBytes(_ bytes: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let number = formatter.string(from: NSNumber(value: max(0, bytes))) ?? "\(max(0, bytes))"
        return "\(number) bytes"
    }

    /// Summarizes an item list as `"a, b, c, d, and N more"` (showing up to `limit` names).
    public static func formatItemList(_ names: [String], limit: Int = 4) -> String {
        guard !names.isEmpty else { return "" }
        let cap = max(1, limit)
        if names.count <= cap {
            return names.joined(separator: ", ")
        }
        let head = names.prefix(cap).joined(separator: ", ")
        let remaining = names.count - cap
        return "\(head), and \(remaining) more"
    }

    /// Distributes `totalWidth` across positive segment `values` with `spacing` between segments, ensuring every
    /// segment is at least `minWidth` (clamped when space is tight) while guaranteeing the sum never overflows `totalWidth`.
    public static func normalizedSegmentWidths(
        values: [Int64],
        totalWidth: Double,
        spacing: Double = 1,
        minWidth: Double = 3
    ) -> [Double] {
        guard !values.isEmpty, totalWidth > 0 else { return Array(repeating: 0, count: values.count) }
        let gaps = spacing * Double(max(0, values.count - 1))
        let available = max(0, totalWidth - gaps)
        guard available > 0 else { return Array(repeating: 0, count: values.count) }

        let floorMin = min(minWidth, available / Double(values.count))
        let remaining = max(0, available - floorMin * Double(values.count))
        let positiveTotal = values.reduce(0.0) { $0 + Double(max(0, $1)) }
        guard positiveTotal > 0 else {
            return Array(repeating: available / Double(values.count), count: values.count)
        }
        return values.map { val in
            floorMin + remaining * (Double(max(0, val)) / positiveTotal)
        }
    }

    private static func compactImageName(_ img: ImageRow) -> String {
        let parts = ImageReference.displayParts(img.reference, digest: img.digest)
        if parts.badge.isEmpty { return parts.name }
        if parts.isDigestBadge { return "\(parts.name) (\(parts.badge))" }
        return "\(parts.name):\(parts.badge)"
    }

    private static func sortBySize(_ items: [Item]) -> [Item] {
        items.sorted { lhs, rhs in
            let lb = lhs.bytes ?? -1
            let rb = rhs.bytes ?? -1
            if lb != rb { return lb > rb }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
