import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// MARK: - Apple Container 1.8.0 JSON & Table Resource Parsers

/// `container system df --format json` disk breakdown.
public struct SystemDiskUsage: Equatable, Sendable {
    public struct Category: Equatable, Sendable, Decodable {
        public var total: Int
        public var active: Int
        public var sizeInBytes: Int64
        public var reclaimable: Int64
        public init(total: Int = 0, active: Int = 0, sizeInBytes: Int64 = 0, reclaimable: Int64 = 0) {
            self.total = total; self.active = active; self.sizeInBytes = sizeInBytes; self.reclaimable = reclaimable
        }
    }

    public var containers: Category
    public var images: Category
    public var volumes: Category

    public init(containers: Category = .init(), images: Category = .init(), volumes: Category = .init()) {
        self.containers = containers; self.images = images; self.volumes = volumes
    }

    public var totalBytes: Int64 { containers.sizeInBytes + images.sizeInBytes + volumes.sizeInBytes }
    public var reclaimableBytes: Int64 { containers.reclaimable + images.reclaimable + volumes.reclaimable }
    public var activeBytes: Int64 { max(0, totalBytes - reclaimableBytes) }

    public var activeFraction: Double {
        let total = Double(max(1, totalBytes))
        return min(1, max(0, Double(activeBytes) / total))
    }

    public var reclaimableFraction: Double {
        let total = Double(max(1, totalBytes))
        return min(1, max(0, Double(reclaimableBytes) / total))
    }

    public static func parse(_ json: String) throws -> SystemDiskUsage {
        struct Wire: Decodable {
            var containers: Category?
            var images: Category?
            var volumes: Category?
        }
        let wire = try JSONDecoder().decode(Wire.self, from: Data(json.utf8))
        return SystemDiskUsage(
            containers: wire.containers ?? .init(),
            images: wire.images ?? .init(),
            volumes: wire.volumes ?? .init()
        )
    }

    /// Compact developer-style size readout (`0 B`, `24K`, `537M`, `1.5G`).
    public static func formatCompact(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let d = Double(bytes)
        if d >= 1_000_000_000 { return String(format: "%.1fG", d / 1_000_000_000) }
        if d >= 1_000_000 { return "\(Int((d / 1_000_000).rounded()))M" }
        if d >= 1_000 { return "\(Int((d / 1_000).rounded()))K" }
        return "\(bytes) B"
    }
}

/// `container system status --format json` snapshot.
public struct SystemStatusInfo: Equatable, Sendable {
    public var status: String
    public var clientVersion: String
    public var serverVersion: String
    public var hostOS: String
    public var hostArch: String
    public var hostCPUs: Int
    public var appRoot: String
    public var installRoot: String
    public var containersRunning: Int
    public var containersTotal: Int
    public var imagesTotal: Int

    public init(status: String = "unknown", clientVersion: String = "", serverVersion: String = "",
                hostOS: String = "", hostArch: String = "arm64", hostCPUs: Int = 0,
                appRoot: String = "", installRoot: String = "",
                containersRunning: Int = 0, containersTotal: Int = 0, imagesTotal: Int = 0) {
        self.status = status; self.clientVersion = clientVersion; self.serverVersion = serverVersion
        self.hostOS = hostOS; self.hostArch = hostArch; self.hostCPUs = hostCPUs
        self.appRoot = appRoot; self.installRoot = installRoot
        self.containersRunning = containersRunning; self.containersTotal = containersTotal; self.imagesTotal = imagesTotal
    }

    /// The engine's service is not loaded, as after `container system stop` or a restart of the Mac. `not running` is
    /// another case: loaded but not answering, which `container system start` does not repair.
    public var isStopped: Bool { status == "unregistered" }

    public static func parse(_ json: String) throws -> SystemStatusInfo {
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw ArcaError.message("Unrecognized system status JSON.")
        }
        let client = root["client"] as? [String: Any] ?? [:]
        let server = root["server"] as? [String: Any] ?? [:]
        let host = root["host"] as? [String: Any] ?? [:]
        let paths = root["paths"] as? [String: Any] ?? [:]
        let resources = root["resources"] as? [String: Any] ?? [:]
        return SystemStatusInfo(
            status: root["status"] as? String ?? "unknown",
            clientVersion: client["version"] as? String ?? "",
            serverVersion: server["version"] as? String ?? "",
            hostOS: host["operatingSystem"] as? String ?? "",
            hostArch: host["architecture"] as? String ?? "arm64",
            hostCPUs: (host["cpus"] as? NSNumber)?.intValue ?? 0,
            appRoot: paths["appRoot"] as? String ?? "",
            installRoot: paths["installRoot"] as? String ?? "",
            containersRunning: (resources["containersRunning"] as? NSNumber)?.intValue ?? 0,
            containersTotal: (resources["containersTotal"] as? NSNumber)?.intValue ?? 0,
            imagesTotal: (resources["images"] as? NSNumber)?.intValue ?? 0
        )
    }
}

/// One network from `container network list --format json`.
public struct NetworkRecord: Identifiable, Hashable, Sendable {
    public var name: String
    /// IPv4 CIDR subnet (from `status.ipv4Subnet` or `configuration.subnet`).
    public var subnet: String
    /// IPv4 gateway address (from `status.ipv4Gateway`).
    public var gateway: String
    /// IPv6 CIDR subnet (from `status.ipv6Subnet` or `configuration.subnetV6`).
    public var ipv6Subnet: String
    public var mode: String
    public var isBuiltin: Bool
    public var creationDate: Date?
    public var plugin: String
    public var labels: [String: String]
    public var options: [String: String]
    public var id: String { name }

    /// Container addresses the engine can hand out in the IPv4 subnet. Apple Container's network service allocates
    /// from `lower + 2` with `upper - lower - 3` slots (`DefaultNetworkService`), so a /24 holds 252: the network
    /// address, the gateway (`.1`), `.254` and the broadcast address are never leased.
    /// Nil when the IPv4 subnet is missing or malformed, or holds no container addresses (narrower than `/29`).
    public var usableIPv4Hosts: Int? { Self.usableIPv4Hosts(for: subnet) }

    public static func usableIPv4Hosts(for cidr: String) -> Int? {
        guard let (_, prefix) = parseIPv4CIDR(cidr), (1...29).contains(prefix) else { return nil }
        let total = UInt64(1) << UInt64(32 - prefix)
        return Int(total - 4)
    }

    /// IPv4 addresses the engine currently leases on this network. The network service gives each running attachment
    /// an address and takes it back when the container stops, so stopped members do not count. Cluster nodes are
    /// hidden from `container list`, so running nodes whose address lies in this subnet are added.
    public func ipv4LeaseCount(containers: [ContainerRow], clusters: [ClusterRecord]) -> Int {
        let attached = containers.filter { ctr in
            guard ctr.running else { return false }
            let nets = ctr.details?.networks.map(\.name) ?? []
            return nets.isEmpty ? name == "default" : nets.contains(name)
        }.count
        guard let (base, prefix) = Self.parseIPv4CIDR(subnet) else { return attached }
        let mask: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix)
        let nodes = clusters.flatMap(\.nodes).filter { node in
            node.running && node.addresses.contains { address in
                Self.parseIPv4(String(address.split(separator: "/").first ?? "")).map { $0 & mask == base & mask } ?? false
            }
        }.count
        return attached + nodes
    }

    /// Parses `a.b.c.d/p` into the address value and prefix length (0...32).
    static func parseIPv4CIDR(_ cidr: String) -> (UInt32, Int)? {
        let parts = cidr.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = parseIPv4(String(parts[0])),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let prefix = Int(parts[1]), (0...32).contains(prefix) else { return nil }
        return (address, prefix)
    }

    static func parseIPv4(_ text: String) -> UInt32? {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var value: UInt32 = 0
        for octet in octets {
            guard !octet.isEmpty, octet.allSatisfy({ $0.isASCII && $0.isNumber }), let byte = UInt8(octet) else { return nil }
            value = value << 8 | UInt32(byte)
        }
        return value
    }

    public func ipPoolLabel(used: Int) -> String? {
        guard let total = usableIPv4Hosts else { return nil }
        return "\(max(0, used))/\(total) IPs"
    }

    public func ipPoolFraction(used: Int) -> Double? {
        guard let total = usableIPv4Hosts, total > 0 else { return nil }
        return min(1, max(0, Double(max(0, used)) / Double(total)))
    }

    public init(name: String, subnet: String = "", gateway: String = "", ipv6Subnet: String = "",
                mode: String = "nat", isBuiltin: Bool = false, creationDate: Date? = nil,
                plugin: String = "", labels: [String: String] = [:], options: [String: String] = [:]) {
        self.name = name; self.subnet = subnet; self.gateway = gateway; self.ipv6Subnet = ipv6Subnet
        self.mode = mode; self.isBuiltin = isBuiltin; self.creationDate = creationDate
        self.plugin = plugin; self.labels = labels; self.options = options
    }

    public static func parseJSON(_ json: String) throws -> [NetworkRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Unrecognized network list JSON.")
        }
        return rows.compactMap { row -> NetworkRecord? in
            let config = row["configuration"] as? [String: Any] ?? [:]
            let status = row["status"] as? [String: Any] ?? [:]
            guard let name = (row["id"] as? String) ?? (config["name"] as? String) else { return nil }
            let labels = config["labels"] as? [String: String] ?? [:]
            let subnet = (status["ipv4Subnet"] as? String) ?? (config["ipv4Subnet"] as? String) ?? (config["subnet"] as? String) ?? ""
            let gateway = (status["ipv4Gateway"] as? String) ?? (config["ipv4Gateway"] as? String) ?? ""
            let ipv6Subnet = (status["ipv6Subnet"] as? String) ?? (config["ipv6Subnet"] as? String) ?? (config["subnetV6"] as? String) ?? ""
            let mode = (config["mode"] as? String) ?? "nat"
            let created = NativeParser.date(config["creationDate"] ?? row["creationDate"])
            let plugin = (config["plugin"] as? String)
                ?? ((config["pluginInfo"] as? [String: Any])?["plugin"] as? String)
                ?? ""
            // `NetworkConfiguration.options` is `[String: String]` in Apple Container 1.8.0.
            let options = (config["options"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
            let builtin = labels["com.apple.container.resource.role"] == "builtin" || name == "default"
            return NetworkRecord(
                name: name, subnet: subnet, gateway: gateway, ipv6Subnet: ipv6Subnet,
                mode: mode, isBuiltin: builtin, creationDate: created,
                plugin: plugin, labels: labels, options: options
            )
        }
    }
}

/// One volume from `container volume list --format json`.
public struct VolumeRecord: Identifiable, Hashable, Sendable {
    public var name: String
    public var driver: String
    public var format: String
    public var source: String
    /// Configured capacity (`configuration.sizeInBytes`, default 512 GiB sparse image).
    public var capacityBytes: Int64?
    /// Real allocated bytes of the backing block file (`source`), or nil when unknown/unreadable.
    public var usedBytes: Int64?
    public var options: [String]
    public var labels: [String: String]
    public var id: String { name }

    public static let allocatedBlocksNote = "Allocated blocks of the volume image; deleting files inside the container does not shrink it."

    // Unit policy (consistent with Apple Container CLI and macOS):
    // - Allocated disk usage (`usedBytes`) uses decimal `.file` units to match `container system df`, Finder,
    //   and `ImageRow.size` (e.g., an empty 512 GiB ext4 image's ~37.9M allocated bytes prints as `37.9 MB`).
    // - Configured capacity (`capacityBytes`) uses binary `.binary` units because `container volume create -s`
    //   and the default 512 GiB sparse image (`549,755,813,888` bytes) are power-of-two sizes, matching container
    //   memory formatting in `NativeParser` (so `549,755,813,888` prints as `512 GB`).
    // - `usageFraction` divides raw `Int64` byte counts directly, independent of display formatting.

    /// Formats allocated disk usage matching `container system df` (decimal `.file` units, `0 B` for zero).
    public static func formatUsedBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Formats configured sparse volume capacity (binary `.binary` units so 512 GiB prints as `512 GB`).
    public static func formatCapacityBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    /// Row label showing real allocated usage (e.g. `1.2 GB`), falling back to `—` — never to capacity.
    public var usedLabel: String {
        usedBytes.map(Self.formatUsedBytes) ?? "—"
    }

    public var capacityLabel: String? {
        capacityBytes.flatMap { $0 > 0 ? Self.formatCapacityBytes($0) : nil }
    }

    /// Deck overview usage summary (e.g. `1.2 GB of 512 GB`).
    public var usageSummary: String {
        switch (usedBytes, capacityLabel) {
        case (let used?, let cap?): return "\(Self.formatUsedBytes(used)) of \(cap)"
        case (let used?, nil): return Self.formatUsedBytes(used)
        case (nil, let cap?): return "— of \(cap)"
        case (nil, nil): return "—"
        }
    }

    public var usageFraction: Double? {
        guard let used = usedBytes, let cap = capacityBytes, cap > 0 else { return nil }
        return min(1, max(0, Double(used) / Double(cap)))
    }

    /// Total known allocated bytes across `volumes`, or nil if no volume has a known allocated size.
    public static func totalUsedBytes(in volumes: [VolumeRecord]) -> Int64? {
        var total: Int64 = 0
        var anyKnown = false
        for vol in volumes {
            if let used = vol.usedBytes {
                total += max(0, used)
                anyKnown = true
            }
        }
        return anyKnown ? total : nil
    }

