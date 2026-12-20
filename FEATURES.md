# Native command coverage

The catalog has 67 leaf commands, matching Apple Container 1.8.0+ (1.8.0 added no commands).

The table lists the actions the app provides an entry point for. Not every action has a dedicated form, and listing an action does not mean it has been run against a real runtime. Dedicated forms or views exist for running, starting, stopping, deleting, logs, stats, inspect, copying files, exporting and committing (containers); pulling, building, tagging, pushing, saving, loading, inspecting, pruning and deleting (images); creating networks, volumes and Kubernetes clusters; and updating Apple Container itself. Every action lets you edit the full native arguments, read the local help, choose a working directory and hand off to Terminal.

Key Apple Container 1.8.0 behaviors supported directly by Arca:

- `build`, `builder`, and `cluster` are CLI plugins that print their own name in their help (`USAGE: builder start`, `USAGE: cluster create`) and load while the engine runs.
- Apple Container's `com.apple.container.apiserver` XPC stats route (`containerStats`) and `container stats --format json` power live charts, persistent stats history, per-network traffic, event timelines, and resource alerts (with zero extra sampling cadence or polling loops). Arca collects stats through a swappable `StatsSource` protocol: `XPCStatsSource` is the main stats path over one long-lived plain C XPC connection (`import XPC`, deriving CPU % from consecutive `cpuUsageUsec` deltas with separate baselines for 10 s history and ~1.5 s Live reads, and skipping stale/stopped IDs without dropping healthy containers), with minimal fallback (logged once, automatically retrying XPC after 5 minutes) to batched `CLIStatsSource` (`container stats --format json --no-stream <running ids>`, recovering partial ticks if one ID stopped) when the Mach service is unreachable or a reply cannot be decoded. Collection runs on its own decoupled 10 s cadence both while active and in menu-bar background mode (holding a lightweight `.userInitiatedAllowingIdleSystemSleep` activity token only while background recording is active so App Nap does not coalesce the 10 s timer), storing samples and events in a compact integer-only SQLite WAL database (`~/Library/Application Support/Arca/stats.sqlite`, `auto_vacuum=INCREMENTAL`, schema v5 with in-place migration from v3/v4) with 24 hours of raw 10 s samples (about 0.86 MB per container-week in all), 24 hours of 1-minute buckets, 5-minute buckets for older history, and a `stats_events` table sharing the configured retention period (`Off` — deletes stored history on confirmation — `1 day`, `7 days` default, `30 days`, plus size/container readout and **Clear stats history** in Settings). History is keyed by container name/ID, so deleting and recreating a container with the same name continues its history; `stats_runs` keeps each container's creation date so `arca stats --run latest` reads only the newest container of a name. The Deck's Stats tab adapts cleanly to `Std` (3-column strip) and `Tall` (2×2 grid: CPU, Memory, Network, Processes) heights with `Live` (~1.5 s while visible on the same `StatsSource`) / `1H` / `6H` / `24H` / `7D` ranges, round time and memory axis ticks, range-based average/peak readouts on history and stopped targets, cores-aware CPU scaling, memory limit hairlines, synced hover crosshairs in a separate overlay layer, gap breaks when Arca or the container was stopped, and stored history for stopped containers and cluster nodes.
- **Event timeline & exit codes.** `ResourceEventDetector` derives start/restart events (from `startedDate` changes or stats counter resets), exits (using a best-effort read-only `XPCExitWaiter` on its own isolated `com.apple.container.apiserver` `containerWait` connection to capture exit codes that 1.8.0 list snapshots omit, recording exits without a code if unavailable), memory-at-limit episodes (`>= 95%` of limit), and sustained CPU spikes (`>= 90%` normalized CPU for `>= 30 s`). The Stats tab overlays per-chart aligned lifecycle event markers inside each plot area, faint shaded bands on CPU and memory charts, event details in the hover crosshair tooltip, and a clickable `Events (n)` strip below the charts.
- **Resource alerts.** `ResourceAlertEngine` evaluates alongside `ResourceEventDetector` on the existing 10 s stats batches and container refreshes (while Arca runs in foreground or menu-bar background mode) for sustained high CPU (default `>= 90%` for `5 min`), sustained high memory (default `>= 90%` of limit for `5 min`), restart loops (`>= 3` starts within `10 min`, not counting starts and restarts issued by Arca), and unexpected non-zero exits (ignoring stops, kills, or deletes issued by Arca), with 10-point clear hysteresis and a 30-minute per-rule notification cooldown. Alerts deliver via macOS notifications (clicking opens that container's Stats tab), appear in the menu bar extra (with a subtle icon variant + count), and surface in the header `N issues` menu; Settings → **Alerts** configures master/rule toggles and thresholds/durations.
- **Per-network traffic.** Network Overview aggregates member containers' rx/tx history (including stopped members, with no extra tables) into a **Traffic** section featuring a live combined rate readout, a `Live`/`1H`/`6H`/`24H`/`7D` in/out throughput chart reusing the Stats tab's chart and crosshair components, and a **Top talkers** member list sorted by traffic with hairline share bars (marking containers attached to multiple networks as `shared by N networks` with a tooltip explaining Apple Container's single per-container counter). Column 01 network headers display a tiny live `↓x ↑y` rate chip when combined traffic exceeds `1 KB/s`, dropping it first via `ViewThatFits` when space is tight.
- `container commit` creates an image from a container's filesystem via **Commit to Image…** in a container's menu.
- `--network name,alias=…` configures container DNS aliases in the Run Container form and displays them in the container overview.
- `container list --label <key>` or `--label <key>=<value>` (repeatable, all must match, values compared exactly) filters containers. In `⌘K`, `label:env=prod`, `-l env` or `--label env=prod` highlights the matching containers with the same rules, and Enter runs `container list --all --label …`.
- `builder start --debug`, `build --debug` and `[build] debug` in `config.toml` start the builder with debug logging and with pprof (port 10000) and BuildKit debug (port 10001) endpoints that are reachable at the builder's address without authentication; a builder running with the other setting is recreated, which stops builds in progress. The builder card offers `Debug endpoints` / `Turn off debug` behind a warning and shows the state (Arca reads `--debug` from the builder's shim arguments, as upstream does), the Build form has a `Debug the builder` switch (on while the running builder has debug, and builds from `⌘K` and New keep it on, because a build with the other setting recreates the builder), and the Engine panel's `Builder debug` card edits only the `debug` key of `[build]`.
- `volume create --opt journal=<mode>[:<size>]` takes `ordered`, `writeback`, `journal` or `none` (no size). Volumes are journaled in `ordered` mode by default; the mode is fixed at creation, and volumes from earlier releases have no journal. The Create Volume form picks the mode and an optional journal size. Volume rows and the Volumes header display real allocated disk usage read off the main thread from each backing `volume.img` file (`.totalFileAllocatedSizeKey` / `.fileAllocatedSizeKey`, matching `container system df`), rather than the sparse image's configured capacity; the volume Overview shows `<used> of <capacity>` with a hairline usage bar and explains that deleting files inside a container does not shrink allocated blocks.
- The Workbench Deck's **Disk** utility mode (opened from the toolbar Disk pill or `⌘K` `disk` / `system df`) combines `container system df --format json` with bounded off-main allocated bundle sizes under `<appRoot>/containers/*` (refreshed on Disk open, after cleanup jobs, or when `df` changes) and host volume capacity to separate **Images**, **Volumes**, **Containers** (user containers only), **Build cache** (`buildkit` bundle), and read-only **Machines & cluster nodes**. Arca corrects `system df`'s container reclaimable figure so stopped builders, machines, cluster nodes, and faulted containers are never counted as safe-to-prune containers (showing `size unknown` instead of overstating when per-bundle sizes are missing and non-user stopped bundles exist); stopped user containers are deleted explicitly by ID (`container delete <ids>`) rather than `container prune` so the BuildKit cache is never wiped by accident. Every category lists items sorted by size with checkboxes on selectable reclaimable items (`image delete` for unused tagged images, `volume delete`, `delete`; dangling images stay on `image prune`), dimmed protection reasons on in-use items, a quiet note when `system df` includes hidden system images or orphaned layers beyond `image list`, exact `$ container …` command previews, neutral confirmations, and whole-category actions (`image prune`, `image prune --all`, `volume prune`, `builder delete --force` via `Delete builder`, and `Prune all safe`). `Prune all safe` runs `delete <stopped user ids>`, `volume prune`, `image delete <unused tagged refs>` and `image prune`, never `image prune --all`, because in 1.8.0 that also deletes the hidden init (`vminit`) image and, when no builder container exists, the builder image (both are downloaded again on the next run or build); the explicit `image prune --all` confirmations say so.
- Active OCI images in Column 02 show a compact capsule chip with a green or grey LED dot and the container user count (or `builder` / `k8s`), with a tooltip listing each container and its runtime state.
- `network create --subnet` is refused unless vmnet accepts it: a /30 or larger subnet whose first host address is in 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16. The Create Network form checks the same rules first. Network headers show IPv4 pool usage (`<attached>/<usable> IPs`, hiding automatically when space is tight), and the network Overview displays mode, IPv4/IPv6 subnets, gateway, pool usage meter, creation time, plugin, built-in status, and attached container members (IPv4, MAC, hostname).
- `image load` refuses archives that would replace the container init image or the builder image; Arca shows the CLI's message.
- `image list` leaves out images it cannot read, logs `skipping unreadable image` for each and exits 0; Arca shows how many were skipped.
- `container build` reads `-f` relative to the working directory, takes secrets only as `id=<key>[,env=<var>|,src=<path>]`, forwards only the default SSH agent (`--ssh default`, which needs `SSH_AUTH_SOCK`), exports `--output type=oci|tar|local[,dest=…]`, takes several platforms at once, sizes the builder VM with `--cpus`/`--memory`, and refuses Dockerfiles of 16 KiB or more (apple/container#735). It has no `--push`, `--network`, `--add-host`, `--build-context` or cache import/export of docker's kind. Arca's build translator (`BuildCommandLine`) maps docker's spellings onto these rules, pushes with `image push` after a successful build, and names each docker option it leaves out; the Build form checks the 16 KiB limit, secret files and platforms before running.
- `container cluster create` takes repeated `--workers` groups (`<n>` or `count=<n>,cpus=<n>,memory=<size>`, numbered `<name>-worker-<n>` across groups, while `--cpus`/`--memory` size only the control plane), `--shared-image-store` (local images without a registry; the Create Cluster form shows the upstream security warning), and `--cni NONE` or a custom CNI manifest.
- `container cluster list --format json` reports each cluster's stored configuration and its state (`running`, `degraded` or `stopped`) with per-node state, addresses and ports. Arca's Switchboard Column 03 reads it alongside `--nodes` (per-node CPUs and memory), shows degraded clusters with how many nodes are up, and marks clusters with a shared image store, their pod network and `--rm`. Clusters created before 1.7 are not listed by the CLI.
- Cluster nodes are hidden from `container list` (even `--all`), prune and system status, and `start`/`stop`/`kill`/`delete` report them as not found, so Arca never offers those on a node and refuses lifecycle commands on nodes in `⌘K`. A node blade offers only what the CLI allows on nodes: logs, inspect, stats and a shell in Terminal.
- `[container.dns]` in `~/.config/container/config.toml` (or `$XDG_CONFIG_HOME/container/config.toml`) sets the DNS domain, nameservers, search domains and options for `run`, `build` and `builder start` without `--dns*` flags. The Engine panel (opened from the Host bar popover) edits that section only, leaves the rest of the file as written, refuses a file it could not write back exactly, and offers to restart the engine, which reads the file when it starts.
- `[container] cpus` and `memory` in the same `config.toml` (4 CPUs and `1g` when unset) size every container started without `--cpus`/`--memory`. 1.8.0 has no memory balloon: a running container reserves its whole memory size. The Engine panel's Container defaults card edits both keys (memory needs a unit, like `512m` or `2g`) and offers a restart when the running engine still uses the old values.
- `container image pull` without `--platform` fetches every platform of a multi-platform image (busybox: 9 platforms, 395 MB against 44 MB for arm64 alone on Apple Container 1.8.0), while `run` fetches only the one it needs. Arca's Pull and `arca pull` add `--platform linux/<this Mac's architecture>` unless a platform is given, Settings → Terminal allows every platform, or `CONTAINER_DEFAULT_PLATFORM` is set.
- 1.8.0 has no `--privileged` or `--sysctl`. `arca run --privileged` stands for `--cap-add ALL --read-only-path NONE --masked-path NONE` (what `container machine` uses; the two path flags are marked experimental upstream), which also makes `/proc/sys` writable. Each container is its own VM sharing the VM's network namespace, so `arca run --sysctl key=value` sets it at boot as `--kernel-arg sysctl.key=value`; per-interface keys (`net.ipv4.conf.eth0.*`) don't exist at boot and become the `all` and `default` keys.
- `arca stats` with history options reads that database read-only: `--since`/`--until` (`24h`, `2026-12-20T10:00`), `--every` (rows merged with sample-weighted averages and the largest maximum), `--summary` (min/avg/max/p95 per metric, p95 exact over the 24 hours of raw samples and flagged as figures of averages beyond them), `--fields cpu,mem,net,blk,pids`, `--format table|csv|json`, `--run latest|all`, and `--peak` (the exact `memory.peak`/`pids.peak` a running container's cgroup keeps, read with `container exec <c> cat …`). `--watch --interval 1s [--for 6h]` reads the engine directly (XPC, falling back to `container stats`) in the same formats. Without history options `arca stats` is `container stats`. `arca usage` lists each container's memory limit, peak, p95, CPU p95 and a suggested limit (peak × 1.25 rounded up to 256 MiB, at least 512 MiB) with what it frees, and prints the recreate command rather than recreating anything; `arca run --memory auto --name web` uses the same suggestion from the 7-day peak of containers named `web`. Apple Container's memory figure is the cgroup's `memory.current`, page cache included, so a peak at 90 % of the limit or more never grows the limit (it is shown as near limit and kept); `arca usage --peak` also reads `memory.stat` and bases the suggestion on memory without cache (`anon`, else `memory.current − inactive_file`).
- Arca needs Apple Container 1.8.0 or later and says so in the Engine panel when the CLI is older.

| Category | Action | Native command |
| --- | --- | --- |
| Containers | Run Container | `container run` |
| Containers | Create Without Starting | `container create` |
| Containers | Start | `container start` |
| Containers | Stop | `container stop` |
| Containers | Send Signal | `container kill` |
| Containers | Delete | `container delete` |
| Containers | List | `container list` |
| Containers | Exec | `container exec` |
| Containers | Export Filesystem | `container export` |
| Containers | Commit to Image | `container commit` |
| Containers | Reclaim Filesystem Space | `container clean` |
| Containers | Logs | `container logs` |
| Containers | Inspect | `container inspect` |
| Containers | Stats | `container stats` |
| Containers | Copy Files | `container copy` |
| Containers | Prune Stopped Containers | `container prune` |
| Images | List | `container image list` |
| Images | Pull | `container image pull` |
| Images | Push | `container image push` |
| Images | Save Archive | `container image save` |
| Images | Load Archive | `container image load` |
| Images | Tag | `container image tag` |
| Images | Delete | `container image delete` |
| Images | Prune Unused Images | `container image prune` |
| Images | Inspect | `container image inspect` |
| Build | Build Image | `container build` |
| Build | Start Builder | `container builder start` |
| Build | Builder Status | `container builder status` |
| Build | Stop Builder | `container builder stop` |
| Build | Delete Builder | `container builder delete` |
| Networks | Create Network | `container network create` |
| Networks | Delete Network | `container network delete` |
| Networks | Prune Networks | `container network prune` |
| Networks | List Networks | `container network list` |
| Networks | Inspect Network | `container network inspect` |
| Volumes | Create Volume | `container volume create` |
| Volumes | Delete Volume | `container volume delete` |
| Volumes | Prune Volumes | `container volume prune` |
| Volumes | List Volumes | `container volume list` |
| Volumes | Inspect Volume | `container volume inspect` |
| Registries | Log In | `container registry login` |
| Registries | Log Out | `container registry logout` |
| Registries | List Logins | `container registry list` |
| Linux Machines | Create Machine | `container machine create` |
| Linux Machines | Run / Log In | `container machine run` |
| Linux Machines | List Machines | `container machine list` |
| Linux Machines | Inspect Machine | `container machine inspect` |
| Linux Machines | Change Settings | `container machine set` |
| Linux Machines | Set Default Machine | `container machine set-default` |
| Linux Machines | Machine Logs | `container machine logs` |
| Linux Machines | Stop Machine | `container machine stop` |
| Linux Machines | Delete Machine | `container machine delete` |
| System | Start Engine | `container system start` |
| System | Stop Engine | `container system stop` |
| System | Engine Status | `container system status` |
| System | Version | `container system version` |
| System | Service Logs | `container system logs` |
| System | Disk Usage | `container system df` |
| System | Create DNS Domain (Admin) | `container system dns create` |
| System | Delete DNS Domain (Admin) | `container system dns delete` |
| System | List DNS Domains | `container system dns list` |
| System | Install Recommended Kernel | `container system kernel set` |
| System | System Properties | `container system property list` |
| Kubernetes | Create Cluster (Experimental) | `container cluster create` |
| Kubernetes | Delete Cluster | `container cluster delete` |
| Kubernetes | List Clusters | `container cluster list` |
| Kubernetes | Write kubeconfig | `container cluster write-config` |
