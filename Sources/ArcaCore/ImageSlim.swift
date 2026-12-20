import Foundation

// MARK: - arca image slim

/// `arca image slim [IMAGE…|--all] [--platform os/arch] [-f]`.
public struct ImageSlimOptions: Equatable, Sendable {
    public var references: [String] = []
    /// Every tagged image that has content for more than one platform.
    public var all = false
    /// The platform to keep; nil keeps this Mac's (`linux/<arch>`).
    public var platform: String?
    /// Don't ask before slimming.
    public var force = false
    public init(references: [String] = [], all: Bool = false, platform: String? = nil, force: Bool = false) {
        self.references = references; self.all = all; self.platform = platform; self.force = force
    }

    /// `-n`/`--dry-run` are taken out by the router (they are `arca`'s global flag).
    public static func parse(_ arguments: [String]) throws -> ImageSlimOptions {
        var options = ImageSlimOptions()
        var i = 0
        while i < arguments.count {
            let token = arguments[i]
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "--all", "-a": options.all = true
            case "-f", "--force", "-y", "--yes": options.force = true
            case "--platform":
                let value: String
                if let inline { value = inline } else {
                    guard i + 1 < arguments.count else { throw ArcaError.message("--platform needs a value such as linux/arm64.") }
                    i += 1; value = arguments[i]
                }
                guard value.split(separator: "/").count >= 2 else {
                    throw ArcaError.message("“\(value)” is not a platform such as linux/arm64.")
                }
                options.platform = value
            default:
                guard !token.hasPrefix("-") else { throw ArcaError.message("arca image slim doesn't know \(token). See arca image slim --help.") }
                options.references.append(token)
            }
            i += 1
        }
        if options.all && !options.references.isEmpty {
            throw ArcaError.message("Name images or pass --all, not both.")
        }
        if !options.all && options.references.isEmpty {
            throw ArcaError.message("Name the images to slim, or pass --all. See arca image slim --help.")
        }
        return options
    }

    public static let usage = """
        Usage: arca image slim [IMAGE…|--all] [--platform os/arch] [-n] [-f]

        Removes the other platforms' content from images pulled for every platform, keeping the tag. Nothing is
        downloaded again: each image is saved for one platform, loaded back under the same name, and
        `container image prune` then deletes what no image uses any more.

          --all                 every tagged image with content for more than one platform
          --platform os/arch    the platform to keep (default CONTAINER_DEFAULT_PLATFORM if set, else
                                linux/\(HostPlatform.architecture), this Mac's)
          -n, --dry-run         show the plan and the commands, change nothing
          -f, --force           don't ask

        The image's digest changes (its index then lists one platform). An image a container uses on another
        platform is skipped, and so is one pinned by digest. While it runs, an image needs about twice its kept
        size free on disk.
        """
}

/// What `arca image slim` does, from `image list --format json` (with variants) and `list --all`.
public struct ImageSlimPlan: Equatable, Sendable {
    /// One image (all tags that share its index) to slim.
    public struct Entry: Equatable, Sendable {
        /// Every tag of the image; they are saved and loaded together so the old index is left with no name.
        public var references: [String]
        /// Tags the user didn't name but that share the image.
        public var alsoTagged: [String]
        public var keep: ImageVariant
        public var dropped: [ImageVariant]
        /// Dropped platforms whose content stays anyway, because another image lists the same manifest.
        public var retained: [ImageVariant] = []
        /// Manifest digests an earlier entry drops too; they are freed once, and counted there.
        public var countedEarlier: Set<String> = []
        /// Unpacked snapshot bytes of the freed platforms, when the image store could be read.
        public var droppedSnapshotBytes: Int64?
        /// Containers (any state) that use the image on the kept platform.
        public var users: [String]

        /// Compressed content of the dropped platforms nothing else lists, plus their unpacked snapshots.
        public var droppedBytes: Int64 {
            dropped.filter { variant in !retained.contains(variant) && !countedEarlier.contains(variant.digest) }.reduce(0) { $0 + max(0, $1.size) } + max(0, droppedSnapshotBytes ?? 0)
        }
        public var name: String { references.first ?? keep.digest }
    }

    public struct Skip: Equatable, Sendable {
        public var reference: String
        public var reason: String
        /// The named image isn't in the store (the command then fails, so scripts can tell).
        public var missing = false
    }

    public var platform: String
    public var entries: [Entry]
    public var skipped: [Skip]
    /// Untagged images that the final `image prune` also deletes.
    public var danglingAlsoPruned: [String]
    /// What `image list` said about images it could not read (they are not listed, and `image prune` deletes the
    /// untagged ones among them too). The hidden init and builder images are always tagged, so prune keeps them.
    public var unlistedNote: String?
    /// Set when nothing may be slimmed at all (the plan is then empty).
    public var refusal: String?

