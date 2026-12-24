import SwiftUI
import AppKit
import OSLog
import UniformTypeIdentifiers
import UserNotifications
import ArcaCore

/// What Arca knows about the native engine.
enum EngineState: Equatable {
    case checking, missingCLI, stopped(String), running
    var isRunning: Bool { self == .running }
    var isInstalled: Bool { switch self { case .stopped, .running: true; case .checking, .missingCLI: false } }
}

/// A catalog command opened in the command sheet, with the arguments to start from.
struct NativeRequest: Identifiable {
    let operation: NativeOperation
    let arguments: String
    init(_ operation: NativeOperation, arguments: String? = nil) { self.operation = operation; self.arguments = arguments ?? operation.example }
    var id: String { operation.id + "|" + arguments }
}

/// The window's one modal sheet; `Store.present` swaps sheets without overlapping them.
enum SheetRoute: Identifiable {
    case run(RunOptions), pull, operation(NativeRequest), output(Job)
    case build(BuildOptions), tag(ImageRow), createNetwork, createVolume
    case commit(ContainerRow), createCluster, catalog, engine, updates

    var id: String {
        switch self {
        case .run: "run"
        case .pull: "pull"
        case .operation(let request): "operation " + request.id
        case .output(let job): "output " + job.id.uuidString
        case .build: "build"
        case .tag(let image): "tag " + image.reference
        case .createNetwork: "network"
        case .createVolume: "volume"
        case .commit(let container): "commit " + container.id
        case .createCluster: "cluster"
        case .catalog: "catalog"
        case .engine: "engine"
        case .updates: "updates"
        }
    }

    /// Form sheets with user input disable interactive dismissal so Escape or outside clicks never discard edits.
    var dismissesOnBackdropTap: Bool {
        switch self {
        case .output, .catalog, .engine, .updates: true
        case .run, .pull, .operation, .build, .tag, .createNetwork, .createVolume, .commit, .createCluster: false
        }
    }
}

/// Unified in-window confirmation shown as a sheet over the Switchboard window (`ConfirmationSheet`):
/// a short title, the affected items one per line, one short consequence line, and the exact command in small type.
struct ConfirmationRequest: Identifiable {
    let id = UUID()
    let title: String
    /// One short line under the list: what happens or what it frees. Empty for none.
    let message: String
    let groups: [ConfirmGroup]
    /// Exact command lines, shown last in small monospaced type.
    let commands: [String]
    let confirmTitle: String
    let destructive: Bool
    /// A second, milder way to go on, shown before Cancel.
    var alternate: Alternate? = nil
    let action: @MainActor () -> Void

    struct Alternate {
        let title: String
        let action: @MainActor () -> Void
    }
}

/// A titled run of affected items in a confirmation (the title is left out when the dialog has one group).
struct ConfirmGroup: Identifiable {
    let id = UUID()
    var title: String? = nil
    var items: [ConfirmItem]

    init(_ title: String? = nil, _ items: [ConfirmItem]) {
        self.title = title
        self.items = items
    }
}

/// One affected item: its name, an optional right-aligned detail (size, state), and a kind symbol.
struct ConfirmItem: Identifiable {
    let id = UUID()
    let name: String
    var detail: String? = nil
    var symbol: String = "circle"
    var monospaced: Bool = false

    static func container(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "shippingbox") }
    static func image(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "square.stack.3d.up") }
    static func volume(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "externaldrive") }
    static func network(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "network") }
    static func cluster(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "hexagon") }
    static func machine(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "desktopcomputer") }
    static func builder(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "hammer") }
    static func engine(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "cpu") }
    static func registry(_ name: String, _ detail: String? = nil) -> ConfirmItem { .init(name: name, detail: detail, symbol: "key") }
    static func command(_ line: String) -> ConfirmItem { .init(name: line, symbol: "terminal", monospaced: true) }
}

/// Filter segments for Column 01 (Networks & Containers).
enum ContainerFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case up = "Up"
    case issues = "Issues"
    case ports = "Ports"
    var id: String { rawValue }
}

/// Active mode of the docked bottom Workbench Deck.
enum DeckMode: Equatable {
    case resource, changes, disk, create
}

/// Height presets for the docked bottom Workbench Deck.
enum DeckHeight: String, CaseIterable, Identifiable {
    case min = "Min"
    case std = "Std"
    case tall = "Tall"
    var id: String { rawValue }
}

enum FindCommand: Equatable { case focus, next, previous }

/// One ⌘F / ⌘G / ⇧⌘G press; `serial` makes repeated presses of the same command distinct.
struct FindRequest: Equatable {
    var serial = 0
    var command: FindCommand = .focus
}

/// Sub-tabs inside Resource mode of the bottom Workbench Deck.
typealias DeckSubTab = SwitchboardDeckTab

/// Sub-modes inside the New utility tab of the bottom Workbench Deck.
enum CreateSubMode: String, CaseIterable, Identifiable {
    case run = "Run container"
    case pull = "Pull image"
    case build = "Build image"
    var id: String { rawValue }
}

/// One entry in the "Since last visit" Changes timeline.
struct ChangeEvent: Identifiable, Equatable {
    let id: UUID
    let time: Date
    var tone: SBStatusKind
    var isNew: Bool
    let text: String
    let cliCommand: String
    let target: SwitchboardResourceID?
    let jobID: UUID?
    let canRerun: Bool

    init(id: UUID = UUID(), time: Date = Date(), tone: SBStatusKind, isNew: Bool = true,
         text: String, cliCommand: String, target: SwitchboardResourceID? = nil,
         jobID: UUID? = nil, canRerun: Bool = false) {
        self.id = id; self.time = time; self.tone = tone; self.isNew = isNew
        self.text = text; self.cliCommand = cliCommand; self.target = target
        self.jobID = jobID; self.canRerun = canRerun
    }
}

/// Rolling CPU & memory telemetry for running containers in Column 01.
struct ContainerMetricSample: Equatable {
    var cpuPercent: Double?
    var memoryBytes: UInt64
    var history: [Double]

    var compactLabel: String {
        let cpu = cpuPercent.map { "\(Int($0.rounded()))%" } ?? "—"
        let mem = StatsHistory.formatBytesCompact(Double(memoryBytes))
        return "\(cpu) · \(mem)"
    }
}

/// Latest derived network rx/tx rate (bytes/s) for a running container, computed from stats batches 10 s apart.
struct LiveNetworkRate: Equatable {
    var rx: Double?
    var tx: Double?
}

/// One recorded entry in the inline Exec console per resource.
struct ExecHistoryEntry: Identifiable, Equatable {
    let id = UUID()
    let command: String
    let output: String
    let exitCode: Int32
}

/// App appearance preference stored in UserDefaults via `@AppStorage(Preference.appearance)`.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func apply() {
        // Never override the snapshot hook while it forces light/dark captures.
        guard !SnapshotMode.isCapturing else { return }
        NSApp.appearance = nsAppearance
    }
}

/// Preferences shared by Settings, the menu bar extra, and the store.
enum Preference {
    static let appearance = "appearance"
    static let menuBarExtra = "showMenuBarExtra"
    /// The menu bar mark in the app icon's colours (default) or as a monochrome template.
    static let menuBarColourIcon = "menuBarColourIcon"
    /// CPU and memory of all running containers next to the menu bar mark (off by default).
    static let menuBarShowsUsage = "menuBarShowsUsage"
    static let notifications = "notifyWhenInactive"
    static let updateCheck = "checkForUpdates"
    static let collapseClustersAtLaunch = "collapseClustersAtLaunch"
    /// Start a stopped engine once, when Arca opens (on by default).
    static let startEngineAtLaunch = "startEngineAtLaunch"
    /// Set by an Arca update while the engine is stopped: a launch before this date leaves it stopped.
    static let keepEngineStoppedUntil = "keepEngineStoppedUntil"
    static let lastUpdateCheck = "lastUpdateCheck"
    static let latestRelease = "latestRelease"
    /// The Apple Container version Homebrew offered at the last check.
    static let homebrewOffer = "homebrewOffer"
    /// JSON `SourceUpdate`: what `main` had that this build lacks at the last check.
    static let arcaUpdate = "arcaUpdate"
    /// JSON `AppRelease`: the newer Arca release the last check found, for a packaged (DMG or Homebrew) copy.
    static let arcaRelease = "arcaRelease"
    /// Whether a packaged copy is offered release candidates (default: when running one).
    static let appUpdatePrereleases = "arcaUpdatesIncludePrereleases"
    static let lastVisit = "lastVisitDate"
    static let buildFolder = "buildFolder"
    static let recentBuilds = "recentBuilds"
    static let composeRecents = "composeRecents"
    /// Remembered file → the `-p` name its stack ran under, for files whose stack was up under another name than the
    /// file's own, so it keeps that name once it is down.
    static let composeRecentNames = "composeRecentNames"
    static let statsRetention = "statsRetention"
    static let alertsMasterEnabled = "alertsMasterEnabled"
    static let alertsCPUEnabled = "alertsCPUEnabled"
    static let alertsMemoryEnabled = "alertsMemoryEnabled"
    static let alertsRestartLoopEnabled = "alertsRestartLoopEnabled"
    static let alertsNonZeroExitEnabled = "alertsNonZeroExitEnabled"
    static let alertsCPUThreshold = "alertsCPUThreshold"
    static let alertsCPUDuration = "alertsCPUDuration"
    static let alertsMemoryThreshold = "alertsMemoryThreshold"
    static let alertsMemoryDuration = "alertsMemoryDuration"
    static func enabled(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// Settings → Stats history → Sample every (whole seconds, 1 by default).
    static var statsSampleInterval: Int {
        StatsHistory.configuredInterval(UserDefaults.standard.object(forKey: StatsHistory.sampleIntervalKey))
    }
    static var currentStatsRetention: StatsRetention {
        UserDefaults.standard.string(forKey: statsRetention).flatMap(StatsRetention.init(rawValue:)) ?? .sevenDays
    }
    static func currentAlertSettings() -> ResourceAlertSettings {
        let defaults = UserDefaults.standard
        func intOr(_ key: String, fallback: Int) -> Int {
            defaults.object(forKey: key) as? Int ?? fallback
        }
        return ResourceAlertSettings(
            masterEnabled: enabled(alertsMasterEnabled),
            cpuEnabled: enabled(alertsCPUEnabled),
            memoryEnabled: enabled(alertsMemoryEnabled),
            restartLoopEnabled: enabled(alertsRestartLoopEnabled),
            nonZeroExitEnabled: enabled(alertsNonZeroExitEnabled),
            cpuThresholdPercent: intOr(alertsCPUThreshold, fallback: 90),
            cpuDurationSeconds: intOr(alertsCPUDuration, fallback: 300),
            memoryThresholdPercent: intOr(alertsMemoryThreshold, fallback: 90),
            memoryDurationSeconds: intOr(alertsMemoryDuration, fallback: 300)
        )
    }
    static func saveAlertSettings(_ settings: ResourceAlertSettings) {
        let defaults = UserDefaults.standard
        defaults.set(settings.masterEnabled, forKey: alertsMasterEnabled)
        defaults.set(settings.cpuEnabled, forKey: alertsCPUEnabled)
        defaults.set(settings.memoryEnabled, forKey: alertsMemoryEnabled)
        defaults.set(settings.restartLoopEnabled, forKey: alertsRestartLoopEnabled)
        defaults.set(settings.nonZeroExitEnabled, forKey: alertsNonZeroExitEnabled)
        defaults.set(settings.cpuThresholdPercent, forKey: alertsCPUThreshold)
        defaults.set(settings.cpuDurationSeconds, forKey: alertsCPUDuration)
        defaults.set(settings.memoryThresholdPercent, forKey: alertsMemoryThreshold)
        defaults.set(settings.memoryDurationSeconds, forKey: alertsMemoryDuration)
    }
}

/// One user-triggered command (or short sequence of commands) and its output.
@MainActor @Observable final class Job: Identifiable {
    enum Status { case running, succeeded, failed, canceled }
    let id = UUID()
    let title: String
    let subject: String?
    let cliPreview: String
    let started = Date()
    var status = Status.running
    var output = ""
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored private var lineOpen = false
    init(title: String, subject: String?, cliPreview: String = "") {
        self.title = title; self.subject = subject; self.cliPreview = cliPreview
    }
    var isRunning: Bool { status == .running }
    func cancel() { task?.cancel() }
    /// Adds streamed output, keeping about the last megabyte of a long build.
    func append(_ chunk: TerminalText.Chunk) {
        output = TerminalText.tail(TerminalText.joined(output, chunk, lineOpen: &lineOpen), limit: 2_000_000, keep: 1_000_000)
    }
    func note(_ line: String) { lineOpen = false; output += (output.isEmpty || output.hasSuffix("\n") ? "" : "\n") + line + "\n" }
}

/// Thread-safe snapshot of `RuntimeConfig` read by off-main-actor `FallbackStatsSource` when falling back to CLI.
private final class StatsConfigBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _config: RuntimeConfig

    init(config: RuntimeConfig) {
        self._config = config
    }

    var config: RuntimeConfig {
        lock.lock(); defer { lock.unlock() }
        return _config
    }

    func update(config: RuntimeConfig) {
        lock.lock(); _config = config; lock.unlock()
    }
}

/// Slow-tier resources polled every 45 s plus on-demand when opened or touched by a job.
struct SlowRefreshScope: OptionSet {
    let rawValue: Int
    static let df       = SlowRefreshScope(rawValue: 1 << 0) // system df
    static let host     = SlowRefreshScope(rawValue: 1 << 1) // system status, registries, DNS, properties, builder
    static let machines = SlowRefreshScope(rawValue: 1 << 2) // machine list
    static let clusterNodes = SlowRefreshScope(rawValue: 1 << 3) // cluster list --nodes (per-node CPU and memory)
    static let parts: [SlowRefreshScope] = [.df, .host, .machines, .clusterNodes]
    static let all: SlowRefreshScope = [.df, .host, .machines, .clusterNodes]
}

@MainActor @Observable final class Store {
    var config: RuntimeConfig
    private(set) var engine = EngineState.checking
    private(set) var initialRefreshCompleted = false

    // MARK: Live Apple Container 1.8.0 Runtime State
    private(set) var containers: [ContainerRow] = []
    private(set) var images: [ImageRow] = []
    private(set) var networks: [NetworkRecord] = []
    private(set) var volumes: [VolumeRecord] = []
    private(set) var clusters: [ClusterRecord] = []
    private(set) var clusterNodeSpecs: [String: String] = [:]
    private(set) var machines: [MachineRecord] = []
    private(set) var builderStatus: BuilderStatus?
    private(set) var registries: [RegistryRecord] = []
    private(set) var dnsDomains: [DNSDomainRecord] = []
    private(set) var dnsDefaults = ContainerDNSDefaults()
    /// `[build] debug` as the running engine read it: every builder starts with debug endpoints.
    private(set) var builderDebugDefault = false
    /// `[container] cpus`/`memory` the running engine uses (`system property list`); nil fields while unknown.
    private(set) var containerResourceDefaults = ContainerResourceDefaults.Values()
    private(set) var systemStatus: SystemStatusInfo?
    private(set) var diskUsage: SystemDiskUsage?
    /// Bytes "Remove all unused images" frees, from the images service (`XPCImageReclaimReader`); nil uses `system df`'s figure.
    private(set) var imagesFreedByCleanup: Int64?
    private(set) var bundleSizes: [String: Int64] = [:]
    /// Linux machine folders under `<appRoot>/machines` (their disks), by machine name.
    private(set) var machineSizes: [String: Int64] = [:]
    private(set) var hostDisk: HostDiskCapacity?
    private(set) var liveMetrics: [String: ContainerMetricSample] = [:]
    private(set) var liveNetworkRates: [String: LiveNetworkRate] = [:]
    private(set) var activeAlerts: [ResourceAlert] = []
    var alertSettings: ResourceAlertSettings = Preference.currentAlertSettings()
    private(set) var statsHistoryRevision = 0
    var statsRetention: StatsRetention = Preference.currentStatsRetention
    /// Snapshot-hook-only overrides for deterministic Stats/Network captures (inert outside sample mode).
    var snapshotStatsRange: StatsTimeRange? = nil
    var snapshotStatsHoverFraction: Double? = nil
    var snapshotNetworkRange: StatsTimeRange? = nil

    private(set) var imageError: String?
    private(set) var imageWarning: String?
    private(set) var containerError: String?

    private(set) var installedVersion: String?
    var unsupportedVersion: String? { installedVersion.flatMap { ReleaseVersion.isSupported($0) ? nil : $0 } }
    var latestRelease: InstallerPackage? = UserDefaults.standard.data(forKey: Preference.latestRelease)
        .flatMap { try? JSONDecoder().decode(InstallerPackage.self, from: $0) }

    // MARK: Updates (`AppUpdates.swift`)
    /// Mirrors `Preference.updateCheck`, so the update dot follows the switch at once.
    var updateCheckEnabled = Preference.enabled(Preference.updateCheck)
    var homebrewOffer: String? = UserDefaults.standard.string(forKey: Preference.homebrewOffer)
    /// The commit this copy was built from; nil for a build that doesn't say.
    var arcaBuild = SourceBuild { Bundle.main.object(forInfoDictionaryKey: $0) }
    var arcaUpdate: SourceUpdate? = UserDefaults.standard.data(forKey: Preference.arcaUpdate)
        .flatMap { try? JSONDecoder().decode(SourceUpdate.self, from: $0) }
    /// For a packaged copy (`AppInfo.isPackaged`): the newer release the last check of GitHub's releases found.
    var arcaRelease: AppRelease? = UserDefaults.standard.data(forKey: Preference.arcaRelease)
        .flatMap { try? JSONDecoder().decode(AppRelease.self, from: $0) }
    /// Why Arca can't update the folder it was built in; nil when it can.
    var arcaUpdateProblem: String?
    var checkingUpdates = false
    /// What went wrong at the last check, for the Updates sheet.
    var engineCheckError: String?
    /// Homebrew installed this Apple Container and didn't say which version it offers.
    var homebrewSilent = false
    var arcaCheckError: String?
    /// The last check that got every answer.
    var lastUpdateCheck = UserDefaults.standard.object(forKey: Preference.lastUpdateCheck) as? Date ?? .distantPast
    @ObservationIgnored var lastUpdateAttempt = Date.distantPast
    /// `[build] image` as the running engine reads it: the BuildKit image new builders get.
    var configuredBuilderImage: String?

    // MARK: Jobs, Changes & Notifications
    private(set) var jobs: [Job] = []
    private(set) var changeCount = 0
    private(set) var changes: [ChangeEvent] = []
    private(set) var lastVisitDate: Date = UserDefaults.standard.object(forKey: Preference.lastVisit) as? Date ?? Date()
    var toastMessage: String?

