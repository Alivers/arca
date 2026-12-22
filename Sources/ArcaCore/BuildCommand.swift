import Foundation

/// A build command as people write it in READMEs, scripts and shell history (`docker build`, `docker buildx build`,
/// `docker image build`, `podman build`, `container build`, or just the flags), turned into `BuildOptions` for
/// `container build`. Relative paths resolve against `folder`, as they would in a shell started there.
///
/// Nothing is evaluated: `$VAR`, `$(…)` and globs stay literal text, and anything after `&&`, `;` or `|` is dropped.
public struct BuildCommandLine: Equatable, Sendable {
    public var options: BuildOptions
    /// What was left out or changed, one short sentence each, for the form to show.
    public var notes: [String]

    public init(options: BuildOptions, notes: [String] = []) { self.options = options; self.notes = notes }

    /// True when `text` reads as a build command rather than another ⌘K phrase.
    public static func recognizes(_ text: String) -> Bool {
        guard let tokens = try? ArgumentTokenizer.split(joinContinuations(text)) else { return false }
        return (try? strip(tokens)) != nil
    }

    /// Parses one pasted line (continuation backslashes are allowed) into build options.
    public static func parse(_ text: String, folder: String) throws -> BuildCommandLine {
        let tokens = try ArgumentTokenizer.split(joinContinuations(text))
        var parsed = try parse(arguments: tokens, folder: folder)
        // Arca reads build output line by line, so a pasted --progress tty becomes plain.
        parsed.options.progress = "plain"
        if tokens.contains(where: { $0.contains("$") }) { parsed.notes.append("$ is not expanded: replace variables with their values.") }
        return parsed
    }

