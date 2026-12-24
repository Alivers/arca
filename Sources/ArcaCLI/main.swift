import Foundation
import ArcaCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// The `arca` command (see `ArcaCLI`), and Arca's Terminal `docker` when linked under that name (see
// `DockerCommand`), which runs docker command lines on Apple Container. Arguments go to `container` as argv, never
// through a shell.

let environment = ProcessInfo.processInfo.environment
let invokedAs = URL(fileURLWithPath: CommandLine.arguments.first ?? ArcaCLI.name).lastPathComponent
let arguments = Array(CommandLine.arguments.dropFirst())
let container = environment["ARCA_CONTAINER"].flatMap { $0.isEmpty ? nil : $0 } ?? RuntimeConfig.find("container")
let dockerMode = invokedAs == "docker" || DockerCommand.legacyHelperNames.contains(invokedAs)

/// Arca's in-app update: after the app has replaced its own bundle, it starts this helper from the new bundle and
/// quits. The helper waits for that process to exit (at most a minute), then opens the app again with `open`.
/// Not a user command: the name starts with `__` and `usage` doesn't list it.
if arguments.first == ArcaCLI.relaunchCommand, !dockerMode {
    guard arguments.count == 3, let pid = pid_t(arguments[1]), pid > 1, arguments[2].hasSuffix(".app") else { exit(64) }
    var waited = 0
    while waited < 600, kill(pid, 0) == 0 || errno == EPERM { usleep(100_000); waited += 1 }
    let cArgs = ["/usr/bin/open", arguments[2]].map { strdup($0) } + [nil]
    execv("/usr/bin/open", cArgs)
    exit(127)
}

func say(_ message: String) {
    FileHandle.standardError.write(Data(((dockerMode ? "docker (Arca): " : "arca: ") + message + "\n").utf8))
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    say(message)
    exit(code)
}

func show(_ argv: [String]) {
    FileHandle.standardError.write(Data(("→ container " + argv.map(Command.quote).joined(separator: " ") + "\n").utf8))
}

/// Replaces this process, so the terminal, signals and exit status belong to the command.
func exec(_ executable: String, _ argv: [String]) -> Never {
    let cArgs = argv.map { strdup($0) } + [nil]
    execv(executable, cArgs)
    fail("could not run \(executable): \(String(cString: strerror(errno)))", code: 127)
}

/// Runs one command in the foreground and returns its exit status. `posix_spawn` rather than `Process`: `Process`
/// starts the child in a process group of its own, where Ctrl-C never reaches it and a terminal progress display
/// (which changes terminal modes) would be stopped with SIGTTOU. A spawned child stays in this terminal's group.
func run(_ executable: String, _ argv: [String]) -> Int32 {
    let cArgs = argv.map { strdup($0) } + [nil]
    let cEnv = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
    defer { (cArgs + cEnv).forEach { free($0) } }
    var pid = pid_t()
    let spawned = withSpawnAttributes { posix_spawn(&pid, executable, nil, $0, cArgs, cEnv) }
    guard spawned == 0 else { fail("could not run \(executable): \(String(cString: strerror(spawned)))", code: 127) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { fail("lost track of \(executable): \(String(cString: strerror(errno)))") }
    }
    // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift doesn't import as macros.
    let killedBy = status & 0x7f
    return killedBy == 0 ? (status >> 8) & 0xff : 128 + killedBy
}

/// Calls `body` with spawn attributes that give the child an empty signal mask and default SIGINT/SIGTERM
/// handling. Without them a child spawned from a Swift concurrency thread inherits that thread's mask, where every
/// signal is blocked, so Ctrl-C and SIGTERM never reach it.
#if canImport(Darwin)
typealias SpawnAttributes = posix_spawnattr_t?   // an opaque pointer on Darwin
#else
typealias SpawnAttributes = posix_spawnattr_t
#endif
func withSpawnAttributes<T>(_ body: (UnsafePointer<SpawnAttributes>) -> T) -> T {
    #if canImport(Darwin)
    var attributes: SpawnAttributes = nil
    #else
    var attributes = SpawnAttributes()
    #endif
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var empty = sigset_t(), defaults = sigset_t()
    sigemptyset(&empty)
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGINT)
    sigaddset(&defaults, SIGTERM)
    posix_spawnattr_setsigmask(&attributes, &empty)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
    return body(&attributes)
}

// MARK: docker

