import Foundation
import ArcaCore

/// Every confirmation the Switchboard asks, built in one place so they read the same: a short title naming the
/// action, the affected items one per line, one short line on what happens, and the exact command.
extension Store {
    static func cli(_ arguments: [String]) -> String { DiskOverview.formatCommand(arguments) }

    private static func plural(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

    /// Running containers that stop with the engine, as confirmation items.
    private var runningContainerItems: [ConfirmGroup] {
        let running = containers.filter(\.running)
        guard !running.isEmpty else { return [] }
        return [ConfirmGroup("Running containers that stop", running.map { .container($0.name, $0.image) })]
    }

    // MARK: Engine

    func confirmRestartEngine() {
        let count = containers.filter(\.running).count
        confirm(
            title: "Restart Apple Container?",
            message: count == 0 ? "" : "\(Self.plural(count, "running container")) stop and don't start again on their own.",
            groups: runningContainerItems,
            commands: [Self.cli(["system", "stop"]), Self.cli(["system", "start", "--enable-kernel-install"])],
            confirmTitle: "Restart"
        ) { self.restartEngine() }
    }

    func confirmStopEngine() {
        let count = containers.filter(\.running).count
        confirm(
            title: "Stop Apple Container?",
            message: count == 0 ? "" : "\(Self.plural(count, "running container")) stop with it.",
            groups: runningContainerItems,
            commands: [Self.cli(["system", "stop"])],
            confirmTitle: "Stop engine"
        ) { self.stopEngine() }
    }

    func confirmUpdateEngine(_ update: InstallerPackage) {
        let count = containers.filter(\.running).count
        let message = engine.isRunning
            ? (count == 0 ? "The engine stops for the update and starts again." : "\(Self.plural(count, "running container")) stop and don't start again on their own.")
            : "The engine stays stopped afterwards."
        confirm(
            title: "Update Apple Container to \(update.version)?",
            message: message,
            groups: runningContainerItems,
            confirmTitle: "Update"
        ) { self.updateEngine(to: update) }
    }

    // MARK: Containers, Networks, Clusters, Machines

    func confirmDelete(_ container: ContainerRow) {
        confirm(
            title: "Delete container?",
            message: container.running ? "It's stopped first. Changes made inside it are lost." : "Changes made inside it are lost.",
            items: [.container(container.name, container.running ? "running" : container.state)],
            commands: (container.running ? [Self.cli(["stop", container.id])] : []) + [Self.cli(["delete", container.id])],
            confirmTitle: "Delete"
        ) { self.delete(container) }
    }

    func confirmDeleteNetwork(_ network: NetworkRecord) {
        let attached = containers(on: network.name)
        confirm(
            title: "Delete network?",
            message: attached.isEmpty ? "" : "Fails while containers are attached.",
            groups: [ConfirmGroup(nil, [.network(network.name, network.subnet)])]
                + (attached.isEmpty ? [] : [ConfirmGroup("Attached", attached.map { .container($0.name, $0.running ? "running" : $0.state) })]),
            commands: [Self.cli(["network", "delete", network.name])],
            confirmTitle: "Delete"
        ) { self.deleteNetwork(network.name) }
    }

    func confirmDeleteCluster(_ name: String) {
        let nodes = clusters.first { $0.name == name }?.nodes ?? []
        confirm(
            title: "Delete cluster?",
            message: nodes.isEmpty ? "Its nodes are deleted too." : "",
            groups: [ConfirmGroup(nil, [.cluster(name, nodes.isEmpty ? nil : Self.plural(nodes.count, "node"))])]
                + (nodes.isEmpty ? [] : [ConfirmGroup("Nodes deleted with it", nodes.map { .container($0.name, $0.isControlPlane ? "control plane" : "worker") })]),
            commands: [Self.cli(["cluster", "delete", "--name", name])],
            confirmTitle: "Delete"
        ) { self.deleteCluster(name) }
    }

    func confirmDeleteMachine(_ name: String) {
        let vm = machines.first { $0.name == name }
        confirm(
            title: "Delete Linux machine?",
            message: "Its disk is deleted too.",
            items: [.machine(name, vm.map { $0.disk.isEmpty ? $0.state : $0.disk })],
            commands: [Self.cli(["machine", "delete", name])],
            confirmTitle: "Delete"
        ) { self.deleteMachine(name) }
    }

    // MARK: Volumes & Images

    func confirmDeleteVolume(_ name: String) {
        let summary = volumeSummaries.first { $0.volume.name == name }
        let mounts = summary?.mounts ?? []
        confirm(
            title: "Delete volume?",
            message: mounts.isEmpty ? "Its data is deleted." : "It's mounted, so the delete fails until those containers are deleted.",
            groups: [ConfirmGroup(nil, [.volume(name, summary?.volume.usedLabel)])]
                + (mounts.isEmpty ? [] : [ConfirmGroup("Mounted by", mounts.map { .container($0.containerName, $0.destination) })]),
            commands: [Self.cli(["volume", "delete", name])],
            confirmTitle: "Delete"
        ) { self.deleteVolume(name) }
    }

    func confirmDelete(_ image: ImageRow) {
        let users = containers.filter { ImageReference.sameImage($0.image, image.reference) }
        confirm(
            title: "Delete image?",
            message: users.isEmpty ? "" : "Fails while containers use it.",
            groups: [ConfirmGroup(nil, [.image(image.reference, image.size)])]
                + (users.isEmpty ? [] : [ConfirmGroup("Used by", users.map { .container($0.name, $0.running ? "running" : $0.state) })]),
            commands: [Self.cli(["image", "delete", image.reference])],
            confirmTitle: "Delete"
        ) { self.delete(image) }
    }

    func confirmPush(_ image: ImageRow) {
        let registry = image.reference.split(separator: "/").first.map(String.init).flatMap { $0.contains(".") || $0.contains(":") ? $0 : nil } ?? "docker.io"
        confirm(
            title: "Push image?",
            message: "Uploads it to \(registry).",
            items: [.image(image.reference, image.size)],
            commands: [Self.cli(Self.pushArguments(image.reference))],
            confirmTitle: "Push",
            destructive: false
        ) { self.push(image) }
    }

    /// "Remove all unused" images: the unused tagged images by reference, then `image prune` for untagged images and
    /// orphaned layers. Never `image prune --all`, which in 1.8.0 also deletes the hidden init image.
    func confirmRemoveUnusedImages(onConfirm: (@MainActor () -> Void)? = nil) {
        let ov = diskOverview
        let commands = ov.unusedImageCommands()
        guard !commands.isEmpty else { showToast("No unused images"); return }
        let items = ov.images.reclaimableItems
        // The listed sizes, not `df`'s image reclaimable: 1.8.0 counts the hidden init image there, which this keeps.
        let freed = items.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
        confirm(
            title: items.isEmpty ? "Remove orphaned image layers?" : "Remove \(Self.plural(items.count, "unused image"))?",
            message: freed > 0 ? "Frees about \(DiskOverview.formatBytes(freed)). Images in use stay." : "Images in use stay.",
            items: items.isEmpty
                ? [.image("Orphaned layers")]
                : items.map { .image($0.name, $0.bytes.map(DiskOverview.formatBytes) ?? ($0.state == .dangling ? "untagged" : nil)) },
            commands: commands.map(Self.cli),
            confirmTitle: "Remove"
        ) {
            onConfirm?()
            self.runImageCleanup(title: "Remove unused images", commands: commands)
        }
    }

    /// Disk's "Prune all safe": stopped user containers, unattached volumes and unused images, never the build cache.
    func confirmPruneAllSafe(onConfirm: (@MainActor () -> Void)? = nil) {
        let ov = diskOverview
        let commands = ov.safePruneCommands()
        guard !commands.isEmpty else { showToast("Disk is already clean"); return }
        func size(_ item: DiskOverview.Item) -> String? {
            item.bytes.map(DiskOverview.formatBytes) ?? (item.state == .dangling ? "untagged" : nil)
        }
        let freedWith = ov.volumesFreedByDeletingStoppedContainers.map { ConfirmItem.volume($0.name, size($0)) }
            + ov.imagesFreedByDeletingStoppedContainers.map { ConfirmItem.image($0.name, size($0)) }
        let atLeast = !freedWith.isEmpty || ov.containers.reclaimableSizeUnknown
        // Listed image sizes rather than `df`'s image reclaimable, which includes the hidden init image this keeps.
        let listedImages = ov.images.reclaimableItems.reduce(Int64(0)) { $0 + max(0, $1.bytes ?? 0) }
        let total = (ov.containers.reclaimableSizeUnknown ? 0 : ov.containers.reclaimableBytes) + ov.volumes.reclaimableBytes + listedImages
        let frees = total > 0 ? "\(atLeast ? "Frees at least" : "Frees about") \(DiskOverview.formatBytes(total)). " : ""
        confirm(
            title: "Remove all unused data?",
            message: frees + "Anything in use and the build cache stay.",
            groups: [
                ConfirmGroup("Stopped containers", ov.containers.selectableItems.map { .container($0.name, size($0)) }),
                ConfirmGroup("Unattached volumes", ov.volumes.selectableItems.map { .volume($0.name, size($0)) }),
                ConfirmGroup("Unused images", ov.images.reclaimableItems.map { .image($0.name, size($0)) }),
                ConfirmGroup("Unused once those containers are gone", freedWith)
            ],
            commands: commands.map(Self.cli),
            confirmTitle: "Remove"
        ) {
            onConfirm?()
            self.pruneAllSafe(commands: commands)
        }
    }

    /// Runs image cleanup commands in order, stopping at the first failure.
    func runImageCleanup(title: String, commands: [[String]]) {
        let snapshot = config
        let preview = commands.map(Self.cli).joined(separator: " && ")
        run(title, subject: "prune-images", cliPreview: preview) { [self] job in
            for args in commands {
                try await stream(snapshot.nativeCommand(args), into: job, timeout: 600)
            }
        }
    }

    // MARK: Registry & command bar

    func confirmLogoutRegistry(_ hostname: String) {
        let user = registries.first { $0.hostname == hostname }?.username
        confirm(
            title: "Log out of registry?",
            message: "Removes the saved login from Keychain.",
            items: [.registry(hostname, user.flatMap { $0.isEmpty ? nil : $0 })],
            commands: [Self.cli(["registry", "logout", hostname])],
            confirmTitle: "Log out"
        ) { self.logoutRegistry(hostname) }
    }
}
