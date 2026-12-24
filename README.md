# Arca

A pure native Swift + SwiftUI manager for Apple Container. No Electron, WebView, Docker CLI or compatibility shims.

Arca was called Harbor until December 2026. On first launch it takes over Harbor's settings, statistics history (`~/Library/Application Support/Harbor` moves to `Arca`) and Terminal `docker` link; macOS asks once more for notification permission and for permission to control Terminal, because the bundle identifier changed (`dev.local.harbor` → `dev.aliver.arca`). Pre-release builds from source used `dev.local.arca`; their settings carry over the same way.

This is **1.0.0-rc.1**, the first release candidate for 1.0 (the version lives in `VERSION`). It requires **macOS 27** on Apple silicon and **Apple Container 1.8.0 or later**. The app calls the official `container` CLI directly and supports exclusively Apple Container's native capabilities.

## Using Arca

- **Switchboard header & host fabric.** A 44 pt hidden-title-bar header holds the window controls, one **engine pill** (`● 1.8.0 ▾`: worst engine/builder status, update dot) opening the host popover with engine, builder, DNS and registry tiles, a neutral **`N issues`** menu listing each fault with its fixes, the inline **`⌘K` Command & Filter** field, **Since last visit** changes (only when something changed or a job runs), and **`+ New` (`⌘N`)**. Appearance (`Auto` / `Light` / `Dark`) is in View ▸ Appearance and Settings, the legend in Help ▸ Arca Legend (`⌘/`), and the reclaimable size on the Deck's **Disk** button.
- **Three collapsible columns (`⌘1`–`⌘3`).** Each column scrolls independently and folds cleanly to a 38 pt vertical rail so Arca stays clear from 1280×800 up to large displays:
  - **01 · Networks & Containers**: foldable dashed network rails containing square-cornered container rows, live `All` / `Up` / `Issues` / `Ports` filters, D-shaped port chips with `↗`, and quiet rows: only the `Open port` plug (or a faulted row's `Logs`) shows at rest, while `Start`, `Stop` and the other actions appear on hover, focus, or selection; the selection and everything related to it turn blue. The `buildkit` container that `container build` starts sits on one quiet line below the networks and isn't counted among your containers.
  - **02 · Volumes & Images**: independently foldable Volumes and Images sections with non-wrapping headers. Single-line volume pills (`name`, `VOL`, `size`) keep mount summaries in tooltips, selection, and tracing; compact stacked image cards group unused images behind a single disclosure row whose `Prune` action shows on hover, focus, or selection (and in its context menu). Collapsing Column 03 hands the freed width directly to Column 02.
  - **03 · Clusters & VMs**: Kubernetes clusters with control-plane and worker node blades (solid left spine; restricted strictly to `Logs`, `Inspect`, `Stats`, and `Shell`) alongside Linux machines (double left spine). Settings can start Arca with this column collapsed while still flagging degraded clusters on its rail.
- **Shape grammar & click-to-trace.** Distinct geometric forms make every resource kind readable without color, summarized in the monochrome **Shapes** legend along the 29 pt seam bar. Selecting any resource illuminates its connected neighbors (network, volumes, image, dependencies) and switches the seam bar into a **Signal Trace** summary without drawing crossing wires.
- **Docked Workbench Deck (`Min` / `Std` / `Tall`).** Pinned resource tabs open in place below the columns; a tab closes by itself once its container, image, volume, network, cluster, node, machine or registry login is gone, whether it was deleted in Arca or with the `container` CLI:
  - **Logs + Exec**: full-width live streaming logs with one argv-safe `>` Exec input line underneath (quick probes in a menu; command output temporarily replaces the logs until **Back to logs**), plus **Terminal ↗** hand-off.
  - **Overview**: state, image, resources, clickable published ports, networks and DNS aliases, mounts, process command/workdir/user, masked environment variables (`Show values` / `Hide values`), and connected Switchboard neighbors. For networks, Overview includes a **Traffic** section (live in/out rate, `Live`/`1H`/`6H`/`24H`/`7D` aggregated chart, and sorted **Top talkers** with share bars).
  - **Stats**: live and historical (`Live` / `1H` / `6H` / `24H` / `7D`) CPU, memory, network, and process Swift Charts backed by SQLite, with per-chart aligned event markers (starts, restarts, exit codes), shaded CPU spike and memory-at-limit bands, crosshair tooltips, and a clickable `Events (n)` strip.
  - **Files**: browse the container's folders, download files, and upload by picking or dropping files.
  - **Inspect**: raw `container inspect` JSON or structured `Agent Context` diagnostic JSON, with search (`⌘F`; `↩`/`⌘G` next, `⇧⌘G` previous) that highlights every match, counts them, and shows the jq path of the current one (`.[0].configuration.labels.tier`).
  - **Utility modes (`Changes`, `Disk`, `New`)**: a "Since last visit" activity ledger (`⌘4`), disk usage & safe reclaim cards (`⌘5`), and an inline **New** builder (`Run` / `Pull` / `Build`) with live `$ container …` CLI preview.
- **Inline `⌘K` filter & command bar.** Filter visible resources as you type or enter natural commands (`run`, `logs`, `shell`, `pull`, `build`, `rebuild`, `start`, `stop`, `restart`, `df`, `kubeconfig`) with an exact `$ container …` preview before running and automatic refusal of lifecycle commands on cluster nodes. Label filters (`label:env=prod`, `label:sandbox`, or `-l`/`--label` as `container list` takes them) highlight the matching containers, and Enter runs `container list --all --label …`.
- **Build the way you already type it.** Paste or type `docker build -t api:dev -f docker/Dockerfile .` (or `docker buildx build`, `podman build`, `container build`) into `⌘K`, New → Build or the Build form: Arca translates it into `container build`, resolves relative paths in the project folder you chose, carries tags, build arguments, labels, secrets, `--ssh default`, platforms (`linux/arm64,linux/amd64`), `--target`, `--no-cache`, `--pull` and `--output`, pushes the tags afterwards for `--push`, and lists any docker option `container build` lacks (such as `--network` or `--cache-from`) instead of silently dropping it. Builds are remembered: `rebuild` in `⌘K` (or `rebuild api`) runs the last one again, and the Build panel's Recent menu reloads any of them. Builds that need your shell (secrets read from environment variables, an SSH agent Arca can't see) open in Terminal.
- **`docker` in Terminal (optional).** Settings → Terminal links a `docker` command into your PATH that runs docker command lines on Apple Container, and only there: it never calls another docker, even when one is installed. `docker ps`, `docker images` and `docker port` print docker's layout (`-a`, `-q`, `-n`, `-f name=|status=|label=|ancestor=|network=`, `--format table|json|{{.Names}}…`); `docker run`, `create`, `start`, `stop`, `restart`, `kill`, `rm`, `logs`, `exec`, `cp`, `stats`, `inspect`, `pull`, `push`, `tag`, `rmi`, `save`, `load`, `build`, `login`, `volume …`, `network …`, `system df|prune` and `compose …` become `container` (or `arca`) commands, naming any docker option Apple Container has no counterpart for (`--restart`, `--hostname`, …). Commands it can't do, such as `pause`, `top`, `attach` or `wait`, fail with the reason instead of doing something else. A container's ID is its name. Arca never replaces another `docker` already in that spot, and Remove takes the link away.
- **The `arca` command (optional).** Settings → Terminal also links `arca`: `container` with a few Docker habits. `arca run --privileged` (every capability, writable `/proc/sys`), `--sysctl net.ipv4.ip_forward=1` (set at boot, since each container is its own VM), `--size small` (CPU and memory presets) and `--keep`; `arca pull` fetches only this Mac's platform instead of every platform an image has, and `arca image slim rust:1.90` (or `--all`, or Disk → Other platforms → Slim) removes the other platforms from images pulled before, without downloading again; `arca prune [--images] [--volumes] [--build-cache] [--all] [--older-than 7d]` shows what it would delete and how much space that frees, then asks (`--all` keeps volumes unless `--volumes` is given). `arca stats web --since 24h --summary` reads the stats history Arca records (min/avg/max/p95, `--every 1m`, `--format csv|json`, `--watch --interval 1s` for a live read; Arca samples every second by default and keeps those samples for 24 hours, and with a longer interval set, `--record 1s --for 6h` samples a container every second for a while), and `arca usage` compares each container's memory limit with its peak and suggests a smaller one (`arca run --memory auto` applies it). `arca up` runs a `compose.yaml` (a subset: images, builds, ports, volumes, bind folders, networks, depends_on with health checks, env files, profiles) as plain `container` commands, one container per service, finding each other by service name; `arca down` removes it again, and `arca compose ps|logs|exec|config|…` covers the rest. Everything else (`arca logs -f web`, `arca ls -a`, `arca stats` without history options) is `container` unchanged, and `arca -n …` prints the `container` commands without running them. The Engine page sets the CPU and memory a container gets when it asks for none (`[container] cpus`/`memory`); each running container reserves all of its memory.
- **Nothing blocks.** Starting, stopping, building, or pulling runs in the background, and several jobs can run at once; only the resource a job changes is locked.
- **Run Container form.** Use the inline **New** tab for fast creation or **Run container (advanced)… (`⇧⌘N`)** to pick networks and named volumes, mount folders, and configure Delete-when-stopped, architecture, init process, read-only root, entrypoint, working directory, user, labels, and DNS aliases (extra names such as `api.test`, or `.gateway.test` for every name below it).
- **Builder debug.** The builder card starts BuildKit with `--debug` (pprof on port 10000 and BuildKit debug on port 10001, without authentication, after a warning), shows when a running builder has them, and the Build form has a matching `--debug` switch.
- **Volumes and networks.** Create Volume picks the ext4 journal (`--opt journal=ordered|writeback|journal|none[:size]`; volumes are journaled in `ordered` mode by default since 1.8.0), and Create Network checks the subnet as vmnet does (a private range, /30 or larger) before running the command.
- **Images.** Pull, build from a Dockerfile, tag, push, inspect, save to and load from archives, and prune unused images. Active images display container badges while unused images stay grouped until expanded or pruned.
- **Kubernetes.** Create Cluster supports groups of differently sized workers, the shared local image store (`--shared-image-store`, with its security warning), pod network choice, control-plane resources, and node image. Column 03 reads `cluster list --format json` and `--nodes`, surfacing running, degraded, and stopped clusters alongside each node's state, logs, inspect, stats, and shell.
- **Container DNS defaults.** The Engine panel (from the engine pill popover or Switchboard menu) edits `[container.dns]` in `~/.config/container/config.toml` (domain, nameservers, search domains, options for `run`, `build`, and `builder start`) and offers to restart the engine to apply changes. It also switches `[build] debug`, which starts every builder with debug endpoints.
- **Updates.** **Arca ▸ Check for Updates…** (also in Settings and the engine popover) covers Arca, Apple Container and the BuildKit builder in one sheet, and runs once a day on its own (switch it off there or in Settings). Something new shows as a dot on the engine pill and a line in the menu bar panel, never as an alert. A copy built from source compares the commit it was built from with `main` on GitHub, lists the new changes, and **Update and reopen** fast-forwards the source folder, builds it and swaps the new app in; containers keep running. A downloaded copy checks [Arca's releases](https://github.com/Alivers/arca/releases) instead (release candidates while you run one): a Developer ID release installs a new version only after its download matches GitHub's checksum, is signed by the same developer and passes Gatekeeper, a copy installed with Homebrew updates with `brew upgrade --cask alivers/arca/arca`, and an unsigned download only links to the new one. Apple Container updates through Homebrew or Apple's signed installer, whichever installed it, stopping and restarting the engine. The builder follows Apple Container: one made by an earlier engine is marked, and **Recreate now** replaces it before the next build would.
- **Drag and drop.** Drop `.tar`/`.tgz` image archives to load them, or a folder or Dockerfile to start a build of it in New → Build.
- **Menu bar.** Arca's mark sits in the menu bar in the icon's colours (or monochrome, in Settings); its box turns yellow while a resource alert is active and red while a container has an issue, with their number beside it, and Settings can add the CPU and memory of all running containers. Its panel shows the engine, live CPU, memory and network of every running container together against the whole Mac, active alerts, each container with a status light (green running, yellow while its healthcheck is starting, red with the cause), its CPU, memory and port, and Shell, Restart, Stop or Start on hover, a running BuildKit builder on one line below them, plus Arca's disk use. With many containers it grows with the screen, puts each on one line, groups compose stacks (folded unless one of their containers has an issue) and scrolls only the list, so the totals and buttons stay in view. Turn it off in Settings.
- **Notifications & alerts.** A job that fails or takes more than a few seconds while Arca is in the background posts a notification. Configurable resource alerts (sustained high CPU or memory, restart loops, and non-zero exits nobody asked for; configured in Settings → **Alerts**) also notify while Arca runs, surface in the menu bar extra and header `N issues` menu, and open the affected container's Stats tab when clicked.
- **First run.** If the CLI is missing, Arca shows a guided setup panel with one-click Homebrew or official signed installer setup. If the engine is stopped, Arca starts it when it opens (turn this off in Settings); containers stay stopped until you start them. An engine that stops while Arca runs is left alone, with a single **Start engine** button to bring it back.
- **Keyboard.** `⌘K` focuses Command & Filter, `⌘N` opens New (`⇧⌘N` Advanced Run, `⇧⌘P` Pull, `⇧⌘B` Build), `⌘O` loads an image archive, `⌘1`/`⌘2`/`⌘3` collapse or expand Columns 01–03, `⌘4` opens Changes, `⌘5` opens Disk, `⇧⌘E` toggles the Host popover, `⌘L` opens all 67 native CLI commands, `⌘R` refreshes, and `⌘F` searches Inspect JSON or focuses the log filter in the Deck (in job output it opens the find bar).

## Feature coverage

All 67 leaf subcommands of Apple Container **1.8.0** have an entry point (see `FEATURES.md`).

| Category | Current implementation |
| --- | --- |
| Containers | Native JSON list grouped by network rail in Column 01 with `All`/`Up`/`Issues`/`Ports` filters, inline New & Advanced Run forms (including DNS aliases), start/stop/restart/delete, D-shaped port links, docked Deck with Logs+Exec split, Overview (masked env), live stats charts (`cpuUtilization`), file browser with download/upload, inspect JSON & Agent Context, Terminal shell, export, commit to image, prune via Disk panel or CLI catalog |
| Images | Native list in Column 02 with active vs grouped unused images (`Prune`), inline Pull/Build tabs, tag, push, inspect, save, load, run from image, delete |
| Build | `docker build` command lines in `⌘K`, New → Build (project folder + command) and the Build form (context, Dockerfile, tags, build arguments, labels, secrets, SSH, target, platforms, builder size, push), `rebuild` and a Recent menu, optional Terminal `docker` that runs docker command lines on Apple Container only, BuildKit status in engine pill popover, builder start/stop/delete |
| Networks, volumes | Native JSON & CLI listings integrated into Columns 01 and 02 with click-to-trace usage relations, inspect/delete, create forms, prune |
| Registries | Live registry logins in the engine pill popover, log in/out via CLI catalog; interactive credentials are entered in Terminal |
| Linux machines | Live VM cards in Column 03 with inspect, logs, stop, delete, create, run, configure, and default-machine actions |
| System | Engine pill + Engine panel for start/stop/restart, status, version, logs, `system df` Disk reclaim panel, DNS, kernel, properties, `[container.dns]` defaults editor; Check for Updates (Arca, Apple Container, builder) |
| Kubernetes | Official experimental `container cluster` plugin: create form (repeated worker groups, `--shared-image-store`, pod network), delete, JSON cluster & `--nodes` cards in Column 03 (running / degraded / stopped, per-node state), node logs/inspect/stats/shell, write-config |
| Native commands | Inline `⌘K` phrase parser + searchable 67-command catalog (`⌘L`), custom arguments, working directory, live local help, Terminal mode |

**"Has an entry point" does not mean every command has its own graphical form.** Every resource shown in the Switchboard columns reads live state from the official `container` CLI, and all 67 commands remain reachable through the `⌘L` command catalog and argument sheet; advanced options pass straight through to the CLI. There is no embedded PTY terminal; interactive shells open in Terminal (while one-shot `container exec` commands run inline in the Deck's Exec console).

Every command panel first reads the local `--help` and checks that the help belongs to the selected subcommand. An unsupported version, a plugin that is not running or a missing CLI shows an error and disables execution. A custom command entry is still available for commands added in future versions.

## Getting started

Download `Arca-<version>.dmg` from the [releases](https://github.com/Alivers/arca/releases) and drag Arca to Applications, or build it from source (below). Open `Arca.app` (macOS 27, Apple silicon). macOS blocks the first launch of a download that its release notes call unsigned: after trying to open it once, choose **Open Anyway** under System Settings → Privacy & Security. If the CLI is missing or the engine is stopped, the Switchboard shows a guided setup or Start engine banner while keeping the Engine panel available from the engine pill.

1. **Install Apple Container.** Arca does not bundle the runtime, but it installs it when you ask:
   - **Install with Homebrew** (offered when Homebrew is present) runs `brew install container` inside Arca, with its output in the activity list. No password is needed.
   - **Download Official Installer** fetches the newest release from [apple/container](https://github.com/apple/container/releases). It only accepts a `.pkg` served from that repository's own release downloads, saves it to Downloads marked as a download (so Gatekeeper checks it), stops if `pkgutil --check-signature` fails, and opens it in Installer. macOS asks for your administrator password there; Arca never sees it.
   - **Other Options** runs the Homebrew install in Terminal (for setups where it asks for a password), opens the releases page, or lets you point Settings at an existing CLI.

   Arca finds the CLI in `/opt/homebrew/bin`, `/usr/local/bin` or `/usr/bin`, including one installed outside Arca while it runs.
2. **Start the engine.** After an install from Arca, the engine starts by itself; otherwise Arca starts it when it opens, or click **Start engine** if you turned that off in Settings. The first start downloads the recommended Linux kernel.
3. **Run your first container.** Press **⌘N** to open the Deck's New tab, or **⌘K** to search and run any native command.

Arguments in the command panel are examples (row actions prefill the resource you picked); check names and paths before running. Single and double quotes are supported; there is no shell expansion, piping or redirection.

All Switchboard columns read state directly from `container`. Closing the window keeps Arca running in the menu bar, or in the background behind its Dock icon when the menu bar icon is off. `⌘Q` asks first: stop every container and Apple Container and quit, or quit only Arca and leave them running. The Terminal entry runs `container exec -it … /bin/sh` in the system Terminal, which needs `/bin/sh` in the image; first use may trigger a macOS automation permission prompt.

DNS create/delete runs `sudo container system dns …` in Terminal, where the system asks for the administrator password. The app never reads or stores passwords.

### About Kubernetes

Apple Container ships an official experimental `container cluster` plugin that creates local Kubernetes development clusters; this is a native capability. Arca's Create Cluster form supports groups of workers (`--workers <n>` or `--workers count=<n>,cpus=<n>,memory=<size>`, repeated for workers of different sizes), sharing the local image store (`--shared-image-store`), and choosing the pod network (`--cni NONE` or a custom manifest). With workers, the form's CPUs and memory size the control plane only. Column 03 reads `cluster list --format json` (including degraded clusters) together with per-node CPU/memory from `--nodes`. Cluster nodes stay out of `container list` and container lifecycle commands, so a node offers only logs, inspect, stats and a shell (and `⌘K` refuses lifecycle commands on cluster nodes). There is no `cluster start`, so Arca has no invented start button.

Sharing the local image store has a cost: anything with root on a node, including privileged pods and `hostPath` mounts, can read every local image, and a local image wins over a registry image of the same name for every pull policy. Arca shows this warning in the form; sharing cannot be changed after creation.

Apple Container 1.7 and later keep image snapshots and container root filesystems out of Time Machine backups (new folders only); volumes are still backed up.

Creating a cluster and writing config update kubeconfig as the official CLI does. The local help and the [official documentation](https://github.com/apple/container/blob/1.8.0/docs/cluster.md) define what is supported. Arca never creates clusters automatically.

### Updating Apple Container

When a newer release is out, the Updates sheet, the engine pill popover and the Engine panel say so. **Update** asks first, because the engine stops for the update and every running container with it. A CLI installed with Homebrew is updated with `brew upgrade container`, but only once Homebrew's formula has the new version: it can lag the release by days, so Arca also asks formulae.brew.sh, and until Homebrew has the version the Updates sheet says it is waiting for it. Otherwise Arca downloads Apple's signed package exactly as for a first install and waits for Installer to finish; the package replaces only `/usr/local/bin/container`, so a CLI elsewhere is left to you. A new major version may need its own upgrade path, so Arca links its release notes instead of updating in place. The engine then starts again; containers do not restart on their own. Updates move forward only; to go back to an older release, follow Apple's uninstall and install steps.

## Build and checks

With Xcode 27 or the matching Command Line Tools (macOS 27 SDK, Swift 6.2 or later) installed, run from the project directory:

```sh
bash scripts/build-app.sh
swift run ArcaChecks
```

You can also open `Package.swift` in Xcode. The only external Swift package is [Yams](https://github.com/jpsim/Yams), for compose files; SwiftPM fetches it on the first build. The command-line tests are a standalone executable, so they run with only the Command Line Tools installed; XCTest is not required.

The UI-free `ArcaCore` library and its checks also build on Linux with a Swift 6 toolchain, which is handy for CI; the app itself needs macOS:

```sh
docker run --rm -v "$PWD":/src -w /src swift:6.1-noble swift run ArcaChecks
```

- `ARCA_BUILD_DIR` sets the build cache directory.
- `ARCA_CONFIGURATION=debug` produces a debug build; the script defaults to release.
- `python3 scripts/check-native-catalog.py` checks the command catalog against the local CLI help; `ARCA_CONTAINER` selects the executable. Plugin commands (`build`, `builder`, and `cluster`) are read from the plugin executables next to the CLI, or from `ARCA_PLUGINS`, so the services need not run.
- The build script produces a locally ad-hoc signed `.app` that is not notarized (a source build, which compares its commit with `main` to find updates). `ARCA_SIGN_IDENTITY` signs it with a Developer ID, the hardened runtime and a secure timestamp instead; `scripts/release.sh` does that and also notarizes, staples and packages a release (see `RELEASING.md`).
- The version comes from `VERSION` (`ARCA_VERSION` overrides it), the build number from the commit count (`ARCA_BUILD_NUMBER`).

## Design and implementation

```text
SwiftUI Switchboard → ArcaCore → Foundation.Process → official container CLI
                                                └─ Apple Container services
```

- Processes are launched with an executable path and an argument array; user arguments are never evaluated by a shell.
- The only shell interface is Terminal; each argument is quoted individually and the working directory is escaped separately.
- The main views parse the official JSON; unsupported JSON shapes produce an explicit error instead of fake empty resources.
- Commands run in the background; stdout and stderr are written to separate temporary files to avoid pipe blocking.
- User-triggered commands run as background jobs, concurrently except on the same resource. Output streams in line by line and stays in the Activity list.
- Views observe only the state they read (`@Observable`), the 6-second refresh skips unchanged data, and output views append text instead of redrawing it. In the background Arca reads state every 30 seconds (the engine and the container list).
- The file browser lists folders with the container's own `ls` and copies with `container copy`. Images without `ls` (distroless, scratch) cannot be browsed, though a known path can still be downloaded.
- The only request Arca makes on its own is the daily release check, a read of `api.github.com/repos/apple/container/releases/latest`; Settings turns it off. Installers are only ever taken from apple/container's own release downloads.
- Timeouts and cancellation are supported; canceling the CLI does not guarantee that work already submitted to the engine is undone, so refresh to check state.
- A command whose output Arca reads at once is stopped when it writes more than 2 MB, and you are asked to use Terminal. Job output keeps its last 2 MB on screen. The service log view shows the last 256 KB.
- The app stores the CLI path and a few preferences; it does not persist environment variables entered when creating a container. The container overview hides environment values until you choose to show them. Logs and inspect output may contain sensitive data; review them before sharing.

## Open-source references

The public features and architecture notes of these projects were studied for ideas on category navigation, using the CLI as the source of truth, native interaction and version adaptation. No source code, icons or UI assets were copied:

- [sembsa/ContainerDesktop](https://github.com/sembsa/ContainerDesktop): native command categories, runtime tools and CLI architecture.
- [capsule-native/capsule](https://github.com/capsule-native/capsule): Swift module boundaries and native backend design.
- [PenningLabs/container-desktop](https://github.com/PenningLabs/container-desktop): container details and system feature organization.

Runtime references: [Apple Container 1.8.0](https://github.com/apple/container/releases/tag/1.8.0). These tools are installed separately; no third-party implementation is merged into this project.

## Validation scope

See `VALIDATION.md`. Compilation, the native command catalog, local help, process invocation and parsing have been checked, along with live 1.7.1 smoke tests documented there (1.8.0 support is checked against the upstream source and unit checks, not yet on a live engine). Command entry coverage should not be read as full production readiness.

## License

[MIT](LICENSE)
