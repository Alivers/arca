import Foundation

/// The optional Terminal `docker` command (the `arca` command, linked as `docker`): docker command lines run on
/// Apple Container. Nothing is handed to another docker, whether or not one is installed. `build`, `push` and `tag`
/// become `container` commands as before; `ps`, `images`, `port` and `inspect` are answered from `container`'s own
/// lists in docker's layout (`DockerListing.swift`); the rest are translated flag by flag into `arca` arguments (so
/// `run` gets `--privileged`, `--sysctl` and the other `arca run` extras), and docker commands Apple Container has
/// no counterpart for fail with the reason instead of doing something else.
public enum DockerCommand {
    /// The executable inside Arca.app that both Terminal links (`arca`, `docker`) point at. Not `arca`: on a
    /// case-insensitive disk that would be the app's own `Arca` executable.
    public static let helperName = "arca-cli"
    /// What the helper was called before it became `arca`: `arca-docker`, and `harbor-docker` before the rename.
    public static let legacyHelperNames = ["arca-docker", LegacyMigration.legacyDockerHelperName]

    /// Whether `path` is Arca's command (`arca-cli`, or an older build's helper).
    public static func isArcaExecutable(_ path: String) -> Bool {
        ([helperName] + legacyHelperNames).contains(URL(fileURLWithPath: path).lastPathComponent)
    }

    public enum Route: Equatable, Sendable {
        /// `container build …`, then `container image push …` per tag when `--push` was given.
        case build(BuildCommandLine)
        /// Arguments for the `arca` command (which hands what it doesn't change to `container`), and what the
        /// translation left out or changed, for stderr.
        case arca([String], notes: [String])
        /// `container` commands run one after another, stopping at the first failure (`start A B`).
        case steps([[String]])
        /// `docker restart`: stop then start, one container at a time. Containers run with `--rm` are refused before
        /// anything happens, because their stop deletes them (`restartRefusal`).
        case restart(stop: [String], names: [String])
        /// `docker ps`, from `container list --all --format json`.
        case ps(DockerPS)
        /// `docker images`, from `container image list --format json`.
        case images(DockerImages)
        /// `docker port CONTAINER [PRIVATE_PORT[/PROTO]]`.
        case port(container: String, privatePort: String?)
        /// One `container` command that deletes at once, asked first as docker asks (`image prune`, `network prune`
        /// without `-f`). Without a terminal it is refused.
        case confirm(question: String, command: [String])
        /// `docker inspect NAME…` without `--type`: container inspect when every name is a container, else image inspect.
        case inspect([String])
        /// Print this text (help of a command Arca answers itself).
        case text(String)
        case help
    }

    public static func route(_ arguments: [String], folder: String, environment: [String: String]) throws -> Route {
        do {
            return try translate(arguments, folder: folder, environment: environment)
        } catch let help as DockerHelp {
            return .text(help.text)
        }
    }