    /// Parses an argv as the shell already split it, such as the Terminal `docker` command receives.
    public static func parse(arguments tokens: [String], folder: String, environment: [String: String] = [:]) throws -> BuildCommandLine {
        var notes: [String] = []
        var words = tokens
        if let cut = words.firstIndex(where: { ["&&", "||", ";", "|", "&"].contains($0) }) {
            words = Array(words[..<cut])
            notes.append("Only the build command is used; what follows \(tokens[cut]) is left out.")
        }
        let stripped = try strip(words)
        let style = stripped.style
        var options = BuildOptions()
        options.progress = "plain"
        var platforms: [String] = [], arches: [String] = [], oses: [String] = []
        var positionals: [String] = []
        var dropped: [String] = []
        for assignment in stripped.environment {
            let key = String(assignment.prefix { $0 != "=" }), value = String(assignment.drop { $0 != "=" }.dropFirst())
            if key == "DOCKER_DEFAULT_PLATFORM" { platforms.append(value) }
            else if !["DOCKER_BUILDKIT", "BUILDKIT_PROGRESS", "COMPOSE_DOCKER_CLI_BUILD"].contains(key) { notes.append("\(key) is not passed to the build.") }
        }
        if platforms.isEmpty, let platform = environment["DOCKER_DEFAULT_PLATFORM"], !platform.isEmpty { platforms.append(platform) }

        var rest = stripped.arguments[...]
        func value(for flag: String, inline: String?) throws -> String {
            if let inline { return inline }
            guard let next = rest.popFirst() else { throw ArcaError.message("\(flag) needs a value.") }
            return next
        }
        while let token = rest.popFirst() {
            if token == "--" { positionals += rest; break }
            guard token.hasPrefix("-"), token != "-" else { positionals.append(token); continue }
            // `--flag=value`, `-tvalue` and `-t value` all name the same option.
            var flag = token, inline: String?
            if token.hasPrefix("--"), let eq = token.firstIndex(of: "=") {
                flag = String(token[..<eq]); inline = String(token[token.index(after: eq)...])
            } else if !token.hasPrefix("--"), token.count > 2 {
                let short = String(token.prefix(2))
                if Self.valueFlags(style).contains(short) { flag = short; inline = String(token.dropFirst(2)) }
                else if token.dropFirst().allSatisfy({ Self.booleanShorts.contains($0) }) {
                    rest = (token.dropFirst().map { "-" + String($0) } + rest)[...]; continue
                }
            }
            func bool() -> Bool { inline.map { !["false", "0"].contains($0.lowercased()) } ?? true }
            switch flag {
            case "-t", "--tag": options.tags.append(try value(for: flag, inline: inline))
            case "-f", "--file":
                let file = try value(for: flag, inline: inline)
                options.dockerfile = file == "-" ? "-" : resolve(file, in: folder)
            case "--build-arg":
                let arg = try value(for: flag, inline: inline)
                if arg.contains("=") { options.buildArgs.append(arg) }
                else if let env = environment[arg] { options.buildArgs.append(arg + "=" + env) }
                // docker drops an unset KEY; the builder shim would set it to "" and hide the Dockerfile's ARG default.
                else { notes.append("--build-arg \(arg) has no value here, so it is left out (as docker does when it is unset); write \(arg)=value.") }
            case "--label", "-l": options.labels.append(try value(for: flag, inline: inline))
            case "--secret": options.secrets.append(try secret(try value(for: flag, inline: inline), folder: folder, environment: environment))
            case "--ssh":
                let ssh = try value(for: flag, inline: inline)
                if ssh == "default" || ssh.hasPrefix("default=") { options.ssh = true }
                else { notes.append("Only --ssh default is supported; --ssh \(ssh) is left out.") }
                if ssh.hasPrefix("default=") { notes.append("--ssh default uses the agent in SSH_AUTH_SOCK, not \(ssh.dropFirst(8)).") }
            case "--target": options.target = try value(for: flag, inline: inline)
            case "--platform": platforms.append(try value(for: flag, inline: inline))
            case "-a", "--arch": arches.append(try value(for: flag, inline: inline))
            case "--os": oses.append(try value(for: flag, inline: inline))
            case "--no-cache": options.noCache = bool()
            case "--pull": options.pull = bool()
            case "--push": options.push = bool()
            case "--load": break
            case "-q", "--quiet": options.quiet = bool()
            case "--progress":
                let progress = try value(for: flag, inline: inline)
                options.progress = ["plain", "tty", "auto"].contains(progress) ? progress : "auto"
            case "-o", "--output":
                let output = try value(for: flag, inline: inline)
                switch try Self.output(output, folder: folder) {
                case .load: break
                case .push: options.push = true
                case .export(let value): options.output = value
                }
            case "-c", "--cpus", "-m", "--memory":
                // container build sizes the builder VM; docker's -c (CPU shares) and -m limit RUN steps instead.
                let flagValue = try value(for: flag, inline: inline)
                if style == .docker { dropped.append(flag + " " + flagValue) }
                else if flag.hasPrefix("-c") || flag == "--cpus" { options.cpus = flagValue } else { options.memory = flagValue }
            case "--debug", "-D": options.debug = bool()
            case "--dns", "--dns-domain", "--dns-option", "--dns-search", "--vsock-port", "--cache-in", "--cache-out":
                // container build options Arca's form doesn't carry; kept only so the value isn't read as the context.
                let flagValue = try value(for: flag, inline: inline)
                dropped.append(flag + " " + flagValue)
            case "--rm", "--force-rm", "--compress", "--disable-content-trust", "--squash", "--check":
                // No effect on the result in container build, or not applicable: no image layers to squash.
                if flag == "--squash" { notes.append("--squash is left out; container build keeps the layers.") }
            default:
                if Self.valueFlags(style).contains(flag) {
                    let flagValue = try value(for: flag, inline: inline)
                    dropped.append(flag + " " + flagValue)
                } else {
                    throw ArcaError.message("Unknown option \(flag). Remove it, or write --flag=value.")
                }
            }
        }
        if !dropped.isEmpty {
            notes.append("container build has no " + dropped.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ") + "; left out.")
        }

        if positionals.count == 2, !options.tags.isEmpty || !ImageReference.isValid(positionals[0]) {
            throw ArcaError.message("A build takes one context folder; \(positionals.map(Command.quote).joined(separator: " ")) is two.")
        }
        if positionals.count == 2 {
            // Arca's older shorthand: `build <tag> <folder>`.
            options.tags.append(positionals.removeFirst())
        }
        guard positionals.count <= 1 else { throw ArcaError.message("A build takes one context folder.") }
        let context = positionals.first ?? ""
        if context.isEmpty { throw ArcaError.message("Add the build context, usually . for the current folder.") }
        if context == "-" { throw ArcaError.message("container build can't read the context from standard input; use a folder.") }
        if context.contains("://") || context.hasPrefix("git@") || context.hasPrefix("github.com/") {
            throw ArcaError.message("container build needs a local folder as the context; clone \(context) first.")
        }
        options.context = resolve(context, in: folder)

        if platforms.isEmpty, !arches.isEmpty || !oses.isEmpty {
            for os in oses.isEmpty ? ["linux"] : oses.flatMap({ $0.split(separator: ",").map(String.init) }) {
                for arch in arches.isEmpty ? ["arm64"] : arches.flatMap({ $0.split(separator: ",").map(String.init) }) {
                    platforms.append(os + "/" + arch)
                }
            }
        }
        options.platform = platforms.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: ",")
        return BuildCommandLine(options: options, notes: notes)
    }