    /// Allocated size on disk for a volume's block image (`totalFileAllocatedSizeKey`, fallback `fileAllocatedSizeKey`),
    /// matching Apple Container's `system df` and `volume prune`. Returns nil when unreadable or unknown.
    public static func allocatedBytes(atPath path: String) -> Int64? {
        guard !path.isEmpty, FileManager.default.isReadableFile(atPath: path) else { return nil }
        #if canImport(Darwin)
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]) else {
            return nil
        }
        if let total = values.totalFileAllocatedSize { return Int64(total) }
        if let file = values.fileAllocatedSize { return Int64(file) }
        return nil
        #else
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(st.st_blocks) * 512
        #endif
    }

    /// Populates `usedBytes` for each volume from its `source` path using `reader` (call off the main thread).
    public static func withAllocatedSizes(
        _ volumes: [VolumeRecord],
        reader: (String) -> Int64? = VolumeRecord.allocatedBytes(atPath:)
    ) -> [VolumeRecord] {
        volumes.map { vol in
            var copy = vol
            copy.usedBytes = vol.source.isEmpty ? nil : reader(vol.source)
            return copy
        }
    }

    /// Volumes section heading derived from the volume drivers reported by `container volume list`.
    /// Uses `VOLUMES · <DRIVER>` when all volumes share one driver (e.g. `VOLUMES · LOCAL`), or `VOLUMES` if empty/mixed.
    public static func sectionHeader(for volumes: [VolumeRecord]) -> String {
        let drivers = Set(volumes.map { $0.driver.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        if drivers.count == 1, let only = drivers.first {
            return "VOLUMES · \(only.uppercased())"
        }
        return "VOLUMES"
    }

    public init(name: String, driver: String = "local", format: String = "", source: String = "",
                capacityBytes: Int64? = nil, usedBytes: Int64? = nil,
                options: [String] = [], labels: [String: String] = [:]) {
        self.name = name; self.driver = driver; self.format = format; self.source = source
        self.capacityBytes = capacityBytes; self.usedBytes = usedBytes; self.options = options; self.labels = labels
    }

    public static func parseJSON(_ json: String) throws -> [VolumeRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Unrecognized volume list JSON.")
        }
        return rows.compactMap { outer -> VolumeRecord? in
            // Apple Container 1.8.0 prints `{"id": …, "configuration": {name, driver, format, source, sizeInBytes, …}}`.
            let row = outer["configuration"] as? [String: Any] ?? outer
            guard let name = (row["name"] as? String) ?? (outer["id"] as? String) else { return nil }
            let driver = (row["driver"] as? String) ?? (row["format"] as? String) ?? "local"
            let format = (row["format"] as? String) ?? ""
            let source = (row["source"] as? String) ?? ""
            let capacity = (row["sizeInBytes"] as? NSNumber)?.int64Value ?? (row["size"] as? NSNumber)?.int64Value
            let options: [String]
            if let dict = row["options"] as? [String: String] {
                options = dict.keys.sorted().map { "\($0)=\(dict[$0] ?? "")" }
            } else {
                options = row["options"] as? [String] ?? []
            }
            let labels = row["labels"] as? [String: String] ?? [:]
            return VolumeRecord(name: name, driver: driver, format: format, source: source, capacityBytes: capacity, options: options, labels: labels)
        }
    }
}

/// One Linux machine from `container machine list --format json`.
public struct MachineRecord: Identifiable, Hashable, Sendable {
    public var name: String
    public var state: String
    public var ip: String
    public var cpus: String
    public var memory: String
    public var disk: String
    public var isDefault: Bool
    public var created: String
    public var id: String { name }

    public var running: Bool { state.lowercased() == "running" }

    public var metaSummary: String {
        [specSummary, stateSuffix ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The numeric part of `metaSummary` (CPUs, memory, and the short IP while running), set in monospace.
    public var specSummary: String {
        var parts: [String] = []
        if !cpus.isEmpty {
            let raw = cpus.trimmingCharacters(in: .whitespaces)
            let clean = raw.hasSuffix("c") ? String(raw.dropLast()) : raw
            parts.append(clean.contains("CPU") ? clean : "\(clean) CPU")
        }
        if !memory.isEmpty { parts.append(memory) }
        if running, !ip.isEmpty {
            parts.append(ip.split(separator: ".").last.map { ".\($0)" } ?? ip)
        }
        return parts.joined(separator: " · ")
    }

    /// The state word that ends `metaSummary` when no IP is shown, or nil.
    public var stateSuffix: String? {
        running && !ip.isEmpty ? nil : state.lowercased()
    }

    public init(name: String, state: String = "stopped", ip: String = "", cpus: String = "",
                memory: String = "", disk: String = "", isDefault: Bool = false, created: String = "") {
        self.name = name; self.state = state; self.ip = ip; self.cpus = cpus
        self.memory = memory; self.disk = disk; self.isDefault = isDefault; self.created = created
    }

    public static func parseJSON(_ json: String) throws -> [MachineRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Unrecognized machine list JSON.")
        }
        return rows.compactMap { row -> MachineRecord? in
            // Apple Container 1.8.0 prints a flat object: `{"id", "status": "running", "default", "ipAddress",
            // "cpus", "memory" (bytes), "diskSize" (bytes), "createdDate"}`. Nested shapes are read as a fallback.
            let config = row["configuration"] as? [String: Any] ?? row
            let status = row["status"] as? [String: Any] ?? [:]
            guard let name = (row["id"] as? String) ?? (row["name"] as? String) ?? (config["name"] as? String) else { return nil }
            let state = (row["status"] as? String) ?? (status["state"] as? String) ?? (row["state"] as? String) ?? "stopped"
            let resources = config["resources"] as? [String: Any] ?? [:]
            let cpusNum = (resources["cpus"] as? NSNumber) ?? (row["cpus"] as? NSNumber)
            let cpus = cpusNum?.stringValue ?? (row["cpus"] as? String ?? "")
            let memBytes = (resources["memoryInBytes"] as? NSNumber)?.int64Value ?? (row["memoryInBytes"] as? NSNumber)?.int64Value
                ?? (row["memory"] as? NSNumber)?.int64Value
            let memory = memBytes.map { StatsHistory.formatBytesCompact(Double($0)) } ?? (row["memory"] as? String ?? "")
            let diskBytes = (row["diskSize"] as? NSNumber)?.int64Value ?? (row["diskInBytes"] as? NSNumber)?.int64Value
            let disk = diskBytes.map(SystemDiskUsage.formatCompact) ?? (row["disk"] as? String ?? "")
            let networks = status["networks"] as? [[String: Any]] ?? []
            let ip = (row["ipAddress"] as? String).map(NativeParser.address)
                ?? networks.compactMap { $0["ipv4Address"] as? String }.first.map(NativeParser.address)
                ?? (row["ip"] as? String ?? "")
            let isDefault = (row["default"] as? Bool) ?? (row["isDefault"] as? Bool) ?? false
            let created = (row["createdDate"] as? String) ?? (config["creationDate"] as? String) ?? (row["created"] as? String) ?? ""
            return MachineRecord(name: name, state: state, ip: ip, cpus: cpus, memory: memory, disk: disk, isDefault: isDefault, created: created)
        }
    }
}

/// BuildKit builder status from `container builder status --format json`.
public struct BuilderStatus: Equatable, Sendable {
    public var id: String
    public var state: String
    public var image: String
    public var cpus: Int
    public var memoryBytes: Int64
    public var ip: String
    /// Started with `--debug` (1.8.0 `builder start --debug`, `build --debug` or `[build] debug`): debug logging plus
    /// pprof (port 10000) and BuildKit debug (port 10001) endpoints reachable at `ip` without authentication.
    public var debug: Bool

    public var running: Bool { state.lowercased() == "running" }

    /// Memory sizes are binary everywhere in the app: a builder given `2g` reads `2.0G`.
    public var memoryLabel: String { StatsHistory.formatBytesCompact(Double(memoryBytes)) }

    public var summary: String {
        let mem = memoryBytes > 0 ? memoryLabel : ""
        let cpuPart = cpus > 0 ? "\(cpus) CPU" : ""
        let spec = [cpuPart, mem].filter { !$0.isEmpty }.joined(separator: " · ")
        if running { return (spec.isEmpty ? "BuildKit · running" : "BuildKit · \(spec)") + (debug ? " · debug" : "") }
        return spec.isEmpty ? "BuildKit · \(state)" : "BuildKit · \(state) · \(spec)"
    }

    public init(id: String = "buildkit", state: String = "stopped", image: String = "", cpus: Int = 2, memoryBytes: Int64 = 0, ip: String = "",
                debug: Bool = false) {
        self.id = id; self.state = state; self.image = image; self.cpus = cpus; self.memoryBytes = memoryBytes; self.ip = ip; self.debug = debug
    }

    public static func parseJSON(_ json: String) throws -> BuilderStatus? {
        let data = Data(json.utf8)
        let rawObj = try JSONSerialization.jsonObject(with: data)
        let row: [String: Any]
        if let arr = rawObj as? [[String: Any]] {
            guard let first = arr.first else { return nil }
            row = first
        } else if let dict = rawObj as? [String: Any] {
            row = dict
        } else {
            return nil
        }
        let config = row["configuration"] as? [String: Any] ?? [:]
        let status = row["status"] as? [String: Any] ?? [:]
        let resources = config["resources"] as? [String: Any] ?? [:]
        let imageObj = config["image"] as? [String: Any] ?? [:]
        let networks = status["networks"] as? [[String: Any]] ?? []
        let ip = networks.compactMap { $0["ipv4Address"] as? String }.first.map(NativeParser.address) ?? ""
        return BuilderStatus(
            id: (row["id"] as? String) ?? (config["id"] as? String) ?? "buildkit",
            state: (status["state"] as? String) ?? "stopped",
            image: (imageObj["reference"] as? String) ?? "",
            cpus: (resources["cpus"] as? NSNumber)?.intValue ?? 0,
            memoryBytes: (resources["memoryInBytes"] as? NSNumber)?.int64Value ?? 0,
            ip: ip,
            // Upstream tells a debug builder by its shim arguments (`Builder.debugEnabled(inShimArguments:)`).
            debug: ((config["initProcess"] as? [String: Any])?["arguments"] as? [String] ?? []).contains("--debug")
        )
    }
}

/// One logged-in registry from `container registry list --format json`.
public struct RegistryRecord: Identifiable, Hashable, Sendable {
    public var hostname: String
    public var username: String
    public var modified: String
    public var created: String
    public var id: String { hostname }

    public init(hostname: String, username: String = "", modified: String = "", created: String = "") {
        self.hostname = hostname; self.username = username; self.modified = modified; self.created = created
    }

    public static func parseJSON(_ json: String) throws -> [RegistryRecord] {
        guard let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else {
            throw ArcaError.message("Unrecognized registry list JSON.")
        }
        return rows.compactMap { row -> RegistryRecord? in
            // Apple Container 1.8.0 prints `{"id", "name", "username", "creationDate", "modificationDate", "labels"}`.
            guard let host = (row["name"] as? String) ?? (row["hostname"] as? String) ?? (row["server"] as? String)
                ?? (row["host"] as? String) ?? (row["id"] as? String) else { return nil }
            return RegistryRecord(
                hostname: host,
                username: row["username"] as? String ?? "",
                modified: (row["modificationDate"] as? String) ?? (row["modified"] as? String) ?? "",
                created: (row["creationDate"] as? String) ?? (row["created"] as? String) ?? ""
            )
        }
    }
}

/// Per-node CPU and memory from `container cluster list --nodes`. The JSON form of `cluster list` carries no
/// node resources, so the table is the only source; columns are found by header name, not position.
public enum ClusterNodeSpecs {
    /// `4 CPU · 4 GB` per node name; empty when the text is not the expected table.
    public static func parse(_ text: String) -> [String: String] {
        guard let table = TextTable.parse(text),
              let nodeIdx = table.columns.firstIndex(of: "NODE") else { return [:] }
        let cpuIdx = table.columns.firstIndex(of: "CPUS")
        let memIdx = table.columns.firstIndex(of: "MEMORY")
        var specs: [String: String] = [:]
        for row in table.rows where row.indices.contains(nodeIdx) && !row[nodeIdx].isEmpty {
            let rawCpus = cpuIdx.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""
            let rawMemory = memIdx.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? ""
            let cpus = (rawCpus == "-" || rawCpus == "—") ? "" : rawCpus
            let memory = (rawMemory == "-" || rawMemory == "—") ? "" : rawMemory
            let parts = [cpus.isEmpty ? "" : "\(cpus) CPU", memory].filter { !$0.isEmpty }
            if !parts.isEmpty { specs[row[nodeIdx]] = parts.joined(separator: " · ") }
        }
        return specs
    }
}

/// One configured local DNS domain from `container system dns list`.
public struct DNSDomainRecord: Identifiable, Hashable, Sendable {
    public var domain: String
    public var id: String { domain }
    public init(domain: String) { self.domain = domain }

    public static func parseJSON(_ json: String) throws -> [DNSDomainRecord] {
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8))
        if let strings = obj as? [String] {
            return strings.filter { !$0.isEmpty }.map(DNSDomainRecord.init)
        }
        if let dicts = obj as? [[String: Any]] {
            return dicts.compactMap { ($0["domain"] as? String) ?? ($0["name"] as? String) }
                .filter { !$0.isEmpty }
                .map(DNSDomainRecord.init)
        }
        return []
    }
}

// MARK: - Switchboard Identity, Attachments, Tracing, and Faults

/// Unified identity for every selectable, pinnable, and traceable resource in Arca Switchboard.
public enum SwitchboardResourceID: Hashable, Sendable, Identifiable {
    case engine
    case builder
    case dns
    case registry(String)
    case network(String)
    case container(String)
    case cluster(String)
    case clusterNode(cluster: String, node: String)
    case machine(String)
    case volume(String)
    case image(String)
    case unusedImages
    /// A compose project (`arca up`), by its project name.
    case stack(String)