    // MARK: Switchboard Layout & Navigation State
    private(set) var columnLayout = SwitchboardColumnLayout(
        // Ignore the launch preference while any snapshot hook runs so live and sample captures stay deterministic.
        clustersCollapsed: SnapshotMode.outputDirectory == nil && UserDefaults.standard.bool(forKey: Preference.collapseClustersAtLaunch)
    )
    var containersCollapsed: Bool { columnLayout.containersCollapsed }
    var storageCollapsed: Bool { columnLayout.storageCollapsed }
    var clustersCollapsed: Bool { columnLayout.clustersCollapsed }
    var containerFilter: ContainerFilter = .all
    var foldedNetworks: Set<String> = []
    var volumesFolded = false
    var imagesFolded = false
    var unusedImagesExpanded = false

    var activeTarget: SwitchboardResourceID = .engine {
        didSet { syncDerivedFlags() }
    }
    var pinnedTabs: [SwitchboardResourceID] = [.engine]
    /// The last successful read of each resource list (nil while unknown or the engine is stopped).
    /// Deck tabs and traces of resources that are gone from it close by themselves; see `observeInventory`.
    @ObservationIgnored private var knownInventory = SwitchboardInventory()
    @ObservationIgnored private var deckTabTracker = SwitchboardDeckTabTracker()
    var traceActive = false {
        didSet { syncDerivedFlags() }
    }
    var tracedTarget: SwitchboardResourceID? {
        didSet { syncDerivedFlags() }
    }

    var deckMode: DeckMode = .resource {
        didSet { syncDerivedFlags() }
    }
    var deckHeight: DeckHeight = .std {
        didSet { syncDerivedFlags() }
    }
    /// Narrow observable flags updated only when their boolean/host value actually flips,
    /// preventing selection/trace target changes from invalidating RootView, toolbar items, or deck dividers.
    private(set) var isTraceVisible = false
    private(set) var highlightedHostTarget: SwitchboardResourceID? = nil
    private(set) var isChangesDeckActive = false
    private(set) var isDiskDeckActive = false
    private(set) var isCreateDeckActive = false
    var deckSubTab: DeckSubTab = .logsExec
    /// Last sub-tab explicitly chosen by the user; kept across targets that do not support it.
    var preferredDeckSubTab: DeckSubTab? = nil
    /// Last Stats range explicitly chosen by the user; kept across targets and temporary fallbacks.
    var preferredStatsRange: StatsTimeRange? = nil
    /// The resource whose Logs + Exec sub-tab shows command output in place of its logs.
    /// Kept here, not in the view, so a Logs button can bring the logs back for the same target.
    var deckExecOutputTarget: SwitchboardResourceID?
    var createSubMode: CreateSubMode = .run

