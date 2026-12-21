import Foundation
import ArcaCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// `arca up`, `arca down` and `arca compose …`: the plan comes from `ComposePlanner` (ArcaCore); this file reads
// the file and the engine, runs the plan's `container` commands one by one, and follows logs.

/// Ctrl-C presses while a compose command runs. Set from the signal handler, read by the wait loops.
nonisolated(unsafe) var composeInterrupts: sig_atomic_t = 0

struct Compose {
    let command: ComposeCommand
    let container: String
    let globals: ArcaCLI.Globals
    let environment: [String: String]
    var config: RuntimeConfig { RuntimeConfig(container: container) }
    var dryRun: Bool { globals.dryRun }

    // MARK: Loading

    /// The compose file: `-f`, else the first of `ComposeLoader.fileNames` in this folder or a parent folder.
    func findFile() -> URL? {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        if let file = command.file {
            return file.hasPrefix("/") ? URL(fileURLWithPath: file) : cwd.appendingPathComponent(file).standardizedFileURL
        }
        var folder = cwd.standardizedFileURL
        while true {
            for name in ComposeLoader.fileNames {
                let candidate = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { return nil }
            folder = parent
        }
    }

    /// The parsed file, or nil when there is none and the verb can do without it (it finds the project by label).
    func loadProject() -> ComposeProject? {
        guard let url = findFile() else {
            if command.needsFile || command.file != nil {
                fail(command.file.map { "\($0) doesn't exist." }
                     ?? "no \(ComposeLoader.fileNames.joined(separator: ", ")) in this folder or above it; pass -f FILE.")
            }
            return nil
        }
        let text: String
        do { text = try String(contentsOf: url, encoding: .utf8) } catch {
            fail(FileManager.default.fileExists(atPath: url.path) ? "could not read \(url.path): \(error.localizedDescription)" : "\(url.path) doesn't exist.")
        }
        let directory = url.deletingLastPathComponent().path
        let dotEnv = try? String(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(".env"), encoding: .utf8)
        do {
            return try ComposeLoader.load(text: text, file: url.path, directory: directory, projectName: command.projectName,
                                          environment: environment, dotEnv: dotEnv)
        } catch {
            fail("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// The project name without a file: `-p`, else COMPOSE_PROJECT_NAME, else this folder's name.
    func projectName(_ project: ComposeProject?) -> String {
        if let project { return project.name }
        let raw = command.projectName ?? environment["COMPOSE_PROJECT_NAME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).lastPathComponent
        let name = ComposeNames.project(raw)
        guard ComposeNames.isValidProject(name) else { fail("“\(raw)” gives no usable project name; pass -p NAME.") }
        return name
    }

    func readState() async -> ComposeState {
        do { return try await ComposeState.read(config) } catch {
            fail("could not read Apple Container: \(error.localizedDescription) Is the engine running (container system start)?")
        }
    }

    // MARK: Running a plan

    func printNotes(_ notes: [String]) {
        if !globals.quiet { notes.forEach(say) }
    }

    /// Prints what the plan would run: the `container` commands, and the other steps as comments.
    func printPlan(_ plan: ComposePlan) {
        for step in plan.steps {
            switch step.kind {
            case .makeFolder(let path): print("mkdir -p " + Command.quote(path))
            case .waitHealthy(let name, let test, _, _, let timeout):
                print("# wait up to \(Int(timeout)) s until this succeeds: container exec \(name) " + test.map(Command.quote).joined(separator: " "))
            case .command, .runToCompletion: print("container " + step.arguments.map(Command.quote).joined(separator: " "))
            }
        }
    }

    /// Runs each step; stops at the first failure with its status. On Ctrl-C, `onInterrupt` runs first (a foreground
    /// `up` stops what it started).
    func execute(_ plan: ComposePlan, onInterrupt: ([ComposeStep]) -> Void = { _ in }) async {
        // The steps begun so far, the interrupted one included (its `run` may already have created the container).
        var begun: [ComposeStep] = []
        func interrupted(_ message: String) -> Never {
            onInterrupt(begun)
            fail(message, code: 130)
        }
        for step in plan.steps {
            begun.append(step)
            if composeInterrupts > 0 { interrupted("interrupted; the steps above ran, the rest didn't.") }
            switch step.kind {
            case .makeFolder(let path):
                if !globals.quiet { say(step.summary.lowercasedFirst + ".") }
                do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch {
                    fail("could not create \(path): \(error.localizedDescription)")
                }
            case .command:
                if !globals.quiet { show(step.arguments) }
                let status = run(container, ["container"] + step.arguments)
                if composeInterrupts > 0 { interrupted("interrupted during: \(step.summary.lowercasedFirst).") }
                if status != 0 { fail("stopped: \(step.summary.lowercasedFirst) failed with status \(status).", code: status) }
            case .runToCompletion:
                if !globals.quiet { show(step.arguments) }
                let status = run(container, ["container"] + step.arguments)
                if composeInterrupts > 0 { interrupted("interrupted while \(step.service ?? "a service") ran.") }
                if status != 0 {
                    fail("\(step.service ?? "a service") exited with status \(status), so the services that wait for it to complete weren't started.",
                         code: status)
                }
            case .waitHealthy(let name, let test, let interval, let checkTimeout, let timeout):
                if !globals.quiet { say(step.summary.lowercasedFirst + "…") }
                let deadline = Date().addingTimeInterval(timeout)
                var last = ""
                while true {
                    if composeInterrupts > 0 { interrupted("interrupted while waiting for \(name).") }
                    let result = try? await Runner.run(config.nativeCommand(["exec", name] + test), timeout: checkTimeout)
                    if result?.status == 0 { break }
                    last = result?.combined.trimmingCharacters(in: .whitespacesAndNewlines) ?? last
                    if await allStopped([name]) {
                        fail("\(name) exited while waiting for it to become healthy; arca compose logs \(step.service ?? name) shows why.")
                    }
                    if Date() > deadline {
                        fail("\(name) didn't become healthy within \(Int(timeout)) s" + (last.isEmpty ? "." : "; the check last said: \(last.suffix(300))"))
                    }
                    try? await Task.sleep(nanoseconds: UInt64(max(0.5, interval) * 1_000_000_000))
                }
            }
        }
    }

    // MARK: Verbs

    func up() async -> Never {
        let project = loadProject()!
        var state = await readState()
        let presets = CLIDefaults.load(environment: environment).sizePresets
        func makePlan(_ options: ComposeUpOptions) -> ComposePlan {
            do { return try ComposePlanner.up(project, state: state, options: options, presets: presets) } catch {
                fail(error.localizedDescription)
            }
        }
        var plan = makePlan(command.up)
        // Pulls run first; then the engine is read again, so a container whose image a pull replaced is recreated.
        let pulls = plan.steps.filter { $0.arguments.starts(with: ["image", "pull"]) }
        if !pulls.isEmpty && !dryRun {
            printNotes(project.warnings)
            fflush(stdout)
            var pullsOnly = plan
            pullsOnly.steps = pulls
            await execute(pullsOnly)
            state = await readState()
            var options = command.up
            options.pulled = true
            plan = makePlan(options)
            printNotes(plan.notes.filter { !project.warnings.contains($0) })
        } else {
            printNotes(plan.notes)
        }
        if dryRun { printPlan(plan); exit(0) }
        fflush(stdout)
        let services = (try? ComposePlanner.order(project, services: command.up.services, profiles: command.up.profiles)) ?? []
        let all = services.map { (label: $0.name, container: ComposePlanner.containerName($0, project: project)) }
        // Only containers that exist: those there before `up`, and those its `run` steps created.
        var existing = Set(state.containers.map(\.id))
        func stopAll() {
            let targets = all.filter { existing.contains($0.container) }
            guard !targets.isEmpty else { return }
            say("stopping \(project.name)… (Ctrl-C again to stop waiting)")
            for stop in ComposePlanner.stopCommands(targets.map { ($0.container, $0.label) }, file: project, timeout: nil) {
                if !globals.quiet { show(stop) }
                _ = run(container, ["container"] + stop)
            }
        }
        // Without -d, Ctrl-C stops the project, also while it is still starting.
        await execute(plan, onInterrupt: { begun in
            guard !command.detach else { return }
            for step in begun where step.arguments.first == "run" {
                if let service = step.service.flatMap(project.service) { existing.insert(ComposePlanner.containerName(service, project: project)) }
            }
            stopAll()
        })
        for step in plan.steps where step.arguments.first == "run" {
            if let service = step.service.flatMap(project.service) { existing.insert(ComposePlanner.containerName(service, project: project)) }
        }
        // Services others wait on to complete have exited by now; follow the rest.
        let finished = Set(plan.steps.filter { $0.kind == .runToCompletion }.compactMap(\.service))
        let followed = all.filter { !finished.contains($0.label) }
        if command.detach || followed.isEmpty {
            if !globals.quiet { say("\(project.name) is up: \(followed.map(\.container).joined(separator: ", ")).") }
            exit(0)
        }
        if !globals.quiet { say("following the logs; Ctrl-C stops \(project.name) (arca up -d leaves it running).") }
        let followers = LogFollowers(container: container, entries: followed, follow: true, tail: nil)
        let interrupted = await followers.wait(stopWhen: { await self.allStopped(followed.map(\.container)) })
        followers.terminate()
        guard interrupted else {
            if !globals.quiet { say("every container of \(project.name) has stopped.") }
            exit(0)
        }
        stopAll()
        exit(130)
    }

    /// Whether none of `names` is running (nil-safe: an unreadable list counts as still running).
    func allStopped(_ names: [String]) async -> Bool {
        guard let json = try? await Runner.checked(config.nativeCommand(["list", "--all", "--format", "json"]), timeout: 15),
              let rows = try? NativeParser.containers(json) else { return false }
        let running = Set(rows.filter(\.running).map(\.id))
        return names.allSatisfy { !running.contains($0) }
    }

    func down() async -> Never {
        let project = loadProject()
        let name = projectName(project)
        let state = await readState()
        let plan = ComposePlanner.down(project: name, state: state, file: project, options: command.down)
        printNotes(plan.notes)
        if plan.steps.isEmpty {
            if !globals.quiet { say("project \(name) has no containers or networks.") }
            exit(0)
        }
        if dryRun { printPlan(plan); exit(0) }
        fflush(stdout)
        await execute(plan)
        exit(0)
    }

    /// The containers of the services named (all of the project's when none is), in dependency order when the
    /// file is known.
    func targets(_ project: ComposeProject?, _ state: ComposeState) -> [ContainerRow] {
        let name = projectName(project)
        let rows: [ContainerRow]
        do { rows = try ComposePlanner.containers(name, services: command.services, state: state) } catch {
            fail(error.localizedDescription)
        }
        if rows.isEmpty { fail("project \(name) has no containers; run arca up first.") }
        guard let project, command.services.isEmpty,
              let order = try? ComposePlanner.order(project, services: [], profiles: command.profiles) else { return rows }
        let rank = Dictionary(order.enumerated().map { (ComposePlanner.containerName($0.element, project: project), $0.offset) },
                              uniquingKeysWith: { a, _ in a })
        return rows.sorted { (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $1.id) }
    }

    func label(_ row: ContainerRow) -> String { row.details?.labels[ComposeLabels.service] ?? row.id }

    func runAll(_ commands: [[String]]) -> Never {
        if dryRun {
            commands.forEach { print("container " + $0.map(Command.quote).joined(separator: " ")) }
            exit(0)
        }
        signal(SIGINT) { _ in composeInterrupts += 1 }
        for args in commands {
            if !globals.quiet { show(args) }
            let status = run(container, ["container"] + args)
            if status != 0 { fail("stopped: container \(args.first ?? "") failed with status \(status).", code: status) }
        }
        exit(0)
    }

    func ps() async -> Never {
        let name = projectName(loadProject())
        var args = ["list", "--all", "--label", "\(ComposeLabels.project)=\(name)"]
        if let service = command.services.first { args += ["--label", "\(ComposeLabels.service)=\(service)"] }
        args += command.listArguments
        if dryRun { print("container " + args.map(Command.quote).joined(separator: " ")); exit(0) }
        exec(container, ["container"] + args)
    }

    func logs() async -> Never {
        let project = loadProject()
        let rows = targets(project, await readState())
        let options = (command.follow ? ["--follow"] : []) + (command.tail.map { ["-n", $0] } ?? [])
        if rows.count == 1 || dryRun {
            let commands = rows.map { ["logs"] + options + [$0.id] }
            if dryRun { commands.forEach { print("container " + $0.map(Command.quote).joined(separator: " ")) }; exit(0) }
            exec(container, ["container"] + commands[0])
        }
        let followers = LogFollowers(container: container, entries: rows.map { (label($0), $0.id) }, follow: command.follow, tail: command.tail)
        _ = await followers.wait(stopWhen: nil)
        followers.terminate()
        exit(0)
    }

    func execInService() async -> Never {
        let project = loadProject()
        let rows = targets(project, await readState())
        let row = rows[0]
        guard row.running else { fail("\(row.id) isn't running; arca compose start \(command.services[0]) starts it.") }
        var flags = command.execFlags
        let given = Set(flags)
        if !given.contains("-i") && !given.contains("--interactive") && !given.contains("-d") && !given.contains("--detach") {
            flags.insert("-i", at: 0)
        }
        if !command.noTTY, isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1, !given.contains("-t"), !given.contains("--tty"),
           !given.contains("-d"), !given.contains("--detach") {
            flags.insert("-t", at: 1)
        }
        let args = ["exec"] + flags + [row.id] + command.command
        if dryRun { print("container " + args.map(Command.quote).joined(separator: " ")); exit(0) }
        exec(container, ["container"] + args)
    }

    func lifecycle() async -> Never {
        let project = loadProject()
        let rows = targets(project, await readState())
        let stops = ComposePlanner.stopCommands(rows.filter(\.running).map { ($0.id, $0.details?.labels[ComposeLabels.service]) },
                                                file: project, timeout: command.timeout.flatMap { Int($0) })
        switch command.verb {
        case .start:
            runAll(rows.filter { !$0.running }.map { ["start", $0.id] })
        case .stop:
            if stops.isEmpty { if !globals.quiet { say("nothing is running.") }; exit(0) }
            runAll(stops)
        default:
            runAll(stops + rows.map { ["start", $0.id] })
        }
    }

    func showConfig() async -> Never {
        let project = loadProject()!
        let services: [ComposeService]
        do { services = try ComposePlanner.order(project, services: command.services, profiles: command.profiles) } catch {
            fail(error.localizedDescription)
        }
        if command.servicesOnly {
            services.forEach { print($0.name) }
            exit(0)
        }
        printNotes(project.warnings)
        // What `arca up` runs against an empty engine: the file as Apple Container commands.
        var options = command.up
        options.services = command.services
        do {
            // External networks and volumes are taken to exist, or every file using one would fail here.
            let externals = ComposeState(networks: project.networks.filter(\.external).map { NetworkRecord(name: $0.name, labels: [:]) },
                                         volumes: project.volumes.filter(\.external).map { VolumeRecord(name: $0.name, labels: [:]) })
            let plan = try ComposePlanner.up(project, state: externals, options: options,
                                             presets: CLIDefaults.load(environment: environment).sizePresets)
            print("# project \(project.name) (\(findFile()?.path ?? "")); what arca up runs on an engine without it:")
            printPlan(plan)
            let notes = plan.notes.filter { !project.warnings.contains($0) }
            printNotes(notes)
        } catch {
            fail(error.localizedDescription)
        }
        exit(0)
    }

    func build() async -> Never {
        let project = loadProject()!
        let services: [ComposeService]
        do { services = try ComposePlanner.order(project, services: command.services, profiles: command.profiles) } catch {
            fail(error.localizedDescription)
        }
        let builds = services.compactMap { ComposePlanner.buildArguments($0, project: project) }
        if builds.isEmpty { if !globals.quiet { say("no service has build:.") }; exit(0) }
        runAll(builds)
    }

    func pull() async -> Never {
        let project = loadProject()!
        let services: [ComposeService]
        do { services = try ComposePlanner.order(project, services: command.services, profiles: command.profiles) } catch {
            fail(error.localizedDescription)
        }
        let defaults = CLIDefaults.load(environment: environment)
        var pulls: [[String]] = []
        for service in services where service.build == nil {
            let image = ComposePlanner.imageName(service, project: project)
            let pulled = PullPolicy.arguments((service.platform.map { ["--platform", $0] } ?? []) + [image],
                                              defaults: defaults, environment: environment)
            if !globals.quiet { pulled.notes.forEach(say) }
            pulls.append(["image", "pull"] + pulled.arguments)
        }
        if pulls.isEmpty { if !globals.quiet { say("every service is built here (build:), nothing to pull.") }; exit(0) }
        runAll(pulls)
    }

    func main() async -> Never {
        switch command.verb {
        case .up: signal(SIGINT) { _ in composeInterrupts += 1 }; await up()
        case .down: signal(SIGINT) { _ in composeInterrupts += 1 }; await down()
        case .ps: await ps()
        case .logs: await logs()
        case .exec: await execInService()
        case .start, .stop, .restart: await lifecycle()
        case .config: await showConfig()
        case .build: await build()
        case .pull: await pull()
        }
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

// MARK: - Logs

/// `container logs` for several containers at once, each line prefixed with its service. The children run in this
/// terminal's process group (posix_spawn), so Ctrl-C reaches them as well as this process.
final class LogFollowers: @unchecked Sendable {
    private var pids: [pid_t] = []
    private let lock = NSLock()
    private var open = 0
    private let output = FileHandle.standardOutput

    init(container: String, entries: [(label: String, container: String)], follow: Bool, tail: String?) {
        let width = entries.map(\.label.count).max() ?? 0
        let colors = ["36", "33", "32", "35", "34", "96", "93", "92", "95", "94"]
        let colored = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        for (index, entry) in entries.enumerated() {
            let padded = entry.label.padding(toLength: width, withPad: " ", startingAt: 0) + " | "
            let prefix = colored ? "\u{1B}[\(colors[index % colors.count])m\(padded)\u{1B}[0m" : padded
            let argv = ["container", "logs"] + (follow ? ["--follow"] : []) + (tail.map { ["-n", $0] } ?? []) + [entry.container]
            guard let (pid, fd) = Self.spawn(container, argv) else {
                say("could not follow \(entry.container)'s logs.")
                continue
            }
            pids.append(pid)
            lock.lock(); open += 1; lock.unlock()
            let thread = Thread { [self] in self.pump(fd, prefix: prefix) }
            thread.start()
        }
    }

    private static func spawn(_ executable: String, _ argv: [String]) -> (pid_t, Int32)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        #else
        var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = ProcessInfo.processInfo.environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var pid = pid_t()
        let spawned = withSpawnAttributes { posix_spawn(&pid, executable, &actions, $0, cArgs, cEnv) }
        close(fds[1])
        guard spawned == 0 else { close(fds[0]); return nil }
        return (pid, fds[0])
    }

    /// Copies one child's output line by line with `prefix`, until it closes its end.
    private func pump(_ fd: Int32, prefix: String) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            pending.append(contentsOf: buffer[0..<count])
            var lines = Data()
            while let newline = pending.firstIndex(of: 0x0A) {
                lines.append(Data(prefix.utf8))
                lines.append(pending[pending.startIndex...newline])
                pending.removeSubrange(pending.startIndex...newline)
            }
            if !lines.isEmpty { lock.lock(); output.write(lines); lock.unlock() }
        }
        if !pending.isEmpty {
            lock.lock(); output.write(Data(prefix.utf8) + pending + Data([0x0A])); lock.unlock()
        }
        close(fd)
        lock.lock(); open -= 1; lock.unlock()
    }

    private var openCount: Int { lock.lock(); defer { lock.unlock() }; return open }

    /// Waits until every child's output has ended, Ctrl-C is pressed (returns true), or `stopWhen` says so
    /// (asked every 2 s).
    func wait(stopWhen: (@Sendable () async -> Bool)?) async -> Bool {
        var nextCheck = Date().addingTimeInterval(2)
        while openCount > 0 {
            if composeInterrupts > 0 { return true }
            if let stopWhen, Date() >= nextCheck {
                if await stopWhen() {
                    // Let the last lines through before the followers go.
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    return false
                }
                nextCheck = Date().addingTimeInterval(2)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return composeInterrupts > 0
    }

    /// Ends the children still running and reaps them all.
    func terminate() {
        for pid in pids {
            kill(pid, SIGTERM)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        }
        pids = []
    }
}