    public var id: String {
        switch self {
        case .engine: "eng:engine"
        case .builder: "bld:buildkit"
        case .dns: "dns:local"
        case .registry(let h): "reg:\(h)"
        case .network(let n): "net:\(n)"
        case .container(let id): "ctr:\(id)"
        case .cluster(let name): "clu:\(name)"
        case .clusterNode(let c, let n): "node:\(c):\(n)"
        case .machine(let name): "vm:\(name)"
        case .volume(let name): "vol:\(name)"
        case .image(let ref): "img:\(ImageReference.canonical(ref))"
        case .unusedImages: "img:unused-group"
        case .stack(let name): "stk:\(name)"
        }
    }

    public var code: String {
        switch self {
        case .engine: "ENG"
        case .builder: "BLD"
        case .dns: "DNS"
        case .registry: "REG"
        case .network: "NET"
        case .container: "CTR"
        case .cluster: "CLU"
        case .clusterNode: "NODE"
        case .machine: "VM"
        case .volume: "VOL"
        case .image, .unusedImages: "IMG"
        case .stack: "STK"
        }
    }

    public var fallbackName: String {
        switch self {
        case .engine: return "engine"
        case .builder: return "builder"
        case .dns: return "dns"
        case .registry(let h): return h.isEmpty ? "registries" : h
        case .network(let n): return n
        case .container(let id): return id
        case .cluster(let n): return n
        case .clusterNode(_, let n): return n
        case .machine(let n): return n
        case .volume(let n): return n
        case .image(let ref):
            let p = ImageReference.displayParts(ref, digest: "")
            return p.badge.isEmpty ? p.name : (p.isDigestBadge ? p.name : "\(p.name):\(p.badge)")
        case .unusedImages: return "unused images"
        case .stack(let name): return name
        }
    }

    public var hasLiveLogs: Bool {
        switch self {
        case .container, .clusterNode, .machine, .engine, .builder, .cluster: true
        case .dns, .registry, .network, .volume, .image, .unusedImages, .stack: false
        }
    }

    /// True for host-level resources shown as tiles in the toolbar engine pill's host popover.
    public var isHostResource: Bool {
        switch self {
        case .engine, .builder, .dns, .registry: true
        default: false
        }
    }

    /// Deck sub-tabs supported by this resource kind in Apple Container 1.8.0.
    public var supportedDeckTabs: [SwitchboardDeckTab] {
        switch self {
        case .container:
            return [.logsExec, .overview, .stats, .files, .inspect]
        case .clusterNode:
            // Apple Container 1.8.0 cluster nodes support logs, stats, inspect, and shell only (no files).
            return [.logsExec, .overview, .stats, .inspect]
        case .cluster, .machine, .engine, .builder:
            return [.logsExec, .overview, .inspect]
        case .volume, .image, .unusedImages, .network, .dns, .registry:
            return [.overview, .inspect]
        case .stack:
            // Shown as Topology, Logs (all services merged) and compose.yaml.
            return [.overview, .logsExec, .inspect]
        }
    }
}

/// Sub-tabs inside Resource mode of the bottom Workbench Deck.
public enum SwitchboardDeckTab: String, CaseIterable, Identifiable, Sendable {
    case logsExec = "Logs + Exec"
    case overview = "Overview"
    case stats = "Stats"
    case files = "Files"
    case inspect = "Inspect"
    public var id: String { rawValue }

    /// Resolves which sub-tab to show for a resource: an explicit supported request wins,
    /// otherwise the user's remembered preferred tab is kept when supported, falling back
    /// to the resource's first supported tab (or `.overview`) without altering the preference.
    public static func resolve(
        requested: SwitchboardDeckTab? = nil,
        preferred: SwitchboardDeckTab?,
        supported: [SwitchboardDeckTab]
    ) -> SwitchboardDeckTab {
        if let requested, supported.contains(requested) {
            return requested
        }
        if let preferred, supported.contains(preferred) {
            return preferred
        }
        return supported.first ?? .overview
    }

    /// Resolves which sub-tab to show for a specific Switchboard resource.
    public static func resolve(
        requested: SwitchboardDeckTab? = nil,
        preferred: SwitchboardDeckTab?,
        for target: SwitchboardResourceID
    ) -> SwitchboardDeckTab {
        resolve(requested: requested, preferred: preferred, supported: target.supportedDeckTabs)
    }
}

/// Mount usage for a named volume, rendered in hover tooltips, selection, and Signal Trace (not as a second pill line).
public struct SwitchboardVolumeSummary: Equatable, Sendable {
    public struct MountRef: Equatable, Sendable {
        public var containerID: String
        public var containerName: String
        public var readOnly: Bool
        public var destination: String
    }

    public var volume: VolumeRecord
    public var mounts: [MountRef]
    public var isMounted: Bool { !mounts.isEmpty }

    public var mountSummary: String {
        if mounts.isEmpty { return "unused · reclaimable" }
        let anyRW = mounts.contains { !$0.readOnly }
        let mode = anyRW ? "rw" : "ro"
        if mounts.count == 1 { return "\(mode) → \(mounts[0].containerName)" }
        return "\(mode) → \(mounts.count) containers"
    }

    public static func build(volumes: [VolumeRecord], containers: [ContainerRow]) -> [SwitchboardVolumeSummary] {
        var refsByVol: [String: [MountRef]] = [:]
        var allNames = Set(volumes.map(\.name))
        var recordByName = Dictionary(uniqueKeysWithValues: volumes.map { ($0.name, $0) })

        for ctr in containers {
            for mount in ctr.details?.mounts ?? [] where mount.kind == "volume" && !mount.source.isEmpty {
                allNames.insert(mount.source)
                if recordByName[mount.source] == nil {
                    recordByName[mount.source] = VolumeRecord(name: mount.source, driver: "local")
                }
                refsByVol[mount.source, default: []].append(
                    MountRef(containerID: ctr.id, containerName: ctr.name, readOnly: mount.readOnly, destination: mount.destination)
                )
            }
        }

        let ordered = allNames.compactMap { name -> SwitchboardVolumeSummary? in
            guard let record = recordByName[name] else { return nil }
            return SwitchboardVolumeSummary(volume: record, mounts: refsByVol[name] ?? [])
        }
        return ordered.sorted { lhs, rhs in
            if lhs.isMounted != rhs.isMounted { return lhs.isMounted }
            return lhs.volume.name.localizedStandardCompare(rhs.volume.name) == .orderedAscending
        }
    }
}

/// Partitions OCI images into active (referenced by a container, builder, or cluster) and unused (grouped behind one row).
public struct SwitchboardImageCatalog: Equatable, Sendable {
    public struct ContainerUser: Hashable, Sendable {
        public var name: String
        public var state: String
        public var running: Bool { state.lowercased() == "running" }

        public init(name: String, state: String) {
            self.name = name; self.state = state
        }
    }

    public struct ActiveEntry: Identifiable, Equatable, Sendable {
        public var image: ImageRow
        public var containers: [ContainerUser]
        public var usedByCluster: Bool
        public var clusterRunning: Bool
        public var usedByBuilder: Bool
        public var builderRunning: Bool
        public var id: String { image.id }

        public var runningCount: Int { containers.filter(\.running).count }

        /// True when the active usage represented by the chip (cluster, user containers, or builder) is running.
        /// Matches the exact precedence of `chipLabel` and `usageAccessibilityLabel` so LED color and spoken state agree.
        public var hasRunningUser: Bool {
            if usedByCluster { return clusterRunning }
            if !containers.isEmpty { return runningCount > 0 }
            if usedByBuilder { return builderRunning }
            return false
        }

        /// Compact text shown inside the in-use capsule chip next to the LED dot (`3`, `builder`, `k8s`).
        public var chipLabel: String {
            if usedByCluster { return "k8s" }
            if !containers.isEmpty { return "\(containers.count)" }
            if usedByBuilder { return "builder" }
            return "in use"
        }

        public var isNumericChip: Bool {
            !usedByCluster && !containers.isEmpty
        }

        /// Spoken summary for VoiceOver so running vs stopped state is communicated in words, not LED color alone.
        public var usageAccessibilityLabel: String {
            if usedByCluster {
                return "Kubernetes cluster, \(clusterRunning ? "running" : "stopped")"
            }
            if !containers.isEmpty {
                let countWord = containers.count == 1 ? "1 container" : "\(containers.count) containers"
                if runningCount == 0 {
                    return containers.count == 1 ? "1 container, stopped" : "\(countWord), all stopped"
                }
                if runningCount == containers.count {
                    return containers.count == 1 ? "1 container, running" : "\(countWord), all running"
                }
                return "\(countWord), \(runningCount) running"
            }
            if usedByBuilder {
                return "BuildKit builder, \(builderRunning ? "running" : "stopped")"
            }
            return hasRunningUser ? "in use, running" : "in use, stopped"
        }

        /// Lists containers and their runtime states (plus builder/cluster usage) for hover tooltips and search.
        public var usageDetail: String {
            var parts: [String] = []
            if !containers.isEmpty {
                parts.append(containers.map { "\($0.name) (\($0.state.lowercased()))" }.joined(separator: ", "))
            }
            if usedByCluster {
                parts.append("Kubernetes cluster (\(clusterRunning ? "running" : "stopped"))")
            }
            if usedByBuilder {
                parts.append("BuildKit builder (\(builderRunning ? "running" : "stopped"))")
            }
            return parts.isEmpty ? "in use" : parts.joined(separator: " · ")
        }
    }

    public var active: [ActiveEntry]
    public var unused: [ImageRow]

    public static func build(images: [ImageRow], containers: [ContainerRow], clusters: [ClusterRecord], builder: BuilderStatus?) -> SwitchboardImageCatalog {
        var active: [ActiveEntry] = []
        var unused: [ImageRow] = []
        let anyClusterRunning = clusters.contains { $0.runningNodes > 0 }

        for img in images {
            let matching = containers.filter { ImageReference.sameImage($0.image, img.reference) }
            let builderCtrs = matching.filter { ctr in
                ctr.details?.labels["com.apple.container.resource.role"] == "builder"
                    || (builder.map { ctr.id == $0.id } ?? false)
            }
            let isBuilderImg = (builder.map { !$0.image.isEmpty && ImageReference.sameImage($0.image, img.reference) } ?? false)
                || !builderCtrs.isEmpty
            let isBuilderRunning = (builder?.running ?? false) || builderCtrs.contains(where: \.running)
            let userContainers = matching
                .filter { ctr in
                    !(isBuilderImg && (ctr.details?.labels["com.apple.container.resource.role"] == "builder"
                        || (builder.map { ctr.id == $0.id } ?? false)))
                }
                .map { ContainerUser(name: $0.name, state: $0.state) }
            let isClusterImg = !clusters.isEmpty && img.repository.lowercased().contains("kindest/node")
            if !userContainers.isEmpty || isBuilderImg || isClusterImg {
                active.append(ActiveEntry(
                    image: img,
                    containers: userContainers,
                    usedByCluster: isClusterImg,
                    clusterRunning: isClusterImg && anyClusterRunning,
                    usedByBuilder: isBuilderImg,
                    builderRunning: isBuilderImg && isBuilderRunning
                ))
            } else {
                unused.append(img)
            }
        }
        return SwitchboardImageCatalog(active: active, unused: unused)
    }
}

/// Cross-column Signal Trace computed directly from real runtime relationships (zero fake wires).
public enum SwitchboardTrace {
    public struct Link: Identifiable, Hashable, Sendable {
        public var id: SwitchboardResourceID
        public var name: String
        public var relation: String
        public init(id: SwitchboardResourceID, name: String, relation: String) {
            self.id = id; self.name = name; self.relation = relation
        }

        /// Relation-first readable segments so Overview and Trace chips never read backwards or double resource names.
        public var readableParts: (prefix: String, target: String, suffix: String) {
            let rel = relation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rel.isEmpty else { return ("", name, "") }

            if rel.caseInsensitiveCompare("on \(name)") == .orderedSame {
                return ("network", name, "")
            }
            if rel.caseInsensitiveCompare("from image") == .orderedSame {
                return ("image", name, "")
            }
            if case .dns = id,
               rel.caseInsensitiveCompare("serves DNS") != .orderedSame,
               rel.caseInsensitiveCompare("engine") != .orderedSame,
               !rel.lowercased().hasPrefix("resolves ") {
                return ("alias", rel, "")
            }
            if rel.lowercased().hasPrefix("shares ") {
                return ("\(rel) with", name, "")
            }
            if rel.lowercased().hasPrefix("net ") {
                let netName = String(rel.dropFirst(4))
                return ("on \(netName) ·", name, "")
            }
            for verb in ["uses", "needs"] {
                let lead = "\(verb) \(name) ("
                if rel.lowercased().hasPrefix(lead.lowercased()) {
                    let tail = String(rel.dropFirst(lead.count - 1))
                    return (verb, name, tail)
                }
            }
            let suffix = " " + name
            if rel.lowercased().hasSuffix(suffix.lowercased()) {
                let prefix = String(rel.dropLast(suffix.count))
                return (prefix, name, "")
            }
            if rel.caseInsensitiveCompare(name) == .orderedSame {
                return ("", name, "")
            }
            return (rel, name, "")
        }
    }

    public struct Result: Equatable, Sendable {
        public var origin: SwitchboardResourceID
        public var originName: String
        /// Related resource IDs mapped to their non-overlapping `↳ <relation>` badge text.
        public var relations: [SwitchboardResourceID: String]
        /// Ordered clickable trace links for the 29 pt Trace bar.
        public var links: [Link]

