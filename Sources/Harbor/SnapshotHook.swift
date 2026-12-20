import SwiftUI
import AppKit
import HarborCore

/// Environment gate for the inert verification snapshot hook.
/// Both flags stay completely inert in normal app execution.
enum SnapshotMode {
    static var outputDirectory: String? {
        let dir = ProcessInfo.processInfo.environment["HARBOR_SNAPSHOT_DIR"] ?? ""
        return dir.isEmpty ? nil : dir
    }

    /// Sample mode requires BOTH `HARBOR_SNAPSHOT_DIR` and `HARBOR_SNAPSHOT_SAMPLE=1`.
    /// When enabled, the app never invokes `container` CLI commands or network checks.
    static var isSampleMode: Bool {
        outputDirectory != nil && ProcessInfo.processInfo.environment["HARBOR_SNAPSHOT_SAMPLE"] == "1"
    }

    /// Live sample window: sample mode plus `HARBOR_SNAPSHOT_LIVE=1` opens the sample overview at 1440x900 and
    /// keeps it running (no captures, no exit), so real Liquid Glass can be inspected or screenshotted by hand.
    static var isLiveSample: Bool {
        isSampleMode && ProcessInfo.processInfo.environment["HARBOR_SNAPSHOT_LIVE"] == "1"
    }

    /// The hook is capturing PNGs (and controls the appearance itself).
    static var isCapturing: Bool {
        outputDirectory != nil && !isLiveSample
    }

    /// Offscreen captures (`cacheDisplay`) cannot rasterize `.glassEffect`, so they draw the opaque fallback;
    /// normal execution and the live sample window use real glass.
    static var usesOpaqueFallback: Bool { isCapturing }
}

/// Snapshot-only sample data payload (lives strictly inside the Harbor app target).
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
    var liveMetrics: [String: ContainerMetricSample]
    var changes: [ChangeEvent]
    var pinnedTabs: [SwitchboardResourceID]
    var activeTarget: SwitchboardResourceID
}

