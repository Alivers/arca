# Validation record

Date: 2026-10-19 (Asia/Shanghai).

## Verified

- **The native SwiftUI app compiles and packages as an arm64 macOS `.app`**; the Info.plist format and local ad-hoc signature were checked.
- **All 15 core checks of that version passed on macOS**: native managed/legacy container JSON, image and registry port parsing, native backend independent of Docker, argument tokenizing, command catalog, help scoping, optional Docker socket isolation, Compose working directory/file order, Docker JSON, literal arguments, shell quoting, large stdout/stderr output, exit codes, timeout and cancellation.
- The CLI was extracted from Apple's official signed 1.5.0 installer and its help was read only inside the working directory, **without installing or starting the services**. **Scoped help was confirmed for 67/67 commands**; a recursive walk of the actual subcommand tree found 67 leaf commands, matching the app's catalog.
- The five Kubernetes subcommands were verified by reading help from the official `k8s` plugin inside the installer. The main CLI cannot discover plugins until the services are installed and started, so runtime plugin discovery is not claimed as verified.
- The real Docker CLI 29.8.2 was connected to an isolated temporary Unix socket to check container/image JSON fields; no OrbStack backend was connected or modified.
- Docker Compose 5.5.0 ran `config --quiet` successfully on the bundled nginx + Redis example.
- The macOS app was actually launched, and the home page, category navigation, networks page and native command argument panel were inspected through the native accessibility tree and screenshots; with the CLI missing, an error is shown and execution is disabled.

## Update: streamed activity output and Compose services

Same date, on Linux (no Mac was available for this change set):

- **All 20 core checks pass** with Swift 6.1 (`swift:6.1-noble` image), including the new ones: image references with digests, Compose directory following file order, Terminal script quoting (executed through `/bin/sh` in a directory whose name has a space and a quote), streamed output, early stop at the 2 MB limit, POSIX backslashes in double quotes, minimal shell quoting. They were not re-run on macOS.
- `Store.swift` was type-checked against small stand-ins for the Combine/AppKit symbols it uses and exercised with fake `socktainer`/`docker` executables: streamed output, nonzero exit and cancel reporting, Socktainer launch, cleanup when it exits early, stop on the quit notification, and decoding of a project's `compose ps` rows.
- The SwiftUI views were not compiled at the time. CI later built this version on a macOS 26.6 runner (Xcode 26.6, Swift 6.3.3), and the 20 checks passed there too.
- `scripts/check-docker-adapter.py` now runs the real Docker CLI 29.8.2 with Compose 5.6.0 against the fake Engine API and checks the `compose ps --format json` fields the app decodes. Compose 5.6.0 `config --quiet` passes on the bundled example.

## Update: 0.3 UI redesign for macOS 27

Same date. The app layer was rewritten (split view, glass activity capsule, concurrent jobs, inspector, parsed resource tables), and the minimum is now macOS 27.

- **CI builds the app with zero compiler warnings** on GitHub's macOS runner. Xcode 27 was not on that image, and a `macos-27` job was never picked up by a runner, so the build used Xcode 26.6 and the macOS 26.5 SDK with a macOS 27 deployment target. Building against the macOS 27 SDK is still to be confirmed.
- **All 21 core checks pass** on Linux (Swift 6.1, locally and in CI). The new checks cover `TextTable` parsing, port links, the per-entry Run Container validation, `example(naming:)` and pretty JSON. A macOS 26 runner cannot launch binaries built for macOS 27, so the checks were built but not run on macOS.
- `Store.swift` (now `@Observable`) was type-checked on Linux against stand-ins for the AppKit symbols it uses. It was exercised with fake executables: concurrent jobs, refusal of a second job on the same resource, banners for failures and successes, cancel, output shown only when requested, and `--help`-gated features.
- **The redesigned UI has not been launched or looked at.** Layout, Liquid Glass rendering, animations and the sheet hand-offs need a run on macOS 27.

## Update: guided installation

Same date, on Linux:

