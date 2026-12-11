# Harbor

A pure native Swift + SwiftUI manager for Apple Container. No Electron, WebView, Docker CLI or compatibility shims.

This is the **0.4 preview** and requires **macOS 27** on Apple silicon and **Apple Container 1.7.1 or later**. The app calls the official `container` CLI directly and supports exclusively Apple Container's native capabilities.

## Using Harbor

- **Chromeless spatial workbench.** No title bar or traditional resource-tree sidebar: three Liquid Glass HUD capsules float at the top of a quiet spatial stage (`Orbit`, `Artifacts`, `Machines`). The top-left capsule holds the window controls and an in-place **Engine** control cabin; the top-right capsule holds **`⌘K` Command Deck**, the inline morphing **Activity** pill, and the contextual primary action.
- **Unified optical glass.** Floating glass surfaces refract a calm studio dot-field backdrop (`Spatial Optics` by default), or your choice of `Aurora`, `Harbor`, `Desktop Picture`, or `Custom Picture` in Settings › Appearance, with `Clear` or `Crystal` panel styles. Form modals use matching translucent wells and lock outside backdrop clicks so half-filled inputs are never lost by accident.
- **Orbit: compact nodes, sweeping optical wires, and spatial Matrix.**
  - **Topology mode**: compact, content-hugging port pills, container chips, and network/volume/mount nodes float directly on the open field so wide negative space belongs to sweeping Bezier optical wires (emerald directional ingress, cyan network bus, solid violet RW volume, dashed RO mount, plus shared-resource neighbor highlights). Stopped containers collapse neatly into a bottom-left pill until expanded; hover actions and right-click context menus operate directly on every node.
  - **Matrix mode**: switch in-place for multi-select (`⌘`/`⇧`) batch start, stop, restart, sort, and delete without leaving Orbit.
  - **5-tab Workbench blade (`⌥⌘I`)**:
    - **Overview**: state, image, resources, clickable published ports, networks and DNS aliases, mounts, process command/workdir/user, masked environment variables (`Show` / `Hide`), labels, and a docked `harbor ❯` one-shot `container exec` prompt.
    - **Logs**: recent output with live `--follow` streaming and inline `harbor ❯` command execution.
    - **Stats**: live CPU, memory and network Swift Charts.
    - **Files**: browse the container's folders, download files, and upload by picking or dropping files.
    - **Inspect**: raw `container inspect` JSON or structured `Agent Bundle` diagnostic JSON.
  - **Low-noise Agent Sandboxes**: containers carrying `harbor.actor=agent` / `harbor.agent` / `harbor.ttl` labels (or marked explicitly from the context menu) display live lease countdowns and one-click `Snapshot` (`container commit`) without cluttering ordinary container names.
- **Artifacts & Machines lenses.** `Artifacts` unifies OCI Images (with search, multi-select archive/delete, and one-click jump to Orbit users), Volumes, Networks, Builder, and Registries. `Machines` renders Kubernetes Clusters as wired Control-Plane → Worker-Node topologies (plus a Nodes Table view) alongside Linux VMs.
- **Nothing blocks.** Starting, stopping, building or pulling runs in the background, and several jobs can run at once; only the resource a job changes is locked. The HUD Activity pill shows live progress and opens the full job history tray.
- **Run Container form.** Pick a network and named volumes from lists, mount a folder, and set Delete-when-stopped, architecture (to run amd64 images), init process, read-only root, entrypoint, working directory, user, labels and DNS aliases (extra names such as `api.test`, or `.gateway.test` for every name below it).
- **Images.** Build from a Dockerfile, tag, push, inspect, save to and load from archives, and remove dangling or unused images. Each image shows when it was created and which containers use it.
- **Kubernetes.** A Create Cluster form with groups of differently sized workers, the shared local image store (`--shared-image-store`, with its security warning), pod network choice, control-plane resources and node image. The cluster topology reads `cluster list --format json`, so it shows running, degraded (how many nodes are up) and stopped clusters, each node's state, and logs, inspect, stats and a shell for any node.
- **Container DNS defaults.** The Engine page edits `[container.dns]` in `~/.config/container/config.toml` (domain, nameservers, search domains, options for `run`, `build` and `builder start`) and offers to restart the engine to apply it.
- **Updates.** Harbor checks GitHub once a day for a new Apple Container release (turn it off in Settings). The Engine page then offers the update: it stops the engine, updates with Homebrew or Apple's signed installer (whichever installed it) and starts the engine again. A new major version, or a CLI that neither installs, is left to you with a link to the release notes.
- **Networks and volumes.** Create them with a form; the list shows which containers use each one.
- **Drag and drop.** Drop `.tar`/`.tgz` image archives to load them, or a folder or Dockerfile to open the Build Image form.
- **Menu bar.** The Harbor menu shows the engine and running containers, with quick actions, while the window is closed. Turn it off in Settings.
- **Notifications.** A job that fails or takes more than a few seconds while Harbor is in the background posts a notification. Turn it off in Settings.
- **First run.** If the CLI is missing, Harbor offers one-click Homebrew or official installer setup directly in Settings and Engine. If the engine is stopped, a single button starts it.
- **Keyboard.** ⌘N runs a container, ⇧⌘P pulls an image, ⇧⌘B builds one, ⌘O loads an image archive, ⌘K opens the Command Deck, ⌘R refreshes, and ⌘F inside any output finds text.