/// Reads one of `container`'s JSON lists, or stops with what went wrong.
func readList(_ arguments: [String]) async -> String {
    do {
        return try await Runner.checked(RuntimeConfig(container: container).nativeCommand(arguments), timeout: 20)
    } catch {
        fail("could not read Apple Container: \(error.localizedDescription) Is the engine running (container system start)?")
    }
}

func readContainers() async -> [ContainerRow] {
    do { return try NativeParser.containers(await readList(["list", "--all", "--format", "json"])) }
    catch { fail(error.localizedDescription) }
}

/// Prints a listing; an empty one (`ps -q` with nothing running) prints nothing, not an empty line.
func printListing(_ text: String) {
    guard !text.isEmpty else { return }
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

/// Runs `container` commands in order in this terminal's process group, stopping at the first failure.
func runSteps(_ commands: [[String]], quiet: Bool) -> Never {
    signal(SIGINT) { _ in }
    for command in commands {
        if !quiet { show(command) }
        let status = run(container, ["container"] + command)
        if status != 0 { exit(status) }
    }
    exit(0)
}

/// Arca's `docker`: answers what it does itself (build, ps, images, port, inspect, several starts) and exits, or
/// returns the `arca` arguments the docker command stands for, and whether they differ from what was typed.
/// `dryRun` and `quiet` are `arca -n`/`-q` before `arca docker …`: what this runs itself is only printed, or not
/// announced.
func docker(_ arguments: [String], dryRun: Bool = false, quiet: Bool = false) async -> (arguments: [String], translated: Bool) {
    /// `-n`: print the `container` commands instead of running them.
    func printOnly(_ commands: [[String]]) -> Never {
        commands.forEach { print("container " + $0.map(Command.quote).joined(separator: " ")) }
        exit(0)
    }
    let route: DockerCommand.Route
    do {
        route = try DockerCommand.route(arguments, folder: FileManager.default.currentDirectoryPath, environment: environment)
    } catch {
        fail(error.localizedDescription, code: 125)
    }
    switch route {
    case .help:
        print(DockerCommand.usage)
        exit(0)
    case .text(let text):
        print(text)
        exit(0)
    case .arca(let args, let notes):
        if !quiet { notes.forEach(say) }
        return (args, args != arguments)
    case .steps(let commands):
        if dryRun { printOnly(commands) }
        runSteps(commands, quiet: quiet)
    case .restart(let flags, let names):
        let commands = DockerCommand.restartCommands(stop: flags, names: names)
        if dryRun { printOnly(commands) }
        // Read each container's create options first: stopping one run with --rm would delete it.
        let status = try? await Runner.checked(RuntimeConfig(container: container).nativeCommand(["system", "status", "--format", "json"]), timeout: 20)
        if let appRoot = status.flatMap({ try? SystemStatusInfo.parse($0) })?.appRoot, !appRoot.isEmpty {
            let removing = names.filter {
                DockerCommand.autoRemoves(optionsJSON: FileManager.default.contents(atPath: DockerCommand.createOptionsPath(appRoot: appRoot, id: $0)))
            }
            if let refusal = DockerCommand.restartRefusal(autoRemoving: removing) { fail(refusal) }
        }
        runSteps(commands, quiet: quiet)
    case .confirm(let question, let command):
        if dryRun { printOnly([command]) }
        guard isatty(STDIN_FILENO) == 1 else { fail("not a terminal, so nothing was deleted; pass -f to prune without asking.") }
        FileHandle.standardOutput.write(Data((question + "\nAre you sure you want to continue? [y/N] ").utf8))
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else { exit(0) }
        if !quiet { show(command) }
        exec(container, ["container"] + command)
    case .ps(let ps):
        if !quiet { ps.notes.forEach(say) }
        printListing(ps.render(await readContainers()))
        exit(0)
    case .images(let images):
        let result: CommandResult
        do {
            result = try await Runner.run(RuntimeConfig(container: container).nativeCommand(["image", "list", "--format", "json"]), timeout: 20)
        } catch {
            fail("could not read Apple Container: \(error.localizedDescription) Is the engine running (container system start)?")
        }
        let listing: (rows: [ImageRow], skipped: String?)
        do { listing = try NativeParser.imageListing(output: result.output, errorOutput: result.errorOutput, status: result.status) }
        catch { fail(error.localizedDescription) }
        if let skipped = listing.skipped { say(skipped) }
        printListing(images.render(listing.rows, containers: await readContainers()))
        exit(0)
    case .port(let name, let privatePort):
        guard let row = await readContainers().first(where: { $0.id == name }) else { fail("No such container: \(name)") }
        do { printListing(try DockerPort.render(row, privatePort: privatePort)) } catch { fail(error.localizedDescription) }
        exit(0)
    case .inspect(let names):
        let containers = Set(await readContainers().map(\.id))
        do { return (try DockerCommand.inspectArguments(names, containers: containers), true) }
        catch { fail(error.localizedDescription, code: 125) }
    case .build(let line):
        if !quiet { line.notes.forEach(say) }
        let build = line.options.commandArguments()
        let pushes = line.options.pushArguments()
        if dryRun { printOnly([build] + pushes) }
        if !quiet { show(build) }
        if pushes.isEmpty { exec(container, ["container"] + build) }
        // The build and pushes run as children in this terminal's process group, so Ctrl-C reaches them; this
        // process only waits (a caught signal goes back to its default in the child).
        signal(SIGINT) { _ in }
        var status = run(container, ["container"] + build)
        for push in pushes where status == 0 {
            if !quiet { show(push) }
            status = run(container, ["container"] + push)
        }
        exit(status)
    }
}

/// What `arca` is asked to do: the arguments as typed, or what a docker command line stands for.
var cliArguments = arguments
var dockerTranslated = false
if dockerMode {
    (cliArguments, dockerTranslated) = await docker(arguments)
} else if let split = ArcaCLI.dockerArguments(arguments) {
    let translated = await docker(split.docker, dryRun: split.globals.contains { $0 == "-n" || $0 == "--dry-run" },
                                  quiet: split.globals.contains { $0 == "-q" || $0 == "--quiet" })
    cliArguments = split.globals + translated.arguments
    dockerTranslated = translated.translated
}

// MARK: arca

#if canImport(SQLite3)
/// The app's stats history (`ARCA_STATS_DB` points elsewhere, as for the app).
let statsURL = environment["ARCA_STATS_DB"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? StatsDatabase.defaultURL()
#endif

/// `--memory auto`: the 7-day peak of containers that had this name.
func memoryAdvice(_ name: String) -> MemoryAdvice.Resolution? {
    #if canImport(SQLite3)
    let window: TimeInterval = 7 * 86_400
    guard let reader = StatsHistoryReader(url: statsURL) else { return nil }
    let stored = reader.memoryPeak(containerID: name, since: Date().addingTimeInterval(-window))
    return MemoryAdvice.resolve(peakBytes: stored?.peak, limitBytes: stored?.limit, window: window)
    #else
    return nil
    #endif
}

let invocation: ArcaCLI.Invocation
do {
    invocation = try ArcaCLI.route(cliArguments, defaults: CLIDefaults.load(environment: environment), environment: environment,
                                   memoryAdvisor: memoryAdvice)
} catch {
    fail(error.localizedDescription, code: 125)
}
let globals = invocation.globals
if !globals.quiet { invocation.notes.forEach(say) }

func prune(_ options: PruneOptions) async -> Never {
    let inventory: PruneInventory
    do {
        inventory = try await PruneInventory.read(RuntimeConfig(container: container))
    } catch {
        fail("could not read Apple Container: \(error.localizedDescription) Is the engine running (container system start)?")
    }
    var history: [String: Date] = [:]
    #if canImport(SQLite3)
    if options.olderThan != nil {
        history = StatsDatabase.lastActivity(url: statsURL)
    }
    #endif
    let plan = PrunePlan.make(overview: inventory.overview, containers: inventory.containers, volumes: inventory.volumes,
                              options: options, lastActive: inventory.lastActive(history: history),
                              imageHold: PrunePlan.imageHold(clusters: inventory.clusters))
    print(plan.report())
    guard !plan.isEmpty else { exit(0) }
    if globals.dryRun {
        plan.commands.forEach { print("container " + $0.map(Command.quote).joined(separator: " ")) }
        exit(0)
    }
    if !options.force {
        guard isatty(STDIN_FILENO) == 1 else { fail("not a terminal, so nothing was deleted; pass -f to prune without asking.") }
        FileHandle.standardOutput.write(Data("Delete these? [y/N] ".utf8))
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else { print("Nothing deleted."); exit(0) }
    }
    fflush(stdout)
    signal(SIGINT) { _ in }
    for command in plan.commands {
        if !globals.quiet { show(command) }
        let status = run(container, ["container"] + command)
        if status != 0 { fail("stopped: container \(command.first ?? "") failed with status \(status).", code: status) }
    }
    exit(0)
}

// MARK: image slim

/// Ctrl-C presses during `image slim`'s saves and loads. Set from the signal handler.
nonisolated(unsafe) var slimInterrupts: sig_atomic_t = 0

func imageSlim(_ options: ImageSlimOptions) async -> Never {
    let config = RuntimeConfig(container: container)
    @Sendable func json(_ args: [String]) async -> String? { try? await Runner.checked(config.nativeCommand(args), timeout: 20) }
    let images: [ImageRow], containers: [ContainerRow], unlisted: String?
    do {
        let listing = try await Runner.run(config.nativeCommand(["image", "list", "--format", "json"]), timeout: 60)
        let read = try NativeParser.imageListing(output: listing.output, errorOutput: listing.errorOutput, status: listing.status)
        unlisted = read.skipped
        images = read.rows
        containers = try NativeParser.containers(try await Runner.checked(config.nativeCommand(["list", "--all", "--format", "json"]), timeout: 20))
    } catch {
        fail("could not read Apple Container: \(error.localizedDescription) Is the engine running (container system start)?")
    }
    async let statusJSON = json(["system", "status", "--format", "json"])
    async let clusterJSON = json(["cluster", "list", "--format", "json"])
    let appRoot = await statusJSON.flatMap { try? SystemStatusInfo.parse($0) }?.appRoot ?? ""
    let clusters = await clusterJSON.flatMap { try? NativeParser.clusters($0) }
    var plan = ImageSlimPlan.make(images: images, containers: containers, options: options,
                                  snapshotBytes: { ImageSnapshotSizes.bytes(appRoot: appRoot, digestHex: $0) },
                                  imageHold: PrunePlan.imageHold(clusters: clusters))
    plan.unlistedNote = unlisted
    print(plan.report())
    guard !plan.isEmpty else { exit(plan.refusal == nil && !plan.hasMissing ? 0 : 1) }

    // Each archive goes in a fresh private folder; the engine writes and reads it as this user.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arca-slim-" + UUID().uuidString, isDirectory: true)
    let commands = plan.commands { folder.appendingPathComponent("image-\($0).tar").path }
    if globals.dryRun {
        commands.forEach { print("container " + $0.map(Command.quote).joined(separator: " ")) }
        exit(0)
    }
    let free = DiskStorageScanner.hostDiskCapacity(for: URL(fileURLWithPath: appRoot.isEmpty ? NSTemporaryDirectory() : appRoot))?.availableBytes
    if let problem = plan.spaceProblem(availableBytes: free) { fail("nothing changed: \(problem).") }
    if !options.force {
        guard isatty(STDIN_FILENO) == 1 else { fail("not a terminal, so nothing was changed; pass -f to slim without asking.") }
        FileHandle.standardOutput.write(Data("Slim these? [y/N] ".utf8))
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else { print("Nothing changed."); exit(0) }
    }
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
        fail("could not create \(folder.path): \(error.localizedDescription)")
    }
    // The plan goes out before any command output, also when stdout is a pipe.
    fflush(stdout)
    // Ctrl-C reaches the running save or load (same process group); this process notes it and stops after that step.
    signal(SIGINT) { _ in slimInterrupts += 1 }
    var failed: [String] = []
    var slimmed = 0
    for (index, entry) in plan.entries.enumerated() {
        let save = commands[2 * index], load = commands[2 * index + 1]
        let archive = folder.appendingPathComponent("image-\(index).tar")
        defer { try? FileManager.default.removeItem(at: archive) }
        if !globals.quiet { show(save) }
        // A failed save or load leaves the image as it was: the tag only moves once load succeeds.
        var step = "save"
        var status = run(container, ["container"] + save)
        if status == 0 {
            if !globals.quiet { show(load) }
            step = "load"
            status = run(container, ["container"] + load)
        }
        if status == 0 { slimmed += 1 } else {
            failed.append(entry.name)
            say("\(entry.name) is unchanged (container image \(step) failed with status \(status)).")
        }
        // Ctrl-C (or another signal) stops the run before the next image.
        if slimInterrupts > 0 || status > 128 { break }
    }
    // Not a `defer`: every way out of this function is `exit`, which skips it.
    try? FileManager.default.removeItem(at: folder)
    if slimInterrupts > 0 || failed.count + slimmed < plan.entries.count {
        // Interrupted: nothing is deleted. The images slimmed so far work as they are; their dropped platforms stay
        // on disk as untagged images until a prune.
        let done = slimmed == 0 ? "nothing was slimmed" : "slimmed \(slimmed) of \(plan.entries.count)"
        let rest = slimmed == 0 ? "" : "; container image prune frees their space (it deletes every untagged image)"
        fail("interrupted: \(done), and nothing was pruned\(rest).", code: 130)
    }
    guard slimmed > 0 else { fail("nothing was slimmed.") }
    let prune = commands[commands.count - 1]
    if !globals.quiet { show(prune) }
    let status = run(container, ["container"] + prune)
    if status != 0 { fail("container image prune failed with status \(status); the images are slimmed, but the space is only freed once it runs.", code: status) }
    if !failed.isEmpty { fail("slimmed \(slimmed) of \(plan.entries.count); unchanged: \(DiskOverview.formatItemList(failed)).") }
    exit(plan.hasMissing ? 1 : 0)
}

// MARK: stats and usage

func write(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

func localTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: date)
}

