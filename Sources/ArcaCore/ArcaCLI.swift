import Foundation

/// The `arca` command: a thin layer over the `container` CLI. A handful of subcommands get Docker-style extras
/// (`run`/`create` flags, single-platform pulls, `prune`); everything else is handed to `container` unchanged.
/// It has no daemon and no state of its own: its defaults are Arca's app preferences, and every effect is a
/// `container` command it prints before running.
public enum ArcaCLI {
    public static let name = "arca"
    /// The hidden helper the app starts from its new bundle after an in-app update (`arca-cli __relaunch <pid> <app>`).
    public static let relaunchCommand = "__relaunch"

    /// What one invocation does.
    public enum Route: Equatable, Sendable {
        /// Run `container` with these arguments (they replace this process).
        case container([String])
        /// `arca prune`.
        case prune(PruneOptions)
        /// `arca image slim`.
        case imageSlim(ImageSlimOptions)
        /// `arca stats` with history options (without them it is `container stats`).
        case stats(StatsOptions)
        /// `arca usage`.
        case usage(UsageOptions)
        /// `arca up`, `arca down`, `arca compose …`.
        case compose(ComposeCommand)
        /// Print this text (a subcommand's help).
        case text(String)
        case help
        case version
    }

    /// Flags `arca` reads before the subcommand.
    public struct Globals: Equatable, Sendable {
        /// Print the `container` commands without running them.
        public var dryRun = false
        /// Don't print translated commands to stderr.
        public var quiet = false
        public init(dryRun: Bool = false, quiet: Bool = false) { self.dryRun = dryRun; self.quiet = quiet }
    }

    public struct Invocation: Equatable, Sendable {
        public var globals: Globals
        public var route: Route
        /// Things `arca` changed or noticed, printed to stderr (unless quiet).
        public var notes: [String]
        /// Whether the arguments differ from what the user typed (so the translation is worth printing).
        public var translated: Bool
        /// Printed when the command fails (e.g. a pull Arca narrowed to this Mac's platform).
        public var hintOnFailure: String? = nil
    }

    /// When a pull that Arca narrowed to `platform` fails: the image may not have that platform.
    public static func pullFailureHint(platform: String, reference: String?) -> String {
        let ref = reference ?? "IMAGE"
        return "If \(ref) has no \(platform) variant (\"unsupported platform\"), pull the one it has, e.g. "
            + "arca pull --platform linux/amd64 \(ref) (runs under Rosetta), or --all-platforms. "
            + "A failed pull can leave an empty entry in container image list; container image delete \(ref) removes it."
    }

