# AGENTS.md

Guidance for AI coding agents working in this repository.

## What this is

Harbor is a pure native Swift + SwiftUI macOS GUI for Apple Container 1.7.1+ (0.4 preview, macOS 27). It never implements a VM, engine, or third-party runtime compatibility layer itself: every action shells out (without a shell) directly to the official `container` CLI. No external Swift package dependencies, no Electron/WebView/Node.

## Language: English only

Everything in this repository is written in English, with no exceptions:
- code: identifiers, comments, UI strings, error and log messages, test names and test data;
- docs: `README.md`, `FEATURES.md`, `VALIDATION.md`, this file and any new Markdown;
- scripts, config files and file names;
- git: commit messages, branch names, PR titles and descriptions, review replies.

This holds even when the request is written in another language: translate, don't copy. If a file you touch still contains non-English text, translate it in the same change.

## Commands

The app is macOS only (SwiftUI, AppKit, `codesign`). The minimum is macOS 27 (`Package.swift`, and `LSMinimumSystemVersion` in `scripts/build-app.sh`), so building needs the macOS 27 SDK: Xcode 27 or its Command Line Tools. `HarborCore` and `HarborChecks` also build and run on Linux, so core changes can be verified without a Mac; keep `HarborCore` free of SwiftUI/AppKit.

CI (`.github/workflows/ci.yml`) builds `Harbor.app` on a macOS runner and runs `HarborChecks` on Linux (and on macOS once the runner is on 27). Without a Mac, CI is the only way to compile the SwiftUI target, so push and read its result before calling UI work done.

```sh
bash scripts/build-app.sh                 # release build → ./Harbor.app (ad-hoc signed, not notarized)
HARBOR_CONFIGURATION=debug bash scripts/build-app.sh
swift build --product Harbor              # compile only
swift run HarborChecks                    # run the test suite
docker run --rm -v "$PWD":/src -w /src swift:6.1-noble swift run HarborChecks   # same, on Linux
python3 scripts/check-native-catalog.py   # verify every catalog entry against local `container <path> --help`
```

