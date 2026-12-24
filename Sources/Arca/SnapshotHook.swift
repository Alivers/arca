import SwiftUI
import AppKit
import ArcaCore

/// Environment gate for the inert verification snapshot hook.
/// Both flags stay completely inert in normal app execution.
enum SnapshotMode {
    private static let env = ProcessInfo.processInfo.environment

    static let outputDirectory: String? = {
        let dir = env["ARCA_SNAPSHOT_DIR"] ?? ""
        return dir.isEmpty ? nil : dir
    }()

    /// Sample mode requires BOTH `ARCA_SNAPSHOT_DIR` and `ARCA_SNAPSHOT_SAMPLE=1`.
    /// When enabled, the app never invokes `container` CLI commands or network checks.
    static let isSampleMode: Bool = outputDirectory != nil && env["ARCA_SNAPSHOT_SAMPLE"] == "1"

    /// Live sample window: sample mode plus `ARCA_SNAPSHOT_LIVE=1` opens the sample overview at 1440x900 and
    /// keeps it running (no captures, no exit), so real Liquid Glass can be inspected or screenshotted by hand.
    static let isLiveSample: Bool = isSampleMode && env["ARCA_SNAPSHOT_LIVE"] == "1"

    /// `ARCA_SNAPSHOT_ONLY=menubar` limits sample mode to the menu bar panel captures.
    static let onlyMenuBar: Bool = isSampleMode && env["ARCA_SNAPSHOT_ONLY"] == "menubar"

    /// The hook is capturing PNGs (and controls the appearance itself).
    static let isCapturing: Bool = outputDirectory != nil && !isLiveSample

    /// Offscreen captures (`cacheDisplay`) cannot rasterize `.glassEffect`, so they draw the opaque fallback;
    /// normal execution and the live sample window use real glass.
    static let usesOpaqueFallback: Bool = isCapturing
}

/// Snapshot-only sample data payload (lives strictly inside the Arca app target).
struct SnapshotSamplePayload {
    var installedVersion: String
    var systemStatus: SystemStatusInfo
    var containers: [ContainerRow]
    var images: [ImageRow]
    var networks: [NetworkRecord]
    var volumes: [VolumeRecord]
    var clusters: [ClusterRecord]
    var clusterNodeSpecs: [String: String]
    var machines: [MachineRecord]
    var builderStatus: BuilderStatus
    var registries: [RegistryRecord]
    var dnsDomains: [DNSDomainRecord]
    var diskUsage: SystemDiskUsage
    var bundleSizes: [String: Int64] = [:]
    var machineSizes: [String: Int64] = [:]
    var hostDisk: HostDiskCapacity? = nil
    var liveMetrics: [String: ContainerMetricSample]
    var liveNetworkRates: [String: LiveNetworkRate]
    var activeAlerts: [ResourceAlert]
    var changes: [ChangeEvent]
    var pinnedTabs: [SwitchboardResourceID]
    var activeTarget: SwitchboardResourceID
    var composeFiles: [String: ComposeFileRead] = [:]
    var composeRecents: [String] = []
    var composeHealth: [String: ComposeHealth] = [:]
}