    static func translate(_ arguments: [String], folder: String, environment: [String: String]) throws -> Route {
        let arguments = try withoutGlobalOptions(arguments)
        guard let first = arguments.first else { return .help }
        var rest = Array(arguments.dropFirst())
        func arca(_ args: [String], _ notes: [String] = []) -> Route { .arca(args, notes: notes) }
        switch first {
        case "-h", "--help": return .help
        case "help":
            guard !rest.isEmpty else { return .help }
            return try translate(rest + ["--help"], folder: folder, environment: environment)
        case "version": return arca(["--version"])
        case "info": return arca(["system", "status"])
        case "build": return try build(arguments, folder: folder, environment: environment)
        case "buildx" where ["build", "b"].contains(rest.first ?? ""),
             "image" where rest.first == "build",
             "builder" where rest.first == "build":
            return try build(arguments, folder: folder, environment: environment)
        case "buildx" where rest.first == "prune", "builder" where rest.first == "prune":
            return arca(["prune", "--build-cache"] + (try pruneFlags(Array(rest.dropFirst()), command: "\(first) prune").arguments),
                        ["Apple Container keeps its build cache inside the builder, so this deletes the whole builder (the next build starts a new one with an empty cache)."])
        case "push": return arca(try push(rest))
        case "tag": return arca(try tag(rest))
        // `docker container …` and `docker image …` are the same commands under a management name.
        case "container":
            guard let sub = rest.first else { return .text(Self.usage) }
            rest.removeFirst()
            switch sub {
            case "ls", "list", "ps": return try .ps(DockerPS.parse(rest))
            case "prune":
                let (flags, notes) = try pruneFlags(rest, command: "container prune")
                return arca(["prune", "--containers"] + flags, notes)
            case "inspect": return try inspect(rest, type: "container")
            default:
                guard ["run", "create", "start", "stop", "restart", "kill", "rm", "logs", "exec", "stats", "cp", "export",
                       "commit", "port", "top", "pause", "unpause", "rename", "update", "wait", "attach", "diff"].contains(sub) else {
                    throw ArcaError.message("docker container \(sub) isn't a docker command Arca knows. docker --help lists what runs on Apple Container.")
                }
                return try translate([sub] + rest, folder: folder, environment: environment)
            }
        case "image":
            guard let sub = rest.first else { return .text(Self.usage) }
            rest.removeFirst()
            switch sub {
            case "ls", "list": return try .images(DockerImages.parse(rest))
            case "rm", "remove": return try translate(["rmi"] + rest, folder: folder, environment: environment)
            case "inspect": return try inspect(rest, type: "image")
            case "prune": return try imagePrune(rest)
            case "pull", "push", "tag", "save", "load", "history", "import":
                return try translate([sub] + rest, folder: folder, environment: environment)
            default:
                throw ArcaError.message("docker image \(sub) isn't a docker command Arca knows. docker --help lists what runs on Apple Container.")
            }
        case "ps": return try .ps(DockerPS.parse(rest))
        case "images": return try .images(DockerImages.parse(rest))
        case "run", "create":
            let (args, notes) = try runArguments(rest)
            return arca([first] + args, notes)
        case "pull": return arca(["pull"] + (try pull(rest)))
        case "rm":
            let (args, notes) = try remove(rest)
            return arca(["delete"] + args, notes)
        case "rmi": return arca(["image", "delete"] + (try removeImages(rest)))
        case "start": return try start(rest)
        case "stop":
            let (flags, names) = try stop(rest, verb: "stop")
            return arca(["stop"] + flags + names)
        case "kill": return arca(["kill"] + rest)
        case "restart":
            let (flags, names) = try stop(rest, verb: "restart")
            guard !names.isEmpty else { throw ArcaError.message("Usage: docker restart [-t SECONDS] [-s SIGNAL] CONTAINER…") }
            return .restart(stop: flags, names: names)
        case "logs": return arca(["logs"] + (try logs(rest)))
        case "exec": return arca(["exec"] + (try exec(rest)))
        case "inspect": return try inspect(rest, type: nil)
        case "stats":
            let (args, notes) = try stats(rest)
            return arca(["stats"] + args, notes)
        case "cp": return arca(["copy"] + (try copy(rest)))
        case "export": return arca(["export"] + rest)
        case "commit":
            if let flag = rest.first(where: { $0.hasPrefix("-") && $0 != "--help" && $0 != "-h" }) {
                throw ArcaError.message("container commit takes no options, so \(flag) can't be passed on: docker commit CONTAINER IMAGE.")
            }
            return arca(["commit"] + rest)
        case "save": return arca(["image", "save"] + rest)
        case "load": return arca(["image", "load"] + rest.filter { $0 != "-q" && $0 != "--quiet" })
        case "port":
            if rest.contains("-h") || rest.contains("--help") { return .text("Usage: docker port CONTAINER [PRIVATE_PORT[/PROTO]]") }
            guard (1...2).contains(rest.count), !rest.contains(where: { $0.hasPrefix("-") }) else {
                throw ArcaError.message("Usage: docker port CONTAINER [PRIVATE_PORT[/PROTO]]")
            }
            return .port(container: rest[0], privatePort: rest.count == 2 ? rest[1] : nil)
        case "login": return arca(try login(rest))
        case "logout":
            guard rest.count <= 1, !rest.contains(where: { $0.hasPrefix("-") }) else { throw ArcaError.message("Usage: docker logout [SERVER]") }
            return arca(["registry", "logout", rest.first ?? defaultRegistry])
        case "volume": return try volume(rest)
        case "network": return try network(rest)
        case "system":
            switch rest.first {
            case "df": return arca(["system", "df"] + rest.dropFirst().filter { $0 != "-v" && $0 != "--verbose" })
            case "prune":
                let (flags, _) = try pruneFlags(Array(rest.dropFirst()), command: "system prune", allowAll: true, allowVolumes: true)
                var notes = ["Unused networks aren't part of this; docker network prune removes them."]
                if !flags.contains("--all") { notes.append("The build cache isn't either (Apple Container keeps it in the builder); docker system prune -a includes it.") }
                return arca(["prune"] + flags, notes)
            case "info": return arca(["system", "status"])
            case "events": throw unsupported("events")
            default: throw ArcaError.message("docker system \(rest.first ?? "") isn't available here; docker system df, prune and info are.")
            }
        case "compose": return arca(["compose"] + rest)
        case "buildx", "builder":
            throw ArcaError.message("docker \(first) \(rest.first ?? "") isn't available: Apple Container has one builder (container builder start|stop|status). docker build, \(first) build and \(first) prune work.")
        default:
            if unsupportedReasons[first] != nil || daemonOnly.contains(first) { throw unsupported(first) }
            if first.hasPrefix("-") { throw ArcaError.message("Arca's docker doesn't know the option \(first). docker --help lists what runs on Apple Container.") }
            throw ArcaError.message("docker \(first) isn't a docker command Arca knows. docker --help lists what runs on Apple Container.")
        }
    }

    /// Registry `login`/`logout` use when no server is named, as docker does.
    public static let defaultRegistry = "docker.io"