/// Names of running containers, or nil when the engine can't be read.
func runningContainers() async -> Set<String>? {
    guard let json = try? await Runner.checked(RuntimeConfig(container: container).nativeCommand(["list", "--format", "json"]), timeout: 15),
          let rows = try? NativeParser.containers(json) else { return nil }
    return Set(rows.filter(\.running).map(\.id))
}

/// `memory.peak` and `pids.peak` of each running container in `ids` (`container exec … cat`).
func cgroupPeaks(_ ids: [String]) async -> [String: CgroupPeaks] {
    guard let running = await runningContainers() else {
        say("could not list containers, so no exact peaks were read.")
        return [:]
    }
    var out: [String: CgroupPeaks] = [:]
    for id in ids where running.contains(id) {
        let command = CgroupPeaks.command(container: id)
        if !globals.quiet { show(command) }
        if let text = try? await Runner.checked(RuntimeConfig(container: container).nativeCommand(command), timeout: 15),
           let peaks = CgroupPeaks.parse(text) {
            out[id] = peaks
        } else {
            say("could not read the exact peaks of \(id) (the image needs cat, and the kernel cgroup v2 memory.peak).")
        }
    }
    return out
}

#if canImport(SQLite3)
func openHistory() -> StatsHistoryReader {
    let opened: StatsHistoryReader?
    do { opened = try StatsHistoryReader.open(url: statsURL) } catch { fail(error.localizedDescription) }
    guard let reader = opened else {
        fail("there is no stats history at \(statsURL.path). Arca records it while it runs (Settings → Stats history).")
    }
    return reader
}

