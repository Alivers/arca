import Foundation

/// A published port; `url` is where a browser on this Mac reaches it, over HTTPS when either side is a TLS port.
public struct PortMapping: Hashable, Sendable {
    public var hostAddress: String
    public var hostPort: Int
    public var containerPort: Int
    public var transport: String
    /// How many consecutive ports this publishes (`-p 8000-8002:9000-9002` is one mapping with a count of 3).
    public var count: Int
    public init(hostAddress: String = "", hostPort: Int, containerPort: Int, transport: String = "tcp", count: Int = 1) {
        self.hostAddress = hostAddress; self.hostPort = hostPort; self.containerPort = containerPort; self.transport = transport.lowercased()
        self.count = max(1, count)
    }
    /// `8080`, or `8000-8002` for a range.
    public static func range(_ first: Int, _ count: Int) -> String { count > 1 ? "\(first)-\(first + count - 1)" : "\(first)" }
    public var label: String {
        "\(Self.range(hostPort, count)) → \(Self.range(containerPort, count))" + (transport == "tcp" ? "" : "/" + transport)
    }
    public var url: URL? {
        guard transport == "tcp" else { return nil }
        let host = ["", "0.0.0.0", "::", "[::]"].contains(hostAddress) ? "localhost" : hostAddress.contains(":") && !hostAddress.hasPrefix("[") ? "[\(hostAddress)]" : hostAddress
        let secure = [443, 8443].contains(containerPort) || [443, 8443].contains(hostPort)
        return URL(string: "\(secure ? "https" : "http")://\(host):\(hostPort)")
    }
}

/// A container as listed in the UI, parsed from Apple Container's JSON output by `NativeParser`.
public struct ContainerRow: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var image: String
    public var state: String
    public var status: String
    public var ports: String
    public var portMappings: [PortMapping]
    public var details: ContainerDetails?
    public init(id: String, name: String, image: String, state: String, status: String, ports: String, portMappings: [PortMapping] = [], details: ContainerDetails? = nil) {
        self.id = id; self.name = name; self.image = image; self.state = state; self.status = status; self.ports = ports; self.portMappings = portMappings; self.details = details
    }
    public var running: Bool { state.lowercased() == "running" }
    /// The BuildKit container `container build` starts by itself (`buildkit`), told by the role label the engine gives it.
    /// It serves builds and isn't one of the user's containers, so lists show it on a line of its own and don't count it.
    public var isBuilder: Bool { details?.labels["com.apple.container.resource.role"] == "builder" }
}
/// One `container list --label` filter (1.8.0): `key` keeps containers that carry the label, `key=value` those whose
/// value is exactly `value` (split at the first `=`, as `ContainerList.parseLabelFilter` does). Several filters must all match.
public enum ContainerLabelFilter: Equatable, Sendable {
    case presence(key: String)
    case exact(key: String, value: String)
    public init(_ spec: String) throws {
        guard let equals = spec.firstIndex(of: "=") else {
            guard !spec.isEmpty else { throw ArcaError.message("A label filter needs a key.") }
            self = .presence(key: spec); return
        }
        let key = String(spec[..<equals])
        guard !key.isEmpty else { throw ArcaError.message("“\(spec)” has no label key.") }
        self = .exact(key: key, value: String(spec[spec.index(after: equals)...]))
    }
    /// The value passed to `--label`.
    public var argument: String {
        switch self {
        case .presence(let key): return key
        case .exact(let key, let value): return key + "=" + value
        }
    }
    public func matches(_ labels: [String: String]) -> Bool {
        switch self {
        case .presence(let key): return labels[key] != nil
        case .exact(let key, let value): return labels[key] == value
        }
    }
    public static func matches(_ labels: [String: String], all filters: [ContainerLabelFilter]) -> Bool {
        filters.allSatisfy { $0.matches(labels) }
    }
    /// Label filters typed in the `⌘K` bar as `label:<filter>`, `-l <filter>`, `--label <filter>` or `--label=<filter>`,
    /// with an optional leading `container list`/`ls`. Nil unless the whole query is label filters.
    public static func query(_ text: String) -> [ContainerLabelFilter]? {
        guard var tokens = try? ArgumentTokenizer.split(text), !tokens.isEmpty else { return nil }
        if tokens.first?.lowercased() == "container" { tokens.removeFirst() }
        if let verb = tokens.first?.lowercased(), verb == "list" || verb == "ls" { tokens.removeFirst() }
        var specs: [String] = [], index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token.lowercased().hasPrefix("label:") { specs.append(String(token.dropFirst("label:".count))) }
            else if token.hasPrefix("--label=") { specs.append(String(token.dropFirst("--label=".count))) }
            else if token == "-l" || token == "--label", index + 1 < tokens.count { specs.append(tokens[index + 1]); index += 1 }
            else if token == "-a" || token == "--all" { }
            else { return nil }
            index += 1
        }
        guard !specs.isEmpty, let filters = try? specs.map(ContainerLabelFilter.init) else { return nil }
        return filters
    }
    /// `container list --all --label …`, the CLI command the filters stand for.
    public static func listArguments(_ filters: [ContainerLabelFilter]) -> [String] {
        ["list", "--all"] + filters.flatMap { ["--label", $0.argument] }
    }
}
public struct ImageRow: Identifiable, Hashable, Sendable {
    /// The full reference as the CLI printed it; commands use this, never the split parts.
    public var reference: String
    public var repository: String
    public var tag: String
    public var digest: String
    public var size: String
    /// Raw byte size summed across non-attestation variants from `image list --format json`, or nil when unknown.
    public var sizeBytes: Int64?
    public var created: Date?
    /// Per-platform content in the store (attestation manifests left out), from `image list --format json`.
    public var variants: [ImageVariant] = []
    public var id: String { reference }
    /// True when the image reference carries no tag (dangling / digest-only).
    public var isDangling: Bool {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "<none>" || reference.hasPrefix("sha256:")
    }
    public init(reference: String, repository: String, tag: String, digest: String, size: String, sizeBytes: Int64? = nil, created: Date? = nil,
                variants: [ImageVariant] = []) {
        self.reference = reference; self.repository = repository; self.tag = tag; self.digest = digest
        self.size = size; self.sizeBytes = sizeBytes; self.created = created; self.variants = variants
    }
}
/// One platform of an image whose manifest and config are in the store. `image list` only reports platforms it can
/// read, so an image pulled for one platform has one variant even when its index lists many.
public struct ImageVariant: Hashable, Sendable {
    /// `os/arch` or `os/arch/variant`, as `--platform` takes it.
    public var platform: String
    /// The platform manifest's digest (also the name of its unpacked snapshot directory, without `sha256:`).
    public var digest: String
    /// Manifest, config and compressed layer bytes.
    public var size: Int64
    public init(platform: String, digest: String, size: Int64) { self.platform = platform; self.digest = digest; self.size = size }

