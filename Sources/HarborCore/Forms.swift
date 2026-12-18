import Foundation

/// Names the CLI accepts for containers, networks and volumes.
public enum ResourceName {
    public static func isValid(_ name: String) -> Bool { name.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", options: .regularExpression) != nil }
}

/// The Build Image form → `container build`. Paths are absolute, so nothing depends on a working directory.
public struct BuildOptions: Codable, Equatable, Sendable {
    /// The build context folder.
    public var context: String
    /// Optional; the CLI looks for Dockerfile, then Containerfile, in the context. `-` reads it from standard input,
    /// which only the Terminal `docker` command can offer.
    public var dockerfile = ""
    public var tags: [String] = []
    public var buildArgs: [String] = []
    public var labels: [String] = []
    /// `id=<key>[,env=<VAR>|,src=<path>]`, the only spelling `container build` accepts (id first).
    public var secrets: [String] = []
    /// `--ssh default`: forward the SSH agent from `SSH_AUTH_SOCK`.
    public var ssh = false
    public var target = ""
    /// Empty (this Mac), or a comma-separated list of `os/arch[/variant]`.
    public var platform = ""
    public var noCache = false
    public var pull = false
    /// `--debug` (1.8.0): debug output, and a builder with debug logging and unauthenticated pprof (port 10000) and
    /// BuildKit debug (port 10001) endpoints. A builder running with the other setting is recreated, stopping its builds.
    public var debug = false
    /// `--output type=oci|tar|local[,dest=<path>]`; empty loads the image into the image store.
    public var output = ""
    /// Builder VM size (`--cpus`, `--memory`); empty keeps the builder's.
    public var cpus = ""
    public var memory = ""
    /// Not a `container build` flag: Harbor pushes every tag once the build succeeds (`docker build --push`).
    public var push = false
    /// `--progress`: Harbor reads plain line output; Terminal can draw `auto` or `tty`.
    public var progress = "plain"
    public var quiet = false
    public init(context: String = "", dockerfile: String = "") { self.context = context; self.dockerfile = dockerfile }
    /// The choices the Build form offers; any other `os/arch[/variant]` list typed or pasted is kept as it is.
    public static let platforms = ["", "linux/arm64", "linux/amd64", "linux/arm64,linux/amd64"]
    /// 1.8.0 refuses Dockerfiles of 16 KiB or more before it builds (apple/container#735).
    public static let dockerfileLimit = 16 * 1024
    /// A dropped Dockerfile builds with its folder as the context; a dropped folder is the context itself.
    public init(dropped path: String) {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { self.init(context: path) }
        else { self.init(context: URL(fileURLWithPath: path).deletingLastPathComponent().path, dockerfile: path) }
    }
    /// The image name a new build in `folder` suggests: `local/<folder>:dev`.
    public static func suggestedTag(for folder: String) -> String {
        let name = URL(fileURLWithPath: folder).lastPathComponent.lowercased()
            .map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "-" }
        let cleaned = String(name).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        return "local/" + (cleaned.isEmpty ? "app" : cleaned) + ":dev"
    }
    public var problem: String? {
        if !Self.isFolder(context) { return "Choose the build context folder." }
        if dockerfile == "-" { return "Harbor can't read a Dockerfile from standard input; point -f at a file." }
        if !dockerfile.isEmpty && !(dockerfile.hasPrefix("/") && FileManager.default.fileExists(atPath: dockerfile)) { return "The Dockerfile must be an existing file." }
        if let size = Self.dockerfileSize(dockerfile.isEmpty ? Self.defaultDockerfile(in: context) : dockerfile), size >= Self.dockerfileLimit {
            return "The Dockerfile is \(size / 1024) KiB; container build 1.8.0 only takes files under 16 KiB."
        }
        let tags = Self.entries(tags)
        if tags.isEmpty { return "Add a tag, for example local/app:dev, so you can find the image afterwards." }
        if let tag = tags.first(where: { $0.contains("$") }) { return "“\(tag)” has a shell variable in it; write its value." }
        if let tag = tags.first(where: { !ImageReference.isValid($0) }) { return "“\(tag)” is not an image name." }
        if Self.entries(buildArgs).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Build arguments are written KEY=value." }
        if Self.entries(labels).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Labels are written key=value." }
        if let secret = Self.entries(secrets).first(where: { Self.secretProblem($0) != nil }) { return Self.secretProblem(secret) }
        if !target.isEmpty && !ResourceName.isValid(target) { return "The target is a stage name from the Dockerfile." }
        if !Self.isPlatformList(platform) { return "Platforms are written os/arch, like linux/arm64 or linux/amd64." }
        if !output.isEmpty, let problem = Self.outputProblem(output) { return problem }
        if !cpus.isEmpty && !(Int(cpus).map { $0 > 0 } ?? false) { return "Builder CPUs is a whole number." }
        if !memory.isEmpty && memory.range(of: "^[0-9]+[KMGTPkmgtp]?[Bb]?$", options: .regularExpression) == nil { return "Builder memory is a size like 4G." }
        if push && !output.isEmpty { return "Pushing needs the image in the image store; remove the output option." }
        return nil
    }
    /// Why this build has to run in Terminal rather than in Harbor: things only the user's shell has.
    public func terminalReason(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let secret = Self.entries(secrets).first(where: { !$0.contains(",src=") }) {
            let variable = secret.components(separatedBy: ",env=").dropFirst().first ?? String(secret.dropFirst(3))
            if environment[variable] == nil { return "Secret \(variable) comes from your shell environment, which Harbor can't see." }
        }
        if ssh && environment["SSH_AUTH_SOCK"] == nil { return "SSH forwarding needs the SSH agent from your shell (SSH_AUTH_SOCK)." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        return commandArguments()
    }
    /// The argv without Harbor's checks, for the Terminal `docker` command, where the CLI itself checks.
    public func commandArguments() -> [String] {
        var args = ["build", "--progress", progress.isEmpty ? "plain" : progress]
        for tag in Self.entries(tags) { args += ["--tag", tag] }
        if !dockerfile.isEmpty { args += ["--file", dockerfile] }
        for arg in Self.entries(buildArgs) { args += ["--build-arg", arg] }
        for label in Self.entries(labels) { args += ["--label", label] }
        for secret in Self.entries(secrets) { args += ["--secret", secret] }
        if ssh { args += ["--ssh", "default"] }
        if !target.isEmpty { args += ["--target", target] }
        if !platform.isEmpty { args += ["--platform", platform] }
        if !output.isEmpty { args += ["--output", output] }
        if !cpus.isEmpty { args += ["--cpus", cpus] }
        if !memory.isEmpty { args += ["--memory", memory] }
        if noCache { args.append("--no-cache") }
        if pull { args.append("--pull") }
        if quiet { args.append("--quiet") }
        if debug { args.append("--debug") }
        return args + [context]
    }
    /// `image push` for each tag, run after a successful build when `push` is on.
    public func pushArguments() -> [[String]] {
        guard push else { return [] }
        // image push takes auto|none|ansi|plain|color, so build's `tty` becomes `auto`.
        return Self.entries(tags).map { ["image", "push", "--progress", progress == "plain" || progress.isEmpty ? "plain" : "auto", $0] }
    }
    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    /// What the CLI builds when no file is named (`BuildFile.resolvePath`): Dockerfile, then Containerfile.
    static func defaultDockerfile(in context: String) -> String {
        ["Dockerfile", "Containerfile"].map { context + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) } ?? ""
    }
    static func dockerfileSize(_ path: String) -> Int? {
        guard !path.isEmpty, let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else { return nil }
        return size.intValue
    }
    public static func isPlatformList(_ value: String) -> Bool {
        value.isEmpty || value.split(separator: ",", omittingEmptySubsequences: false)
            .allSatisfy { $0.range(of: "^[a-z0-9]+/[a-z0-9_]+(/[a-z0-9]+)?$", options: .regularExpression) != nil }
    }
    static func secretProblem(_ secret: String) -> String? {
        let parts = secret.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts[0].hasPrefix("id="), parts[0].count > 3, !parts[0].dropFirst(3).contains("=") else { return "Secrets are written id=NAME,src=path or id=NAME,env=VAR." }
        guard parts.count == 2 else { return nil }
        if parts[1].hasPrefix("env="), parts[1].count > 4 { return nil }
        if parts[1].hasPrefix("src=") {
            let path = String(parts[1].dropFirst(4))
            return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path) ? nil : "The secret file \(path) doesn't exist."
        }
        return "Secrets are written id=NAME,src=path or id=NAME,env=VAR."
    }
    static func outputProblem(_ output: String) -> String? {
        let fields = output.split(separator: ",").map(String.init)
        guard let type = fields.first(where: { $0.hasPrefix("type=") })?.dropFirst(5), ["oci", "tar", "local"].contains(type) else {
            return "The output is type=oci, type=tar or type=local, with dest=<path>."
        }
        if type != "oci" && !fields.contains(where: { $0.hasPrefix("dest=/") }) { return "type=\(type) needs dest=<path>." }
        return nil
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
        if !subnet.isEmpty, let problem = Self.subnetProblem(subnet) { return problem }
        if BuildOptions.entries(labels).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Labels are written key=value." }
        return nil
    }
    /// What vmnet accepts, as 1.8.0 checks before creating the network (`VmnetSubnetRules`): a /30 or larger subnet
    /// whose first host address (the network address + 1, which becomes the gateway) is in 10.0.0.0/8, 172.16.0.0/12
    /// or 192.168.0.0/16.
    public static func subnetProblem(_ subnet: String) -> String? {
        let parts = subnet.split(separator: "/", omittingEmptySubsequences: false)
        let octets = parts.first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        guard parts.count == 2, octets.count == 4,
              let prefix = Int(parts[1]), parts[1].allSatisfy(\.isNumber), (0...32).contains(prefix),
              octets.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isNumber) && Int($0)! <= 255 }) else {
            return "The subnet is written in CIDR form, like 192.168.100.0/24."
        }
        guard prefix <= 30 else { return "The subnet must be /30 or larger: vmnet needs room for the gateway and containers." }
        let address = octets.reduce(UInt32(0)) { $0 << 8 | UInt32($1)! }
        let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix)
        let gateway = (address & mask) &+ 1
        let ranges: [(UInt32, UInt32)] = [(0x0A00_0000, 8), (0xAC10_0000, 12), (0xC0A8_0000, 16)]
        guard ranges.contains(where: { gateway & (~UInt32(0) << (32 - $0.1)) == $0.0 }) else {
            return "Use a private subnet: 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16."
        }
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
    /// The ext4 journal (`--opt journal=<mode>[:<size>]`), fixed when the volume is created. Since 1.8.0 volumes
    /// are journaled in `ordered` mode unless told otherwise; volumes from earlier releases have no journal.
    public enum Journal: String, CaseIterable, Sendable {
        /// No option: the CLI's default, `ordered`.
        case standard
        case ordered, writeback, journal
        /// `journal=none`.
        case off = "none"
        public var title: String {
            switch self {
            case .standard: return "Default (ordered)"
            case .ordered: return "Ordered"
            case .writeback: return "Writeback"
            case .journal: return "Journal (data and metadata)"
            case .off: return "None"
            }
        }
        public var detail: String {
            switch self {
            case .standard, .ordered: return "Journals metadata; data is written before its metadata is committed."
            case .writeback: return "Journals metadata only, without data ordering: fastest, least safe."
            case .journal: return "Journals data and metadata: safest, writes the most."
            case .off: return "No journal: the contents are not protected against an unclean shutdown of the Mac."
            }
        }
    }
    public var journal = Journal.standard
    /// Optional journal size such as 64m; the kernel picks one when empty. Ignored with `none`, which takes no size.
    public var journalSize = ""
    public var labels: [String] = []
    public init() {}
    public var problem: String? {
        if !ResourceName.isValid(name) { return "Names may only contain letters, digits, dots, hyphens and underscores." }
        if !size.isEmpty && size.range(of: "^[1-9][0-9]*[kKmMgGtTpP]?$", options: .regularExpression) == nil { return "The size is written like 512m or 10g." }
        if journal != .off && !journalSize.isEmpty && journalSize.range(of: "^[1-9][0-9]*[kKmMgGtTpP]?$", options: .regularExpression) == nil {
            return "The journal size is written like 64m."
        }
        if BuildOptions.entries(labels).contains(where: { $0.range(of: "^[^=\\s]+=", options: .regularExpression) == nil }) { return "Labels are written key=value." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw HarborError.message(problem) }
        var args = ["volume", "create"]
        if !size.isEmpty { args += ["-s", size] }
        if let option = journalOption { args += ["--opt", option] }
        for label in BuildOptions.entries(labels) { args += ["--label", label] }
        return args + [name]
    }
}

extension VolumeOptions {
    /// The `journal=` driver option, or nil for the CLI default. A size alone keeps the default mode, `ordered`.
    public var journalOption: String? {
        let size = journalSize.isEmpty ? "" : ":" + journalSize
        switch journal {
        case .standard: return size.isEmpty ? nil : "journal=ordered" + size
        case .off: return "journal=none"
        default: return "journal=" + journal.rawValue + size
        }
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
