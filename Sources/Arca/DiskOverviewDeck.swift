import SwiftUI
import ArcaCore

// MARK: - Utility Mode 2: Disk Overview & Safe Cleanup

struct DiskDeckContent: View {
    @Environment(Store.self) private var store
    let compact: Bool

    @ViewState<Set<String>> private var selectedImages: Set<String> = []
    @ViewState<Set<String>> private var selectedVolumes: Set<String> = []
    @ViewState<Set<String>> private var selectedContainers: Set<String> = []
    @ViewState<DiskBarSegment?> private var hoveredSegment: DiskBarSegment? = nil

    private var overview: DiskOverview { store.diskOverview }

    var body: some View {
        let ov = overview
        VStack(spacing: 0) {
            DiskSummaryHeader(
                overview: ov,
                compact: compact,
                hoveredSegment: $hoveredSegment,
                onPruneAllSafe: { confirmPruneAllSafe(ov) }
            )

            if !compact {
                GeometryReader { geo in
                    let totalW = max(geo.size.width, 0)
                    let divCount: CGFloat = 3
                    let usableW = max(0, totalW - divCount)
                    let imgW = floor(usableW * 0.32)
                    let volW = floor(usableW * 0.24)
                    let ctrW = floor(usableW * 0.24)
                    let bldW = max(0, usableW - imgW - volW - ctrW)

                    HStack(spacing: 0) {
                        DiskCategoryColumn(
                            category: ov.images,
                            overview: ov,
                            selectedIDs: $selectedImages,
                            busy: store.isBusy("prune-images") || store.isBusy("prune-all"),
                            engineRunning: store.engine.isRunning,
                            emptyMessage: "No local images",
                            onDeleteSelected: { confirmDeleteSelected(.images, ids: selectedImages, overview: ov) },
                            onPrimaryCategoryAction: { confirmPruneImages(all: false, overview: ov) },
                            onSecondaryCategoryAction: { confirmPruneImages(all: true, overview: ov) }
                        )
                        .frame(width: imgW)

                        Rectangle().fill(Color.sbHairline).frame(width: 1)

                        DiskCategoryColumn(
                            category: ov.volumes,
                            overview: ov,
                            selectedIDs: $selectedVolumes,
                            busy: store.isBusy("prune-volumes") || store.isBusy("prune-all"),
                            engineRunning: store.engine.isRunning,
                            emptyMessage: "No local volumes",
                            onDeleteSelected: { confirmDeleteSelected(.volumes, ids: selectedVolumes, overview: ov) },
                            onPrimaryCategoryAction: { confirmPruneVolumes(overview: ov) },
                            onSecondaryCategoryAction: nil
                        )
                        .frame(width: volW)

                        Rectangle().fill(Color.sbHairline).frame(width: 1)

                        DiskCategoryColumn(
                            category: ov.containers,
                            overview: ov,
                            selectedIDs: $selectedContainers,
                            busy: store.isBusy("prune-containers") || store.isBusy("prune-all"),
                            engineRunning: store.engine.isRunning,
                            emptyMessage: "No user containers",
                            onDeleteSelected: { confirmDeleteSelected(.containers, ids: selectedContainers, overview: ov) },
                            onPrimaryCategoryAction: { confirmDeleteStoppedContainers(overview: ov) },
                            onSecondaryCategoryAction: nil
                        )
                        .frame(width: ctrW)

                        Rectangle().fill(Color.sbHairline).frame(width: 1)

                        DiskBuildCacheColumn(
                            category: ov.buildCache,
                            busy: store.isBusy("builder"),
                            engineRunning: store.engine.isRunning,
                            onClearCache: { confirmClearBuildCache(overview: ov) }
                        )
                        .frame(width: bldW)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                let slim = store.imageSlimPlan()
                if !slim.isEmpty {
                    DiskOtherPlatformsStrip(plan: slim, busy: store.isBusy("prune-images") || store.isBusy("prune-all"),
                                            engineRunning: store.engine.isRunning, onSlim: confirmSlimImages)
                }

                DiskMachinesReadOnlyStrip(category: ov.machinesAndNodes)
            }
        }
        .onChange(of: ov.images.selectableItems.map(\.id)) { _, valid in
            selectedImages.formIntersection(valid)
        }
        .onChange(of: ov.volumes.selectableItems.map(\.id)) { _, valid in
            selectedVolumes.formIntersection(valid)
        }
        .onChange(of: ov.containers.selectableItems.map(\.id)) { _, valid in
            selectedContainers.formIntersection(valid)
        }
        .accessibilityIdentifier("switchboard.diskOverview")
    }

    // MARK: - Neutral Confirmations (Cancel Default)

    private func confirmPruneAllSafe(_ ov: DiskOverview) {
        let commands = ov.safePruneCommands()
        guard !commands.isEmpty else { return }
        let items = ov.containers.selectableItems.map(\.name)
            + ov.volumes.selectableItems.map(\.name)
            + ov.images.reclaimableItems.map(\.name)
        let newlyUnreferenced = ov.volumesFreedByDeletingStoppedContainers.map(\.name)
            + ov.imagesFreedByDeletingStoppedContainers.map(\.name)
        let hasExtraUnestimated = !newlyUnreferenced.isEmpty || ov.containers.reclaimableSizeUnknown
        var notes: [String] = []
        if !newlyUnreferenced.isEmpty {
            notes.append("Deleting the stopped containers makes those volumes or images unused, so they are removed in the same pass.")
        }
        if ov.containers.reclaimableSizeUnknown {
            notes.append("Some stopped container bundle sizes are unavailable, so actual freed space may be higher.")
        }
        notes.append("Active containers, mounted volumes, in-use images, the BuildKit build cache, the init and builder images, Linux machines, and Kubernetes cluster nodes stay untouched.")
        let msg = DiskOverview.confirmationMessage(
            lead: "Removes stopped user containers, unattached volumes, and unused images.",
            itemNames: items,
            freedBytes: ov.reclaimableBytes > 0 ? ov.reclaimableBytes : nil,
            freedPrefix: hasExtraUnestimated ? "Frees at least" : "Frees up to",
            additionalRemovedLabel: newlyUnreferenced.isEmpty ? nil : "Also becomes unused and will be removed",
            additionalRemovedNames: newlyUnreferenced,
            note: notes.joined(separator: " "),
            commands: commands
        )
        store.confirm(
            title: "Prune all safe unused data?",
            message: msg,
            confirmTitle: "Prune all safe",
            destructive: true
        ) {
            selectedImages.removeAll()
            selectedVolumes.removeAll()
            selectedContainers.removeAll()
            store.pruneAllSafe(commands: commands)
        }
    }

    private func confirmSlimImages() {
        let plan = store.imageSlimPlan(readSnapshots: true)
        guard !plan.isEmpty else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arca-slim-" + UUID().uuidString, isDirectory: true)
        let commands = plan.commands { folder.appendingPathComponent("image-\($0).tar").path }
        if let problem = plan.spaceProblem(availableBytes: store.hostDisk?.availableBytes) {
            store.showToast("Can't slim: \(problem)")
            return
        }
        var notes = ["Tags stay and nothing is downloaded again; each image's digest changes because its index then lists one platform."]
        if !plan.danglingAlsoPruned.isEmpty {
            notes.append("container image prune also deletes \(plan.danglingAlsoPruned.count) untagged image\(plan.danglingAlsoPruned.count == 1 ? "" : "s").")
        }
        if let unlisted = plan.unlistedNote {
            notes.append("\(unlisted) If any of them is untagged, container image prune deletes it too.")
        }
        if !plan.skipped.isEmpty {
            notes.append("Skipped: " + plan.skipped.map { "\($0.reference) (\($0.reason))" }.joined(separator: "; ") + ".")
        }
        notes.append("Needs about \(DiskOverview.formatBytes(plan.peakExtraBytes)) free while it runs.")
        let msg = DiskOverview.confirmationMessage(
            lead: "Keeps only \(plan.platform) in \(plan.entries.count) image\(plan.entries.count == 1 ? "" : "s").",
            itemNames: plan.entries.map { "\($0.name) (−\(DiskOverview.formatBytes($0.droppedBytes)))" },
            freedBytes: plan.totalBytes,
            freedPrefix: "Frees about",
            note: notes.joined(separator: " "),
            commands: commands
        )
        store.confirm(
            title: "Remove other platforms from \(plan.entries.count == 1 ? plan.entries[0].name : "\(plan.entries.count) images")?",
            message: msg,
            confirmTitle: "Slim",
            destructive: true
        ) {
            store.slimImages(plan, commands: commands, folder: folder)
        }
    }

    private func confirmDeleteSelected(_ kind: DiskOverview.CategoryKind, ids: Set<String>, overview ov: DiskOverview) {
        let picked = ov.selectedItems(in: kind, selectedIDs: ids)
        guard !picked.isEmpty, let args = ov.selectedDeleteArguments(in: kind, selectedIDs: ids) else { return }
        let bytes = ov.selectedBytes(in: kind, selectedIDs: ids)
        let noun: String = switch kind {
        case .images: picked.count == 1 ? "image" : "images"
        case .volumes: picked.count == 1 ? "volume" : "volumes"
        case .containers: picked.count == 1 ? "stopped container" : "stopped containers"
        default: "items"
        }
        let note: String? = kind == .images
            ? "Images share layers, so actual freed space may be less than the sum of individual image sizes."
            : nil
        let msg = DiskOverview.confirmationMessage(
            lead: "Deletes \(picked.count) selected \(noun).",
            itemNames: picked.map(\.name),
            freedBytes: bytes,
            note: note,
            commands: [args]
        )
        store.confirm(
            title: "Delete \(picked.count) selected \(noun)?",
            message: msg,
            confirmTitle: "Delete selected",
            destructive: true
        ) {
            let cliIDs = picked.map(\.id)
            switch kind {
            case .images:
                selectedImages.subtract(cliIDs)
                store.deleteImages(references: cliIDs)
            case .volumes:
                selectedVolumes.subtract(cliIDs)
                store.deleteVolumes(names: cliIDs)
            case .containers:
                selectedContainers.subtract(cliIDs)
                store.deleteContainers(ids: cliIDs)
            default:
                break
            }
        }
    }

    private func confirmPruneImages(all: Bool, overview ov: DiskOverview) {
        let args = ov.wholeCategoryArguments(for: .images, includeAllImages: all) ?? (all ? ["image", "prune", "--all"] : ["image", "prune"])
        let items = all ? ov.images.reclaimableItems : ov.images.danglingItems
        let freed: Int64? = all
            ? (ov.images.reclaimableBytes > 0 ? ov.images.reclaimableBytes : nil)
            : {
                let sum = items.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
                return sum > 0 ? sum : nil
            }()
        let lead = all
            ? "Removes every image not referenced by a container, builder, or cluster node, along with orphaned layers."
            : "Removes untagged dangling images and orphaned content layers."
        let note: String
        if !all && items.isEmpty && ov.images.reclaimableBytes > 0 {
            note = "No untagged images are listed; orphaned content layers and unpacked snapshots may still be reclaimed. Images in use stay protected."
        } else if all {
            note = "Images in use by containers, the builder, or cluster nodes stay protected. This also removes Apple Container's hidden init image (and the builder image if no builder exists); they are downloaded again the next time a container or build starts."
        } else {
            note = "Images in use by containers, the builder, or cluster nodes stay protected."
        }
        let msg = DiskOverview.confirmationMessage(
            lead: lead,
            itemNames: items.map(\.name),
            freedBytes: freed,
            note: note,
            commands: [args]
        )
        store.confirm(
            title: all ? "Remove all unused images?" : "Remove dangling images and orphaned layers?",
            message: msg,
            confirmTitle: all ? "Remove all unused" : "Remove dangling",
            destructive: true
        ) {
            selectedImages.removeAll()
            store.pruneImages(all: all)
        }
    }

    private func confirmPruneVolumes(overview ov: DiskOverview) {
        let args = ov.wholeCategoryArguments(for: .volumes) ?? ["volume", "prune"]
        let items = ov.volumes.selectableItems
        let msg = DiskOverview.confirmationMessage(
            lead: "Removes all unattached local volumes.",
            itemNames: items.map(\.name),
            freedBytes: ov.volumes.reclaimableBytes > 0 ? ov.volumes.reclaimableBytes : nil,
            note: "Mounted volumes stay protected.",
            commands: [args]
        )
        store.confirm(
            title: "Prune unattached volumes?",
            message: msg,
            confirmTitle: "Prune volumes",
            destructive: true
        ) {
            selectedVolumes.removeAll()
            store.pruneVolumes()
        }
    }

    private func confirmDeleteStoppedContainers(overview ov: DiskOverview) {
        guard let args = ov.wholeCategoryArguments(for: .containers) else { return }
        let items = ov.containers.selectableItems
        let knownFreed: Int64? = ov.containers.reclaimableSizeUnknown
            ? nil
            : (ov.containers.reclaimableBytes > 0 ? ov.containers.reclaimableBytes : nil)
        let sizeNote = ov.containers.reclaimableSizeUnknown
            ? "Per-container sizes are unavailable, so exact freed space is unknown. "
            : ""
        let msg = DiskOverview.confirmationMessage(
            lead: "Deletes \(items.count) stopped user container\(items.count == 1 ? "" : "s") by ID.",
            itemNames: items.map(\.name),
            freedBytes: knownFreed,
            note: sizeNote + "Running containers, faulted containers, the BuildKit builder, Linux machines, and cluster nodes are not touched.",
            commands: [args]
        )
        store.confirm(
            title: "Delete stopped containers?",
            message: msg,
            confirmTitle: "Delete stopped",
            destructive: true
        ) {
            selectedContainers.removeAll()
            store.deleteContainers(ids: items.map(\.id))
        }
    }

    private func confirmClearBuildCache(overview ov: DiskOverview) {
        guard let args = ov.wholeCategoryArguments(for: .buildCache) else { return }
        let bytes = ov.buildCache.totalBytes > 0 ? ov.buildCache.totalBytes : nil
        let msg = DiskOverview.confirmationMessage(
            lead: "Deletes the BuildKit builder container and its layer cache.",
            itemNames: ov.buildCache.items.map(\.id),
            freedBytes: bytes,
            note: "A fresh builder starts automatically on your next image build.",
            commands: [args]
        )
        store.confirm(
            title: "Delete BuildKit builder and build cache?",
            message: msg,
            confirmTitle: "Delete builder",
            destructive: true
        ) {
            store.deleteBuilder(force: true)
        }
    }
}

// MARK: - Stacked Bar Segment Model & Palette Mapping

struct DiskBarSegment: Identifiable, Equatable {
    let kind: DiskOverview.CategoryKind
    let isReclaimable: Bool
    let bytes: Int64

    var id: String { "\(kind.rawValue)-\(isReclaimable ? "rec" : "used")" }

    var label: String {
        if isReclaimable {
            return "\(kind.title) (reclaimable)"
        }
        if kind == .buildCache {
            return "Build cache (cleared only by Delete builder)"
        }
        if kind == .machinesAndNodes {
            return "Machines & cluster nodes (read-only)"
        }
        return "\(kind.title) (in use)"
    }

    var tooltip: String {
        "\(label): \(DiskOverview.formatBytes(bytes)) (\(DiskOverview.formatExactBytes(bytes)))"
    }

    var fillColor: Color {
        if isReclaimable { return .sbFill }
        return Self.categoryColor(for: kind)
    }

    static func categoryColor(for kind: DiskOverview.CategoryKind) -> Color {
        switch kind {
        case .images: return .sbDiskImages
        case .volumes: return .sbDiskVolumes
        case .containers: return .sbDiskContainers
        case .buildCache: return .sbDiskBuildCache
        case .machinesAndNodes: return .sbDiskMachines
        }
    }

    static func segments(from overview: DiskOverview) -> [DiskBarSegment] {
        var out: [DiskBarSegment] = []
        for cat in overview.categories {
            guard cat.totalBytes > 0 else { continue }
            if cat.kind == .buildCache || cat.kind == .machinesAndNodes {
                out.append(DiskBarSegment(kind: cat.kind, isReclaimable: false, bytes: cat.totalBytes))
            } else {
                if cat.inUseBytes > 0 {
                    out.append(DiskBarSegment(kind: cat.kind, isReclaimable: false, bytes: cat.inUseBytes))
                }
                if cat.reclaimableBytes > 0 {
                    out.append(DiskBarSegment(kind: cat.kind, isReclaimable: true, bytes: cat.reclaimableBytes))
                }
            }
        }
        return out
    }
}

// MARK: - Summary Header (Min / Std / Tall)

private struct DiskSummaryHeader: View {
    @Environment(Store.self) private var store
    let overview: DiskOverview
    let compact: Bool
    @Binding var hoveredSegment: DiskBarSegment?
    let onPruneAllSafe: () -> Void

    var body: some View {
        let totalStr = DiskOverview.formatBytes(overview.totalBytes)
        let reclaimStr = DiskOverview.formatBytes(overview.reclaimableBytes)
        let segments = DiskBarSegment.segments(from: overview)
        let pruneAllBusy = store.isBusy("prune-all")

        VStack(spacing: compact ? 0 : 4) {
            HStack(spacing: 10) {
                summaryMetrics(totalStr: totalStr, reclaimStr: reclaimStr)

                if compact {
                    DiskStackedBar(
                        segments: segments,
                        totalBytes: overview.totalBytes,
                        hoveredSegment: $hoveredSegment,
                        height: 6
                    )
                    .frame(width: 120)
                }

                Spacer(minLength: 4)

                let pruneLabel: String = {
                    if overview.reclaimableBytes > 0 {
                        let suffix = overview.containers.reclaimableSizeUnknown ? "+" : ""
                        return "Prune all safe (\(reclaimStr)\(suffix))"
                    }
                    return "Prune all safe"
                }()
                Button(pruneLabel) {
                    onPruneAllSafe()
                }
                .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                .disabled(!overview.canPruneAllSafe || pruneAllBusy || !store.engine.isRunning)
                .help("Removes stopped user containers, unattached volumes, and unused images. Never deletes the BuildKit builder.")
            }

            if !compact {
                DiskStackedBar(
                    segments: segments,
                    totalBytes: overview.totalBytes,
                    hoveredSegment: $hoveredSegment,
                    height: 7
                )

                legendRow
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, compact ? 7 : 5)
        .frame(minHeight: compact ? 38 : 56)
        .background(Color.sbSurface)
        .overlay(alignment: .bottom) {
            if !compact {
                Rectangle().fill(Color.sbHairline).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private func summaryMetrics(totalStr: String, reclaimStr: String) -> some View {
        ViewThatFits(in: .horizontal) {
            summaryLine(totalStr: totalStr, reclaimStr: reclaimStr, includeFullHost: true)
            summaryLine(totalStr: totalStr, reclaimStr: reclaimStr, includeFullHost: false)
        }
    }

    private func summaryLine(totalStr: String, reclaimStr: String, includeFullHost: Bool) -> some View {
        HStack(spacing: 5) {
            Text("Arca uses")
                .font(SBFont.bodySemibold)
                .foregroundStyle(Color.sbInk)
            Text(totalStr)
                .font(SBFont.monoMedium)
                .foregroundStyle(Color.sbInk)
            Text("·")
                .font(SBFont.body)
                .foregroundStyle(Color.sbPlaceholder)
                .accessibilityHidden(true)
            let reclaimText: String = {
                if overview.reclaimableBytes > 0 {
                    return overview.containers.reclaimableSizeUnknown
                        ? "\(reclaimStr)+ reclaimable"
                        : "\(reclaimStr) reclaimable"
                }
                return overview.containers.reclaimableSizeUnknown
                    ? "reclaimable (size unknown)"
                    : "\(reclaimStr) reclaimable"
            }()
            let hasAnyReclaimable = overview.reclaimableBytes > 0 || overview.containers.reclaimableSizeUnknown
            Text(reclaimText)
                .font(SBFont.bodyMedium.monospacedDigit())
                .foregroundStyle(hasAnyReclaimable ? Color.sbAccent : Color.sbOk)
            if let host = overview.hostDisk {
                Text("·")
                    .font(SBFont.body)
                    .foregroundStyle(Color.sbPlaceholder)
                    .accessibilityHidden(true)
                if includeFullHost {
                    Text("Mac disk \(DiskOverview.formatBytes(host.availableBytes)) free of \(DiskOverview.formatBytes(host.totalBytes))")
                        .font(SBFont.secondary.monospacedDigit())
                        .foregroundStyle(Color.sbInk2)
                } else {
                    Text("\(DiskOverview.formatBytes(host.availableBytes)) free")
                        .font(SBFont.secondary.monospacedDigit())
                        .foregroundStyle(Color.sbInk2)
                }
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }

    private var legendRow: some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                legendItems(shortNames: false)
                legendItems(shortNames: true)
            }

            Spacer(minLength: 4)

            if let hovered = hoveredSegment {
                Text(hovered.tooltip)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(hovered.isReclaimable ? Color.sbAccent : Color.sbInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("Hover bar for exact bytes")
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbPlaceholder)
                    .lineLimit(1)
            }
        }
    }

    private func legendItems(shortNames: Bool) -> some View {
        HStack(spacing: 10) {
            ForEach(overview.categories) { cat in
                let isHighlighted = hoveredSegment?.kind == cat.kind && hoveredSegment?.isReclaimable == false
                let legendHelp: String = {
                    let base = "\(cat.kind.title): \(DiskOverview.formatBytes(cat.totalBytes)) (\(DiskOverview.formatExactBytes(cat.totalBytes)))"
                    if cat.kind == .buildCache {
                        return base + " — excluded from Prune all safe; cleared only by Delete builder"
                    }
                    if cat.kind == .machinesAndNodes {
                        return base + " — read-only, protected from cleanup"
                    }
                    return base
                }()
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(DiskBarSegment.categoryColor(for: cat.kind))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(shortNames ? cat.kind.shortTitle : cat.kind.title)
                        .font(isHighlighted ? SBFont.secondaryMedium : SBFont.secondary)
                        .foregroundStyle(isHighlighted ? Color.sbInk : Color.sbInk2)
                    Text(DiskOverview.formatBytes(cat.totalBytes))
                        .font(SBFont.monoSmall)
                        .foregroundStyle(isHighlighted ? Color.sbInk : Color.sbInk2)
                }
                .fixedSize()
                .help(legendHelp)
            }

            if overview.reclaimableBytes > 0 {
                let recHighlighted = hoveredSegment?.isReclaimable == true
                HStack(spacing: 4) {
                    DiskReclaimSwatch()
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text("Reclaimable")
                        .font(recHighlighted ? SBFont.secondaryMedium : SBFont.secondary)
                        .foregroundStyle(recHighlighted ? Color.sbAccent : Color.sbInk2)
                }
                .fixedSize()
                .help("Safe reclaimable (unused images, unattached volumes, stopped containers): \(DiskOverview.formatBytes(overview.reclaimableBytes)) — excludes Build cache")
            }
        }
    }
}

// MARK: - Thin Stacked Category Bar With Reclaimable Hatching

private struct DiskStackedBar: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let segments: [DiskBarSegment]
    let totalBytes: Int64
    @Binding var hoveredSegment: DiskBarSegment?
    let height: CGFloat

    private var useFlatReclaimable: Bool {
        reduceTransparency || contrast == .increased
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 0)
            let widths = DiskOverview.normalizedSegmentWidths(
                values: segments.map(\.bytes),
                totalWidth: Double(w),
                spacing: 1,
                minWidth: 3
            )
            ZStack(alignment: .leading) {
                Capsule().fill(Color.sbControlFill)
                if !segments.isEmpty && totalBytes > 0 {
                    HStack(spacing: 1) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, seg in
                            let segW = CGFloat(widths[index])
                            segmentFill(seg)
                                .frame(width: segW, height: height)
                                .contentShape(.rect)
                                .onHover { inside in
                                    if inside {
                                        hoveredSegment = seg
                                    } else if hoveredSegment?.id == seg.id {
                                        hoveredSegment = nil
                                    }
                                }
                                .help(seg.tooltip)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(seg.tooltip)
                        }
                        Spacer(minLength: 0)
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Disk usage breakdown")
    }

    @ViewBuilder
    private func segmentFill(_ segment: DiskBarSegment) -> some View {
        if segment.isReclaimable && !useFlatReclaimable {
            ZStack {
                Rectangle().fill(Color.sbFill)
                Canvas { ctx, size in
                    var path = Path()
                    let step: CGFloat = 5
                    var x: CGFloat = -size.height
                    while x < size.width + size.height {
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += step
                    }
                    ctx.stroke(path, with: .color(.sbDiskHatch), lineWidth: 1.2)
                }
            }
        } else {
            Rectangle().fill(segment.fillColor)
        }
    }
}

private struct DiskReclaimSwatch: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
        ZStack {
            shape.fill(Color.sbFill)
            if !reduceTransparency && contrast != .increased {
                Canvas { ctx, size in
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                    path.move(to: CGPoint(x: -size.width * 0.5, y: size.height))
                    path.addLine(to: CGPoint(x: size.width * 0.5, y: 0))
                    path.move(to: CGPoint(x: size.width * 0.5, y: size.height))
                    path.addLine(to: CGPoint(x: size.width * 1.5, y: 0))
                    ctx.stroke(path, with: .color(.sbDiskHatch), lineWidth: 1.1)
                }
                .clipShape(shape)
            }
        }
    }
}

// MARK: - Category Column (Images, Volumes, Containers)

private struct DiskCategoryColumn: View {
    let category: DiskOverview.CategoryBreakdown
    let overview: DiskOverview
    @Binding var selectedIDs: Set<String>
    let busy: Bool
    let engineRunning: Bool
    let emptyMessage: String
    let onDeleteSelected: () -> Void
    let onPrimaryCategoryAction: () -> Void
    let onSecondaryCategoryAction: (() -> Void)?