    /// Whether this variant is what `--platform platform` selects: same OS and architecture, and the same variant when
    /// `platform` names one (arm64 without a variant is v8).
    public func matches(_ platform: String) -> Bool {
        let want = Self.parts(platform), have = Self.parts(self.platform)
        guard want.os == have.os, want.arch == have.arch else { return false }
        guard let wanted = want.variant else { return true }
        return wanted == have.variant
    }

    static func parts(_ text: String) -> (os: String, arch: String, variant: String?) {
        let pieces = text.lowercased().split(separator: "/").map(String.init)
        let os = pieces.first ?? ""
        var arch = pieces.count > 1 ? pieces[1] : ""
        var variant = pieces.count > 2 ? pieces[2] : nil
        if arch == "aarch64" { arch = "arm64" }
        if arch == "x86_64" || arch == "x86-64" { arch = "amd64" }
        if arch == "arm64" && variant == nil { variant = "v8" }
        return (os, arch, variant)
    }
}
/// Image references as typed by users and printed by the CLI.
public enum ImageReference {
    /// One plausible argument: not empty, not an option, no whitespace.
    public static func isValid(_ text: String) -> Bool { !text.isEmpty && !text.hasPrefix("-") && !text.contains(where: \.isWhitespace) }
    /// A name to give an image (tag, commit): a valid reference that does not end in a separator and has no digest.
    public static func isNewName(_ text: String) -> Bool { isValid(text) && !text.hasSuffix(":") && !text.hasSuffix("/") && !text.contains("@") }
    /// Repository and tag, keeping registry ports (`localhost:5000/app`) and digests (`app@sha256:…`) out of the tag.
    /// Whether two references name the same image, however much of `docker.io/library/…:latest` each spells out.
    public static func sameImage(_ a: String, _ b: String) -> Bool { canonical(a) == canonical(b) }
    public static func canonical(_ reference: String) -> String {
        var name = reference
        for prefix in ["docker.io/library/", "index.docker.io/library/", "docker.io/", "index.docker.io/"] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count)); break
        }
        let (repository, tag) = split(name)
        return name.contains("@") ? name : repository + ":" + tag
    }
    public static func split(_ reference: String) -> (repository: String, tag: String) {
        let name = reference.firstIndex(of: "@").map { String(reference[..<$0]) } ?? reference
        let lastSlash = name.lastIndex(of: "/") ?? name.startIndex
        if let colon = name.lastIndex(of: ":"), colon > lastSlash { return (String(name[..<colon]), String(name[name.index(after: colon)...])) }
        return (name, name == reference ? "latest" : "<none>")
    }
    public struct DisplayParts: Equatable, Sendable {
        public var name: String
        public var badge: String
        public var isDigestBadge: Bool
        public var registry: String?
    }
    public static func shortDigest(_ digest: String) -> String {
        let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = trimmed[...colon]
            let hash = trimmed[trimmed.index(after: colon)...]
            return String(prefix) + String(hash.prefix(12))
        }
        return String(trimmed.prefix(19))
    }
    /// Formats an image reference for compact UI display while retaining registry provenance and digest badge fallback.
    public static func displayParts(_ reference: String, digest: String) -> DisplayParts {
        let (repo, tag) = split(reference)
        var name = repo
        var registry: String?
        if name.hasPrefix("docker.io/library/") {
            name = String(name.dropFirst("docker.io/library/".count))
            registry = "docker.io"
        } else if name.hasPrefix("index.docker.io/library/") {
            name = String(name.dropFirst("index.docker.io/library/".count))
            registry = "docker.io"
        } else if name.hasPrefix("docker.io/") {
            name = String(name.dropFirst("docker.io/".count))
            registry = "docker.io"
        } else if name.hasPrefix("index.docker.io/") {
            name = String(name.dropFirst("index.docker.io/".count))
            registry = "docker.io"
        }
        if !tag.isEmpty && tag != "<none>" {
            return DisplayParts(name: name, badge: tag, isDigestBadge: false, registry: registry)
        }
        let rawDigest: String = {
            let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            if let at = reference.firstIndex(of: "@") {
                return String(reference[reference.index(after: at)...])
            }
            return ""
        }()
        return DisplayParts(name: name, badge: shortDigest(rawDigest), isDigestBadge: true, registry: registry)
    }
}
/// The Run Container form. List fields hold one entry each; blank entries are ignored.
public struct RunOptions: Equatable, Sendable {
    public var image: String
    public var name = ""
    public var ports: [String] = []
    public var environment: [String] = []
    public var volumes: [String] = []
    public var cpus = 2
    public var memory = "1g"
    /// Empty means the CLI default network.
    public var network = ""
    public var removeWhenStopped = false
    /// Empty means the CLI default (the Mac's own architecture); `amd64` runs through Rosetta.
    public var architecture = ""
    public var workingDirectory = ""
    public var entrypoint = ""
    public var user = ""
    public var labels: [String] = []
    /// Extra DNS names on the network; they need a network, so they attach to `default` when none is chosen.
    public var aliases: [String] = []
    public var useInit = false
    public var readOnly = false
    public var extraOptions = ""
    public var command = ""
    public init(image: String = "") { self.image = image }
    /// The most aliases the CLI accepts per network.
    public static let maxAliases = 32
    public static let architectures = ["", "arm64", "amd64"]
    /// The first thing that keeps the form from running, phrased for the user; nil when it is ready.
    public var problem: String? {
        if !ImageReference.isValid(trimmedImage) { return "Enter an image, for example nginx:alpine." }
        if !name.isEmpty && !ResourceName.isValid(name) { return "Names may only contain letters, digits, dots, hyphens and underscores." }
        if let port = Self.entries(ports).first(where: { !Self.isPortMapping($0) }) { return "“\(port)” is not a port mapping like 8080:80 or 127.0.0.1:8080:80." }
        if Self.entries(environment).contains(where: { !matches($0, "^[^=\\s]+=") }) { return "Environment variables are written KEY=value." }
        if Self.entries(volumes).contains(where: { !$0.contains(":") }) { return "Volumes are written /host/path:/container/path or name:/path." }
        if !matches(memory, "^[1-9][0-9]*[kKmMgG]?$") { return "Memory is written like 512m or 2g." }
        if !network.isEmpty && !ResourceName.isValid(network) { return "Choose a network from the list, or leave it on Default." }
        if !Self.architectures.contains(architecture) { return "Architecture is arm64 or amd64." }
        if !workingDirectory.isEmpty && (!workingDirectory.hasPrefix("/") || workingDirectory.contains(where: \.isNewline)) { return "The working directory is an absolute path inside the container, like /app." }
        if !entrypoint.isEmpty && (entrypoint.hasPrefix("-") || entrypoint.contains(where: \.isNewline)) { return "The entrypoint is a program path, like /bin/sh." }
        if !user.isEmpty && !matches(user, "^[A-Za-z0-9_][A-Za-z0-9_.-]*(:[A-Za-z0-9_][A-Za-z0-9_.-]*)?$") { return "The user is written name, uid or uid:gid." }
        if Self.entries(labels).contains(where: { !matches($0, "^[^=\\s]+=") }) { return "Labels are written key=value." }
        if let alias = Self.entries(aliases).first(where: { !Self.isAlias($0) }) {
            return alias.contains("*") ? "Write “\(alias)” with a leading dot instead of *, like .example.test." : "“\(alias)” is not a DNS name like api.test or .gateway.test."
        }
        if Self.entries(aliases).count > Self.maxAliases { return "A container can have at most \(Self.maxAliases) aliases per network." }
        if (try? ArgumentTokenizer.split(extraOptions)) == nil || (try? ArgumentTokenizer.split(command)) == nil { return "A quote in the extra arguments or command is not closed." }
        return nil
    }
    public func arguments() throws -> [String] {
        if let problem { throw ArcaError.message(problem) }
        var args = ["run", "--detach", "--cpus", String(cpus), "--memory", memory]
        if !name.isEmpty { args += ["--name", name] }
        if removeWhenStopped { args.append("--rm") }
        let aliases = Self.entries(aliases)
        if !network.isEmpty || !aliases.isEmpty {
            args += ["--network", (network.isEmpty ? "default" : network) + aliases.map { ",alias=" + $0 }.joined()]
        }
        if !architecture.isEmpty { args += ["--arch", architecture] }
        if !workingDirectory.isEmpty { args += ["--workdir", workingDirectory] }
        if !entrypoint.isEmpty { args += ["--entrypoint", entrypoint] }
        if !user.isEmpty { args += ["--user", user] }
        if useInit { args.append("--init") }
        if readOnly { args.append("--read-only") }
        for port in Self.entries(ports) { args += ["--publish", port] }
        for env in Self.entries(environment) { args += ["--env", env] }
        for volume in Self.entries(volumes) { args += ["--volume", volume] }
        for label in Self.entries(labels) { args += ["--label", label] }
        return args + (try ArgumentTokenizer.split(extraOptions)) + [trimmedImage] + (try ArgumentTokenizer.split(command))
    }
    /// `[address:]host:container[/tcp|udp]`, where both ports may be ranges of the same length (`8000-8002:9000-9002`),
    /// as 1.8.0's `--publish` reads it.
    public static func isPortMapping(_ text: String) -> Bool {
        guard text.range(of: "^(\\S+:)?[0-9]{1,5}(-[0-9]{1,5})?:[0-9]{1,5}(-[0-9]{1,5})?(/(tcp|udp))?$", options: .regularExpression) != nil else { return false }
        let ports = text.split(separator: "/")[0].split(separator: ":").suffix(2).compactMap { side -> Int? in
            let ends = side.split(separator: "-").compactMap { UInt16($0) }
            guard let first = ends.first, let last = ends.last, ends.count == side.split(separator: "-").count, first >= 1, first <= last else { return nil }
            return Int(last - first)
        }
        return ports.count == 2 && ports[0] == ports[1]
    }
    private var trimmedImage: String { image.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// An exact DNS name or, with a leading dot, a whole subtree. No commas, which would end the `--network` property.
    /// Labels follow the CLI's `DNSName`: they start and end with a letter or digit, `-` and `_` only inside, 63 at most.
    static func isAlias(_ text: String) -> Bool {
        let label = "[A-Za-z0-9]([A-Za-z0-9_-]{0,61}[A-Za-z0-9])?"
        return text.range(of: "^\\.?\(label)(\\.\(label))*\\.?$", options: .regularExpression) != nil
    }
    // Values are passed literally, so only surrounding whitespace is dropped (inner spaces in KEY=value survive).
    private static func entries(_ values: [String]) -> [String] { values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    private func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
}

/// A column-aligned CLI table (`NAME    STATE    SUBNET`), split at the header's column starts.
public struct TextTable: Equatable, Sendable {
    public var columns: [String]
    public var rows: [[String]]
    /// nil when the text is not an aligned table with an upper-case header; callers then show it verbatim.
    public static func parse(_ text: String) -> TextTable? {
        let lines = text.split(whereSeparator: \.isNewline).map { Array($0) }.filter { !$0.allSatisfy(\.isWhitespace) }
        guard let header = lines.first, String(header) == String(header).uppercased(), header.contains(where: \.isLetter) else { return nil }
        // A column starts at the first character, and wherever text follows two or more spaces.
        let starts = header.indices.filter { i in header[i] != " " && (i == 0 || (i >= 2 && header[i - 1] == " " && header[i - 2] == " ")) }
        func cells(_ line: [Character]) -> [String]? {
            var result: [String] = []
            for (k, start) in starts.enumerated() {
                if k > 0, start < line.count, line[start - 1] != " " { return nil }
                let end = min(k + 1 < starts.count ? starts[k + 1] : line.count, line.count)
                result.append(start < end ? String(line[start..<end]).trimmingCharacters(in: .whitespaces) : "")
            }
            return result
        }
        guard let columns = cells(header) else { return nil }
        var rows: [[String]] = []
        for line in lines.dropFirst() { guard let row = cells(line) else { return nil }; rows.append(row) }
        return TextTable(columns: columns, rows: rows)
    }
}

public enum JSONText {
    /// Indented, key-sorted JSON for reading; the input unchanged when it is not JSON.
    public static func pretty(_ text: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return text }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What `container list --format json` says about a native container beyond its row.
public struct ContainerDetails: Hashable, Sendable {
    public struct Mount: Hashable, Sendable {
        /// `bind`, `volume`, `tmpfs` or another filesystem type the CLI reports.
        public var kind: String
        /// Host path for a bind mount, volume name for a named volume.
        public var source: String
        public var destination: String
        public var readOnly: Bool
        public init(kind: String, source: String, destination: String, readOnly: Bool) { self.kind = kind; self.source = source; self.destination = destination; self.readOnly = readOnly }
    }
    public struct Network: Hashable, Sendable {
        public var name: String
        public var address: String
        public var ipv6Address: String
        public var gateway: String
        public var macAddress: String
        public var hostname: String
        public var mtu: Int?
        /// Additional DNS names (`--network name,alias=…`): exact names, or `.domain` for every name below it.
        public var aliases: [String]
        public init(name: String, address: String = "", ipv6Address: String = "", gateway: String = "",
                    macAddress: String = "", hostname: String = "", mtu: Int? = nil, aliases: [String] = []) {
            self.name = name; self.address = address; self.ipv6Address = ipv6Address; self.gateway = gateway
            self.macAddress = macAddress; self.hostname = hostname; self.mtu = mtu; self.aliases = aliases
        }
    }
    public var created: Date?
    public var started: Date?
    public var command: [String] = []
    public var workingDirectory = ""
    public var user = ""
    public var environment: [String] = []
    public var mounts: [Mount] = []
    public var networks: [Network] = []
    public var labels: [String: String] = [:]
    public var platform = ""
    public var cpus: Int? = nil
    public var memoryLimitBytes: UInt64? = nil
    /// The digest of the image the container was created from (its index digest, as `image list` shows it), so a
    /// tag that has since moved to another image can be noticed.
    public var imageDigest = ""
    /// The signal `container stop` sends instead of SIGTERM (the image's `STOPSIGNAL`), empty for the default.
    public var stopSignal = ""
    public init() {}
}

/// One `container stats --format json` row. `cpuUtilization` is a fraction of one core (`1.0` = 100%).
public struct ContainerStats: Decodable, Hashable, Sendable {
    public var id: String
    public var memoryUsageBytes: UInt64?
    public var memoryLimitBytes: UInt64?
    public var cpuUsageUsec: UInt64?
    /// Fraction of one core (`1.0` = 100%, `2.5` = 250%).
    public var cpuUtilization: Double?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var blockReadBytes: UInt64?
    public var blockWriteBytes: UInt64?
    public var numProcesses: UInt64?
    /// CPU percentage reported by the CLI, where 100% is one fully busy core.
    public var cpuPercent: Double? { cpuUtilization.map { $0 * 100 } }
}

/// One cluster from `container cluster list --format json`: the stored configuration (what it was created with)
/// and its status, derived by the `container-core-clusters` helper from its node containers.
public struct ClusterRecord: Identifiable, Equatable, Sendable {
    public enum State: String, Sendable { case running, degraded, stopped }
    public struct Node: Identifiable, Equatable, Sendable {
        public var name: String
        public var roles: [String]
        /// The node container's runtime status (`running`, `stopped`, `stopping` or `unknown`).
        public var state: String
        public var addresses: [String]
        public var ports: [String]
        public init(name: String, roles: [String], state: String, addresses: [String] = [], ports: [String] = []) {
            self.name = name; self.roles = roles; self.state = state; self.addresses = addresses; self.ports = ports
        }
        public var id: String { name }
        public var isControlPlane: Bool { roles.contains("control-plane") }
        public var running: Bool { state == "running" }
        public var roleText: String { roles.joined(separator: ",") }
    }
    public var name: String
    public var kubernetesVersion: String
    /// The CNI manifest given at creation, `NONE`, or nil for the bundled kindnet.
    public var cni: String?
    public var sharedImageStore: Bool
    /// `--rm`: node containers are removed when they stop, but the record stays until `cluster delete`.
    public var removeWhenStopped: Bool
    public var created: Date?
    public var labels: [String: String]
    public var state: State
    /// In configuration order: the control plane first, then `<name>-worker-<n>`.
    public var nodes: [Node]
    public init(name: String, kubernetesVersion: String, cni: String? = nil, sharedImageStore: Bool = false,
                removeWhenStopped: Bool = false, created: Date? = nil, labels: [String: String] = [:],
                state: State, nodes: [Node]) {
        self.name = name; self.kubernetesVersion = kubernetesVersion; self.cni = cni
        self.sharedImageStore = sharedImageStore; self.removeWhenStopped = removeWhenStopped
        self.created = created; self.labels = labels; self.state = state; self.nodes = nodes
    }
    public var id: String { name }
    public var controlPlane: Node? { nodes.first(where: \.isControlPlane) }
    public var runningNodes: Int { nodes.filter(\.running).count }
    /// As the CLI's table writes it: `degraded (1 of 2 up)`.
    public var stateText: String {
        state == .degraded ? "degraded (\(runningNodes) of \(nodes.count) up)" : state.rawValue
    }
    /// Compact label for a node inside its cluster's card: workers drop the repeated `<cluster>-` prefix (`worker-1`),
    /// while the control plane keeps the cluster name.
    public static func shortNodeName(_ nodeName: String, in clusterName: String) -> String {
        let prefix = clusterName + "-"
        return nodeName.count > prefix.count && nodeName.hasPrefix(prefix)
            ? String(nodeName.dropFirst(prefix.count))
            : nodeName
    }
}

extension NativeParser {
    /// `cluster list --format json`. Clusters created before 1.7 have no stored record and are not listed.
    public static func clusters(_ text: String) throws -> [ClusterRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Apple Container returned unrecognized cluster JSON. Check the container CLI version in Engine.")
        }
        return try rows.map { row in
            guard let config = row["configuration"] as? [String: Any], let name = config["name"] as? String,
                  let configured = config["nodes"] as? [[String: Any]] else {
                throw ArcaError.message("Cluster JSON is missing configuration.name / nodes; check the raw CLI output.")
            }
            guard let status = row["status"] as? [String: Any], let stateText = status["state"] as? String,
                  let state = ClusterRecord.State(rawValue: stateText) else {
                throw ArcaError.message("Cluster JSON is missing status.state.")
            }
            let live = Dictionary((status["nodes"] as? [[String: Any]] ?? []).compactMap { node in
                (node["name"] as? String).map { ($0, node) }
            }, uniquingKeysWith: { a, _ in a })
            let nodes = configured.compactMap { node -> ClusterRecord.Node? in
                guard let nodeName = node["name"] as? String else { return nil }
                let runtime = live[nodeName]
                return ClusterRecord.Node(name: nodeName, roles: node["roles"] as? [String] ?? [],
                                          state: runtime?["status"] as? String ?? "stopped",
                                          addresses: runtime?["addresses"] as? [String] ?? [],
                                          ports: runtime?["ports"] as? [String] ?? [])
            }
            return ClusterRecord(name: name, kubernetesVersion: config["kubernetesVersion"] as? String ?? "",
                                 cni: config["cni"] as? String, sharedImageStore: config["sharedImageStore"] as? Bool ?? false,
                                 removeWhenStopped: config["remove"] as? Bool ?? false, created: date(config["creationDate"]),
                                 labels: config["labels"] as? [String: String] ?? [:], state: state, nodes: nodes)
        }
    }
}