## Feature coverage

All 67 leaf subcommands of Apple Container **1.7.1** have an entry point (see `FEATURES.md`).

| Category | Current implementation |
| --- | --- |
| Containers | Native JSON list with filter, sort and search, run form (including DNS aliases), start/stop/restart and delete for one or many, port links, inspector with details, live logs, live stats charts (`cpuUtilization`), file browser with download/upload, inspect JSON, Terminal shell, export, commit to image; prune goes through the command panel |
| Images | Native list with search, creation date and in-use badge, background pull, build form, tag, push, inspect, save, load, prune, run from image, multi-select delete |
| Build | Build form (context, Dockerfile, tags, build arguments, target, platform), BuildKit status, builder start/stop/delete |
| Networks, volumes | Lists read from the CLI and shown as tables with a Used By column, inspect/delete per row, create forms, prune |
| Registries | Login list, log in/out; interactive credentials are entered in Terminal |
| Linux machines | Create, run, list, inspect, configure, default machine, logs, stop and delete |
| System | Engine start/stop/restart, status, version, logs, disk usage, DNS, kernel, properties, `[container.dns]` defaults editor; update check and one-click update |
| Kubernetes | Official experimental `container cluster` plugin: create form (repeated worker groups, `--shared-image-store` and pod network), delete, JSON cluster list (running / degraded / stopped, per-node state) with a Nodes table, node logs/inspect/stats/shell, write-config |
| Native commands | Searchable command catalog, custom arguments, working directory, live local help, Terminal mode |

**"Has an entry point" does not mean every command has its own graphical form.** The network, volume, machine, registry and Kubernetes pages show the official CLI listing as a table, with per-row actions and a generic argument panel; advanced options are passed straight through to the CLI. If a listing is not an aligned table, it is shown verbatim. There is no embedded PTY terminal; interactive shells open in Terminal.

Every command panel first reads the local `--help` and checks that the help belongs to the selected subcommand. An unsupported version, a plugin that is not running or a missing CLI shows an error and disables execution. A custom command entry is still available for commands added in future versions.

## Getting started

Open `Harbor.app` (macOS 27, Apple silicon). Until the engine runs, the Containers and Images pages show a three-step setup guide; the Engine page keeps it as a checklist afterwards.