    /// Options docker reads before the command. None of them has a meaning without a daemon, so the harmless ones
    /// are dropped and the rest refused.
    static func withoutGlobalOptions(_ arguments: [String]) throws -> [String] {
        var args = arguments[...]
        while let token = args.first, token.hasPrefix("-") {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-h", "--help": return ["--help"]
            case "-v", "--version": return ["version"]
            case "-D", "--debug", "--tls", "--tlsverify": args = args.dropFirst()
            case "-l", "--log-level", "--config", "--tlscacert", "--tlscert", "--tlskey":
                args = args.dropFirst()
                if inline == nil { args = args.dropFirst() }
            case "-c", "--context":
                args = args.dropFirst()
                let value = inline ?? args.popFirst() ?? ""
                guard value == "default" else {
                    throw ArcaError.message("Arca's docker has no contexts: it always runs Apple Container (context \(value.isEmpty ? "?" : value)).")
                }
            case "-H", "--host":
                throw ArcaError.message("Arca's docker runs Apple Container directly, not through a daemon, so \(flag) has nothing to connect to.")
            default:
                throw ArcaError.message("Arca's docker doesn't know the option \(token). docker --help lists what runs on Apple Container.")
            }
        }
        return Array(args)
    }

    /// Docker commands with no Apple Container counterpart, and what to do instead.
    static let unsupportedReasons: [String: String] = [
        "top": "Apple Container can't list a container's processes from outside; docker exec CONTAINER ps aux works when the image has ps.",
        "pause": "Apple Container can't pause a container; stop and start it instead.",
        "unpause": "Apple Container can't pause a container; stop and start it instead.",
        "rename": "a container's name is its ID in Apple Container and can't change; create it again under the new name.",
        "update": "Apple Container can't change the CPUs or memory of an existing container; create it again with --cpus/--memory.",
        "wait": "Apple Container reports no exit codes to the command line; docker logs -f CONTAINER shows the output until you stop it.",
        "attach": "Apple Container can't attach to a running container; docker start -a attaches as it starts, and docker logs -f follows the output.",
        "events": "Apple Container has no event stream; Arca's Stats tab keeps a timeline of starts, stops and exits.",
        "diff": "Apple Container can't list a container's file changes; docker export CONTAINER -o fs.tar writes its whole filesystem.",
        "history": "Apple Container keeps no layer history; docker image inspect IMAGE shows the image's config.",
        "search": "Apple Container can't search registries; look the image up on the registry's website.",
        "import": "Apple Container can't import a root filesystem tarball; docker load reads image archives (docker save writes them).",
    ]
    static let daemonOnly: Set<String> = ["context", "swarm", "service", "stack", "node", "secret", "config", "plugin", "trust",
                                          "manifest", "checkpoint", "scout", "init", "sbom", "debug", "model", "mcp", "ai",
                                          "desktop", "extension", "offload"]

    static func unsupported(_ command: String) -> ArcaError {
        if let reason = unsupportedReasons[command] { return .message("docker \(command) isn't available: \(reason)") }
        return .message("docker \(command) needs Docker itself; Arca's docker runs Apple Container.")
    }

    static func build(_ arguments: [String], folder: String, environment: [String: String]) throws -> Route {
        // `docker build --help` shows container build's own options, which are what this command accepts.
        if arguments.contains("--help") || arguments.contains("-h") { return .arca(["build", "--help"], notes: []) }
        // Remember an explicit --progress; Terminal can draw `auto` where Arca's own jobs need `plain`.
        var progress = "auto"
        for (i, token) in arguments.enumerated() {
            if token.hasPrefix("--progress=") { progress = String(token.dropFirst(11)) }
            else if token == "--progress", arguments.indices.contains(i + 1) { progress = arguments[i + 1] }
        }
        if !["plain", "tty", "auto"].contains(progress) { progress = "auto" }
        var line = try BuildCommandLine.parse(arguments: ["docker"] + arguments, folder: folder, environment: environment)
        line.options.progress = progress
        return .build(line)
    }

    /// `docker push [--platform p] [-q] name` → `container image push`.
    static func push(_ arguments: [String]) throws -> [String] {
        var result = ["image", "push"], names: [String] = []
        var rest = arguments[...]
        while let token = rest.popFirst() {
            switch token {
            case "--platform": guard let value = rest.popFirst() else { throw ArcaError.message("--platform needs a value.") }
                result += ["--platform", value]
            case _ where token.hasPrefix("--platform="): result += ["--platform", String(token.dropFirst(11))]
            case "-q", "--quiet", "--disable-content-trust": break
            case "-a", "--all-tags": throw ArcaError.message("container image push pushes one tag at a time; name each tag.")
            case _ where token.hasPrefix("-"): throw ArcaError.message("Unknown push option \(token).")
            default: names.append(token)
            }
        }
        guard names.count == 1 else { throw ArcaError.message("Usage: docker push NAME[:TAG]") }
        return result + names
    }

    static func tag(_ arguments: [String]) throws -> [String] {
        guard arguments.count == 2, !arguments.contains(where: { $0.hasPrefix("-") }) else {
            throw ArcaError.message("Usage: docker tag SOURCE[:TAG] TARGET[:TAG]")
        }
        return ["image", "tag"] + arguments
    }

    // MARK: Translating options

    /// The next value of `flag`: inline (`--flag=value`) or the following argument.
    static func value(_ flag: String, _ inline: String?, _ args: inout ArraySlice<String>) throws -> String {
        if let inline { return inline }
        guard let next = args.popFirst() else { throw ArcaError.message("\(flag) needs a value.") }
        return next
    }

    /// `-abc` → `-a -b -c` when every letter is in `letters` (docker's combined short flags).
    static func expandShort(_ token: String, _ letters: Set<Character>) -> [String] {
        guard token.count > 2, token.hasPrefix("-"), !token.hasPrefix("--"), token.dropFirst().allSatisfy({ letters.contains($0) }) else {
            return [token]
        }
        return token.dropFirst().map { "-" + String($0) }
    }

    /// Docker `run`/`create` options that take a value and that `container run` lacks.
    static let dockerRunValueOptions: Set<String> = [
        "--restart", "-h", "--hostname", "--pull", "-c", "--cpu-shares", "--attach", "--log-driver", "--log-opt",
        "--stop-timeout", "--stop-signal", "--health-cmd", "--health-interval", "--health-retries", "--health-timeout",
        "--health-start-period", "--health-start-interval", "--expose", "--pids-limit", "--memory-swap", "--memory-reservation",
        "--memory-swappiness", "--cpu-period", "--cpu-quota", "--cpu-rt-period", "--cpu-rt-runtime", "--cpuset-cpus",
        "--cpuset-mems", "--blkio-weight", "--kernel-memory", "--net",
    ]
    /// Docker `run` options that have no counterpart and would change what the container is, so they are refused.
    static let refusedRunOptions: [String: String] = [
        "-P": "publish each port with -p HOST_PORT:CONTAINER_PORT; Apple Container has no publish-all.",
        "--publish-all": "publish each port with -p HOST_PORT:CONTAINER_PORT; Apple Container has no publish-all.",
        "--add-host": "Apple Container has no extra hosts entries; containers on one network find each other by name.",
        "--link": "containers on one network find each other by name; put both on the same --network.",
        "--volumes-from": "mount the same volumes with -v NAME:/path instead.",
        "--device": "Apple Container passes no host devices into a container.",
        "--gpus": "Apple Container passes no GPUs into a container.",
        "--ipc": "each container is its own VM, so nothing can be shared with another container.",
        "--pid": "each container is its own VM, so nothing can be shared with another container.",
        "--uts": "each container is its own VM, so nothing can be shared with another container.",
        "--userns": "each container is its own VM with its own user namespace.",
        "--cgroupns": "each container is its own VM with its own cgroups.",
        "--cgroup-parent": "each container is its own VM with its own cgroups.",
        "--security-opt": "Apple Container has no seccomp or AppArmor profiles; --cap-add/--cap-drop and --privileged work.",
        "--network-alias": "use --network NET,alias=NAME.DOMAIN (an alias needs a dot).",
        "--ip": "Apple Container gives out addresses itself.",
        "--ip6": "Apple Container gives out addresses itself.",
        "--mac-address": "use --network NET,mac=ADDRESS.",
        "--label-file": "pass each label with -l KEY=VALUE.",
        "--group-add": "use --user USER:GROUP.",
        "--isolation": "each container is always its own VM.",
        "--storage-opt": "size a volume with docker volume create --opt size=… instead.",
        "--volume-driver": "Apple Container has one volume driver.",
        "--detach-keys": "Apple Container has no detach keys; run with -d and use docker logs -f.",
        "--sig-proxy": "signals always reach the container's process.",
        "--domainname": "set --dns-domain instead.",
        "--device-cgroup-rule": "Apple Container passes no host devices into a container.",
        "--oom-score-adj": "each container is its own VM, sized with --memory.",
        "--runtime": "Apple Container picks its own runtime.",
    ]

    /// Docker `run`/`create` options → `arca run` options. Options from the image on pass through unchanged.
    static func runArguments(_ arguments: [String]) throws -> ([String], [String]) {
        var out: [String] = [], notes: [String] = []
        func note(_ text: String) { if !notes.contains(text) { notes.append(text) } }
        var args = arguments[...]
        while let token = args.first {
            if token == "--" || !token.hasPrefix("-") || token == "-" { break }
            args = args.dropFirst()
            let (flag, inline) = RunFlags.split(token)
            if let reason = refusedRunOptions[flag] { throw ArcaError.message("\(flag) isn't available on Apple Container: \(reason)") }
            switch flag {
            case "--restart":
                let policy = try value(flag, inline, &args)
                if policy != "no" { note("--restart \(policy) is left out: Apple Container has no daemon to restart containers.") }
            case "-h", "--hostname":
                _ = try value(flag, inline, &args)
                note("--hostname is left out: a container's hostname is its name, so set it with --name.")
            case "--pull":
                let policy = try value(flag, inline, &args)
                if policy != "missing" { note("--pull \(policy) is left out: Apple Container pulls only a missing image; docker pull IMAGE first to update it.") }
            case "-c", "--cpu-shares", "--cpu-period", "--cpu-quota", "--cpu-rt-period", "--cpu-rt-runtime", "--cpuset-cpus", "--cpuset-mems",
                 "--blkio-weight", "--pids-limit", "--memory-swap", "--memory-reservation", "--memory-swappiness", "--kernel-memory":
                _ = try value(flag, inline, &args)
                note("\(flag) is left out: each container is its own VM, sized with --cpus and --memory.")
            case "--oom-kill-disable":
                note("\(flag) is left out: each container is its own VM, sized with --cpus and --memory.")
            case "--cpus":
                let text = try value(flag, inline, &args)
                guard let cpus = Double(text), cpus > 0, cpus <= 1_024 else { throw ArcaError.message("--cpus takes a number, like 2.") }
                let whole = Int(cpus.rounded(.up))
                if Double(whole) != cpus { note("--cpus \(text) is rounded up to \(whole): Apple Container gives whole CPUs.") }
                out += ["--cpus", String(whole)]
            case "-a", "--attach":
                _ = try value(flag, inline, &args)   // the container's output is always attached in the foreground
            case "--log-driver", "--log-opt":
                _ = try value(flag, inline, &args)
                note("\(flag) is left out: Apple Container keeps each container's output itself (docker logs reads it).")
            case "--stop-timeout", "--stop-signal":
                _ = try value(flag, inline, &args)
                note("\(flag) is left out: give docker stop -t/-s when stopping instead.")
            case "--health-cmd", "--health-interval", "--health-retries", "--health-timeout", "--health-start-period", "--health-start-interval":
                _ = try value(flag, inline, &args)
                note("Health checks are left out: Apple Container doesn't run them.")
            case "--no-healthcheck":
                break
            case "--expose":
                _ = try value(flag, inline, &args)   // every port of a container is reachable on its network
            case "--net", "--network":
                out += ["--network", try network(try value(flag, inline, &args))]
            default:
                out.append(token)
                if inline == nil, RunFlags.valueOptions.contains(flag) || RunFlags.groupEndsInValueOption(flag), let next = args.popFirst() {
                    out.append(next)
                }
            }
        }
        return (out + args, notes)
    }

    /// A docker `--network` value for `container run`: docker's default network `bridge` is Apple Container's
    /// `default`; `host` and `container:NAME` have no counterpart, because each container is its own VM.
    static func network(_ value: String) throws -> String {
        let name = value.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? value
        switch name {
        case "bridge": return "default" + value.dropFirst(name.count)
        case "host":
            throw ArcaError.message("--network host isn't available on Apple Container: each container is its own VM with its own address. Publish ports with -p HOST_PORT:CONTAINER_PORT.")
        case _ where name.hasPrefix("container:"):
            throw ArcaError.message("--network \(name) isn't available on Apple Container: each container is its own VM, so nothing can be shared with another container.")
        default: return value
        }
    }

    /// `docker pull [-q] [--platform P] IMAGE` → `arca pull` (this Mac's platform unless --platform, as docker).
    static func pull(_ arguments: [String]) throws -> [String] {
        try arguments.compactMap { token in
            switch RunFlags.split(token).0 {
            case "-q", "--quiet", "--disable-content-trust": return nil
            case "-a", "--all-tags": throw ArcaError.message("Apple Container pulls one tag at a time; name each tag.")
            default: return token
            }
        }
    }

    /// `docker rm [-f] [-v] CONTAINER…` → `container delete [--force] CONTAINER…`.
    static func remove(_ arguments: [String]) throws -> ([String], [String]) {
        var out: [String] = [], notes: [String] = []
        for token in arguments.flatMap({ expandShort($0, ["f", "v", "l"]) }) {
            switch token {
            case "-f", "--force": out.append("--force")
            case "-v", "--volumes": notes.append("-v is left out: Apple Container keeps a container's volumes; docker volume rm deletes one.")
            case "-l", "--link": throw ArcaError.message("Apple Container has no links to remove.")
            default:
                if token.hasPrefix("-") && token != "-h" && token != "--help" { throw ArcaError.message("docker rm doesn't know \(token) here.") }
                out.append(token)
            }
        }
        return (out, notes)
    }

    /// `docker rmi [-f] [--no-prune] IMAGE…` → `container image delete IMAGE…`. `-f` means something else there
    /// (ignore missing images), and Apple Container deletes an image even while a container uses it.
    static func removeImages(_ arguments: [String]) throws -> [String] {
        try arguments.flatMap { expandShort($0, ["f"]) }.compactMap { token in
            switch token {
            case "-f", "--force", "--no-prune": return nil
            case _ where token.hasPrefix("-") && token != "-h" && token != "--help":
                throw ArcaError.message("docker rmi doesn't know \(token) here.")
            default: return token
            }
        }
    }

    /// `docker start [-a] [-i] CONTAINER…`: container start takes one container, so several start one by one.
    static func start(_ arguments: [String]) throws -> Route {
        var flags: [String] = [], names: [String] = []
        for token in arguments.flatMap({ expandShort($0, ["a", "i"]) }) {
            switch token {
            case "-a", "--attach", "-i", "--interactive", "-h", "--help": flags.append(token)
            case _ where token.hasPrefix("--detach-keys") || token.hasPrefix("--checkpoint"):
                throw ArcaError.message("\(RunFlags.split(token).0) isn't available on Apple Container.")
            case _ where token.hasPrefix("-"): throw ArcaError.message("docker start doesn't know \(token) here.")
            default: names.append(token)
            }
        }
        if names.count <= 1 { return .arca(["start"] + flags + names, notes: []) }
        guard flags.isEmpty else { throw ArcaError.message("Attach to one container at a time: docker start -a CONTAINER.") }
        return .steps(names.map { ["start", $0] })
    }

    /// `docker stop|restart [-t|--time|--timeout N] [-s SIGNAL] CONTAINER…` → container stop's `-t`/`-s`.
    static func stop(_ arguments: [String], verb: String) throws -> (flags: [String], names: [String]) {
        var flags: [String] = [], names: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-t", "--time", "--timeout": flags += ["-t", try value(flag, inline, &args)]
            case "-s", "--signal": flags += ["-s", try value(flag, inline, &args)]
            case "-h", "--help": flags.append(flag)
            case _ where token.hasPrefix("-"): throw ArcaError.message("docker \(verb) doesn't know \(token) here.")
            default: names.append(token)
            }
        }
        // docker waits 10 seconds before killing; container stop waits 5 unless told.
        if !flags.contains("-t") && !flags.contains(where: { $0 == "-h" || $0 == "--help" }) { flags = ["-t", "10"] + flags }
        return (flags, names)
    }

    /// `docker logs [-f] [-n|--tail N] CONTAINER` → container logs. Apple Container's logs carry no timestamps,
    /// so --since, --until and -t can't be honoured.
    static func logs(_ arguments: [String]) throws -> [String] {
        var out: [String] = [], names: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-f", "--follow", "-h", "--help": out.append(flag)
            case "-n", "--tail":
                let count = try value(flag, inline, &args)
                if count != "all" {
                    guard Int(count).map({ $0 >= 0 }) == true else { throw ArcaError.message("--tail takes a number of lines or all.") }
                    out += ["-n", count]
                }
            case "--since", "--until", "-t", "--timestamps", "--details":
                throw ArcaError.message("\(flag) isn't available: Apple Container's logs carry no timestamps. docker logs -n 100 CONTAINER shows the last lines.")
            case _ where token.hasPrefix("-"):
                if token.count > 2, !token.hasPrefix("--"), token.dropFirst().allSatisfy({ $0 == "f" || $0 == "t" }) {
                    if token.contains("t") { throw ArcaError.message("-t isn't available: Apple Container's logs carry no timestamps.") }
                    out.append("-f")
                } else {
                    throw ArcaError.message("docker logs doesn't know \(token) here.")
                }
            default: names.append(token)
            }
        }
        guard names.count <= 1 else { throw ArcaError.message("docker logs shows one container at a time.") }
        return out + names
    }

    /// `docker exec`: the same options as container exec, except a few docker-only ones.
    static func exec(_ arguments: [String]) throws -> [String] {
        for token in arguments {
            if !token.hasPrefix("-") { break }
            let flag = RunFlags.split(token).0
            if flag == "--privileged" { throw ArcaError.message("--privileged can't be given to exec; run the container with --privileged instead.") }
            if flag == "--detach-keys" { throw ArcaError.message("Apple Container has no detach keys.") }
        }
        return arguments
    }

    /// `docker inspect [--type T] NAME…`: `-f`/`--format` templates aren't available (pipe the JSON to jq).
    static func inspect(_ arguments: [String], type given: String?) throws -> Route {
        var type = given, names: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "--type": type = try value(flag, inline, &args)
            case "-s", "--size": break
            case "-f", "--format":
                throw ArcaError.message("--format templates aren't available; Apple Container prints JSON, so pipe it to jq: docker inspect NAME | jq '.[0]'.")
            case "-h", "--help": return .arca(["inspect", "--help"], notes: [])
            case _ where token.hasPrefix("-"): throw ArcaError.message("docker inspect doesn't know \(token) here.")
            default: names.append(token)
            }
        }
        guard !names.isEmpty else { throw ArcaError.message("Usage: docker inspect [--type container|image|volume|network] NAME…") }
        switch type {
        case nil: return .inspect(names)
        case "container": return .arca(["inspect"] + names, notes: [])
        case "image", "volume", "network": return .arca([type!, "inspect"] + names, notes: [])
        default: throw ArcaError.message("docker inspect --type takes container, image, volume or network here.")
        }
    }

    /// The `stop`/`start` pairs of `docker restart`.
    public static func restartCommands(stop flags: [String], names: [String]) -> [[String]] {
        names.flatMap { [["stop"] + flags + [$0], ["start", $0]] }
    }

    /// Where 1.8.0 keeps a container's create options (`autoRemove` is `--rm`); `container list` doesn't show them.
    public static func createOptionsPath(appRoot: String, id: String) -> String {
        (appRoot as NSString).appendingPathComponent("containers/\(id)/options.json")
    }

    /// Whether a container's `options.json` says it was run with `--rm`. Unreadable options count as no.
    public static func autoRemoves(optionsJSON data: Data?) -> Bool {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (object["autoRemove"] as? Bool) ?? false
    }

    /// Why `docker restart` won't touch these containers: Apple Container has no restart, and stopping a container
    /// run with `--rm` deletes it, where docker keeps it across a restart.
    public static func restartRefusal(autoRemoving names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let list = names.joined(separator: ", ")
        return "nothing was restarted: \(list) \(names.count == 1 ? "was" : "were") run with --rm, and Apple Container deletes such a container "
            + "when it stops, so it couldn't start again. Run it again without --rm to be able to restart it."
    }

    /// For `docker inspect` without `--type`: container inspect when every name is a container, image inspect when
    /// none is. One command prints one JSON list, so a mix of both is refused.
    public static func inspectArguments(_ names: [String], containers: Set<String>) throws -> [String] {
        let found = names.filter(containers.contains)
        if found.count == names.count { return ["inspect"] + names }
        if found.isEmpty { return ["image", "inspect"] + names }
        throw ArcaError.message("\(found.joined(separator: ", ")) \(found.count == 1 ? "is a container" : "are containers") and the rest aren't; inspect them separately (docker inspect --type image …).")
    }

    /// `docker stats [--no-stream] [--format table|json] [CONTAINER…]`.
    static func stats(_ arguments: [String]) throws -> ([String], [String]) {
        var out: [String] = [], notes: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-a", "--all": notes.append("-a is left out: Apple Container shows stats of running containers only.")
            case "--no-trunc": break
            case "--format":
                let format = try value(flag, inline, &args)
                guard ["table", "json"].contains(format) else {
                    throw ArcaError.message("docker stats --format takes table or json here; Go templates aren't available.")
                }
                out += ["--format", format]
            default: out.append(token)
            }
        }
        return (out, notes)
    }

    /// `docker cp SRC DEST` → container copy.
    static func copy(_ arguments: [String]) throws -> [String] {
        let paths = arguments.flatMap { expandShort($0, ["a", "L", "q"]) }.filter { !["-a", "--archive", "-L", "--follow-link", "-q", "--quiet"].contains($0) }
        if paths.contains("-") {
            throw ArcaError.message("docker cp - (a tar stream on stdin or stdout) isn't available: container copy copies files and folders. Name a local path instead.")
        }
        if let flag = paths.first(where: { $0.hasPrefix("-") && $0 != "-h" && $0 != "--help" }) {
            throw ArcaError.message("docker cp doesn't know \(flag) here.")
        }
        return paths
    }

    /// `docker login [-u USER] [--password-stdin] [SERVER]` → container registry login (docker.io by default).
    static func login(_ arguments: [String]) throws -> [String] {
        var out = ["registry", "login"], servers: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-u", "--username": out += ["--username", try value(flag, inline, &args)]
            case "--password-stdin", "-h", "--help": out.append(flag)
            case "-p", "--password":
                throw ArcaError.message("Pass the password on stdin instead: echo \"$TOKEN\" | docker login -u USER --password-stdin, or leave it out to be asked.")
            case _ where token.hasPrefix("-"): throw ArcaError.message("docker login doesn't know \(token) here.")
            default: servers.append(token)
            }
        }
        guard servers.count <= 1 else { throw ArcaError.message("Usage: docker login [-u USER] [--password-stdin] [SERVER]") }
        return out + [servers.first ?? defaultRegistry]
    }

    /// `docker volume …` → container volume.
    static func volume(_ arguments: [String]) throws -> Route {
        guard let sub = arguments.first else { return .text(usage) }
        var args = arguments.dropFirst()
        switch sub {
        case "create":
            var out = ["volume", "create"], names: [String] = []
            while let token = args.popFirst() {
                let (flag, inline) = RunFlags.split(token)
                switch flag {
                case "--name": names.append(try value(flag, inline, &args))
                case "-d", "--driver":
                    let driver = try value(flag, inline, &args)
                    guard driver == "local" else { throw ArcaError.message("Apple Container has one volume driver; \(driver) isn't available.") }
                case "--label": out += ["--label", try value(flag, inline, &args)]
                case "-o", "--opt": out += ["--opt", try value(flag, inline, &args)]
                case "-h", "--help": out.append(flag)
                case _ where token.hasPrefix("-"): throw ArcaError.message("docker volume create doesn't know \(token) here.")
                default: names.append(token)
                }
            }
            return .arca(out + names, notes: [])
        case "ls", "list": return .arca(["volume", "list"] + (try listOptions(Array(args), command: "volume ls")), notes: [])
        case "rm", "remove": return .arca(["volume", "delete"] + args.filter { $0 != "-f" && $0 != "--force" }, notes: [])
        case "inspect":
            if args.contains(where: { $0 == "-f" || $0.hasPrefix("--format") }) {
                throw ArcaError.message("--format templates aren't available; pipe the JSON to jq.")
            }
            return .arca(["volume", "inspect"] + args, notes: [])
        case "prune":
            let (flags, notes) = try pruneFlags(Array(args), command: "volume prune", allowAll: true)
            return .arca(["prune", "--volumes"] + flags.filter { $0 != "--all" },
                         notes: notes + ["Every Apple Container volume has a name, so this considers every volume no container uses, and lists them before asking."])
        default: throw ArcaError.message("docker volume \(sub) isn't available here; create, ls, rm, inspect and prune are.")
        }
    }

    /// `docker network …` → container network.
    static func network(_ arguments: [String]) throws -> Route {
        guard let sub = arguments.first else { return .text(usage) }
        var args = arguments.dropFirst()
        switch sub {
        case "create":
            var out = ["network", "create"], names: [String] = []
            while let token = args.popFirst() {
                let (flag, inline) = RunFlags.split(token)
                switch flag {
                case "-d", "--driver":
                    let driver = try value(flag, inline, &args)
                    guard driver == "bridge" else { throw ArcaError.message("Apple Container networks are all of one kind; the \(driver) driver isn't available.") }
                case "--subnet":
                    // docker takes IPv4 and IPv6 subnets under one flag; container network create splits them.
                    let subnet = try value(flag, inline, &args)
                    out += [subnet.contains(":") ? "--subnet-v6" : "--subnet", subnet]
                case "--label": out += ["--label", try value(flag, inline, &args)]
                case "-o", "--opt": out += ["--option", try value(flag, inline, &args)]
                case "--internal", "-h", "--help": out.append(flag)
                case "--attachable": break
                case _ where token.hasPrefix("-"):
                    throw ArcaError.message("\(flag) isn't available for Apple Container networks; --subnet, --internal, --label and -o are.")
                default: names.append(token)
                }
            }
            return .arca(out + names, notes: [])
        case "ls", "list": return .arca(["network", "list"] + (try listOptions(Array(args), command: "network ls")), notes: [])
        case "rm", "remove": return .arca(["network", "delete"] + args.filter { $0 != "-f" && $0 != "--force" }, notes: [])
        case "inspect":
            if args.contains(where: { $0 == "-f" || $0.hasPrefix("--format") }) {
                throw ArcaError.message("--format templates aren't available; pipe the JSON to jq.")
            }
            return .arca(["network", "inspect"] + args, notes: [])
        case "prune":
            let (flags, _) = try pruneFlags(Array(args), command: "network prune")
            if flags.contains("--older-than") { throw ArcaError.message("docker network prune filters aren't available here.") }
            if flags.contains("-f") { return .arca(["network", "prune"], notes: []) }
            return .confirm(question: "WARNING! This will remove all custom networks not used by at least one container.", command: ["network", "prune"])
        case "connect", "disconnect":
            throw ArcaError.message("docker network \(sub) isn't available: Apple Container sets a container's networks when it is created, so create it again with --network.")
        default: throw ArcaError.message("docker network \(sub) isn't available here; create, ls, rm, inspect and prune are.")
        }
    }

    /// `ls` options of volumes and networks: `-q` and `--format table|json`.
    static func listOptions(_ arguments: [String], command: String) throws -> [String] {
        var out: [String] = []
        var args = arguments[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-q", "--quiet", "-h", "--help": out.append(flag)
            case "--format":
                let format = try value(flag, inline, &args)
                guard ["table", "json"].contains(format) else { throw ArcaError.message("docker \(command) --format takes table or json here.") }
                out += ["--format", format]
            case "-f", "--filter": throw ArcaError.message("docker \(command) filters aren't available here; --format json with jq selects instead.")
            default: throw ArcaError.message("docker \(command) doesn't know \(token) here.")
            }
        }
        return out
    }

    /// The prune options docker commands share → `arca prune` options (which list what goes and ask first).
    static func pruneFlags(_ arguments: [String], command: String, allowAll: Bool = false, allowVolumes: Bool = false) throws -> (arguments: [String], notes: [String]) {
        var out: [String] = []
        var args = arguments.flatMap { expandShort($0, ["a", "f"]) }[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-f", "--force": out.append("-f")
            case "-a", "--all":
                guard allowAll else { throw ArcaError.message("docker \(command) doesn't know \(token) here.") }
                out.append("--all")
            case "--volumes" where allowVolumes: out.append("--volumes")
            case "--filter":
                let filter = try value(flag, inline, &args)
                guard filter.hasPrefix("until="), PruneOptions.parseDuration(String(filter.dropFirst(6))) != nil else {
                    throw ArcaError.message("docker \(command) takes only --filter until=DURATION here (like until=24h).")
                }
                out += ["--older-than", String(filter.dropFirst(6))]
            default: throw ArcaError.message("docker \(command) doesn't know \(token) here.")
            }
        }
        return (out, [])
    }

    /// `docker image prune` removes dangling images, which container image prune does; `-a` removes every unused
    /// image, which goes through `arca prune --images` so the images Apple Container itself needs stay.
    static func imagePrune(_ arguments: [String]) throws -> Route {
        let (flags, _) = try pruneFlags(arguments, command: "image prune", allowAll: true)
        if flags.contains("--older-than") { throw ArcaError.message("docker image prune filters aren't available here.") }
        guard flags.contains("--all") else {
            if flags.contains("-f") { return .arca(["image", "prune"], notes: []) }
            return .confirm(question: "WARNING! This will remove all dangling images.", command: ["image", "prune"])
        }
        return .arca(["prune", "--images"] + flags.filter { $0 != "--all" }, notes: [])
    }

    public static let usage = """
        This docker command comes from Arca and runs everything on Apple Container (it never calls another docker):
          docker run|create [OPTIONS] IMAGE [CMD]   arca run/create (--privileged, --sysctl, --size work too)
          docker ps [-a] [-q] [-n N] [-f KEY=VALUE] [--format table|json|TEMPLATE]
          docker images [-q] [--digests] [-f dangling=…|reference=…] [--format …]
          docker start|stop|restart|kill|rm|logs|exec|stats|cp|export|commit|port|inspect CONTAINER…
          docker build|push|tag|pull|rmi|save|load IMAGE…   (docker build → container build)
          docker volume|network create|ls|rm|inspect|prune, docker system df|prune|info
          docker login|logout [SERVER], docker compose …   (arca compose), docker version
        A container's ID is its name. docker images -q prints image names, which container commands take.
        Options Apple Container has no counterpart for are named when they are left out; commands it can't do
        (pause, top, attach, wait, events, …) fail with the reason. Remove this command in Arca → Settings.
        """

    // MARK: Installing the link

    /// Where the `name` link (`docker` or `arca`) goes: the first folder in `candidates` that the user can write
    /// to, where `name` is free or already Arca's. `~/.local/bin` is the fallback, and may need adding to `PATH`.
    /// Nil when every spot already has another command of that name, which Arca never replaces.
    public static func installTarget(name: String = "docker", home: String, candidates: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                                     isWritableFolder: (String) -> Bool, linkTarget: (String) -> String?,
                                     exists: (String) -> Bool) -> String? {
        let fallback = home + "/.local/bin"
        for dir in candidates + [fallback] {
            guard dir == fallback || isWritableFolder(dir) else { continue }
            let link = dir + "/" + name
            if !exists(link) || isOurs(linkTarget(link)) { return link }
        }
        return nil
    }

    /// The installed `name` link, if any: one in these folders that points at Arca's command (or an older helper).
    public static func installedLink(name: String = "docker", home: String, candidates: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                                     linkTarget: (String) -> String?) -> String? {
        (candidates + [home + "/.local/bin"]).map { $0 + "/" + name }.first { isOurs(linkTarget($0)) }
    }

    /// Other `name` commands in the folders a Terminal link goes to, or in the system's own: whichever comes first
    /// on the user's PATH runs, so Settings names them beside Arca's link (Arca reads no shell's PATH).
    public static func otherCommands(name: String = "docker", home: String,
                                     candidates: [String] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"],
                                     linkTarget: (String) -> String?, exists: (String) -> Bool) -> [String] {
        (candidates + [home + "/.local/bin"]).map { $0 + "/" + name }.filter { exists($0) && !isOurs(linkTarget($0)) }
    }

    /// A link to this command, or to an older build's helper.
    public static func isOurs(_ target: String?) -> Bool {
        target.map(isArcaExecutable) ?? false
    }

    /// A link to an older build's helper (`arca-docker`, `harbor-docker`), which `TerminalLink.relinkLegacy` repoints.
    public static func isLegacy(_ target: String?) -> Bool {
        target.map { legacyHelperNames.contains(URL(fileURLWithPath: $0).lastPathComponent) } ?? false
    }
}