    // Inline Deck Create drafts (kept in Store so + Run on a network or Run on an image prefills smoothly)
    var runDraftImage = ""
    var runDraftName = ""
    var runDraftHostPort = ""
    var runDraftContainerPort = ""
    var runContainerPortFocusRequest = 0
    var pendingContainerPortFocus = false
    var runDraftNetwork = "default"
    var runDraftVolume = ""
    var runDraftCPUs = "2"
    var runDraftMemory = "512m"
    var runDraftEnv = ""
    var pullDraftRef = ""
    /// New → Build: the project folder relative paths resolve in, and the command as the user types it.
    var buildDraftFolder = UserDefaults.standard.string(forKey: Preference.buildFolder) ?? "" {
        didSet { UserDefaults.standard.set(buildDraftFolder, forKey: Preference.buildFolder) }
    }
    var buildDraftCommand = ""
    /// Builds that ran, newest first, for `rebuild` in ⌘K and the Build panel's Recent menu.
    private(set) var recentBuilds: [RecentBuild] = UserDefaults.standard.data(forKey: Preference.recentBuilds)
        .flatMap { try? JSONDecoder().decode([RecentBuild].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(recentBuilds), forKey: Preference.recentBuilds) }
    }

    // Per-resource inline Exec console history (kept across tab switches)
    private(set) var execHistory: [SwitchboardResourceID: [ExecHistoryEntry]] = [:]

    // Header command bar & Host Fabric popover
    var commandQuery = ""
    var commandStartersOpen = false
    var commandDropdownDismissed = false
    var commandSelectedIndex: Int? = nil
    var commandFocusRequest = 0
    /// Bumped by ⌘F / ⌘G / ⇧⌘G for the Deck pane on screen (Inspect search, log filter); see `find(_:)`.
    var findRequest = FindRequest()
    /// The Inspect JSON search text. Kept here, not in the pane, so it survives switching resources and sub-tabs
    /// and the same key can be compared resource after resource.
    var inspectQuery = ""
    var hostPopoverOpen = false {
        didSet {
            if hostPopoverOpen && !oldValue {
                legendPopoverOpen = false
                settingsOpen = false
                refreshSlowOnDemand(.host)
            }
        }
    }
    var legendPopoverOpen = false {
        didSet {
            if legendPopoverOpen && !oldValue {
                hostPopoverOpen = false
                commandStartersOpen = false
                settingsOpen = false
            }
        }
    }
    /// Settings shows as a floating panel inside the main window (`SettingsOverlayLayer` in `RootView`); a click on
    /// the dimmed backdrop or the toolbar, Esc, or its close button closes it. See `openSettings()`.
    private(set) var settingsOpen = false

    /// Shows Settings in the main window (opening the window first if it is closed), closing the toolbar popovers
    /// and the ⌘K list so only one floating surface is up.
    func openSettings() {
        showMainWindow()
        // Keys must not keep going to a field under the backdrop (the toolbar search, the Deck's Exec line).
        mainWindow?.makeFirstResponder(nil)
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandStartersOpen = false
        commandSelectedIndex = nil
        settingsOpen = true
    }

    func closeSettings() {
        settingsOpen = false
    }

    // Modals & Confirmations
    var sheet: SheetRoute?
    var confirmation: ConfirmationRequest?

    // Topology behind the Agent Context JSON export
    private(set) var topology: TopologyGraph = TopologyGraph.build(containers: [])

    // Compose stacks (`arca up` projects): the files read for them, remembered files and Arca's own health probes.
    // Set from `StoreCompose.swift`.
    var composeFiles: [String: ComposeFileRead] = [:]
    var composeRecents: [String] = UserDefaults.standard.stringArray(forKey: Preference.composeRecents) ?? []
    var composeHealth: [String: ComposeHealth] = [:]
    /// The text of every `env_file` the read compose files name (read with them, off main), for the Up plan's config hash.
    var composeEnvTexts: [String: String] = [:]
    var foldedStacks: Set<String> = []
    @ObservationIgnored var composeRecentNames: [String: String] =
        (UserDefaults.standard.dictionary(forKey: Preference.composeRecentNames) as? [String: String]) ?? [:]
    @ObservationIgnored var composeFileStamps: [String: ComposeFileStamp] = [:]
    @ObservationIgnored var composeFilesReading = false
    @ObservationIgnored var composeProbes: [String: ComposeProbeState] = [:]
    @ObservationIgnored var composeStacksMemo = ValueMemo<ComposeStacksKey, [ComposeStack]>()
    @ObservationIgnored var composePlansMemo = ValueMemo<ComposePlansKey, [String: ComposeStackPlan]>()

    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var statsPollTask: Task<Void, Never>?
    /// `arca stats --record`: containers sampled faster than the sampling interval into the history, until each recording ends.
    private(set) var statsRecordings: [StatsRecording] = []
    @ObservationIgnored private var statsRecordTask: Task<Void, Never>?
    @ObservationIgnored private var recordLastSampled: [String: Date] = [:]
    @ObservationIgnored private var recordRevisionBumped = Date.distantPast
    /// When the 1 s stats loop last ran the 10 s work (sparklines, rates, events, alerts) and last told charts to re-read.
    @ObservationIgnored private var lastDerivedStats: Date?
    @ObservationIgnored private var lastHistoryRevisionBump = Date.distantPast
    @ObservationIgnored private var derivedCPUWindow = StatsCPUWindow()
    @ObservationIgnored private var lastBackgroundRead = Date.distantPast
    @ObservationIgnored private var lastSlowRefresh = Date.distantPast
    @ObservationIgnored private var lastBundleScan = Date.distantPast
    @ObservationIgnored private var lastBundleScanChangeCount = -1
    @ObservationIgnored private var lastBundleScanContainerDF: SystemDiskUsage.Category?
    @ObservationIgnored private var pendingSlowScope: SlowRefreshScope = []
    @ObservationIgnored private var pendingIncludeSlowDue = false
    @ObservationIgnored private var pendingFullRefresh = false
    @ObservationIgnored private var skippedAuxiliaryInBackground = false
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var seededInitialSelection = false
    /// Until the first engine read of this launch; an engine that stops later is never started on its own.
    @ObservationIgnored private var isFirstEngineRead = true
    @ObservationIgnored var versionPath = ""
    /// The Switchboard window (set by `RootView`); Find only acts while it or one of its sheets is key.
    @ObservationIgnored weak var mainWindow: NSWindow?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var toastToken = 0
    @ObservationIgnored private let statsDatabase: StatsDatabase?
    @ObservationIgnored private let statsConfigBox: StatsConfigBox
    @ObservationIgnored private let xpcStatsSource: XPCStatsSource?
    @ObservationIgnored private let fallbackStatsSource: FallbackStatsSource?
    @ObservationIgnored private let statsSource: any StatsSource
    /// Held only while background menu-bar stats recording is active so App Nap does not coalesce the 1 s timer past the 1H gap threshold.
    @ObservationIgnored private var backgroundStatsActivity: NSObjectProtocol?
    @ObservationIgnored private var prevNetCounters: [String: (timestamp: Date, rx: UInt64?, tx: UInt64?)] = [:]
    @ObservationIgnored private var eventDetector = ResourceEventDetector()
    @ObservationIgnored private var alertEngine = ResourceAlertEngine()
    @ObservationIgnored private var xpcExitWaiter: XPCExitWaiter?
    /// The running engine's data folder, where `xpcExitWaiter` finds the boot logs. Kept apart from `systemStatus`,
    /// which background polling doesn't read, so stops are told from failures there too.
    @ObservationIgnored private var bootLogRoot = ""
    @ObservationIgnored private var notificationRouter: AlertNotificationRouter?
    @ObservationIgnored var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored var onCloseMenuBarPanel: (@MainActor () -> Void)?
    /// Set once the user chose to stop everything and quit, until Arca exits or the engine fails to stop.
    @ObservationIgnored var stoppingToQuit = false
    /// Set while the quit question is being prepared or its alert is up.
    @ObservationIgnored var askingToQuit = false

    // Memoization caches for derived Switchboard state (all inputs are read before lookup so Observation tracks them).
    @ObservationIgnored private var volumeSummariesMemo = ValueMemo<VolumeSummariesKey, [SwitchboardVolumeSummary]>()
    @ObservationIgnored private var imageCatalogMemo = ValueMemo<ImageCatalogKey, SwitchboardImageCatalog>()
    @ObservationIgnored private var activeFaultsMemo = ValueMemo<ActiveFaultsKey, [SwitchboardFault]>()
    @ObservationIgnored private var traceGraphKey: TraceGraphKey?
    @ObservationIgnored private var tracesByOrigin: [SwitchboardResourceID: SwitchboardTrace.Result] = [:]
    @ObservationIgnored private var relatedStorageGraphKey: RelatedStorageGraphKey?
    @ObservationIgnored private var relatedStorageByTarget: [SwitchboardResourceID: Set<SwitchboardResourceID>] = [:]
    @ObservationIgnored private var parsedCommandMemo = ValueMemo<ParsedCommandKey, SwitchboardCommandParser.Parsed?>()
    @ObservationIgnored private var diskOverviewCoreMemo = ValueMemo<DiskOverviewCoreKey, DiskOverview>()
    @ObservationIgnored private var effectiveNetworksMemo = ValueMemo<EffectiveNetworksKey, [NetworkRecord]>()
    @ObservationIgnored private var containersByNetworkMemo = ValueMemo<ContainersByNetworkKey, [String: [ContainerRow]]>()
    @ObservationIgnored private var visualContextMemo = ValueMemo<VisualContextKey, SwitchboardVisualContext>()
    @ObservationIgnored private var imagesByCanonicalMemo = ValueMemo<[ImageRow], [String: ImageRow]>()
    @ObservationIgnored private var containerImageMetaMemo = ValueMemo<ContainerImageMetaKey, [String: ContainerImageMeta]>()
    @ObservationIgnored private var networkTrafficCacheRevision = -1
    @ObservationIgnored private var networkTrafficCache: [NetworkTrafficCacheKey: NetworkTrafficSummary] = [:]

    private struct VolumeSummariesKey: Equatable {
        let volumes: [VolumeRecord]
        let containers: [ContainerRow]
    }
    private struct ImageCatalogKey: Equatable {
        let images: [ImageRow]
        let containers: [ContainerRow]
        let clusters: [ClusterRecord]
        let builder: BuilderStatus?
    }
    private struct ActiveFaultsKey: Equatable {
        let engine: EngineState
        let unsupportedVersion: String?
        let containers: [ContainerRow]
        let clusters: [ClusterRecord]
        let containerError: String?
        let imageError: String?
        let unhealthy: Set<String>
    }
    private struct ContainersByNetworkKey: Equatable {
        let containers: [ContainerRow]
        let unhealthy: Set<String>
    }
    private struct TraceGraphKey: Equatable {
        let containers: [ContainerRow]
        let networks: [NetworkRecord]
        let volumes: [VolumeRecord]
        let images: [ImageRow]
        let clusters: [ClusterRecord]
        let machines: [MachineRecord]
        let builder: BuilderStatus?
        let dnsDomains: [DNSDomainRecord]
        let registries: [RegistryRecord]
    }
    private struct RelatedStorageGraphKey: Equatable {
        let containers: [ContainerRow]
        let images: [ImageRow]
    }
    private struct ParsedCommandKey: Equatable {
        let query: String
        let context: SwitchboardCommandParser.Context
    }
    private struct DiskOverviewCoreKey: Equatable {
        let diskUsage: SystemDiskUsage?
        let containers: [ContainerRow]
        let volumes: [VolumeRecord]
        let images: [ImageRow]
        let clusters: [ClusterRecord]
        let machines: [MachineRecord]
        let builder: BuilderStatus?
        let bundleSizes: [String: Int64]
        let machineSizes: [String: Int64]
        let imagesFreedByCleanup: Int64?
    }
    private struct EffectiveNetworksKey: Equatable {
        let engineRunning: Bool
        let networks: [NetworkRecord]
        let containers: [ContainerRow]
    }
    private struct VisualContextKey: Equatable {
        let focusedTarget: SwitchboardResourceID?
        let trace: SwitchboardTrace.Result?
        let relatedStorage: Set<SwitchboardResourceID>
        let commandQuery: String
        let hasParsedCommand: Bool
    }
    private struct ContainerImageMetaKey: Equatable {
        let containers: [ContainerRow]
        let images: [ImageRow]
    }
    struct ContainerImageMeta: Equatable {
        let shortName: String
        let matchingReference: String?
    }
    private struct NetworkTrafficCacheKey: Hashable {
        let networkName: String
        let range: StatsTimeRange
        let revision: Int
        let memberIDs: [String]
        let sampleMode: Bool
    }

    private static let hhmmFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    private func syncDerivedFlags() {
        let traceVis = traceActive && tracedTarget != nil
        if isTraceVisible != traceVis { isTraceVisible = traceVis }

        let hostTarget: SwitchboardResourceID? = (deckMode == .resource && traceActive && activeTarget.isHostResource) ? activeTarget : nil
        if highlightedHostTarget != hostTarget { highlightedHostTarget = hostTarget }

        let changesActive = deckMode == .changes && deckHeight != .min
        if isChangesDeckActive != changesActive { isChangesDeckActive = changesActive }

        let diskActive = deckMode == .disk
        if isDiskDeckActive != diskActive { isDiskDeckActive = diskActive }

        let createActive = deckMode == .create && deckHeight != .min
        if isCreateDeckActive != createActive { isCreateDeckActive = createActive }
    }

    private static let statsLogger = Logger(subsystem: LegacyMigration.bundleIdentifier, category: "stats")

    init(statsSource customSource: (any StatsSource)? = nil) {
        let initialConfig = UserDefaults.standard.data(forKey: "runtime").flatMap { try? JSONDecoder().decode(RuntimeConfig.self, from: $0) } ?? RuntimeConfig()
        config = initialConfig
        let configBox = StatsConfigBox(config: initialConfig)
        statsConfigBox = configBox

        if let customSource {
            xpcStatsSource = nil
            fallbackStatsSource = nil
            statsSource = customSource
        } else if SnapshotMode.isSampleMode {
            xpcStatsSource = nil
            fallbackStatsSource = nil
            statsSource = CLIStatsSource(config: initialConfig)
        } else {
            let xpc = XPCStatsSource()
            let logger = Self.statsLogger
            let wrapped = FallbackStatsSource(
                primary: xpc,
                fallback: { CLIStatsSource(config: configBox.config) },
                onPrimaryReset: { xpc.reset() },
                onFallback: { message in
                    logger.notice("\(message, privacy: .public)")
                }
            )
            xpcStatsSource = xpc
            fallbackStatsSource = wrapped
            statsSource = wrapped
        }

        // `ARCA_STATS_DB` points the history at another file (the perf harness uses a copy, never the user's).
        let statsDBPath = ProcessInfo.processInfo.environment["ARCA_STATS_DB"] ?? ""
        statsDatabase = SnapshotMode.isSampleMode ? nil
            : StatsDatabase(url: statsDBPath.isEmpty ? StatsDatabase.defaultURL() : URL(fileURLWithPath: statsDBPath))
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pollTask?.cancel()
                self.statsPollTask?.cancel()
                self.statsRecordTask?.cancel()
                self.jobs.forEach { $0.cancel() }
                self.endBackgroundStatsActivity()
                self.xpcExitWaiter?.invalidate()
                self.xpcStatsSource?.invalidate()
                self.statsDatabase?.flushSynchronouslyForTermination(retention: self.statsRetention)
            }
        })
        observers.append(center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                self.lastVisitDate = now
                UserDefaults.standard.set(now, forKey: Preference.lastVisit)
                self.updateBackgroundStatsActivity(isActive: false)
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateBackgroundStatsActivity(isActive: true)
            }
        })
        if SnapshotMode.isSampleMode {
            applySnapshotSample(SnapshotSampleData.makePayload())
        } else {
            let router = AlertNotificationRouter(
                onOpenContainerStats: { [weak self] containerID in
                    Task { @MainActor [weak self] in self?.openContainerStatsFromNotification(containerID: containerID) }
                },
                onOpenArca: { [weak self] in
                    Task { @MainActor [weak self] in self?.showMainWindow() }
                }
            )
            if !PerfMode.isEnabled { router.installIfBundled() }
            notificationRouter = router

            #if canImport(XPC)
            xpcExitWaiter = XPCExitWaiter { [weak self] result in
                Task { @MainActor [weak self] in
                    await self?.handleXPCExit(result)
                }
            }
            #endif

            pollTask = Task { [weak self] in await self?.poll() }
            statsPollTask = Task { [weak self] in await self?.statsPollLoop() }
            // `arca stats --record` changes the recordings in these defaults and posts this notification (delivered even
            // while Arca is inactive); the answer goes back through the defaults.
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(StatsRecordings.notification), object: nil, queue: .main) { [weak self] note in
                let token = note.object as? String
                MainActor.assumeIsolated { self?.reloadStatsRecordings(ackToken: token) }
            })
            if !PerfMode.isEnabled { reloadStatsRecordings(ackToken: nil) }
        }
    }

    func applySnapshotSample(_ sample: SnapshotSamplePayload) {
        guard SnapshotMode.isSampleMode else { return }
        engine = .running
        installedVersion = sample.installedVersion
        // Not what this Mac's own checks found.
        latestRelease = nil; homebrewOffer = nil; arcaUpdate = nil; arcaRelease = nil; arcaBuild = nil; configuredBuilderImage = nil
        systemStatus = sample.systemStatus
        containers = sample.containers
        images = sample.images
        networks = sample.networks
        volumes = sample.volumes
        clusters = sample.clusters
        clusterNodeSpecs = sample.clusterNodeSpecs
        machines = sample.machines
        builderStatus = sample.builderStatus
        registries = sample.registries
        dnsDomains = sample.dnsDomains
        diskUsage = sample.diskUsage
        bundleSizes = sample.bundleSizes
        machineSizes = sample.machineSizes
        hostDisk = sample.hostDisk
        liveMetrics = sample.liveMetrics
        liveNetworkRates = sample.liveNetworkRates
        activeAlerts = sample.activeAlerts
        changes = sample.changes
        pinnedTabs = sample.pinnedTabs
        activeTarget = sample.activeTarget
        composeFiles = sample.composeFiles
        composeRecents = sample.composeRecents
        composeHealth = sample.composeHealth
        columnLayout = SwitchboardColumnLayout()
        traceActive = false
        tracedTarget = nil
        deckMode = .resource
        deckSubTab = .logsExec
        preferredDeckSubTab = nil
        preferredStatsRange = nil
        deckHeight = .std
        topology = TopologyGraph.build(containers: containers)
        seededInitialSelection = true
        initialRefreshCompleted = true
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: "runtime")
    }

    func applySettings(_ edited: RuntimeConfig) {
        guard edited != config else { return }
        config = edited; save()
        statsConfigBox.update(config: edited)
        fallbackStatsSource?.reset()
        Task { await refresh() }
    }

    // MARK: Computed Switchboard Derivations

    var volumeSummaries: [SwitchboardVolumeSummary] {
        let key = VolumeSummariesKey(volumes: volumes, containers: containers)
        return volumeSummariesMemo.get(for: key) {
            SwitchboardVolumeSummary.build(volumes: key.volumes, containers: key.containers)
        }
    }

    var imageCatalog: SwitchboardImageCatalog {
        let key = ImageCatalogKey(images: images, containers: containers, clusters: clusters, builder: builderStatus)
        return imageCatalogMemo.get(for: key) {
            SwitchboardImageCatalog.build(
                images: key.images,
                containers: key.containers,
                clusters: key.clusters,
                builder: key.builder
            )
        }
    }

    var activeFaults: [SwitchboardFault] {
        let key = ActiveFaultsKey(
            engine: engine,
            unsupportedVersion: unsupportedVersion,
            containers: containers,
            clusters: clusters,
            containerError: containerError,
            imageError: imageError,
            unhealthy: unhealthyContainerIDs
        )
        return activeFaultsMemo.get(for: key) {
            let stopReason: String? = if case .stopped(let msg) = key.engine { msg } else { nil }
            return SwitchboardFault.detect(
                engineRunning: key.engine.isRunning,
                engineInstalled: key.engine.isInstalled || key.engine == .checking,
                engineStopReason: stopReason,
                unsupportedVersion: key.unsupportedVersion,
                containers: key.containers,
                clusters: key.clusters,
                containerError: key.containerError,
                imageError: key.imageError,
                unhealthyContainerIDs: key.unhealthy
            )
        }
    }

    /// Containers whose compose healthcheck currently fails.
    var unhealthyContainerIDs: Set<String> {
        Set(composeHealth.lazy.filter { $0.value == .unhealthy }.map(\.key))
    }

    /// Why a container needs attention (faulted state, or running but unhealthy), or nil.
    func containerIssueText(_ row: ContainerRow) -> String? {
        SwitchboardFault.containerIssueText(state: row.state, running: row.running, unhealthy: composeHealth[row.id] == .unhealthy)
    }

    /// Column 01's All / Up / Issues / Ports filter, shared by stack and network groups.
    func containerMatches(_ row: ContainerRow, filter: ContainerFilter) -> Bool {
        switch filter {
        case .all: true
        case .up: row.running
        case .issues: containerIssueText(row) != nil
        case .ports: !row.portMappings.isEmpty
        }
    }

    func trace(for origin: SwitchboardResourceID) -> SwitchboardTrace.Result {
        let graphKey = TraceGraphKey(
            containers: containers,
            networks: networks,
            volumes: volumes,
            images: images,
            clusters: clusters,
            machines: machines,
            builder: builderStatus,
            dnsDomains: dnsDomains,
            registries: registries
        )
        if traceGraphKey != graphKey {
            traceGraphKey = graphKey
            tracesByOrigin.removeAll(keepingCapacity: true)
        }
        if let cached = tracesByOrigin[origin] {
            return cached
        }
        let result = SwitchboardTrace.compute(
            origin: origin,
            containers: graphKey.containers,
            networks: graphKey.networks,
            volumes: graphKey.volumes,
            images: graphKey.images,
            clusters: graphKey.clusters,
            machines: graphKey.machines,
            builder: graphKey.builder,
            dnsDomains: graphKey.dnsDomains,
            registries: graphKey.registries
        )
        if tracesByOrigin.count >= 64 {
            tracesByOrigin.removeAll(keepingCapacity: true)
        }
        tracesByOrigin[origin] = result
        return result
    }

    var activeTrace: SwitchboardTrace.Result? {
        guard traceActive, let origin = tracedTarget else { return nil }
        return trace(for: origin)
    }

    /// Volumes & Images (Column 02) resources related to the currently selected container (used for soft selection tint).
    var relatedSelectedStorage: Set<SwitchboardResourceID> {
        guard deckMode == .resource else { return [] }
        let target = activeTarget
        guard case .container = target else { return [] }
        let graphKey = RelatedStorageGraphKey(containers: containers, images: images)
        if relatedStorageGraphKey != graphKey {
            relatedStorageGraphKey = graphKey
            relatedStorageByTarget.removeAll(keepingCapacity: true)
        }
        if let cached = relatedStorageByTarget[target] {
            return cached
        }
        let related = SwitchboardTrace.relatedStorageIDs(for: target, containers: graphKey.containers, images: graphKey.images)
        if relatedStorageByTarget.count >= 64 {
            relatedStorageByTarget.removeAll(keepingCapacity: true)
        }
        relatedStorageByTarget[target] = related
        return related
    }

    var commandContext: SwitchboardCommandParser.Context {
        SwitchboardCommandParser.Context(containers: containers, clusters: clusters, machines: machines,
                                         buildFolder: buildDraftFolder, recentBuilds: recentBuilds,
                                         pullPlatform: PullPolicy.appPlatform(defaults: CLIDefaults.load(), environment: ProcessInfo.processInfo.environment))
    }

    var parsedCommand: SwitchboardCommandParser.Parsed? {
        let query = commandQuery
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let key = ParsedCommandKey(query: query, context: commandContext)
        return parsedCommandMemo.get(for: key) {
            SwitchboardCommandParser.parse(key.query, context: key.context)
        }
    }

    var visualContext: SwitchboardVisualContext {
        let focusedTarget: SwitchboardResourceID? = deckMode == .resource ? activeTarget : nil
        let trace = activeTrace
        let related = relatedSelectedStorage
        let query = commandQuery
        let hasParsed = parsedCommand != nil
        let key = VisualContextKey(
            focusedTarget: focusedTarget,
            trace: trace,
            relatedStorage: related,
            commandQuery: query,
            hasParsedCommand: hasParsed
        )
        return visualContextMemo.get(for: key) {
            SwitchboardVisualContext(
                focusedTarget: key.focusedTarget,
                trace: key.trace,
                relatedStorage: key.relatedStorage,
                commandQuery: key.commandQuery,
                hasParsedCommand: key.hasParsedCommand
            )
        }
    }

    var unseenChangeCount: Int {
        changes.filter(\.isNew).count
    }

    var lastVisitTimeLabel: String {
        Self.hhmmFormatter.string(from: lastVisitDate)
    }

    /// Category breakdown and reclaimable totals without `hostDisk`, so host volume free-space churn
    /// during background scans never invalidates the Deck's Disk button, `VolumesImagesColumn`, or `DiskOverview.build`.
    var diskOverviewCore: DiskOverview {
        let key = DiskOverviewCoreKey(
            diskUsage: diskUsage,
            containers: containers,
            volumes: volumes,
            images: images,
            clusters: clusters,
            machines: machines,
            builder: builderStatus,
            bundleSizes: bundleSizes,
            machineSizes: machineSizes,
            imagesFreedByCleanup: imagesFreedByCleanup
        )
        return diskOverviewCoreMemo.get(for: key) {
            DiskOverview.build(
                diskUsage: key.diskUsage,
                containers: key.containers,
                volumes: key.volumes,
                images: key.images,
                clusters: key.clusters,
                machines: key.machines,
                builder: key.builder,
                bundleSizes: key.bundleSizes,
                machineSizes: key.machineSizes,
                hostDisk: nil,
                imagesFreedByCleanup: key.imagesFreedByCleanup
            )
        }
    }

    var diskOverview: DiskOverview {
        var overview = diskOverviewCore
        overview.hostDisk = hostDisk
        return overview
    }

    var totalReclaimableBytes: Int64 {
        diskOverviewCore.reclaimableBytes
    }

    func formattedReclaimableBytes() -> String {
        SystemDiskUsage.formatCompact(totalReclaimableBytes)
    }

    var totalClusterNodes: Int { clusters.reduce(0) { $0 + $1.nodes.count } }
    var runningClusterNodes: Int { clusters.reduce(0) { $0 + $1.runningNodes } }
    /// The user's own containers. The builder isn't one: `container build` starts it, and it has its own line.
    var userContainers: [ContainerRow] { containers.filter { !$0.isBuilder } }
    var builderContainer: ContainerRow? { containers.first(where: \.isBuilder) }
    var runningContainersCount: Int { containers.count { $0.running && !$0.isBuilder } }
    var runningMachinesCount: Int { machines.filter(\.running).count }

    /// All network groups in Column 01: configured networks plus any network referenced by containers.
    var effectiveNetworks: [NetworkRecord] {
        let running = engine.isRunning
        guard running else { return [] }
        let key = EffectiveNetworksKey(engineRunning: running, networks: networks, containers: containers)
        return effectiveNetworksMemo.get(for: key) {
            var result = key.networks
            var seen = Set(result.map(\.name))
            if !seen.contains("default") {
                result.insert(NetworkRecord(name: "default", subnet: "", isBuiltin: true), at: 0)
                seen.insert("default")
            }
            for ctr in key.containers {
                for n in ctr.details?.networks ?? [] where !n.name.isEmpty && !seen.contains(n.name) {
                    result.append(NetworkRecord(name: n.name, subnet: "", isBuiltin: false))
                    seen.insert(n.name)
                }
            }
            return result.sorted { lhs, rhs in
                if lhs.name == "default" { return true }
                if rhs.name == "default" { return false }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    /// IPv4 addresses leased on a network right now (running members plus running cluster nodes in its subnet).
    func ipv4Leases(on network: NetworkRecord) -> Int {
        network.ipv4LeaseCount(containers: containers, clusters: clusters)
    }

    /// Live combined in/out throughput (bytes/s) summed across running members of `networkName`.
    func networkLiveRate(for networkName: String) -> (rx: Double, tx: Double) {
        var rxTotal = 0.0
        var txTotal = 0.0
        for ctr in containers(on: networkName) where ctr.running {
            guard let rate = liveNetworkRates[ctr.id] else { continue }
            if let r = rate.rx, r.isFinite, r > 0 { rxTotal += r }
            if let t = rate.tx, t.isFinite, t > 0 { txTotal += t }
        }
        return (rxTotal, txTotal)
    }

    private var containersByNetwork: [String: [ContainerRow]] {
        let key = ContainersByNetworkKey(containers: containers, unhealthy: unhealthyContainerIDs)
        return containersByNetworkMemo.get(for: key) {
            let current = key.containers
            // Failed and unhealthy containers first, as in the Issues filter and the menu bar.
            let issues = Set(current.lazy.filter { SwitchboardFault.containerIssueText(state: $0.state, running: $0.running, unhealthy: key.unhealthy.contains($0.id)) != nil }.map(\.id))
            var grouped: [String: [ContainerRow]] = [:]
            for ctr in current {
                let nets = ctr.details?.networks.map(\.name) ?? []
                if nets.isEmpty {
                    grouped["default", default: []].append(ctr)
                } else {
                    var seen = Set<String>()
                    for name in nets where seen.insert(name).inserted {
                        grouped[name, default: []].append(ctr)
                    }
                }
            }
            for key in grouped.keys {
                grouped[key]?.sort { lhs, rhs in
                    let lf = issues.contains(lhs.id), rf = issues.contains(rhs.id)
                    if lf != rf { return lf }
                    if lhs.running != rhs.running { return lhs.running }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
            return grouped
        }
    }

    func containers(on networkName: String) -> [ContainerRow] {
        containersByNetwork[networkName] ?? []
    }

    private var imagesByCanonical: [String: ImageRow] {
        let current = images
        return imagesByCanonicalMemo.get(for: current) {
            var map: [String: ImageRow] = [:]
            map.reserveCapacity(current.count)
            for img in current {
                let canon = ImageReference.canonical(img.reference)
                if map[canon] == nil { map[canon] = img }
            }
            return map
        }
    }

    var containerImageMeta: [String: ContainerImageMeta] {
        let key = ContainerImageMetaKey(containers: containers, images: images)
        return containerImageMetaMemo.get(for: key) {
            let byCanonical = imagesByCanonical
            var map: [String: ContainerImageMeta] = [:]
            map.reserveCapacity(key.containers.count)
            for ctr in key.containers {
                let match = byCanonical[ImageReference.canonical(ctr.image)]
                let display = ImageReference.displayParts(ctr.image, digest: match?.digest ?? "")
                let short = display.isDigestBadge ? display.name : "\(display.name):\(display.badge)"
                map[ctr.id] = ContainerImageMeta(shortName: short, matchingReference: match?.reference)
            }
            return map
        }
    }

    func displayName(for target: SwitchboardResourceID) -> String {
        switch target {
        case .engine: return "engine"
        case .builder: return builderStatus?.id ?? "builder"
        case .dns: return dnsDomains.first?.domain ?? (dnsDefaults.domain.isEmpty ? "container.dns" : dnsDefaults.domain)
        case .registry(let h): return h.isEmpty ? (registries.first?.hostname ?? "registries") : h
        case .network(let n): return n
        case .container(let id): return containers.first { $0.id == id }?.name ?? id
        case .cluster(let n): return n
        case .clusterNode(_, let n): return n
        case .machine(let n): return n
        case .volume(let n): return n
        case .image(let ref):
            let img = imagesByCanonical[ImageReference.canonical(ref)]
            let parts = ImageReference.displayParts(img?.reference ?? ref, digest: img?.digest ?? "")
            return parts.isDigestBadge ? parts.name : "\(parts.name):\(parts.badge)"
        case .unusedImages: return "+\(imageCatalog.unused.count) unused images"
        case .stack(let name): return name
        }
    }

    func statusKind(for target: SwitchboardResourceID) -> SBStatusKind {
        if !engine.isRunning {
            switch target {
            case .engine:
                return engine == .checking ? .idle : .bad
            case .builder, .container, .cluster, .clusterNode, .machine:
                return .idle
            case .dns, .registry, .network, .volume, .image, .unusedImages:
                return .none
            case .stack:
                return .idle
            }
        }
        switch target {
        case .engine:
            switch engine {
            case .running: return .ok
            case .checking: return .idle
            case .stopped, .missingCLI: return .bad
            }
        case .builder:
            return builderStatus?.running == true ? .ok : .idle
        case .dns, .registry, .network, .volume, .image, .unusedImages:
            return .none
        case .container(let id):
            guard let c = containers.first(where: { $0.id == id }) else { return .idle }
            if containerIssueText(c) != nil { return .bad }
            return c.running ? .ok : .idle
        case .cluster(let name):
            guard let clu = clusters.first(where: { $0.name == name }) else { return .idle }
            switch clu.state {
            case .running: return .ok
            case .degraded: return .warn
            case .stopped: return .idle
            }
        case .clusterNode(let cluName, let nodeName):
            guard let node = clusters.first(where: { $0.name == cluName })?.nodes.first(where: { $0.name == nodeName }) else { return .idle }
            return node.running ? .ok : .bad
        case .machine(let name):
            guard let vm = machines.first(where: { $0.name == name }) else { return .idle }
            return vm.running ? .ok : .idle
        case .stack(let name):
            guard let stack = composeStacks.first(where: { $0.name == name }) else { return .idle }
            return stackStatusKind(stack)
        }
    }

    func iconKind(for target: SwitchboardResourceID) -> SBIconKind {
        switch target {
        case .engine: .engine
        case .builder: .builder
        case .dns: .dns
        case .registry: .registry
        case .network: .network
        case .container(let id): builderContainer?.id == id ? .builder : .container
        case .cluster: .cluster
        case .clusterNode: .node
        case .machine: .machine
        case .volume: .volume
        case .image, .unusedImages: .image
        case .stack: .stack
        }
    }

    // MARK: Focus, Tracing, Columns & Toasts

    func selectDeckSubTab(_ tab: DeckSubTab) {
        let resolved = SwitchboardDeckTab.resolve(requested: tab, preferred: preferredDeckSubTab, for: activeTarget)
        deckSubTab = resolved
        if activeTarget.supportedDeckTabs.contains(tab) {
            preferredDeckSubTab = tab
        }
        if resolved == .logsExec { deckExecOutputTarget = nil }
    }

    func focus(
        _ target: SwitchboardResourceID,
        subTab: DeckSubTab? = nil,
        rememberSubTab: Bool = true,
        forceTrace: Bool = false,
        noTrace: Bool = false
    ) {
        // Re-selecting the resource already on screen keeps its current sub-tab (e.g. Logs + Exec after Shell)
        // instead of jumping to the remembered one; only a different resource picks up the preference.
        let keepCurrent = subTab == nil && target == activeTarget ? deckSubTab : nil
        // An old Changes entry or alert can still name a resource that was deleted since; don't open a tab for it.
        if engine.isRunning, !pinnedTabs.contains(target), knownInventory.contains(target) == false {
            showToast("\(displayName(for: target)) no longer exists")
            return
        }
        activeTarget = target
        if !pinnedTabs.contains(target) {
            deckTabTracker.reset(target)
            pinnedTabs.insert(target, at: 0)
            if pinnedTabs.count > 6 { pinnedTabs = Array(pinnedTabs.prefix(6)) }
        }
        deckMode = .resource
        if deckHeight == .min { deckHeight = .std }
        let resolved = SwitchboardDeckTab.resolve(requested: subTab ?? keepCurrent, preferred: preferredDeckSubTab, for: target)
        deckSubTab = resolved
        if let subTab, rememberSubTab, target.supportedDeckTabs.contains(subTab) {
            preferredDeckSubTab = subTab
        }
        if let subTab, subTab == .logsExec, resolved == .logsExec {
            deckExecOutputTarget = nil
        }
        if noTrace {
            traceActive = false
            tracedTarget = nil
        } else if forceTrace || !noTrace {
            traceActive = true
            tracedTarget = target
        }
        commandQuery = ""
        commandStartersOpen = false
        commandDropdownDismissed = false
        commandSelectedIndex = nil
        hostPopoverOpen = false
        legendPopoverOpen = false
        let onDemand = slowScope(for: target)
        if !onDemand.isEmpty {
            refreshSlowOnDemand(onDemand)
        }
    }

    private func slowScope(for target: SwitchboardResourceID) -> SlowRefreshScope {
        switch target {
        case .engine: return [.host, .df]
        case .builder, .dns, .registry: return .host
        case .machine: return .machines
        case .cluster, .clusterNode: return .clusterNodes
        case .volume, .image, .unusedImages: return .df
        case .container, .network, .stack: return []
        }
    }

    func traceNetwork(_ name: String) {
        let target = SwitchboardResourceID.network(name)
        if traceActive && tracedTarget == target {
            clearTrace()
        } else {
            traceActive = true
            tracedTarget = target
        }
    }

    /// Clicking or activating a network header focuses the network (using the preferred sub-tab when supported,
    /// otherwise falling back to Overview without overwriting the preference) and starts the network trace;
    /// activating the already-focused, already-traced network toggles trace off (preserving prior behavior).
    func selectNetwork(_ name: String) {
        let target = SwitchboardResourceID.network(name)
        if traceActive && tracedTarget == target && deckMode == .resource && activeTarget == target {
            clearTrace()
        } else {
            focus(target, forceTrace: true)
        }
    }

    func traceActiveResource() {
        traceActive = true
        tracedTarget = activeTarget
    }

    func clearTrace() {
        traceActive = false
        tracedTarget = nil
    }

    func closePinnedTab(_ target: SwitchboardResourceID) {
        guard pinnedTabs.count > 1 else { return }
        closeDeckTabs([target])
    }

    /// Closes these tabs; when the open one closes, its right-hand neighbour (else the left one) opens.
    private func closeDeckTabs(_ targets: Set<SwitchboardResourceID>) {
        let wasActive = activeTarget
        let next = SwitchboardDeckTabs.close(targets, pinned: pinnedTabs, active: activeTarget)
        if pinnedTabs != next.pinned { pinnedTabs = next.pinned }
        if next.active != wasActive {
            activeTarget = next.active
            deckSubTab = SwitchboardDeckTab.resolve(preferred: preferredDeckSubTab, for: next.active)
            if tracedTarget == wasActive { clearTrace() }
        }
    }

    /// Takes in one refresh pass of resource lists (only the ones that were read successfully) and closes the
    /// deck tabs, trace and per-resource state of resources that are gone, whether Arca or the `container`
    /// CLI deleted them. Failed reads, a stopped engine and stopped resources never close anything.
    func observeInventory(_ pass: SwitchboardInventory) {
        guard engine.isRunning else { return }
        knownInventory = knownInventory.merging(pass)
        if let names = pass.networks, !foldedNetworks.isSubset(of: names) {
            foldedNetworks.formIntersection(names)
        }
        var watched = pinnedTabs
        if let traced = tracedTarget, !watched.contains(traced) { watched.append(traced) }
        let gone = Set(deckTabTracker.gone(among: watched, in: pass))
        guard !gone.isEmpty else { return }
        closeDeckTabs(gone)
        if let traced = tracedTarget, gone.contains(traced) { clearTrace() }
        if let output = deckExecOutputTarget, gone.contains(output) { deckExecOutputTarget = nil }
        for target in gone where execHistory[target] != nil { execHistory[target] = nil }
    }

    func toggleColumn(_ column: SwitchboardColumn) {
        guard columnLayout.toggle(column) else {
            showToast("Keep at least one column open")
            return
        }
        refreshIfExpanded(column)
    }

    func setColumn(_ column: SwitchboardColumn, collapsed: Bool) {
        guard columnLayout.isCollapsed(column) != collapsed else { return }
        guard columnLayout.setCollapsed(collapsed, for: column) else {
            showToast("Keep at least one column open")
            return
        }
        refreshIfExpanded(column)
    }

    private func refreshIfExpanded(_ column: SwitchboardColumn) {
        guard !columnLayout.isCollapsed(column) else { return }
        switch column {
        case .containers:
            break
        case .storage:
            refreshSlowOnDemand(.df)
        case .clusters:
            refreshSlowOnDemand([.machines, .clusterNodes])
        }
    }

    func toggleNetworkFold(_ name: String) {
        if foldedNetworks.contains(name) { foldedNetworks.remove(name) } else { foldedNetworks.insert(name) }
    }

    func openUtility(_ mode: DeckMode) {
        if deckMode == mode && deckHeight != .min {
            deckMode = .resource
        } else {
            deckMode = mode
            if deckHeight == .min { deckHeight = .std }
            if mode == .disk { refreshSlowOnDemand(.df) }
        }
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandStartersOpen = false
    }

    func openCreate(
        mode: CreateSubMode = .run,
        image: String? = nil,
        name: String? = nil,
        network: String? = nil,
        hostPort: String? = nil,
        focusContainerPort: Bool = false
    ) {
        createSubMode = mode
        if let image {
            runDraftImage = image
            if let name {
                runDraftName = name
            } else if runDraftName.isEmpty {
                let base = ImageReference.displayParts(image, digest: "").name
                    .split(separator: "/").last.map(String.init) ?? "app"
                let clean = base.filter { $0.isLetter || $0.isNumber || $0 == "-" }
                runDraftName = clean.isEmpty ? "app-1" : "\(clean)-1"
            }
        } else if let name {
            runDraftName = name
        }
        if let network { runDraftNetwork = network }
        if let hostPort {
            runDraftHostPort = hostPort
            if focusContainerPort { runDraftContainerPort = "" }
        }
        deckMode = .create
        if deckHeight == .min { deckHeight = .std }
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandStartersOpen = false
        if focusContainerPort {
            pendingContainerPortFocus = true
            runContainerPortFocusRequest += 1
        }
    }

    /// ⌘F / ⌘G / ⇧⌘G go to the Deck's Inspect search or log filter while one shows, else to the system find bar of
    /// a focused output text view (job output), else ⌘F focuses ⌘K. Ignored while Settings or another window is key.
    func find(_ command: FindCommand) {
        if settingsOpen, sheet == nil { return }
        if let main = mainWindow, let key = NSApp.keyWindow, key !== main, key.sheetParent !== main { return }
        let subTab = SwitchboardDeckTab.resolve(requested: deckSubTab, preferred: preferredDeckSubTab, for: activeTarget)
        if sheet == nil, deckMode == .resource, subTab == .inspect || subTab == .logsExec {
            if deckHeight == .min { deckHeight = .std }
            findRequest = FindRequest(serial: findRequest.serial + 1, command: command)
        } else if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.usesFindBar {
            let item = NSMenuItem()
            item.tag = switch command {
            case .focus: NSTextFinder.Action.showFindInterface.rawValue
            case .next: NSTextFinder.Action.nextMatch.rawValue
            case .previous: NSTextFinder.Action.previousMatch.rawValue
            }
            textView.performTextFinderAction(item)
        } else if command == .focus, sheet == nil {
            focusCommandBar()
        }
    }

    func focusCommandBar() {
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandDropdownDismissed = false
        commandSelectedIndex = nil
        commandStartersOpen = true
        commandFocusRequest += 1
    }

    func showToast(_ message: String) {
        toastToken += 1
        let current = toastToken
        toastMessage = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if self.toastToken == current { self.toastMessage = nil }
        }
    }

    func clearToast() {
        toastToken += 1
        toastMessage = nil
    }

    // MARK: Native State Polling & Refresh

    private func poll() async {
        guard !SnapshotMode.isSampleMode else { return }
        while !Task.isCancelled {
            let forceInitial = !initialRefreshCompleted
            if forceInitial || NSApplication.shared.isActive {
                await refresh(includeSlowDue: true)
                Task { await checkForUpdates() }
            } else if Date().timeIntervalSince(lastBackgroundRead) >= 30 {
                lastBackgroundRead = Date()
                await refresh(backgroundOnly: true)
                // Also with the window closed: the menu bar panel shows what it finds.
                Task { await checkForUpdates() }
            }
            try? await Task.sleep(for: .seconds(6))
        }
    }

    func refresh(slowScope: SlowRefreshScope = [], includeSlowDue: Bool = false, backgroundOnly: Bool = false) async {
        guard !SnapshotMode.isSampleMode else { return }
        pendingSlowScope.formUnion(slowScope)
        if includeSlowDue { pendingIncludeSlowDue = true }
        if !backgroundOnly { pendingFullRefresh = true }
        guard !refreshing else { refreshQueued = true; return }
        refreshing = true; defer { refreshing = false }
        repeat {
            refreshQueued = false
            let runFull = pendingFullRefresh
            pendingFullRefresh = false
            let runSlowDue = runFull ? pendingIncludeSlowDue : false
            if runFull { pendingIncludeSlowDue = false }
            let probe = PerfProbe.begin()
            await readNativeState(tier: runFull ? (runSlowDue ? .activeFull : .activeFast) : .backgroundMenuBar, includeSlowDue: runSlowDue)
            PerfProbe.end("list refresh (6 s)", probe)
        } while refreshQueued
        if !initialRefreshCompleted {
            initialRefreshCompleted = true
        }
    }

    private func readNativeState(tier: SwitchboardPollTier, includeSlowDue: Bool) async {
        let isFirstRead = isFirstEngineRead
        isFirstEngineRead = false
        if !FileManager.default.isExecutableFile(atPath: config.container), let found = RuntimeConfig.locate("container") { adoptCLI(found) }
        let snapshot = config
        guard FileManager.default.isExecutableFile(atPath: snapshot.container) else {
            apply(.missingCLI, snapshot)
            return
        }
        if versionPath != snapshot.container { await refreshVersion() }
        let list = snapshot.nativeCommand(SwitchboardPollTier.backgroundMenuBar.commandPaths[0])
        let output: String
        do {
            output = try await Runner.checked(list, timeout: 10)
        } catch {
            guard engine.isRunning, !Task.isCancelled else {
                // Decided before the stopped state shows, so the window goes straight to "starting".
                let starts = isFirstRead ? await startsEngineAtLaunch(snapshot) : false
                apply(.stopped(error.localizedDescription), snapshot)
                if starts, config == snapshot { startEngine() }
                return
            }
            try? await Task.sleep(for: .seconds(1))
            do { output = try await Runner.checked(list, timeout: 10) }
            catch {
                apply(.stopped(error.localizedDescription), snapshot)
                return
            }
        }

        var rows = containers, listFailure: String?
        do { rows = try NativeParser.containers(output) } catch { listFailure = error.localizedDescription }

        // Once per engine start, before any exit wait is armed.
        if bootLogRoot.isEmpty, rows.contains(where: \.running),
           let json = try? await Runner.checked(snapshot.nativeCommand(["system", "status", "--format", "json"]), timeout: 10),
           config == snapshot {
            bootLogRoot = (try? SystemStatusInfo.parse(json))?.appRoot ?? ""
        }

        // Background menu-bar polling reads ONLY engine state and the container list (and the folder above, once);
        // stats run on their own 1 s cadence (`statsPollLoop`) and other reads resume on window activation.
        if !tier.readsAuxiliaryResources {
            skippedAuxiliaryInBackground = true
            apply(.running, snapshot, containers: rows, containerError: listFailure, preserveImages: true)
            return
        }

        let resumingFromBackground = skippedAuxiliaryInBackground
        skippedAuxiliaryInBackground = false

        var imageRows = images, imageFailure: String?, skipped: String?
        do {
            let result = try await Runner.run(snapshot.nativeCommand(["image", "list", "--format", "json"]), timeout: 10)
            let listing = try NativeParser.imageListing(output: result.output, errorOutput: result.errorOutput, status: result.status)
            imageRows = listing.rows; skipped = listing.skipped
        } catch { imageFailure = error.localizedDescription }

        apply(.running, snapshot, containers: rows, containerError: listFailure, images: imageRows, imageError: imageFailure, imageWarning: skipped)
        await refreshFastAuxiliaryState(snapshot: snapshot)

        if !seededInitialSelection && engine == .running {
            seededInitialSelection = true
            seedInitialTabs()
        }

        var dueScope = pendingSlowScope
        pendingSlowScope = []
        let now = Date()
        if lastSlowRefresh == .distantPast || resumingFromBackground || (includeSlowDue && now.timeIntervalSince(lastSlowRefresh) >= 45) {
            dueScope.formUnion(.all)
        }
        if !dueScope.isEmpty {
            await refreshSlow(dueScope, snapshot: snapshot)
        }
    }

    /// Whether opening Arca should start the engine: the setting is on and the engine really is stopped. A container list
    /// that failed for another reason, such as a slow engine, starts nothing. The snapshot and perf hooks never start it.
    private func startsEngineAtLaunch(_ snapshot: RuntimeConfig) async -> Bool {
        // Reopened by its own update: the engine stays as it was.
        let keepStopped = UserDefaults.standard.object(forKey: Preference.keepEngineStoppedUntil) as? Date
        UserDefaults.standard.removeObject(forKey: Preference.keepEngineStoppedUntil)
        if let keepStopped, Date() < keepStopped { return false }
        guard Preference.enabled(Preference.startEngineAtLaunch), SnapshotMode.outputDirectory == nil, !PerfMode.isEnabled,
              // Exits with 1 when the engine is stopped, and still prints the JSON.
              let result = try? await Runner.run(snapshot.nativeCommand(["system", "status", "--format", "json"]), timeout: 15),
              let status = try? SystemStatusInfo.parse(result.output) else { return false }
        return status.isStopped && !Task.isCancelled
    }

    private func apply(_ state: EngineState, _ snapshot: RuntimeConfig, containers rows: [ContainerRow] = [],
                       containerError listFailure: String? = nil, images imageRows: [ImageRow] = [],
                       imageError failure: String? = nil, imageWarning warning: String? = nil,
                       preserveImages: Bool = false) {
        guard config == snapshot else { return }
        let prevContainers = containers
        let prevEngine = engine

        if engine != state {
            engine = state
            if state.isRunning {
                fallbackStatsSource?.reset()
            }
            if prevEngine != .checking {
                recordChange(
                    tone: state.isRunning ? .ok : .bad,
                    text: state.isRunning ? "Apple Container engine connected" : "Apple Container engine stopped",
                    cli: state.isRunning ? "container system status" : "container system start",
                    target: .engine
                )
            }
        }

        if !state.isRunning {
            knownInventory = SwitchboardInventory()
            bootLogRoot = ""
            let offline = SwitchboardDaemonState.offlineReset()
            if containers != offline.containers {
                containers = offline.containers
                rebuildTopology()
            }
            if images != offline.images { images = offline.images }
            if networks != offline.networks { networks = offline.networks }
            if volumes != offline.volumes { volumes = offline.volumes }
            if clusters != offline.clusters { clusters = offline.clusters }
            if clusterNodeSpecs != offline.clusterNodeSpecs { clusterNodeSpecs = offline.clusterNodeSpecs }
            if machines != offline.machines { machines = offline.machines }
            if builderStatus != offline.builderStatus { builderStatus = offline.builderStatus }
            if systemStatus != offline.systemStatus { systemStatus = offline.systemStatus }
            if diskUsage != nil { diskUsage = nil }
            if imagesFreedByCleanup != nil { imagesFreedByCleanup = nil }
            if !bundleSizes.isEmpty { bundleSizes = [:] }
            if !machineSizes.isEmpty { machineSizes = [:] }
            if hostDisk != nil { hostDisk = nil }
            if !liveMetrics.isEmpty { liveMetrics = [:] }
            if !liveNetworkRates.isEmpty { liveNetworkRates = [:] }
            networkTrafficCache.removeAll(keepingCapacity: false)
            networkTrafficCacheRevision = -1
            prevNetCounters.removeAll(keepingCapacity: false)
            eventDetector.reset()
            alertEngine.reset()
            xpcExitWaiter?.reset()
            if !activeAlerts.isEmpty { activeAlerts = [] }
            if !composeHealth.isEmpty { composeHealth = [:] }
            composeProbes = [:]
            if containerError != nil { containerError = nil }
            if imageError != nil { imageError = nil }
            if imageWarning != nil { imageWarning = nil }
            lastSlowRefresh = .distantPast
            lastBundleScan = .distantPast
            lastBundleScanChangeCount = -1
            lastBundleScanContainerDF = nil
            updateBackgroundStatsActivity()
            return
        }

        if containers != rows {
            if initialRefreshCompleted {
                recordContainerTransitions(old: prevContainers, new: rows)
            }
            containers = rows
            rebuildTopology()
        }
        syncLifecycleEventsAndExitWaiter(containers: rows)
        updateBackgroundStatsActivity()
        if containerError != listFailure { containerError = listFailure }
        if !preserveImages {
            if images != imageRows { images = imageRows }
            if imageError != failure { imageError = failure }
            if failure == nil, imageWarning != warning { imageWarning = warning }
        }
        // A list that skipped unreadable images (1.8.0) is partial: an image being pulled or deleted can be
        // skipped for one read, so it must not close that image's tab.
        let imagesRead = !preserveImages && failure == nil && warning == nil
        observeInventory(SwitchboardInventory(
            containers: listFailure == nil ? Set(rows.map(\.id)) : nil,
            images: imagesRead ? imageRows.map(\.reference) : nil,
            hasUnusedImages: imagesRead && listFailure == nil ? !imageCatalog.unused.isEmpty : nil
        ))
        if listFailure == nil { syncCompose() }
    }

    private func seedInitialTabs() {
        var tabs: [SwitchboardResourceID] = []
        if let faulted = containers.first(where: { SwitchboardFault.isFaultedState($0.state) }) {
            tabs.append(.container(faulted.id))
        }
        for c in userContainers.filter(\.running).prefix(3) {
            let id = SwitchboardResourceID.container(c.id)
            if !tabs.contains(id) { tabs.append(id) }
        }
        if tabs.isEmpty, let first = userContainers.first {
            tabs.append(.container(first.id))
        }
        for clu in clusters where clu.state == .degraded {
            if let badNode = clu.nodes.first(where: { !$0.running }) {
                let nid = SwitchboardResourceID.clusterNode(cluster: clu.name, node: badNode.name)
                if !tabs.contains(nid) { tabs.append(nid) }
            }
        }
        if !tabs.contains(.engine) { tabs.append(.engine) }
        pinnedTabs = Array(tabs.prefix(5))
        activeTarget = pinnedTabs.first ?? .engine
        deckSubTab = SwitchboardDeckTab.resolve(preferred: preferredDeckSubTab, for: activeTarget)
    }

    private func recordContainerTransitions(old: [ContainerRow], new: [ContainerRow]) {
        let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        for ctr in new {
            if let prev = oldByID[ctr.id], prev.state != ctr.state {
                let tone: SBStatusKind = SwitchboardFault.isFaultedState(ctr.state) ? .bad : (ctr.running ? .ok : .idle)
                recordChange(
                    tone: tone,
                    text: "\(ctr.name) changed to \(ctr.state)",
                    cli: ctr.running ? "container start \(Command.quote(ctr.id))" : "container stop \(Command.quote(ctr.id))",
                    target: .container(ctr.id)
                )
            }
        }
    }

    /// Fast 6 s cadence auxiliary reads: networks, volumes, and a single `cluster list --format json`.
    /// Container/node stats run on their own decoupled 1 s cadence (`statsPollLoop`).
    private func refreshFastAuxiliaryState(snapshot: RuntimeConfig) async {
        guard config == snapshot, engine.isRunning else { return }

        async let netOut = try? Runner.checked(snapshot.nativeCommand(["network", "list", "--format", "json"]), timeout: 10)
        async let volOut = try? Runner.checked(snapshot.nativeCommand(["volume", "list", "--format", "json"]), timeout: 10)
        async let cluOut = try? Runner.checked(snapshot.nativeCommand(["cluster", "list", "--format", "json"]), timeout: 10)

        let (netJSON, volJSON, cluJSON) = await (netOut, volOut, cluOut)
        guard config == snapshot else { return }

        var pass = SwitchboardInventory()
        if let netJSON, let parsed = try? NetworkRecord.parseJSON(netJSON) {
            pass.networks = Set(parsed.map(\.name))
            if networks != parsed { networks = parsed }
        }
        if let cluJSON, let parsed = try? NativeParser.clusters(cluJSON) {
            pass.clusters = Dictionary(parsed.map { ($0.name, Set($0.nodes.map(\.name))) }, uniquingKeysWith: { a, _ in a })
            if clusters != parsed { clusters = parsed }
        }
        if let volJSON, let parsed = try? VolumeRecord.parseJSON(volJSON) {
            let withUsage = await Task.detached(priority: .utility) {
                VolumeRecord.withAllocatedSizes(parsed)
            }.value
            if config == snapshot, engine.isRunning {
                pass.volumes = Set(parsed.map(\.name))
                if volumes != withUsage { volumes = withUsage }
            }
        }
        if config == snapshot { observeInventory(pass) }
    }

    /// Decoupled 1 s stats sampling loop shared by active window sparklines and persistent stats history
    /// (both active and menu-bar background modes), backed by `StatsSource`. Every tick goes to the history; the
    /// sparklines, rates, events and alerts take a batch every 10 s. While stats come from `container stats` (one
    /// process per read) the loop runs every 10 s instead.
    private func statsPollLoop() async {
        guard !SnapshotMode.isSampleMode else { return }
        while !Task.isCancelled && !initialRefreshCompleted {
            try? await Task.sleep(for: .milliseconds(250))
        }
        while !Task.isCancelled {
            let started = Date()
            await sampleStatsOnce()
            // Wake just after a whole second: the database keeps one raw sample per container per second (timestamps
            // rounded), so ticks that drifted toward a half second would now and then land on the same second.
            let next = StatsHistory.nextTick(after: started, interval: statsSampleInterval)
            let pause = max(0.2, next.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(pause))
        }
    }

    /// The interval set in Settings (1 s by default) while the XPC read works, the history is on and there is something
    /// to sample; 10 s while stats come from `container stats`, and while nothing would be stored (so an idle Arca
    /// doesn't wake every second).
    private var statsSampleInterval: TimeInterval {
        let isActive = NSApplication.shared.isActive
        let sampling = StatsHistory.shouldSample(
            engineRunning: engine.isRunning,
            isActive: isActive,
            retention: statsRetention
        ) && !StatsHistory.targetIDs(containers: containers, clusters: clusters, includeClusterNodes: isActive).isEmpty
        return StatsHistory.sampleInterval(
            usingCLI: statsSource is CLIStatsSource || fallbackStatsSource?.isUsingFallback == true,
            retention: statsRetention,
            sampling: sampling,
            configured: Preference.statsSampleInterval
        )
    }

    private func sampleStatsOnce() async {
        let isActive = NSApplication.shared.isActive
        guard StatsHistory.shouldSample(
            engineRunning: engine.isRunning,
            isActive: isActive,
            retention: statsRetention
        ) else { return }

        let targetIDs = StatsHistory.targetIDs(
            containers: containers,
            clusters: clusters,
            includeClusterNodes: isActive
        )
        guard !targetIDs.isEmpty else { return }

        let snapshot = config
        guard let rows = try? await statsSource.readStats(ids: targetIDs, consumer: .history),
              config == snapshot,
              engine.isRunning else { return }

        await recordStatsRows(rows, at: Date())
    }

    /// Reads one target's live stats via the shared `StatsSource` with its own `.live` delta baseline
    /// so ~1.5 s Live sampling never shortens the 1 s history loop's CPU measurement window.
    func readLiveStats(id: String) async throws -> ContainerStats? {
        guard !SnapshotMode.isSampleMode else { return nil }
        return try await statsSource.readStats(ids: [id], consumer: .live).first { $0.id == id }
    }

    /// The Deck's Disk mode, with a fresh `system df`.
    func openDiskDeck() {
        deckMode = .disk
        if deckHeight == .min { deckHeight = .std }
        Task { await refreshSlow(.df) }
    }

    /// The menu bar panel's reading of every running container, with its own `.menuBar` delta baseline (it borrows the
    /// history loop's when that one is newer, so the first reading after opening already has CPU). Nil when it fails.
    func readMenuBarStats(ids: [String]) async -> [ContainerStats]? {
        if SnapshotMode.isSampleMode { return SnapshotSampleData.menuBarStats(ids: ids, metrics: liveMetrics) }
        guard engine.isRunning, !ids.isEmpty else { return nil }
        return try? await statsSource.readStats(ids: ids, consumer: .menuBar)
    }

    /// Prevents App Nap from coalescing the 1 s background stats timer while Arca is inactive with
    /// retention enabled and at least one container running; allows idle system and display sleep.
    func updateBackgroundStatsActivity(isActive: Bool? = nil) {
        guard !SnapshotMode.isSampleMode else { return }
        let appActive = isActive ?? NSApplication.shared.isActive
        let shouldHold = !appActive
            && engine.isRunning
            && statsRetention.isEnabled
            && (containers.contains(where: \.running)
                || !StatsRecordings.intervals(statsRecordings, now: Date(), below: Preference.statsSampleInterval).isEmpty)

        if shouldHold {
            if backgroundStatsActivity == nil {
                backgroundStatsActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep],
                    reason: "Sample container stats history every second in the background"
                )
            }
        } else {
            endBackgroundStatsActivity()
        }
    }

    private func endBackgroundStatsActivity() {
        if let token = backgroundStatsActivity {
            ProcessInfo.processInfo.endActivity(token)
            backgroundStatsActivity = nil
        }
    }

    private func recordStatsRows(_ rows: [ContainerStats], at timestamp: Date) async {
        guard !rows.isEmpty else { return }
        let probe = PerfProbe.begin()
        defer { PerfProbe.end("stats batch (1 s)", probe) }
        // Sparklines (12 points = 2 minutes), network rates, events and alerts keep their 10 s pace.
        // Their CPU is the average of the seconds in between, as it was with 10 s samples.
        var detectedEvents: [ResourceEvent] = []
        derivedCPUWindow.add(rows)
        if StatsHistory.derivedDue(last: lastDerivedStats, now: timestamp, interval: statsSampleInterval) {
            lastDerivedStats = timestamp
            detectedEvents = updateDerivedStats(derivedCPUWindow.averaged(rows), at: timestamp)
        }

        if statsRetention.isEnabled, let statsDatabase {
            // A reply without memory (e.g. a container mid-shutdown) is left out so charts show a gap, not a dip to 0.
            // Containers `arca stats --record` samples more often are stored by `statsRecordLoop` instead, as long as
            // it has read them lately; when its reads fail these samples keep the history going.
            let every = TimeInterval(Preference.statsSampleInterval)
            let recorded = StatsRecordings.leftToRecording(
                StatsRecordings.intervals(statsRecordings, now: timestamp, below: Preference.statsSampleInterval),
                lastSampled: recordLastSampled, now: timestamp, every: every)
            let samples = rows.filter { $0.memoryUsageBytes != nil && !recorded.contains($0.id) }.map { StatsSample(from: $0, at: timestamp) }
            if !samples.isEmpty {
                // Creation dates tell a container apart from an earlier one that had the same name (`arca stats --run`).
                let sampled = Set(samples.map(\.containerID))
                var runs: [String: Date] = [:]
                for row in containers where sampled.contains(row.id) {
                    if let created = row.details?.created { runs[row.id] = created }
                }
                await statsDatabase.record(samples, runs: runs, retention: statsRetention, now: timestamp)
            }
            if !detectedEvents.isEmpty {
                await statsDatabase.recordEvents(detectedEvents, retention: statsRetention, now: timestamp)
            }
            // Charts re-read the history on this; every 5 s is enough (the Live range samples on its own), and an
            // event shows at once.
            if !detectedEvents.isEmpty || (!samples.isEmpty && timestamp.timeIntervalSince(lastHistoryRevisionBump) >= 4.9) {
                lastHistoryRevisionBump = timestamp
                statsHistoryRevision += 1
            }
        }
    }

    /// The 10 s work on one stats batch: row sparklines and memory, network rates, resource events and alerts.
    /// Returns the events detected, for the history.
    private func updateDerivedStats(_ rows: [ContainerStats], at timestamp: Date) -> [ResourceEvent] {
        var nextMetrics = liveMetrics
        var nextNetRates = liveNetworkRates
        for stat in rows {
            let cpu = stat.cpuPercent
            let mem = stat.memoryUsageBytes ?? nextMetrics[stat.id]?.memoryBytes ?? 0
            var hist = nextMetrics[stat.id]?.history ?? []
            if let cpu {
                hist.append(cpu)
                if hist.count > 12 { hist.removeFirst(hist.count - 12) }
            }
            nextMetrics[stat.id] = ContainerMetricSample(
                cpuPercent: cpu ?? nextMetrics[stat.id]?.cpuPercent,
                memoryBytes: mem,
                history: hist
            )

            if let prev = prevNetCounters[stat.id] {
                let dt = timestamp.timeIntervalSince(prev.timestamp)
                let rxRate = StatsHistory.deriveRate(earlier: prev.rx, later: stat.networkRxBytes, interval: dt)
                let txRate = StatsHistory.deriveRate(earlier: prev.tx, later: stat.networkTxBytes, interval: dt)
                if rxRate != nil || txRate != nil {
                    nextNetRates[stat.id] = LiveNetworkRate(rx: rxRate, tx: txRate)
                }
            }
            prevNetCounters[stat.id] = (timestamp: timestamp, rx: stat.networkRxBytes, tx: stat.networkTxBytes)
        }
        if liveMetrics != nextMetrics { liveMetrics = nextMetrics }
        if liveNetworkRates != nextNetRates { liveNetworkRates = nextNetRates }

        let (cpuCoresByID, memoryLimitByID) = resourceLimitsByID()
        let detectedEvents = eventDetector.ingestStats(
            rows,
            cpuCoresByID: cpuCoresByID,
            memoryLimitByID: memoryLimitByID,
            at: timestamp
        )
        let lifecycleEvents = detectedEvents.filter { $0.kind.isLifecyclePoint }
        let lifecycleAlertEval = lifecycleEvents.isEmpty ? nil : alertEngine.evaluateEvents(
            lifecycleEvents,
            containers: containers,
            settings: alertSettings,
            at: timestamp
        )
        let statsAlertEval = alertEngine.evaluateStats(
            rows,
            containers: containers,
            cpuCoresByID: cpuCoresByID,
            memoryLimitByID: memoryLimitByID,
            settings: alertSettings,
            at: timestamp
        )
        if activeAlerts != statsAlertEval.activeAlerts {
            activeAlerts = statsAlertEval.activeAlerts
        }
        let notifiable = (lifecycleAlertEval?.newlyNotifiable ?? []) + statsAlertEval.newlyNotifiable
        if !notifiable.isEmpty {
            deliverResourceAlerts(notifiable)
        }
        return detectedEvents
    }

    private func resourceLimitsByID() -> (cpus: [String: Int], memoryLimit: [String: UInt64]) {
        var cpus: [String: Int] = [:]
        var memLimits: [String: UInt64] = [:]
        for c in containers {
            if let coreCount = c.details?.cpus ?? StatsHistory.parseCPUs(from: c.status) {
                cpus[c.id] = coreCount
            }
            if let limit = c.details?.memoryLimitBytes {
                memLimits[c.id] = limit
            }
        }
        for (nodeName, spec) in clusterNodeSpecs {
            if let coreCount = StatsHistory.parseCPUs(from: spec) {
                cpus[nodeName] = coreCount
            }
        }
        return (cpus, memLimits)
    }

    private func syncLifecycleEventsAndExitWaiter(containers rows: [ContainerRow]) {
        let now = Date()
        let runningIDs = Set(rows.filter(\.running).map(\.id))
        let existingIDs = Set(rows.map(\.id))
        let filteredNetRates = liveNetworkRates.filter { runningIDs.contains($0.key) }
        if liveNetworkRates != filteredNetRates { liveNetworkRates = filteredNetRates }
        prevNetCounters = prevNetCounters.filter { existingIDs.contains($0.key) }

        let events = eventDetector.ingestContainerList(rows, at: now)
        let eval = alertEngine.evaluateEvents(events, containers: rows, settings: alertSettings, at: now)
        if activeAlerts != eval.activeAlerts {
            activeAlerts = eval.activeAlerts
        }
        if !eval.newlyNotifiable.isEmpty {
            deliverResourceAlerts(eval.newlyNotifiable)
        }
        if !events.isEmpty, statsRetention.isEnabled, let statsDatabase {
            let retention = statsRetention
            Task {
                await statsDatabase.recordEvents(events, retention: retention, now: now)
                statsHistoryRevision += 1
            }
        }

        let runningTuples = rows.filter(\.running).map { (id: $0.id, startedDate: $0.details?.started) }
        xpcExitWaiter?.sync(runningContainers: runningTuples, existingIDs: existingIDs, appRoot: bootLogRoot)
    }

    private func handleXPCExit(_ result: ContainerExitResult) async {
        guard engine.isRunning, let container = containers.first(where: { $0.id == result.containerID }) else { return }
        let events = eventDetector.recordExit(
            containerID: result.containerID,
            exitCode: result.exitCode,
            exitedAt: result.exitedAt
        )
        guard !events.isEmpty else { return }

        let requested = BootLog.isRequestedStop(signals: result.engineSignals, exitCode: result.exitCode,
                                                stopSignal: container.details?.stopSignal ?? "")
        let eval = alertEngine.evaluateEvents(events, containers: containers, settings: alertSettings,
                                              requestedStops: requested ? [result.containerID] : [], at: result.exitedAt)
        if activeAlerts != eval.activeAlerts {
            activeAlerts = eval.activeAlerts
        }
        if !eval.newlyNotifiable.isEmpty {
            deliverResourceAlerts(eval.newlyNotifiable)
        }
        if statsRetention.isEnabled, let statsDatabase {
            await statsDatabase.recordEvents(events, retention: statsRetention, now: result.exitedAt)
            statsHistoryRevision += 1
        }
    }

    func updateAlertSettings(_ updated: ResourceAlertSettings) {
        alertSettings = updated
        Preference.saveAlertSettings(updated)
        let next = alertEngine.applySettings(updated)
        if activeAlerts != next { activeAlerts = next }
    }

    private func deliverResourceAlerts(_ alerts: [ResourceAlert]) {
        guard !SnapshotMode.isSampleMode,
              Bundle.main.bundleIdentifier != nil,
              alertSettings.masterEnabled,
              !PerfMode.isEnabled, Preference.enabled(Preference.notifications) else { return }
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.detail
            content.sound = .default
            content.userInfo = [
                AlertNotificationRouter.containerIDUserInfoKey: alert.containerID,
                AlertNotificationRouter.targetTabUserInfoKey: "stats"
            ]
            let request = UNNotificationRequest(
                identifier: "arca.alert.\(alert.id).\(Int64(alert.triggeredAt.timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            Task {
                let center = UNUserNotificationCenter.current()
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                try? await center.add(request)
            }
        }
    }

    private func openContainerStatsFromNotification(containerID: String) {
        // A form with typed input stays open: the window comes forward on it and Stats waits behind.
        if sheet?.dismissesOnBackdropTap == true { sheet = nil }
        confirmation = nil
        settingsOpen = false
        focus(.container(containerID), subTab: .stats, forceTrace: true)
        showMainWindow()
    }

    // MARK: Persistent Stats Events & Per-Network Traffic Queries

    func queryStatsEvents(
        containerID: String,
        from startDate: Date,
        to endDate: Date,
        range: StatsTimeRange
    ) async -> [ResourceEvent] {
        if SnapshotMode.isSampleMode {
            return SnapshotSampleData.events(containerID: containerID, range: range, now: endDate)
        }
        guard let statsDatabase else { return [] }
        return await statsDatabase.queryEvents(containerID: containerID, from: startDate, to: endDate)
    }

    func cachedNetworkTraffic(
        networkName: String,
        range: StatsTimeRange,
        memberIDs: [String]
    ) -> NetworkTrafficSummary? {
        let key = NetworkTrafficCacheKey(
            networkName: networkName,
            range: range,
            revision: statsHistoryRevision,
            memberIDs: memberIDs.sorted(),
            sampleMode: SnapshotMode.isSampleMode
        )
        return networkTrafficCache[key]
    }

    func queryNetworkTraffic(
        networkName: String,
        range: StatsTimeRange,
        now: Date = Date()
    ) async -> NetworkTrafficSummary {
        let members = NetworkTrafficAggregator.members(of: networkName, in: containers)
        let cacheKey = NetworkTrafficCacheKey(
            networkName: networkName,
            range: range,
            revision: statsHistoryRevision,
            // Sorted: callers list members in different orders (`containers(on:)` sorts by state and name).
            memberIDs: members.map(\.id).sorted(),
            sampleMode: SnapshotMode.isSampleMode
        )
        if let cached = networkTrafficCache[cacheKey] {
            return cached
        }
        if SnapshotMode.isSampleMode {
            let summary = SnapshotSampleData.networkTraffic(networkName: networkName, members: members, range: range, now: now)
            storeNetworkTrafficCache(summary, for: cacheKey)
            return summary
        }
        guard !members.isEmpty else {
            return .empty(networkName: networkName, range: range, now: now)
        }
        let startDate = now.addingTimeInterval(-range.duration)
        let memberSeries: [String: StatsSeries]
        if let statsDatabase {
            memberSeries = await statsDatabase.queryMultiple(containerIDs: members.map(\.id), range: range, now: now)
        } else {
            memberSeries = [:]
        }
        var liveMap: [String: (rx: Double?, tx: Double?)] = [:]
        for member in members {
            if let rate = liveNetworkRates[member.id] {
                liveMap[member.id] = (rate.rx, rate.tx)
            }
        }
        let summary = await Task.detached(priority: .userInitiated) {
            NetworkTrafficAggregator.aggregate(
                networkName: networkName,
                members: members,
                memberSeries: memberSeries,
                liveRates: liveMap,
                range: range,
                startDate: startDate,
                endDate: now
            )
        }.value
        storeNetworkTrafficCache(summary, for: cacheKey)
        return summary
    }

    private func storeNetworkTrafficCache(_ summary: NetworkTrafficSummary, for key: NetworkTrafficCacheKey) {
        // A query that started before a newer stats batch must not wipe the newer revision's entries.
        if key.revision < networkTrafficCacheRevision { return }
        if networkTrafficCacheRevision != key.revision {
            networkTrafficCacheRevision = key.revision
            networkTrafficCache.removeAll(keepingCapacity: true)
        } else if networkTrafficCache.count >= 12 {
            networkTrafficCache.removeAll(keepingCapacity: true)
        }
        networkTrafficCache[key] = summary
    }

    // MARK: Stats recordings (`arca stats --record`)

    /// Re-reads the recordings `arca` wrote, answers `ackToken` (what Arca will do, or why it won't), and starts or ends
    /// the fast sampling loop.
    private func reloadStatsRecordings(ackToken: String?) {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let now = Date()
        let list = StatsRecordings.active(StatsRecordings.decode(UserDefaults.standard.string(forKey: StatsRecordings.key)), now: now)
        if statsRecordings != list { statsRecordings = list }
        recordLastSampled = recordLastSampled.filter { id, _ in list.contains { $0.containerID == id } }
        if let ackToken, !ackToken.isEmpty {
            let problem: String? = list.isEmpty ? nil
                : !statsRetention.isEnabled ? "stats history is off in Arca (Settings → Stats history)."
                : !engine.isRunning ? "the container engine isn't running (container system start)." : nil
            let ack = StatsRecordingAck(token: ackToken, problem: problem, recordings: list)
            UserDefaults.standard.set(StatsRecordings.encodeAck(ack), forKey: StatsRecordings.ackKey)
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        }
        if !list.isEmpty, statsRecordTask == nil {
            statsRecordTask = Task { [weak self] in await self?.statsRecordLoop() }
        }
        updateBackgroundStatsActivity()
    }

    /// Samples the recorded containers at their interval (1–9 s, below the sampling interval) into the history while
    /// any recording lasts, window open or not. The main loop leaves those containers' samples to it.
    private func statsRecordLoop() async {
        defer { statsRecordTask = nil }
        while !Task.isCancelled {
            let now = Date()
            if statsRecordings.contains(where: { $0.until <= now }) {
                // Drop ended recordings here and in the defaults (re-read first: arca may have changed them).
                CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
                let stored = StatsRecordings.decode(UserDefaults.standard.string(forKey: StatsRecordings.key))
                let active = StatsRecordings.active(stored, now: now)
                if active != stored { UserDefaults.standard.set(StatsRecordings.encode(active), forKey: StatsRecordings.key) }
                statsRecordings = active
                updateBackgroundStatsActivity()
            }
            let intervals = StatsRecordings.intervals(statsRecordings, now: now, below: Preference.statsSampleInterval)
            // Sample every may have changed in Settings: only recordings below it keep App Nap off.
            updateBackgroundStatsActivity()
            if intervals.isEmpty {
                // Every recording ended, or the sampling interval was set at or below theirs.
                if statsRecordings.isEmpty { return }
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            if engine.isRunning, statsRetention.isEnabled, let statsDatabase {
                let running = Set(containers.filter(\.running).map(\.id))
                let due = StatsRecordings.due(intervals.filter { running.contains($0.key) }, lastSampled: recordLastSampled, now: now)
                let snapshot = config
                if !due.isEmpty, let rows = try? await statsSource.readStats(ids: due, consumer: .record), config == snapshot {
                    let stamp = Date()
                    let samples = rows.filter { $0.memoryUsageBytes != nil && intervals[$0.id] != nil }.map { StatsSample(from: $0, at: stamp) }
                    // Only containers that got a sample count as sampled: a read returns the rows it could get, so one
                    // that timed out or had no memory figure is tried again next tick and stays in the main loop's samples.
                    for sample in samples { recordLastSampled[sample.containerID] = now }
                    var runs: [String: Date] = [:]
                    for row in containers where due.contains(row.id) {
                        if let created = row.details?.created { runs[row.id] = created }
                    }
                    if !samples.isEmpty {
                        await statsDatabase.record(samples, runs: runs, retention: statsRetention, now: stamp)
                        // Charts re-read on this; every few seconds is enough.
                        if stamp.timeIntervalSince(recordRevisionBumped) >= 5 {
                            recordRevisionBumped = stamp
                            statsHistoryRevision += 1
                        }
                    }
                }
            }
            // Wake just after a whole second. The database keeps one raw sample per container per second (timestamps
            // rounded), so 1 s ticks whose stamps sat near a half second would now and then round onto the same second
            // and replace each other, leaving a 2 s gap; aligned ticks round the same way every time.
            let step = Double(intervals.values.min() ?? StatsRecordings.intervals.lowerBound)
            let target = (now.timeIntervalSince1970 + step).rounded(.down) + 0.02
            let pause = max(0.2, target - Date().timeIntervalSince1970)
            try? await Task.sleep(for: .seconds(pause))
        }
    }

    // MARK: Persistent Stats History API

    /// The Run forms' memory suggestion for a container named `name`, as `arca run --memory auto` makes it: the 7-day
    /// peak of containers that had this name × 1.25 (the limit kept when the peak was near it). Nil without history.
    func memorySuggestion(name: String) async -> MemoryAdvice.Resolution? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard let statsDatabase, !name.isEmpty else { return nil }
        let window: TimeInterval = 7 * 86_400
        guard let stored = await statsDatabase.memoryPeak(containerID: name, since: Date().addingTimeInterval(-window)) else { return nil }
        return MemoryAdvice.resolve(peakBytes: stored.peak, limitBytes: stored.limit, window: window)
    }

    func setStatsRetention(_ retention: StatsRetention) {
        statsRetention = retention
        UserDefaults.standard.set(retention.rawValue, forKey: Preference.statsRetention)
        updateBackgroundStatsActivity()
        guard let statsDatabase else { return }
        Task {
            await statsDatabase.applyRetention(retention)
            statsHistoryRevision += 1
        }
    }

    func clearStatsHistory() async {
        guard let statsDatabase else { return }
        await statsDatabase.clearAll()
        statsHistoryRevision += 1
        showToast("Cleared stats history")
    }

    func statsStorageSummary() async -> StatsStorageSummary {
        guard let statsDatabase else { return StatsStorageSummary() }
        return await statsDatabase.storageSummary()
    }

    func queryStatsHistory(
        containerID: String,
        range: StatsTimeRange,
        cpuCores: Int? = nil,
        memoryLimitBytes: UInt64? = nil
    ) async -> StatsSeries {
        if SnapshotMode.isSampleMode {
            return SnapshotSampleData.statsSeries(
                containerID: containerID,
                range: range,
                cpuCores: cpuCores,
                memoryLimitBytes: memoryLimitBytes
            )
        }
        guard let statsDatabase else { return .empty(range: range) }
        return await statsDatabase.query(containerID: containerID, range: range)
    }

    func latestStatsTimestamp(containerID: String) async -> Date? {
        if SnapshotMode.isSampleMode {
            return SnapshotSampleData.latestStatsTimestamp(containerID: containerID)
        }
        guard let statsDatabase else { return nil }
        return await statsDatabase.latestTimestamp(containerID: containerID)
    }

    func recentRawStatsSamples(containerID: String, seconds: TimeInterval = StatsTimeRange.live.duration) async -> [StatsSample] {
        guard !SnapshotMode.isSampleMode, let statsDatabase else { return [] }
        return await statsDatabase.recentRawSamples(containerID: containerID, within: seconds)
    }

    func configuredCPUs(for target: SwitchboardResourceID) -> Int? {
        switch target {
        case .container(let id):
            guard let c = containers.first(where: { $0.id == id }) else { return nil }
            return c.details?.cpus ?? StatsHistory.parseCPUs(from: c.status)
        case .clusterNode(_, let nodeName):
            return clusterNodeSpecs[nodeName].flatMap(StatsHistory.parseCPUs(from:))
        default:
            return nil
        }
    }

    func configuredMemoryLimitBytes(for target: SwitchboardResourceID) -> UInt64? {
        if case .container(let id) = target {
            return containers.first(where: { $0.id == id })?.details?.memoryLimitBytes
        }
        return nil
    }

    private struct SlowRead { var started: Date; var changeCount: Int }
    /// When each slow scope was last read (or started being read), by its raw value.
    @ObservationIgnored private var slowReads: [Int: SlowRead] = [:]

    /// What opening a resource, column or popover asks for: reads only the parts that weren't read in the last few
    /// seconds, so clicking through a list of volumes doesn't run `system df` for each one. A job that ended since then
    /// makes every part due again.
    func refreshSlowOnDemand(_ scope: SlowRefreshScope) {
        var due: SlowRefreshScope = []
        for part in SlowRefreshScope.parts where scope.contains(part) {
            if let last = slowReads[part.rawValue], last.changeCount == changeCount, Date().timeIntervalSince(last.started) < 5 { continue }
            due.insert(part)
        }
        guard !due.isEmpty else { return }
        Task { await refreshSlow(due) }
    }

    /// Containers, clusters and Linux machines as they are now, for the quit question while Arca is in the background.
    /// A read that fails or takes over 3 s keeps the last known list.
    func readWhatStopsWithEngine() async {
        guard !SnapshotMode.isSampleMode else { return }
        let snapshot = config
        async let list: Void = refresh(backgroundOnly: true)
        async let clusterJSON = try? read(["cluster", "list", "--format", "json"], timeout: 3)
        async let machineJSON = try? read(["machine", "list", "--format", "json"], timeout: 3)
        let (_, cluJSON, vmJSON) = await (list, clusterJSON, machineJSON)
        guard config == snapshot, engine.isRunning else { return }
        if let cluJSON, let parsed = try? NativeParser.clusters(cluJSON), clusters != parsed { clusters = parsed }
        if let vmJSON, let parsed = try? MachineRecord.parseJSON(vmJSON), machines != parsed { machines = parsed }
    }

    /// Slow 45 s / on-demand reads: `system df`, `system status`, registries, DNS, properties, builder, Linux machines,
    /// and `cluster list --nodes` for per-node CPU and memory (kept between reads; the 6 s pass reads only the JSON list).
    func refreshSlow(_ scope: SlowRefreshScope, snapshot: RuntimeConfig? = nil) async {
        guard !SnapshotMode.isSampleMode else { return }
        let snap = snapshot ?? config
        guard config == snap, engine.isRunning, !scope.isEmpty else { return }

        let readDF = scope.contains(.df)
        let readHost = scope.contains(.host)
        let readStatus = readHost || (readDF && (systemStatus?.appRoot.isEmpty ?? true))
        let readMachines = scope.contains(.machines)
        let readNodes = scope.contains(.clusterNodes)
        for part in SlowRefreshScope.parts where scope.contains(part) { slowReads[part.rawValue] = SlowRead(started: Date(), changeCount: changeCount) }
        let probe = PerfProbe.begin()
        defer { PerfProbe.end("slow refresh", probe) }

        async let dfOut: String? = readDF ? (try? Runner.checked(snap.nativeCommand(["system", "df", "--format", "json"]), timeout: 12)) : nil
        async let statusOut: String? = readStatus ? (try? Runner.checked(snap.nativeCommand(["system", "status", "--format", "json"]), timeout: 10)) : nil
        async let bldRes: CommandResult? = readHost ? (try? Runner.run(snap.nativeCommand(["builder", "status", "--format", "json"]), timeout: 10)) : nil
        async let regOut: String? = readHost ? (try? Runner.checked(snap.nativeCommand(["registry", "list", "--format", "json"]), timeout: 10)) : nil
        async let dnsOut: String? = readHost ? (try? Runner.checked(snap.nativeCommand(["system", "dns", "list", "--format", "json"]), timeout: 10)) : nil
        async let propOut: String? = readHost ? (try? Runner.checked(snap.nativeCommand(["system", "property", "list", "--format", "json"]), timeout: 10)) : nil
        async let vmOut: String? = readMachines ? (try? Runner.checked(snap.nativeCommand(["machine", "list", "--format", "json"]), timeout: 10)) : nil
        async let nodesOut: String? = readNodes ? (try? Runner.checked(snap.nativeCommand(["cluster", "list", "--nodes"]), timeout: 10)) : nil

        async let freedOut: Int64? = readDF ? readImagesFreedByCleanup() : nil

        let (dfJSON, statusJSON, bldResult, regJSON, dnsJSON, propJSON, vmJSON, nodesTable) =
            await (dfOut, statusOut, bldRes, regOut, dnsOut, propOut, vmOut, nodesOut)
        let freedByCleanup = await freedOut

        guard config == snap else { return }

        // Both together, so the Disk figures never show `df`'s image total for a moment before the corrected one.
        if readDF, dfJSON != nil, imagesFreedByCleanup != freedByCleanup { imagesFreedByCleanup = freedByCleanup }
        if let dfJSON, let parsed = try? SystemDiskUsage.parse(dfJSON), diskUsage != parsed {
            diskUsage = parsed
        }
        if let statusJSON, let parsed = try? SystemStatusInfo.parse(statusJSON), systemStatus != parsed {
            systemStatus = parsed
            bootLogRoot = parsed.appRoot
        }
        if let bldResult {
            if bldResult.status == 0 {
                if let parsed = try? BuilderStatus.parseJSON(bldResult.output), builderStatus != parsed {
                    builderStatus = parsed
                }
            } else {
                let err = bldResult.combined.lowercased()
                if err.contains("not found") || err.contains("no builder") || err.contains("does not exist") {
                    if builderStatus != nil { builderStatus = nil }
                }
            }
        }
        var pass = SwitchboardInventory()
        if let regJSON, let parsed = try? RegistryRecord.parseJSON(regJSON) {
            pass.registries = Set(parsed.map(\.hostname))
            if registries != parsed { registries = parsed }
        }
        if let dnsJSON, let parsed = try? DNSDomainRecord.parseJSON(dnsJSON), dnsDomains != parsed {
            dnsDomains = parsed
        }
        if let propJSON {
            let parsed = ContainerDNSDefaults.inUse(properties: propJSON)
            if dnsDefaults != parsed { dnsDefaults = parsed }
            let debug = BuilderDebugDefault.inUse(properties: propJSON)
            if builderDebugDefault != debug { builderDebugDefault = debug }
            let image = BuilderImage.configured(properties: propJSON)
            if configuredBuilderImage != image { configuredBuilderImage = image }
            let resources = ContainerResourceDefaults.inUse(properties: propJSON)
            if containerResourceDefaults != resources { containerResourceDefaults = resources }
        }
        if let vmJSON, let parsed = try? MachineRecord.parseJSON(vmJSON) {
            pass.machines = Set(parsed.map(\.name))
            if machines != parsed { machines = parsed }
        }
        observeInventory(pass)
        // A failed read keeps the last known specs; a successful one replaces them (nodes that are gone drop out).
        if let nodesTable, TextTable.parse(nodesTable) != nil {
            let parsed = ClusterNodeSpecs.parse(nodesTable)
            if clusterNodeSpecs != parsed { clusterNodeSpecs = parsed }
        }
        if readDF || (readHost && hostDisk == nil) {
            let appRoot = systemStatus?.appRoot ?? ""
            let isExplicitDF = readDF && !scope.contains(.all)
            let containerDFChanged = diskUsage?.containers != lastBundleScanContainerDF
            let jobsChanged = changeCount != lastBundleScanChangeCount
            let stale = Date().timeIntervalSince(lastBundleScan) >= 300
            let needsBundleScan = lastBundleScan == .distantPast
                || deckMode == .disk
                || isExplicitDF
                || containerDFChanged
                || jobsChanged
                || stale
            if !appRoot.isEmpty, needsBundleScan {
                let scanned = await Task.detached(priority: .utility) {
                    DiskStorageScanner.scan(appRoot: appRoot)
                }.value
                guard config == snap, engine.isRunning else { return }
                if bundleSizes != scanned.bundleSizes { bundleSizes = scanned.bundleSizes }
                if machineSizes != scanned.machineSizes { machineSizes = scanned.machineSizes }
                if hostDisk != scanned.hostDisk { hostDisk = scanned.hostDisk }
                lastBundleScan = Date()
                lastBundleScanChangeCount = changeCount
                lastBundleScanContainerDF = diskUsage?.containers
            }
        }
        if readHost {
            await refreshVersion()
        }
        if scope.contains(.all) {
            lastSlowRefresh = Date()
        }
    }

    private func touchedSlowScope(subject: String?, cliPreview: String, target: SwitchboardResourceID?) -> SlowRefreshScope {
        var scope: SlowRefreshScope = [.df]
        let lowerCLI = cliPreview.lowercased()
        let lowerSub = subject?.lowercased() ?? ""

        if lowerSub.hasPrefix("machine") || lowerCLI.contains(" machine ") { scope.insert(.machines) }
        if lowerSub.hasPrefix("cluster") || lowerCLI.contains(" cluster ") { scope.insert(.clusterNodes) }
        if lowerSub == "engine" || lowerSub == "builder" || lowerSub.hasPrefix("registry")
            || lowerCLI.contains(" system ") || lowerCLI.contains(" builder ")
            || lowerCLI.contains(" registry ") || lowerCLI.contains(" dns ") {
            scope.insert(.host)
        }
        if let target {
            scope.formUnion(slowScope(for: target))
        }
        if subject == nil && target == nil && lowerCLI.hasPrefix("container ") {
            scope.formUnion(.all)
        }
        return scope
    }

    private func rebuildTopology() {
        let next = TopologyGraph.build(containers: containers)
        if topology != next { topology = next }
    }

    func adoptCLI(_ path: String) {
        guard config.container != path else { return }
        config.container = path; save()
        statsConfigBox.update(config: config)
        fallbackStatsSource?.reset()
    }

    /// What deleting every unused and untagged image frees, asked of the images service with the images Arca keeps
    /// (in use, and the ones `image list` hides) as active. Nil when the service can't be read or the image list is unknown.
    private func readImagesFreedByCleanup() async -> Int64? {
        #if canImport(XPC)
        guard imageError == nil else { return nil }
        let deleted = Set(imageCatalog.unused.map(\.reference))
        return await XPCImageReclaimReader.reclaimableBytes(listed: images, deleted: deleted)
        #else
        return nil
        #endif
    }

    func refreshVersion() async {
        guard !SnapshotMode.isSampleMode else { return }
        let path = config.container
        versionPath = path
        let output = try? await Runner.checked(config.nativeCommand(["--version"]), timeout: 10)
        let version = output.flatMap(ReleaseVersion.cli)
        guard config.container == path, installedVersion != version else { return }
        installedVersion = version
    }

    func read(_ arguments: [String], timeout: TimeInterval = 20) async throws -> String {
        guard !SnapshotMode.isSampleMode else { return "" }
        return try await Runner.checked(config.nativeCommand(arguments), timeout: timeout)
    }

    // MARK: Jobs & Changes Ledger

    var runningJobs: [Job] { jobs.filter { $0.isRunning } }
    func isBusy(_ subject: String) -> Bool { jobs.contains { $0.subject == subject && $0.isRunning } }

    @discardableResult
    func run(_ title: String, subject: String? = nil, cliPreview: String = "", showOutput: Bool = false,
             target: SwitchboardResourceID? = nil, _ work: @escaping @MainActor (Job) async throws -> Void) -> Job? {
        if let subject, isBusy(subject) { return nil }
        let job = Job(title: title, subject: subject, cliPreview: cliPreview)
        jobs.insert(job, at: 0)
        // Finished jobs make room; a job that still runs stays listed, with its Cancel button.
        while jobs.count > 40, let oldest = jobs.lastIndex(where: { !$0.isRunning }) { jobs.remove(at: oldest) }
        if showOutput { present(.output(job)) }
        job.task = Task { [self] in
            do {
                try await work(job)
                if job.output.isEmpty { job.output = "Done." }
                job.status = .succeeded
            } catch {
                let canceled = Task.isCancelled
                job.note(error is CancellationError ? "Canceled." : error.localizedDescription)
                job.status = canceled ? .canceled : .failed
            }
            finished(job, showOutput: showOutput, target: target)
            await refresh(slowScope: touchedSlowScope(subject: subject, cliPreview: cliPreview, target: target))
        }
        return job
    }

    /// Tells the alert engine about container stops and starts Arca itself runs (`container stop|kill|delete|rm|start …`),
    /// so a stop does not raise a non-zero exit alert and the user's own starts do not count as a restart loop.
    /// `--all`/`-a` covers every known container, `builder` commands the builder.
    private func markArcaIssuedLifecycle(_ args: [String]) {
        guard let verb = args.first?.lowercased() else { return }
        if verb == "builder" {
            guard args.count > 1 else { return }
            for id in containers.filter(\.isBuilder).map(\.id) {
                switch args[1].lowercased() {
                case "stop", "delete", "rm": alertEngine.markArcaIssuedStop(containerID: id)
                case "start": alertEngine.markArcaIssuedStart(containerID: id)
                default: break
                }
            }
            return
        }
        let isStop = ["stop", "kill", "delete", "rm"].contains(verb)
        let isStart = verb == "start"
        guard isStop || isStart else { return }
        let knownIDs = containers.map(\.id)
        let known = Set(knownIDs)
        let rest = args.dropFirst()
        let affected = rest.contains(where: { $0 == "--all" || $0 == "-a" })
            ? knownIDs
            : rest.filter { known.contains($0) }
        guard !affected.isEmpty else { return }
        if isStop {
            alertEngine.markArcaIssuedStops(containerIDs: affected)
        } else {
            for id in affected { alertEngine.markArcaIssuedStart(containerID: id) }
        }
    }

    /// Containers a command other than `container` (the bundled `arca` for compose stacks) will stop and start.
    func markArcaIssuedLifecycle(containerIDs: [String]) {
        guard !containerIDs.isEmpty else { return }
        alertEngine.markArcaIssuedStops(containerIDs: containerIDs)
        for id in containerIDs { alertEngine.markArcaIssuedStart(containerID: id) }
    }

    @discardableResult
    func perform(_ title: String, command: Command, subject: String? = nil, cliPreview: String? = nil, showOutput: Bool = false,
                 timeout: TimeInterval = 120, target: SwitchboardResourceID? = nil) -> Job? {
        if command.executable == config.container {
            markArcaIssuedLifecycle(command.arguments)
        }
        let preview = cliPreview ?? (command.executable == config.container
            ? "container " + command.arguments.map(Command.quote).joined(separator: " ")
            : command.display)
        return run(title, subject: subject, cliPreview: preview, showOutput: showOutput, target: target) { [self] job in
            try await stream(command, into: job, timeout: timeout)
        }
    }

    /// How much a streamed command may write before it is stopped, so a runaway one can't fill the disk.
    static let streamedOutputLimit: UInt64 = 256 * 1_048_576

    func stream(_ command: Command, into job: Job, timeout: TimeInterval) async throws {
        let (chunks, sink) = AsyncStream.makeStream(of: TerminalText.Chunk.self)
        let reader = Task { for await chunk in chunks { job.append(chunk) } }
        let result: CommandResult
        do {
            // The output is read as it comes and the job keeps its tail, so a chatty build is not cut off at the
            // Runner's default limit.
            result = try await Runner.run(command, timeout: timeout, outputLimit: Self.streamedOutputLimit, resultLimit: 0) {
                sink.yield(TerminalText.Chunk($0))
            }
        }
        catch { sink.finish(); await reader.value; throw error }
        sink.finish(); await reader.value
        guard result.status == 0 else { throw ArcaError.message("Exited with code \(result.status).") }
    }

    private func finished(_ job: Job, showOutput: Bool, target: SwitchboardResourceID?) {
        changeCount += 1
        notifyIfInactive(job)
        let tone: SBStatusKind = switch job.status {
        case .succeeded: .ok
        case .failed: .bad
        case .canceled, .running: .idle
        }
        recordChange(
            tone: tone,
            text: job.status == .failed ? "\(job.title) failed" : job.title,
            cli: job.cliPreview.isEmpty ? job.title : job.cliPreview,
            target: target,
            jobID: job.id,
            canRerun: job.cliPreview.hasPrefix("container ") && !job.cliPreview.contains(" && ")
        )
        switch job.status {
        case .failed:
            showToast("\(job.title) failed")
        case .succeeded where !(showOutput && isShowing(job)):
            showToast(job.title)
        default:
            break
        }
    }

    func recordChange(tone: SBStatusKind, text: String, cli: String, target: SwitchboardResourceID? = nil,
                      jobID: UUID? = nil, canRerun: Bool = false) {
        let entry = ChangeEvent(time: Date(), tone: tone, isNew: true, text: text, cliCommand: cli,
                                target: target, jobID: jobID, canRerun: canRerun)
        changes.insert(entry, at: 0)
        if changes.count > 50 { changes.removeLast(changes.count - 50) }
    }

    func markAllChangesSeen() {
        for i in changes.indices { changes[i].isNew = false }
        let now = Date()
        lastVisitDate = now
        UserDefaults.standard.set(now, forKey: Preference.lastVisit)
        showToast("Marked all changes as seen")
    }

    func clearFinishedJobs() {
        jobs.removeAll { !$0.isRunning }
    }

    private func notifyIfInactive(_ job: Job) {
        guard !NSApplication.shared.isActive, !PerfMode.isEnabled, Preference.enabled(Preference.notifications), job.status != .canceled,
              job.status == .failed || Date().timeIntervalSince(job.started) >= 5 else { return }
        let content = UNMutableNotificationContent()
        content.title = job.status == .failed ? "\(job.title) failed" : "\(job.title) finished"
        content.body = TextSearch.lastLine(of: job.output) ?? ""
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    // MARK: Inline Exec Console (Argv-Safe, No Shell Eval)

    func runInlineExec(for target: SwitchboardResourceID, rawCommand: String) async {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let parts: [String]
        do {
            parts = try ArgumentTokenizer.split(trimmed)
        } catch {
            appendExec(target: target, command: trimmed, output: error.localizedDescription, status: 1)
            return
        }
        guard !parts.isEmpty else { return }

        let command: Command
        switch target {
        case .container(let id):
            command = config.nativeCommand(["exec", id] + parts)
        case .clusterNode(_, let node):
            command = config.nativeCommand(["exec", node] + parts)
        case .machine(let name):
            let machineArgs = parts.first == "--" ? parts : ["--"] + parts
            command = config.nativeCommand(["machine", "run", "--name", name] + machineArgs)
        default:
            appendExec(target: target, command: trimmed, output: "Exec is only available on running containers, cluster nodes, and Linux machines.", status: 1)
            return
        }

        do {
            let res = try await Runner.run(command, timeout: 30)
            let out = TerminalText.clean(res.combined).trimmingCharacters(in: .whitespacesAndNewlines)
            appendExec(target: target, command: trimmed, output: out.isEmpty ? "(exit \(res.status), no output)" : out, status: res.status)
        } catch {
            appendExec(target: target, command: trimmed, output: error.localizedDescription, status: 1)
        }
    }

    private func appendExec(target: SwitchboardResourceID, command: String, output: String, status: Int32) {
        var list = execHistory[target] ?? []
        list.append(ExecHistoryEntry(command: command, output: output, exitCode: status))
        if list.count > 16 { list.removeFirst(list.count - 16) }
        execHistory[target] = list
    }

    // MARK: Sheets & Confirmations

    func present(_ route: SheetRoute) {
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandStartersOpen = false
        commandSelectedIndex = nil
        confirmation = nil
        sheet = route
        if case .engine = route {
            refreshSlowOnDemand([.host, .df])
        }
        if case .updates = route { refreshSlowOnDemand(.host) }
    }

    func dismissSheet() {
        sheet = nil
    }

    func confirm(title: String, message: String = "", items: [ConfirmItem] = [], groups: [ConfirmGroup] = [],
                 commands: [String] = [], confirmTitle: String, destructive: Bool = true,
                 alternate: ConfirmationRequest.Alternate? = nil, action: @escaping @MainActor () -> Void) {
        hostPopoverOpen = false
        legendPopoverOpen = false
        commandStartersOpen = false
        commandSelectedIndex = nil
        let allGroups = (items.isEmpty ? [] : [ConfirmGroup(nil, items)]) + groups.filter { !$0.items.isEmpty }
        confirmation = ConfirmationRequest(title: title, message: message, groups: allGroups, commands: commands,
                                           confirmTitle: confirmTitle, destructive: destructive, alternate: alternate, action: action)
    }

    func dismissConfirmation() {
        confirmation = nil
    }

    private func isShowing(_ job: Job) -> Bool {
        if case .output(let shown)? = sheet { return shown === job }
        return false
    }

    // MARK: Engine, Containers, Images, Builder, Networks, Volumes, Clusters, Machines

    func startEngine() {
        perform("Start engine", command: config.nativeCommand(["system", "start", "--enable-kernel-install"]), subject: "engine", timeout: 600, target: .engine)
    }
    @discardableResult
    func stopEngine() -> Job? {
        alertEngine.markArcaIssuedStops(containerIDs: containers.map(\.id))
        return perform("Stop engine", command: config.nativeCommand(["system", "stop"]), subject: "engine", timeout: 300, target: .engine)
    }
    func restartEngine() {
        alertEngine.markArcaIssuedStops(containerIDs: containers.map(\.id))
        let snapshot = config
        run("Restart engine", subject: "engine", cliPreview: "container system stop && container system start --enable-kernel-install", target: .engine) { [self] job in
            try await stream(snapshot.nativeCommand(["system", "stop"]), into: job, timeout: 300)
            try await stream(snapshot.nativeCommand(["system", "start", "--enable-kernel-install"]), into: job, timeout: 600)
        }
    }

    /// `builder start [--debug]`. A running builder whose debug setting differs is recreated (1.8.0).
    func startBuilder(debug: Bool = false) {
        perform(debug ? "Start builder with debug" : "Start builder", command: config.nativeCommand(["builder", "start"] + (debug ? ["--debug"] : [])),
                subject: "builder", timeout: 300, target: .builder)
    }
    /// Restarts the builder with debug endpoints on or off, after a confirmation that says what changes.
    func setBuilderDebug(_ on: Bool) {
        let running = builderStatus?.running == true
        confirm(
            title: on ? "Start the builder with debug?" : "Turn off builder debug?",
            message: on
                ? "pprof (port 10000) and BuildKit debug (port 10001) are open without authentication. Arca builds keep debug on until you turn it off."
                : "Stops any build in progress.",
            items: [.builder("buildkit", on ? "ports 10000, 10001" : (running ? "running" : nil))],
            commands: [Self.cli(["builder", "start"] + (on ? ["--debug"] : []))],
            confirmTitle: on ? "Start with debug" : "Restart without debug",
            destructive: on
        ) { [self] in
            startBuilder(debug: on)
        }
    }
    func stopBuilder() {
        perform("Stop builder", command: config.nativeCommand(["builder", "stop"]), subject: "builder", timeout: 120, target: .builder)
    }
    func deleteBuilder(force: Bool = true) {
        let args = force ? ["builder", "delete", "--force"] : ["builder", "delete"]
        perform("Delete builder cache", command: config.nativeCommand(args), subject: "builder", timeout: 120, target: .builder)
    }

    func start(_ container: ContainerRow) {
        perform("Start \(container.name)", command: config.nativeCommand(["start", container.id]), subject: container.id, target: .container(container.id))
    }
    func stop(_ container: ContainerRow) {
        alertEngine.markArcaIssuedStop(containerID: container.id)
        perform("Stop \(container.name)", command: config.nativeCommand(["stop", container.id]), subject: container.id, target: .container(container.id))
    }
    func restart(_ container: ContainerRow) {
        if container.running { alertEngine.markArcaIssuedStop(containerID: container.id) }
        alertEngine.markArcaIssuedStart(containerID: container.id)
        let snapshot = config
        run("Restart \(container.name)", subject: container.id, cliPreview: "container stop \(Command.quote(container.id)) && container start \(Command.quote(container.id))", target: .container(container.id)) { [self] job in
            if container.running { try await stream(snapshot.nativeCommand(["stop", container.id]), into: job, timeout: 120) }
            try await stream(snapshot.nativeCommand(["start", container.id]), into: job, timeout: 120)
        }
    }
    func delete(_ container: ContainerRow) {
        alertEngine.markArcaIssuedStop(containerID: container.id)
        xpcExitWaiter?.cancelWait(for: container.id)
        let snapshot = config
        let preview = (container.running ? "container stop \(Command.quote(container.id)) && " : "") + "container delete \(Command.quote(container.id))"
        run("Delete \(container.name)", subject: container.id, cliPreview: preview, target: .container(container.id)) { [self] job in
            if container.running { try await stream(snapshot.nativeCommand(["stop", container.id]), into: job, timeout: 120) }
            try await stream(snapshot.nativeCommand(["delete", container.id]), into: job, timeout: 120)
        }
    }
    func deleteContainers(ids: [String]) {
        guard !ids.isEmpty else { return }
        let title = ids.count == 1 ? "Delete \(ids[0])" : "Delete \(ids.count) stopped containers"
        perform(title, command: config.nativeCommand(["delete"] + ids), subject: "prune-containers", timeout: 300)
    }
    func pruneStoppedContainers() {
        guard let args = diskOverview.wholeCategoryArguments(for: .containers) else {
            showToast("No stopped containers to delete")
            return
        }
        deleteContainers(ids: Array(args.dropFirst()))
    }
    func runContainer(_ options: RunOptions) throws {
        let arguments = try options.arguments()
        perform("Run \(options.image.trimmingCharacters(in: .whitespaces))", command: config.nativeCommand(arguments), timeout: 1800)
    }
    func commit(_ container: ContainerRow, as reference: String) throws {
        let arguments = try ContainerCommit.arguments(container: container.id, reference: reference)
        perform("Commit \(container.name) to \(reference)", command: config.nativeCommand(arguments), subject: container.id, timeout: 3600, target: .container(container.id))
    }
    func export(_ container: ContainerRow) {
        let panel = NSSavePanel(); panel.title = "Export \(container.name)’s filesystem"
        panel.nameFieldStringValue = container.name + ".tar"; panel.allowedContentTypes = [.tarArchive]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("Export \(container.name)", command: config.nativeCommand(["export", "--output", url.path, container.id]), subject: container.id, timeout: 3600, target: .container(container.id))
    }

    func pull(_ reference: String) {
        // Only this Mac's platform unless Settings → Terminal says otherwise: an unqualified pull fetches every one.
        let args = PullPolicy.appArguments(reference: reference, defaults: CLIDefaults.load(), environment: ProcessInfo.processInfo.environment)
        perform("Pull \(reference)", command: config.nativeCommand(args), subject: "image " + reference, timeout: 1800, target: .image(reference))
    }
    func delete(_ image: ImageRow) {
        perform("Delete \(image.reference)", command: config.nativeCommand(["image", "delete", image.reference]), subject: "image " + image.reference)
    }
    /// A running builder with debug endpoints. Every `build` compares its `--debug` with the builder's and recreates
    /// a builder that differs, so builds started without their own debug choice keep it on.
    var builderDebugRunning: Bool { builderStatus?.running == true && builderStatus?.debug == true }
    /// `keepBuilderDebug` adds `--debug` while `builderDebugRunning`; the Build form passes false, since its switch decides.
    /// With `push`, each tag is pushed once the build succeeds. A build that needs the user's shell (environment
    /// secrets, an SSH agent Arca can't see) opens in Terminal instead, in `folder`.
    func build(_ options: BuildOptions, folder: String? = nil, keepBuilderDebug: Bool = true) throws {
        var options = options
        options.progress = "plain"
        if keepBuilderDebug && builderDebugRunning { options.debug = true }
        let arguments = try options.arguments()
        recentBuilds = RecentBuild.remember(options, in: recentBuilds)
        if let folder, !folder.isEmpty { buildDraftFolder = folder }
        if options.terminalReason() != nil {
            options.progress = "auto"
            var command = config.nativeCommand(options.commandArguments())
            command.directory = folder.flatMap { $0.isEmpty ? nil : $0 } ?? options.context
            openInTerminal(command, title: "Build in Terminal")
            if options.push { showToast("Terminal runs the build; push the image from Column 02 once it's done") }
            return
        }
        let tag = BuildOptions.entries(options.tags).first ?? "image"
        let pushes = options.pushArguments()
        run(options.push ? "Build and push \(tag)" : "Build \(tag)", subject: "build " + options.context,
            cliPreview: SwitchboardCommandParser.buildPreview(options), target: .builder) { [self] job in
            try await stream(config.nativeCommand(arguments), into: job, timeout: 3600)
            for push in pushes {
                job.note("$ container " + push.map(Command.quote).joined(separator: " "))
                try await stream(config.nativeCommand(push), into: job, timeout: 3600)
            }
        }
    }
    /// Fills New → Build and shows it.
    func openBuild(folder: String? = nil, command: String = "") {
        if let folder, !folder.isEmpty { buildDraftFolder = folder }
        buildDraftCommand = command
        openCreate(mode: .build)
    }
    func tag(_ image: ImageRow, as target: String) {
        perform("Tag \(target)", command: config.nativeCommand(["image", "tag", image.reference, target]), subject: "image " + target, target: .image(target))
    }
    /// `image push` as Push runs it and its confirmation shows it.
    static func pushArguments(_ reference: String) -> [String] { ["image", "push", "--progress", "plain", reference] }
    func push(_ image: ImageRow) {
        perform("Push \(image.reference)", command: config.nativeCommand(Self.pushArguments(image.reference)), subject: "image " + image.reference, timeout: 3600, target: .image(image.reference))
    }
    func save(_ images: [ImageRow]) {
        let panel = NSSavePanel(); panel.title = "Save images as archive"
        panel.nameFieldStringValue = (images.count == 1 ? images[0].repository.split(separator: "/").last.map(String.init) ?? "image" : "images") + ".tar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("Save \(images.count == 1 ? images[0].reference : "\(images.count) images")",
                command: config.nativeCommand(["image", "save", "--output", url.path] + images.map(\.reference)), timeout: 3600)
    }
    func loadImages() {
        let panel = NSOpenPanel(); panel.title = "Load image archives"; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.tarArchive, .gzip, .data]
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { loadImages(from: $0) }
    }
    func loadImages(from archive: URL) {
        perform("Load \(archive.lastPathComponent)", command: config.nativeCommand(["image", "load", "--input", archive.path]), timeout: 3600)
    }
    func deleteImages(references: [String]) {
        guard !references.isEmpty else { return }
        let title = references.count == 1 ? "Delete \(references[0])" : "Delete \(references.count) images"
        perform(title, command: config.nativeCommand(["image", "delete"] + references), subject: "prune-images", timeout: 600)
    }
    /// `arca image slim --all` over the current lists: tagged images holding other platforms' content. Without
    /// `appRoot` the unpacked snapshots of those platforms are left out of the sizes.
    func imageSlimPlan(readSnapshots: Bool = false) -> ImageSlimPlan {
        let appRoot = systemStatus?.appRoot ?? ""
        var plan = ImageSlimPlan.make(images: images, containers: containers, options: ImageSlimOptions(all: true),
                                      snapshotBytes: { readSnapshots ? ImageSnapshotSizes.bytes(appRoot: appRoot, digestHex: $0) : nil },
                                      imageHold: PrunePlan.imageHold(clusters: clusters))
        plan.unlistedNote = imageWarning
        return plan
    }
    /// Saves each image's kept platform, loads it back under the same tags and prunes, like `arca image slim`.
    func slimImages(_ plan: ImageSlimPlan, commands: [[String]], folder: URL) {
        guard !plan.isEmpty, commands.count == 2 * plan.entries.count + 1 else { return }
        let snapshot = config
        let title = plan.entries.count == 1 ? "Slim \(plan.entries[0].name)" : "Slim \(plan.entries.count) images"
        let preview = commands.map(DiskOverview.formatCommand).joined(separator: " && ")
        run(title, subject: "prune-images", cliPreview: preview) { [self] job in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            var failed: [String] = []
            for (index, entry) in plan.entries.enumerated() {
                do {
                    // The tags only move once load succeeds, so a failure leaves the image as it was.
                    try await stream(snapshot.nativeCommand(commands[2 * index]), into: job, timeout: 3600)
                    try await stream(snapshot.nativeCommand(commands[2 * index + 1]), into: job, timeout: 3600)
                } catch {
                    // A canceled job stops here; what was slimmed so far is pruned only by the next image prune.
                    if Task.isCancelled { throw error }
                    failed.append(entry.name)
                }
                // Each archive goes as soon as its image is done (`image load --input <archive>`).
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: commands[2 * index + 1][3]))
            }
            if failed.count < plan.entries.count {
                try await stream(snapshot.nativeCommand(commands[commands.count - 1]), into: job, timeout: 600)
            }
            if !failed.isEmpty { throw ArcaError.message("Unchanged: \(DiskOverview.formatItemList(failed)).") }
        }
    }
    /// `image prune`: untagged images and orphaned layers only.
    func pruneDanglingImages() {
        perform("Remove untagged images", command: config.nativeCommand(["image", "prune"]), subject: "prune-images", timeout: 600)
    }

    func createNetwork(_ options: NetworkOptions) throws {
        perform("Create network \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "network " + options.name, target: .network(options.name))
    }
    func deleteNetwork(_ name: String) {
        perform("Delete network \(name)", command: config.nativeCommand(["network", "delete", name]), subject: "network " + name)
    }

    func createVolume(_ options: VolumeOptions) throws {
        perform("Create volume \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "volume " + options.name, target: .volume(options.name))
    }
    func deleteVolume(_ name: String) {
        perform("Delete volume \(name)", command: config.nativeCommand(["volume", "delete", name]), subject: "volume " + name)
    }
    func deleteVolumes(names: [String]) {
        guard !names.isEmpty else { return }
        let title = names.count == 1 ? "Delete volume \(names[0])" : "Delete \(names.count) volumes"
        perform(title, command: config.nativeCommand(["volume", "delete"] + names), subject: "prune-volumes", timeout: 300)
    }
    func pruneVolumes() {
        perform("Prune unattached volumes", command: config.nativeCommand(["volume", "prune"]), subject: "prune-volumes", timeout: 300)
    }

    func createCluster(_ options: ClusterOptions) throws {
        perform("Create cluster \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "cluster " + options.name, timeout: 3600, target: .cluster(options.name))
    }
    func writeKubeconfig(cluster name: String) {
        perform("Write kubeconfig for \(name)", command: config.nativeCommand(["cluster", "write-config", "--name", name]), subject: "cluster " + name, target: .cluster(name))
    }
    func deleteCluster(_ name: String) {
        perform("Delete cluster \(name)", command: config.nativeCommand(["cluster", "delete", "--name", name]), subject: "cluster " + name, timeout: 300)
    }

    func openMachineInTerminal(_ name: String) {
        openInTerminal(config.nativeCommand(["machine", "run", "--name", name]), title: "Open Linux machine \(name)")
    }
    func stopMachine(_ name: String) {
        perform("Stop Linux machine \(name)", command: config.nativeCommand(["machine", "stop", name]), subject: "machine " + name, target: .machine(name))
    }
    func deleteMachine(_ name: String) {
        perform("Delete Linux machine \(name)", command: config.nativeCommand(["machine", "delete", name]), subject: "machine " + name)
    }

    func logoutRegistry(_ hostname: String) {
        perform("Log out of \(hostname)", command: config.nativeCommand(["registry", "logout", hostname]), subject: "registry " + hostname)
    }

    /// Runs the exact commands the confirmation showed (`DiskOverview.safePruneCommands()` at confirm time),
    /// so a refresh while the alert is open cannot add containers or images the user never saw.
    func pruneAllSafe(commands: [[String]]) {
        let snapshot = config
        guard !commands.isEmpty else {
            showToast("Disk is already clean")
            return
        }
        let preview = commands.map(DiskOverview.formatCommand).joined(separator: " && ")
        // Remove stopped user containers by ID first so volumes and images they held become reclaimable in the same pass,
        // without touching the BuildKit builder, machines, or cluster nodes.
        run("Prune all safe unused data", subject: "prune-all", cliPreview: preview) { [self] job in
            for args in commands {
                let timeout: TimeInterval = args.first == "image" ? 600 : 300
                try await stream(snapshot.nativeCommand(args), into: job, timeout: timeout)
            }
        }
    }

    func names(_ listing: [String]) async -> [String] {
        guard let text = try? await read(listing + ["--quiet"], timeout: 10) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: Fault & Command Bar Dispatch

    /// Runs a fault's fix from the header's `N issues` menu.
    func runFaultAction(_ action: SwitchboardFault.FixAction) {
        switch action {
        case .openEngineModal:
            present(.engine)
        case .focusLogs(let target):
            focus(target, subTab: .logsExec, forceTrace: true)
        case .focusInspect(let target):
            focus(target, subTab: .inspect, forceTrace: true)
        case .writeKubeconfig(let cluster):
            writeKubeconfig(cluster: cluster)
        case .refresh:
            Task { await refresh(slowScope: .all) }
        }
    }

    func executeCommand(_ parsed: SwitchboardCommandParser.Parsed) {
        commandQuery = ""
        commandStartersOpen = false
        commandDropdownDismissed = false
        commandSelectedIndex = nil
        switch parsed.action {
        case .runContainer(let args, let image, _):
            perform("Run \(image)", command: config.nativeCommand(args), timeout: 1800)
        case .openRunForm(let image, let name, let hostPort):
            openCreate(mode: .run, image: image, name: name, hostPort: hostPort, focusContainerPort: true)
        case .openLogs(let target):
            focus(target, subTab: .logsExec, forceTrace: true)
        case .openShell(let target):
            focus(target, subTab: .logsExec, rememberSubTab: false, forceTrace: true)
            switch target {
            case .container(let id):
                if let c = containers.first(where: { $0.id == id }) {
                    if c.running { openShell(c) }
                    else { showToast("\(c.name) is stopped — start it before opening a shell") }
                }
            case .clusterNode(_, let node):
                openInTerminal(config.nativeCommand(["exec", "--interactive", "--tty", node, "/bin/bash"]), title: "Open shell in \(node)")
            case .machine(let name):
                openMachineInTerminal(name)
            default: break
            }
        case .pullImage(let ref):
            pull(ref)
        case .build(let options):
            do { try build(options) } catch {
                report("Build \(BuildOptions.entries(options.tags).first ?? "image")", error)
                showToast(error.localizedDescription)
            }
        case .openBuild(let folder, let command):
            openBuild(folder: folder, command: command)
        case .startContainer(let id):
            if let c = containers.first(where: { $0.id == id }) { start(c) }
        case .stopContainer(let id):
            if let c = containers.first(where: { $0.id == id }) { stop(c) }
        case .restartContainer(let id):
            if let c = containers.first(where: { $0.id == id }) { restart(c) }
        case .startBuilder:
            startBuilder()
        case .stopBuilder:
            stopBuilder()
        case .startMachine(let name):
            openMachineInTerminal(name)
        case .stopMachine(let name):
            stopMachine(name)
        case .startEngine:
            startEngine()
        case .stopEngine:
            confirmStopEngine()
        case .openDisk:
            openDiskDeck()
        case .writeKubeconfig(let cluster):
            writeKubeconfig(cluster: cluster)
        case .noClusters:
            showToast("No clusters — create a Kubernetes cluster first")
        case .rawCLI(let args):
            let preview = parsed.cliPreview
            let runNow: @MainActor () -> Void = {
                self.markArcaIssuedLifecycle(args)
                if parsed.runsInTerminal {
                    let isAdminDNS = args.count >= 3 && args[0].lowercased() == "system"
                        && args[1].lowercased() == "dns"
                        && ["create", "delete", "rm"].contains(args[2].lowercased())
                    if isAdminDNS {
                        self.openInTerminal(self.config.nativeCommand(args), admin: true, title: preview)
                    } else {
                        self.openInTerminal(self.config.nativeCommand(args), title: preview)
                    }
                } else {
                    self.perform("container " + args.prefix(2).joined(separator: " "), command: self.config.nativeCommand(args), showOutput: true, timeout: 3600)
                }
            }
            if parsed.requiresConfirmation {
                confirm(
                    title: "Run this command?",
                    message: parsed.runsInTerminal ? "It opens in Terminal." : "It stops or deletes what it names.",
                    items: [.command(preview)],
                    confirmTitle: parsed.runsInTerminal ? "Open in Terminal" : "Run",
                    destructive: true,
                    action: runNow
                )
            } else {
                runNow()
            }
        case .blockedClusterNodeLifecycle(let cluster, let node, let verb):
            focus(.clusterNode(cluster: cluster, node: node), subTab: .logsExec, rememberSubTab: false, forceTrace: true)
            showToast("Apple Container does not allow '\(verb)' on cluster node \(node) — opened logs instead")
        }
    }

    // MARK: Container Files, Dropped Files, Terminal, Clipboard

    func download(_ path: String, from container: ContainerRow) {
        let panel = NSOpenPanel(); panel.title = "Choose where to save \(URL(fileURLWithPath: path).lastPathComponent)"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.prompt = "Save here"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let arguments = try ContainerFiles.downloadArguments(container: container.id, path: path, to: folder.path)
            perform("Copy \(URL(fileURLWithPath: path).lastPathComponent) from \(container.name)", command: config.nativeCommand(arguments), timeout: 1800)
        } catch { report("Copy from \(container.name)", error) }
    }

    func upload(_ files: [URL], to folder: String, in container: ContainerRow) {
        for file in files {
            do {
                let arguments = try ContainerFiles.uploadArguments(file.path, container: container.id, folder: folder)
                perform("Copy \(file.lastPathComponent) to \(container.name)", command: config.nativeCommand(arguments), timeout: 1800)
            } catch { report("Copy to \(container.name)", error) }
        }
    }

    func report(_ title: String, _ error: Error) {
        run(title) { _ in throw error }
    }

    @discardableResult
    func open(_ urls: [URL]) -> Bool {
        // A dropped compose file shows as a stack (down until Up).
        let composeFiles = urls.filter(Self.isComposeFile)
        composeFiles.forEach { addComposeFile($0.path) }
        let urls = urls.filter { !Self.isComposeFile($0) }
        if urls.isEmpty { return !composeFiles.isEmpty }
        let archives = urls.filter { ["tar", "gz", "tgz"].contains($0.pathExtension.lowercased()) }
        let builds = urls.filter { url in
            let name = url.lastPathComponent.lowercased()
            return isFolder(url) || name.hasPrefix("dockerfile") || name.hasPrefix("containerfile") || name.hasSuffix(".dockerfile")
        }
        archives.forEach { loadImages(from: $0) }
        if !archives.isEmpty { setColumn(.storage, collapsed: false) }
        if let first = builds.first {
            // A dropped folder is the project; a dropped Dockerfile builds its folder with that file.
            let options = BuildOptions(dropped: first.path)
            var command = "docker build -t " + BuildOptions.suggestedTag(for: options.context)
            if !options.dockerfile.isEmpty { command += " -f " + Command.quote(URL(fileURLWithPath: options.dockerfile).lastPathComponent) }
            openBuild(folder: options.context, command: command + " .")
        }
        return !(archives.isEmpty && builds.isEmpty) || !composeFiles.isEmpty
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openPort(_ url: URL, for target: SwitchboardResourceID) {
        NSWorkspace.shared.open(url)
        recordChange(tone: .ok, text: "Opened \(url.absoluteString)", cli: "open \(Command.quote(url.absoluteString))", target: target)
        showToast("Opened \(url.absoluteString)")
    }

    func openShell(_ container: ContainerRow) {
        openInTerminal(config.nativeCommand(["exec", "--interactive", "--tty", container.id, "/bin/sh"]), title: "Open shell in \(container.name)")
    }

    func openNodeShell(_ nodeName: String) {
        openInTerminal(config.nativeCommand(["exec", "--interactive", "--tty", nodeName, "/bin/bash"]), title: "Open shell in \(nodeName)")
    }

    /// The only shell path; `TerminalScript` quotes every argument and the working directory.
    func openInTerminal(_ command: Command, admin: Bool = false, title: String = "Open in Terminal") {
        let preview: String = if command.executable == config.container {
            (admin ? "sudo " : "") + "container " + command.arguments.map(Command.quote).joined(separator: " ")
        } else {
            TerminalScript.shellLine(command, admin: admin)
        }
        perform(title, command: Command("/usr/bin/osascript", ["-e", TerminalScript.appleScript(command, admin: admin)]), cliPreview: preview)
    }

    // MARK: Context Export

    func copyAgentContext(for containerID: String?, recentLogs: String? = nil) {
        let json = topology.agentContextJSON(for: containerID, recentLogs: recentLogs)
        copy(json)
        let label = containerID.flatMap { id in containers.first { $0.id == id }?.name } ?? "switchboard"
        showToast("Copied context JSON for \(label)")
    }
}
