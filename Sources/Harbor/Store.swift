import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UserNotifications
import HarborCore

/// What Harbor knows about the native engine.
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

/// The window's one sheet; `Store.present` swaps sheets without overlapping them.
enum SheetRoute: Identifiable {
    case run(RunOptions), pull, operation(NativeRequest), output(Job)
    case build(BuildOptions), tag(ImageRow), createNetwork, createVolume
    case commit(ContainerRow), createCluster, settings, catalog, engine
    var id: String { switch self {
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
    case .settings: "settings"
    case .catalog: "catalog"
    case .engine: "engine"
    } }
    /// Form modals with user input lock backdrop clicks so an accidental click outside never discards half-filled fields.
    var dismissesOnBackdropTap: Bool {
        switch self {
        case .output, .settings, .catalog, .engine: true
        case .run, .pull, .operation, .build, .tag, .createNetwork, .createVolume, .commit, .createCluster: false
        }
    }
}

/// Unified in-window confirmation prompt rendered cleanly over the main Harbor window.
struct ConfirmationRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    let destructive: Bool
    let action: @MainActor () -> Void
}

/// Top-level spatial lenses: Orbit (live wired topology & matrix), Artifacts (images, volumes, networks, builder & registries),
/// and Machines (Kubernetes clusters & Linux VMs).
enum HarborLens: String, CaseIterable, Identifiable {
    case orbit = "Orbit"
    case artifacts = "Artifacts"
    case machines = "Machines"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .orbit: "point.3.connected.trianglepath.dotted"
        case .artifacts: "square.3.layers.3d"
        case .machines: "server.rack"
        }
    }
}

/// Active resource sub-focus inside the Artifacts spatial lens.
enum ArtifactSection: String, CaseIterable, Identifiable {
    case images = "Images"
    case volumes = "Volumes"
    case networks = "Networks"
    case builder = "Builder"
    case registries = "Registries"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .images: "square.3.layers.3d"
        case .volumes: "externaldrive"
        case .networks: "network"
        case .builder: "hammer"
        case .registries: "lock.shield"
        }
    }
}

/// Active environment sub-focus inside the Machines spatial lens.
enum MachineSection: String, CaseIterable, Identifiable {
    case kubernetes = "Kubernetes"
    case linux = "Linux VMs"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .kubernetes: "hexagon"
        case .linux: "desktopcomputer"
        }
    }
}