    public var isEmpty: Bool { entries.isEmpty }
    /// A named image that isn't there.
    public var hasMissing: Bool { skipped.contains(where: \.missing) }
    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.droppedBytes } }
    /// Extra disk the largest image needs while it runs: its archive plus the copy `image load` unpacks.
    public var peakExtraBytes: Int64 { entries.map { 2 * max(0, $0.keep.size) }.max() ?? 0 }

    /// - Parameters:
    ///   - snapshotBytes: allocated bytes of `<appRoot>/snapshots/<digest hex>`, nil when unknown.
    ///   - imageHold: `PrunePlan.imageHold(clusters:)`; when set, nothing is slimmed (a cluster that shares the image
    ///     store can run pods from any of these images, by tag or by digest).
    public static func make(images: [ImageRow], containers: [ContainerRow], options: ImageSlimOptions,
                            hostArchitecture: String = HostPlatform.architecture,
                            snapshotBytes: (String) -> Int64? = { _ in nil }, imageHold: String? = nil) -> ImageSlimPlan {
        let platform = options.platform ?? "linux/" + hostArchitecture
        var plan = ImageSlimPlan(platform: platform, entries: [], skipped: [], danglingAlsoPruned: [], unlistedNote: nil, refusal: nil)
        if let imageHold {
            plan.refusal = "Nothing slimmed: \(imageHold)."
            return plan
        }

        // Which images, by index digest, in the order asked.
        var order: [String] = []
        var named: [String: [String]] = [:]
        var slimmedIndexes = Set<String>()
        func pick(_ row: ImageRow) {
            if named[row.digest] == nil { order.append(row.digest); named[row.digest] = [] }
            named[row.digest]?.append(row.reference)
        }
        if options.all {
            for row in images where !row.isDangling && row.variants.count > 1 { pick(row) }
        } else {
            for reference in options.references {
                let matches = images.filter { $0.reference == reference || ImageReference.sameImage($0.reference, reference) }
                guard let row = matches.first else {
                    plan.skipped.append(Skip(reference: reference, reason: "no such image", missing: true))
                    continue
                }
                if named[row.digest]?.contains(row.reference) == true { continue }
                pick(row)
            }
        }

        for digest in order {
            let tags = images.filter { $0.digest == digest && !$0.isDangling }
            let asked = named[digest] ?? []
            guard let first = tags.first ?? images.first(where: { $0.digest == digest }) else { continue }
            let label = asked.first ?? first.reference
            if first.isDangling || tags.isEmpty {
                plan.skipped.append(Skip(reference: label, reason: "untagged; container image prune deletes it")); continue
            }
            if let pinned = tags.first(where: { $0.reference.contains("@") }) {
                plan.skipped.append(Skip(reference: pinned.reference, reason: "pinned by digest, which slimming would change")); continue
            }
            let variants = first.variants
            guard let keep = variants.first(where: { $0.matches(platform) }) else {
                let has = variants.map(\.platform)
                plan.skipped.append(Skip(reference: label, reason: "has no \(platform) content" + (has.isEmpty ? "" : " (has \(has.joined(separator: ", ")))")))
                continue
            }
            let dropped = variants.filter { $0.digest != keep.digest }
            guard !dropped.isEmpty else {
                plan.skipped.append(Skip(reference: label, reason: "already only \(keep.platform)")); continue
            }
            let users = containers.filter { row in tags.contains { ImageReference.sameImage(row.image, $0.reference) } }
            let elsewhere = users.filter { row in
                guard let used = row.details?.platform, !used.isEmpty else { return false }
                return !keep.matches(used)
            }
            if !elsewhere.isEmpty {
                let platforms = Set(elsewhere.compactMap { $0.details?.platform }).sorted()
                var reason = "container \(DiskOverview.formatItemList(elsewhere.map(\.name))) uses it on \(platforms.joined(separator: ", "))"
                if platforms.count == 1, users.count == elsewhere.count { reason += "; --platform \(platforms[0]) keeps that one" }
                plan.skipped.append(Skip(reference: label, reason: reason)); continue
            }
            let references = tags.map(\.reference)
            plan.entries.append(Entry(references: references,
                                      alsoTagged: references.filter { reference in !asked.contains(reference) },
                                      keep: keep, dropped: dropped, droppedSnapshotBytes: nil,
                                      users: users.map(\.name)))
            slimmedIndexes.insert(digest)
        }

        // A dropped platform manifest that another index still lists (a different tag of the same release, e.g.
        // `python:3.12` and `python:3.12-bookworm` pushed separately) keeps its blobs and its snapshot after the prune
        // (`SnapshotStore.clean` keeps every manifest a remaining index lists). Only what nothing else lists is freed,
        // and a manifest two slimmed images drop is counted once.
        var stillListed = Set(plan.entries.map(\.keep.digest))
        for row in images where !row.isDangling && !slimmedIndexes.contains(row.digest) {
            row.variants.forEach { stillListed.insert($0.digest) }
        }
        var counted = Set<String>()
        for index in plan.entries.indices {
            var freed: [ImageVariant] = [], retained: [ImageVariant] = [], earlier: Set<String> = []
            for variant in plan.entries[index].dropped {
                if stillListed.contains(variant.digest) { retained.append(variant) }
                else if counted.contains(variant.digest) { earlier.insert(variant.digest) }
                else { freed.append(variant); counted.insert(variant.digest) }
            }
            var snapshots: Int64? = 0
            for variant in freed {
                let hex = variant.digest.split(separator: ":").last.map(String.init) ?? variant.digest
                if let bytes = snapshotBytes(hex) { snapshots = (snapshots ?? 0) + bytes } else { snapshots = nil; break }
            }
            plan.entries[index].retained = retained
            plan.entries[index].countedEarlier = earlier
            plan.entries[index].droppedSnapshotBytes = snapshots
        }
        if !plan.entries.isEmpty {
            plan.danglingAlsoPruned = images.filter(\.isDangling).map(\.reference)
        }
        return plan
    }

    /// The commands, with each image's archive at `archive(index)`: save the kept platform, load it back under the
    /// same names (which replaces the tags in place, so the image never goes missing), then one `image prune` that
    /// deletes the old indexes' other platforms, blobs and unpacked snapshots.
    public func commands(archive: (Int) -> String) -> [[String]] {
        guard !entries.isEmpty else { return [] }
        var commands: [[String]] = []
        for (index, entry) in entries.enumerated() {
            commands.append(["image", "save", "--platform", entry.keep.platform, "--output", archive(index)] + entry.references)
            commands.append(["image", "load", "--input", archive(index)])
        }
        commands.append(["image", "prune"])
        return commands
    }

    /// The report printed before asking.
    public func report() -> String {
        if let refusal { return refusal }
        var lines: [String] = []
        for entry in entries {
            let others = entry.dropped.count == 1 ? entry.dropped[0].platform : "\(entry.dropped.count) platforms"
            lines.append("\(entry.name)  keeps \(entry.keep.platform) (\(DiskOverview.formatBytes(entry.keep.size))), "
                         + "drops \(others) (about \(DiskOverview.formatBytes(entry.droppedBytes)))")
            if !entry.retained.isEmpty {
                lines.append("  \(entry.retained.map(\.platform).joined(separator: ", ")) stay\(entry.retained.count == 1 ? "s" : "") in the store: "
                             + "another image lists the same content")
            }
            if !entry.alsoTagged.isEmpty {
                lines.append("  also tagged \(DiskOverview.formatItemList(entry.alsoTagged)) (same image, slimmed together)")
            }
            if !entry.users.isEmpty {
                lines.append("  used by \(DiskOverview.formatItemList(entry.users)) on \(entry.keep.platform), which is kept; "
                             + "containers keep their own copy of the image's files")
            }
        }
        if !skipped.isEmpty {
            lines.append(entries.isEmpty ? "Nothing to slim:" : "Skipped:")
            for skip in skipped { lines.append("  \(skip.reference): \(skip.reason)") }
        } else if entries.isEmpty {
            lines.append("Nothing to slim: no tagged image has content for more than one platform.")
        }
        guard !entries.isEmpty else { return lines.joined(separator: "\n") }
        if !danglingAlsoPruned.isEmpty {
            lines.append("container image prune, which frees the space, also deletes \(danglingAlsoPruned.count) untagged image"
                         + "\(danglingAlsoPruned.count == 1 ? "" : "s"): \(DiskOverview.formatItemList(danglingAlsoPruned))")
        }
        if let unlistedNote {
            lines.append("\(unlistedNote) If any of them is untagged, container image prune deletes it too.")
        }
        lines.append("Frees about \(DiskOverview.formatBytes(totalBytes)). Needs about \(DiskOverview.formatBytes(peakExtraBytes)) free while it runs. "
                     + "Tags stay; digests change.")
        return lines.joined(separator: "\n")
    }

    /// Why the Mac's free space is too little for the largest image, else nil.
    public func spaceProblem(availableBytes: Int64?) -> String? {
        guard let availableBytes, !entries.isEmpty else { return nil }
        let margin: Int64 = 512 * 1024 * 1024
        guard availableBytes < peakExtraBytes + margin else { return nil }
        return "only \(DiskOverview.formatBytes(availableBytes)) is free and the largest image needs about "
            + "\(DiskOverview.formatBytes(peakExtraBytes + margin)) while it runs; free some space (arca prune) or slim smaller images first"
    }
}

/// Unpacked image snapshots: `<appRoot>/snapshots/<manifest digest hex>/`, one per unpacked platform.
public enum ImageSnapshotSizes {
    public static func bytes(appRoot: String, digestHex: String) -> Int64? {
        let root = appRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty, !digestHex.isEmpty, !digestHex.contains("/"), digestHex != ".", digestHex != ".." else { return nil }
        let snapshots = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("snapshots", isDirectory: true)
        // Without a snapshots folder the layout isn't the one this reads, so the size is unknown rather than zero.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: snapshots.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let folder = snapshots.appendingPathComponent(digestHex, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return 0 }
        return DiskStorageScanner.bundleAllocatedBytes(at: folder)
    }
}