        public init(
            origin: SwitchboardResourceID,
            originName: String,
            relations: [SwitchboardResourceID: String],
            links: [Link]
        ) {
            self.origin = origin
            self.originName = originName
            self.relations = relations
            self.links = links
        }
    }

    private struct Edge {
        let from: SwitchboardResourceID
        let to: SwitchboardResourceID
        let forward: String
        let reverse: String
    }

    public static func compute(
        origin: SwitchboardResourceID,
        containers: [ContainerRow],
        networks: [NetworkRecord],
        volumes: [VolumeRecord],
        images: [ImageRow],
        clusters: [ClusterRecord],
        machines: [MachineRecord],
        builder: BuilderStatus?,
        dnsDomains: [DNSDomainRecord],
        registries: [RegistryRecord]
    ) -> Result {
        var edges: [Edge] = []
        var names: [SwitchboardResourceID: String] = [
            .engine: "engine",
            .builder: "builder",
            .dns: dnsDomains.first?.domain ?? "container.dns"
        ]
        if let firstReg = registries.first {
            names[.registry(firstReg.hostname)] = firstReg.hostname
        } else {
            names[.registry("")] = "registries"
        }

        for net in networks { names[.network(net.name)] = net.name }
        for vol in volumes { names[.volume(vol.name)] = vol.name }
        for img in images {
            let parts = ImageReference.displayParts(img.reference, digest: img.digest)
            let label = parts.isDigestBadge ? parts.name : "\(parts.name):\(parts.badge)"
            names[.image(img.reference)] = label
        }
        for ctr in containers { names[.container(ctr.id)] = ctr.name }
        for clu in clusters {
            names[.cluster(clu.name)] = clu.name
            for node in clu.nodes { names[.clusterNode(cluster: clu.name, node: node.name)] = node.name }
        }
        for vm in machines { names[.machine(vm.name)] = vm.name }

        // Host relationships
        if builder != nil { edges.append(Edge(from: .engine, to: .builder, forward: "manages", reverse: "engine")) }
        edges.append(Edge(from: .engine, to: .dns, forward: "serves DNS", reverse: "engine"))
        for clu in clusters { edges.append(Edge(from: .engine, to: .cluster(clu.name), forward: "hosts k8s", reverse: "engine")) }
        for vm in machines { edges.append(Edge(from: .engine, to: .machine(vm.name), forward: "hosts VM", reverse: "engine")) }

        // Container relationships: network, volumes, images, DNS aliases, shared non-default network peers
        var containersByNonDefaultNet: [String: [ContainerRow]] = [:]
        var containersByVol: [String: [ContainerRow]] = [:]

        for ctr in containers {
            let cid = SwitchboardResourceID.container(ctr.id)
            let netNames = ctr.details?.networks.map(\.name) ?? []
            let attachedNets = netNames.isEmpty ? ["default"] : netNames
            for netName in attachedNets {
                let nid = SwitchboardResourceID.network(netName)
                if names[nid] == nil { names[nid] = netName }
                edges.append(Edge(from: cid, to: nid, forward: "on \(netName)", reverse: "member"))
                if netName != "default" { containersByNonDefaultNet[netName, default: []].append(ctr) }
            }
            for net in ctr.details?.networks ?? [] {
                if let alias = net.aliases.first, !alias.isEmpty {
                    edges.append(Edge(from: cid, to: .dns, forward: alias, reverse: "resolves \(ctr.name)"))
                }
            }
            for mount in ctr.details?.mounts ?? [] where mount.kind == "volume" && !mount.source.isEmpty {
                let vid = SwitchboardResourceID.volume(mount.source)
                if names[vid] == nil { names[vid] = mount.source }
                edges.append(Edge(from: cid, to: vid, forward: mount.readOnly ? "mounts ro" : "mounts rw", reverse: "mounted by"))
                containersByVol[mount.source, default: []].append(ctr)
            }
            if let matchingImage = images.first(where: { ImageReference.sameImage($0.reference, ctr.image) }) {
                edges.append(Edge(from: cid, to: .image(matchingImage.reference), forward: "from image", reverse: "used by"))
            }
            // Dependency hint: environment variable referencing another container's name/IP
            let envEntries = ctr.details?.environment ?? []
            if !envEntries.isEmpty {
                for other in containers where other.id != ctr.id {
                    let otherName = other.name.lowercased()
                    guard otherName.count >= 3 else { continue }
                    if let matched = envEntries.first(where: {
                        let low = $0.lowercased()
                        return low.contains("://\(otherName)") || low.contains("=\(otherName):")
                    }) {
                        let key = matched.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
                        let verb = other.running ? "uses" : "needs"
                        let fwd = key.isEmpty ? "\(verb) \(other.name)" : "\(verb) \(other.name) (\(key))"
                        edges.append(Edge(from: cid, to: .container(other.id), forward: fwd, reverse: "used by \(ctr.name)"))
                    }
                }
            }
        }

        // Compose stacks: the services, networks and volumes `arca up` labelled with the project.
        for ctr in containers {
            guard let labels = ctr.details?.labels, let project = labels[ComposeLabels.project], !project.isEmpty else { continue }
            names[.stack(project)] = project
            let service = labels[ComposeLabels.service] ?? ctr.name
            edges.append(Edge(from: .stack(project), to: .container(ctr.id), forward: "service \(service)", reverse: "stack \(project)"))
        }
        for net in networks {
            guard let project = net.labels[ComposeLabels.project], !project.isEmpty else { continue }
            names[.stack(project)] = project
            edges.append(Edge(from: .stack(project), to: .network(net.name), forward: "network", reverse: "stack \(project)"))
        }
        for vol in volumes {
            guard let project = vol.labels[ComposeLabels.project], !project.isEmpty else { continue }
            names[.stack(project)] = project
            edges.append(Edge(from: .stack(project), to: .volume(vol.name), forward: "volume", reverse: "stack \(project)"))
        }

        // Shared volume peer links
        for (volName, group) in containersByVol where group.count > 1 {
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    edges.append(Edge(from: .container(group[i].id), to: .container(group[j].id), forward: "shares \(volName)", reverse: "shares \(volName)"))
                }
            }
        }
        // Shared custom network peer links
        for (netName, group) in containersByNonDefaultNet where group.count > 1 {
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    edges.append(Edge(from: .container(group[i].id), to: .container(group[j].id), forward: "net \(netName)", reverse: "net \(netName)"))
                }
            }
        }

        // Cluster & node links
        let kindestImg = images.first { $0.repository.lowercased().contains("kindest/node") }
        for clu in clusters {
            let cluID = SwitchboardResourceID.cluster(clu.name)
            for node in clu.nodes {
                let nid = SwitchboardResourceID.clusterNode(cluster: clu.name, node: node.name)
                edges.append(Edge(from: cluID, to: nid, forward: node.isControlPlane ? "control plane" : "worker node", reverse: "cluster"))
                if let kindestImg {
                    edges.append(Edge(from: nid, to: .image(kindestImg.reference), forward: "node image", reverse: "runs on"))
                }
            }
            if let kindestImg {
                edges.append(Edge(from: cluID, to: .image(kindestImg.reference), forward: "node image", reverse: clu.sharedImageStore ? "shared store" : "cluster"))
            }
        }

        // Builder & image links
        if let builder, !builder.image.isEmpty, let match = images.first(where: { ImageReference.sameImage($0.reference, builder.image) }) {
            edges.append(Edge(from: .builder, to: .image(match.reference), forward: "builder image", reverse: "used by builder"))
        }

        // Registry & image links
        for reg in registries {
            let rid = SwitchboardResourceID.registry(reg.hostname)
            for img in images where img.reference.lowercased().hasPrefix(reg.hostname.lowercased() + "/") {
                edges.append(Edge(from: .image(img.reference), to: rid, forward: "registry", reverse: "hosts image"))
            }
        }

        var relations: [SwitchboardResourceID: String] = [:]
        var links: [Link] = []
        var seenLinks = Set<SwitchboardResourceID>()

        for edge in edges {
            if edge.from == origin && edge.to != origin {
                if relations[edge.to] == nil { relations[edge.to] = edge.forward }
                if seenLinks.insert(edge.to).inserted {
                    links.append(Link(id: edge.to, name: names[edge.to] ?? edge.to.fallbackName, relation: edge.forward))
                }
            } else if edge.to == origin && edge.from != origin {
                if relations[edge.from] == nil { relations[edge.from] = edge.reverse }
                if seenLinks.insert(edge.from).inserted {
                    links.append(Link(id: edge.from, name: names[edge.from] ?? edge.from.fallbackName, relation: edge.reverse))
                }
            }
        }

        return Result(
            origin: origin,
            originName: names[origin] ?? origin.fallbackName,
            relations: relations,
            links: links
        )
    }

    /// Returns the Volumes & Images (Column 02) resource IDs directly related to a selected container.
    /// Used to softly tint related storage rows on container selection even when Signal Trace is off.
    public static func relatedStorageIDs(
        for target: SwitchboardResourceID,
        containers: [ContainerRow],
        images: [ImageRow]
    ) -> Set<SwitchboardResourceID> {
        guard case .container(let id) = target,
              let container = containers.first(where: { $0.id == id }) else {
            return []
        }
        var related = Set<SwitchboardResourceID>()
        for mount in container.details?.mounts ?? [] where mount.kind == "volume" && !mount.source.isEmpty {
            related.insert(.volume(mount.source))
        }
        if let matchingImage = images.first(where: { ImageReference.sameImage($0.reference, container.image) }) {
            related.insert(.image(matchingImage.reference))
        } else if !container.image.isEmpty {
            related.insert(.image(container.image))
        }
        return related
    }
}

/// Real active runtime faults, counted by the header's `N issues` button and shown on their rows.
public struct SwitchboardFault: Identifiable, Equatable, Sendable {
    public enum FixAction: Equatable, Sendable {
        case openEngineModal
        case focusLogs(SwitchboardResourceID)
        case focusInspect(SwitchboardResourceID)
        case writeKubeconfig(cluster: String)
        case refresh
    }

    public var id: String
    public var target: SwitchboardResourceID
    public var code: String
    public var name: String
    public var reason: String
    public var primaryLabel: String
    public var primaryAction: FixAction
    public var secondaryLabel: String?
    public var secondaryAction: FixAction?

    public init(id: String, target: SwitchboardResourceID, code: String, name: String, reason: String,
                primaryLabel: String, primaryAction: FixAction,
                secondaryLabel: String? = nil, secondaryAction: FixAction? = nil) {
        self.id = id; self.target = target; self.code = code; self.name = name; self.reason = reason
        self.primaryLabel = primaryLabel; self.primaryAction = primaryAction
        self.secondaryLabel = secondaryLabel; self.secondaryAction = secondaryAction
    }

    /// Apple Container 1.8.0 reports `RuntimeStatus` as `unknown`, `stopped`, `running`, or `stopping` (with no exit code).
    /// Only `unknown` represents a container runtime fault.
    public static func isFaultedState(_ state: String) -> Bool {
        state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unknown"
    }

    /// Formats a non-zero exit code (an Exec command's status; 1.8.0 container status carries none) with a hint where known.
    public static func exitLabel(_ code: Int32) -> String {
        code == 137 ? "exit 137 · often out of memory" : "exit \(code)"
    }

    /// Cause text shown in place of a faulted container row's address, or nil when the container is not faulted.
    public static func containerCauseText(state: String) -> String? {
        isFaultedState(state) ? "state unknown" : nil
    }

    /// Cause text for a container's issue: a faulted runtime state, or a running container whose compose healthcheck
    /// fails (`unhealthy`). Nil when the container has no issue. The `Issues` filter, the header count and the rows all
    /// go by this one rule.
    public static func containerIssueText(state: String, running: Bool, unhealthy: Bool) -> String? {
        if let cause = containerCauseText(state: state) { return cause }
        return running && unhealthy ? "unhealthy" : nil
    }