/// Where averaged rows end and raw samples begin, for the notes under the output.
func averagesNote(_ rows: [StatsRow]) -> String? {
    guard let coarse = rows.filter({ $0.tier != .raw }).map(\.tier).max() else { return nil }
    let label = coarse == .fiveMinute ? "1-minute and 5-minute averages" : "1-minute averages"
    if let firstRaw = rows.filter({ $0.tier == .raw }).map(\.start).min() {
        return "before \(localTime(firstRaw)) the history holds only \(label)"
    }
    return "this window holds only \(label)"
}

/// The window's rows for each container asked for (or every container with rows in it).
func historyRows(_ reader: StatsHistoryReader, ids asked: [String], from: Date, until: Date,
                 run: StatsRunSelection) -> [(id: String, rows: [StatsRow])] {
    var out: [(id: String, rows: [StatsRow])] = []
    for id in asked.isEmpty ? reader.containerIDs() : asked {
        guard let set = reader.history(containerID: id, from: from, until: until) else {
            if !asked.isEmpty { say("no stats history for \(id).") }
            continue
        }
        let rows = StatsQuery.window(set.finestRows(), from: from, until: until, runStart: set.runStart(run))
        if rows.isEmpty {
            if !asked.isEmpty {
                let last = set.lastSeen.map { " Its newest sample is from \(localTime($0)); Arca records only while it runs." } ?? ""
                let runNote = run == .latest && set.runs.count > 1 ? " (--run all also reads earlier containers named \(id))" : ""
                say("no samples of \(id) between \(localTime(from)) and \(localTime(until))\(runNote).\(last)")
            }
            continue
        }
        out.append((id, rows))
    }
    return out
}
#endif