    private var pickedItems: [DiskOverview.Item] {
        overview.selectedItems(in: category.kind, selectedIDs: selectedIDs)
    }

    var body: some View {
        VStack(spacing: 0) {
            columnHeader

            if category.items.isEmpty {
                VStack {
                    Spacer(minLength: 4)
                    Text(emptyMessage)
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbPlaceholder)
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(category.items.enumerated()), id: \.element.id) { idx, item in
                            if idx > 0 {
                                Rectangle()
                                    .fill(Color.sbHairline)
                                    .frame(height: 1)
                                    .padding(.horizontal, 10)
                            }
                            DiskItemRow(
                                item: item,
                                isSelected: selectedIDs.contains(item.id),
                                onToggle: { toggle(item.id) }
                            )
                        }
                        if category.kind == .images, let note = overview.imagesUnlistedNote {
                            Rectangle()
                                .fill(Color.sbHairline)
                                .frame(height: 1)
                                .padding(.horizontal, 10)
                            Text(note)
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbPlaceholder)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            columnFooter
        }
        .background(Color.sbWell)
    }

    private var columnHeader: some View {
        HStack(spacing: 6) {
            SBSectionHeader(category.kind.title)
                .fixedSize()

            Spacer(minLength: 4)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Text(DiskOverview.formatBytes(category.totalBytes))
                        .font(SBFont.monoSmallMedium)
                        .foregroundStyle(Color.sbInk)
                    if category.reclaimableBytes > 0 {
                        Text("·")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbPlaceholder)
                            .accessibilityHidden(true)
                        Text("\(DiskOverview.formatBytes(category.reclaimableBytes)) reclaimable")
                            .font(SBFont.secondary.monospacedDigit())
                            .foregroundStyle(Color.sbAccent)
                    } else if category.reclaimableSizeUnknown {
                        Text("·")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbPlaceholder)
                            .accessibilityHidden(true)
                        Text("size unknown")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbAccent)
                    }
                }
                .fixedSize()

                Text(DiskOverview.formatBytes(category.totalBytes))
                    .font(SBFont.monoSmallMedium)
                    .foregroundStyle(Color.sbInk)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Color.sbSurface)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }

    private var columnFooter: some View {
        let picked = pickedItems
        let selectedBytes = overview.selectedBytes(in: category.kind, selectedIDs: selectedIDs)
        let selectedCmd = overview.selectedDeleteArguments(in: category.kind, selectedIDs: selectedIDs)
            .map(DiskOverview.formatCommand)
        let selectedSizeSuffix = selectedBytes.map { " (\(DiskOverview.formatBytes($0)))" } ?? ""

        return VStack(alignment: .leading, spacing: 4) {
            switch category.kind {
            case .images:
                if !picked.isEmpty, let selectedCmd {
                    HStack(spacing: 5) {
                        Button("Delete \(picked.count) selected\(selectedSizeSuffix)", action: onDeleteSelected)
                            .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                            .disabled(busy || !engineRunning)
                            .fixedSize()

                        commandStrip(selectedCmd)

                        Button("Clear") { selectedIDs.removeAll() }
                            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
                            .fixedSize()
                            .accessibilityLabel("Clear selected images")
                    }
                }

                let canDangling = !category.danglingItems.isEmpty || category.reclaimableBytes > 0
                let canAllUnused = category.hasReclaimable
                HStack(spacing: 5) {
                    ViewThatFits(in: .horizontal) {
                        Button("Remove dangling + orphaned layers", action: onPrimaryCategoryAction)
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .fixedSize()
                        Button("Dangling + orphans", action: onPrimaryCategoryAction)
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .fixedSize()
                    }
                    .disabled(!canDangling || busy || !engineRunning)
                    .help("Remove dangling images and orphaned layers (container image prune)")
                    .accessibilityLabel("Remove dangling images and orphaned layers")
                    .accessibilityHint("Runs container image prune")

                    commandStrip("container image prune")
                }

                if let onSecondaryCategoryAction {
                    HStack(spacing: 5) {
                        Button("Remove all unused", action: onSecondaryCategoryAction)
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .disabled(!canAllUnused || busy || !engineRunning)
                            .fixedSize()
                            .help("Remove every image not referenced by a container (container image prune --all)")
                            .accessibilityLabel("Remove all unused images")
                            .accessibilityHint("Runs container image prune --all")

                        commandStrip("container image prune --all")
                    }
                }

            case .volumes:
                let cmd = selectedCmd ?? "container volume prune"
                commandStrip(cmd)

                if !picked.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected volumes")
                            Spacer(minLength: 4)
                            pruneVolumesButton(title: "Prune unattached")
                        }
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected volumes")
                            Spacer(minLength: 4)
                            pruneVolumesButton(title: "Prune all")
                        }
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected volumes")
                            Spacer(minLength: 0)
                        }
                    }
                } else {
                    HStack(spacing: 5) {
                        Spacer(minLength: 0)
                        pruneVolumesButton(title: "Prune unattached")
                    }
                }

            case .containers:
                let args = overview.wholeCategoryArguments(for: .containers)
                let cmd = selectedCmd ?? args.map(DiskOverview.formatCommand) ?? "container delete <stopped>"
                commandStrip(cmd)

                if !picked.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected containers")
                            Spacer(minLength: 4)
                            deleteStoppedButton(title: "Delete stopped", enabled: args != nil)
                        }
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected containers")
                            Spacer(minLength: 4)
                            deleteStoppedButton(title: "All stopped", enabled: args != nil)
                        }
                        HStack(spacing: 5) {
                            selectedActionsRow(count: picked.count, sizeSuffix: selectedSizeSuffix, clearLabel: "Clear selected containers")
                            Spacer(minLength: 0)
                        }
                    }
                } else {
                    HStack(spacing: 5) {
                        Spacer(minLength: 0)
                        deleteStoppedButton(title: "Delete stopped", enabled: args != nil)
                    }
                }

            default:
                EmptyView()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sbSurface)
        .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
    }

    @ViewBuilder
    private func selectedActionsRow(count: Int, sizeSuffix: String, clearLabel: String) -> some View {
        Button("Delete \(count) selected\(sizeSuffix)", action: onDeleteSelected)
            .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
            .disabled(busy || !engineRunning)
            .fixedSize()

        Button("Clear") { selectedIDs.removeAll() }
            .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            .fixedSize()
            .accessibilityLabel(clearLabel)
    }

    private func pruneVolumesButton(title: String) -> some View {
        Button(title, action: onPrimaryCategoryAction)
            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            .disabled(!category.hasReclaimable || busy || !engineRunning)
            .fixedSize()
            .help("Remove all unattached volumes (container volume prune)")
            .accessibilityLabel("Prune all unattached volumes")
            .accessibilityHint("Runs container volume prune")
    }

    private func deleteStoppedButton(title: String, enabled: Bool) -> some View {
        Button(title, action: onPrimaryCategoryAction)
            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            .disabled(!enabled || busy || !engineRunning)
            .fixedSize()
            .help("Deletes stopped user containers by ID without touching the BuildKit builder")
            .accessibilityLabel("Delete all stopped user containers")
            .accessibilityHint("Deletes stopped user containers by ID without removing the BuildKit builder")
    }

    private func commandStrip(_ command: String) -> some View {
        Text("$ " + command)
            .font(SBFont.monoSmall)
            .foregroundStyle(Color.sbInk2)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .help("$ " + command)
    }

    private func toggle(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }
}