    /// Reads one command line. `arguments` excludes the program name. `memoryAdvisor` answers `--memory auto`
    /// for a container name from its stats history (only called when that flag is used).
    public static func route(_ arguments: [String], defaults: CLIDefaults, environment: [String: String],
                             hostArchitecture: String = HostPlatform.architecture,
                             memoryAdvisor: (String) -> MemoryAdvice.Resolution? = { _ in nil }) throws -> Invocation {
        var globals = Globals()
        var rest = arguments[...]
        while let first = rest.first {
            if first == "-n" || first == "--dry-run" { globals.dryRun = true; rest = rest.dropFirst() }
            else if first == "-q" || first == "--quiet" { globals.quiet = true; rest = rest.dropFirst() }
            else { break }
        }
        let args = Array(rest)
        func plain(_ route: Route) -> Invocation { Invocation(globals: globals, route: route, notes: [], translated: false) }
        guard let verb = args.first else { return plain(.help) }
        switch verb {
        case "-h", "--help", "help":
            // `arca help run` is container's help for run.
            return args.count > 1 && verb == "help" ? plain(.container(args)) : plain(.help)
        case "--version", "version":
            return plain(.version)
        case "run", "create":
            let expanded = try RunFlags.expand(Array(args.dropFirst()), verb: verb, defaults: defaults, memoryAdvisor: memoryAdvisor)
            return Invocation(globals: globals, route: .container([verb] + expanded.arguments), notes: expanded.notes,
                              translated: expanded.arguments != Array(args.dropFirst()))
        case "pull":
            let pulled = PullPolicy.arguments(Array(args.dropFirst()), defaults: defaults, environment: environment,
                                              hostArchitecture: hostArchitecture)
            return Invocation(globals: globals, route: .container(["image", "pull"] + pulled.arguments), notes: pulled.notes,
                              translated: true, hintOnFailure: PullPolicy.hint(pulled, original: Array(args.dropFirst())))
        case "image" where args.count > 1 && args[1] == "pull", "i" where args.count > 1 && args[1] == "pull":
            let pulled = PullPolicy.arguments(Array(args.dropFirst(2)), defaults: defaults, environment: environment,
                                              hostArchitecture: hostArchitecture)
            return Invocation(globals: globals, route: .container([verb, "pull"] + pulled.arguments), notes: pulled.notes,
                              translated: pulled.arguments != Array(args.dropFirst(2)),
                              hintOnFailure: PullPolicy.hint(pulled, original: Array(args.dropFirst(2))))
        case "image" where args.count > 1 && args[1] == "slim", "i" where args.count > 1 && args[1] == "slim":
            var options = Array(args.dropFirst(2))
            if options.contains("-h") || options.contains("--help") { return plain(.text(ImageSlimOptions.usage)) }
            if options.contains("-n") || options.contains("--dry-run") {
                globals.dryRun = true
                options.removeAll { $0 == "-n" || $0 == "--dry-run" }
            }
            var slim = try ImageSlimOptions.parse(options)
            // Keep the platform `container run` picks by default, as `arca pull` does.
            if slim.platform == nil, let env = environment["CONTAINER_DEFAULT_PLATFORM"], env.split(separator: "/").count >= 2 {
                slim.platform = env
            }
            return plain(.imageSlim(slim))
        case "prune":
            if args.contains("-h") || args.contains("--help") { return plain(.help) }
            // `arca prune -n` reads as naturally as `arca -n prune`.
            var options = Array(args.dropFirst())
            if options.contains("-n") || options.contains("--dry-run") {
                globals.dryRun = true
                options.removeAll { $0 == "-n" || $0 == "--dry-run" }
            }
            return plain(.prune(try PruneOptions.parse(options)))
        case "stats":
            let rest = Array(args.dropFirst())
            if rest.contains("-h") || rest.contains("--help") { return plain(.text(StatsOptions.usage)) }
            // Without history options it is container's live view.
            guard StatsOptions.wantsHistory(rest) else { return plain(.container(args)) }
            return plain(.stats(try StatsOptions.parse(rest)))
        case "up", "down", "compose":
            let rest = Array(args.dropFirst())
            if verb == "compose" && rest.isEmpty { return plain(.text(ComposeCommand.usage)) }
            let command = try ComposeCommand.parse(rest, verb: ComposeCommand.Verb(rawValue: verb))
            if command.help { return plain(.text(ComposeCommand.usage)) }
            if command.dryRun { globals.dryRun = true }
            return plain(.compose(command))
        case "usage":
            let rest = Array(args.dropFirst())
            if rest.contains("-h") || rest.contains("--help") { return plain(.text(UsageOptions.usage)) }
            return plain(.usage(try UsageOptions.parse(rest)))
        default:
            return plain(.container(args))
        }
    }

    /// `arca [-n] [-q] docker …`: the global options and the docker arguments, which `DockerCommand` translates
    /// into `arca` arguments first (this binary linked as `docker` does the same without the `docker` word).
    public static func dockerArguments(_ arguments: [String]) -> (globals: [String], docker: [String])? {
        var globals: [String] = []
        var rest = arguments[...]
        while let first = rest.first, ["-n", "--dry-run", "-q", "--quiet"].contains(first) { globals.append(first); rest = rest.dropFirst() }
        guard rest.first == "docker" else { return nil }
        return (globals, Array(rest.dropFirst()))
    }

    public static let usage = """
        arca — Apple Container with a few Docker habits. Every other command goes to `container` unchanged.

        Usage: arca [-n|--dry-run] [-q|--quiet] <command> [arguments]

          arca run|create [flags] IMAGE [CMD]   container run/create, plus:
              --privileged              --cap-add ALL --read-only-path NONE --masked-path NONE
              --sysctl KEY=VALUE        set a kernel parameter at boot (--kernel-arg sysctl.KEY=VALUE)
              --size NAME               CPU and memory preset (\(SizePreset.builtIn.map(\.name).joined(separator: ", ")))
              --keep                    keep the container after it stops (overrides the default --rm)
              --memory auto             the 7-day memory peak of containers with this --name × 1.25
          arca pull IMAGE [--all-platforms]
                                        pull only this Mac's platform (linux/\(HostPlatform.architecture)) unless
                                        --platform, --arch or --os is given
          arca image slim IMAGE…|--all [--platform os/arch] [-n] [-f]
                                        drop the other platforms' content from images pulled for every
                                        platform, keeping the tag (arca image slim --help)
          arca prune [--containers] [--images] [--volumes] [--build-cache] [--all]
                       [--older-than 7d] [-n] [-f|--force]
                                        show what can be deleted and how much space it frees, then ask;
                                        --all is everything but volumes, which need --volumes
          arca stats [CONTAINER…] --since 24h [--every 1m] [--summary] [--format table|csv|json]
                                        read the stats history Arca records (arca stats --help);
                                        without history options, the same as container stats
          arca usage [CONTAINER…]      memory limit, peak, p95 and a suggested limit per container
          arca up [-d] [SERVICE…]       start the compose project in this folder (compose.yaml)
          arca down [-v]                stop and delete it (-v: its volumes too)
          arca compose ps|logs|exec|start|stop|restart|config|build|pull …
                                        the rest of the compose subset (arca compose --help)
          arca docker …                 docker syntax (ps, run, logs, build, …), run with Apple Container
          arca <anything else>         the same as `container <anything else>`

          -n, --dry-run   print the container commands instead of running them
          -q, --quiet     don't print translated commands

        Defaults come from Arca → Settings → Terminal. ARCA_PLATFORM=all|native and ARCA_RM=1|0 override them.
        """
}