func peakNote(_ id: String, _ peak: CgroupPeaks) -> String {
    let memory = peak.memoryBytes.map { StatsHistory.formatBytesCompact(Double($0)) } ?? "-"
    let noCache = peak.workingSetBytes.map { ", without page cache now \(StatsHistory.formatBytesCompact(Double($0)))" } ?? ""
    return "\(id): exact peak since start: memory \(memory) (incl. page cache)\(noCache), processes \(peak.pids.map(String.init) ?? "-")."
}

func statsHistory(_ options: StatsOptions) async -> Never {
    #if canImport(SQLite3)
    let reader = openHistory()
    let now = Date()
    guard let from = (options.since ?? .ago(3600)).resolve(now: now) else { fail("--since is not a date that exists.") }
    guard let until = (options.until ?? .ago(0)).resolve(now: now) else { fail("--until is not a date that exists.") }
    guard from < until else { fail("--since must be before --until.") }
    let found = historyRows(reader, ids: options.containers, from: from, until: until, run: options.run)
    guard !found.isEmpty else {
        if options.containers.isEmpty { fail("no container has stats history between \(localTime(from)) and \(localTime(until)).") }
        // Without history, --peak can still read what the kernel of a running container keeps.
        if options.peak {
            let peaks = await cgroupPeaks(options.containers)
            for (id, peak) in peaks.sorted(by: { $0.key < $1.key }) { say(peakNote(id, peak)) }
            if !peaks.isEmpty { exit(0) }
        }
        exit(1)
    }
    let peaks = options.peak ? await cgroupPeaks(found.map(\.id)) : [:]
    let overview = options.containers.isEmpty && options.format == .table
    if options.summary || overview {
        let fields: [StatsField] = overview && !options.summary && !options.fieldsGiven ? [.cpu, .mem] : options.fields
        let summaries = found.map { StatsSummary.make(containerID: $0.id, rows: $0.rows, fields: fields) }
        switch options.format {
        case .table:
            write(StatsFormatter.summaryTable(summaries, peaks: peaks))
            for item in found {
                if let note = averagesNote(item.rows) { say("\(item.id): \(note), so min and p95 there are figures of averages.") }
            }
        case .json:
            write(StatsFormatter.json(summaries.map { StatsFormatter.summaryJSON($0, peak: peaks[$0.containerID]) }))
        case .csv:
            write(StatsFormatter.summaryCSV(summaries))
        }
        exit(0)
    }

    let finest = found.flatMap(\.rows).map(\.tier).min() ?? .raw
    let every = options.every.map { Int($0.rounded()) }
        ?? (options.format == .table ? StatsQuery.autoEvery(window: until.timeIntervalSince(from), finest: finest,
                                                                 finestSeconds: found.flatMap(\.rows).filter { $0.tier == .raw }.map(\.seconds).min()) : nil)
    let output = found.map { item in (id: item.id, rows: every.map { StatsQuery.aggregate(item.rows, every: $0) } ?? item.rows) }
    switch options.format {
    case .table:
        let format = StatsFormatter.timeFormat(from: from, until: until, every: every ?? StatsTier.raw.seconds)
        let many = output.count > 1
        let rows = output.flatMap { item in
            item.rows.map { StatsFormatter.tableCells($0, fields: options.fields, container: many ? item.id : nil, timeFormat: format) }
        }
        write(StatsFormatter.table(StatsFormatter.tableHeader(options.fields, container: many), rows, rightAlignFrom: many ? 2 : 1))
        if let every { say("one row per \(StatsQuery.formatDuration(TimeInterval(every))); --every changes it, --format csv lists every sample.") }
    case .csv:
        write(StatsFormatter.csvHeader(options.fields))
        for item in output { for row in item.rows { write(StatsFormatter.csvLine(container: item.id, row: row, fields: options.fields)) } }
    case .json:
        write(StatsFormatter.json(output.flatMap { item in
            item.rows.map { StatsFormatter.jsonObject(container: item.id, row: $0, fields: options.fields) }
        }))
    }
    if let note = averagesNote(found.flatMap(\.rows)) {
        say("\(note); CPU MAX, MEM MAX and PIDS MAX are still the largest sample.")
    }
    for (id, peak) in peaks.sorted(by: { $0.key < $1.key }) { say(peakNote(id, peak)) }
    exit(0)
    #else
    fail("stats history is only kept on macOS.")
    #endif
}

