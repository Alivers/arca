import Foundation

/// The optional Terminal `docker` command (`arca-docker`, linked as `docker`): `docker build`, `docker push` and
/// `docker tag` become `container` commands, so images built from habit land in Apple Container. Every other
/// subcommand goes to the next real `docker` on `PATH`, if there is one. Arca itself still only runs `container`.
public enum DockerCommand {
    public static let helperName = "arca-docker"

    public enum Route: Equatable, Sendable {
        /// `container build …`, then `container image push …` per tag when `--push` was given.
        case build(BuildCommandLine)
        /// One `container` command (push, tag).
        case container([String])
        /// Hand the original arguments to another `docker`.
        case passthrough
        case help
    }

    public static func route(_ arguments: [String], folder: String, environment: [String: String]) throws -> Route {
        guard let first = arguments.first else { return .help }
        let rest = Array(arguments.dropFirst())
        switch first {
        case "-h", "--help", "help": return .help
        case "build": return try build(arguments, folder: folder, environment: environment)
        case "buildx" where ["build", "b"].contains(rest.first ?? ""),
             "image" where rest.first == "build",
             "builder" where rest.first == "build":
            return try build(arguments, folder: folder, environment: environment)
        case "push": return .container(try push(rest))
        case "image" where rest.first == "push": return .container(try push(Array(rest.dropFirst())))
        case "tag": return .container(try tag(rest))
        case "image" where rest.first == "tag": return .container(try tag(Array(rest.dropFirst())))
        default: return .passthrough
        }
    }

    static func build(_ arguments: [String], folder: String, environment: [String: String]) throws -> Route {
        // `docker build --help` shows container build's own options, which are what this command accepts.
        if arguments.contains("--help") || arguments.contains("-h") { return .container(["build", "--help"]) }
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

    /// The `docker` to hand other subcommands to: the first on `PATH` that is not this helper (or the legacy one).
    public static func realDocker(path: String, isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:),
                                  resolve: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) -> String? {
        for dir in path.split(separator: ":").map(String.init) where !dir.isEmpty {
            let candidate = dir + "/docker"
            guard isExecutable(candidate) else { continue }
            // Skip the old helper too: it would hand the command back to this one, and round they would go.
            if isOurs(resolve(candidate)) { continue }
            return candidate
        }
        return nil
    }

    public static let usage = """
        This docker command comes from Arca and builds with Apple Container:
          docker build [OPTIONS] PATH       → container build (also buildx build, image build)
          docker push NAME[:TAG]            → container image push
          docker tag SOURCE TARGET          → container image tag
        Other docker commands go to Docker when it is installed. Remove this command in Arca → Settings.
        """

    // MARK: Installing the link

    /// Where the `docker` link goes: the first folder in `candidates` that the user can write to, where `docker`
    /// is free or already Arca's. `~/.local/bin` is the fallback, and may need adding to `PATH`. Nil when every
    /// spot already has another `docker`, which Arca never replaces.
    public static func installTarget(home: String, candidates: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                                     isWritableFolder: (String) -> Bool, linkTarget: (String) -> String?,
                                     exists: (String) -> Bool) -> String? {
        let fallback = home + "/.local/bin"
        for dir in candidates + [fallback] {
            guard dir == fallback || isWritableFolder(dir) else { continue }
            let link = dir + "/docker"
            if !exists(link) || isOurs(linkTarget(link)) { return link }
        }
        return nil
    }

    /// The installed link, if any: a `docker` in these folders that points at `arca-docker` (or the legacy `harbor-docker`).
    public static func installedLink(home: String, candidates: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                                     linkTarget: (String) -> String?) -> String? {
        (candidates + [home + "/.local/bin"]).map { $0 + "/docker" }.first { isOurs(linkTarget($0)) }
    }

    /// A link to this helper, or to the one the app shipped under its old name (`harbor-docker`).
    public static func isOurs(_ target: String?) -> Bool {
        target.map { [helperName, LegacyMigration.legacyDockerHelperName].contains(URL(fileURLWithPath: $0).lastPathComponent) } ?? false
    }

    public static func isLegacy(_ target: String?) -> Bool {
        target.map { URL(fileURLWithPath: $0).lastPathComponent == LegacyMigration.legacyDockerHelperName } ?? false
    }
}