// MARK: - Build Cache Column

private struct DiskBuildCacheColumn: View {
    let category: DiskOverview.CategoryBreakdown
    let busy: Bool
    let engineRunning: Bool
    let onClearCache: () -> Void

    var body: some View {
        let item = category.items.first
        let isRunning: Bool = if case .buildCache(let running)? = item?.state { running } else { false }
        let sizeText = item?.bytes.map(DiskOverview.formatBytes)
            ?? (category.totalBytes > 0 ? DiskOverview.formatBytes(category.totalBytes) : "—")

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SBSectionHeader(category.kind.title)
                    .fixedSize()
                Spacer(minLength: 4)
                Text(sizeText)
                    .font(SBFont.monoSmallMedium)
                    .foregroundStyle(item != nil ? Color.sbInk : Color.sbPlaceholder)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.sbSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbHairline).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if let item {
                        HStack(spacing: 5) {
                            SBStatusGlyph(status: isRunning ? .ok : .idle, size: 8, decorative: true)
                            Text(item.name)
                                .font(SBFont.bodyMedium)
                                .foregroundStyle(Color.sbInk)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(isRunning ? "running" : "stopped")
                                .font(SBFont.secondary)
                                .foregroundStyle(isRunning ? Color.sbOk : Color.sbInk2)
                                .fixedSize()
                            Text(sizeText)
                                .font(SBFont.monoSmall)
                                .foregroundStyle(Color.sbInk)
                                .fixedSize()
                        }
                        .padding(.vertical, 1)
                        .help(item.bytes.map { "\(item.id): \(DiskOverview.formatBytes($0)) (\(DiskOverview.formatExactBytes($0)))" } ?? item.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("BuildKit cache, \(isRunning ? "running" : "stopped"), \(sizeText)")

                        Rectangle().fill(Color.sbHairline).frame(height: 1)

                        Text("Layer cache inside the buildkit container. Clearing deletes the builder; recreated on next build.")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(engineRunning ? "No BuildKit builder configured." : "Start the engine to inspect the builder cache.")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbPlaceholder)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 4) {
                Text("$ container builder delete --force")
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .help("$ container builder delete --force")

                HStack {
                    Spacer(minLength: 0)
                    Button("Delete builder", action: onClearCache)
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(item == nil || busy || !engineRunning)
                        .fixedSize()
                        .help("Delete the BuildKit builder and its layer cache (container builder delete --force)")
                        .accessibilityLabel("Delete BuildKit builder and build cache")
                        .accessibilityHint("Runs container builder delete --force")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sbSurface)
            .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
        }
        .background(Color.sbWell)
    }
}