    public static func detect(
        engineRunning: Bool,
        engineInstalled: Bool,
        engineStopReason: String?,
        unsupportedVersion: String?,
        containers: [ContainerRow],
        clusters: [ClusterRecord],
        containerError: String?,
        imageError: String?,
        unhealthyContainerIDs: Set<String> = []
    ) -> [SwitchboardFault] {
        var faults: [SwitchboardFault] = []

        if !engineInstalled {
            faults.append(SwitchboardFault(
                id: "engine-missing",
                target: .engine,
                code: "ENG",
                name: "Apple Container",
                reason: "CLI not installed",
                primaryLabel: "Set up",
                primaryAction: .openEngineModal
            ))
            return faults
        }

        if let old = unsupportedVersion {
            faults.append(SwitchboardFault(
                id: "engine-version",
                target: .engine,
                code: "ENG",
                name: "CLI \(old)",
                reason: "requires \(ReleaseVersion.minimumSupported)+",
                primaryLabel: "Update",
                primaryAction: .openEngineModal
            ))
        }

        if !engineRunning {
            faults.append(SwitchboardFault(
                id: "engine-stopped",
                target: .engine,
                code: "ENG",
                name: "engine",
                reason: engineStopReason?.isEmpty == false ? "stopped" : "engine stopped",
                primaryLabel: "Details",
                primaryAction: .openEngineModal
            ))
            return faults
        }

        for ctr in containers {
            guard let cause = containerIssueText(state: ctr.state, running: ctr.running,
                                                 unhealthy: unhealthyContainerIDs.contains(ctr.id)) else { continue }
            let target = SwitchboardResourceID.container(ctr.id)
            faults.append(SwitchboardFault(
                id: "ctr-\(ctr.id)",
                target: target,
                code: "CTR",
                name: ctr.name,
                reason: cause,
                primaryLabel: "Logs",
                primaryAction: .focusLogs(target),
                secondaryLabel: "Inspect",
                secondaryAction: .focusInspect(target)
            ))
        }

        for cluster in clusters where cluster.state == .degraded {
            let badNodes = cluster.nodes.filter { !$0.running }
            if let firstBad = badNodes.first {
                let target = SwitchboardResourceID.clusterNode(cluster: cluster.name, node: firstBad.name)
                faults.append(SwitchboardFault(
                    id: "clu-\(cluster.name)-\(firstBad.name)",
                    target: target,
                    code: "NODE",
                    name: firstBad.name,
                    reason: "\(cluster.name) · \(cluster.runningNodes)/\(cluster.nodes.count) ready (\(firstBad.state))",
                    primaryLabel: "See why",
                    primaryAction: .focusLogs(target),
                    secondaryLabel: "Write kubeconfig",
                    secondaryAction: .writeKubeconfig(cluster: cluster.name)
                ))
            }
        }

        if let containerError, !containerError.isEmpty {
            faults.append(SwitchboardFault(
                id: "read-containers",
                target: .engine,
                code: "ENG",
                name: "container list",
                reason: "read error",
                primaryLabel: "Retry",
                primaryAction: .refresh
            ))
        }

        if let imageError, !imageError.isEmpty {
            faults.append(SwitchboardFault(
                id: "read-images",
                target: .engine,
                code: "IMG",
                name: "image list",
                reason: "read error",
                primaryLabel: "Retry",
                primaryAction: .refresh
            ))
        }

        return faults
    }
}

// MARK: - ⌘K Switchboard Command Parser (Zero Shell Evaluation)

/// Parses Switchboard ⌘K phrases (`run`, `logs`, `shell`, `pull`, `build`, `start`, `stop`, `restart`, `df`,
/// `kubeconfig`, or raw `container …`) into safe argv-based actions with exact CLI previews and cluster-node guards.
public enum SwitchboardCommandParser {
    public enum Action: Equatable, Sendable {
        case runContainer(arguments: [String], image: String, name: String?)
        case openRunForm(image: String, name: String?, hostPort: String)
        case openLogs(SwitchboardResourceID)
        case openShell(SwitchboardResourceID)
        case pullImage(reference: String)
        /// Runs a build whose paths were all absolute (or a remembered one).
        case build(BuildOptions)
        /// Opens New → Build with this folder and command, for the user to check relative paths before building.
        case openBuild(folder: String, command: String)
        case startContainer(id: String)
        case stopContainer(id: String)
        case restartContainer(id: String)
        case startBuilder
        case stopBuilder
        case startMachine(name: String)
        case stopMachine(name: String)
        case startEngine
        case stopEngine
        case openDisk
        case writeKubeconfig(cluster: String)
        case noClusters
        case rawCLI(arguments: [String])
        case blockedClusterNodeLifecycle(cluster: String, node: String, verb: String)
    }

    public enum RunPortSpec: Equatable, Sendable {
        case hostOnly(host: String)
        case mapping(host: String, container: String)

        public var hostPort: String {
            switch self {
            case .hostOnly(let host), .mapping(let host, _): return host
            }
        }
    }

    public struct Parsed: Equatable, Sendable {
        public var title: String
        public var cliPreview: String
        public var buttonLabel: String
        public var isWarning: Bool
        public var requiresConfirmation: Bool
        public var runsInTerminal: Bool
        public var action: Action

        public init(
            title: String,
            cliPreview: String,
            buttonLabel: String,
            isWarning: Bool = false,
            requiresConfirmation: Bool = false,
            runsInTerminal: Bool = false,
            action: Action
        ) {
            self.title = title; self.cliPreview = cliPreview; self.buttonLabel = buttonLabel
            self.isWarning = isWarning; self.requiresConfirmation = requiresConfirmation
            self.runsInTerminal = runsInTerminal; self.action = action
        }
    }

    public struct Context: Equatable, Sendable {
        public var containers: [ContainerRow]
        public var clusters: [ClusterRecord]
        public var machines: [MachineRecord]
        /// The project folder of the Build panel: where relative paths in a typed build command point.
        public var buildFolder: String
        public var recentBuilds: [RecentBuild]
        /// The platform `pull` adds (`PullPolicy.appPlatform`), or nil to pull every platform.
        public var pullPlatform: String?
        public init(containers: [ContainerRow] = [], clusters: [ClusterRecord] = [], machines: [MachineRecord] = [],
                    buildFolder: String = "", recentBuilds: [RecentBuild] = [], pullPlatform: String? = nil) {
            self.containers = containers; self.clusters = clusters; self.machines = machines
            self.buildFolder = buildFolder; self.recentBuilds = recentBuilds; self.pullPlatform = pullPlatform
        }
    }

    /// The exact commands a build runs: `container build …`, then `container image push …` per tag when pushing.
    public static func buildPreview(_ options: BuildOptions) -> String {
        ([options.commandArguments()] + options.pushArguments())
            .map { "container " + $0.map(Command.quote).joined(separator: " ") }
            .joined(separator: " && ")
    }