// MARK: - Defaults

/// The CLI defaults, shared with Arca's app preferences (`dev.aliver.arca`), so the app and Terminal agree.
public struct CLIDefaults: Equatable, Sendable {
    /// Pull every platform of an image instead of only this Mac's (the app's Pull uses this too).
    public var pullAllPlatforms = false
    /// Add `--rm` to `arca run`/`create` unless `--keep` is given.
    public var removeWhenStopped = false
    /// `--size` presets.
    public var sizePresets: [SizePreset] = SizePreset.builtIn

    public init(pullAllPlatforms: Bool = false, removeWhenStopped: Bool = false, sizePresets: [SizePreset] = SizePreset.builtIn) {
        self.pullAllPlatforms = pullAllPlatforms; self.removeWhenStopped = removeWhenStopped; self.sizePresets = sizePresets
    }

    /// The app's bundle identifier, whose preferences the CLI reads.
    public static let suiteName = LegacyMigration.bundleIdentifier
    public static let pullAllPlatformsKey = "cliPullAllPlatforms"
    public static let removeWhenStoppedKey = "cliRemoveWhenStopped"
    /// JSON `[SizePreset]`; replaces the built-in presets when present.
    public static let sizePresetsKey = "cliSizePresets"

    /// Reads the preferences, then applies `ARCA_PLATFORM` (`all`/`native`) and `ARCA_RM` (`1`/`0`).
    public static func load(_ read: (String) -> Any?, environment: [String: String]) -> CLIDefaults {
        var result = CLIDefaults()
        if let value = read(pullAllPlatformsKey) as? Bool { result.pullAllPlatforms = value }
        if let value = read(removeWhenStoppedKey) as? Bool { result.removeWhenStopped = value }
        if let text = read(sizePresetsKey) as? String,
           let presets = try? JSONDecoder().decode([SizePreset].self, from: Data(text.utf8)),
           !presets.isEmpty, presets.allSatisfy({ $0.problem == nil }) {
            result.sizePresets = presets
        }
        switch environment["ARCA_PLATFORM"]?.lowercased() {
        case "all": result.pullAllPlatforms = true
        case "native": result.pullAllPlatforms = false
        default: break
        }
        switch environment["ARCA_RM"]?.lowercased() {
        case "1", "true", "yes": result.removeWhenStopped = true
        case "0", "false", "no": result.removeWhenStopped = false
        default: break
        }
        return result
    }

    /// Reads Arca's preferences: the app's own defaults inside Arca (and for the `arca` executable in
    /// Arca.app, which shares the bundle identifier), the `dev.aliver.arca` suite anywhere else.
    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment) -> CLIDefaults {
        let defaults = store()
        return load({ defaults?.object(forKey: $0) }, environment: environment)
    }

    /// Arca's preferences domain: the app's own defaults inside Arca.app, the `dev.aliver.arca` suite anywhere else.
    public static func store() -> UserDefaults? {
        Bundle.main.bundleIdentifier == suiteName ? UserDefaults.standard : UserDefaults(suiteName: suiteName)
    }
}

/// A named CPU and memory size for `--size`.
public struct SizePreset: Codable, Equatable, Sendable {
    public var name: String
    public var cpus: Int
    /// As `container` writes it: `512m`, `4g`.
    public var memory: String
    public init(name: String, cpus: Int, memory: String) { self.name = name; self.cpus = cpus; self.memory = memory }

    public static let builtIn: [SizePreset] = [
        SizePreset(name: "tiny", cpus: 1, memory: "512m"),
        SizePreset(name: "small", cpus: 2, memory: "1g"),
        SizePreset(name: "medium", cpus: 4, memory: "4g"),
        SizePreset(name: "large", cpus: 8, memory: "8g"),
    ]

    public var problem: String? {
        if name.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) == nil { return "“\(name)” is not a preset name." }
        if cpus < 1 { return "Preset \(name) needs at least one CPU." }
        if !Self.isMemory(memory) { return "Preset \(name): memory is written like 4g." }
        return nil
    }
    static func isMemory(_ text: String) -> Bool { ContainerResourceDefaults.isMemory(text) }
}

/// This Mac's architecture as an OCI platform architecture.
public enum HostPlatform {
    public static var architecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "amd64"
        #else
        "arm64"
        #endif
    }
    public static var platform: String { "linux/" + architecture }
}