// MARK: - Disk Item Row (Checkbox for Reclaimable, Dimmed Protected for In-Use)

private struct DiskItemRow: View {
    let item: DiskOverview.Item
    let isSelected: Bool
    let onToggle: () -> Void
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let sizeText = item.bytes.map(DiskOverview.formatBytes) ?? "—"
        let rowTooltip: String = {
            let exact = item.bytes.map { " · \(DiskOverview.formatBytes($0)) (\(DiskOverview.formatExactBytes($0)))" } ?? ""
            if item.state == .dangling {
                return "\(item.id)\(exact) · dangling — removed by 'Remove dangling + orphaned layers' (container image prune)"
            }
            return "\(item.id)\(exact) · \(item.state.label)"
        }()

        Group {
            if item.isSelectable {
                Button(action: onToggle) {
                    rowContent(sizeText: sizeText)
                }
                .buttonStyle(.plain)
                .focused($isFocused)
                .focusEffectDisabled()
                .background(
                    isSelected ? Color.sbSelected : (hovering ? Color.sbHover : Color.clear)
                )
                .sbFocusRing(isFocused, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                .onHover { hovering = $0 }
                .accessibilityLabel("\(item.name), \(item.state.label), \(sizeText)")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityHint(isSelected ? "Press to deselect." : "Press to select for deletion.")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else if item.state == .dangling {
                rowContent(sizeText: sizeText)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.name), dangling, \(sizeText). Removed by Remove dangling and orphaned layers.")
            } else {
                rowContent(sizeText: sizeText)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.name), protected, \(item.state.label), \(sizeText)")
            }
        }
        .help(rowTooltip)
    }

    private func rowContent(sizeText: String) -> some View {
        let isEmphasized = item.isReclaimable
        return HStack(spacing: 5) {
            if item.isSelectable {
                DiskCheckbox(checked: isSelected)
                    .accessibilityHidden(true)
            } else if item.state == .dangling {
                Image(systemName: "circle.dashed")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.sbAccent)
                    .frame(width: 13, height: 13)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color.sbPlaceholder)
                    .frame(width: 13, height: 13)
                    .accessibilityHidden(true)
            }

            Text(item.name)
                .font(isEmphasized ? SBFont.bodyMedium : SBFont.body)
                .foregroundStyle(isEmphasized ? Color.sbInk : Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(2)

            Spacer(minLength: 4)

            stateBadge

            Text(sizeText)
                .font(SBFont.monoSmall)
                .foregroundStyle(isEmphasized ? Color.sbInk : Color.sbInk2)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 21)
        .contentShape(.rect)
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch item.state {
        case .dangling:
            SBTag(text: "dangling", fill: .sbAccentSoft, foreground: .sbAccent)
                .fixedSize()
        case .unused:
            SBTag(text: "unused", fill: .sbControlFill, foreground: .sbInk2)
                .fixedSize()
        case .unattached:
            SBTag(text: "unattached", fill: .sbControlFill, foreground: .sbInk2)
                .fixedSize()
        case .stopped:
            SBTag(text: "stopped", fill: .sbControlFill, foreground: .sbInk2)
                .fixedSize()
        case .inUse(let reason), .protected(let reason):
            Text(reason)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbPlaceholder)
                .lineLimit(1)
                .truncationMode(.tail)
        case .buildCache(let running):
            Text(running ? "running" : "stopped")
                .font(SBFont.secondary)
                .foregroundStyle(running ? Color.sbOk : Color.sbInk2)
                .fixedSize()
        }
    }
}