1. **Install Apple Container.** Harbor does not bundle the runtime, but it installs it when you ask:
   - **Install with Homebrew** (offered when Homebrew is present) runs `brew install container` inside Harbor, with its output in the activity list. No password is needed.
   - **Download Official Installer** fetches the newest release from [apple/container](https://github.com/apple/container/releases). It only accepts a `.pkg` served from that repository's own release downloads, saves it to Downloads marked as a download (so Gatekeeper checks it), stops if `pkgutil --check-signature` fails, and opens it in Installer. macOS asks for your administrator password there; Harbor never sees it.
   - **Other Options** runs the Homebrew install in Terminal (for setups where it asks for a password), opens the releases page, or lets you point Settings at an existing CLI.

   Harbor finds the CLI in `/opt/homebrew/bin`, `/usr/local/bin` or `/usr/bin`, including one installed outside Harbor while it runs.
2. **Start the engine.** After an install from Harbor, the engine starts by itself; otherwise click **Start Engine**. The first start downloads the recommended Linux kernel.
3. **Run your first container.** Press **⌘N**, or pick a native action from any page.

Arguments in the command panel are examples (row actions prefill the resource you picked); check names and paths before running. Single and double quotes are supported; there is no shell expansion, piping or redirection.

All native pages read state directly from `container`. Quitting the app does not stop Apple Container or any containers. The Terminal entry runs `container exec -it … /bin/sh` in the system Terminal, which needs `/bin/sh` in the image; first use may trigger a macOS automation permission prompt.

DNS create/delete runs `sudo container system dns …` in Terminal, where the system asks for the administrator password. The app never reads or stores passwords.

### About Kubernetes

Apple Container ships an official experimental `container cluster` plugin that creates local Kubernetes development clusters; this is a native capability. Harbor's Create Cluster form supports groups of workers (`--workers <n>` or `--workers count=<n>,cpus=<n>,memory=<size>`, repeated for workers of different sizes), sharing the local image store (`--shared-image-store`), and choosing the pod network (`--cni NONE` or a custom manifest). With workers, the form's CPUs and memory size the control plane only. The Kubernetes page shows a topology from `cluster list --format json` (including degraded clusters) or the node table (`cluster list --nodes`). Cluster nodes stay out of `container list` and container lifecycle commands, so a node offers only logs, inspect, stats and a shell. There is no `cluster start`, so Harbor has no invented start button.

Sharing the local image store has a cost: anything with root on a node, including privileged pods and `hostPath` mounts, can read every local image, and a local image wins over a registry image of the same name for every pull policy. Harbor shows this warning in the form; sharing cannot be changed after creation.

Apple Container 1.7 also keeps image snapshots and container root filesystems out of Time Machine backups (new folders only); volumes are still backed up.

Creating a cluster and writing config update kubeconfig as the official CLI does. The local help and the [official documentation](https://github.com/apple/container/blob/1.7.1/docs/cluster.md) define what is supported. Harbor never creates clusters automatically.

### Updating Apple Container

When a newer release is out, the Engine page and top HUD say so. **Update** asks first, because the engine stops for the update and every running container with it. A CLI installed with Homebrew is updated with `brew upgrade container`, but only once Homebrew's formula has the new version: it can lag the release by days, and until then Harbor says so without stopping anything. Otherwise Harbor downloads Apple's signed package exactly as for a first install and waits for Installer to finish; the package replaces only `/usr/local/bin/container`, so a CLI elsewhere is left to you. A new major version may need its own upgrade path, so Harbor links its release notes instead of updating in place. The engine then starts again; containers do not restart on their own. Updates move forward only; to go back to an older release, follow Apple's uninstall and install steps.

## Build and checks

With Xcode 27 or the matching Command Line Tools (macOS 27 SDK, Swift 6.2 or later) installed, run from the project directory:

```sh
bash scripts/build-app.sh
swift run HarborChecks
```

You can also open `Package.swift` in Xcode. There are no external Swift package dependencies. The command-line tests are a standalone executable, so they run with only the Command Line Tools installed; XCTest is not required.

The UI-free `HarborCore` library and its checks also build on Linux with a Swift 6 toolchain, which is handy for CI; the app itself needs macOS:

```sh
docker run --rm -v "$PWD":/src -w /src swift:6.1-noble swift run HarborChecks
```

- `HARBOR_BUILD_DIR` sets the build cache directory.
- `HARBOR_CONFIGURATION=debug` produces a debug build; the script defaults to release.
- `python3 scripts/check-native-catalog.py` checks the command catalog against the local CLI help; `HARBOR_CONTAINER` selects the executable. Plugin commands (`build`, `builder`, and `cluster`) are read from the plugin executables next to the CLI, or from `HARBOR_PLUGINS`, so the services need not run.
- The build script produces a locally ad-hoc signed `.app` that is not notarized. Sign it with a developer identity and notarize it before distributing to other Macs.

## Design and implementation

```text
SwiftUI pages → HarborCore → Foundation.Process → official container CLI
                                                └─ Apple Container services
```

- Processes are launched with an executable path and an argument array; user arguments are never evaluated by a shell.
- The only shell interface is Terminal; each argument is quoted individually and the working directory is escaped separately.
- The main views parse the official JSON; unsupported JSON shapes produce an explicit error instead of fake empty resources.
- Commands run in the background; stdout and stderr are written to separate temporary files to avoid pipe blocking.
- User-triggered commands run as background jobs, concurrently except on the same resource. Output streams in line by line and stays in the Activity list.
- Views observe only the state they read (`@Observable`), the 6-second refresh skips unchanged data, and output views append text instead of redrawing it. In the background Harbor reads state every 30 seconds only while the menu bar extra is shown, and not at all otherwise.
- The file browser lists folders with the container's own `ls` and copies with `container copy`. Images without `ls` (distroless, scratch) cannot be browsed, though a known path can still be downloaded.
- The only request Harbor makes on its own is the daily release check, a read of `api.github.com/repos/apple/container/releases/latest`; Settings turns it off. Installers are only ever taken from apple/container's own release downloads.
- Timeouts and cancellation are supported; canceling the CLI does not guarantee that work already submitted to the engine is undone, so refresh to check state.
- A command that writes more than 2 MB is stopped and you are asked to use Terminal. The service log view shows the last 256 KB.
- The app stores the CLI path and a few preferences; it does not persist environment variables entered when creating a container. The container overview hides environment values until you choose to show them. Logs and inspect output may contain sensitive data; review them before sharing.

## Open-source references

The public features and architecture notes of these projects were studied for ideas on category navigation, using the CLI as the source of truth, native interaction and version adaptation. No source code, icons or UI assets were copied:

- [sembsa/ContainerDesktop](https://github.com/sembsa/ContainerDesktop): native command categories, runtime tools and CLI architecture.
- [capsule-native/capsule](https://github.com/capsule-native/capsule): Swift module boundaries and native backend design.
- [PenningLabs/container-desktop](https://github.com/PenningLabs/container-desktop): container details and system feature organization.

Runtime references: [Apple Container 1.7.1](https://github.com/apple/container/releases/tag/1.7.1). These tools are installed separately; no third-party implementation is merged into this project.

## Validation scope

See `VALIDATION.md`. Compilation, the native command catalog, local help, process invocation and parsing have been checked, along with live 1.7.1 smoke tests documented there. Command entry coverage should not be read as full production readiness.

## License

[MIT](LICENSE)