enum SnapshotSampleData {
    static func makePayload() -> SnapshotSamplePayload {
        let now = Date()

        func details(
            nets: [ContainerDetails.Network],
            mounts: [ContainerDetails.Mount] = [],
            cmd: [String] = [],
            workdir: String = "/app",
            env: [String] = [],
            cpus: Int? = nil,
            memoryLimitBytes: UInt64? = nil
        ) -> ContainerDetails {
            var d = ContainerDetails()
            d.created = now.addingTimeInterval(-7200)
            d.started = now.addingTimeInterval(-3600)
            d.networks = nets
            d.mounts = mounts
            d.command = cmd
            d.workingDirectory = workdir
            d.user = "0:0"
            d.environment = env
            d.platform = "linux/arm64"
            d.cpus = cpus
            d.memoryLimitBytes = memoryLimitBytes
            return d
        }

        var containers: [ContainerRow] = [
            ContainerRow(
                id: "web-api",
                name: "web-api",
                image: "web-api:dev",
                state: "running",
                status: "2 CPU · 512 MB",
                ports: "8080→8080/tcp",
                portMappings: [PortMapping(hostAddress: "127.0.0.1", hostPort: 8080, containerPort: 8080)],
                details: details(
                    nets: [
                        .init(name: "default", address: "192.168.64.4", gateway: "192.168.64.1", macAddress: "fe:14:47:51:23:04", hostname: "web-api", mtu: 1500, aliases: ["api.container.local"]),
                        .init(name: "backend", address: "192.168.65.12", gateway: "192.168.65.1", macAddress: "fe:14:47:52:10:0c", hostname: "web-api", mtu: 1500)
                    ],
                    mounts: [.init(kind: "volume", source: "app-config", destination: "/etc/app", readOnly: true)],
                    cmd: ["./server", "--port", "8080"],
                    env: ["APP_ENV=development", "DATABASE_URL=postgres://db.container.local:5432/app", "JWT_SECRET=demo-token-secret"],
                    cpus: 2,
                    memoryLimitBytes: 512 * 1_048_576
                )
            ),
            ContainerRow(
                id: "caddy-proxy",
                name: "caddy-proxy",
                image: "caddy:2.9-alpine",
                state: "running",
                status: "1 CPU · 256 MB",
                ports: "443→443/tcp, 80→80/tcp",
                portMappings: [
                    PortMapping(hostAddress: "127.0.0.1", hostPort: 443, containerPort: 443),
                    PortMapping(hostAddress: "127.0.0.1", hostPort: 80, containerPort: 80)
                ],
                details: details(
                    nets: [.init(name: "default", address: "192.168.64.5", gateway: "192.168.64.1", macAddress: "fe:14:47:51:23:05", hostname: "caddy-proxy", mtu: 1500)],
                    mounts: [.init(kind: "volume", source: "app-config", destination: "/etc/caddy", readOnly: true)],
                    cmd: ["caddy", "run", "--config", "/etc/caddy/Caddyfile"],
                    cpus: 1,
                    memoryLimitBytes: 256 * 1_048_576
                )
            ),
            ContainerRow(
                id: "queue-worker",
                name: "queue-worker",
                image: "web-api:dev",
                state: "unknown",
                status: "2 CPU · 512 MB",
                ports: "",
                details: details(
                    nets: [.init(name: "default", address: "192.168.64.6", gateway: "192.168.64.1", macAddress: "fe:14:47:51:23:06", hostname: "queue-worker", mtu: 1500)],
                    mounts: [.init(kind: "volume", source: "app-config", destination: "/etc/app", readOnly: true)],
                    cmd: ["./worker", "--concurrency", "4"],
                    cpus: 2,
                    memoryLimitBytes: 512 * 1_048_576
                )
            ),
            ContainerRow(
                id: "postgres",
                name: "postgres",
                image: "postgres:17",
                state: "running",
                status: "2 CPU · 1 GB",
                ports: "5432→5432/tcp",
                portMappings: [PortMapping(hostAddress: "127.0.0.1", hostPort: 5432, containerPort: 5432)],
                details: details(
                    nets: [.init(name: "backend", address: "192.168.65.10", gateway: "192.168.65.1", macAddress: "fe:14:47:52:10:0a", hostname: "postgres", mtu: 1500, aliases: ["db.container.local"])],
                    mounts: [.init(kind: "volume", source: "pgdata", destination: "/var/lib/postgresql/data", readOnly: false)],
                    cmd: ["docker-entrypoint.sh", "postgres"],
                    workdir: "/",
                    env: ["POSTGRES_DB=app", "POSTGRES_USER=arca", "POSTGRES_PASSWORD=local-dev-pass"],
                    cpus: 2,
                    memoryLimitBytes: 1_024 * 1_048_576
                )
            ),
            ContainerRow(
                id: "billing-svc",
                name: "billing-svc",
                image: "web-api:dev",
                state: "running",
                status: "2 CPU · 512 MB",
                ports: "8090→8090/tcp",
                portMappings: [PortMapping(hostAddress: "127.0.0.1", hostPort: 8090, containerPort: 8090)],
                details: details(
                    nets: [.init(name: "backend", address: "192.168.65.11", gateway: "192.168.65.1", macAddress: "fe:14:47:52:10:0b", hostname: "billing-svc", mtu: 1500)],
                    mounts: [
                        .init(kind: "volume", source: "app-config", destination: "/etc/app", readOnly: true)
                    ],
                    cmd: ["./billing", "--listen", ":8090"],
                    cpus: 2,
                    memoryLimitBytes: 512 * 1_048_576
                )
            ),
            ContainerRow(
                id: "db-migrate",
                name: "db-migrate",
                image: "postgres:17",
                state: "stopped",
                status: "1 CPU · 256 MB",
                ports: "",
                details: details(
                    nets: [.init(name: "backend", address: "", gateway: "192.168.65.1", hostname: "db-migrate")],
                    mounts: [.init(kind: "volume", source: "pgdata", destination: "/var/lib/postgresql/data", readOnly: false)],
                    cmd: ["psql", "-f", "/migrations/004_indexes.sql"],
                    cpus: 1,
                    memoryLimitBytes: 256 * 1_048_576
                )
            ),
            ContainerRow(
                id: "seed-job",
                name: "seed-job",
                image: "web-api:dev",
                state: "stopped",
                status: "1 CPU · 256 MB",
                ports: "",
                details: details(
                    nets: [.init(name: "backend", address: "", gateway: "192.168.65.1", hostname: "seed-job")],
                    mounts: [],
                    cmd: ["./seed", "--fixtures"],
                    cpus: 1,
                    memoryLimitBytes: 256 * 1_048_576
                )
            )
        ]

        var networks: [NetworkRecord] = [
            NetworkRecord(
                name: "default",
                subnet: "192.168.64.0/24",
                gateway: "192.168.64.1",
                ipv6Subnet: "fdab:b3e5:32b3:16a9::/64",
                mode: "nat",
                isBuiltin: true,
                creationDate: now.addingTimeInterval(-86_400 * 14),
                plugin: "container-network-vmnet",
                labels: ["com.apple.container.resource.role": "builtin"]
            ),
            NetworkRecord(
                name: "backend",
                subnet: "192.168.65.0/24",
                gateway: "192.168.65.1",
                ipv6Subnet: "",
                mode: "nat",
                isBuiltin: false,
                creationDate: now.addingTimeInterval(-86_400 * 5),
                plugin: "container-network-vmnet"
            )
        ]

        let defaultCapacity: Int64 = 512 * 1024 * 1024 * 1024
        let volumes: [VolumeRecord] = [
            VolumeRecord(name: "pgdata", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/pgdata/volume.img", capacityBytes: defaultCapacity, usedBytes: 1_240_000_000),
            VolumeRecord(name: "app-config", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/app-config/volume.img", capacityBytes: defaultCapacity, usedBytes: 24_576),
            VolumeRecord(name: "scratch-export", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/scratch-export/volume.img", capacityBytes: defaultCapacity, usedBytes: 628_000_000),
            VolumeRecord(name: "tmp-scratch", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/tmp-scratch/volume.img", capacityBytes: defaultCapacity, usedBytes: 12_582_912)
        ]

        let images: [ImageRow] = [
            ImageRow(reference: "web-api:dev", repository: "web-api", tag: "dev", digest: "sha256:8f41c9a2e011", size: "182 MB", sizeBytes: 182_000_000, created: now.addingTimeInterval(-900)),
            ImageRow(reference: "postgres:17", repository: "postgres", tag: "17", digest: "sha256:2d94e1b0a781", size: "438 MB", sizeBytes: 438_000_000, created: now.addingTimeInterval(-86_400 * 5)),
            ImageRow(reference: "caddy:2.9-alpine", repository: "caddy", tag: "2.9-alpine", digest: "sha256:5e21a4b891c2", size: "48 MB", sizeBytes: 48_000_000, created: now.addingTimeInterval(-86_400 * 4)),
            ImageRow(reference: "kindest/node:v1.32.2", repository: "kindest/node", tag: "v1.32.2", digest: "sha256:91e74fa311b0", size: "1.02 GB", sizeBytes: 1_020_000_000, created: now.addingTimeInterval(-86_400 * 8)),
            ImageRow(reference: "ghcr.io/apple/container-builder-shim/builder:0.13.3", repository: "ghcr.io/apple/container-builder-shim/builder", tag: "0.13.3", digest: "sha256:3b129e0f44a0", size: "260 MB", sizeBytes: 260_000_000, created: now.addingTimeInterval(-86_400 * 10)),
            // Unused & dangling images
            ImageRow(reference: "golang:1.23", repository: "golang", tag: "1.23", digest: "sha256:bb3410dc9923", size: "812 MB", sizeBytes: 812_000_000, created: now.addingTimeInterval(-86_400 * 31)),
            ImageRow(reference: "python:3.12-slim", repository: "python", tag: "3.12-slim", digest: "sha256:cc5621ba7734", size: "490 MB", sizeBytes: 490_000_000, created: now.addingTimeInterval(-86_400 * 19)),
            ImageRow(reference: "web-api@sha256:7c90e1f4ab2190cd", repository: "web-api", tag: "<none>", digest: "sha256:7c90e1f4ab2190cd", size: "176 MB", sizeBytes: 176_000_000, created: now.addingTimeInterval(-86_400 * 6)),
            ImageRow(reference: "node:20-alpine", repository: "node", tag: "20-alpine", digest: "sha256:aa1209fe8812", size: "148 MB", sizeBytes: 148_000_000, created: now.addingTimeInterval(-86_400 * 24))
        ]

        let clusters: [ClusterRecord] = [
            ClusterRecord(
                name: "cluster-dev",
                kubernetesVersion: "v1.32.2",
                cni: nil,
                sharedImageStore: true,
                removeWhenStopped: false,
                created: now.addingTimeInterval(-86_400 * 3),
                state: .degraded,
                nodes: [
                    .init(name: "cluster-dev", roles: ["control-plane"], state: "running", addresses: ["192.168.66.10"], ports: ["6443"]),
                    .init(name: "cluster-dev-worker-1", roles: ["worker"], state: "running", addresses: ["192.168.66.11"]),
                    .init(name: "cluster-dev-worker-2", roles: ["worker"], state: "stopped", addresses: ["192.168.66.12"])
                ]
            )
        ]

        let clusterNodeSpecs: [String: String] = [
            "cluster-dev": "4 CPU · 4 GB",
            "cluster-dev-worker-1": "2 CPU · 2 GB",
            "cluster-dev-worker-2": "2 CPU · 2 GB"
        ]

        let machines: [MachineRecord] = [
            MachineRecord(name: "ubuntu-dev", state: "running", ip: "192.168.67.5", cpus: "4", memory: "4 GB", disk: "40 GB", isDefault: true),
            MachineRecord(name: "fedora-arm", state: "stopped", ip: "", cpus: "2", memory: "2 GB", disk: "20 GB", isDefault: false)
        ]

        let builder = BuilderStatus(
            id: "buildkit",
            state: "running",
            image: "ghcr.io/apple/container-builder-shim/builder:0.13.3",
            cpus: 2,
            memoryBytes: 2 * 1024 * 1024 * 1024,
            ip: "192.168.64.2"
        )

        let bundleSizes: [String: Int64] = [
            "web-api": 210_000_000,
            "postgres": 320_000_000,
            "billing-svc": 140_000_000,
            "caddy-proxy": 62_000_000,
            "queue-worker": 95_000_000,
            "db-migrate": 134_000_000,
            "seed-job": 78_000_000,
            "buildkit": 1_800_000_000,
            "cluster-dev": 480_000_000,
            "cluster-dev-worker-1": 310_000_000,
            "cluster-dev-worker-2": 210_000_000,
            // The running machine's container bundle; a stopped machine has none (it is removed when it stops).
            "ubuntu-dev-3f9a1c": 190_000_000,
            "shop-web": 41_000_000,
            "shop-api": 88_000_000,
            "shop-worker": 52_000_000,
            "shop-db": 164_000_000,
            "shop-cache": 23_000_000
        ]

        let disk = SystemDiskUsage(
            containers: .init(total: 13, active: 8, sizeInBytes: 4_139_000_000, reclaimable: 627_000_000),
            images: .init(total: 9, active: 5, sizeInBytes: 3_180_000_000, reclaimable: 1_510_000_000),
            volumes: .init(total: 4, active: 2, sizeInBytes: 1_880_607_488, reclaimable: 640_582_912)
        )
        let hostDisk = HostDiskCapacity(availableBytes: 182_000_000_000, totalBytes: 994_000_000_000)

        // The builder, as `container list` reports it after a build.
        var builderDetails = details(
            nets: [.init(name: "default", address: "192.168.64.2", gateway: "192.168.64.1", macAddress: "fe:14:47:51:23:02", hostname: "buildkit", mtu: 1500)],
            cpus: 2,
            memoryLimitBytes: UInt64(builder.memoryBytes)
        )
        builderDetails.labels = ["com.apple.container.plugin": "builder", "com.apple.container.resource.role": "builder"]
        containers.append(ContainerRow(
            id: builder.id, name: builder.id, image: builder.image, state: "running", status: "2 CPU · 2 GB", ports: "", details: builderDetails
        ))

        // A compose stack ("shop", started with arca up) and a remembered one that is down ("blog").
        let compose = composeSample(now: now)
        containers += compose.containers
        networks += compose.networks

        var metrics: [String: ContainerMetricSample] = [
            "buildkit": .init(cpuPercent: 1, memoryBytes: 412_000_000, history: [1, 2, 1, 1, 3, 1, 1, 1]),
            "web-api": .init(cpuPercent: 27, memoryBytes: 184_000_000, history: [18, 22, 26, 21, 29, 24, 31, 27]),
            "caddy-proxy": .init(cpuPercent: 8, memoryBytes: 54_000_000, history: [6, 8, 7, 9, 8, 11, 9, 8]),
            "postgres": .init(cpuPercent: 16, memoryBytes: 312_000_000, history: [14, 16, 15, 19, 17, 22, 18, 16]),
            "billing-svc": .init(cpuPercent: 12, memoryBytes: 142_000_000, history: [11, 13, 12, 15, 14, 16, 13, 12])
        ]
        metrics["shop-api"] = .init(cpuPercent: 9, memoryBytes: 96_000_000, history: [6, 9, 8, 11, 7, 10, 9, 9])
        metrics["shop-db"] = .init(cpuPercent: 4, memoryBytes: 128_000_000, history: [3, 4, 4, 5, 4, 6, 4, 4])

        let netRates: [String: LiveNetworkRate] = [
            "web-api": .init(rx: 38_400, tx: 19_200),
            "caddy-proxy": .init(rx: 24_600, tx: 14_800),
            "postgres": .init(rx: 52_000, tx: 18_500),
            "billing-svc": .init(rx: 12_400, tx: 6_200)
        ]

        let alerts: [ResourceAlert] = [
            ResourceAlert(
                containerID: "queue-worker",
                containerName: "queue-worker",
                rule: .nonZeroExit,
                triggeredAt: now.addingTimeInterval(-180),
                title: "queue-worker: Exited with code 137",
                detail: "Unexpected exit (code 137)"
            )
        ]

        let changes: [ChangeEvent] = [
            ChangeEvent(
                time: now.addingTimeInterval(-180),
                tone: .bad,
                isNew: true,
                text: "queue-worker reported unknown runtime state",
                cliCommand: "container inspect queue-worker",
                target: .container("queue-worker")
            ),
            ChangeEvent(
                time: now.addingTimeInterval(-420),
                tone: .warn,
                isNew: true,
                text: "cluster-dev-worker-2 stopped (cluster degraded)",
                cliCommand: "container logs -n 300 cluster-dev-worker-2",
                target: .clusterNode(cluster: "cluster-dev", node: "cluster-dev-worker-2")
            ),
            ChangeEvent(
                time: now.addingTimeInterval(-1800),
                tone: .ok,
                isNew: false,
                text: "Started postgres on backend (192.168.65.10)",
                cliCommand: "container start postgres",
                target: .container("postgres")
            )
        ]

        return SnapshotSamplePayload(
            installedVersion: "1.8.0",
            systemStatus: SystemStatusInfo(
                status: "running",
                clientVersion: "1.8.0",
                serverVersion: "1.8.0",
                hostOS: "macOS 27.0",
                hostArch: "arm64",
                hostCPUs: 12,
                appRoot: "/Users/dev/Library/Application Support/com.apple.container"
            ),
            containers: containers,
            images: images,
            networks: networks,
            volumes: volumes,
            clusters: clusters,
            clusterNodeSpecs: clusterNodeSpecs,
            machines: machines,
            builderStatus: builder,
            registries: [RegistryRecord(hostname: "ghcr.io", username: "dev")],
            dnsDomains: [DNSDomainRecord(domain: "container.local")],
            diskUsage: disk,
            bundleSizes: bundleSizes,
            machineSizes: ["ubuntu-dev": 6_400_000_000, "fedora-arm": 2_100_000_000],
            hostDisk: hostDisk,
            liveMetrics: metrics,
            liveNetworkRates: netRates,
            activeAlerts: alerts,
            changes: changes,
            pinnedTabs: [
                .container("web-api"),
                .container("postgres"),
                .container("queue-worker"),
                .clusterNode(cluster: "cluster-dev", node: "cluster-dev-worker-2")
            ],
            activeTarget: .container("web-api"),
            composeFiles: compose.files,
            composeRecents: compose.recents,
            composeHealth: ["shop-db": .healthy]
        )
    }

    /// The sample with `count` more containers, for the menu bar panel: three compose stacks, containers with long names
    /// and wide ports, two unhealthy ones, a few stopped ones and more alerts than fit.
    static func crowdedPayload(adding count: Int) -> SnapshotSamplePayload {
        var sample = makePayload()
        let now = Date()
        let stacks: [(name: String, services: [String])] = [
            ("analytics", ["clickhouse", "ingest", "kafka", "query-gateway", "scheduler", "superset", "zookeeper"]),
            ("identity-platform", ["admin-console", "audit-log", "keycloak", "ldap-sync", "postgres"]),
            ("monitoring", ["alertmanager", "grafana", "loki", "node-exporter", "prometheus", "tempo"])
        ]
        var made: [(name: String, stack: String?, service: String)] = stacks.flatMap { stack in
            stack.services.map { ("\(stack.name)-\($0)", stack.name, $0) }
        }
        let loose = ["customer-notifications-dispatcher-staging", "feature-flags", "geo", "invoice-pdf-renderer", "mailpit", "minio",
                     "payments-reconciliation-nightly-worker", "redis", "search-indexer", "thumbnailer", "webhooks"]
        for index in 0..<max(0, count - made.count) {
            let name = loose[index % loose.count] + (index < loose.count ? "" : "-\(index / loose.count + 1)")
            made.append((name, nil, name))
        }
        for (index, entry) in made.prefix(count).enumerated() {
            var details = ContainerDetails()
            details.created = now.addingTimeInterval(-7200)
            details.started = now.addingTimeInterval(-3600)
            details.platform = "linux/arm64"
            if let stack = entry.stack { details.labels = [ComposeLabels.project: stack, ComposeLabels.service: entry.service] }
            let running = index % 7 != 5
            let port = index % 3 == 0 ? PortMapping(hostAddress: "127.0.0.1", hostPort: index % 2 == 0 ? 18_080 + index : 3_000 + index, containerPort: 80) : nil
            sample.containers.append(ContainerRow(
                id: entry.name, name: entry.name, image: "ghcr.io/acme/\(entry.service):2026.12", state: running ? "running" : "stopped",
                status: "1 CPU · 512 MB", ports: port.map { "\($0.hostPort)→80/tcp" } ?? "", portMappings: port.map { [$0] } ?? [], details: details))
            guard running else { continue }
            sample.liveMetrics[entry.name] = .init(cpuPercent: Double(index * 37 % 230) + 0.4, memoryBytes: UInt64(index * 97 % 1_900 + 40) * 1_048_576, history: [])
            sample.liveNetworkRates[entry.name] = .init(rx: Double(index) * 910_000, tx: Double(index) * 340_000)
        }
        for id in ["analytics-kafka", "mailpit"] where sample.containers.contains(where: { $0.id == id }) { sample.composeHealth[id] = .unhealthy }
        sample.composeHealth["analytics-ingest"] = .starting
        for id in ["analytics-clickhouse", "monitoring-prometheus", "identity-platform-postgres", "postgres"] where sample.containers.contains(where: { $0.id == id }) {
            sample.activeAlerts.append(ResourceAlert(containerID: id, containerName: id, rule: .cpuHigh, triggeredAt: now.addingTimeInterval(-400),
                                                     title: "\(id): CPU high", detail: "97% of 8 CPU for 5 min"))
        }
        return sample
    }

    /// The panel's live stats in sample mode, from the sample's metrics with a 2 GB limit each.
    static func menuBarStats(ids: [String], metrics: [String: ContainerMetricSample]) -> [ContainerStats] {
        ids.compactMap { id in
            guard let metric = metrics[id] else { return nil }
            var json: [String: Any] = ["id": id, "memoryUsageBytes": metric.memoryBytes, "memoryLimitBytes": 2_147_483_648 as UInt64]
            if let cpu = metric.cpuPercent { json["cpuUtilization"] = cpu / 100 }
            guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
            return try? JSONDecoder().decode(ContainerStats.self, from: data)
        }
    }

    static let composePath = "/Users/dev/shop/compose.yaml"
    static let composeYAML = """
        name: shop
        services:
          web:
            image: caddy:2.9-alpine
            ports: ["8443:443"]
            networks: [front]
            depends_on: [api]
          api:
            image: web-api:dev
            networks: [front, back]
            environment:
              DATABASE_URL: postgres://db.shop:5432/shop
              CACHE_URL: redis://cache.shop:6379
            depends_on:
              db: {condition: service_healthy}
              cache: {condition: service_started}
          worker:
            image: web-api:dev
            command: ["./worker", "--queue", "orders"]
            networks: [back]
            depends_on: [api]
          db:
            image: postgres:17
            networks: [back]
            environment:
              PGDATA: /var/lib/postgresql/data/pgdata
            healthcheck:
              test: ["CMD-SHELL", "pg_isready -U shop"]
              interval: 10s
              retries: 3
          cache:
            image: redis:7-alpine
            networks: [back]
        networks:
          front:
          back:

        """

    /// The sample stacks: "shop" with its containers and networks (api's configuration changed since it started, worker
    /// exited) and a remembered "blog" file whose stack is down. Built from inline YAML; nothing is read from disk.
    static func composeSample(now: Date) -> (containers: [ContainerRow], networks: [NetworkRecord], files: [String: ComposeFileRead], recents: [String]) {
        let blogPath = "/Users/dev/blog/compose.yaml"
        let blogYAML = "services:\n  ghost:\n    image: ghost:5\n    ports: [\"2368:2368\"]\n"
        guard let shop = try? ComposeLoader.load(text: composeYAML, file: composePath, directory: "/Users/dev/shop", projectName: nil,
                                                 environment: [:], dotEnv: nil),
              let blog = try? ComposeLoader.load(text: blogYAML, file: blogPath, directory: "/Users/dev/blog", projectName: nil,
                                                 environment: [:], dotEnv: nil)
        else { return ([], [], [:], []) }
        let subnets = ["shop_front": ("192.168.70", "front"), "shop_back": ("192.168.71", "back")]
        let networks = subnets.keys.sorted().map { name in
            NetworkRecord(name: name, subnet: "\(subnets[name]!.0).0/24", gateway: "\(subnets[name]!.0).1", mode: "nat",
                          creationDate: now.addingTimeInterval(-5400), plugin: "container-network-vmnet",
                          labels: [ComposeLabels.project: "shop", ComposeLabels.network: subnets[name]!.1])
        }
        let presets = CLIDefaults.load().sizePresets
        var rows: [ContainerRow] = []
        for (index, service) in shop.services.enumerated() {
            let name = ComposePlanner.containerName(service, project: shop)
            let hash = (try? ComposePlanner.runArguments(service, project: shop, presets: presets, envFileText: { _ in nil }).hash) ?? ""
            var details = ContainerDetails()
            details.created = now.addingTimeInterval(-5400)
            details.started = now.addingTimeInterval(-5300)
            details.networks = service.networks.enumerated().map { offset, use in
                let net = shop.network(use.key)?.name ?? use.key
                let prefix = subnets[net]?.0 ?? "192.168.70"
                return ContainerDetails.Network(name: net, address: "\(prefix).\(index + 2)", gateway: "\(prefix).1", hostname: name,
                                                aliases: [offset == 0 ? "\(service.name).shop" : "\(service.name).\(use.key).shop"])
            }
            details.platform = "linux/arm64"
            details.labels = [ComposeLabels.project: "shop", ComposeLabels.service: service.name, ComposeLabels.file: composePath,
                              ComposeLabels.configHash: service.name == "api" ? "c0ffee" : hash]
            let running = service.name != "worker"
            let ports = service.name == "web" ? [PortMapping(hostAddress: "127.0.0.1", hostPort: 8443, containerPort: 443)] : []
            rows.append(ContainerRow(id: name, name: name, image: ComposePlanner.imageName(service, project: shop),
                                     state: running ? "running" : "stopped", status: "1 CPU · 256 MB",
                                     ports: ports.isEmpty ? "" : "8443→443/tcp", portMappings: ports, details: details))
        }
        return (rows, networks, [composePath: .loaded(shop), blogPath: .loaded(blog)], [composePath, blogPath])
    }

    static func stackLogs(_ stack: ComposeStack) -> [ComposeStackLogs.Line] {
        guard stack.name == "shop" else { return [] }
        return ComposeStackLogs.merge([
            (service: "db", text: "2026-12-20T09:12:01Z LOG:  database system is ready to accept connections\n2026-12-20T09:14:40Z LOG:  checkpoint complete: wrote 12 buffers"),
            (service: "cache", text: "2026-12-20T09:12:01Z * Ready to accept connections tcp"),
            (service: "api", text: "2026-12-20T09:12:13Z INFO  connected to postgres://db.shop:5432/shop\n2026-12-20T09:12:13Z INFO  listening on :8080\n2026-12-20T09:15:02Z INFO  GET /v1/orders 200 9.8ms"),
            (service: "worker", text: "2026-12-20T09:12:14Z INFO  worker started queue=orders\n2026-12-20T09:13:50Z ERROR lost connection to cache; exiting (code 1)"),
            (service: "web", text: "2026-12-20T09:12:15Z {\"level\":\"info\",\"msg\":\"serving initial configuration\"}")
        ])
    }

    static func logs(for target: SwitchboardResourceID) -> String {
        switch target {
        case .container("web-api"):
            return """
            2026-12-11T13:38:01Z INFO  web-api listening on :8080 (alias api.container.local)
            2026-12-11T13:38:04Z INFO  connected to postgres://db.container.local:5432/app pool=8
            2026-12-11T13:39:12Z INFO  GET /v1/orders 200 11.4ms trace=8f2a9c
            2026-12-11T13:39:48Z INFO  POST /v1/invoices 201 18.9ms trace=91bc04
            2026-12-11T13:40:15Z WARN  queue-worker heartbeat missed (12s); jobs buffered in redis
            2026-12-11T13:40:31Z INFO  GET /healthz 200 0.8ms
            """
        case .container("postgres"):
            return """
            2026-12-11 13:20:02.114 UTC [1] LOG:  starting PostgreSQL 17.2 on aarch64-unknown-linux-musl
            2026-12-11 13:20:02.119 UTC [1] LOG:  listening on IPv4 address "0.0.0.0", port 5432
            2026-12-11 13:20:02.156 UTC [27] LOG:  database system was shut down at 2026-12-11 13:19:58 UTC
            2026-12-11 13:20:02.189 UTC [1] LOG:  database system is ready to accept connections
            2026-12-11 13:38:04.412 UTC [42] LOG:  connection authorized: user=arca database=app
            2026-12-11 13:40:10.004 UTC [25] LOG:  checkpoint complete: wrote 48 buffers (0.3%); 0 WAL file(s) added
            """
        case .container("queue-worker"):
            return """
            2026-12-11T13:37:44Z INFO  worker started concurrency=4 queue=invoices
            2026-12-11T13:38:29Z WARN  runtime heartbeat lost; status reported as unknown
            2026-12-11T13:38:30Z WARN  inspect container configuration or restart via CLI
            """
        default:
            return "2026-12-11T13:40:00Z INFO  sample log stream for \(target.id)\n"
        }
    }

    static func inspectJSON(for target: SwitchboardResourceID) -> String {
        "{\n  \"id\": \"\(target.id)\",\n  \"mode\": \"snapshot-sample\"\n}\n"
    }

    static func latestStatsTimestamp(containerID: String, now: Date = Date()) -> Date? {
        switch containerID {
        case "db-migrate":
            return now.addingTimeInterval(-7_200) // Ran 2 hours ago
        case "cluster-dev-worker-2":
            return now.addingTimeInterval(-420)   // Stopped 7 minutes ago
        case "queue-worker":
            return now.addingTimeInterval(-180)
        default:
            return now
        }
    }

    /// Deterministic synthetic history for snapshot sample mode (zero randomness, zero CLI or DB calls).
    static func statsSeries(
        containerID: String,
        range: StatsTimeRange,
        cpuCores: Int? = nil,
        memoryLimitBytes: UInt64? = nil,
        now: Date = Date()
    ) -> StatsSeries {
        let startDate = now.addingTimeInterval(-range.duration)
        let seed = containerID.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let phase = Double(abs(seed) % 97) * 0.13

        let defaultMemLimit: UInt64 = switch containerID {
        case "postgres": 1_024 * 1_048_576
        case "caddy-proxy", "db-migrate": 256 * 1_048_576
        case "cluster-dev": 4_096 * 1_048_576
        case "cluster-dev-worker-1", "cluster-dev-worker-2": 2_048 * 1_048_576
        default: 512 * 1_048_576
        }
        let memLimit = memoryLimitBytes ?? defaultMemLimit

        let baseCPU: Double = switch containerID {
        case "web-api": 28
        case "postgres": 19
        case "caddy-proxy": 9
        case "billing-svc": 14
        case "db-migrate": 44
        case "cluster-dev": 36
        default: 18
        }
        let baseMemFrac: Double = switch containerID {
        case "web-api": 0.36
        case "postgres": 0.31
        case "caddy-proxy": 0.21
        case "billing-svc": 0.28
        case "db-migrate": 0.48
        default: 0.32
        }
        let basePids: Double = switch containerID {
        case "web-api": 14
        case "postgres": 22
        case "caddy-proxy": 6
        case "billing-svc": 11
        case "db-migrate": 4
        case "cluster-dev": 48
        default: 16
        }

        let step: TimeInterval = switch range {
        case .live: 2
        case .oneHour: 30
        case .sixHours: 120
        case .twentyFourHours: 360
        case .sevenDays: 2_400
        }

        // Stopped targets only have samples during their earlier active run.
        let activeCutoff: Date? = switch containerID {
        case "db-migrate": now.addingTimeInterval(-7_200)
        case "cluster-dev-worker-2": now.addingTimeInterval(-420)
        case "queue-worker": now.addingTimeInterval(-180)
        default: nil
        }

        let isStopped = activeCutoff != nil
        if range == .live && isStopped {
            return .empty(range: range, now: now)
        }

        var points: [StatsChartPoint] = []
        var t = startDate.timeIntervalSince1970
        let end = now.timeIntervalSince1970
        let span = max(1, end - t)

        let webAPIEpisodes = containerID == "web-api" ? sampleWebAPIEpisodes(range: range, now: now) : nil

        while t <= end {
            let frac = (t - startDate.timeIntervalSince1970) / span
            let ts = Date(timeIntervalSince1970: t)

            if let cutoff = activeCutoff {
                if containerID == "db-migrate" {
                    // Short 45-minute migration run ending 2 hours ago.
                    let runStart = cutoff.addingTimeInterval(-2_700)
                    if ts < runStart || ts > cutoff { t += step; continue }
                } else if ts > cutoff {
                    t += step; continue
                }
            } else if range == .sixHours || range == .twentyFourHours || range == .sevenDays {
                // Insert one deterministic maintenance gap in the middle so gap-breaking is exercised cleanly.
                if frac > 0.36 && frac < 0.44 {
                    t += step; continue
                }
            }

            let wave1 = sin(frac * .pi * 6 + phase)
            let wave2 = cos(frac * .pi * 15 + phase * 1.7)
            let burst = max(0, sin(frac * .pi * 2.5 + phase * 0.5))
            let maxCPU = Double((cpuCores ?? 2) * 100)
            var cpu = min(maxCPU * 0.92, max(1.2, baseCPU + wave1 * 9.5 + wave2 * 4.2 + burst * 14.0))
            var memFrac = min(0.88, max(0.08, baseMemFrac + wave1 * 0.06 + frac * 0.04))

            if let eps = webAPIEpisodes {
                // Align synthetic peaks with the exact episode timestamps and durations reported by `events(...)`.
                if ts >= eps.cpuStart && ts <= eps.cpuEnd {
                    cpu = maxCPU * 0.96
                }
                if ts >= eps.memStart && ts <= eps.memEnd {
                    memFrac = 0.97
                }
            }

            let cpuPeak = min(maxCPU * 0.99, cpu * 1.05 + 2.0)
            let memBytes = UInt64(Double(memLimit) * memFrac)
            let memPeak = min(memLimit, UInt64(Double(memBytes) * 1.02))

            let rxRate = max(600, (18_000 + wave1 * 9_500 + burst * 28_000) * (containerID == "postgres" ? 1.8 : 1.0))
            let txRate = max(300, (7_500 + wave2 * 3_200 + burst * 11_000) * (containerID == "web-api" ? 1.5 : 0.9))
            let pids = max(1, (basePids + wave1 * 2.5 + (burst > 0.7 ? 3 : 0)).rounded())

            points.append(StatsChartPoint(
                timestamp: ts,
                cpuPercent: cpu,
                cpuPeakPercent: cpuPeak,
                memoryUsageBytes: memBytes,
                memoryPeakBytes: memPeak,
                memoryLimitBytes: memLimit,
                networkRxRate: rxRate,
                networkTxRate: txRate,
                numProcesses: pids,
                numProcessesPeak: UInt64(pids)
            ))
            t += step
        }

        var series = StatsHistory.finalizeSeries(points, range: range, startDate: startDate, endDate: now)
        series.memoryLimitBytes = memLimit
        return series
    }

    /// Single source of truth for `web-api` sample episode windows so shaded bands, synthetic peaks,
    /// and stated durations agree exactly on every history range.
    private static func sampleWebAPIEpisodes(
        range: StatsTimeRange,
        now: Date
    ) -> (cpuStart: Date, cpuDuration: Int, cpuEnd: Date, memStart: Date, memDuration: Int, memEnd: Date)? {
        guard range.usesHistory else { return nil }
        let start = now.addingTimeInterval(-range.duration)
        let span = range.duration
        let (cpuDur, memDur): (Int, Int) = switch range {
        case .live: (0, 0)
        case .oneHour: (180, 240)       // 3 min, 4 min
        case .sixHours: (720, 1_080)    // 12 min, 18 min
        case .twentyFourHours: (2_400, 3_600) // 40 min, 1h
        case .sevenDays: (14_400, 21_600)     // 4h, 6h
        }
        let cpuStart = start.addingTimeInterval(span * 0.22)
        let memStart = start.addingTimeInterval(span * 0.68)
        return (
            cpuStart: cpuStart,
            cpuDuration: cpuDur,
            cpuEnd: cpuStart.addingTimeInterval(TimeInterval(cpuDur)),
            memStart: memStart,
            memDuration: memDur,
            memEnd: memStart.addingTimeInterval(TimeInterval(memDur))
        )
    }

    /// Deterministic synthetic timeline events aligned with `statsSeries` for snapshot sample captures.
    static func events(containerID: String, range: StatsTimeRange, now: Date = Date()) -> [ResourceEvent] {
        let start = now.addingTimeInterval(-range.duration)
        let span = range.duration

        switch containerID {
        case "web-api":
            guard let eps = sampleWebAPIEpisodes(range: range, now: now) else { return [] }
            return [
                ResourceEvent(containerID: containerID, timestamp: start.addingTimeInterval(span * 0.12), kind: .exited, exitCode: 137),
                ResourceEvent(containerID: containerID, timestamp: start.addingTimeInterval(span * 0.155), kind: .restarted),
                ResourceEvent(containerID: containerID, timestamp: eps.cpuStart, kind: .cpuSpike, durationSeconds: eps.cpuDuration, peakValue: 9600),
                ResourceEvent(containerID: containerID, timestamp: eps.memStart, kind: .memoryAtLimit, durationSeconds: eps.memDuration, peakValue: Int64(498 * 1_048_576))
            ]
        case "db-migrate":
            let runEnd = now.addingTimeInterval(-7_200)
            let runStart = runEnd.addingTimeInterval(-2_700)
            return [
                ResourceEvent(containerID: containerID, timestamp: runStart, kind: .started),
                ResourceEvent(containerID: containerID, timestamp: runEnd, kind: .exited, exitCode: 0)
            ].filter { $0.timestamp >= start && $0.timestamp <= now }
        default:
            return []
        }
    }

    /// Deterministic aggregated network traffic for snapshot sample mode (zero CLI/DB calls).
    static func networkTraffic(
        networkName: String,
        members: [ContainerRow],
        range: StatsTimeRange,
        now: Date = Date()
    ) -> NetworkTrafficSummary {
        let startDate = now.addingTimeInterval(-range.duration)
        var memberSeries: [String: StatsSeries] = [:]
        var liveRates: [String: (rx: Double?, tx: Double?)] = [:]
        for member in members {
            let s = statsSeries(
                containerID: member.id,
                range: range,
                cpuCores: member.details?.cpus,
                memoryLimitBytes: member.details?.memoryLimitBytes,
                now: now
            )
            memberSeries[member.id] = s
            if member.running, let latest = s.latest {
                liveRates[member.id] = (latest.networkRxRate, latest.networkTxRate)
            }
        }
        return NetworkTrafficAggregator.aggregate(
            networkName: networkName,
            members: members,
            memberSeries: memberSeries,
            liveRates: liveRates,
            range: range,
            startDate: startDate,
            endDate: now
        )
    }
}

/// Inert verification hook: only active when `ARCA_SNAPSHOT_DIR` is set in the environment.
/// - Live mode (`ARCA_SNAPSHOT_DIR` only): sizes the main window to 1280x800 and 1440x900 in light and dark
///   appearances, waits for the first live refresh, writes the four PNGs, and exits.
/// - Sample mode (`ARCA_SNAPSHOT_DIR` + `ARCA_SNAPSHOT_SAMPLE=1`): runs zero `container` commands, writes no
///   files outside `ARCA_SNAPSHOT_DIR`, renders populated overview (header issues button + columns + full-width
///   logs deck) at 1440x900 and 1280x800, active trace at 1440x900, Deck Stats tab captures (`std-1h`, `tall-24h`
///   with gap + synced hover crosshair, `tall-7d`, `stopped` at 1440x900, plus `std-1280x800`), volume overview and
///   network overview at 1440x900, and the overview at 1120x700, in dark and light,
///   writes `switchboard-sample-overview-{dark,light}.png`, `switchboard-sample-trace-{dark,light}.png`,
///   `switchboard-sample-stats-{std-1h,tall-24h,tall-7d,stopped,std-1280x800}-{dark,light}.png`,
///   `switchboard-sample-volume-{dark,light}.png`, `switchboard-sample-network-{dark,light}.png`,
///   `switchboard-sample-disk-{std,tall,min}-{dark,light}.png`, `switchboard-sample-disk-std-1120x700-{dark,light}.png`,
///   `switchboard-sample-overview-1280x800-{dark,light}.png` and `switchboard-sample-overview-1120x700-{dark,light}.png`, and exits.
private struct SnapshotHookModifier: ViewModifier {
    let store: Store
    @ViewState<Bool> private var started = false

    func body(content: Content) -> some View {
        content.task {
            guard !started, let dir = SnapshotMode.outputDirectory else { return }
            started = true
            if SnapshotMode.isLiveSample {
                await showLiveSample()
            } else if SnapshotMode.isSampleMode {
                await runSampleSnapshots(directory: dir)
            } else {
                await runLiveSnapshots(directory: dir)
            }
        }
    }

    @MainActor
    private func runLiveSnapshots(directory: String) async {
        // Wait for the first live refresh to populate real Apple Container data.
        for _ in 0..<100 {
            if store.initialRefreshCompleted { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(500))

        guard let window = locateMainWindow() else {
            NSApp.terminate(nil)
            return
        }

        let dirURL = ensureDirectory(directory)
        let specs: [(width: CGFloat, height: CGFloat, appearance: NSAppearance.Name, file: String)] = [
            (1280, 800, .aqua, "switchboard-1280x800-light.png"),
            (1280, 800, .darkAqua, "switchboard-1280x800-dark.png"),
            (1440, 900, .aqua, "switchboard-1440x900-light.png"),
            (1440, 900, .darkAqua, "switchboard-1440x900-dark.png")
        ]

        for spec in specs {
            await capture(window: window, width: spec.width, height: spec.height, appearance: spec.appearance, to: dirURL.appendingPathComponent(spec.file))
        }

        NSApp.terminate(nil)
    }

    @MainActor
    private func showLiveSample() async {
        try? await Task.sleep(for: .milliseconds(350))
        guard let window = locateMainWindow() else { return }
        store.focus(.container("web-api"), subTab: .logsExec, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @MainActor
    private func runSampleSnapshots(directory: String) async {
        try? await Task.sleep(for: .milliseconds(350))
        guard let window = locateMainWindow() else {
            NSApp.terminate(nil)
            return
        }

        let dirURL = ensureDirectory(directory)
        if SnapshotMode.onlyMenuBar {
            await captureMenuBarPanels(to: dirURL)
            NSApp.terminate(nil)
            return
        }

        // State 1: Populated overview with header issues button, multi-network containers, degraded cluster, VMs, volumes, images.
        store.focus(.container("web-api"), subTab: .logsExec, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-light.png"))
        await capture(window: window, width: 1280, height: 800, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1280x800-dark.png"))
        await capture(window: window, width: 1280, height: 800, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1280x800-light.png"))

        // State 2: Active Signal Trace on postgres (trace bar + backend network, pgdata volume, postgres:17 image highlighted).
        store.focus(.container("postgres"), subTab: .logsExec, forceTrace: true)
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-trace-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-trace-light.png"))

        // State 2b: Compose stack "shop" — Topology with the Up plan, then Tall, then merged logs.
        store.focus(.stack("shop"), subTab: .overview, rememberSubTab: false, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-light.png"))
        store.deckHeight = .tall
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-tall-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-tall-light.png"))
        await capture(window: window, width: 1280, height: 800, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-tall-1280x800-light.png"))
        store.focus(.stack("shop"), subTab: .logsExec, rememberSubTab: false, noTrace: true)
        store.deckHeight = .std
        try? await Task.sleep(for: .milliseconds(300))
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stack-logs-dark.png"))
        store.preferredDeckSubTab = nil

        // State 3: Deck Stats tab — running container (web-api) at Std / 1H (1440x900 and 1280x800).
        store.snapshotStatsHoverFraction = nil
        store.snapshotStatsRange = .oneHour
        store.focus(.container("web-api"), subTab: .stats, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-std-1h-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-std-1h-light.png"))
        await capture(window: window, width: 1280, height: 800, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-std-1280x800-dark.png"))
        await capture(window: window, width: 1280, height: 800, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-std-1280x800-light.png"))

        // State 4: Deck Stats tab — Tall / 24H (2x2 grid, gap in line, synced hover crosshair + tooltip).
        store.snapshotStatsRange = .twentyFourHours
        store.snapshotStatsHoverFraction = 0.70
        store.deckHeight = .tall
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-tall-24h-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-tall-24h-light.png"))

        // State 5: Deck Stats tab — Tall / 7D (2x2 grid with daily weekday x-axis).
        store.snapshotStatsHoverFraction = nil
        store.snapshotStatsRange = .sevenDays
        store.deckHeight = .tall
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-tall-7d-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-tall-7d-light.png"))

        // State 6: Deck Stats tab — stopped container (db-migrate) at Std showing stored history.
        store.snapshotStatsHoverFraction = nil
        store.snapshotStatsRange = .sixHours
        store.focus(.container("db-migrate"), subTab: .stats, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-stopped-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-stats-stopped-light.png"))

        store.snapshotStatsRange = nil
        store.snapshotStatsHoverFraction = nil

        // State 7: Volume overview (real allocated usage of the volume image against its capacity).
        store.focus(.volume("pgdata"), subTab: .overview)
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-volume-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-volume-light.png"))

        // State 8: Network overview (mode, subnets, gateway, IP pool use, traffic, top talkers), as a header click opens it.
        store.snapshotNetworkRange = .oneHour
        store.selectNetwork("default")
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-network-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-network-light.png"))

        // State 8b: Network overview Traffic section in Tall height at 1440x900.
        store.deckHeight = .tall
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-network-traffic-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-network-traffic-light.png"))
        store.snapshotNetworkRange = nil

        // State 9: Disk overview mode at Std, Tall, Min (1440x900) and Std (1120x700 minimum width).
        store.clearTrace()
        store.deckMode = .disk
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-std-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-std-light.png"))

        store.deckHeight = .tall
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-tall-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-tall-light.png"))

        store.deckHeight = .min
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-min-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-min-light.png"))

        store.deckHeight = .std
        await capture(window: window, width: 1120, height: 700, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-std-1120x700-dark.png"))
        await capture(window: window, width: 1120, height: 700, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-disk-std-1120x700-light.png"))

        // State 10: The populated overview at the 1120x700 minimum window size.
        store.focus(.container("web-api"), subTab: .logsExec, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1120, height: 700, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1120x700-dark.png"))
        await capture(window: window, width: 1120, height: 700, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1120x700-light.png"))

        // State 11: Confirmation sheets (the sheet window alone), light and dark.
        let confirmations: [(String, @MainActor () -> Void)] = [
            ("prune-all", { self.store.confirmPruneAllSafe() }),
            ("unused-images", { self.store.confirmRemoveUnusedImages() }),
            ("delete-container", { if let c = self.store.containers.first(where: { $0.name == "postgres" }) { self.store.confirmDelete(c) } }),
            ("delete-volume", { self.store.confirmDeleteVolume("pgdata") }),
            ("stop-engine", { self.store.confirmStopEngine() }),
            ("quit", { self.store.confirmQuit() }),
            ("stack-down", { if let stack = self.store.composeStack("shop") { self.store.confirmStackDown(stack) } })
        ]
        for (name, show) in confirmations {
            for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (NSAppearance.Name.darkAqua, "dark")] {
                show()
                await captureSheet(of: window, appearance: appearance,
                                   to: dirURL.appendingPathComponent("switchboard-sample-confirm-\(name)-\(suffix).png"))
                store.dismissConfirmation()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }

        // State 12: The Updates sheet with something to update, then with nothing.
        for (name, pending) in [("available", true), ("current", false)] {
            store.applySnapshotUpdates(pending: pending)
            for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (NSAppearance.Name.darkAqua, "dark")] {
                store.present(.updates)
                await captureSheet(of: window, appearance: appearance,
                                   to: dirURL.appendingPathComponent("switchboard-sample-updates-\(name)-\(suffix).png"))
                store.dismissSheet()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }

        // State 13: The menu bar panel with a few and with many containers.
        await captureMenuBarPanels(to: dirURL)

        NSApp.terminate(nil)
    }

    /// Opens the real menu bar panel through its status item, so its window sizes itself as it does for the user, and
    /// writes `menubar-sample-<containers>-{dark,light}.png` plus `menubar-sample.txt` with each panel's frame against
    /// the screen's visible one.
    @MainActor
    private func captureMenuBarPanels(to dirURL: URL) async {
        var report: [String] = []
        for added in [0, 12, 24, 60] {
            store.applySnapshotSample(added == 0 ? SnapshotSampleData.makePayload() : SnapshotSampleData.crowdedPayload(adding: added))
            // One size with the update line.
            if added == 12 { store.applySnapshotUpdates(pending: true) }
            for (name, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (NSAppearance.Name.aqua, "light")] {
                let file = "menubar-sample-\(store.userContainers.count)-\(suffix).png"
                NSApp.appearance = NSAppearance(named: name)
                try? await Task.sleep(for: .milliseconds(200))
                guard let item = menuBarStatusItem() else { report.append("\(file): no status item"); continue }
                if let window = await openMenuBarPanel(item), let view = window.contentView?.superview ?? window.contentView {
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: dirURL.appendingPathComponent(file)) }
                    }
                    let screen = window.screen?.visibleFrame ?? .zero
                    let inside = window.frame.minY >= screen.minY && window.frame.maxY <= screen.maxY + 1
                    report.append("\(file): panel \(window.frame), screen \(screen), \(inside ? "fits" : "PAST THE SCREEN")")
                } else {
                    report.append("\(file): the panel did not open")
                }
                await closeMenuBarPanel(item)
            }
        }
        try? (report.joined(separator: "\n") + "\n").write(to: dirURL.appendingPathComponent("menubar-sample.txt"), atomically: true, encoding: .utf8)
    }

    /// The menu bar extra's status item. SwiftUI keeps it to itself; its window knows it.
    @MainActor
    private func menuBarStatusItem() -> NSStatusItem? {
        NSApp.windows.lazy
            .filter { $0.className.contains("NSStatusBarWindow") && $0.responds(to: NSSelectorFromString("statusItem")) }
            .compactMap { $0.value(forKey: "statusItem") as? NSStatusItem }.first
    }

    /// Opens the panel as a click does. Its button has no action to send: since macOS 27 the menu bar starts an expanded
    /// interface session on the item. Behind a locked screen the panel never becomes key, which is what starts its live
    /// numbers, so the hook says so itself.
    @MainActor
    private func openMenuBarPanel(_ item: NSStatusItem) async -> NSWindow? {
        let request = NSSelectorFromString("_requestExpandedInterfaceSession")
        guard item.responds(to: request) else { return nil }
        item.perform(request)
        for _ in 0..<40 where menuBarPanelWindow() == nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard let window = menuBarPanelWindow() else { return nil }
        if !window.isKeyWindow { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        try? await Task.sleep(for: .milliseconds(900))
        return window
    }

    @MainActor
    private func closeMenuBarPanel(_ item: NSStatusItem) async {
        let window = menuBarPanelWindow()
        item.expandedInterfaceSession?.cancel()
        for _ in 0..<40 where menuBarPanelWindow() != nil { try? await Task.sleep(for: .milliseconds(50)) }
        if let window { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window) }
    }

    @MainActor
    private func menuBarPanelWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.className.contains("MenuBarExtraWindow") }
    }

    /// Captures the sheet attached to `window` (a confirmation), which `capture` would miss: sheets are their own windows.
    @MainActor
    private func captureSheet(of window: NSWindow, appearance name: NSAppearance.Name, to url: URL) async {
        let appearance = NSAppearance(named: name)
        NSApp.appearance = appearance
        window.appearance = appearance
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(900))
        guard let sheet = window.attachedSheet, let view = sheet.contentView?.superview ?? sheet.contentView else { return }
        sheet.appearance = appearance
        view.layoutSubtreeIfNeeded()
        sheet.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(150))
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
        }
    }

    @MainActor
    private func locateMainWindow() -> NSWindow? {
        NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })
            ?? NSApp.mainWindow
            ?? NSApp.windows.first
    }

    private func ensureDirectory(_ directory: String) -> URL {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        return dirURL
    }

    @MainActor
    private func capture(window: NSWindow, width: CGFloat, height: CGFloat, appearance name: NSAppearance.Name, to url: URL) async {
        let appearance = NSAppearance(named: name)
        NSApp.appearance = appearance
        window.appearance = appearance
        window.setContentSize(NSSize(width: width, height: height))
        window.center()
        window.makeKeyAndOrderFront(nil)

        // Allow SwiftUI layout, color scheme resolution, and TextKit 2 log rendering to settle.
        try? await Task.sleep(for: .milliseconds(450))
        if let captureView = window.contentView?.superview ?? window.contentView {
            captureView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(150))

            let bounds = captureView.bounds
            if let rep = captureView.bitmapImageRepForCachingDisplay(in: bounds) {
                captureView.cacheDisplay(in: bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: url)
                }
            }
        }
    }
}

extension View {
    func snapshotHook(store: Store) -> some View {
        modifier(SnapshotHookModifier(store: store))
    }
}
