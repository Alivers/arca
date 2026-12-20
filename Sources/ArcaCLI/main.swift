import Foundation
import ArcaCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// The `arca` command (see `ArcaCLI`), and Arca's Terminal `docker` when linked under that name (see
// `DockerCommand`). Arguments go to `container` (or the real docker) as argv, never through a shell.

let environment = ProcessInfo.processInfo.environment
let invokedAs = URL(fileURLWithPath: CommandLine.arguments.first ?? ArcaCLI.name).lastPathComponent
let arguments = Array(CommandLine.arguments.dropFirst())
let container = environment["ARCA_CONTAINER"].flatMap { $0.isEmpty ? nil : $0 } ?? RuntimeConfig.find("container")
let dockerMode = invokedAs == "docker" || DockerCommand.legacyHelperNames.contains(invokedAs)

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
    let spawned = posix_spawn(&pid, executable, nil, nil, cArgs, cEnv)
    guard spawned == 0 else { fail("could not run \(executable): \(String(cString: strerror(spawned)))", code: 127) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { fail("lost track of \(executable): \(String(cString: strerror(errno)))") }
    }
    // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift doesn't import as macros.
    let killedBy = status & 0x7f
    return killedBy == 0 ? (status >> 8) & 0xff : 128 + killedBy
}

// MARK: docker

func docker(_ arguments: [String]) -> Never {
    func passthrough() -> Never {
        guard let real = DockerCommand.realDocker(path: environment["PATH"] ?? "") else {
            fail("only build, push and tag run on Apple Container here, and no Docker is installed for `docker \(arguments.first ?? "")`. Use `container` instead.")
        }
        exec(real, ["docker"] + arguments)
    }
    let route: DockerCommand.Route
    do {
        route = try DockerCommand.route(arguments, folder: FileManager.default.currentDirectoryPath, environment: environment)
    } catch {
        fail(error.localizedDescription, code: 125)
    }
    switch route {
    case .help:
        if DockerCommand.realDocker(path: environment["PATH"] ?? "") != nil, !arguments.isEmpty { passthrough() }
        print(DockerCommand.usage)
        exit(0)
    case .passthrough:
        passthrough()
    case .container(let args):
        exec(container, ["container"] + args)
    case .build(let line):
        for note in line.notes { say(note) }
        let build = line.options.commandArguments()
        show(build)
        let pushes = line.options.pushArguments()
        if pushes.isEmpty { exec(container, ["container"] + build) }
        // The build and pushes run as children in this terminal's process group, so Ctrl-C reaches them; this
        // process only waits (a caught signal goes back to its default in the child).
        signal(SIGINT) { _ in }
        var status = run(container, ["container"] + build)
        for push in pushes where status == 0 {
            show(push)
            status = run(container, ["container"] + push)
        }
        exit(status)
    }
}

if dockerMode { docker(arguments) }

// MARK: arca

let invocation: ArcaCLI.Invocation
do {
    invocation = try ArcaCLI.route(arguments, defaults: CLIDefaults.load(environment: environment), environment: environment)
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
        let path = environment["ARCA_STATS_DB"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? StatsDatabase.defaultURL()
        history = StatsDatabase.lastActivity(url: path)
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
    signal(SIGINT) { _ in }
    for command in plan.commands {
        if !globals.quiet { show(command) }
        let status = run(container, ["container"] + command)
        if status != 0 { fail("stopped: container \(command.first ?? "") failed with status \(status).", code: status) }
    }
    exit(0)
}

switch invocation.route {
case .help:
    print(ArcaCLI.usage)
case .version:
    let info = Bundle.main.infoDictionary
    let version = (info?["CFBundleShortVersionString"] as? String) ?? "development build"
    print("arca \(version) (Arca)")
    exit(run(container, ["container", "--version"]))
case .docker(let args):
    docker(args)
case .container(let args):
    if globals.dryRun {
        print("container " + args.map(Command.quote).joined(separator: " "))
        exit(0)
    }
    if invocation.translated && !globals.quiet { show(args) }
    exec(container, ["container"] + args)
case .prune(let options):
    await prune(options)
}