- **All 22 core checks pass.** The new check ensures the installer package is only taken from apple/container's own HTTPS release downloads: it rejects other repositories, plain HTTP, and the unsigned package when a signed one exists, and returns nothing for an error response.
- The Homebrew route ran end to end against fake `brew` and `container` executables in a Linux container. The steps were: missing CLI → `brew install container` with streamed output → CLI found and adopted → `system start --enable-kernel-install` → engine running. Starting an installed but stopped engine was also run. `Setup.swift` was type-checked against stand-ins for sysctl, quarantine keys and URLSession.
- **Not exercised:** a real Homebrew install, the GitHub download, `pkgutil`, quarantine, the Installer hand-off and its wait, and the setup guide's appearance. These need a Mac with macOS 27.

## Update: 0.4 features

Same date, on Linux, against the upstream 1.5.0 source:

- **The JSON parsers follow the 1.5.0 encoders read from the upstream source** (tag 1.5.0, containerization 0.47.0), not from running a CLI. These are: ISO 8601 dates, mount types and users as enum objects, addresses with a prefix length, and cumulative `stats` counters (CPU in microseconds, so the percentage comes from two samples). Flag names for the run form, build, network and volume forms, `copy`, `image load/save/push` and `stats` come from the 1.5.0 command reference.
- **All 27 core checks pass** on Linux (Swift 6.1). The new checks cover:
  - container details, image dates and stats from 1.5.0-shaped JSON;
  - the run form's optional flags, including that it never emits a flag it does not gate on the help;
  - the build, network and volume forms;
  - per-service Compose arguments;
  - the container file listing and paths, and `container copy` arguments;
  - Docker image import parsing and its explicit socket.
- `scripts/check-docker-adapter.py` now also asserts the `Service` field that per-service Compose actions use; it passes with the real Docker CLI 29.8.2.
- The app icon is the Icon Composer package `Resources/AppIcon.icon`, generated by `scripts/make-icon.py`. On 2026-12-20 Xcode 26.6's `actool` compiled it on the CI macOS runner (Assets.car with light, dark and tintable appearances), and `ictool` rendered its Default, Dark, TintedLight, TintedDark, ClearLight and ClearDark renditions, which were checked by eye; it has not yet been seen in the Dock of a macOS 27 Mac.
- **Not exercised:** the new views, the menu bar extra, notifications and drag and drop were built by CI only. The following also need a real runtime: stats sampling, the file browser, `container copy`, builds, push, import from OrbStack or Docker Desktop, and the new Compose actions.

## Update: Aurora Ice and hybrid glass

The look was chosen from a canvas of browser mockups that compared four glass materials and five palettes. The app version uses SwiftUI materials, gradients and the system's clear Liquid Glass.

- **Built by CI only.** Two earlier builds were checked on a Mac from screenshots. They led to:
  - a see-through window and a hidden toolbar background;
  - no panel shadow, which made the inspector animation smooth;
  - system Liquid Glass panels sized to their content, over faint container stacks and waves.

  The latest version has not been looked at on a Mac yet, nor have the clear-glass setting, the transparency slider, dark mode and the Reduce Transparency fallback.
- **Contrast was checked by calculation, not on screen.** Measured against the panel tint over a light backdrop, violet text is 4.8:1 and mint text 4.9:1; against the dark tint, 7.2:1 and 10.7:1. Now that the window is see-through, the real backdrop depends on the desktop. A busy or dark wallpaper behind a light-mode window can lower contrast; the Background slider and Reduce Transparency are the remedies. White button text on the violet fill measures 5.4:1 in light mode and 5:1 in dark mode, and violet icons keep 3:1 on the dark backdrop.
- The app icon was regenerated in the new colors and checked at 16, 32 and 1024 px.

## Update: the design's floating shell

Screenshots showed the app still far from the chosen design: system split view, the sidebar collapsing while the inspector opened, a gray selection, and glass that barely showed. The shell was rebuilt from the design's source values.