    /// Parses the port token after `on` in `run <image> on <port>` (`8080` or `8080:80`).
    public static func parseRunPort(_ token: String) -> RunPortSpec? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cleaned = trimmed.hasPrefix(":") ? String(trimmed.dropFirst()) : trimmed
        func validPort(_ part: Substring) -> String? {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let n = Int(part), (1...65535).contains(n) else { return nil }
            return String(part)
        }
        let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1, let h = validPort(parts[0]) {
            return .hostOnly(host: h)
        }
        if parts.count == 2, let h = validPort(parts[0]), let c = validPort(parts[1]) {
            return .mapping(host: h, container: c)
        }
        return nil
    }

    /// True if option tokens include `--all` or `-a` (standalone or in a short-flag bundle before `--`).
    private static func hasAllFlag(_ tokens: [String]) -> Bool {
        for tok in tokens {
            if tok == "--" { break }
            if tok == "--all" || tok == "-a" { return true }
            if tok.hasPrefix("-"), !tok.hasPrefix("--"), tok.count > 2,
               tok.dropFirst().allSatisfy(\.isLetter), tok.dropFirst().contains("a") {
                return true
            }
        }
        return false
    }

    /// True when a `container <args...>` invocation is destructive and must ask for confirmation first.
    public static func isDestructiveCLI(_ args: [String]) -> Bool {
        let beforeEnd = Array(args.prefix { $0 != "--" })
        guard let first = beforeEnd.first?.lowercased() else { return false }
        let rest = Array(beforeEnd.dropFirst())
        let positionals = rest.filter { !$0.hasPrefix("-") }.map { $0.lowercased() }
        let second = positionals.first
        let third = positionals.dropFirst().first

        if ["delete", "rm", "prune", "kill"].contains(first) { return true }
        if first == "stop", hasAllFlag(rest) { return true }
        if first == "system" {
            if second == "stop" { return true }
            if second == "dns", let third, ["delete", "rm"].contains(third) { return true }
        }
        if first == "registry", second == "logout" { return true }
        if ["volume", "network", "image", "cluster", "machine", "builder"].contains(first),
           let second, ["delete", "rm", "prune"].contains(second) {
            return true
        }
        if first == "builder", second == "stop" { return true }
        if hasAllFlag(rest), beforeEnd.contains(where: { ["delete", "rm", "prune"].contains($0.lowercased()) }) {
            return true
        }
        return false
    }

    /// True when a `container <args...>` invocation requires an interactive Terminal (`-i`, `-t`, `-it`,
    /// `--interactive`, `--tty`, interactive `exec`, or inherently interactive subcommands).
    public static func requiresTerminalCLI(_ args: [String]) -> Bool {
        let beforeEnd = Array(args.prefix { $0 != "--" })
        guard let first = beforeEnd.first?.lowercased() else { return false }
        let rest = Array(beforeEnd.dropFirst())
        let second = rest.first(where: { !$0.hasPrefix("-") })?.lowercased()

        // Inherently interactive or admin-Terminal Apple Container commands.
        if first == "registry" && second == "login" { return true }
        if first == "machine" && second == "run" { return true }
        if first == "system", second == "dns",
           let third = rest.filter({ !$0.hasPrefix("-") }).dropFirst().first?.lowercased(),
           ["create", "delete", "rm"].contains(third) {
            return true
        }

        if first == "exec" || first == "run" {
            // Options taking a separate value argument on `container run` / `container exec` (1.8.0 `--help`).
            // Note: `--ssh` and `--virtualization` are boolean flags on `container run` and take no value.
            let valueOptions: Set<String> = [
                "-e", "--env", "--env-file", "--gid", "-u", "--user", "--uid", "-w", "--workdir", "--cwd", "--ulimit",
                "-c", "--cpus", "-m", "--memory", "-a", "--arch", "--cap-add", "--cap-drop", "--cidfile",
                "--dns", "--dns-domain", "--dns-option", "--dns-search", "--entrypoint", "--init-image",
                "-k", "--kernel", "--kernel-arg", "-l", "--label", "--masked-path", "--max-concurrent-downloads",
                "--mount", "--name", "--network", "--os", "--platform", "-p", "--publish", "--publish-socket",
                "--read-only-path", "--runtime", "--scheme", "--shm-size", "--tmpfs", "-v", "--volume"
            ]
            // Walk the full post-verb arguments so `--` terminates flag scanning without hiding `exec` positionals.
            let allRest = Array(args.dropFirst())
            var i = 0
            var positionalStart: Int?
            while i < allRest.count {
                let tok = allRest[i]
                if tok == "--" { positionalStart = i + 1; break }
                if tok == "--interactive" || tok == "--tty" { return true }
                if tok.hasPrefix("-"), !tok.hasPrefix("--"), tok.count >= 2 {
                    let flags = tok.dropFirst()
                    if flags.allSatisfy(\.isLetter) && (flags.contains("i") || flags.contains("t")) {
                        return true
                    }
                }
                if tok.hasPrefix("-") {
                    if !tok.contains("="), valueOptions.contains(tok) { i += 2 } else { i += 1 }
                    continue
                }
                positionalStart = i
                break
            }
            if first == "exec", let start = positionalStart, start < allRest.count {
                // `container exec <id>` with no process args or an interactive shell goes to Terminal.
                var processArgs = Array(allRest.dropFirst(start + 1))
                if processArgs.first == "--" { processArgs.removeFirst() }
                if processArgs.isEmpty { return true }
                let exe = URL(fileURLWithPath: processArgs[0]).lastPathComponent.lowercased()
                let shells: Set<String> = ["sh", "bash", "zsh", "ash", "dash", "fish", "ksh"]
                if shells.contains(exe) && processArgs.count == 1 { return true }
                if exe == "env", processArgs.count == 2, shells.contains(processArgs[1].lowercased()) { return true }
            }
            return false
        }

        // Other subcommands: avoid false positives where `-i` is `--input` (`image load`) or `-t` is `--tag`/`--time`.
        let shortIisInput = (first == "image" && second == "load")
        let shortTisNotTTY = (first == "build" || first == "stop" || first == "image")
        for tok in rest {
            if tok == "--interactive" || tok == "--tty" { return true }
            if tok.hasPrefix("-"), !tok.hasPrefix("--"), tok.count >= 2 {
                let flags = tok.dropFirst()
                guard flags.allSatisfy(\.isLetter) else { continue }
                if !shortIisInput && flags.contains("i") { return true }
                if !shortTisNotTTY && flags.contains("t") { return true }
            }
        }
        return false
    }

    public static func parse(_ raw: String, context: Context) -> Parsed? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var tokens = try? ArgumentTokenizer.split(trimmed), !tokens.isEmpty else { return nil }

        let startsWithContainer = tokens[0].lowercased() == "container"
        if startsWithContainer { tokens.removeFirst() }
        guard let first = tokens.first else { return nil }
        let verb = first.lowercased()
        let rest = Array(tokens.dropFirst())
        let quotedPreview = "container " + tokens.map(Command.quote).joined(separator: " ")

        func findClusterNode(_ token: String, allowPartial: Bool = true) -> (cluster: String, node: String)? {
            let low = token.lowercased()
            for clu in context.clusters {
                if let exact = clu.nodes.first(where: { $0.name.lowercased() == low }) {
                    return (clu.name, exact.name)
                }
            }
            guard allowPartial else { return nil }
            for clu in context.clusters {
                if let partial = clu.nodes.first(where: { $0.name.lowercased().contains(low) }) {
                    return (clu.name, partial.name)
                }
            }
            return nil
        }

        func findContainer(_ token: String) -> ContainerRow? {
            let low = token.lowercased()
            return context.containers.first { $0.name.lowercased() == low || $0.id.lowercased() == low }
                ?? context.containers.first { $0.name.lowercased().contains(low) }
        }

        func findMachine(_ token: String) -> MachineRecord? {
            let low = token.lowercased()
            return context.machines.first { $0.name.lowercased() == low }
                ?? context.machines.first { $0.name.lowercased().contains(low) }
        }

        // `rebuild [tag or folder]`: run a remembered build again.
        if verb == "rebuild" && !startsWithContainer {
            guard let recent = RecentBuild.match(rest.joined(separator: " "), in: context.recentBuilds) else {
                return Parsed(title: context.recentBuilds.isEmpty ? "No builds yet: build once from New" : "No recent build matches",
                              cliPreview: "", buttonLabel: "New build ↵", isWarning: true,
                              action: .openBuild(folder: context.buildFolder, command: ""))
            }
            return Parsed(title: "Rebuild \(recent.tag)", cliPreview: buildPreview(recent.options),
                          buttonLabel: "Rebuild ↵", action: .build(recent.options))
        }

        // Build commands as people type them in a shell: `docker build -t app:dev .`, `docker buildx build …`,
        // `container build …`, or Arca's `build <tag> <folder>`.
        if !rest.isEmpty, !tokens[0].hasPrefix("-"), BuildCommandLine.recognizes(trimmed) {
            do {
                // Absolute paths build right away; relative ones open the Build panel so the folder is visible first.
                let standalone = try BuildCommandLine.parse(trimmed, folder: "")
                let options = standalone.options
                let absolute = options.context.hasPrefix("/") && (options.dockerfile.isEmpty || options.dockerfile.hasPrefix("/"))
                if absolute, options.problem == nil, options.terminalReason() == nil, standalone.notes.isEmpty {
                    return Parsed(title: "Build \(BuildOptions.entries(options.tags).first ?? "image")",
                                  cliPreview: buildPreview(options), buttonLabel: "Build ↵", action: .build(options))
                }
                let draft = SwitchboardBuildDraft(folder: context.buildFolder, command: trimmed)
                let where_ = context.buildFolder.isEmpty ? "choose its folder" : "in " + URL(fileURLWithPath: context.buildFolder).lastPathComponent
                return Parsed(title: "Check build, \(where_)",
                              cliPreview: draft.problem == nil ? draft.previewTokens().joined(separator: " ") : "container build …",
                              buttonLabel: "Open ↵", action: .openBuild(folder: context.buildFolder, command: trimmed))
            } catch {
                return Parsed(title: error.localizedDescription, cliPreview: "", buttonLabel: "Open ↵", isWarning: true,
                              action: .openBuild(folder: context.buildFolder, command: trimmed))
            }
        }

        // Guard lifecycle commands on cluster nodes first (exact node names for raw/destructive CLI commands).
        if ["start", "stop", "kill", "delete", "rm"].contains(verb),
           startsWithContainer || ["kill", "delete", "rm"].contains(verb),
           let nodeHit = rest.filter({ !$0.hasPrefix("-") }).lazy.compactMap({ findClusterNode($0, allowPartial: false) }).first {
            return Parsed(
                title: "Cluster nodes cannot \(verb) — inspect logs instead",
                cliPreview: "container logs -f \(Command.quote(nodeHit.node))",
                buttonLabel: "Logs ↵",
                isWarning: true,
                action: .blockedClusterNodeLifecycle(cluster: nodeHit.cluster, node: nodeHit.node, verb: verb)
            )
        }

        // Destructive & interactive CLI routing for raw `container …` commands (and explicit destructive/interactive flags).
        let isDestructive = isDestructiveCLI(tokens)
        let isTerminal = requiresTerminalCLI(tokens)
        let isBarePruneUtility = !startsWithContainer && verb == "prune" && rest.isEmpty

        if startsWithContainer && isDestructive {
            return Parsed(
                title: "Confirm destructive CLI command",
                cliPreview: quotedPreview,
                buttonLabel: isTerminal ? "Confirm & Terminal ↗" : "Confirm ↵",
                isWarning: true,
                requiresConfirmation: true,
                runsInTerminal: isTerminal,
                action: .rawCLI(arguments: tokens)
            )
        }

        if startsWithContainer && isTerminal {
            return Parsed(
                title: "Run interactive command in Terminal",
                cliPreview: quotedPreview,
                buttonLabel: "Terminal ↗",
                isWarning: false,
                requiresConfirmation: false,
                runsInTerminal: true,
                action: .rawCLI(arguments: tokens)
            )
        }

        if startsWithContainer && verb == "exec" {
            return Parsed(
                title: "Run command in container",
                cliPreview: quotedPreview,
                buttonLabel: "Run ↵",
                action: .rawCLI(arguments: tokens)
            )
        }

        if !startsWithContainer && isDestructive && !isBarePruneUtility {
            return Parsed(
                title: "Confirm destructive CLI command",
                cliPreview: quotedPreview,
                buttonLabel: isTerminal ? "Confirm & Terminal ↗" : "Confirm ↵",
                isWarning: true,
                requiresConfirmation: true,
                runsInTerminal: isTerminal,
                action: .rawCLI(arguments: tokens)
            )
        }

        if !startsWithContainer && isTerminal && (verb == "run" || verb == "exec") {
            return Parsed(
                title: "Run interactive command in Terminal",
                cliPreview: quotedPreview,
                buttonLabel: "Terminal ↗",
                runsInTerminal: true,
                action: .rawCLI(arguments: tokens)
            )
        }

        // `run nginx on 8080:80 [as name]`, `run nginx on 8080 [as name]`, OR `run <flags...> <image>`
        if verb == "run", !rest.isEmpty {
            if !rest[0].hasPrefix("-") && ImageReference.isValid(rest[0]) {
                let rawImg = rest[0]
                // An untagged reference stays untagged: the CLI resolves it to `latest`, as `container run` would.
                let img = rawImg
                var portSpec: RunPortSpec?
                var explicitName: String?
                var i = 1
                var simpleNatural = true
                while i < rest.count {
                    let tok = rest[i].lowercased()
                    if tok == "on", i + 1 < rest.count, let parsedPort = parseRunPort(rest[i + 1]) {
                        portSpec = parsedPort; i += 2; continue
                    }
                    if tok == "as", i + 1 < rest.count {
                        explicitName = rest[i + 1]; i += 2; continue
                    }
                    simpleNatural = false
                    break
                }
                if simpleNatural {
                    let repo = ImageReference.split(rawImg).repository
                    let base = repo.split(separator: "/").last.map(String.init) ?? "app"
                    let cleanBase = base.filter { $0.isLetter || $0.isNumber || $0 == "-" }
                    let safeBase = cleanBase.isEmpty ? "app" : cleanBase
                    let name = explicitName ?? (portSpec.map { "\(safeBase)-\($0.hostPort)" } ?? "\(safeBase)-1")

                    // Single host port (`run nginx on 8080`): open the Run form prefilled so the user picks the container port.
                    if case .hostOnly(let host)? = portSpec {
                        let previewArgs = ["run", "--detach", "--name", name, "--network", "default", "--publish", "\(host):<container-port>", img]
                        return Parsed(
                            title: "Open Run form for \(img) on host :\(host) (pick container port)",
                            cliPreview: "container " + previewArgs.map(Command.quote).joined(separator: " "),
                            buttonLabel: "Configure ↵",
                            action: .openRunForm(image: img, name: name, hostPort: host)
                        )
                    }

                    var args = ["run", "--detach", "--name", name, "--network", "default"]
                    var titleSuffix = ""
                    if case .mapping(let host, let container)? = portSpec {
                        args += ["--publish", "\(host):\(container)"]
                        titleSuffix = " on \(host):\(container)"
                    }
                    args.append(img)
                    return Parsed(
                        title: "Run container \(name)\(titleSuffix)",
                        cliPreview: "container " + args.map(Command.quote).joined(separator: " "),
                        buttonLabel: "Run ↵",
                        action: .runContainer(arguments: args, image: img, name: name)
                    )
                }
            }
            var args = ["run"]
            if !rest.contains("-d") && !rest.contains("--detach") { args.append("--detach") }
            args += rest
            let img = rest.last(where: { !$0.hasPrefix("-") }) ?? rest.last ?? ""
            return Parsed(
                title: "Run container from \(img)",
                cliPreview: "container " + args.map(Command.quote).joined(separator: " "),
                buttonLabel: "Run ↵",
                action: .runContainer(arguments: args, image: img, name: nil)
            )
        }

        // `logs [-f] <target>`
        if (verb == "logs" || verb == "log"), let targetTok = rest.last(where: { !$0.hasPrefix("-") }) {
            let low = targetTok.lowercased()
            if low == "engine" || low == "system" {
                return Parsed(title: "Open engine service logs", cliPreview: "container system logs --last 5m",
                              buttonLabel: "Open ↵", action: .openLogs(.engine))
            }
            if low == "builder" || low == "buildkit" {
                return Parsed(title: "Open BuildKit builder logs", cliPreview: "container logs -f buildkit",
                              buttonLabel: "Open ↵", action: .openLogs(.builder))
            }
            if let c = findContainer(targetTok) {
                return Parsed(title: "Open live logs for \(c.name)", cliPreview: "container logs -f \(Command.quote(c.id))",
                              buttonLabel: "Open ↵", action: .openLogs(.container(c.id)))
            }
            if let node = findClusterNode(targetTok) {
                return Parsed(title: "Open node logs for \(node.node)", cliPreview: "container logs -f \(Command.quote(node.node))",
                              buttonLabel: "Open ↵", action: .openLogs(.clusterNode(cluster: node.cluster, node: node.node)))
            }
            if let vm = findMachine(targetTok) {
                return Parsed(title: "Open Linux machine logs for \(vm.name)", cliPreview: "container machine logs \(Command.quote(vm.name))",
                              buttonLabel: "Open ↵", action: .openLogs(.machine(vm.name)))
            }
        }

        // `shell <target>` / `exec <target>` (interactive shell shortcut)
        if (verb == "shell" || verb == "exec"), let targetTok = rest.first(where: { !$0.hasPrefix("-") }) {
            if let c = findContainer(targetTok) {
                return Parsed(title: "Open shell in \(c.name)", cliPreview: "container exec -it \(Command.quote(c.id)) /bin/sh",
                              buttonLabel: "Shell ↵", runsInTerminal: true, action: .openShell(.container(c.id)))
            }
            if let node = findClusterNode(targetTok) {
                return Parsed(title: "Open shell in node \(node.node)", cliPreview: "container exec -it \(Command.quote(node.node)) /bin/bash",
                              buttonLabel: "Shell ↵", runsInTerminal: true, action: .openShell(.clusterNode(cluster: node.cluster, node: node.node)))
            }
            if let vm = findMachine(targetTok) {
                return Parsed(title: "Open shell in Linux machine \(vm.name)", cliPreview: "container machine run --name \(Command.quote(vm.name))",
                              buttonLabel: "Shell ↵", runsInTerminal: true, action: .openShell(.machine(vm.name)))
            }
        }

        // `pull <ref>` or `image pull <ref>`
        if (verb == "pull" && rest.count == 1 && ImageReference.isValid(rest[0]))
            || (verb == "image" && rest.count == 2 && rest[0].lowercased() == "pull" && ImageReference.isValid(rest[1])) {
            let rawRef = rest.last!
            let ref = rawRef.contains(":") || rawRef.contains("@") ? rawRef : rawRef + ":latest"
            let platform = context.pullPlatform.map { "--platform \(Command.quote($0)) " } ?? ""
            return Parsed(title: "Pull OCI image \(ref)", cliPreview: "container image pull \(platform)\(Command.quote(ref))",
                          buttonLabel: "Pull ↵", action: .pullImage(reference: ref))
        }

        // `start` / `stop` / `restart`
        if ["start", "stop", "restart"].contains(verb), let targetTok = rest.first(where: { !$0.hasPrefix("-") }) {
            let low = targetTok.lowercased()
            // Cluster nodes MUST refuse lifecycle commands. An exact node name wins; a partial node match only
            // applies when no container has exactly that name, so `stop web` still stops a container named `web`.
            let exactContainer = context.containers.contains { $0.name.lowercased() == low || $0.id.lowercased() == low }
            if let node = findClusterNode(targetTok, allowPartial: !exactContainer) {
                return Parsed(
                    title: "Cluster nodes cannot \(verb) — inspect logs instead",
                    cliPreview: "container logs -f \(Command.quote(node.node))",
                    buttonLabel: "Logs ↵",
                    isWarning: true,
                    action: .blockedClusterNodeLifecycle(cluster: node.cluster, node: node.node, verb: verb)
                )
            }
            if low == "engine" || low == "system" {
                if verb == "stop" {
                    return Parsed(title: "Stop Apple Container engine", cliPreview: "container system stop",
                                  buttonLabel: "Stop ↵", isWarning: true, requiresConfirmation: true, action: .stopEngine)
                }
                return Parsed(title: "Start Apple Container engine", cliPreview: "container system start --enable-kernel-install",
                              buttonLabel: "Start ↵", action: .startEngine)
            }
            if low == "builder" || low == "buildkit" {
                if verb == "stop" {
                    return Parsed(title: "Stop BuildKit builder", cliPreview: "container builder stop",
                                  buttonLabel: "Stop ↵", action: .stopBuilder)
                }
                return Parsed(title: "Start BuildKit builder", cliPreview: "container builder start",
                              buttonLabel: "Start ↵", action: .startBuilder)
            }
            if let c = findContainer(targetTok) {
                let act: Action = verb == "stop" ? .stopContainer(id: c.id) : verb == "restart" ? .restartContainer(id: c.id) : .startContainer(id: c.id)
                let preview = verb == "restart"
                    ? "container stop \(Command.quote(c.id)) && container start \(Command.quote(c.id))"
                    : "container \(verb) \(Command.quote(c.id))"
                return Parsed(title: "\(verb.capitalized) container \(c.name)", cliPreview: preview,
                              buttonLabel: "\(verb.capitalized) ↵", action: act)
            }
            if let vm = findMachine(targetTok) {
                if verb == "stop" {
                    return Parsed(title: "Stop Linux machine \(vm.name)", cliPreview: "container machine stop \(Command.quote(vm.name))",
                                  buttonLabel: "Stop ↵", action: .stopMachine(name: vm.name))
                }
                return Parsed(title: "Start Linux machine \(vm.name)", cliPreview: "container machine run --name \(Command.quote(vm.name))",
                              buttonLabel: "Start ↵", runsInTerminal: true, action: .startMachine(name: vm.name))
            }
        }

        // `disk` / `disk usage` / `df` / `system df` / bare `prune` / bare `clean` (`container clean <id>` stays rawCLI)
        let isBareCleanUtility = !startsWithContainer && verb == "clean" && rest.isEmpty
        let isDiskUtility = !startsWithContainer && verb == "disk" && (rest.isEmpty || (rest.count == 1 && rest[0].lowercased() == "usage"))
        if isDiskUtility || verb == "df" || (verb == "system" && rest.first?.lowercased() == "df") || isBarePruneUtility || isBareCleanUtility {
            return Parsed(title: "Inspect disk usage & safe cleanup", cliPreview: "container system df",
                          buttonLabel: "Open ↵", action: .openDisk)
        }

        // `kubeconfig [cluster]` or `cluster write-config [--name <cluster>]` (extra flags like `--kubeconfig` pass through as rawCLI)
        let isSimpleWriteConfig: Bool = {
            if verb == "kubeconfig" { return !rest.contains(where: { $0.hasPrefix("-") }) }
            guard verb == "cluster", rest.first?.lowercased() == "write-config" else { return false }
            let afterSub = Array(rest.dropFirst())
            let unknownFlags = afterSub.filter { $0.hasPrefix("-") && $0 != "--name" }
            return unknownFlags.isEmpty
        }()
        if isSimpleWriteConfig {
            let explicit = rest.last(where: { $0.lowercased() != "write-config" && !$0.hasPrefix("-") })
            guard let clusterName = explicit ?? context.clusters.first?.name else {
                return Parsed(
                    title: "No clusters",
                    cliPreview: "",
                    buttonLabel: "Create cluster",
                    isWarning: true,
                    action: .noClusters
                )
            }
            return Parsed(
                title: "Write kubeconfig for \(clusterName)",
                cliPreview: "container cluster write-config --name \(Command.quote(clusterName))",
                buttonLabel: "Write ↵",
                action: .writeKubeconfig(cluster: clusterName)
            )
        }

        // `label:env=prod` / `-l env` (1.8.0 `container list --label`): the columns highlight matching containers,
        // and Enter runs the same filter through the CLI.
        if !startsWithContainer, let filters = ContainerLabelFilter.query(trimmed) {
            let args = ContainerLabelFilter.listArguments(filters)
            let shown = filters.map(\.argument).joined(separator: ", ")
            return Parsed(title: "Containers with label \(shown)", cliPreview: "container " + args.map(Command.quote).joined(separator: " "),
                          buttonLabel: "List ↵", action: .rawCLI(arguments: args))
        }

        // Raw `container <args...>`
        if startsWithContainer {
            return Parsed(
                title: "Run Apple Container CLI command",
                cliPreview: quotedPreview,
                buttonLabel: "Run ↵",
                action: .rawCLI(arguments: tokens)
            )
        }

        return nil
    }
}