    /// The command line that rebuilds `options`, with paths inside `folder` written relative to it.
    public static func render(_ options: BuildOptions, folder: String) -> String {
        var args = options.commandArguments()
        // `--progress plain` is how Arca reads output, not something the user chose.
        if let i = args.firstIndex(of: "--progress"), args.indices.contains(i + 1), args[i + 1] == "plain" { args.removeSubrange(i...(i + 1)) }
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        func relative(_ path: String) -> String {
            if path == folder { return "." }
            if !folder.isEmpty, path.hasPrefix(folder + "/") { return String(path.dropFirst(folder.count + 1)) }
            return path
        }
        if let i = args.firstIndex(of: "--file"), args.indices.contains(i + 1) { args[i + 1] = relative(args[i + 1]) }
        args[args.count - 1] = relative(args[args.count - 1])
        // Not a container build flag: this parser reads it back as "push every tag afterwards".
        if options.push { args.insert("--push", at: args.count - 1) }
        return (["container"] + args).map(Command.quote).joined(separator: " ")
    }

    // MARK: Pieces

    public enum Style: Sendable { case docker, container }

    /// Drops env assignments, `sudo`, the program and the subcommand path. Throws when this is not a build command.
    static func strip(_ tokens: [String]) throws -> (style: Style, environment: [String], arguments: [String]) {
        var words = tokens[...]
        var environment: [String] = []
        while let first = words.first, first.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
            environment.append(first); words.removeFirst()
        }
        if words.first == "sudo" { words.removeFirst() }
        guard let program = words.first.map({ URL(fileURLWithPath: $0).lastPathComponent.lowercased() }) else {
            throw ArcaError.message("Type a build command, such as docker build -t app:dev .")
        }
        var style = Style.docker
        switch program {
        case "docker", "podman", "nerdctl", "container":
            style = program == "container" ? .container : .docker
            words.removeFirst()
            let paths: [[String]] = [["build"], ["buildx", "build"], ["buildx", "b"], ["image", "build"], ["builder", "build"]]
            guard let path = paths.first(where: { Array(words.prefix($0.count)) == $0 }) else {
                throw ArcaError.message("Only build commands become container build; \(program) \(words.first ?? "") is not one.")
            }
            words.removeFirst(path.count)
        case "buildx":
            guard words.dropFirst().first == "build" else { throw ArcaError.message("Only buildx build is a build command.") }
            words.removeFirst(2)
        case "build":
            words.removeFirst()
        default:
            // Bare flags such as `-t app:dev .` read as the arguments of a build.
            guard program.hasPrefix("-") else { throw ArcaError.message("Type a build command, such as docker build -t app:dev .") }
        }
        return (style, environment, Array(words))
    }

    static func joinContinuations(_ text: String) -> String {
        text.replacingOccurrences(of: "\\\r\n", with: " ").replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    static func resolve(_ path: String, in folder: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (folder as NSString).appendingPathComponent(expanded)
        let standardized = (absolute as NSString).standardizingPath
        return standardized.isEmpty ? "/" : standardized
    }

    /// Docker's `--secret` spellings (`id=`, `src=`/`source=`, `env=`, `type=`) in the order container build wants.
    /// A bare `id=NAME` reads the variable NAME, or, as BuildKit's secret store does when no such variable is set,
    /// the file NAME in the folder.
    static func secret(_ spec: String, folder: String, environment: [String: String] = [:]) throws -> String {
        var fields: [String: String] = [:]
        for part in spec.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { throw ArcaError.message("Write --secret as id=NAME,src=path or id=NAME,env=VAR.") }
            fields[pair[0] == "source" ? "src" : pair[0]] = pair[1]
        }
        let source = fields["src"].map { resolve($0, in: folder) }
        let type = fields["type"] ?? (source != nil ? "file" : "env")
        guard let id = fields["id"] ?? source.map({ URL(fileURLWithPath: $0).lastPathComponent }) ?? fields["env"] else {
            throw ArcaError.message("A secret needs an id: --secret id=NAME,src=path.")
        }
        switch type {
        case "file":
            guard let source else { throw ArcaError.message("A file secret needs src=path.") }
            return "id=\(id),src=\(source)"
        case "env":
            // buildx reads `type=env,src=VAR` as the variable name, not a path.
            let variable = fields["env"] ?? fields["src"] ?? id
            if fields["type"] == nil, fields["env"] == nil, environment[id] == nil, !folder.isEmpty {
                let file = resolve(id, in: folder)
                if FileManager.default.fileExists(atPath: file) { return "id=\(id),src=\(file)" }
            }
            return variable == id ? "id=\(id)" : "id=\(id),env=\(variable)"
        default:
            throw ArcaError.message("Secrets come from a file or an environment variable, not type=\(type).")
        }
    }

    enum Output: Equatable { case load, push, export(String) }

    /// Docker/buildx `--output` → what container build does with it.
    static func output(_ spec: String, folder: String) throws -> Output {
        if spec == "-" { throw ArcaError.message("container build can't write the result to standard output.") }
        guard spec.contains("=") else { return .export("type=local,dest=" + resolve(spec, in: folder)) }
        var fields: [(String, String)] = []
        for part in spec.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            // A lone `=` (half-typed in ⌘K) has no name.
            guard let name = pair.first else { throw ArcaError.message("Write --output as a folder or type=local,dest=folder.") }
            fields.append((name, pair.count == 2 ? pair[1] : ""))
        }
        let type = fields.first { $0.0 == "type" }?.1 ?? "local"
        let dest = fields.first { $0.0 == "dest" }?.1
        switch type {
        case "docker", "image":
            return fields.contains { $0.0 == "push" && $0.1 == "true" } ? .push : .load
        case "registry":
            return .push
        case "oci", "tar", "local":
            guard let dest else { return type == "oci" ? .load : .export("type=\(type)") }
            if dest == "-" { throw ArcaError.message("container build can't write the result to standard output.") }
            return .export("type=\(type),dest=" + resolve(dest, in: folder))
        default:
            throw ArcaError.message("container build exports type=oci, tar or local, not type=\(type).")
        }
    }

    static let booleanShorts: Set<Character> = ["q", "D"]

    /// Options that take a value; their value must not be mistaken for the context folder.
    static func valueFlags(_ style: Style) -> Set<String> {
        var flags: Set<String> = [
            "-t", "--tag", "-f", "--file", "--build-arg", "--label", "--secret", "--ssh", "--target", "--platform",
            "-o", "--output", "--progress", "--add-host", "--allow", "--annotation", "--attest", "--build-context",
            "--builder", "--cache-from", "--cache-to", "--call", "--cgroup-parent", "--cpu-period", "--cpu-quota",
            "--cpu-shares", "--cpuset-cpus", "--cpuset-mems", "--iidfile", "--isolation", "--memory-swap",
            "--metadata-file", "--network", "--no-cache-filter", "--provenance", "--sbom", "--security-opt",
            "--shm-size", "--ulimit", "--os", "-m", "--memory", "-c", "--cpus",
            "--dns", "--dns-domain", "--dns-option", "--dns-search", "--vsock-port", "--cache-in", "--cache-out"
        ]
        flags.formUnion(["-a", "--arch", "-l"])
        return flags
    }
}