- **What changed:** no title bar, with the system's own window buttons moved into the sidebar pane; floating panes for sidebar, page and inspector; a custom list with violet selection; an app-drawn backdrop (aurora blocks by default; arca, desktop picture and custom picture in Settings) with panes that show a pre-blurred copy of it under design B's clear glass (or C's crystal); Core Animation pane shadows. Earlier versions were checked from screenshots on a Mac: a clear window showed other apps' text through the panes; a behind-window blur (system materials) turned every pane into a white card over a gray window, because glass needs color behind it.
- **Built by CI.** The drawn backdrop has not been looked at on a Mac yet. Still to check there: the aurora backdrop and the clear and crystal panes in light and dark mode, the desktop-picture backdrop staying lined up while the window moves (it updates on the window's move notifications) and across screens, the custom picture, the traffic lights' hover symbols, window dragging from gaps and titles, the inspector slide, keyboard selection in lists and Reduce Transparency.

## Update: review fixes

From a code review, checked against the code and fixed (built by CI; the core checks run on Linux):

- A failed container list no longer switches every page to setup: it is read again after a second, and a failed parse or image read keeps the previous rows with a "not refreshed" note.
- A newer sheet request cancels an older one still waiting, so fast clicks cannot reopen a stale sheet.
- Stats keep retrying after an error instead of stopping until the tab is reopened.
- The menu bar's Stop Engine asks first, like the Engine page.
- Followed logs may stream past the 2 MB cap (up to 256 MB) and keep the last megabyte on screen; `testOutputLimitCanBeRaised` covers the configurable limit.
- Panes end above the activity capsule while it shows; inspector pills scroll instead of clipping; row actions show on the selected row as well as on hover; picture backdrops get a veil for contrast; deleted items leave the selection; published TLS ports (443, 8443) open over HTTPS.

Not changed, by choice: Settings still apply when the window closes (the macOS convention, and the paths show whether they exist); the Images badge stays as in the design; the resource pages keep their own card layout for now.

## Update: readability and everyday use

From a usability review (built by CI, not yet looked at on a Mac):

- Clear panes use a 30 % tint (the design's 12 %) and a backdrop blurred 6 (the design's 2.5), so secondary text stays readable on busy or dark backdrops.
- Each page's main action is a labeled button (Run, Pull, Import, Create, Build) instead of a bare icon; a container row always shows start/stop, with the shell on hover or selection.
- The Engine page hides the setup guide once the engine runs and has containers, and shows four everyday system commands (status, logs, disk usage, version), with the rest in its … menu.
- The sidebar no longer shows the image count, which read as a notification; only running containers are counted.

## Update: Apple Container 1.6.0

Date: 2026-10-23. Apple Container 1.6.0 was released on 2026-10-19. Checked on Linux against the upstream source (tags 1.5.0 and 1.6.0), not against a running 1.6.0 CLI:

- **What changed upstream, read from the diff:** `build` and `builder` moved into CLI plugins; `container commit` is new; `--network` takes repeated `alias=` properties, stored as `aliases` in the attachment's options; `k8s create` gained `--workers` and `--cni NONE`, `k8s load-image` gained `--node`, and `k8s list` prints one row per node with the cluster in the first column; `image list` prints the images it can read and then exits nonzero when it skipped any; `machine create` gained `--user`, `--uid`, `--gid` and `--home`. The build flags the form uses did not change. The release also fixes two security issues (image pulls by digest, and `build` reading outside its context).
- **Plugin help:** a small program on the same swift-argument-parser version (1.8.2) as 1.6.0 confirmed that `container build --help` and `container builder start --help` reach the CLI's plugin dispatcher with `--help` intact; the dispatcher replaces the first argument with the plugin's path, so the plugin prints `USAGE: build …` and `USAGE: builder start …`. `NativeHelp` accepts those, as it did for `k8s`. Through the dispatcher this needs the services running, which was not exercised.
- **All 31 core checks pass** on Linux (Swift 6.1, `swift:6.1-noble`). The new checks cover plugin help, the 68-entry catalog, DNS aliases in 1.6.0 JSON and in the run form's `--network` value (including rejecting `*`, commas and spaces), partial image listings, `commit` arguments, the Create Cluster form, clusters and nodes from a `k8s list` table, `load-image --node` arguments, version parsing and comparison, and telling a Homebrew CLI (a link into the Cellar) from the installer's.
- **CI build:** the macOS job built Arca.app with the new UI (macOS 26.6 runner, Xcode 26.6, Swift 6.3.3), and the Linux job ran the 31 checks. The macOS runner is older than macOS 27, so it built ArcaChecks without running it.
- **Review follow-up:** a Homebrew update first runs `brew update` and reads `brew info --json=v2 container`, and stops nothing when the formula does not have the release yet; a package update needs the CLI at `/usr/local/bin/container`; a new major version is not offered in place; the daily check's time and result survive a relaunch, and turning the check off hides the card at once. The checks cover the `brew info` parsing, the package path, major versions and the saved release; the Homebrew and Installer runs were not exercised.
- **On a Mac** (2026-10-23, macOS 27.0.1, Swift 6.4, Apple Container 1.5.0 installed and left as it was): the release app builds and its signature verifies; ArcaChecks passes all 31 checks; `check-native-catalog.py` finds 67 of 68 commands in 1.5.0 (only `commit`, which is gated, is missing) and 68 of 68 in the official 1.6.0 binaries, expanded from the package without installing it; the parsers read real CLI output correctly (versions, installer package choice, `brew info`, container, image and `k8s` lists, inspect), and so does the help gating for `commit`, `alias=`, `--workers` and `load-image --node`; Export Filesystem wrote a valid tar archive from a running container.
- **Process wait on macOS 27:** `Runner.run` sometimes hung for good in `Process.waitUntilExit()` (in about 5 of 8 ArcaChecks runs on that Mac, sampled in `-[NSConcreteTask waitUntilExit]`'s run loop), on main too. It now polls `isRunning` instead, and 15 of 15 runs passed with that change.
- **Not exercised:** none of the new UI has been clicked through, and none of the 1.6.0-only paths has run against a 1.6.0 engine: commit, DNS aliases resolving, cluster creation with workers, loading images into nodes, the update check against GitHub, and the update itself (stopping the engine, `brew upgrade container` or Installer, waiting for the new version, starting again).

## Update: Apple Container 1.6.1 on a Mac

Date: 2026-10-26, on the same Mac (macOS 27.0.1), after its engine was updated from 1.5.0 and came up as 1.6.1. The CLI calls below are the argument lists Arca builds, run with the CLI directly; Arca's sheets for them were not clicked through.

- **1.6.1 renamed the Kubernetes plugin** from `container k8s` to `container cluster` (same subcommands and options; the default cluster is `cluster-dev`), so the 1.6.0 build found none of its five Kubernetes commands. The catalog now uses `cluster`, and the store finds which name the local CLI has. `check-native-catalog.py` passes 68 of 68 on 1.6.1 and on the official 1.6.0 binaries, which still have `k8s`. Real `cluster --help` and 1.6.0 `k8s --help` output pick the right name.
- **DNS aliases:** `run --network default,alias=probe.alias.test,alias=.probe.alias.test` started the container; `inspect` keeps the aliases in the attachment's options, where Arca reads them. The container DNS server (`127.0.0.1:2053`) answered `probe.alias.test` and `web.probe.alias.test` with the container's address and `nothere.alias.test` with NXDOMAIN. No DNS domain was created (that needs `sudo`), so the system resolver did not route these names there; on that Mac a proxy's DNS answered every name instead.
- **Commit:** `commit` on the running container took half a second and the container kept running. The image's entrypoint and command are the container's own, which the Commit sheet now says.
- **Clusters:** `cluster create --name arca-verify --workers 1 --cpus 2 --memory 2g` brought up two Ready nodes in 46 s. `cluster list` printed one row per node and parsed into one cluster with both nodes. `cluster load-image --node arca-verify-worker-1` put the committed image on the worker only (checked with `crictl images` on both nodes), and a pod using it with `imagePullPolicy: Never` ran there. `cluster delete` removed the nodes and the cluster's kubeconfig entry, but left kubeconfig without a current context (it had been another one before); the Kubernetes page now says so. The original kubeconfig was put back afterwards.
- **Checks:** ArcaChecks passes all 31 checks in 5 of 5 runs, and the release app builds.

## Update: Apple Container 1.7.1

Date: 2026-12-02. Apple Container 1.7.1 was released on 2026-11-06. Arca now targets Apple Container 1.7.1+ directly without pre-1.7.1 compatibility fallbacks (removed `KubernetesPlugin` / `k8s` fallback, legacy `cluster load-image` / `LoadIntoClusterSheet`, reference-date-seconds and string-status JSON fallbacks, two-sample CPU fallback, and `--help` gating for 1.5–1.7 flags). Checked on macOS 27 (MacOSX27.2 SDK) against the upstream `1.6.1...1.7.1` source diff and Apple Container 1.7.1 installed locally via Homebrew (`/opt/homebrew/bin/container`):

- **What changed upstream:** `container stats --format json` now includes `cpuUtilization` (fraction of one core); `container cluster create` added `--shared-image-store` (replacing the removed `cluster load-image` subcommand) and per-worker sizing via `--workers count=<n>,cpus=<n>,memory=<size>` (with `--cpus`/`--memory` now sizing only the control plane when workers are requested); `container cluster list` now prints one row per cluster (`NAME`, `NODES`, `K8S VERSION`, `STATE`) and adds `--nodes` for per-node rows; and container lifecycle commands (`list`, `start`, `stop`, `kill`, `delete`, `prune`) exclude cluster nodes.
- **Catalog and real 1.7.1 help:** `cluster load-image` was removed from `NativeOperation.all` (67 leaf commands). `check-native-catalog.py` passed **67/67** against both the extracted official 1.7.1 installer binaries and the locally installed Homebrew 1.7.1 CLI, and a recursive walk of the 1.7.1 CLI and plugin subcommand trees confirmed an exact 67-command match.
- **Checks and build:** `swift run ArcaChecks` passes all **31** checks (covering 1.7.1 `cpuUtilization`, `--shared-image-store`, per-worker `--workers count=...,cpus=...,memory=...`, and `cluster list` / `cluster list --nodes` tables), and `bash scripts/build-app.sh` builds and ad-hoc signs the release `Arca.app` with zero warnings.
- **Live E2E on Apple Container 1.7.1 (Homebrew `1.7.1_3`, macOS 27.2 SDK):**
  - Started the engine with `container system start --enable-kernel-install` (downloaded and unpacked Kata 4.3.1 kernel) and confirmed live plugin help through the dispatcher (`build`, `builder start`, `cluster create`).
  - Built `local/arca-e2e:dev` with Arca's `container build --progress plain --tag ...` arguments, ran `arca-e2e` with `--network default,alias=e2e.test --label arca=e2e`, ran `container exec arca-e2e ls -1Ap /`, and committed `local/arca-e2e:commit` while running.
  - Verified `container stats --format json --no-stream arca-e2e` includes `cpuUtilization`, and compiled/ran `ArcaCore` directly against the real captured outputs (`NativeParser.containers`, `NativeParser.images`, `NativeParser.stats`, `ContainerFiles.parse`, `TextTable.parse`) — all parsed cleanly, including DNS alias `e2e.test` and `cpuPercent`.
  - Created a 2-node cluster with `container cluster create --name arca-e2e-k8s --workers count=1,cpus=2,memory=2g --cpus 2 --memory 2g` (both control-plane and worker reached `Ready` in 1m 21s). Confirmed `cluster list` (`NAME`, `NODES`, `K8S VERSION`, `STATE`) and `cluster list --nodes` (`CLUSTER`, `NODE`, `ROLE`, `STATE`, `CPUS`, `MEMORY`, `ADDR`, `PORTS`) both parse cleanly via `TextTable.parse`, and confirmed `container list --all` excludes cluster nodes.
  - Note: `--shared-image-store` failed on Homebrew's `1.7.1_3` bottle because it does not bundle `cluster-shim` (`.../plugins/cluster/resources/cluster-shim`, which requires running container services at build time and is included in Apple's official `.pkg` installer).
  - Launched the release `Arca.app` against the live 1.7.1 engine with the test container and cluster running (process stayed healthy, no crash); UI sheets were not clicked through interactively. Cleaned up all test resources and restored `~/.kube/config` afterward.

## Update: pure native Apple Container cleanup & app icon

Date: 2026-12-03. Removed all Docker CLI, Docker Compose, Socktainer, and Docker image-import compatibility layers so Arca targets Apple Container natively with zero third-party bridge code, and redesigned `Resources/AppIcon.icns` in `scripts/make-icon.py` using macOS CoreGraphics via Swift.

- `ArcaChecks` now runs **28** core checks (`testTopologyGraphWiresAndSandboxTakeover` updated for standalone/sandbox workloads; `testNativeBackendUsesConfiguredCLI` covers pure native command construction).
- `scripts/check-native-catalog.py` confirms **67/67** native Apple Container subcommands.

## Update: every Apple Container 1.7 feature

Date: 2026-12-11, on macOS 27.2.1 with Apple Container 1.7.1 (Homebrew `1.7.1_3`, engine running) and Swift 6.4.2. Checked against the upstream `1.6.1...1.7.1` source diff (`Sources/` and `docs/`), and closed the gaps the earlier 1.7.1 pass left:

- **Cluster records:** the cluster topology now reads `cluster list --format json` (`NativeParser.clusters` → `ClusterRecord`): the stored configuration (Kubernetes version, CNI, `sharedImageStore`, `remove`, labels, nodes and roles) and the status (`running`, `degraded` or `stopped`, with per-node state, addresses and ports). Degraded clusters show how many nodes are up, as the CLI's table does. CPUs and memory still come from `cluster list --nodes`, which the JSON does not carry.
- **Worker groups:** `ClusterOptions.workerGroups` writes one `--workers` per group (`<n>` or `count=<n>,cpus=<n>,memory=<size>`), up to the CLI's 1024 workers; the form adds and removes groups and names the workers as the CLI numbers them. The `--shared-image-store` warning from `docs/cluster.md` is shown when sharing is on, and `--rm` says the cluster stays listed as stopped.
- **Cluster nodes:** each node's menu offers logs, inspect, stats and a shell in Terminal, the commands 1.7 still allows on nodes; nothing offers start, stop, kill or delete on a node.
- **`[container.dns]`:** the Engine page edits the section in `~/.config/container/config.toml` (`$XDG_CONFIG_HOME` honored) and compares it with what `system property list --format json` reports, offering a restart when they differ. Only that section changes; a file that sets `container.dns` another way, or holds lines Arca could not write back exactly, is refused.
- **Minimum version:** `ReleaseVersion.minimumSupported` is 1.7.1 and the Engine page warns when the CLI is older.
- **No change needed:** the default kernel (Kata 4.3.1, `vmlinux-6.18.56-208`) is installed by `system kernel set --recommended` and `system start --enable-kernel-install`, so Arca hard-codes none; `stats` already used `cpuUtilization`; `cluster delete` errors for unknown names reach the job output as the CLI writes them; backup exclusion of snapshots and root filesystems is upstream only.
- **Checks and build:** `swift run ArcaChecks` passes all **30** checks (new: `testClusterListJSON`, `testContainerDNSDefaults`; worker groups and `isSupported` added to existing checks). `check-native-catalog.py` passes **67/67** against the local 1.7.1 CLI. `bash scripts/build-app.sh` builds and signs the release app without warnings.
- **Against the real CLI:** `ArcaCore` compiled with a small probe parsed this Mac's `cluster list --format json` (no clusters) and `system property list --format json` (no DNS defaults), and built `cluster create --name probe --workers count=1,cpus=2,memory=2g --workers 1 --shared-image-store`, which was not run.
- **Not exercised:** no cluster was created, so the JSON parser has only seen upstream-shaped test data with nodes; the new sheet, topology and DNS card were not clicked through; the DNS card's save and engine restart were not run on this Mac.

## Update: Apple Container 1.8.0

Date: 2026-12-17, in a Linux container without a Mac. Checked against the upstream `1.7.1...1.8.0` source diff (`Sources/`, `docs/`, `Makefile`), shallow clones of both tags:

- **Catalog:** 1.8.0 adds and removes no commands (no new command files, and the command registrations are unchanged), so `NativeOperation.all` stays at **67**. Only the `list` example changed, to show `--label`. `check-native-catalog.py` was not run against a 1.8.0 binary.
- **New upstream behavior and Arca's support:** `container list -l/--label key[=value]` (Arca: `ContainerLabelFilter`, `⌘K` `label:` filters); `builder start --debug`, `build --debug` and `[build] debug` (builder card, Build form switch, Engine `Builder debug` card, `BuilderStatus.debug` from the shim arguments, `build.debug` from `system property list --format json`); `volume create --opt journal=none` and default `ordered` journaling (Create Volume journal picker); vmnet subnet checks on `network create` (`NetworkOptions.subnetProblem`); `image list` skipping unreadable images with a warning and exit 0 (`NativeParser.imageListing`); `image load` refusing init/builder image names (the CLI's error is shown).
- **No change needed:** `export` now refuses a directory as output (Arca always passes a file from a save panel); publish ports may now be 1 (Arca's form never refused it); negative or oversized memory sizes are rejected by the CLI; the kernel is still Kata 4.3.1; the cluster plugin's iptables setup, `RuntimeLinux` cleanup and the build system changes are internal.
- **Minimum version:** `ReleaseVersion.minimumSupported` is 1.8.0.
- **Checks:** `swift run ArcaChecks` (Swift 6.1 on Linux, in Docker) passes all **40** checks (new: `testApple180Features`; `testReleaseVersions`, `testContainerFeatures` and `testSwitchboardParsers` updated).
- **Not exercised:** no 1.8.0 engine was available, so none of this ran against the real CLI; the SwiftUI changes (builder card, Build/Volume forms, Engine card, `⌘K` label filter) compile only in CI's macOS job and were not clicked through.

## Update: docker build command lines and the Terminal docker

Date: 2026-12-18, on the Mac mini (macOS 27.2.1, Swift 6.4.2, Apple Container 1.8.0, engine already running).

- **Checks and build:** ArcaChecks passes all 43 checks; the release `Arca.app` contains `arca-docker`, and `codesign --verify --deep --strict` passes.
- **Terminal docker, run from the bundle against the real engine:** `docker build -t … -f docker/app.Dockerfile --build-arg GREETING=hello --secret id=tok,src=token.txt --network host .` printed the `--network` note and the translated `container build` line with absolute paths, built, and the image's files showed both the build argument and the secret mount. `docker tag` produced the same digest under the new name; `docker buildx build --platform linux/arm64,linux/amd64` built and stored both variants; `docker ps` went to the installed Docker; with no arguments it printed its help.
- **Not exercised:** Arca's New → Build panel, the Build form's new fields, `⌘K` build/`rebuild` and Settings → Terminal were built by CI only; Install/Remove of the link, `--push` to a registry, and Ctrl-C during a Terminal build (checked on Linux only) were not run on a Mac.

## Not yet verified

Some paths still need interactive end-to-end verification in a live environment:

- Creating, starting, stopping and deleting real containers; pulling, building and pushing images; copying files.
- Network traffic, DNS, published ports, volume persistence, resource stats.
- Linux machine creation, mounts and interactive login.
- Kubernetes cluster creation from Arca's own sheets, and CNI options other than the bundled one.
- Terminal automation permission, administrator DNS authorization and interactive registry login.
- Live output of the real CLI in the Activity overlay, for example whether image pull progress is written line by line when not attached to a terminal.

Command help verification only proves that entry points and argument descriptions belong to the real CLI.

## Reproduce

```sh
swift run ArcaChecks
python3 scripts/check-native-catalog.py
```

CLI paths can be set with `ARCA_CONTAINER` and `ARCA_PLUGINS` respectively. The checks never pull images or create containers.
