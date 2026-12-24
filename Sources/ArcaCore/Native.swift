import Foundation

/// Parses JSON output from Apple's official `container` CLI.
public enum NativeParser {
    private static func objects(_ text: String) throws -> [[String: Any]] {
        guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Apple Container returned unrecognized JSON. Check the container CLI version in Engine.")
        }
        return value
    }
    public static func containers(_ text: String) throws -> [ContainerRow] {
        try objects(text).map { row in
            guard let config = row["configuration"] as? [String: Any], let id = config["id"] as? String,
                  let image = config["image"] as? [String: Any], let reference = image["reference"] as? String else {
                throw ArcaError.message("Container JSON is missing configuration.id / image.reference; check the raw CLI output.")
            }
            guard let status = row["status"] as? [String: Any], let state = status["state"] as? String else {
                throw ArcaError.message("Container JSON is missing status.state.")
            }
            let networks = status["networks"] as? [[String: Any]] ?? []
            // The CLI prints the address with its prefix length (192.168.64.3/24); the row shows the address.
            let addresses = networks.compactMap { $0["ipv4Address"] as? String }.map(Self.address).joined(separator: ", ")
            let resources = config["resources"] as? [String: Any] ?? [:]
            let cpus = (resources["cpus"] as? NSNumber)?.stringValue ?? "?"
            let memory = (resources["memoryInBytes"] as? NSNumber)?.int64Value ?? 0
            let mappings = (config["publishedPorts"] as? [[String: Any]] ?? []).compactMap { port -> PortMapping? in
                guard let host = (port["hostPort"] as? NSNumber)?.intValue, let target = (port["containerPort"] as? NSNumber)?.intValue else { return nil }
                return PortMapping(hostAddress: port["hostAddress"] as? String ?? "", hostPort: host, containerPort: target, transport: port["proto"] as? String ?? "tcp",
                                   count: (port["count"] as? NSNumber)?.intValue ?? 1)
            }
            let summary = "\(cpus) CPU · \(ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory))" + (addresses.isEmpty ? "" : " · " + addresses)
            return ContainerRow(id: id, name: id, image: reference, state: state, status: summary, ports: mappings.map(\.label).joined(separator: ", "),
                                portMappings: mappings, details: details(config, status: status, runtimeNetworks: networks))
        }
    }
    private static func details(_ config: [String: Any], status: [String: Any], runtimeNetworks: [[String: Any]]) -> ContainerDetails {
        var d = ContainerDetails()
        d.created = date(config["creationDate"])
        d.started = date(status["startedDate"])
        d.stopSignal = config["stopSignal"] as? String ?? ""
        let process = config["initProcess"] as? [String: Any] ?? [:]
        d.command = ([process["executable"] as? String].compactMap { $0 } + (process["arguments"] as? [String] ?? [])).filter { !$0.isEmpty }
        d.workingDirectory = process["workingDirectory"] as? String ?? ""
        d.environment = process["environment"] as? [String] ?? []
        // `user` is an enum: {"id":{"uid":0,"gid":0}} or {"raw":{"userString":"nginx"}}.
        if let user = process["user"] as? [String: Any] {
            if let raw = user["raw"] as? [String: Any], let name = raw["userString"] as? String { d.user = name }
            else if let ids = user["id"] as? [String: Any], let uid = ids["uid"] as? NSNumber { d.user = uid.stringValue + ((ids["gid"] as? NSNumber).map { ":" + $0.stringValue } ?? "") }
        }
        // The mount type is an enum too: {"virtiofs":{}}, {"tmpfs":{}}, {"volume":{"name":…}} or {"block":{…}}.
        d.mounts = (config["mounts"] as? [[String: Any]] ?? []).compactMap { mount in
            guard let destination = mount["destination"] as? String else { return nil }
            let type = mount["type"] as? [String: Any] ?? [:]
            let options = mount["options"] as? [String] ?? []
            var kind = type.keys.sorted().first ?? ""
            var source = mount["source"] as? String ?? ""
            if kind == "virtiofs" { kind = "bind" }
            if kind == "volume", let name = (type["volume"] as? [String: Any])?["name"] as? String { source = name }
            return ContainerDetails.Mount(kind: kind, source: source, destination: destination, readOnly: options.contains("ro"))
        }
        // Configured networks are known even while stopped; the running ones add their addresses.
        let live = Dictionary(runtimeNetworks.compactMap { n in (n["network"] as? String).map { ($0, n) } }, uniquingKeysWith: { a, _ in a })
        var names = (config["networks"] as? [[String: Any]] ?? []).compactMap { $0["network"] as? String }
        names += live.keys.filter { !names.contains($0) }.sorted()
        d.networks = names.map { name in
            let n = live[name]
            let configured = (config["networks"] as? [[String: Any]])?.first { $0["network"] as? String == name }
            let options = configured?["options"] as? [String: Any]
            let hostname = (n?["hostname"] as? String) ?? (options?["hostname"] as? String) ?? ""
            let ipv6 = (n?["ipv6Address"] as? String).map(address) ?? ""
            let mac = (n?["macAddress"] as? String) ?? (options?["macAddress"] as? String) ?? ""
            let mtu = (n?["mtu"] as? NSNumber)?.intValue ?? (options?["mtu"] as? NSNumber)?.intValue
            return ContainerDetails.Network(name: name, address: (n?["ipv4Address"] as? String).map(address) ?? "",
                                            ipv6Address: ipv6, gateway: n?["ipv4Gateway"] as? String ?? "",
                                            macAddress: mac, hostname: hostname, mtu: mtu,
                                            aliases: options?["aliases"] as? [String] ?? [])
        }
        d.labels = config["labels"] as? [String: String] ?? [:]
        if let platform = config["platform"] as? [String: Any], let os = platform["os"] as? String, let arch = platform["architecture"] as? String {
            d.platform = os + "/" + arch
        }
        let resources = config["resources"] as? [String: Any] ?? [:]
        if let cpus = (resources["cpus"] as? NSNumber)?.intValue, cpus > 0 { d.cpus = cpus }
        if let mem = (resources["memoryInBytes"] as? NSNumber)?.uint64Value, mem > 0 { d.memoryLimitBytes = mem }
        if let image = config["image"] as? [String: Any], let descriptor = image["descriptor"] as? [String: Any] {
            d.imageDigest = descriptor["digest"] as? String ?? ""
        }
        return d
    }
    /// An address without its prefix length.
    static func address(_ cidr: String) -> String { cidr.split(separator: "/").first.map(String.init) ?? cidr }
    /// Parses ISO 8601 timestamps from CLI JSON.
    public static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return wholeSeconds.date(from: text) ?? fractionalSeconds.date(from: text)
    }
    // Shared, because creating a formatter costs far more than parsing with one and every refresh parses each row's dates.
    private static let wholeSeconds = isoFormatter([.withInternetDateTime])
    private static let fractionalSeconds = isoFormatter([.withInternetDateTime, .withFractionalSeconds])
    private static func isoFormatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }
    public static func images(_ text: String) throws -> [ImageRow] {
        try objects(text).map { row in
            let config = row["configuration"] as? [String: Any] ?? row
            guard let reference = (config["name"] ?? config["reference"]) as? String else {
                throw ArcaError.message("Image JSON is missing a name. Check the raw CLI output.")
            }
            let descriptor = config["descriptor"] as? [String: Any] ?? [:]
            let digest = descriptor["digest"] as? String ?? reference
            // Attestation manifests appear as unknown/unknown variants; they are not part of the image's size.
            let variants = (row["variants"] as? [[String: Any]] ?? []).filter { (($0["platform"] as? [String: Any])?["os"] as? String) != "unknown" }
            let size = variants.reduce(Int64(0)) { $0 + (($1["size"] as? NSNumber)?.int64Value ?? 0) }
            let platforms: [ImageVariant] = variants.compactMap { variant in
                guard let platform = variant["platform"] as? [String: Any], let os = platform["os"] as? String,
                      let arch = platform["architecture"] as? String else { return nil }
                let name = [os, arch, platform["variant"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "/")
                return ImageVariant(platform: name, digest: variant["digest"] as? String ?? "",
                                    size: (variant["size"] as? NSNumber)?.int64Value ?? 0)
            }
            let (repository, tag) = ImageReference.split(reference)
            // The CLI reports the Unix epoch when no variant records a creation time.
            let created = date(config["creationDate"]).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            return ImageRow(reference: reference, repository: repository, tag: tag, digest: digest,
                            size: size > 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : "—",
                            sizeBytes: size > 0 ? size : nil, created: created, variants: platforms)
        }
    }
    /// `image list --format json`. Since 1.8.0 the CLI leaves out images it cannot read, logs a
    /// `skipping unreadable image: [...]` warning on stderr for each, and still exits 0; `skipped` says how many.
    /// A nonzero exit is a real failure.
    public static func imageListing(output: String, errorOutput: String, status: Int32) throws -> (rows: [ImageRow], skipped: String?) {
        guard status == 0 else {
            let message = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ArcaError.message(message.isEmpty ? "Command failed with exit code \(status)" : message)
        }
        let rows = try images(output)
        let skipped = errorOutput.components(separatedBy: "\n").filter { $0.contains("skipping unreadable image") }.count
        guard skipped > 0 else { return (rows, nil) }
        return (rows, skipped == 1 ? "1 image could not be read and is not listed." : "\(skipped) images could not be read and are not listed.")
    }
    /// `container stats --format json` rows, including `cpuUtilization` as a fraction of one core.
    public static func stats(_ text: String) throws -> [ContainerStats] {
        try JSONDecoder().decode([ContainerStats].self, from: Data(text.utf8))
    }
}