/// A build Arca ran, kept so it can run again from ⌘K (`rebuild`) or the Build panel.
public struct RecentBuild: Codable, Equatable, Sendable, Identifiable {
    public var options: BuildOptions
    public var date: Date
    public var id: String { options.context + "\u{0}" + BuildOptions.entries(options.tags).joined(separator: ",") }
    public var tag: String { BuildOptions.entries(options.tags).first ?? "image" }
    public init(options: BuildOptions, date: Date = Date()) { self.options = options; self.date = date }

    /// Newest first, one entry per folder and tag set, at most `limit`.
    public static func remember(_ options: BuildOptions, in list: [RecentBuild], limit: Int = 8, date: Date = Date()) -> [RecentBuild] {
        var options = options
        // Debug is a builder-wide switch decided at build time, not part of what to build.
        options.debug = false
        let entry = RecentBuild(options: options, date: date)
        return Array(([entry] + list.filter { $0.id != entry.id }).prefix(limit))
    }

    /// The recent build `query` names (a tag or folder fragment), or the newest when it is empty.
    public static func match(_ query: String, in list: [RecentBuild]) -> RecentBuild? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return list.first }
        return list.first { BuildOptions.entries($0.options.tags).contains { $0.lowercased() == q } }
            ?? list.first { $0.options.tags.contains { $0.lowercased().contains(q) } }
            ?? list.first { URL(fileURLWithPath: $0.options.context).lastPathComponent.lowercased().contains(q) }
    }
}
