import Foundation

/// Names the CLI accepts for containers, networks and volumes.
public enum ResourceName {
    public static func isValid(_ name: String) -> Bool { name.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", options: .regularExpression) != nil }
}

/// The Build Image form → `container build`. Paths are absolute, so nothing depends on a working directory.
public struct BuildOptions: Equatable, Sendable {
    /// The build context folder.
    public var context: String
    /// Optional; the CLI looks for Dockerfile, then Containerfile, in the context.
    public var dockerfile = ""
    public var tags: [String] = []
    public var buildArgs: [String] = []
    public var target = ""
    /// Empty, `linux/arm64` or `linux/amd64`.
    public var platform = ""
    public var noCache = false
    public var pull = false
    public init(context: String = "", dockerfile: String = "") { self.context = context; self.dockerfile = dockerfile }
    public static let platforms = ["", "linux/arm64", "linux/amd64"]
    /// A dropped Dockerfile builds with its folder as the context; a dropped folder is the context itself.
    public init(dropped path: String) {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { self.init(context: path) }
        else { self.init(context: URL(fileURLWithPath: path).deletingLastPathComponent().path, dockerfile: path) }
    }
    public var problem: String? {
        if !Self.isFolder(context) { return "Choose the build context folder." }
        if !dockerfile.isEmpty && !(dockerfile.hasPrefix("/") && FileManager.default.fileExists(atPath: dockerfile)) { return "The Dockerfile must be an existing file." }
        let tags = Self.entries(tags)
        if tags.isEmpty { return "Add a tag, for example local/app:dev, so you can find the image afterwards." }
        if let tag = tags.first(where: { !ImageReference.isValid($0) }) { return "“\(tag)” is not an image name." }
        if Self.entries(buildArgs).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Build arguments are written KEY=value." }
        if !target.isEmpty && !ResourceName.isValid(target) { return "The target is a stage name from the Dockerfile." }
        if !Self.platforms.contains(platform) { return "Platform is linux/arm64 or linux/amd64." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        // Plain progress is line-based, so the activity output stays readable without a terminal.
        var args = ["build", "--progress", "plain"]
        for tag in Self.entries(tags) { args += ["--tag", tag] }
        if !dockerfile.isEmpty { args += ["--file", dockerfile] }
        for arg in Self.entries(buildArgs) { args += ["--build-arg", arg] }
        if !target.isEmpty { args += ["--target", target] }
        if !platform.isEmpty { args += ["--platform", platform] }
        if noCache { args.append("--no-cache") }
        if pull { args.append("--pull") }
        return args + [context]
    }
    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    public static func entries(_ values: [String]) -> [String] { values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
}

/// The Create Network form → `container network create`.
public struct NetworkOptions: Equatable, Sendable {
    public var name = ""
    /// Optional IPv4 CIDR such as 192.168.100.0/24.
    public var subnet = ""
    /// Host-only: containers can reach each other and the Mac, but not the internet.
    public var hostOnly = false
    public var labels: [String] = []
    public init() {}
    public var problem: String? {
        if !ResourceName.isValid(name) { return "Names may only contain letters, digits, dots, hyphens and underscores." }
        if !subnet.isEmpty && subnet.range(of: #"^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$"#, options: .regularExpression) == nil { return "The subnet is written in CIDR form, like 192.168.100.0/24." }
        if BuildOptions.entries(labels).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Labels are written key=value." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        var args = ["network", "create"]
        if hostOnly { args.append("--internal") }
        if !subnet.isEmpty { args += ["--subnet", subnet] }
        for label in BuildOptions.entries(labels) { args += ["--label", label] }
        return args + [name]
    }
}

/// The Create Volume form → `container volume create`.
public struct VolumeOptions: Equatable, Sendable {
    public var name = ""
    /// Optional size such as 10g; the CLI picks a default when empty.
    public var size = ""
    public var labels: [String] = []
    public init() {}
    public var problem: String? {
        if !ResourceName.isValid(name) { return "Names may only contain letters, digits, dots, hyphens and underscores." }
        if !size.isEmpty && size.range(of: "^[1-9][0-9]*[kKmMgGtTpP]?$", options: .regularExpression) == nil { return "The size is written like 512m or 10g." }
        if BuildOptions.entries(labels).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Labels are written key=value." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        var args = ["volume", "create"]
        if !size.isEmpty { args += ["-s", size] }
        for label in BuildOptions.entries(labels) { args += ["--label", label] }
        return args + [name]
    }
}

/// Commit to Image → `container commit`: a new image from a container's filesystem. The CLI snapshots a
/// running container first, so it does not have to stop.
public enum ContainerCommit {
    /// A starting point for the image name: `local/<container>:snapshot`.
    public static func suggestedReference(for container: String) -> String { "local/" + container.lowercased() + ":snapshot" }
    public static func problem(_ reference: String) -> String? {
        ImageReference.isNewName(reference) ? nil : "Enter an image name, like local/web:snapshot."
    }
    public static func arguments(container: String, reference: String) throws -> [String] {
        if let problem = problem(reference) { throw HarborError.message(problem) }
        return ["commit", container, reference]
    }
}

/// The Create Cluster form → `container cluster create`.
public struct ClusterOptions: Equatable, Sendable {
    /// The pod network: the bundled kindnet, none (`--cni NONE`) or a manifest file.
    public enum Network: String, CaseIterable, Sendable { case bundled, none, manifest }
    /// One `--workers` value: `count` identical workers, sized by `cpus` and `memory` (0 and empty leave the CLI
    /// defaults, the single-node sizes). Repeated groups make differently sized workers, numbered across groups
    /// as `<name>-worker-<n>`.
    public struct WorkerGroup: Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var count = 1
        public var cpus = 0
        public var memory = ""
        public init(count: Int = 1, cpus: Int = 0, memory: String = "") { self.count = count; self.cpus = cpus; self.memory = memory }
        /// The `--workers` value: a bare count when the group sets no size, `count=<n>,cpus=<n>,memory=<size>` otherwise.
        public var argument: String {
            if cpus == 0 && memory.isEmpty { return String(count) }
            var parts = ["count=\(count)"]
            if cpus > 0 { parts.append("cpus=\(cpus)") }
            if !memory.isEmpty { parts.append("memory=\(memory)") }
            return parts.joined(separator: ",")
        }
    }
    public var name = "cluster-dev"
    /// Worker groups (`--workers`, repeated); with none, the control-plane node runs pods too.
    public var workerGroups: [WorkerGroup] = []
    /// 0 and empty leave the CLI defaults: a quarter of the Mac's cores (at least 2) and of its memory (at least 2 GB).
    /// Sizes the control-plane node when there are workers, and the single node otherwise.
    public var cpus = 0
    public var memory = ""
    /// Let cluster nodes pull images from the local image store (`--shared-image-store`).
    public var sharedImageStore = false
    public var network = Network.bundled
    public var manifest = ""
    /// Empty uses the CLI's `kindest/node` image.
    public var nodeImage = ""
    public var removeWhenStopped = false
    public init() {}
    /// The most workers a cluster may have (`ClusterConfiguration.maxWorkers` upstream).
    public static let maxWorkers = 1024
    /// What `docs/cluster.md` warns about `--shared-image-store`.
    public static let sharedImageStoreWarning = "Anything with root on a node, including privileged pods and pods with a hostPath mount, can read every image in your local image store, including private images pulled with your registry credentials. A local image is used before a registry image with the same name, for every pull policy and without the pod's pull secrets. Nodes cannot change your local images. Sharing is fixed when the cluster is created."
    /// Every worker across the groups.
    public var workers: Int { workerGroups.reduce(0) { $0 + $1.count } }
    /// The node names the CLI will create, control plane first.
    public var nodeNames: [String] { [name] + (0..<workers).map { "\(name)-worker-\($0 + 1)" } }
    public var problem: String? {
        if !ResourceName.isValid(name) { return "Names may only contain letters, digits, dots, hyphens and underscores." }
        if cpus < 0 { return "Choose the number of CPUs." }
        if !memory.isEmpty && !Self.isMemory(memory) { return "Memory is written like 4g." }
        for group in workerGroups {
            if group.count < 1 { return "Each worker group needs at least one worker." }
            if group.cpus < 0 { return "Choose the number of worker CPUs." }
            if !group.memory.isEmpty && !Self.isMemory(group.memory) { return "Worker memory is written like 8g." }
        }
        if workers > Self.maxWorkers { return "A cluster can have at most \(Self.maxWorkers) workers." }
        // Upstream rejects a node name that is not a valid container name (2 to 63 characters); say so in the form.
        if let bad = nodeNames.last(where: { !(2...63).contains($0.count) }) {
            return "Node names must be 2 to 63 characters, and “\(bad)” is \(bad.count)."
        }
        if network == .manifest && !(manifest.hasPrefix("/") && FileManager.default.fileExists(atPath: manifest)) { return "Choose the CNI manifest file." }
        if !nodeImage.isEmpty && !ImageReference.isValid(nodeImage) { return "“\(nodeImage)” is not an image name." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        var args = ["cluster", "create", "--name", name]
        for group in workerGroups { args += ["--workers", group.argument] }
        if cpus > 0 { args += ["--cpus", String(cpus)] }
        if !memory.isEmpty { args += ["--memory", memory] }
        if sharedImageStore { args.append("--shared-image-store") }
        switch network {
        case .bundled: break
        case .none: args += ["--cni", "NONE"]
        case .manifest: args += ["--cni", manifest]
        }
        if !nodeImage.isEmpty { args += ["--node-image", nodeImage] }
        if removeWhenStopped { args.append("--rm") }
        return args
    }
    private static func isMemory(_ text: String) -> Bool { text.range(of: "^[1-9][0-9]*[kKmMgG]?$", options: .regularExpression) != nil }
}