/// Preferences shared by the settings window, the menu bar extra and the store.
enum Preference {
    static let menuBarExtra = "showMenuBarExtra"
    static let notifications = "notifyWhenInactive"
    /// A `GlassStyle` raw value.
    static let glassStyle = "glassStyle"
    /// A `BackdropStyle` raw value, and the custom picture's path.
    static let backdrop = "backdropStyle"
    static let backdropPicture = "backdropPicture"
    /// Whether deterministic Key Hints badges are shown for keyboard and agent control.
    static let keyHints = "showKeyHints"
    /// Whether Harbor asks GitHub once a day for the latest Apple Container release.
    static let updateCheck = "checkForUpdates"
    /// When that check last asked GitHub and what it found, so it stays daily across launches.
    static let lastUpdateCheck = "lastUpdateCheck"
    static let latestRelease = "latestRelease"
    static func enabled(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// One user-triggered command (or short sequence of commands) and its output.
@MainActor @Observable final class Job: Identifiable {
    enum Status { case running, succeeded, failed, canceled }
    let id = UUID()
    let title: String
    /// The resource this job changes; other actions on it wait until the job finishes.
    let subject: String?
    let started = Date()
    var status = Status.running
    var output = ""
    @ObservationIgnored var task: Task<Void, Never>?
    init(title: String, subject: String?) { self.title = title; self.subject = subject }
    var isRunning: Bool { status == .running }
    func cancel() { task?.cancel() }
    /// Appends a line of Harbor's own, as opposed to command output.
    func note(_ line: String) { output += (output.isEmpty || output.hasSuffix("\n") ? "" : "\n") + line + "\n" }
}

@MainActor @Observable final class Store {
    var config: RuntimeConfig
    private(set) var engine = EngineState.checking
    private(set) var containers: [ContainerRow] = []
    private(set) var images: [ImageRow] = []
    private(set) var imageError: String?
    /// What the CLI said about images it skipped while listing the rest (the CLI lists what it can read).
    private(set) var imageWarning: String?
    /// Why the last container list could not be read while the engine answered; the previous list stays shown.
    private(set) var containerError: String?
    /// Raw CLI listings of the resource pages, keyed by their arguments. A page shows its last read at once
    /// and refreshes in place, so switching pages does not make the content jump.
    private(set) var listings: [String: String] = [:]
    /// The installed CLI's version, from `container --version`; nil until read or when it cannot be read.
    private(set) var installedVersion: String?
    /// The installed version when it is older than Harbor supports (`ReleaseVersion.minimumSupported`).
    var unsupportedVersion: String? { installedVersion.flatMap { ReleaseVersion.isSupported($0) ? nil : $0 } }
    /// The newest release on GitHub, when the update check is on and has run (set by `checkForUpdate`).
    var latestRelease: InstallerPackage? = UserDefaults.standard.data(forKey: Preference.latestRelease).flatMap { try? JSONDecoder().decode(InstallerPackage.self, from: $0) }
    /// Newest first. Jobs run concurrently; only jobs on the same `subject` exclude each other.
    private(set) var jobs: [Job] = []
    /// Bumped whenever a job finishes, so views showing raw CLI listings know to read them again.
    private(set) var changeCount = 0
    /// The finished job the activity capsule reports.
    var banner: Job?
    var sheet: SheetRoute?
    /// Active in-window confirmation modal, dismissible by clicking outside or pressing Esc.
    var confirmation: ConfirmationRequest?
    /// A page another part of the app wants the window to show, such as Images after a dropped archive.
    var requestedPage: Page?
    /// Active top-level spatial lens (`Orbit`, `Artifacts` or `Machines`).
    var activeLens: HarborLens = .orbit
    /// Active section inside the `Artifacts` lens.
    var artifactSection: ArtifactSection = .images
    /// Active section inside the `Machines` lens.
    var machineSection: MachineSection = .kubernetes
    /// Whether the top-left Engine floating control cabin is open.
    var enginePopoverOpen = false
    /// Currently focused container or resource ID in Orbit.
    var selectedOrbitTarget: String?
    /// Whether the floating Command Deck (⌘K) overlay is open.
    var commandDeckOpen = false
    /// Whether the floating Activity tray is expanded (user clicked the HUD Activity pill).
    var activityExpanded = false
    /// Whether deterministic keyboard / agent keycap hints are shown on nodes and actions.
    var showKeyHints: Bool = UserDefaults.standard.object(forKey: Preference.keyHints) as? Bool ?? false {
        didSet { UserDefaults.standard.set(showKeyHints, forKey: Preference.keyHints) }
    }
    /// Containers manually marked as agent sandboxes in addition to label/heuristic detection.
    private(set) var markedAgentIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "markedAgentIDs") ?? [])
    /// Agent sandboxes currently locked under human takeover (TTL frozen).
    private(set) var takenOverIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "takenOverIDs") ?? [])
    /// Snapshot image references created via `container commit` during takeover, keyed by container ID.
    private(set) var takeoverSnapshots: [String: String] = (UserDefaults.standard.dictionary(forKey: "takeoverSnapshots") as? [String: String]) ?? [:]
    /// Cached spatial topology; rebuilt only when containers, network subnets or sandbox state actually change.
    private(set) var topology: TopologyGraph = TopologyGraph.build(containers: [])

    private func rebuildTopology() {
        var subnets: [String: String] = [:]
        if let raw = listings["network list"], let table = TextTable.parse(raw),
           let nameIdx = table.columns.firstIndex(where: { $0.contains("NAME") }),
           let subIdx = table.columns.firstIndex(where: { $0.contains("SUBNET") || $0.contains("CIDR") || $0.contains("ADDR") }) {
            for row in table.rows where row.indices.contains(nameIdx) && row.indices.contains(subIdx) {
                subnets[row[nameIdx]] = row[subIdx]
            }
        }
        let next = TopologyGraph.build(
            containers: containers,
            networkSubnets: subnets,
            markedAgentIDs: markedAgentIDs,
            takenOverIDs: takenOverIDs,
            snapshots: takeoverSnapshots
        )
        if topology != next { topology = next }
    }
    @ObservationIgnored private var presentation = 0
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var lastBackgroundRead = Date.distantPast
    @ObservationIgnored private var refreshQueued = false
    /// The CLI path `installedVersion` belongs to.
    @ObservationIgnored var versionPath = ""
    @ObservationIgnored var lastUpdateCheck = UserDefaults.standard.object(forKey: Preference.lastUpdateCheck) as? Date ?? .distantPast
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    init() {
        config = UserDefaults.standard.data(forKey: "runtime").flatMap { try? JSONDecoder().decode(RuntimeConfig.self, from: $0) } ?? RuntimeConfig()
        // No queue: AppKit posts this on the main thread and running jobs must be canceled before the app exits.
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.jobs.forEach { $0.cancel() } }
        }
        // The store outlives the window (the menu bar extra keeps showing state), so it owns the polling.
        pollTask = Task { [weak self] in await self?.poll() }
    }
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(config), forKey: "runtime")
    }
    /// Applies edited settings: persists them, clears cached listings and reconnects.
    func applySettings(_ edited: RuntimeConfig) {
        guard edited != config else { return }
        config = edited; save(); listings = [:]
        Task { await refresh() }
    }

    // MARK: Native state

    /// Reads state every 6 s while Harbor is the active app. In the background it reads only for the menu
    /// bar extra, and only every 30 s; otherwise it waits until Harbor is active again.
    private func poll() async {
        while !Task.isCancelled {
            // The release check runs beside the poll: a slow or unreachable GitHub must not hold up the state reads.
            if NSApplication.shared.isActive { await refresh(); Task { await checkForUpdate() } }
            else if Preference.enabled(Preference.menuBarExtra), Date().timeIntervalSince(lastBackgroundRead) >= 30 {
                lastBackgroundRead = Date(); await refresh()
            }
            try? await Task.sleep(for: .seconds(6))
        }
    }
    func refresh() async {
        // A request during a read may predate a change that read cannot see, so run one more pass.
        guard !refreshing else { refreshQueued = true; return }
        refreshing = true; defer { refreshing = false }
        repeat { refreshQueued = false; await readNativeState() } while refreshQueued
    }
    private func readNativeState() async {
        // Picks up a CLI installed since launch, or by a different method than the configured path assumes.
        if !FileManager.default.isExecutableFile(atPath: config.container), let found = RuntimeConfig.locate("container") { adoptCLI(found) }
        let snapshot = config
        guard FileManager.default.isExecutableFile(atPath: snapshot.container) else { return apply(.missingCLI, snapshot) }
        if versionPath != snapshot.container { await refreshVersion() }
        let list = snapshot.nativeCommand(["list", "--all", "--format", "json"])
        let output: String
        do { output = try await Runner.checked(list, timeout: 10) }
        catch {
            // One failed read is often a hiccup (a busy engine, a slow answer), not a stopped engine: ask once more
            // before the pages switch to setup and the lists are cleared.
            guard engine.isRunning, !Task.isCancelled else { return apply(.stopped(error.localizedDescription), snapshot) }
            try? await Task.sleep(for: .seconds(1))
            do { output = try await Runner.checked(list, timeout: 10) }
            catch { return apply(.stopped(error.localizedDescription), snapshot) }
        }
        // The engine answered, so it runs. A list or image read that fails keeps what was shown before.
        var rows = containers, listFailure: String?
        do { rows = try NativeParser.containers(output) } catch { listFailure = error.localizedDescription }
        var imageRows = images, imageFailure: String?, skipped: String?
        do {
            let result = try await Runner.run(snapshot.nativeCommand(["image", "list", "--format", "json"]), timeout: 10)
            let listing = try NativeParser.imageListing(output: result.output, errorOutput: result.errorOutput, status: result.status)
            imageRows = listing.rows; skipped = listing.skipped
        } catch { imageFailure = error.localizedDescription }
        apply(.running, snapshot, containers: rows, containerError: listFailure, images: imageRows, imageError: imageFailure, imageWarning: skipped)
    }
    /// Publishes a read unless the settings changed meanwhile. Unchanged values are not reassigned,
    /// so the 6-second poll does not redraw views that have nothing new to show.
    private func apply(_ state: EngineState, _ snapshot: RuntimeConfig, containers rows: [ContainerRow] = [], containerError listFailure: String? = nil,
                       images imageRows: [ImageRow] = [], imageError failure: String? = nil, imageWarning warning: String? = nil) {
        guard config == snapshot else { return }
        // Read what the other pages show as soon as the engine is up, so none of them opens empty.
        if state == .running && engine != .running { Task { await prefetchPages() } }
        if engine != state { engine = state }
        if containers != rows { containers = rows; rebuildTopology() }
        if containerError != listFailure { containerError = listFailure }
        if images != imageRows { images = imageRows }
        if imageError != failure { imageError = failure }
        // A failed read keeps the previous rows, and with them the previous warning.
        if failure == nil, imageWarning != warning { imageWarning = warning }
    }
    /// Points Harbor at a newly found CLI.
    func adoptCLI(_ path: String) {
        guard config.container != path else { return }
        config.container = path; save()
    }
    /// Reads the CLI's version; `--version` answers whether or not the engine runs. Read when the path changes and
    /// whenever the engine comes up, since updating Apple Container means restarting it.
    func refreshVersion() async {
        let path = config.container
        versionPath = path
        let output = try? await Runner.checked(config.nativeCommand(["--version"]), timeout: 10)
        let version = output.flatMap(ReleaseVersion.cli)
        guard config.container == path, installedVersion != version else { return }
        installedVersion = version
    }
    func read(_ arguments: [String], timeout: TimeInterval = 20) async throws -> String {
        try await Runner.checked(config.nativeCommand(arguments), timeout: timeout)
    }
    func listing(_ arguments: [String]) -> String? { listings[arguments.joined(separator: " ")] }
    /// Reads a resource listing into `listings`, leaving it untouched when nothing changed.
    func readListing(_ arguments: [String]) async throws {
        let snapshot = config
        let text = try await read(arguments, timeout: 15)
        let key = arguments.joined(separator: " ")
        guard config == snapshot, listings[key] != text else { return }
        listings[key] = text
        if key == "network list" { rebuildTopology() }
    }
    /// One quiet pass over every page's data; failures are left for the page itself to show.
    private func prefetchPages() async {
        await refreshVersion()
        for page in Page.allCases where !page.listing.isEmpty { try? await readListing(page.listing) }
    }

    // MARK: Jobs

    var runningJobs: [Job] { jobs.filter { $0.isRunning } }
    func isBusy(_ subject: String) -> Bool { jobs.contains { $0.subject == subject && $0.isRunning } }

    /// The one path for user-triggered work. The job runs in the background; its output is kept for the
    /// Activity list and shown in a sheet right away only when `showOutput` (logs, reports, raw commands).
    @discardableResult
    func run(_ title: String, subject: String? = nil, showOutput: Bool = false, _ work: @escaping @MainActor (Job) async throws -> Void) -> Job? {
        if let subject, isBusy(subject) { return nil }
        let job = Job(title: title, subject: subject)
        jobs.insert(job, at: 0)
        if jobs.count > 40 { jobs.removeLast(jobs.count - 40) }
        if showOutput { present(.output(job)) }
        job.task = Task { [self] in
            do { try await work(job); if job.output.isEmpty { job.output = "Done." }; job.status = .succeeded }
            catch {
                let canceled = Task.isCancelled
                job.note(error is CancellationError ? "Canceled." : error.localizedDescription)
                job.status = canceled ? .canceled : .failed
            }
            finished(job, showOutput: showOutput)
            await refresh()
        }
        return job
    }
    @discardableResult
    func perform(_ title: String, command: Command, subject: String? = nil, showOutput: Bool = false, timeout: TimeInterval = 120) -> Job? {
        run(title, subject: subject, showOutput: showOutput) { [self] job in try await stream(command, into: job, timeout: timeout) }
    }
    /// Runs `command` inside a job, appending its output as it arrives; a nonzero exit fails the job.
    func stream(_ command: Command, into job: Job, timeout: TimeInterval) async throws {
        let (chunks, sink) = AsyncStream.makeStream(of: String.self)
        let reader = Task { for await chunk in chunks { job.output += chunk } }
        let result: CommandResult
        do { result = try await Runner.run(command, timeout: timeout) { sink.yield($0) } }
        catch { sink.finish(); await reader.value; throw error }
        sink.finish(); await reader.value
        guard result.status == 0 else { throw HarborError.message("Exited with code \(result.status).") }
    }
    private func finished(_ job: Job, showOutput: Bool) {
        changeCount += 1
        notifyIfInactive(job)
        switch job.status {
        case .failed:
            banner = job
        case .succeeded where !(showOutput && isShowing(job)):
            banner = job
            Task { try? await Task.sleep(for: .seconds(4)); if banner === job { banner = nil } }
        default:
            break
        }
    }

    func collapseActivity() {
        activityExpanded = false
    }
    func toggleActivity() {
        let next = !activityExpanded
        commandDeckOpen = false
        enginePopoverOpen = false
        activityExpanded = next
    }
    func toggleEnginePopover() {
        let next = !enginePopoverOpen
        commandDeckOpen = false
        activityExpanded = false
        enginePopoverOpen = next
    }
    func clearFinishedJobs() { jobs.removeAll { !$0.isRunning }; banner = nil }
    /// A job that ends while Harbor is in the background posts a notification, if it failed or took a while.
    private func notifyIfInactive(_ job: Job) {
        guard !NSApplication.shared.isActive, Preference.enabled(Preference.notifications), job.status != .canceled,
              job.status == .failed || Date().timeIntervalSince(job.started) >= 5 else { return }
        let content = UNMutableNotificationContent()
        content.title = job.status == .failed ? "\(job.title) failed" : "\(job.title) finished"
        content.body = job.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        Task {
            // macOS asks once; after that this returns the person's choice.
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }

    // MARK: Sheets (rendered inside the unified Spatial Modal overlay)

    func present(_ route: SheetRoute) {
        presentation += 1
        commandDeckOpen = false
        enginePopoverOpen = false
        confirmation = nil
        collapseActivity()
        sheet = route
    }
    func dismissSheet() {
        presentation += 1
        sheet = nil
    }
    func confirm(title: String, message: String, confirmTitle: String, destructive: Bool = true, action: @escaping @MainActor () -> Void) {
        commandDeckOpen = false
        enginePopoverOpen = false
        collapseActivity()
        confirmation = ConfirmationRequest(title: title, message: message, confirmTitle: confirmTitle, destructive: destructive, action: action)
    }
    func dismissConfirmation() {
        confirmation = nil
    }
    func openCommandDeck() {
        sheet = nil
        confirmation = nil
        enginePopoverOpen = false
        collapseActivity()
        commandDeckOpen = true
    }
    func toggleCommandDeck() {
        if commandDeckOpen { commandDeckOpen = false }
        else { openCommandDeck() }
    }
    private func isShowing(_ job: Job) -> Bool {
        if case .output(let shown)? = sheet { return shown === job }
        return false
    }

    // MARK: Engine, containers and images

    func startEngine() { perform("Start engine", command: config.nativeCommand(["system", "start", "--enable-kernel-install"]), subject: "engine", timeout: 600) }
    func stopEngine() { perform("Stop engine", command: config.nativeCommand(["system", "stop"]), subject: "engine", timeout: 300) }
    /// Stops and starts the engine, which then reads config.toml again (`[container.dns]`, for one).
    func restartEngine() {
        let snapshot = config
        run("Restart engine", subject: "engine") { [self] job in
            try await stream(snapshot.nativeCommand(["system", "stop"]), into: job, timeout: 300)
            try await stream(snapshot.nativeCommand(["system", "start", "--enable-kernel-install"]), into: job, timeout: 600)
        }
    }
    func start(_ container: ContainerRow) { perform("Start \(container.name)", command: config.nativeCommand(["start", container.id]), subject: container.id) }
    func stop(_ container: ContainerRow) { perform("Stop \(container.name)", command: config.nativeCommand(["stop", container.id]), subject: container.id) }
    func restart(_ container: ContainerRow) {
        let snapshot = config
        run("Restart \(container.name)", subject: container.id) { [self] job in
            try await stream(snapshot.nativeCommand(["stop", container.id]), into: job, timeout: 120)
            try await stream(snapshot.nativeCommand(["start", container.id]), into: job, timeout: 120)
        }
    }
    /// Deletes a container, stopping it first when it is running.
    func delete(_ container: ContainerRow) {
        let snapshot = config
        run("Delete \(container.name)", subject: container.id) { [self] job in
            if container.running { try await stream(snapshot.nativeCommand(["stop", container.id]), into: job, timeout: 120) }
            try await stream(snapshot.nativeCommand(["delete", container.id]), into: job, timeout: 120)
        }
    }
    func runContainer(_ options: RunOptions) throws {
        let arguments = try options.arguments()
        perform("Run \(options.image.trimmingCharacters(in: .whitespaces))", command: config.nativeCommand(arguments), timeout: 1800)
    }
    /// A new image from the container's filesystem (`container commit`).
    func commit(_ container: ContainerRow, as reference: String) throws {
        let arguments = try ContainerCommit.arguments(container: container.id, reference: reference)
        perform("Commit \(container.name) to \(reference)", command: config.nativeCommand(arguments), subject: container.id, timeout: 3600)
    }
    /// The container's filesystem as a tar archive.
    func export(_ container: ContainerRow) {
        let panel = NSSavePanel(); panel.title = "Export \(container.name)’s Filesystem"
        panel.nameFieldStringValue = container.name + ".tar"; panel.allowedContentTypes = [.tarArchive]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("Export \(container.name)", command: config.nativeCommand(["export", "--output", url.path, container.id]), subject: container.id, timeout: 3600)
    }
    func pull(_ reference: String) { perform("Pull \(reference)", command: config.nativeCommand(["image", "pull", reference]), subject: "image " + reference, timeout: 1800) }
    func delete(_ image: ImageRow) { perform("Delete \(image.reference)", command: config.nativeCommand(["image", "delete", image.reference]), subject: "image " + image.reference) }
    func build(_ options: BuildOptions) throws {
        let arguments = try options.arguments()
        perform("Build \(BuildOptions.entries(options.tags).first ?? "image")", command: config.nativeCommand(arguments), subject: "build " + options.context, timeout: 3600)
    }
    func tag(_ image: ImageRow, as target: String) {
        perform("Tag \(target)", command: config.nativeCommand(["image", "tag", image.reference, target]), subject: "image " + target)
    }
    func push(_ image: ImageRow) {
        perform("Push \(image.reference)", command: config.nativeCommand(["image", "push", "--progress", "plain", image.reference]), subject: "image " + image.reference, timeout: 3600)
    }
    func save(_ images: [ImageRow]) {
        let panel = NSSavePanel(); panel.title = "Save Images as Archive"
        panel.nameFieldStringValue = (images.count == 1 ? images[0].repository.split(separator: "/").last.map(String.init) ?? "image" : "images") + ".tar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform("Save \(images.count == 1 ? images[0].reference : "\(images.count) images")",
                command: config.nativeCommand(["image", "save", "--output", url.path] + images.map(\.reference)), timeout: 3600)
    }
    func loadImages() {
        let panel = NSOpenPanel(); panel.title = "Load Image Archives"; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.tarArchive, .gzip, .data]
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { loadImages(from: $0) }
    }
    func loadImages(from archive: URL) {
        perform("Load \(archive.lastPathComponent)", command: config.nativeCommand(["image", "load", "--input", archive.path]), timeout: 3600)
    }
    /// The image's configuration and manifests, as indented JSON in the output sheet.
    func inspect(_ image: ImageRow) {
        let snapshot = config
        run("Inspect \(image.reference)", showOutput: true) { job in
            job.output = JSONText.pretty(try await Runner.checked(snapshot.nativeCommand(["image", "inspect", image.reference]), timeout: 30))
        }
    }
    func pruneImages(all: Bool) {
        perform(all ? "Remove unused images" : "Remove dangling images", command: config.nativeCommand(["image", "prune"] + (all ? ["--all"] : [])), showOutput: true, timeout: 600)
    }
    func createNetwork(_ options: NetworkOptions) throws {
        perform("Create network \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "network " + options.name)
    }
    func createVolume(_ options: VolumeOptions) throws {
        perform("Create volume \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "volume " + options.name)
    }
    /// Pulls the node image and boots every node, which takes minutes; the output streams into the job.
    func createCluster(_ options: ClusterOptions) throws {
        perform("Create cluster \(options.name)", command: config.nativeCommand(try options.arguments()), subject: "cluster " + options.name, timeout: 3600)
    }
    /// Names from a `--quiet` listing (`network list -q`, `volume list -q`); empty when the read fails.
    func names(_ listing: [String]) async -> [String] {
        guard let text = try? await read(listing + ["--quiet"], timeout: 10) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: Container files

    func download(_ path: String, from container: ContainerRow) {
        let panel = NSOpenPanel(); panel.title = "Choose Where to Save \(URL(fileURLWithPath: path).lastPathComponent)"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.prompt = "Save Here"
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
    /// A failure found before anything ran, shown like any other failed job.
    func report(_ title: String, _ error: Error) {
        run(title) { _ in throw error }
    }

    // MARK: Dropped files

    /// Routes files dropped on the window: image archives are loaded and a build context or Dockerfile
    /// opens the Build Image form. Returns false when nothing matched.
    @discardableResult
    func open(_ urls: [URL]) -> Bool {
        let archives = urls.filter { ["tar", "gz", "tgz"].contains($0.pathExtension.lowercased()) }
        let builds = urls.filter { url in
            let name = url.lastPathComponent.lowercased()
            return isFolder(url) || name.hasPrefix("dockerfile") || name.hasPrefix("containerfile") || name.hasSuffix(".dockerfile")
        }
        archives.forEach { loadImages(from: $0) }
        if !archives.isEmpty { requestedPage = .images }
        if let first = builds.first { present(.build(BuildOptions(dropped: first.path))) }
        return !(archives.isEmpty && builds.isEmpty)
    }
    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Terminal, Finder and clipboard

    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    func openShell(_ container: ContainerRow) {
        openInTerminal(config.nativeCommand(["exec", "--interactive", "--tty", container.id, "/bin/sh"]), title: "Open shell in \(container.name)")
    }
    /// The only shell path; `TerminalScript` quotes every argument and the working directory.
    func openInTerminal(_ command: Command, admin: Bool = false, title: String = "Open in Terminal") {
        perform(title, command: Command("/usr/bin/osascript", ["-e", TerminalScript.appleScript(command, admin: admin)]))
    }

    // MARK: Spatial Orbit, Sandbox Takeover & Command Deck

    private func persistSandboxState() {
        UserDefaults.standard.set(Array(markedAgentIDs), forKey: "markedAgentIDs")
        UserDefaults.standard.set(Array(takenOverIDs), forKey: "takenOverIDs")
        UserDefaults.standard.set(takeoverSnapshots, forKey: "takeoverSnapshots")
        rebuildTopology()
    }

    func toggleAgentMark(_ container: ContainerRow) {
        if markedAgentIDs.contains(container.id) {
            markedAgentIDs.remove(container.id)
            takenOverIDs.remove(container.id)
        } else {
            markedAgentIDs.insert(container.id)
        }
        persistSandboxState()
    }

    /// Takes human ownership of an agent sandbox: locks lease / freezes Harbor TTL and optionally commits a snapshot image.
    func takeOver(_ container: ContainerRow, createSnapshot: Bool = false) {
        markedAgentIDs.insert(container.id)
        takenOverIDs.insert(container.id)
        persistSandboxState()
        activeLens = .orbit
        selectedOrbitTarget = container.id
        if createSnapshot {
            let stamp = Int(Date().timeIntervalSince1970)
            let safeName = container.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            let reference = "local/\(safeName.isEmpty ? "sandbox" : safeName):takeover-\(stamp)"
            takeoverSnapshots[container.id] = reference
            persistSandboxState()
            do { try commit(container, as: reference) } catch { report("Snapshot \(container.name)", error) }
        } else {
            recordNote("Took over sandbox \(container.name) (TTL frozen)", subject: container.id)
        }
    }

    /// Releases human takeover lock and copies a structured handoff JSON bundle for the agent.
    func releaseTakeover(_ container: ContainerRow, recentLogs: String? = nil) {
        takenOverIDs.remove(container.id)
        persistSandboxState()
        let bundle = topology.agentContextJSON(for: container.id, recentLogs: recentLogs)
        copy(bundle)
        recordNote("Released \(container.name) to agent (context copied)", subject: container.id)
    }

    /// Copies a deterministic JSON diagnostic bundle for a container or the whole topology.
    func copyAgentContext(for containerID: String?, recentLogs: String? = nil) {
        let json = topology.agentContextJSON(for: containerID, recentLogs: recentLogs)
        copy(json)
        let label = containerID.flatMap { id in containers.first { $0.id == id }?.name } ?? "topology"
        recordNote("Copied structured context for \(label)")
    }

    /// Commits a real point-in-time OCI image snapshot of an agent sandbox via `container commit`.
    func snapshotSandbox(_ container: ContainerRow) {
        let stamp = Int(Date().timeIntervalSince1970)
        let safeName = container.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let reference = "local/\(safeName.isEmpty ? "sandbox" : safeName):snap-\(stamp)"
        takeoverSnapshots[container.id] = reference
        persistSandboxState()
        do { try commit(container, as: reference) } catch { report("Snapshot \(container.name)", error) }
    }

    /// Jumps to the first active agent sandbox in Orbit.
    func focusFirstSandbox() {
        activeLens = .orbit
        if let sb = topology.workloads.first(where: \.isSandbox) {
            selectedOrbitTarget = sb.id
        }
    }

    /// Records a lightweight local event (snapshot, context copy) in the Activity list & capsule.
    func recordNote(_ title: String, subject: String? = nil) {
        let job = Job(title: title, subject: subject)
        job.output = title
        job.status = .succeeded
        jobs.insert(job, at: 0)
        if jobs.count > 40 { jobs.removeLast(jobs.count - 40) }
        banner = job
        Task { try? await Task.sleep(for: .seconds(4)); if banner === job { banner = nil } }
    }

    /// Executes an inline Command Deck string via `CommandDeckParser` (argv array only, never a shell).
    func executeInlineCommand(_ raw: String) {
        let intent = CommandDeckParser.parse(raw)
        switch intent {
        case .run(let arguments, let image):
            perform("Run \(image)", command: config.nativeCommand(arguments), timeout: 1800)
        case .pull(let reference):
            pull(reference)
        case .takeover(let name):
            if let target = containers.first(where: { $0.name.localizedCaseInsensitiveContains(name) || $0.id == name }) {
                activeLens = .orbit
                selectedOrbitTarget = target.id
                snapshotSandbox(target)
            } else {
                recordNote("No container matching \(name)")
            }
        case .exec(let name, let shell):
            if let target = containers.first(where: { $0.name.localizedCaseInsensitiveContains(name) || $0.id == name }) {
                openInTerminal(config.nativeCommand(["exec", "--interactive", "--tty", target.id] + shell), title: "Exec in \(target.name)")
            } else {
                recordNote("No container matching \(name)")
            }
        case .native(let arguments):
            perform("container " + arguments.prefix(2).joined(separator: " "), command: config.nativeCommand(arguments), showOutput: true)
        case .search:
            break
        }
    }
}