Env overrides: `HARBOR_BUILD_DIR` (build cache), `HARBOR_CONTAINER`, `HARBOR_PLUGINS` (the CLI's `libexec/container/plugins` folder, found next to the CLI by default). None of the checks pull images or create containers; keep it that way.

### Tests are not XCTest

`Tests/HarborCoreTests/HarborCoreTests.swift` is compiled as the `HarborChecks` **executable target** (see `Package.swift`), so `swift test` does nothing useful. The file defines its own `XCTAssert*` shims that call `precondition`/`fatalError`, and a `@main` that calls each test method explicitly. When adding a test:
- add the method to `HarborCoreTests`,
- call it from `HarborChecks.main()` (otherwise it never runs),
- update the count/summary in the final `PASS:` line.

There is no filter flag; to run a single test, temporarily comment out the other calls in `main()`.

## Architecture

```
SwiftUI (Sources/Harbor) → HarborCore → Foundation.Process → container CLI → Apple Container services
```

**`HarborCore`** (library, UI-free, everything testable lives here):
- `Command.swift`: `Command` (executable + argv array, never a shell string; `quote` leaves safe words bare), `TerminalScript` (the AppleScript/shell line for Terminal hand-off), `Runner.run/checked` (runs off-main via `Task.detached`, writes stdout/stderr to separate temp files to avoid pipe deadlock, polls for timeout/cancellation then SIGTERM→SIGKILL, stops a command once either stream passes its `outputLimit` (2 MB by default; followed logs pass 256 MB and keep only the last megabyte on screen), optionally streams complete lines to `onOutput` about every 250 ms), and `RuntimeConfig` (native `container` CLI path; builds `nativeCommand`).
- `Native.swift`: `NativeParser` (parses `container ... --format json` as 1.7.1+ encoders write it: ISO 8601 dates, mount types and users as single-key enum objects (`{"virtiofs":{}}`, `{"id":{"uid":0,"gid":0}}`), `ipv4Address` with its prefix length, `stats` rows with `cpuUtilization`, DNS `aliases` in a network attachment's options; throws on unknown shapes rather than returning empty lists; `imageListing` keeps the rows printed before failing on unreadable images), `ArgumentTokenizer` (POSIX-style quote/escape splitting only, no expansion), `NativeHelp.matches` (confirms `--help` output belongs to the requested subcommand, not the root fallback; plugins in `NativeHelp.plugins` (`build`, `builder`, `cluster`) print `USAGE: builder start ...` and only load while the engine runs), and `NativeOperation.all`, the catalog of all 67 leaf CLI commands (`terminal`/`destructive`/`admin` flags; `groups` and `operations(in:)` for the UI).
- `Forms.swift`: `BuildOptions`, `NetworkOptions`, `VolumeOptions`, `ClusterOptions` (`cluster create` with repeated `WorkerGroup`s for `--workers` and `--shared-image-store`, plus the upstream sharing warning) (form → argv with `problem`, like `RunOptions`), `ContainerCommit` (`commit`), and `ResourceName`.
- `Files.swift`: `ContainerFiles` (browse with the container's own `ls -1Ap`, copy with `container copy`; local paths with a colon are refused because `copy` reads `id:path`).
- `Installer.swift`: `InstallerPackage` (picks the signed `.pkg` from the latest apple/container GitHub release JSON) and `ReleaseVersion` (the version in `container --version`, numeric comparison, `minimumSupported`/`isSupported` (1.7.1), whether a CLI path is a Homebrew link into its Cellar).
- `SystemConfig.swift`: `ContainerDNSDefaults`, the `[container.dns]` section of the user's `config.toml` (`configFile` honors `XDG_CONFIG_HOME`; `inUse` reads `system property list --format json`; `read`/`applied` change only that section and throw on anything they could not write back exactly).
- `Models.swift`: `ContainerRow` (native rows with `ContainerDetails`) with `PortMapping`s (browser `url` per published TCP port), `ImageRow`/`ImageReference` (keeps registry ports and digests out of the tag; `isValid` for image fields, `isNewName` for names the user gives; `sameImage` matches `docker.io/library/…` spellings; `displayParts`/`shortDigest` format compact names and digest pills), `RunOptions` (Run Container form → argv; `problem` is the inline validation message; DNS aliases ride on `--network name,alias=…`, on `default` when no network is chosen), `ContainerStats` (`cpuUtilization`/`cpuPercent` and cumulative network `rate`), `TextTable` (column-aligned CLI listings → rows, nil when not aligned), `JSONText.pretty`, and `ClusterRecord` with `NativeParser.clusters` (`cluster list --format json`: configuration plus `running`/`degraded`/`stopped` state and per-node state).
- `Topology.swift`: `SandboxLease` and `TopologyGraph` (clusters local containers and agent sandboxes, ingress ports, networks, volumes and mounts; `agentContextJSON` and `CommandDeckParser`).

**`Harbor`** (executable, SwiftUI/AppKit, one `Window` scene):
- `Store.swift`: the single `@MainActor @Observable` store (views read it with `@Environment(Store.self)`), plus `Job`, `EngineState`, `SheetRoute` and `NativeRequest`.
  - `run(_:subject:showOutput:_:)` is the one path for user-triggered work (`perform` wraps it for one command, `stream(_:into:timeout:)` runs a command inside a job). Each `Job` is its own `@Observable` object, so streamed output redraws only the views showing that job.
  - Jobs run concurrently. A job with a `subject` (container ID, `"image <ref>"`, `"engine"`, etc.) refuses to start while another job on that subject runs, and `isBusy(_:)` disables the matching controls.
  - When a job ends, `banner` drives the activity capsule (failures stay, successes clear after 4 s), `changeCount` tells raw listings to reload, and `refresh()` re-reads state.
  - `listings` keeps each resource page's last raw CLI listing. `ResourceView` shows it at once and refreshes in place with `readListing`, and `prefetchPages` reads every page when the engine comes up. Pages must not open empty and grow when data arrives: keep fetched data in the store and assign only values that changed (as `apply` does).
  - `present(_:)` is the only way to show a sheet; it closes the current one first, since macOS shows one at a time, and a newer request cancels an older one still waiting.
  - A failed container list is read once more after a second before the engine counts as stopped, and only while it was running; a list or image read that fails while the engine answers keeps the previous rows and sets `containerError`/`imageError`. Pages must not flip to setup or empty on one hiccup.
  - The store owns polling (started in `init`, so it continues for the menu bar extra with the window closed): every 6 s while the app is active, every 30 s in the background only while the menu bar extra is shown. `apply` only reassigns values that changed, and a refresh requested mid-read queues one more pass. Async work snapshots `config` and discards results if it changed meanwhile.
  - `installedVersion` comes from `container --version`, read when the CLI path changes and whenever the engine comes up; `latestRelease` from the daily GitHub check (`checkForUpdate`, only while `Preference.updateCheck` is on and the app is active), and `availableUpdate` compares them. `imageWarning` holds what the CLI said about images it skipped.
  - Persists only `RuntimeConfig`, sandbox/takeover markers, and the `Preference` values (menu bar extra, notifications, key hints, update check with its last run and result, glass style, backdrop style and custom picture path) in `UserDefaults`. A job that fails or runs 5 s or longer while Harbor is inactive posts a user notification. Cancels running jobs via `willTerminate` in `init` and handles Terminal hand-off via `osascript`.
- `HarborApp.swift`: the window (hidden title bar), menu bar extra, and menu commands/shortcuts (including the Go menu, ⌘1–⌘8), plus the `ViewState` alias.
- `MenuBarView.swift`: the menu bar extra (engine state, per-container actions, opening the window).
- `ContainerPanels.swift`: the inspector's Stats tab (`cpuUtilization`, Swift Charts) and Files tab (browse, download, upload, drop to upload).
- `FormSheets.swift`: Build Image, Tag Image, Commit to Image, Create Cluster, Create Network, and Create Volume sheets.
- `RootView.swift`: the chromeless Spatial Optics shell (`Orbit` and `Library` lenses, HUD capsules, Activity peek/tray, `CommandDeckOverlay`, `SpatialModalOverlay`, `SpatialConfirmOverlay`, and `Store.open` drop routing).
- `Shell.swift`: shared chrome controls (`WindowControls`, `WindowDragArea`, `PageScaffold`, `GlassControls`/`HeaderIcon`/`HeaderMenu`, `PrimaryActionButton`, `GlassSearchField`, `PillPicker`, `SelectableRows`, `MiniButtonStyle`, `InfoSection`/`InfoRow`, and `paneScroll()`).
- `ActivityViews.swift`: the Activity tray (`ActivityList`) and `JobOutputSheet`.
- `OrbitView.swift`, `LibraryView.swift`, `CommandDeck.swift`, `ImagesView.swift`, `RunContainerSheet.swift`, `EngineView.swift` (with `EngineSetupView` and in-window `SettingsView`).
- `NativeViews.swift`: `ResourceView` for build/network/volume/machine/registry/cluster (the CLI listing parsed with `TextTable`, per-row actions from `Page.rowActions` that prefill the resource name via `NativeOperation.example(naming:)`), the command catalog, and `NativeOperationSheet` (edit args, load and verify local `--help`, enable Run only if the help matched, confirm destructive ops, optionally run in Terminal; `system dns create/delete` run with `sudo` in Terminal).
- `Setup.swift`: installing Apple Container (`installWithHomebrew`, `installWithHomebrewInTerminal`, `installWithOfficialInstaller`), all ending in `startInstalledEngine` (locate the CLI, `adoptCLI`, `system start`), updating it (`checkForUpdate`, `updateEngine`: refuse before stopping anything when Homebrew does not offer the version yet or the CLI is not the package's `/usr/local/bin/container`; stop the engine, `brew upgrade container` for a Homebrew CLI or the signed package otherwise, wait for the new version, start the engine again; a failed install restarts the engine), plus `HostInfo.isAppleSilicon`. `SetupGuide` and `UpdateCard` in `EngineView.swift` are its UI.
- `Components.swift`: `LogTextView`/`OutputPanel` (NSTextView-backed output that appends incrementally and follows the end), `PortLinks`, `StateBadge`, `RowIcon`, `EntryListEditor`.
- `Backdrop.swift`: `BackdropStyle` (aurora, harbor, desktop picture, custom picture), the `Backdrop` model (style, picture, size and origin relative to the window, and `mirror`, the backdrop pre-blurred for the glass style), `BackdropView`, `BackdropMirror`, `BackdropContent`, `BackdropTracker` (keeps picture backdrops lined up with the screen) and the aurora and harbor painters.
- `Theme.swift`: the Aurora Ice colors (dynamic light/dark), `GlassStyle`, the `GlassPanel` modifier (the pane's part of the mirror under `ClearSurface` or `CrystalSurface`, with `PaneShadow`) with `glassPanel()`, `card(padding:)` and `huggingGlassPanel(height:)`.

## Invariants to preserve

- **No shell evaluation of user input.** Always pass argv arrays to `Process`. The only shell path is Terminal (`TerminalScript`, used by `Store.openInTerminal`), where every argument goes through `Command.quote` and the working directory is quoted separately. Tests (`testTokenizerDoesNotEvaluateShell`, `testRunArgumentsKeepEnvironmentLiteral`, `testShellQuoteRoundTrip`, `testTerminalScriptQuotesEveryPart`) guard this.
- **Pure Apple Container backend.** `nativeCommand` uses only `config.container`. Harbor carries no Docker CLI, Compose, or Socktainer integration.
- **Installers come only from official sources, and passwords never pass through Harbor.** `InstallerPackage.parse` accepts only HTTPS `.pkg` assets from `github.com/apple/container/releases/download/` (guarded by `testInstallerPackageComesFromOfficialReleases`). The downloaded package is quarantine-marked and must pass `pkgutil --check-signature` before Installer opens it. Anything that needs a password happens in macOS Installer or Terminal.
- Don't invent UI for commands the CLI doesn't have (e.g. there is no `cluster start` or `cluster load-image` in 1.7.1). Harbor targets Apple Container 1.7.1+ directly (`ReleaseVersion.minimumSupported`) and does not carry compatibility fallbacks for older CLI versions; when Apple Container ships a release, move to it and support its new features rather than keeping old paths.
- Cluster nodes are not containers to Harbor: the CLI hides them from `list` and refuses lifecycle commands on them, so node UI offers only logs, inspect, stats and exec.

## App icon

`Resources/AppIcon.icns` is generated: change `scripts/make-icon.py` (uses macOS Swift + CoreGraphics; no external Python packages) and run `python3 scripts/make-icon.py`, never edit the `.icns` by hand. `scripts/build-app.sh` copies it into the bundle.

## Keeping the catalog in sync

`NativeOperation.all` entries must stay in the literal form `.init("group", "title", "sub command", ...)`: `scripts/check-native-catalog.py` extracts command paths from `Native.swift` with a regex on that form. Group names are matched as strings by the UI (`Page.group`, `NativeActionsMenu(group:)`, the Engine page's `"System"` tiles) and by `testNativeCatalogIncludesAllFeatureGroups`. `Page.rowActions` names catalog IDs whose examples must end with the resource name. The timeout/cancel/output-limit tests match on wording in `Runner`'s error messages. When adding or removing a command, also update the table in `FEATURES.md` and the 67-command counts in `README.md`/`FEATURES.md`/`VALIDATION.md` (and in `testNativeCatalogIncludesAllFeatureGroups`). `VALIDATION.md` records what was actually verified versus only help-checked; don't claim end-to-end runtime verification there unless it was done.

## UI conventions

- The layout is the design's **floating shell**, not the system split view: the window has no title bar, and panes of glass float over a backdrop the app draws itself with gaps between them (10 pt from the window edge, 14 between sidebar and page, 12 between page and inspector). The sidebar is a pane with the window's buttons inside it; each page is a `PageScaffold` whose title and controls sit on the backdrop; details open in a pane of their own beside the page. Don't bring back `NavigationSplitView`, `.toolbar`, `.searchable` or `.inspector`: the split view collapsed the sidebar when the inspector opened, and toolbar items reflowed while it slid in. Gaps and titles move the window (`WindowDragArea`); controls must not overlap the sidebar's traffic lights.
- Lists use `SelectableRows`, whose violet selection stays violet when the list loses focus (the system list turns it gray). Keep `ContentUnavailableView`, menus, popovers, sheets and grouped `Form`s in sheets; they are native and fine.
- The look is **Aurora Ice with clear glass**, design B + 4 (`Theme.swift`, `Backdrop.swift`; values cited in comments). Glass needs color and shape behind it: over a plain or white background (the desktop through a clear window, or a behind-window blur) every recipe read as a white card, so Harbor draws its own backdrop (`BackdropStyle`: aurora blocks by default, the design's harbor, the desktop picture lined up with the screen, or a custom picture). Panes use public API only: each draws its part of `Backdrop.mirror` (the backdrop rendered once with the glass style's blur and saturation: 6 and 1.6 for clear, 14 and 1.8 for crystal), lined up through `Backdrop.space`, then `ClearSurface` (design B, with a 30 % tint instead of 12 % and blur 6 instead of 2.5 so small gray text stays readable on any backdrop; 122° sheen, top-left and bottom-right edge light, faint inner glow, white border) or `CrystalSurface` (design C: stronger tint, inner glow, sheen, edge light), and a Core Animation `PaneShadow` cut out under the pane. Don't use behind-window `NSVisualEffectView`s or SwiftUI materials for panes: they cannot be tuned and looked flat. A `glassPanel()` inside another pane draws as a lighter well (`insidePane`), never as a second sheet of glass. Floating controls (header groups, the activity capsule) always use the system's clear Liquid Glass (`.glassEffect(.clear…)`), which bends the backdrop. With Reduce Transparency the panes are solid. Don't add other materials or fills for content.
- Pane sizes: a pane stretched over the whole page reads as a background, so lists use `huggingGlassPanel(height:)` and scrolling pages of cards use `paneScroll()`, which keeps the cards' shadows from being cut off at the sides.
- Colors come from `Theme.swift` only, never literal values in views:
  - `Color.harbor` (violet) for tint, selection washes, brand icons and the primary button;
  - `Color.harborText` for small violet text;
  - `Color.harborLive` for running, connected and success (the design's deep violet);
  - `Color.harborInk` for body text (set on the shell) and `Color.harborSub` for secondary text, section labels and idle icons.
  
  Each has a light and a dark value; keep text at 4.5:1 on glass in both.
- Page filters (such as All / Running / Stopped) are `PillPicker`s in the page's pane, with the list they filter.
- Key actions stay visible: each page's main action is a labeled `PrimaryActionButton` (a short verb such as Run or Pull, with the full name and shortcut in its tooltip), and a container row always shows start/stop; secondary row actions show on hover and on the selected row. Sidebar badges count only what signals activity (running containers), never totals. Finished states step aside: the Engine page drops the setup guide once the engine runs and has containers, and shows only everyday system commands, with the rest in its … menu.
- Pane shadows are Core Animation shadows with a fixed path (`PaneShadow`); never a blurred SwiftUI `.shadow` on a pane, which is redrawn on every frame of a resize and made the inspector animation stutter.
- Buttons drawn on a page or card never end in an ellipsis, even when they ask first (Stop Engine, Update, Run Container); the dots read as clutter there. Menu items keep the macOS ellipsis for commands that ask for more (Delete…, Stop Engine… in the menu bar extra), as do Choose… buttons that open a file panel, and a busy label such as Starting… is a state, not an ellipsis.
- Lifecycle actions run as quiet jobs with a `subject`; only commands whose output is the point pass `showOutput: true`.
- Animate state changes with `.animation(_:value:)` scoped to the value that changed, not global animations.
- Long or growing text goes through `OutputPanel`, never a giant `Text`.

## Code style

Compact but readable: short type bodies, `;` only for trivially related statements, and break modifier chains across lines once they stop fitting comfortably. Keep views small and split by page or concern. Language mode is Swift 5 (`swiftLanguageModes: [.v5]`) on the Swift 6 toolchain, min macOS 27. Views use the `ViewState<T>` alias for `SwiftUI.State` (defined in `HarborApp.swift`) to avoid ambiguity with SDKs that export a `State` macro; use it for new `@State` properties and spell out the property type when the initial value is an implicit member (`@ViewState<Tab> private var tab: Tab = .overview`).
