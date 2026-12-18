import Foundation
import HarborCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Harbor's optional Terminal `docker`: see `DockerCommand`. Linked as `docker` from Settings; arguments are passed
// to `container` (or the real docker) as argv, never through a shell.

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())
let container = environment["HARBOR_CONTAINER"].flatMap { $0.isEmpty ? nil : $0 } ?? RuntimeConfig.find("container")

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("docker (Harbor): " + message + "\n").utf8))
    exit(code)
}

/// Replaces this process, so the terminal, signals and exit status belong to the command.
func exec(_ executable: String, _ argv: [String]) -> Never {
    let cArgs = argv.map { strdup($0) } + [nil]
    execv(executable, cArgs)
    fail("could not run \(executable): \(String(cString: strerror(errno)))", code: 127)
}

/// Runs one command in the foreground and returns its exit status.
func run(_ executable: String, _ argv: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = argv
    do { try process.run() } catch { fail("could not run \(executable): \(error.localizedDescription)", code: 127) }
    process.waitUntilExit()
    return process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
}

func passthrough() -> Never {
    guard let docker = DockerCommand.realDocker(path: environment["PATH"] ?? "") else {
        fail("only build, push and tag run on Apple Container here, and no Docker is installed for `docker \(arguments.first ?? "")`. Use `container` instead.")
    }
    exec(docker, ["docker"] + arguments)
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
case .passthrough:
    passthrough()
case .container(let args):
    exec(container, ["container"] + args)
case .build(let line):
    for note in line.notes { FileHandle.standardError.write(Data(("docker (Harbor): " + note + "\n").utf8)) }
    let build = line.options.commandArguments()
    FileHandle.standardError.write(Data(("→ container " + build.map(Command.quote).joined(separator: " ") + "\n").utf8))
    let pushes = line.options.pushArguments()
    if pushes.isEmpty { exec(container, ["container"] + build) }
    // The builds and pushes run as children; Ctrl-C reaches them through the terminal, so only keep this process alive.
    signal(SIGINT) { _ in }
    var status = run(container, build)
    for push in pushes where status == 0 {
        FileHandle.standardError.write(Data(("→ container " + push.map(Command.quote).joined(separator: " ") + "\n").utf8))
        status = run(container, push)
    }
    exit(status)
}