// MARK: - run / create

/// `arca run` / `arca create`: expands Arca's flags into `container` flags and adds the default `--rm`.
public enum RunFlags {
    /// Options of `container run`/`create` (1.8.0) that take a separate value.
    public static let valueOptions: Set<String> = [
        "-e", "--env", "--env-file", "--gid", "-u", "--user", "--uid", "-w", "--workdir", "--cwd", "--ulimit",
        "-c", "--cpus", "-m", "--memory", "-a", "--arch", "--cap-add", "--cap-drop", "--cidfile",
        "--dns", "--dns-domain", "--dns-option", "--dns-search", "--entrypoint", "--init-image",
        "-k", "--kernel", "--kernel-arg", "-l", "--label", "--masked-path", "--max-concurrent-downloads",
        "--mount", "--name", "--network", "--os", "--platform", "-p", "--publish", "--publish-socket",
        "--read-only-path", "--runtime", "--scheme", "--shm-size", "--tmpfs", "-v", "--volume", "--progress",
    ]

    /// What `--privileged` stands for: every capability and no read-only or masked paths, as `container machine`
    /// configures its VMs. `/proc/sys` is writable because it is no longer in the read-only set.
    public static let privilegedArguments = ["--cap-add", "ALL", "--read-only-path", "NONE", "--masked-path", "NONE"]

    public struct Expansion: Equatable, Sendable {
        public var arguments: [String]
        public var notes: [String]
    }