func watchStats(_ options: StatsOptions) async -> Never {
    let config = RuntimeConfig(container: container)
    let source: any StatsSource
    #if canImport(XPC)
    let xpc = XPCStatsSource()
    source = FallbackStatsSource(primary: xpc, fallback: { CLIStatsSource(config: config) }, onPrimaryReset: { xpc.reset() },
                                 onFallback: { _ in })
    #else
    source = CLIStatsSource(config: config)
    #endif
    let fields = options.fields
    let header = StatsFormatter.tableHeader(fields, container: true)
    var widths = header.map { max($0.count, 8) }
    widths[0] = max(widths[0], options.containers.map(\.count).max() ?? 0)
    switch options.format {
    case .table: write(StatsFormatter.row(header, widths: widths, rightAlignFrom: 2))
    case .csv: write(StatsFormatter.csvHeader(fields))
    case .json: break
    }
    let end = options.watchFor.map { Date().addingTimeInterval($0) }
    var state = StatsWatchState()
    var failures = 0
    while end.map({ Date() < $0 }) ?? true {
        let tick = Date()
        do {
            let stats = try await source.readStats(ids: options.containers, consumer: .live)
            failures = stats.isEmpty ? failures + 1 : 0
            for (id, row) in state.ingest(stats, at: tick, interval: options.interval) {
                switch options.format {
                case .table:
                    write(StatsFormatter.row(StatsFormatter.tableCells(row, fields: fields, container: id, timeFormat: "HH:mm:ss"),
                                             widths: widths, rightAlignFrom: 2))
                case .csv: write(StatsFormatter.csvLine(container: id, row: row, fields: fields))
                case .json: write(StatsFormatter.jsonLine(StatsFormatter.jsonObject(container: id, row: row, fields: fields)))
                }
            }
        } catch {
            failures += 1
            if failures == 1 { say("could not read stats: \(error.localizedDescription)") }
        }
        if failures >= 5 { fail("none of \(options.containers.joined(separator: ", ")) answered five times in a row; are they running?") }
        let wait = tick.addingTimeInterval(options.interval).timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }
    exit(0)
}