/// Shell-like argument splitting only: no evaluation, expansion, redirects, or pipelines.
public enum ArgumentTokenizer {
    public static func split(_ text: String) throws -> [String] {
        var tokens: [String] = [], current = "", quote: Character?, escape = false, active = false
        for c in text {
            if escape {
                // As in POSIX shells, inside double quotes a backslash only escapes \ " $ and `.
                if quote == "\"" && !"\\\"$`".contains(c) { current.append("\\") }
                current.append(c); escape = false; active = true; continue
            }
            if c == "\\", quote != "'" { escape = true; active = true; continue }
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
                active = true; continue
            }
            if c == "'" || c == "\"" { quote = c; active = true; continue }
            if c.isWhitespace { if active { tokens.append(current); current = ""; active = false }; continue }
            current.append(c); active = true
        }
        guard quote == nil, !escape else { throw ArcaError.message("Unclosed quote or escape in arguments.") }
        if active { tokens.append(current) }
        return tokens
    }
}

public enum NativeHelp {
    /// Commands the CLI hands to a plugin executable, which prints its own name rather than the dispatcher's:
    /// `USAGE: builder start`, `USAGE: build ...`, `USAGE: cluster create ...`. Plugins only load while the engine runs.
    public static let plugins: Set<String> = ["build", "builder", "cluster"]
    public static func matches(_ text: String, path: [String]) -> Bool {
        if path.isEmpty { return text.contains("USAGE: container") }
        let command = path.joined(separator: " ")
        return text.contains("USAGE: container " + command) || (plugins.contains(path[0]) && text.contains("USAGE: " + command))
    }
}