    /// Expands the arguments after `run`/`create`. Arca's flags are only read before the image; everything from
    /// the image on is passed through unchanged.
    public static func expand(_ arguments: [String], verb: String = "run", defaults: CLIDefaults,
                              memoryAdvisor: (String) -> MemoryAdvice.Resolution? = { _ in nil }) throws -> Expansion {
        var out: [String] = []
        var added: [String] = []
        var notes: [String] = []
        var hasRemove = false, keep = false, explicitCPUs = false, explicitMemory = false, autoMemory = false
        var name: String?
        var size: SizePreset?
        var i = 0
        var imageIndex: Int?

        func value(_ flag: String) throws -> String {
            guard i + 1 < arguments.count else { throw ArcaError.message("\(flag) needs a value.") }
            i += 1
            return arguments[i]
        }

        while i < arguments.count {
            let token = arguments[i]
            if token == "-h" || token == "--help" { return Expansion(arguments: arguments, notes: []) }
            // `--` ends the options: Arca's additions go before it, like before the image.
            if token == "--" { imageIndex = i; break }
            if !token.hasPrefix("-") || token == "-" { imageIndex = i; break }

            let (flag, inline) = split(token)
            switch flag {
            case "--privileged":
                guard inline == nil else { throw ArcaError.message("--privileged takes no value.") }
                added += privilegedArguments
            case "--sysctl":
                let spec = try inline ?? value(flag)
                let (args, note) = try sysctlArguments(spec)
                added += args
                if let note { notes.append(note) }
            case "--size":
                let name = try inline ?? value(flag)
                guard let preset = defaults.sizePresets.first(where: { $0.name == name.lowercased() }) else {
                    throw ArcaError.message("No size preset named “\(name)”. Presets: \(defaults.sizePresets.map(\.name).joined(separator: ", ")).")
                }
                size = preset
            case "--keep":
                guard inline == nil else { throw ArcaError.message("--keep takes no value.") }
                keep = true
            case "--rm", "--remove":
                hasRemove = true
                out.append(token)
            case let memory where (memory == "-m" || memory == "--memory")
                && (inline ?? (i + 1 < arguments.count ? arguments[i + 1] : "")).lowercased() == "auto":
                if inline == nil { i += 1 }
                autoMemory = true
            default:
                if flag == "-c" || flag == "--cpus" { explicitCPUs = true }
                if flag == "-m" || flag == "--memory" { explicitMemory = true }
                out.append(token)
                if inline == nil, valueOptions.contains(flag) || groupEndsInValueOption(flag) { out.append(try value(flag)) }
                if flag == "--name" { name = out.last.map { inline ?? $0 } }
            }
            i += 1
        }

        if keep && hasRemove { throw ArcaError.message("--keep and --rm contradict each other.") }
        if autoMemory && explicitMemory { throw ArcaError.message("--memory auto and another --memory contradict each other.") }
        if autoMemory {
            if let name, let advice = memoryAdvisor(name) {
                added += ["--memory", advice.memory]
                explicitMemory = true
                notes.append(advice.note(name: name))
            } else if let name {
                notes.append("--memory auto: no stats history for \(name), so it gets \(size.map { "the \($0.name) preset's" } ?? "the default") memory.")
            } else {
                notes.append("--memory auto needs --name to find the history of earlier containers with that name; using \(size.map { "the \($0.name) preset's" } ?? "the default") memory.")
            }
        }
        if let size {
            if !explicitCPUs { added += ["--cpus", String(size.cpus)] }
            if !explicitMemory { added += ["--memory", size.memory] }
        }
        if defaults.removeWhenStopped && !hasRemove && !keep {
            added.append("--rm")
            notes.append("Added --rm (Arca's default); pass --keep to keep the container after it stops.")
        }
        out += added
        if let imageIndex { out += arguments[imageIndex...] }
        return Expansion(arguments: out, notes: notes)
    }

    /// `--sysctl key=value` → `--kernel-arg sysctl.key=value`. Each container is its own VM sharing the VM's
    /// network namespace, so a boot-time kernel parameter is the container's sysctl. Per-interface keys
    /// (`net.ipv4.conf.eth0.…`) don't exist yet at boot, so they become the `all` and `default` keys.
    public static func sysctlArguments(_ spec: String) throws -> ([String], String?) {
        guard let equals = spec.firstIndex(of: "=") else { throw ArcaError.message("--sysctl is written KEY=VALUE, like net.ipv4.ip_forward=1.") }
        var key = String(spec[..<equals]).replacingOccurrences(of: "/", with: ".")
        let value = String(spec[spec.index(after: equals)...])
        guard key.range(of: #"^[A-Za-z0-9_]+(\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil else {
            throw ArcaError.message("“\(key)” is not a sysctl name such as net.ipv4.ip_forward.")
        }
        guard !value.isEmpty, !value.contains("\""), value.rangeOfCharacter(from: .newlines) == nil,
              !value.contains("\t") else {
            throw ArcaError.message("The value of \(key) must be non-empty and contain no quotes, tabs or newlines.")
        }
        // The kernel reads a quoted value on its command line as one parameter.
        let rendered = value.contains(" ") ? "\"\(value)\"" : value
        let parts = key.split(separator: ".").map(String.init)
        if parts.count >= 5, parts[0] == "net", parts[1] == "ipv4" || parts[1] == "ipv6", parts[2] == "conf" || parts[2] == "neigh",
           !["all", "default", "lo"].contains(parts[3]) {
            let interface = parts[3]
            var defaultKey = parts; defaultKey[3] = "default"
            let defaultName = defaultKey.joined(separator: ".")
            // `neigh` has only a `default` table (no `all`); `conf.all` also covers interfaces that already exist.
            guard parts[2] == "conf" else {
                return (["--kernel-arg", "sysctl.\(defaultName)=\(rendered)"],
                        "\(interface) doesn't exist when the kernel starts, so \(parts.joined(separator: ".")) is set as \(defaultName).")
            }
            var allKey = parts; allKey[3] = "all"
            key = allKey.joined(separator: ".")
            return (["--kernel-arg", "sysctl.\(key)=\(rendered)", "--kernel-arg", "sysctl.\(defaultName)=\(rendered)"],
                    "\(interface) doesn't exist when the kernel starts, so \(parts.joined(separator: ".")) is set as \(key) and \(defaultName).")
        }
        return (["--kernel-arg", "sysctl.\(key)=\(rendered)"], nil)
    }

    /// `-dp`, `-itv`: grouped short flags whose last one takes the next argument as its value.
    static func groupEndsInValueOption(_ token: String) -> Bool {
        guard token.count > 2, token.hasPrefix("-"), !token.hasPrefix("--"), token.dropFirst().allSatisfy(\.isLetter),
              let last = token.last else { return false }
        return valueOptions.contains("-" + String(last))
    }

    /// `--name=value` → (`--name`, `value`); anything else → (token, nil).
    static func split(_ token: String) -> (String, String?) {
        guard token.hasPrefix("--"), let equals = token.firstIndex(of: "=") else { return (token, nil) }
        return (String(token[..<equals]), String(token[token.index(after: equals)...]))
    }
}

// MARK: - pull

/// Which platforms a pull fetches. `container image pull` without a platform fetches every platform an image
/// has (a multi-arch image can be ten times the size of the one this Mac runs); `container run` only fetches the
/// one it needs. Arca pulls this Mac's platform unless told otherwise.
public enum PullPolicy {
    public struct Result: Equatable, Sendable {
        public var arguments: [String]
        public var notes: [String]
    }

    /// The arguments after `image pull`, with `--platform linux/<arch>` added when no platform was chosen.
    /// `--all-platforms` is Arca's and is removed.
    public static func arguments(_ arguments: [String], defaults: CLIDefaults, environment: [String: String],
                                 hostArchitecture: String = HostPlatform.architecture) -> Result {
        if arguments.contains("-h") || arguments.contains("--help") { return Result(arguments: arguments, notes: []) }
        var args = arguments
        let allPlatforms = args.contains("--all-platforms")
        args.removeAll { $0 == "--all-platforms" }
        let choosesPlatform = args.contains { token in
            let flag = RunFlags.split(token).0
            return flag == "--platform" || flag == "--arch" || flag == "-a" || flag == "--os"
        }
        if allPlatforms || choosesPlatform || defaults.pullAllPlatforms { return Result(arguments: args, notes: []) }
        if let env = environment["CONTAINER_DEFAULT_PLATFORM"], !env.isEmpty { return Result(arguments: args, notes: []) }
        let platform = "linux/" + hostArchitecture
        return Result(arguments: ["--platform", platform] + args,
                      notes: ["Pulling only \(platform); pass --all-platforms for every platform."])
    }

    /// The failure hint for a pull whose platform Arca added, else nil.
    static func hint(_ result: Result, original: [String]) -> String? {
        guard result.arguments.first == "--platform", original.first != "--platform", result.arguments.count > 1 else { return nil }
        let reference = original.last(where: { !$0.hasPrefix("-") })
        return ArcaCLI.pullFailureHint(platform: result.arguments[1], reference: reference)
    }

    /// The platform the app's Pull adds, or nil when it pulls every platform.
    public static func appPlatform(defaults: CLIDefaults, environment: [String: String] = [:],
                                   hostArchitecture: String = HostPlatform.architecture) -> String? {
        let args = arguments(["x"], defaults: defaults, environment: environment, hostArchitecture: hostArchitecture).arguments
        return args.first == "--platform" ? args[1] : nil
    }

    /// The app's Pull: `image pull [--platform linux/<arch>] reference`.
    public static func appArguments(reference: String, defaults: CLIDefaults, environment: [String: String] = [:],
                                    hostArchitecture: String = HostPlatform.architecture) -> [String] {
        ["image", "pull"] + arguments([reference], defaults: defaults, environment: environment, hostArchitecture: hostArchitecture).arguments
    }
}

// MARK: - prune

public struct PruneOptions: Equatable, Sendable {
    public var containers = false
    /// Unused tagged images (dangling images and orphaned layers are always included with containers/images).
    public var images = false
    public var volumes = false
    public var buildCache = false
    /// Only stopped containers idle for at least this long.
    public var olderThan: TimeInterval?
    public var force = false
    public init(containers: Bool = false, images: Bool = false, volumes: Bool = false, buildCache: Bool = false,
                olderThan: TimeInterval? = nil, force: Bool = false) {
        self.containers = containers; self.images = images; self.volumes = volumes; self.buildCache = buildCache
        self.olderThan = olderThan; self.force = force
    }

    /// With no category flags: stopped containers plus dangling images and orphaned layers. `--all` is every
    /// category but volumes.
    public static func parse(_ arguments: [String]) throws -> PruneOptions {
        var options = PruneOptions()
        var any = false
        var i = 0
        while i < arguments.count {
            let (flag, inline) = RunFlags.split(arguments[i])
            switch flag {
            case "--containers": options.containers = true; any = true
            case "--images": options.images = true; any = true
            case "--volumes": options.volumes = true; any = true
            case "--build-cache": options.buildCache = true; any = true
            // Like `docker system prune --all`, volumes (data) only go with an explicit --volumes.
            case "-a", "--all": options.containers = true; options.images = true; options.buildCache = true; any = true
            case "-f", "--force": options.force = true
            case "--older-than":
                let text: String
                if let inline { text = inline } else {
                    guard i + 1 < arguments.count else { throw ArcaError.message("--older-than needs a duration such as 7d.") }
                    i += 1; text = arguments[i]
                }
                guard let seconds = parseDuration(text) else { throw ArcaError.message("“\(text)” is not a duration such as 12h, 7d or 2w.") }
                options.olderThan = seconds
            default: throw ArcaError.message("arca prune doesn't know \(arguments[i]). See arca --help.")
            }
            i += 1
        }
        // With no category, stopped containers; --older-than only filters containers, so it always includes them.
        if !any || options.olderThan != nil { options.containers = true }
        return options
    }

    /// `30m`, `12h`, `7d`, `2w`.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        guard let unit = text.last, let number = Double(text.dropLast()), number > 0 else { return nil }
        switch unit {
        case "m": return number * 60
        case "h": return number * 3600
        case "d": return number * 86_400
        case "w": return number * 604_800
        default: return nil
        }
    }
}

/// What `arca prune` deletes, built from the same `DiskOverview` as the app's disk panel. Everything is deleted
/// by exact id or name, never with `container prune` or `image prune --all` (which would take the builder or the
/// hidden init image), and the commands run in order: containers first, so their images and volumes are free.
public struct PrunePlan: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public var title: String
        public var items: [DiskOverview.Item]
        public var bytes: Int64?
        public var note: String?
    }
    public var sections: [Section]
    public var commands: [[String]]
    /// Stopped containers kept because they were active more recently than `--older-than`.
    public var keptRecent: [String]
    /// Why something the options asked for was left alone (printed with the report).
    public var notes: [String] = []

    public var isEmpty: Bool { commands.isEmpty }
    public var totalBytes: Int64 { sections.reduce(0) { $0 + max(0, $1.bytes ?? 0) } }

    /// Why images must stay, or nil when unused ones can go. A cluster made with `--shared-image-store` runs its pods
    /// from this Mac's image store, so images no container uses can still be in use there (dangling ones too, when a
    /// pod pulled by digest); without a readable cluster list (nil) that can't be ruled out.
    public static func imageHold(clusters: [ClusterRecord]?) -> String? {
        guard let clusters else {
            return "the cluster list could not be read, and a cluster made with --shared-image-store runs its pods from these images"
        }
        let shared = clusters.filter(\.sharedImageStore).map(\.name)
        guard !shared.isEmpty else { return nil }
        return "cluster \(DiskOverview.formatItemList(shared)) shares this Mac's image store, so its pods can use images no container uses"
    }

    /// - Parameters:
    ///   - lastActive: per container id, when it last ran or was created (newest known).
    ///   - imageHold: `imageHold(clusters:)`; when set, no image is deleted and the plan says why.
    public static func make(overview: DiskOverview, containers: [ContainerRow], volumes: [VolumeRecord],
                            options: PruneOptions, lastActive: [String: Date], imageHold: String? = nil,
                            now: Date = Date()) -> PrunePlan {
        var sections: [Section] = []
        var commands: [[String]] = []
        var kept: [String] = []
        var notes: [String] = []

        func bytes(_ items: [DiskOverview.Item]) -> Int64? {
            let known = items.compactMap(\.bytes)
            return known.isEmpty ? nil : known.reduce(0) { $0 + max(0, $1) }
        }

        // Containers
        var deleted = Set<String>()
        if options.containers {
            var picked: [DiskOverview.Item] = []
            for item in overview.containers.selectableItems {
                if let olderThan = options.olderThan {
                    guard let last = lastActive[item.id], now.timeIntervalSince(last) >= olderThan else { kept.append(item.name); continue }
                }
                picked.append(item)
            }
            if !picked.isEmpty {
                deleted = Set(picked.map(\.id))
                sections.append(Section(title: "Stopped containers", items: picked, bytes: bytes(picked), note: nil))
                commands.append(["delete"] + picked.map(\.id))
            }
        }

        // Volumes: unattached ones, plus those only the deleted containers mount.
        if options.volumes {
            let summaries = SwitchboardVolumeSummary.build(volumes: volumes, containers: containers)
            let freed = Set(summaries.filter { $0.isMounted && !$0.mounts.isEmpty && $0.mounts.allSatisfy { deleted.contains($0.containerID) } }
                .map(\.volume.name))
            let picked = overview.volumes.items.filter { $0.state == .unattached || freed.contains($0.id) }
            if !picked.isEmpty {
                sections.append(Section(title: "Unused volumes", items: picked, bytes: bytes(picked), note: nil))
                commands.append(["volume", "delete"] + picked.map(\.id))
            }
        }

        // Images: dangling ones always (with `image prune`, which also drops orphaned layers); unused tagged images
        // and those only the deleted containers used, with --images.
        let imageSectionStart = sections.count, imageCommandStart = commands.count
        var imageDeletes: [DiskOverview.Item] = []
        if options.images {
            let unused = overview.images.items.filter { $0.state == .unused }
            let freedCandidates = overview.imagesFreedByDeletingStoppedContainers.filter { item in
                let users = containers.filter { ImageReference.sameImage($0.image, item.id) }
                return !users.isEmpty && users.allSatisfy { deleted.contains($0.id) }
            }
            var seen = Set<String>()
            imageDeletes = (unused + freedCandidates).filter { seen.insert($0.id).inserted }
            if !imageDeletes.isEmpty {
                sections.append(Section(title: "Unused images", items: imageDeletes, bytes: bytes(imageDeletes),
                                        note: "Images share layers, so the space freed can be less."))
                commands.append(["image", "delete"] + imageDeletes.map(\.id))
            }
        }
        let dangling = options.containers || options.images ? overview.images.danglingItems : []
        if !dangling.isEmpty {
            sections.append(Section(title: "Dangling images", items: dangling, bytes: bytes(dangling), note: nil))
        }
        if !dangling.isEmpty || !imageDeletes.isEmpty || (options.images && overview.images.reclaimableBytes > 0) {
            commands.append(["image", "prune"])
        }
        if let imageHold, commands.count > imageCommandStart {
            sections.removeSubrange(imageSectionStart...)
            commands.removeSubrange(imageCommandStart...)
            notes.append("Images kept: \(imageHold).")
        }

        // Build cache: the BuildKit builder's whole rootfs.
        if options.buildCache, !overview.buildCache.items.isEmpty {
            sections.append(Section(title: "Build cache", items: overview.buildCache.items, bytes: bytes(overview.buildCache.items),
                                    note: "Deletes the builder; the next build starts a fresh one."))
            commands.append(["builder", "delete", "--force"])
        }

        return PrunePlan(sections: sections, commands: commands, keptRecent: kept, notes: notes)
    }

    /// The report printed before asking.
    public func report() -> String {
        guard !isEmpty else {
            var text = "Nothing to prune."
            if !keptRecent.isEmpty { text += " Kept \(keptRecent.count) recently used stopped container\(keptRecent.count == 1 ? "" : "s")." }
            return ([text] + notes).joined(separator: "\n")
        }
        var lines: [String] = []
        for section in sections {
            let size = section.bytes.map { DiskOverview.formatBytes($0) } ?? "size unknown"
            lines.append("\(section.title) (\(section.items.count), \(size))")
            for item in section.items {
                lines.append("  " + item.name + (item.bytes.map { "  " + DiskOverview.formatBytes($0) } ?? ""))
            }
            if let note = section.note { lines.append("  " + note) }
        }
        if !keptRecent.isEmpty {
            lines.append("Kept, active more recently: " + DiskOverview.formatItemList(keptRecent))
        }
        lines += notes
        lines.append("Frees about \(DiskOverview.formatBytes(totalBytes)).")
        return lines.joined(separator: "\n")
    }
}