/// `--record 1s --for 6h` / `--record off`: changes the recordings in Arca's preferences, tells the app, and waits for
/// its answer. Without one (Arca isn't running) the change is taken back, so nothing starts later by surprise.
func recordStats(_ options: StatsOptions) async -> Never {
    #if os(macOS)
    guard let defaults = CLIDefaults.store() else { fail("could not open Arca's preferences (\(CLIDefaults.suiteName)).") }
    let domain = CLIDefaults.suiteName as CFString
    func read() -> [StatsRecording] {
        CFPreferencesAppSynchronize(domain)
        return StatsRecordings.decode(defaults.string(forKey: StatsRecordings.key))
    }
    func store(_ recordings: [StatsRecording]) {
        defaults.set(StatsRecordings.encode(recordings), forKey: StatsRecordings.key)
        CFPreferencesAppSynchronize(domain)
    }
    let now = Date()
    let before = read()
    let ids = options.containers
    // Settings → Stats history → Sample every: a recording only makes sense below it.
    let every = StatsHistory.configuredInterval(defaults.object(forKey: StatsHistory.sampleIntervalKey))
    if let interval = options.record, interval >= every {
        if every == 1 {
            say("Arca already samples every container every second (Settings → Stats history → Sample every), so there is nothing to record. "
                + "arca stats \(ids.joined(separator: " ")) --since 10m --format csv reads the samples.")
            exit(0)
        }
        fail("Arca already samples every \(every)s (Settings → Stats history → Sample every); --record takes 1s to \(every - 1)s.")
    }
    let requested = options.record.map { StatsRecordings.requests(ids, interval: $0, duration: options.watchFor, now: now) } ?? []
    if options.recordOff {
        let ending = StatsRecordings.active(before, now: now).filter { ids.isEmpty || ids.contains($0.containerID) }
        if ending.isEmpty {
            say(ids.isEmpty ? "nothing is being recorded." : "\(ids.joined(separator: ", ")) \(ids.count == 1 ? "isn't" : "aren't") being recorded.")
            exit(0)
        }
        store(StatsRecordings.removing(ids, from: before, now: now))
    } else {
        store(StatsRecordings.adding(requested, to: before, now: now))
    }
    func notify(_ token: String) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(StatsRecordings.notification), object: token,
                                                                     userInfo: nil, deliverImmediately: true)
    }
    let token = UUID().uuidString
    notify(token)
    var ack: StatsRecordingAck?
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        try? await Task.sleep(nanoseconds: 100_000_000)
        CFPreferencesAppSynchronize(domain)
        if let answer = StatsRecordings.decodeAck(defaults.string(forKey: StatsRecordings.ackKey)), answer.token == token {
            ack = answer
            break
        }
    }
    if options.recordOff {
        let names = ids.isEmpty ? "every recording" : ids.joined(separator: ", ")
        say(ack == nil ? "ended \(names) (Arca isn't running, so nothing was recording)." : "ended \(names); Arca samples every \(every)s again.")
        exit(0)
    }
    guard let ack, ack.problem == nil else {
        // Take the request back, keeping whatever else changed meanwhile.
        store(StatsRecordings.removing(ids, from: read(), now: Date()))
        if ack != nil { notify("") }   // no answer wanted
        if let problem = ack?.problem { fail("nothing is recorded: \(problem)") }
        fail("Arca isn't running, so nothing would record (the app samples, not this command). Open Arca and run this again, "
             + "or read the engine in the foreground: arca stats \(ids.joined(separator: " ")) --watch --interval \(options.record ?? 1)s --format csv.")
    }
    let running = await runningContainers()
    for recording in requested {
        let until = localTime(recording.until)
        if let running, !running.contains(recording.containerID) {
            say("\(recording.containerID) isn't running; Arca samples it every \(recording.interval)s once it is, until \(until).")
        } else {
            say("recording \(recording.containerID) every \(recording.interval)s until \(until).")
        }
    }
    say("arca stats \(ids.joined(separator: " ")) --since 10m --format csv reads the samples; --record off ends it early.")
    exit(0)
    #else
    fail("--record asks the Arca app to sample, and Arca runs on macOS only.")
    #endif
}

