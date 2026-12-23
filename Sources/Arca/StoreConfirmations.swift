import Foundation
import ArcaCore

/// Every confirmation the Switchboard asks, built in one place so they read the same: a short title naming the
/// action, the affected items one per line, one short line on what happens, and the exact command.
extension Store {
    static func cli(_ arguments: [String]) -> String { DiskOverview.formatCommand(arguments) }

    private static func plural(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

    /// Running containers that stop with the engine, as confirmation items. The builder is apart, because the messages
    /// count the user's containers and it does start again on its own.
    private var runningContainerItems: [ConfirmGroup] {
        let running = userContainers.filter(\.running)
        let builder = builderContainer.flatMap { $0.running ? $0 : nil }
        return (running.isEmpty ? [] : [ConfirmGroup("Running containers that stop", running.map { .container($0.name, $0.image) })])
            + (builder.map { [ConfirmGroup("Builder that stops", [.builder($0.name, "starts with the next build")])] } ?? [])
    }

    // MARK: Engine

    func confirmRestartEngine() {
        let count = runningContainersCount
        confirm(
            title: "Restart Apple Container?",
            message: count == 0 ? "" : "\(Self.plural(count, "running container")) stop and don't start again on their own.",
            groups: runningContainerItems,
            commands: [Self.cli(["system", "stop"]), Self.cli(["system", "start", "--enable-kernel-install"])],
            confirmTitle: "Restart"
        ) { self.restartEngine() }
    }

    func confirmStopEngine() {
        let count = runningContainersCount
        confirm(
            title: "Stop Apple Container?",
            message: count == 0 ? "" : "\(Self.plural(count, "running container")) stop with it.",
            groups: runningContainerItems,
            commands: [Self.cli(["system", "stop"])],
            confirmTitle: "Stop engine"
        ) { self.stopEngine() }
    }

    static let quitTitle = "Quit Arca completely?"
    static let quitConfirmTitle = "Stop all and quit"
    static let quitOnlyTitle = "Quit only Arca"

    /// Everything `container system stop` stops. Cluster nodes and Linux machines are containers `container list` hides.
    var quitGroups: [ConfirmGroup] {
        let running = clusters.filter { $0.state != .stopped }
        let vms = machines.filter(\.running)
        return runningContainerItems
            + (running.isEmpty ? [] : [ConfirmGroup("Clusters that stop", running.map { .cluster($0.name) })])
            + (vms.isEmpty ? [] : [ConfirmGroup("Linux machines that stop", vms.map { .machine($0.name) })])
    }

    var quitMessage: String {
        quitGroups.isEmpty ? "Apple Container stops too. Nothing is running in it."
            : "These stop, then Apple Container. Closing the window keeps Arca running."
    }

    /// ⌘Q with the window on screen (`requestQuit`).
    func confirmQuit() {
        confirm(
            title: Self.quitTitle,
            message: quitMessage,
            groups: quitGroups,
            commands: [Self.cli(["system", "stop"])],
            confirmTitle: Self.quitConfirmTitle,
            alternate: .init(title: Self.quitOnlyTitle) { self.quitNow() }
        ) { self.stopEverythingAndQuit() }
    }

    func confirmUpdateEngine(_ update: InstallerPackage) {
        let count = runningContainersCount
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
        let state = container.running ? "running" : container.state
        let item: ConfirmItem = container.isBuilder ? .builder(container.name, state) : .container(container.name, state)
        let lost = container.isBuilder ? "The build cache is deleted with it, so the next build starts from scratch." : "Changes made inside it are lost."
        confirm(
            title: "Delete container?",
            message: container.running ? "It's stopped first. \(lost)" : lost,
            items: [item],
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
        // The same figure as the Disk header and Column 02, so the button and its dialog never disagree.
        let freed = ov.images.reclaimableBytes
        confirm(
            title: items.isEmpty ? "Remove orphaned image layers?" : "Remove \(Self.plural(items.count, "unused image"))?",
            message: freed > 0 ? "Frees up to \(DiskOverview.formatBytes(freed)). Images in use stay." : "Images in use stay.",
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
        // The same total as the Disk header's "Prune all safe (…)" button.
        let total = ov.reclaimableBytes
        let frees = total > 0 ? "\(atLeast ? "Frees at least" : "Frees up to") \(DiskOverview.formatBytes(total)). " : ""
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