// MARK: - Engine-Offline State Reset, Poll Tiers, and ⌘K Dropdown Navigation

/// Snapshot of daemon-owned Apple Container runtime state. Calling `offlineReset()` clears live resources
/// and marks builder/system status offline whenever the engine stops or the CLI is missing so no stale
/// green "running" indicators remain across header segments, pinned tabs, or columns.
public struct SwitchboardDaemonState: Equatable, Sendable {
    public var containers: [ContainerRow]
    public var images: [ImageRow]
    public var networks: [NetworkRecord]
    public var volumes: [VolumeRecord]
    public var clusters: [ClusterRecord]
    public var clusterNodeSpecs: [String: String]
    public var machines: [MachineRecord]
    public var builderStatus: BuilderStatus?
    public var systemStatus: SystemStatusInfo?

    public init(
        containers: [ContainerRow] = [],
        images: [ImageRow] = [],
        networks: [NetworkRecord] = [],
        volumes: [VolumeRecord] = [],
        clusters: [ClusterRecord] = [],
        clusterNodeSpecs: [String: String] = [:],
        machines: [MachineRecord] = [],
        builderStatus: BuilderStatus? = nil,
        systemStatus: SystemStatusInfo? = nil
    ) {
        self.containers = containers; self.images = images; self.networks = networks; self.volumes = volumes
        self.clusters = clusters; self.clusterNodeSpecs = clusterNodeSpecs; self.machines = machines
        self.builderStatus = builderStatus; self.systemStatus = systemStatus
    }

    /// Returns a clean offline state when the Apple Container engine is stopped or the CLI is missing.
    public static func offlineReset() -> SwitchboardDaemonState {
        SwitchboardDaemonState()
    }
}

/// Polling tier defining the exact read-only `container` CLI commands executed per refresh mode.
public enum SwitchboardPollTier: Equatable, Sendable {
    /// Arca in the background, with or without the menu bar icon (every 30 s): engine reachability and container list only.
    case backgroundMenuBar
    /// Window active (every 6 s): fast runtime resources shown across Switchboard columns (excluding stats).
    case activeFast
    /// Window active (every 45 s or on-demand): fast resources plus secondary system/host/machine/node reads.
    case activeFull

    public var commandPaths: [[String]] {
        switch self {
        case .backgroundMenuBar:
            return [["list", "--all", "--format", "json"]]
        case .activeFast:
            return [
                ["list", "--all", "--format", "json"],
                ["image", "list", "--format", "json"],
                ["network", "list", "--format", "json"],
                ["volume", "list", "--format", "json"],
                ["cluster", "list", "--format", "json"]
            ]
        case .activeFull:
            return Self.activeFast.commandPaths + [
                ["system", "df", "--format", "json"],
                ["system", "status", "--format", "json"],
                ["builder", "status", "--format", "json"],
                ["registry", "list", "--format", "json"],
                ["system", "dns", "list", "--format", "json"],
                ["system", "property", "list", "--format", "json"],
                ["machine", "list", "--format", "json"],
                ["cluster", "list", "--nodes"]
            ]
        }
    }

    public var readsAuxiliaryResources: Bool {
        self == .activeFast || self == .activeFull
    }
}

/// Pure wrap-around keyboard selection index helper for the inline `⌘K` command dropdown.
public enum SwitchboardDropdownSelection {
    public enum Step: Equatable, Sendable { case up, down }

    /// Advances `current` within `0..<count` with wrap-around; returns `nil` when `count <= 0`.
    public static func move(current: Int?, step: Step, count: Int) -> Int? {
        guard count > 0 else { return nil }
        switch step {
        case .down:
            guard let current, (0..<count).contains(current) else { return 0 }
            return (current + 1) % count
        case .up:
            guard let current, (0..<count).contains(current) else { return count - 1 }
            return (current - 1 + count) % count
        }
    }

    /// Clamps an existing selection when the visible item count changes (returns `nil` when empty).
    public static func clamp(_ current: Int?, count: Int) -> Int? {
        guard count > 0, let current else { return nil }
        return min(max(current, 0), count - 1)
    }
}

// MARK: - Exec Availability, Exact Form Command Drafts, Token Wrapping, and Trace Bar Layout

/// Determines whether inline Exec / interactive shell is available for a resource and gives an accurate message when not.
public struct SwitchboardExecStatus: Equatable, Sendable {
    public var available: Bool
    public var unavailableMessage: String

    public init(available: Bool, unavailableMessage: String) {
        self.available = available
        self.unavailableMessage = unavailableMessage
    }

    public static func evaluate(
        target: SwitchboardResourceID,
        engineRunning: Bool,
        containerRunning: Bool = false,
        nodeRunning: Bool = false,
        machineRunning: Bool = false
    ) -> SwitchboardExecStatus {
        guard engineRunning else {
            return .init(available: false, unavailableMessage: "Engine is stopped. Start Apple Container to run commands or open a shell.")
        }
        switch target {
        case .container:
            return containerRunning
                ? .init(available: true, unavailableMessage: "")
                : .init(available: false, unavailableMessage: "Start this container to run commands or open an interactive shell.")
        case .clusterNode(let cluster, _):
            return nodeRunning
                ? .init(available: true, unavailableMessage: "")
                : .init(available: false, unavailableMessage: "This node is stopped; inspect its logs or recreate cluster \(cluster).")
        case .machine:
            return machineRunning
                ? .init(available: true, unavailableMessage: "")
                : .init(available: false, unavailableMessage: "Start this machine to run commands or open an interactive shell.")
        case .engine:
            return .init(available: false, unavailableMessage: "Exec is not available for the engine. Select a running container, cluster node, or machine.")
        case .builder:
            return .init(available: false, unavailableMessage: "Exec is not available for the BuildKit builder.")
        case .cluster(let name):
            return .init(available: false, unavailableMessage: "Select a running node in \(name) to run commands or open an interactive shell.")
        default:
            return .init(available: false, unavailableMessage: "Exec is not available for this resource.")
        }
    }
}

/// Pure Run-form draft that validates fields and produces identical argv tokens for both the live command preview and execution.
public struct SwitchboardRunDraft: Equatable, Sendable {
    public var image: String
    public var name: String
    public var hostPort: String
    public var containerPort: String
    public var network: String
    public var volume: String
    public var cpus: String
    public var memory: String
    public var env: String

    public init(
        image: String = "",
        name: String = "",
        hostPort: String = "",
        containerPort: String = "",
        network: String = "default",
        volume: String = "",
        cpus: String = "2",
        memory: String = "512m",
        env: String = ""
    ) {
        self.image = image; self.name = name; self.hostPort = hostPort; self.containerPort = containerPort
        self.network = network; self.volume = volume; self.cpus = cpus; self.memory = memory; self.env = env
    }

    private var trimmedHostPort: String { hostPort.trimmingCharacters(in: .whitespaces) }
    private var trimmedContainerPort: String { containerPort.trimmingCharacters(in: .whitespaces) }
    private var trimmedNetwork: String { network.trimmingCharacters(in: .whitespaces) }
    private var trimmedVolume: String { volume.trimmingCharacters(in: .whitespaces) }
    private var trimmedCPUs: String { cpus.trimmingCharacters(in: .whitespaces) }
    private var trimmedMemory: String { memory.trimmingCharacters(in: .whitespaces) }
    private var trimmedImage: String { image.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    private var envEntries: [String] { Self.environmentEntries(env) }

    /// The `KEY=value` entries typed on one line. A comma ends an entry only when another `KEY=` follows it, so a value
    /// keeps its own commas (`HOSTS=a,b, LOG_LEVEL=debug`); a line break always does.
    public static func environmentEntries(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).flatMap { line -> [String] in
            var entries: [String] = []
            for piece in line.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
                let startsEntry = piece.range(of: #"^\s*[A-Za-z_][A-Za-z0-9_.-]*="#, options: .regularExpression) != nil
                if startsEntry || entries.isEmpty { entries.append(piece) } else { entries[entries.count - 1] += "," + piece }
            }
            return entries
        }
        .map { entry in
            // A separating comma left at the end (`A=1,`) isn't part of the value.
            var entry = entry.trimmingCharacters(in: .whitespaces)
            while entry.hasSuffix(",") { entry = String(entry.dropLast()).trimmingCharacters(in: .whitespaces) }
            return entry
        }
        .filter { !$0.isEmpty }
    }

    public func runOptions() -> RunOptions {
        var opts = RunOptions(image: trimmedImage)
        opts.name = trimmedName
        opts.network = trimmedNetwork
        if !trimmedHostPort.isEmpty && !trimmedContainerPort.isEmpty {
            opts.ports = ["\(trimmedHostPort):\(trimmedContainerPort)"]
        } else if !trimmedHostPort.isEmpty {
            opts.ports = ["\(trimmedHostPort):"]
        } else if !trimmedContainerPort.isEmpty {
            opts.ports = [":\(trimmedContainerPort)"]
        }
        if !trimmedVolume.isEmpty { opts.volumes = [trimmedVolume] }
        if let parsedCPUs = Int(trimmedCPUs), parsedCPUs > 0 { opts.cpus = parsedCPUs }
        opts.memory = trimmedMemory
        opts.environment = envEntries
        return opts
    }

    public var problem: String? {
        if !trimmedHostPort.isEmpty && trimmedContainerPort.isEmpty {
            return "Enter the container port for host :\(trimmedHostPort)."
        }
        if trimmedHostPort.isEmpty && !trimmedContainerPort.isEmpty {
            return "Enter the host port for container :\(trimmedContainerPort)."
        }
        if trimmedCPUs.isEmpty || (Int(trimmedCPUs) ?? 0) <= 0 {
            return "CPUs must be a positive whole number."
        }
        return runOptions().problem
    }

    public func runArguments() throws -> [String] {
        if let problem { throw ArcaError.message(problem) }
        return try runOptions().arguments()
    }

    /// Exact command tokens built strictly from the current field values (never fabricates unset values).
    /// When the draft is valid, `previewTokens()` equals `["container"] + (try runArguments()).map(Command.quote)`.
    public func previewTokens() -> [String] {
        if problem == nil, let args = try? runArguments() {
            return ["container"] + args.map(Command.quote)
        }
        var tokens = ["container", "run", "--detach"]
        if !trimmedCPUs.isEmpty { tokens += ["--cpus", Command.quote(trimmedCPUs)] }
        if !trimmedMemory.isEmpty { tokens += ["--memory", Command.quote(trimmedMemory)] }
        if !trimmedName.isEmpty { tokens += ["--name", Command.quote(trimmedName)] }
        if !trimmedNetwork.isEmpty { tokens += ["--network", Command.quote(trimmedNetwork)] }
        if !trimmedHostPort.isEmpty || !trimmedContainerPort.isEmpty {
            let h = trimmedHostPort.isEmpty ? "<host>" : trimmedHostPort
            let c = trimmedContainerPort.isEmpty ? "<container-port>" : trimmedContainerPort
            tokens += ["--publish", Command.quote("\(h):\(c)")]
        }
        for entry in envEntries { tokens += ["--env", Command.quote(entry)] }
        if !trimmedVolume.isEmpty { tokens += ["--volume", Command.quote(trimmedVolume)] }
        tokens.append(trimmedImage.isEmpty ? "<image>" : Command.quote(trimmedImage))
        return tokens
    }
}