enum SnapshotSampleData {
    static func makePayload() -> SnapshotSamplePayload {
        let now = Date()

        func details(
            nets: [ContainerDetails.Network],
            mounts: [ContainerDetails.Mount] = [],
            cmd: [String] = [],
            workdir: String = "/app",
            env: [String] = []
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
            return d
        }

        let containers: [ContainerRow] = [
            ContainerRow(
                id: "web-api",
                name: "web-api",
                image: "web-api:dev",
                state: "running",
                status: "2 CPU · 512 MB",
                ports: "8080→8080/tcp",
                portMappings: [PortMapping(hostAddress: "127.0.0.1", hostPort: 8080, containerPort: 8080)],
                details: details(
                    nets: [.init(name: "default", address: "192.168.64.4", gateway: "192.168.64.1", macAddress: "fe:14:47:51:23:04", hostname: "web-api", mtu: 1500, aliases: ["api.container.local"])],
                    mounts: [.init(kind: "volume", source: "app-config", destination: "/etc/app", readOnly: true)],
                    cmd: ["./server", "--port", "8080"],
                    env: ["APP_ENV=development", "DATABASE_URL=postgres://db.container.local:5432/app", "JWT_SECRET=demo-token-secret"]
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
                    cmd: ["caddy", "run", "--config", "/etc/caddy/Caddyfile"]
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
                    cmd: ["./worker", "--concurrency", "4"]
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
                    env: ["POSTGRES_DB=app", "POSTGRES_USER=harbor", "POSTGRES_PASSWORD=local-dev-pass"]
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
                    cmd: ["./billing", "--listen", ":8090"]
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
                    cmd: ["psql", "-f", "/migrations/004_indexes.sql"]
                )
            )
        ]

        let networks: [NetworkRecord] = [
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
            VolumeRecord(name: "build-cache", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/build-cache/volume.img", capacityBytes: defaultCapacity, usedBytes: 628_000_000),
            VolumeRecord(name: "tmp-scratch", driver: "local", format: "ext4", source: "/Users/dev/Library/Application Support/com.apple.container/volumes/tmp-scratch/volume.img", capacityBytes: defaultCapacity, usedBytes: 12_582_912)
        ]

        let images: [ImageRow] = [
            ImageRow(reference: "web-api:dev", repository: "web-api", tag: "dev", digest: "sha256:8f41c9a2e011", size: "182M", created: now.addingTimeInterval(-900)),
            ImageRow(reference: "postgres:17", repository: "postgres", tag: "17", digest: "sha256:2d94e1b0a781", size: "438M", created: now.addingTimeInterval(-86_400 * 5)),
            ImageRow(reference: "caddy:2.9-alpine", repository: "caddy", tag: "2.9-alpine", digest: "sha256:5e21a4b891c2", size: "48M", created: now.addingTimeInterval(-86_400 * 4)),
            ImageRow(reference: "kindest/node:v1.32.2", repository: "kindest/node", tag: "v1.32.2", digest: "sha256:91e74fa311b0", size: "1.0G", created: now.addingTimeInterval(-86_400 * 8)),
            // Unused images grouped behind one dashed row
            ImageRow(reference: "node:20-alpine", repository: "node", tag: "20-alpine", digest: "sha256:aa1209fe8812", size: "148M", created: now.addingTimeInterval(-86_400 * 24)),
            ImageRow(reference: "golang:1.23", repository: "golang", tag: "1.23", digest: "sha256:bb3410dc9923", size: "812M", created: now.addingTimeInterval(-86_400 * 31)),
            ImageRow(reference: "python:3.12-slim", repository: "python", tag: "3.12-slim", digest: "sha256:cc5621ba7734", size: "490M", created: now.addingTimeInterval(-86_400 * 19))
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

        let disk = SystemDiskUsage(
            containers: .init(total: 6, active: 4, sizeInBytes: 940_000_000, reclaimable: 210_000_000),
            images: .init(total: 7, active: 4, sizeInBytes: 3_120_000_000, reclaimable: 1_450_000_000),
            volumes: .init(total: 4, active: 2, sizeInBytes: 1_880_000_000, reclaimable: 640_000_000)
        )

        let metrics: [String: ContainerMetricSample] = [
            "web-api": .init(cpuPercent: 27, memoryBytes: 184_000_000, history: [18, 22, 26, 21, 29, 24, 31, 27]),
            "caddy-proxy": .init(cpuPercent: 8, memoryBytes: 54_000_000, history: [6, 8, 7, 9, 8, 11, 9, 8]),
            "postgres": .init(cpuPercent: 16, memoryBytes: 312_000_000, history: [14, 16, 15, 19, 17, 22, 18, 16]),
            "billing-svc": .init(cpuPercent: 12, memoryBytes: 142_000_000, history: [11, 13, 12, 15, 14, 16, 13, 12])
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
            liveMetrics: metrics,
            changes: changes,
            pinnedTabs: [
                .container("web-api"),
                .container("postgres"),
                .container("queue-worker"),
                .clusterNode(cluster: "cluster-dev", node: "cluster-dev-worker-2")
            ],
            activeTarget: .container("web-api")
        )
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
            2026-12-11 13:38:04.412 UTC [42] LOG:  connection authorized: user=harbor database=app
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
}

/// Inert verification hook: only active when `HARBOR_SNAPSHOT_DIR` is set in the environment.
/// - Live mode (`HARBOR_SNAPSHOT_DIR` only): sizes the main window to 1280x800 and 1440x900 in light and dark
///   appearances, waits for the first live refresh, writes the four PNGs, and exits.
/// - Sample mode (`HARBOR_SNAPSHOT_DIR` + `HARBOR_SNAPSHOT_SAMPLE=1`): runs zero `container` commands, renders
///   populated overview (header issues button + columns + full-width logs deck) at 1440x900 and 1280x800 plus
///   active trace, volume overview and network overview at 1440x900 plus the overview at 1120x700, in dark and light,
///   writes `switchboard-sample-overview-{dark,light}.png`, `switchboard-sample-trace-{dark,light}.png`,
///   `switchboard-sample-volume-{dark,light}.png`, `switchboard-sample-network-{dark,light}.png`,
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

        // State 3: Volume overview (real allocated usage of the volume image against its capacity).
        store.focus(.volume("pgdata"), subTab: .overview)
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-volume-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-volume-light.png"))

        // State 4: Network overview (mode, subnets, gateway, IP pool use, members), as a header click opens it.
        store.selectNetwork("default")
        store.deckHeight = .std
        await capture(window: window, width: 1440, height: 900, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-network-dark.png"))
        await capture(window: window, width: 1440, height: 900, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-network-light.png"))

        // State 5: The populated overview at the 1120x700 minimum window size.
        store.focus(.container("web-api"), subTab: .logsExec, noTrace: true)
        store.clearTrace()
        store.deckHeight = .std
        await capture(window: window, width: 1120, height: 700, appearance: .darkAqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1120x700-dark.png"))
        await capture(window: window, width: 1120, height: 700, appearance: .aqua, to: dirURL.appendingPathComponent("switchboard-sample-overview-1120x700-light.png"))

        NSApp.terminate(nil)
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