private struct DiskCheckbox: View {
    let checked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        ZStack {
            shape
                .fill(checked ? Color.sbFill : Color.sbSurface)
            shape
                .strokeBorder(checked ? Color.sbFill : Color.sbBorder, lineWidth: 1)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.sbOnFill)
            }
        }
        .frame(width: 13, height: 13)
    }
}

// MARK: - Quiet Read-Only Footer Strip (Machines & Cluster Nodes)

/// Images pulled for every platform: how much the other platforms take, and `Slim` (`arca image slim --all`).
private struct DiskOtherPlatformsStrip: View {
    let plan: ImageSlimPlan
    let busy: Bool
    let engineRunning: Bool
    let onSlim: () -> Void

    var body: some View {
        let names = plan.entries.map(\.name)
        let tooltip = plan.entries.map { entry in
            "\(entry.name): keeps \(entry.keep.platform), drops \(entry.dropped.map(\.platform).joined(separator: ", ")) "
                + "(\(DiskOverview.formatBytes(entry.droppedBytes)) compressed)"
        }.joined(separator: "\n")
        HStack(spacing: 8) {
            SBSectionHeader("Other platforms")
                .fixedSize()
            Text(DiskOverview.formatBytes(plan.totalBytes) + "+")
                .font(SBFont.monoSmallMedium)
                .foregroundStyle(Color.sbInk2)
                .fixedSize()
            Text("\(names.count) image\(names.count == 1 ? "" : "s") also hold platforms other than \(plan.platform): "
                 + DiskOverview.formatItemList(names))
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button("Slim", action: onSlim)
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .disabled(busy || !engineRunning)
                .help("Keep only \(plan.platform): save it, load it back under the same tags, then container image prune")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color.sbSurface)
        .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
        .help(tooltip)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Other platforms: \(DiskOverview.formatBytes(plan.totalBytes)) or more in \(names.count) images")
    }
}