func usage(_ options: UsageOptions) async -> Never {
    #if canImport(SQLite3)
    let reader = openHistory()
    let now = Date()
    guard let from = options.since.resolve(now: now), from < now else { fail("--since must be in the past.") }
    let found = historyRows(reader, ids: options.containers, from: from, until: now, run: options.run)
    guard !found.isEmpty else { fail("no container has stats history since \(localTime(from)).") }
    let peaks = options.peak ? await cgroupPeaks(found.map(\.id)) : [:]
    let lines = found.compactMap { item in
        UsageLine.make(summary: StatsSummary.make(containerID: item.id, rows: item.rows, fields: [.cpu, .mem]),
                       cgroup: peaks[item.id])
    }.sorted { ($0.savingBytes ?? 0, $1.containerID) > ($1.savingBytes ?? 0, $0.containerID) }
    switch options.format {
    case .json: write(StatsFormatter.json(UsageReport.json(lines)))
    default: write(UsageReport.table(lines))
    }
    exit(0)
    #else
    fail("stats history is only kept on macOS.")
    #endif
}

switch invocation.route {
case .help:
    print(ArcaCLI.usage)
case .text(let text):
    print(text)
case .version:
    let info = Bundle.main.infoDictionary
    let version = (info?[AppUpdateRoute.versionKey] as? String) ?? (info?["CFBundleShortVersionString"] as? String) ?? "development build"
    let commit = SourceBuild { info?[$0] }.map { ", commit \($0.shortCommit)" + ($0.modified ? " with local changes" : "") } ?? ""
    print("arca \(version) (Arca\(commit))")
    exit(run(container, ["container", "--version"]))
case .container(let args):
    if globals.dryRun {
        print("container " + args.map(Command.quote).joined(separator: " "))
        exit(0)
    }
    if (invocation.translated || dockerTranslated) && !globals.quiet { show(args) }
    if let hint = invocation.hintOnFailure {
        // Run as a child so a failure can be explained; Ctrl-C still reaches it (same process group).
        signal(SIGINT) { _ in }
        let status = run(container, ["container"] + args)
        if status != 0 && !globals.quiet { say(hint) }
        exit(status)
    }
    exec(container, ["container"] + args)
case .prune(let options):
    await prune(options)
case .imageSlim(let options):
    await imageSlim(options)
case .stats(let options):
    if options.isRecordRequest { await recordStats(options) }
    if options.watch { await watchStats(options) }
    await statsHistory(options)
case .usage(let options):
    await usage(options)
case .compose(let command):
    await Compose(command: command, container: container, globals: globals, environment: environment).main()
}