public struct NativeOperation: Identifiable, Hashable, Sendable {
    public let group: String
    public let title: String
    public let path: [String]
    public let example: String
    /// Interactive: always handed to Terminal.
    public let terminal: Bool
    /// Stops services or deletes resources: asks for confirmation first.
    public let destructive: Bool
    /// Runs with sudo in Terminal, where macOS asks for the password; the app never sees it.
    public let admin: Bool
    public var id: String { path.joined(separator: " ") }
    public init(_ group: String, _ title: String, _ path: String, _ example: String = "", terminal: Bool = false, destructive: Bool = false, admin: Bool = false) {
        self.group = group; self.title = title; self.path = path.split(separator: " ").map(String.init)
        self.example = example; self.terminal = terminal; self.destructive = destructive; self.admin = admin
    }
    /// Catalog groups in display order.
    public static let groups: [String] = { var seen = Set<String>(); return all.map(\.group).filter { seen.insert($0).inserted } }()
    public static func operations(in group: String) -> [NativeOperation] { all.filter { $0.group == group } }
    public static func named(_ id: String) -> NativeOperation? { all.first { $0.id == id } }
    /// The example arguments aimed at a listed resource: every catalog example ends with the resource's name.
    public func example(naming resource: String) -> String {
        (example.split(separator: " ").dropLast().map(String.init) + [Command.quote(resource)]).joined(separator: " ")
    }
    public static let all: [NativeOperation] = [
        .init("Containers", "Run container", "run", "--detach --name web -p 127.0.0.1:8080:80 nginx:alpine"),
        .init("Containers", "Create without starting", "create", "--name web nginx:alpine"),
        .init("Containers", "Start", "start", "web"), .init("Containers", "Stop", "stop", "web"),
        .init("Containers", "Send signal", "kill", "web", destructive: true),
        .init("Containers", "Delete", "delete", "web", destructive: true),
        .init("Containers", "List", "list", "--all --label env=prod --format json"),
        .init("Containers", "Exec", "exec", "--interactive --tty web /bin/sh", terminal: true),
        .init("Containers", "Export filesystem", "export", "-o /tmp/web.tar web"),
        .init("Containers", "Commit to image", "commit", "web local/web:snapshot"),
        .init("Containers", "Reclaim filesystem space", "clean", "web"),
        .init("Containers", "Logs", "logs", "-n 300 web"),
        .init("Containers", "Inspect", "inspect", "web"),
        .init("Containers", "Stats", "stats", "--no-stream --format json"),
        .init("Containers", "Copy files", "copy", "./file.txt web:/tmp/file.txt"),
        .init("Containers", "Prune stopped containers", "prune", destructive: true),
        .init("Images", "List", "image list", "--format json"),
        .init("Images", "Pull", "image pull", "nginx:alpine"),
        .init("Images", "Push", "image push", "registry.example.com/team/app:latest"),
        .init("Images", "Save archive", "image save", "-o /tmp/images.tar nginx:alpine"),
        .init("Images", "Load archive", "image load", "-i /tmp/images.tar"),
        .init("Images", "Tag", "image tag", "nginx:alpine local/web:dev"),
        .init("Images", "Delete", "image delete", "local/web:dev", destructive: true),
        .init("Images", "Prune unused images", "image prune", destructive: true),
        .init("Images", "Inspect", "image inspect", "nginx:alpine"),
        .init("Build", "Build image", "build", "--tag local/app:dev ."),
        .init("Build", "Start builder", "builder start"), .init("Build", "Builder status", "builder status"),
        .init("Build", "Stop builder", "builder stop"), .init("Build", "Delete builder", "builder delete", destructive: true),
        .init("Networks", "Create network", "network create", "dev-net"),
        .init("Networks", "Delete network", "network delete", "dev-net", destructive: true),
        .init("Networks", "Prune networks", "network prune", destructive: true),
        .init("Networks", "List networks", "network list", "--format json"), .init("Networks", "Inspect network", "network inspect", "default"),
        .init("Volumes", "Create volume", "volume create", "app-data"), .init("Volumes", "Delete volume", "volume delete", "app-data", destructive: true),
        .init("Volumes", "Prune volumes", "volume prune", destructive: true), .init("Volumes", "List volumes", "volume list", "--format json"), .init("Volumes", "Inspect volume", "volume inspect", "app-data"),
        .init("Registries", "Log in", "registry login", "docker.io", terminal: true), .init("Registries", "Log out", "registry logout", "docker.io"), .init("Registries", "List logins", "registry list"),
        .init("Linux Machines", "Create machine", "machine create", "--name dev --home-mount none ubuntu:24.04"),
        .init("Linux Machines", "Run / log in", "machine run", "--name dev", terminal: true),
        .init("Linux Machines", "List machines", "machine list"), .init("Linux Machines", "Inspect machine", "machine inspect", "dev"),
        .init("Linux Machines", "Change settings", "machine set", "--name dev cpus=4 memory=4G"),
        .init("Linux Machines", "Set default machine", "machine set-default", "dev"),
        .init("Linux Machines", "Machine logs", "machine logs", "-n 300 dev"), .init("Linux Machines", "Stop machine", "machine stop", "dev"), .init("Linux Machines", "Delete machine", "machine delete", "dev", destructive: true),
        .init("System", "Start engine", "system start", "--enable-kernel-install"), .init("System", "Stop engine", "system stop", destructive: true),
        .init("System", "Engine status", "system status"), .init("System", "Version", "system version"),
        .init("System", "Service logs", "system logs", "--last 5m"), .init("System", "Disk usage", "system df"),
        .init("System", "Create DNS domain (admin)", "system dns create", "test", terminal: true, admin: true),
        .init("System", "Delete DNS domain (admin)", "system dns delete", "test", terminal: true, destructive: true, admin: true),
        .init("System", "List DNS domains", "system dns list"), .init("System", "Install recommended kernel", "system kernel set", "--recommended"),
        .init("System", "System properties", "system property list"),
        .init("Kubernetes", "Create cluster (experimental)", "cluster create", "--name dev --cpus 2 --memory 4g"),
        .init("Kubernetes", "Delete cluster", "cluster delete", "--name dev", destructive: true), .init("Kubernetes", "List clusters", "cluster list"),
        .init("Kubernetes", "Write kubeconfig", "cluster write-config", "--name dev")
    ]
}