private struct DiskMachinesReadOnlyStrip: View {
    let category: DiskOverview.CategoryBreakdown

    var body: some View {
        let itemsText: String = {
            guard !category.items.isEmpty else { return "None" }
            return category.items.map { item in
                if let b = item.bytes {
                    return "\(item.name) \(DiskOverview.formatBytes(b))"
                }
                return item.name
            }.joined(separator: " · ")
        }()
        let tooltip: String = {
            guard !category.items.isEmpty else { return "No Linux machines or Kubernetes cluster nodes." }
            return category.items.map { item in
                let size = item.bytes.map { "\(DiskOverview.formatBytes($0)) (\(DiskOverview.formatExactBytes($0)))" } ?? "size unknown"
                return "\(item.name): \(size) — \(item.state.label)"
            }.joined(separator: "\n")
        }()

        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color.sbPlaceholder)
                .accessibilityHidden(true)

            SBSectionHeader(category.kind.title)
                .fixedSize()

            Text(DiskOverview.formatBytes(category.totalBytes))
                .font(SBFont.monoSmallMedium)
                .foregroundStyle(Color.sbInk2)
                .fixedSize()

            Text(itemsText)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Text("Read-only · protected from cleanup")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbPlaceholder)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 22)
        .background(Color.sbSurface)
        .overlay(alignment: .top) { Rectangle().fill(Color.sbHairline).frame(height: 1) }
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Machines and cluster nodes, read-only, \(DiskOverview.formatBytes(category.totalBytes)). \(itemsText). Protected from cleanup.")
    }
}