/// Everything `arca prune` reads, with the same commands and parsers as the app's Disk panel.
public struct PruneInventory: Sendable {
    public var overview: DiskOverview
    public var containers: [ContainerRow]
    public var volumes: [VolumeRecord]
    /// Nil when `cluster list` could not be read (see `PrunePlan.imageHold`).
    public var clusters: [ClusterRecord]?

    /// Reads the engine's lists. Containers, images and volumes must be readable; the rest only refine the plan
    /// (without `system status` there are no per-container sizes, without builder status no build cache).
    public static func read(_ config: RuntimeConfig) async throws -> PruneInventory {
        @Sendable func json(_ args: [String]) async -> String? { try? await Runner.checked(config.nativeCommand(args), timeout: 20) }
        let containerJSON = try await Runner.checked(config.nativeCommand(["list", "--all", "--format", "json"]), timeout: 20)
        let imageResult = try await Runner.run(config.nativeCommand(["image", "list", "--format", "json"]), timeout: 20)
        let volumeJSON = try await Runner.checked(config.nativeCommand(["volume", "list", "--format", "json"]), timeout: 20)
        async let dfJSON = json(["system", "df", "--format", "json"])
        async let statusJSON = json(["system", "status", "--format", "json"])
        async let clusterJSON = json(["cluster", "list", "--format", "json"])
        async let machineJSON = json(["machine", "list", "--format", "json"])
        let builderResult = try? await Runner.run(config.nativeCommand(["builder", "status", "--format", "json"]), timeout: 20)

        let containers = try NativeParser.containers(containerJSON)
        let images = try NativeParser.imageListing(output: imageResult.output, errorOutput: imageResult.errorOutput,
                                                   status: imageResult.status).rows
        let volumes = VolumeRecord.withAllocatedSizes(try VolumeRecord.parseJSON(volumeJSON))
        let df = await dfJSON.flatMap { try? SystemDiskUsage.parse($0) }
        let status = await statusJSON.flatMap { try? SystemStatusInfo.parse($0) }
        let clusterList = await clusterJSON.flatMap { try? NativeParser.clusters($0) }
        let clusters = clusterList ?? []
        let machines = await machineJSON.flatMap { try? MachineRecord.parseJSON($0) } ?? []
        let builder = builderResult.flatMap { $0.status == 0 ? (try? BuilderStatus.parseJSON($0.output)) ?? nil : nil }
        let scan = (status?.appRoot).map { $0.isEmpty ? DiskStorageSnapshot() : DiskStorageScanner.scan(appRoot: $0) } ?? DiskStorageSnapshot()
        let overview = DiskOverview.build(diskUsage: df, containers: containers, volumes: volumes, images: images,
                                          clusters: clusters, machines: machines, builder: builder,
                                          bundleSizes: scan.bundleSizes, machineSizes: scan.machineSizes, hostDisk: nil)
        return PruneInventory(overview: overview, containers: containers, volumes: volumes, clusters: clusterList)
    }

    /// When each container was last active: the newest of its creation, its last start and the app's stats history.
    public func lastActive(history: [String: Date]) -> [String: Date] {
        var result: [String: Date] = [:]
        for row in containers {
            let dates = [row.details?.created, row.details?.started, history[row.id]].compactMap { $0 }
            if let newest = dates.max() { result[row.id] = newest }
        }
        return result
    }
}