/// The Deck's Build panel: a project folder plus a build command typed the way the user knows it (`docker build -t
/// app:dev .`), translated by `BuildCommandLine` into `container build` with paths resolved against the folder.
public struct SwitchboardBuildDraft: Equatable, Sendable {
    public var folder: String
    public var command: String

    public init(folder: String = "", command: String = "") {
        self.folder = folder; self.command = command
    }

    public var resolvedFolder: String {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "" : (trimmed as NSString).expandingTildeInPath
    }

    /// What an empty command field means once a folder is chosen.
    public static func defaultCommand(for folder: String) -> String {
        "docker build -t " + BuildOptions.suggestedTag(for: folder) + " ."
    }

    private var effectiveCommand: String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty && !resolvedFolder.isEmpty ? Self.defaultCommand(for: resolvedFolder) : trimmed
    }

    public func translation() throws -> BuildCommandLine {
        let line = effectiveCommand
        if line.isEmpty { throw ArcaError.message("Choose the project folder, then type or paste a build command.") }
        // Relative paths need a folder to mean something; absolute ones don't.
        return try BuildCommandLine.parse(line, folder: resolvedFolder)
    }

    public func buildOptions() -> BuildOptions? { try? translation().options }

    public var notes: [String] { (try? translation().notes) ?? [] }

    public var problem: String? {
        do {
            let options = try translation().options
            if resolvedFolder.isEmpty && !options.context.hasPrefix("/") { return "Choose the project folder the command runs in." }
            return options.problem
        } catch { return error.localizedDescription }
    }

    public func previewTokens() -> [String] {
        if let options = buildOptions() {
            var tokens = ["container"] + options.commandArguments().map(Command.quote)
            for push in options.pushArguments() { tokens += ["&&", "container"] + push.map(Command.quote) }
            return tokens
        }
        return ["container", "build", "--progress", "plain", "<context-dir>"]
    }
}

/// Splits a formatted CLI preview string into atomic tokens at unquoted spaces so flags like `--publish` never wrap mid-token.
public enum SwitchboardCommandTokens {
    public static func split(_ commandLine: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in commandLine {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && !inSingle {
                current.append(ch)
                escaped = true
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
                current.append(ch)
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
                current.append(ch)
            } else if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty { result.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

/// Pure horizontal fit calculation for the Signal Trace bar so chips never clip mid-word at `1280×800`.
public enum SwitchboardTraceBarLayout {
    /// Returns how many leading link chips fit completely inside `availableWidth`.
    /// When not all chips fit, reserves `moreChipWidth` so `+N more` and `Clear trace` remain completely visible.
    public static func visibleCount(
        itemWidths: [Double],
        availableWidth: Double,
        moreChipWidth: Double = 66,
        spacing: Double = 5
    ) -> Int {
        guard !itemWidths.isEmpty, availableWidth > 0 else { return 0 }
        let totalAll = itemWidths.reduce(0, +) + spacing * Double(max(0, itemWidths.count - 1))
        if totalAll <= availableWidth { return itemWidths.count }
        let budget = availableWidth - moreChipWidth - spacing
        guard budget > 0 else { return 0 }
        var used: Double = 0
        var count = 0
        for width in itemWidths {
            let step = count == 0 ? width : spacing + width
            if used + step > budget { break }
            used += step
            count += 1
        }
        return count
    }
}

/// Content-based identity for the three Switchboard columns (left-to-right: 01 containers, 02 storage, 03 clusters).
public enum SwitchboardColumn: CaseIterable, Equatable, Hashable, Sendable {
    case containers
    case storage
    case clusters
}

/// Pure collapse state, toggle rules, and fluid width allocation for the three Switchboard columns.
public struct SwitchboardColumnLayout: Equatable, Sendable {
    public private(set) var containersCollapsed: Bool
    public private(set) var storageCollapsed: Bool
    public private(set) var clustersCollapsed: Bool

    public init(containersCollapsed: Bool = false, storageCollapsed: Bool = false, clustersCollapsed: Bool = false) {
        if containersCollapsed && storageCollapsed && clustersCollapsed {
            self.containersCollapsed = false
            self.storageCollapsed = true
            self.clustersCollapsed = true
        } else {
            self.containersCollapsed = containersCollapsed
            self.storageCollapsed = storageCollapsed
            self.clustersCollapsed = clustersCollapsed
        }
    }

    public func isCollapsed(_ column: SwitchboardColumn) -> Bool {
        switch column {
        case .containers: containersCollapsed
        case .storage: storageCollapsed
        case .clusters: clustersCollapsed
        }
    }

    /// Toggles `column` while keeping at least one column open.
    /// Returns `false` when collapsing would close the last open column.
    @discardableResult
    public mutating func toggle(_ column: SwitchboardColumn) -> Bool {
        setCollapsed(!isCollapsed(column), for: column)
    }

    /// Sets `column`'s collapsed state while keeping at least one column open.
    /// Returns `false` when collapsing would close the last open column.
    @discardableResult
    public mutating func setCollapsed(_ collapsed: Bool, for column: SwitchboardColumn) -> Bool {
        var next = self
        switch column {
        case .containers: next.containersCollapsed = collapsed
        case .storage: next.storageCollapsed = collapsed
        case .clusters: next.clustersCollapsed = collapsed
        }
        if next.containersCollapsed && next.storageCollapsed && next.clustersCollapsed {
            return false
        }
        self = next
        return true
    }

    public struct Widths: Equatable, Sendable {
        public var containers: Double
        public var storage: Double
        public var clusters: Double

        public init(containers: Double, storage: Double, clusters: Double) {
            self.containers = containers
            self.storage = storage
            self.clusters = clusters
        }
    }

    /// Computes horizontal column widths (01 containers, 02 storage, 03 clusters).
    /// Volumes & Images (storage) is never the narrowest column at 1440×900 (and not cramped at 1280×800),
    /// and absorbs the freed width when Clusters & VMs collapses.
    public func widths(
        totalWidth: Double,
        railWidth: Double = 38,
        columnGutter: Double = 16,
        outerPadding: Double = 12
    ) -> Widths {
        let chrome = outerPadding * 2 + columnGutter * 2
        let w = max(totalWidth - chrome, 600)
        let r = railWidth
        switch (containersCollapsed, storageCollapsed, clustersCollapsed) {
        case (false, false, true):
            // Clusters & VMs collapsed: Volumes & Images takes the freed width.
            let containers = max(440, floor(w * 0.44))
            let storage = max(320, w - containers - r)
            return Widths(containers: containers, storage: storage, clusters: r)
        case (true, false, false):
            let avail = w - r
            let clusters = floor(avail * 0.44)
            return Widths(containers: r, storage: avail - clusters, clusters: clusters)
        case (false, true, false):
            let avail = w - r
            let containers = floor(avail * 0.62)
            return Widths(containers: containers, storage: r, clusters: avail - containers)
        case (false, true, true):
            return Widths(containers: w - 2 * r, storage: r, clusters: r)
        case (true, false, true):
            return Widths(containers: r, storage: w - 2 * r, clusters: r)
        case (true, true, false):
            return Widths(containers: r, storage: r, clusters: w - 2 * r)
        default:
            // All three open (all-collapsed is prevented by init/toggle/setCollapsed).
            let containers = max(440, floor(w * 0.43))
            let clusters = max(270, floor(w * 0.27))
            let storage = max(300, w - containers - clusters)
            return Widths(containers: containers, storage: storage, clusters: clusters)
        }
    }
}

/// Single-slot memoization cache keyed by an `Equatable` input snapshot.
public struct ValueMemo<Key: Equatable, Value> {
    private var lastKey: Key?
    private var lastValue: Value?

    public init() {}

    public mutating func get(for key: Key, compute: () -> Value) -> Value {
        if let lastKey, lastKey == key, let lastValue {
            return lastValue
        }
        let value = compute()
        lastKey = key
        lastValue = value
        return value
    }

    public mutating func invalidate() {
        lastKey = nil
        lastValue = nil
    }
}

/// Visual highlight state for a Switchboard resource row.
public enum SwitchboardHighlight: Equatable, Sendable {
    case normal
    case selected
    case related
    case traced
    case tracedOrigin
}

/// Pre-resolved visual state passed as a value to a single Switchboard row view,
/// decoupling rows from global selection, trace, and command-bar state.
public struct SwitchboardRowVisualState: Equatable, Sendable {
    public var highlight: SwitchboardHighlight
    public var dimmed: Bool
    public var relation: String?
    public var isSelected: Bool

    public var opacity: Double { dimmed ? 0.40 : 1.0 }

    public init(
        highlight: SwitchboardHighlight = .normal,
        dimmed: Bool = false,
        relation: String? = nil,
        isSelected: Bool = false
    ) {
        self.highlight = highlight
        self.dimmed = dimmed
        self.relation = relation
        self.isSelected = isSelected
    }
}

/// Pre-resolved visual state for a network rail header and section in Column 01.
public struct SwitchboardNetworkVisualState: Equatable, Sendable {
    public var isTraced: Bool
    public var isSelected: Bool
    public var dimmed: Bool

    public var opacity: Double { dimmed ? 0.44 : 1.0 }

    public init(isTraced: Bool = false, isSelected: Bool = false, dimmed: Bool = false) {
        self.isTraced = isTraced
        self.isSelected = isSelected
        self.dimmed = dimmed
    }
}

/// Snapshot of selection, trace, related-storage, and command-filter state computed once per state change
/// and queried per row to produce an `Equatable` `SwitchboardRowVisualState`.
public struct SwitchboardVisualContext: Equatable, Sendable {
    public var focusedTarget: SwitchboardResourceID?
    public var trace: SwitchboardTrace.Result?
    public var relatedStorage: Set<SwitchboardResourceID>
    public var trimmedQuery: String
    public var lowercasedQuery: String
    public var labelFilters: [ContainerLabelFilter]?
    public var filterByQuery: Bool

    public init(
        focusedTarget: SwitchboardResourceID?,
        trace: SwitchboardTrace.Result?,
        relatedStorage: Set<SwitchboardResourceID>,
        commandQuery: String,
        hasParsedCommand: Bool
    ) {
        self.focusedTarget = focusedTarget
        self.trace = trace
        self.relatedStorage = relatedStorage
        let raw = commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trimmedQuery = raw
        self.lowercasedQuery = raw.lowercased()
        let labels = ContainerLabelFilter.query(raw)
        self.labelFilters = labels
        self.filterByQuery = labels != nil || (!raw.isEmpty && !hasParsedCommand)
    }

    /// `labels` is set for containers: a `label:` query (`ContainerLabelFilter.query`) matches only containers.
    /// `searchableFields` is evaluated lazily only when text filtering is active.
    public func rowState(
        for id: SwitchboardResourceID,
        searchableFields: @autoclosure () -> [String] = [],
        labels: [String: String]? = nil
    ) -> SwitchboardRowVisualState {
        let isFocused = focusedTarget == id
        let rel = trace?.relations[id]
        let isTraced = trace != nil && (trace?.origin == id || rel != nil)

        let qHit: Bool = if let labelFilters {
            labels.map { ContainerLabelFilter.matches($0, all: labelFilters) } ?? false
        } else if filterByQuery {
            searchableFields().contains { $0.lowercased().contains(lowercasedQuery) }
        } else {
            false
        }

        let dimmed: Bool = if filterByQuery { !qHit } else if trace != nil { !isTraced } else { false }
        let isRelated = trace == nil && !filterByQuery && relatedStorage.contains(id)

        let isTraceOrigin = trace?.origin == id
        let highlight: SwitchboardHighlight = if isFocused && isTraceOrigin {
            .tracedOrigin
        } else if isFocused {
            .selected
        } else if isTraced || qHit {
            .traced
        } else if isRelated {
            .related
        } else {
            .normal
        }
        return SwitchboardRowVisualState(
            highlight: highlight,
            dimmed: dimmed,
            relation: rel,
            isSelected: isFocused
        )
    }

    public func networkState(name: String, memberContainerIDs: [String]) -> SwitchboardNetworkVisualState {
        groupState(.network(name), memberContainerIDs: memberContainerIDs)
    }

    /// A compose stack's header in Column 01: same rules as a network header.
    public func stackState(name: String, memberContainerIDs: [String]) -> SwitchboardNetworkVisualState {
        groupState(.stack(name), memberContainerIDs: memberContainerIDs)
    }

    private func groupState(_ netID: SwitchboardResourceID, memberContainerIDs: [String]) -> SwitchboardNetworkVisualState {
        let netTraced = trace?.origin == netID || trace?.relations[netID] != nil
        let netSelected = focusedTarget == netID
        let childTraced = memberContainerIDs.contains { cid in
            let id = SwitchboardResourceID.container(cid)
            return trace?.origin == id || trace?.relations[id] != nil
        }
        let dimmed = trace != nil && !netTraced && !childTraced && trimmedQuery.isEmpty
        return SwitchboardNetworkVisualState(isTraced: netTraced, isSelected: netSelected, dimmed: dimmed)
    }
}
