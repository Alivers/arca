import Foundation
import Yams

// MARK: - YAML tree

/// A compose file as plain values: every scalar stays the text it was written as (so `1.10` stays `1.10`), mappings
/// keep their order, anchors are resolved and `<<` merge keys applied.
public indirect enum ComposeValue: Equatable, Sendable {
    case null
    case string(String)
    case list([ComposeValue])
    case map([(key: String, value: ComposeValue)])

    public static func == (a: ComposeValue, b: ComposeValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.string(x), .string(y)): return x == y
        case let (.list(x), .list(y)): return x == y
        case let (.map(x), .map(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var list: [ComposeValue]? { if case .list(let l) = self { return l }; return nil }
    public var map: [(key: String, value: ComposeValue)]? { if case .map(let m) = self { return m }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }
    public subscript(key: String) -> ComposeValue? { map?.last(where: { $0.key == key })?.value }
    public var keys: [String] { map?.map(\.key) ?? [] }

    /// Parses YAML text. Only the first document is read.
    public static func parse(_ text: String) throws -> ComposeValue {
        let node: Node?
        do { node = try Yams.compose(yaml: text) } catch {
            throw ArcaError.message("The compose file is not valid YAML: \(error)")
        }
        guard let node else { return .null }
        var budget = maxValues
        return try from(node, depth: 0, budget: &budget)
    }

    /// Most values one file may expand to: a few nested aliases can otherwise grow into billions.
    static let maxValues = 100_000

    static func from(_ node: Node, depth: Int, budget: inout Int) throws -> ComposeValue {
        guard depth < 64 else { throw ArcaError.message("The compose file nests too deeply.") }
        budget -= 1
        guard budget >= 0 else { throw ArcaError.message("The compose file's aliases expand to more than \(maxValues) values.") }
        switch node {
        case .scalar(let scalar):
            if scalar.style == .plain && ["", "~", "null", "Null", "NULL"].contains(scalar.string) { return .null }
            return .string(scalar.string)
        case .sequence(let sequence):
            return .list(try sequence.map { try from($0, depth: depth + 1, budget: &budget) })
        case .mapping(let mapping):
            var merged: [(key: String, value: ComposeValue)] = []
            var own: [(key: String, value: ComposeValue)] = []
            for (keyNode, valueNode) in mapping {
                guard case .scalar(let key) = keyNode else { throw ArcaError.message("A mapping key in the compose file is not a plain value.") }
                let value = try from(valueNode, depth: depth + 1, budget: &budget)
                if key.string == "<<" && key.style == .plain {
                    // Merge keys: one mapping, or a list of them where earlier ones win; the mapping's own keys win over all.
                    let sources = value.list ?? [value]
                    for source in sources {
                        guard let entries = source.map else { throw ArcaError.message("A << merge needs a mapping.") }
                        for entry in entries where !merged.contains(where: { $0.key == entry.key }) { merged.append(entry) }
                    }
                } else {
                    own.removeAll { $0.key == key.string }
                    own.append((key.string, value))
                }
            }
            return .map(merged.filter { entry in !own.contains { $0.key == entry.key } } + own)
        case .alias:
            throw ArcaError.message("The compose file has an unresolved alias.")
        }
    }

    /// Replaces `${VAR}`-style references in every scalar (not in keys). `unset` hears each plain reference
    /// (`$VAR`, `${VAR}`) to a variable that isn't set, with the path of the value that holds it.
    func interpolated(_ lookup: (String) -> String?, path: String = "",
                      unset: (_ name: String, _ path: String) -> Void = { _, _ in }) throws -> ComposeValue {
        switch self {
        case .null: return .null
        case .string(let text): return .string(try ComposeInterpolation.apply(text, lookup: lookup, at: path, unset: { unset($0, path) }))
        case .list(let items):
            return .list(try items.enumerated().map { try $1.interpolated(lookup, path: "\(path)[\($0)]", unset: unset) })
        case .map(let entries):
            return .map(try entries.map {
                ($0.key, try $0.value.interpolated(lookup, path: path.isEmpty ? $0.key : "\(path).\($0.key)", unset: unset))
            })
        }
    }
}

// MARK: - Interpolation and .env

/// Compose variable substitution: `$VAR`, `${VAR}`, `${VAR:-default}`, `${VAR-default}`, `${VAR:?error}`,
/// `${VAR?error}`, `${VAR:+other}`, `${VAR+other}`, and `$$` for a literal `$`. Defaults may hold references.
public enum ComposeInterpolation {
    /// `unset` hears each `$VAR` or `${VAR}` without a default whose variable isn't set (it becomes an empty string, as
    /// in docker compose, which warns about it too).
    public static func apply(_ text: String, lookup: (String) -> String?, at path: String = "",
                             unset: (String) -> Void = { _ in }) throws -> String {
        guard text.contains("$") else { return text }
        var out = ""
        var chars = Array(text)[...]
        while let c = chars.first {
            chars = chars.dropFirst()
            guard c == "$" else { out.append(c); continue }
            guard let next = chars.first else { out.append("$"); break }
            if next == "$" { out.append("$"); chars = chars.dropFirst(); continue }
            if next == "{" {
                // Find the matching brace, allowing nested ${…} in the default.
                var depth = 0, end: Int?
                let body = Array(chars.dropFirst())
                var i = 0
                while i < body.count {
                    if body[i] == "$" && i + 1 < body.count && body[i + 1] == "{" { depth += 1; i += 2; continue }
                    if body[i] == "}" { if depth == 0 { end = i; break }; depth -= 1 }
                    i += 1
                }
                guard let end else { throw ArcaError.message("\(where_(path))“\(text)” has a ${ without its }.") }
                out += try expression(String(body[..<end]), lookup: lookup, text: text, path: path, unset: unset)
                chars = chars.dropFirst(end + 2)
                continue
            }
            if next == "_" || next.isLetter {
                var name = ""
                while let n = chars.first, n == "_" || n.isLetter || n.isNumber, n.isASCII { name.append(n); chars = chars.dropFirst() }
                if let value = lookup(name) { out += value } else { unset(name) }
                continue
            }
            out.append("$")
        }
        return out
    }

    private static func where_(_ path: String) -> String { path.isEmpty ? "" : "\(path): " }

    private static func expression(_ body: String, lookup: (String) -> String?, text: String, path: String,
                                   unset: (String) -> Void) throws -> String {
        var name = ""
        var rest = Substring(body)
        while let c = rest.first, c == "_" || c.isLetter || c.isNumber, c.isASCII { name.append(c); rest = rest.dropFirst() }
        guard !name.isEmpty, !(name.first?.isNumber ?? false) else {
            throw ArcaError.message("\(where_(path))“\(text)” has an invalid variable name in ${\(body)}.")
        }
        let value = lookup(name)
        if rest.isEmpty {
            if value == nil { unset(name) }
            return value ?? ""
        }
        let colon = rest.first == ":"
        if colon { rest = rest.dropFirst() }
        guard let op = rest.first, "-?+".contains(op) else {
            throw ArcaError.message("\(where_(path))“\(text)”: ${\(body)} is not a substitution Arca knows (-, ?, + with or without :).")
        }
        let word = String(rest.dropFirst())
        // With a colon, an empty value counts as unset.
        let isSet = colon ? !(value ?? "").isEmpty : value != nil
        switch op {
        case "-": return isSet ? value! : try apply(word, lookup: lookup, at: path, unset: unset)
        case "+": return isSet ? try apply(word, lookup: lookup, at: path, unset: unset) : ""
        default:
            guard isSet else {
                let message = try apply(word, lookup: lookup, at: path)
                throw ArcaError.message("\(where_(path))\(name) is required" + (message.isEmpty ? "." : ": \(message)"))
            }
            return value!
        }
    }

    /// A `.env` or `env_file`: `KEY=VALUE` lines, `#` comments, an optional `export `, values in single quotes
    /// (literal), double quotes (`\n`, `\"`, `\\` escapes) or bare (trailing ` #…` comment dropped). `KEY` alone
    /// has no value.
    public static func parseEnvFile(_ text: String) -> [(key: String, value: String?)] {
        var out: [(key: String, value: String?)] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equals = line.firstIndex(of: "=") else { out.append((line, nil)); continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("'"), value.count >= 2, let close = value.dropFirst().firstIndex(of: "'") {
                value = String(value[value.index(after: value.startIndex)..<close])
            } else if value.hasPrefix("\"") {
                var result = "", escaped = false
                for c in value.dropFirst() {
                    if escaped {
                        switch c { case "n": result.append("\n"); case "t": result.append("\t"); default: result.append(c) }
                        escaped = false
                    } else if c == "\\" { escaped = true } else if c == "\"" { break } else { result.append(c) }
                }
                value = result
            } else if let hash = value.range(of: " #") {
                value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            if !key.isEmpty { out.append((key, value)) }
        }
        return out
    }
}

// MARK: - Model

/// One compose project read from a file, with names already resolved (see `ComposeNames`).
public struct ComposeProject: Equatable, Sendable {
    public var name: String
    /// The name the file gives itself (`COMPOSE_PROJECT_NAME`, `name:`, or the folder): `name` when no `-p` was given.
    public var ownName: String
    /// The folder relative paths resolve against.
    public var directory: String
    /// The compose file's absolute path.
    public var file: String
    public var services: [ComposeService]
    public var networks: [ComposeNetwork]
    public var volumes: [ComposeVolume]
    public var secrets: [String: ComposeSecret]
    /// Keys Arca ignores or can only approximate, said once each.
    public var warnings: [String]

    public func service(_ name: String) -> ComposeService? { services.first { $0.name == name } }
    public func network(_ key: String) -> ComposeNetwork? { networks.first { $0.key == key } }
    public func volume(_ key: String) -> ComposeVolume? { volumes.first { $0.key == key } }
}

public struct ComposeService: Equatable, Sendable {
    public struct NetworkUse: Equatable, Sendable {
        public var key: String
        public var aliases: [String]
    }
    public enum Condition: String, Equatable, Sendable {
        case started = "service_started", healthy = "service_healthy", completed = "service_completed_successfully"
    }
    public struct Dependency: Equatable, Sendable {
        public var service: String
        public var condition: Condition
        public var required: Bool
    }
    public enum Mount: Equatable, Sendable {
        /// A named volume (project key) or an external name.
        case volume(key: String, target: String, readOnly: Bool)
        case bind(source: String, target: String, readOnly: Bool)
        case tmpfs(target: String)
    }
    public struct Healthcheck: Equatable, Sendable {
        /// The command to run with `container exec`; empty when disabled.
        public var test: [String]
        public var interval: TimeInterval
        public var timeout: TimeInterval
        public var retries: Int
        public var startPeriod: TimeInterval
    }
    public struct Build: Equatable, Sendable {
        public var context: String
        public var dockerfile: String?
        public var args: [(key: String, value: String?)]
        public var target: String?
        public var secrets: [String]
        public var labels: [(key: String, value: String)]
        public var platforms: [String]
        public var noCache: Bool
        public static func == (a: Build, b: Build) -> Bool {
            a.context == b.context && a.dockerfile == b.dockerfile && a.target == b.target && a.secrets == b.secrets
                && a.platforms == b.platforms && a.noCache == b.noCache
                && a.args.map { "\($0.key)=\($0.value ?? "\u{0}")" } == b.args.map { "\($0.key)=\($0.value ?? "\u{0}")" }
                && a.labels.map { "\($0.key)=\($0.value)" } == b.labels.map { "\($0.key)=\($0.value)" }
        }
    }

    public var name: String
    public var image: String?
    public var build: Build?
    public var containerName: String?
    public var command: [String]?
    public var entrypoint: [String]?
    /// `KEY=VALUE`, or `KEY` to pass the value from the environment `arca` runs in.
    public var environment: [String]
    public var envFiles: [String]
    public var ports: [String]
    public var mounts: [Mount]
    public var networks: [NetworkUse]
    public var dependsOn: [Dependency]
    public var healthcheck: Healthcheck?
    public var workingDir: String?
    public var user: String?
    public var labels: [(key: String, value: String)]
    public var platform: String?
    public var initProcess: Bool
    public var readOnly: Bool
    public var shmSize: String?
    public var ulimits: [String]
    public var dns: [String]
    public var dnsSearch: [String]
    public var dnsOptions: [String]
    public var capAdd: [String]
    public var capDrop: [String]
    public var privileged: Bool
    public var sysctls: [String]
    public var memory: String?
    public var cpus: Int?
    public var size: String?
    public var profiles: [String]
    public var stdinOpen: Bool
    public var tty: Bool
    public var stopSignal: String?
    public var stopGracePeriod: Int?
    public var pullPolicy: String?

    public static func == (a: ComposeService, b: ComposeService) -> Bool {
        a.name == b.name && a.image == b.image && a.build == b.build && a.containerName == b.containerName && a.command == b.command
            && a.entrypoint == b.entrypoint && a.environment == b.environment && a.envFiles == b.envFiles && a.ports == b.ports
            && a.mounts == b.mounts && a.networks == b.networks && a.dependsOn == b.dependsOn && a.healthcheck == b.healthcheck
            && a.workingDir == b.workingDir && a.user == b.user && a.labels.map { "\($0.key)=\($0.value)" } == b.labels.map { "\($0.key)=\($0.value)" }
            && a.platform == b.platform && a.initProcess == b.initProcess && a.readOnly == b.readOnly && a.shmSize == b.shmSize
            && a.ulimits == b.ulimits && a.dns == b.dns && a.dnsSearch == b.dnsSearch && a.dnsOptions == b.dnsOptions
            && a.capAdd == b.capAdd && a.capDrop == b.capDrop && a.privileged == b.privileged && a.sysctls == b.sysctls
            && a.memory == b.memory && a.cpus == b.cpus && a.size == b.size && a.profiles == b.profiles && a.stdinOpen == b.stdinOpen
            && a.tty == b.tty && a.stopSignal == b.stopSignal && a.stopGracePeriod == b.stopGracePeriod && a.pullPolicy == b.pullPolicy
    }
}

public struct ComposeNetwork: Equatable, Sendable {
    public var key: String
    /// The engine's network name: `<project>_<key>`, or the `name:`/external name.
    public var name: String
    public var external: Bool
    public var hostOnly: Bool
    public var subnets: [String]
    public var labels: [(key: String, value: String)]
    public static func == (a: ComposeNetwork, b: ComposeNetwork) -> Bool {
        a.key == b.key && a.name == b.name && a.external == b.external && a.hostOnly == b.hostOnly && a.subnets == b.subnets
            && a.labels.map { "\($0.key)=\($0.value)" } == b.labels.map { "\($0.key)=\($0.value)" }
    }
}

public struct ComposeVolume: Equatable, Sendable {
    public var key: String
    public var name: String
    public var external: Bool
    public var labels: [(key: String, value: String)]
    public static func == (a: ComposeVolume, b: ComposeVolume) -> Bool {
        a.key == b.key && a.name == b.name && a.external == b.external
            && a.labels.map { "\($0.key)=\($0.value)" } == b.labels.map { "\($0.key)=\($0.value)" }
    }
}

/// A top-level secret, used by `build.secrets`.
public struct ComposeSecret: Equatable, Sendable {
    public var file: String?
    public var environment: String?
}

// MARK: - Names

/// How compose names become engine names (they must pass 1.8.0's rules: container names
/// `[A-Za-z0-9][A-Za-z0-9_.-]+` up to 63, network names lower case `[a-z0-9._-]` up to 63, DNS labels for aliases).
public enum ComposeNames {
    /// Lower case letters, digits, `-` and `_`, starting with a letter or digit (docker compose's rule).
    public static func project(_ raw: String) -> String {
        let lowered = raw.lowercased().map { c -> Character in
            c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") ? c : "-"
        }
        let trimmed = String(lowered).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return trimmed
    }
    public static func isValidProject(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil
    }
    public static func container(project: String, service: String) -> String { "\(project)-\(service)" }
    public static func resource(project: String, key: String) -> String { "\(project)_\(key)".lowercased() }
    /// A DNS label for a service or network key: lower case, `_` and other characters become `-`.
    public static func dnsLabel(_ raw: String) -> String {
        let mapped = raw.lowercased().map { c -> Character in c.isASCII && (c.isLetter || c.isNumber) ? c : "-" }
        return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

// MARK: - Loading

public enum ComposeLoader {
    /// The file names `arca up` looks for, in order.
    public static let fileNames = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]

    /// - Parameters:
    ///   - environment: the environment `arca` runs in; it wins over `.env` in the project folder.
    ///   - dotEnv: the text of `<directory>/.env`, if any.
    public static func load(text: String, file: String, directory: String, projectName: String?,
                            environment: [String: String], dotEnv: String?) throws -> ComposeProject {
        var variables: [String: String] = [:]
        for (key, value) in ComposeInterpolation.parseEnvFile(dotEnv ?? "") { if let value { variables[key] = value } }
        for (key, value) in environment { variables[key] = value }
        let raw = try ComposeValue.parse(text)
        guard raw.map != nil else { throw ArcaError.message("\(file) has no services (it is not a mapping).") }
        // Unset variables become empty strings; each one is named once, with where it is used.
        var unset: [(name: String, paths: [String])] = []
        let root = try raw.interpolated({ variables[$0] }, unset: { name, path in
            if let index = unset.firstIndex(where: { $0.name == name }) {
                if !unset[index].paths.contains(path) { unset[index].paths.append(path) }
            } else {
                unset.append((name, [path]))
            }
        })

        var warnings: [String] = []
        func warn(_ text: String) { if !warnings.contains(text) { warnings.append(text) } }
        for variable in unset {
            let shown = variable.paths.prefix(3).joined(separator: ", ") + (variable.paths.count > 3 ? " and \(variable.paths.count - 3) more" : "")
            warn("\(variable.name) is not set, so it reads as an empty string (\(shown)); set it in the environment or in .env.")
        }

        // Project name, in docker compose's order: -p, then COMPOSE_PROJECT_NAME (environment or .env), then `name:`,
        // then the folder.
        let folderName = URL(fileURLWithPath: directory).lastPathComponent
        let ownRawName = variables["COMPOSE_PROJECT_NAME"].flatMap { $0.isEmpty ? nil : $0 } ?? root["name"]?.string ?? folderName
        let rawName = projectName ?? ownRawName
        let name = ComposeNames.project(rawName)
        guard ComposeNames.isValidProject(name) else {
            throw ArcaError.message("“\(rawName)” gives no usable project name; pass -p NAME.")
        }

        for key in root.keys where !["services", "networks", "volumes", "secrets", "name", "version"].contains(key) && !key.hasPrefix("x-") {
            if key == "configs" || key == "include" { throw ArcaError.message("Top-level \(key): is not supported by arca yet.") }
            warn("Top-level \(key): is ignored.")
        }
        if root["version"] != nil { warn("version: is obsolete and ignored.") }

        func absolute(_ path: String) -> String {
            var expanded = path
            if expanded == "~" || expanded.hasPrefix("~/") {
                expanded = (environment["HOME"] ?? NSHomeDirectory()) + expanded.dropFirst()
            }
            let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : URL(fileURLWithPath: directory).appendingPathComponent(expanded)
            return url.standardizedFileURL.path
        }

        // Networks
        var networks: [ComposeNetwork] = []
        for (key, value) in root["networks"]?.map ?? [] {
            let external = try bool(value["external"], "networks.\(key).external") || value["external"]?.map != nil
            let engineName = value["name"]?.string ?? value["external"]?["name"]?.string
            var subnets: [String] = []
            for config in value["ipam"]?["config"]?.list ?? [] {
                if let subnet = config["subnet"]?.string { subnets.append(subnet) }
                for other in config.keys where other != "subnet" { warn("networks.\(key).ipam.config.\(other) is ignored.") }
            }
            if let driver = value["driver"]?.string, driver != "bridge" { warn("networks.\(key): driver \(driver) is ignored (Apple Container networks are vmnet).") }
            for other in value.keys where !["name", "external", "internal", "ipam", "driver", "labels", "attachable", "enable_ipv6"].contains(other) && !other.hasPrefix("x-") {
                warn("networks.\(key).\(other) is ignored.")
            }
            // An external network without `name:` is looked up by its key as is (docker compose does the same).
            let netName = engineName ?? (external ? key : ComposeNames.resource(project: name, key: key))
            guard netName.range(of: #"^[a-z0-9](?:[a-z0-9._-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil else {
                throw ArcaError.message("Network name “\(netName)” isn't allowed by Apple Container (lower case letters, digits, . _ -, up to 63).")
            }
            networks.append(ComposeNetwork(key: key, name: netName, external: external,
                                           hostOnly: try bool(value["internal"], "networks.\(key).internal"),
                                           subnets: subnets, labels: try pairs(value["labels"], "networks.\(key).labels").map { ($0.key, $0.value ?? "") }))
        }
        // Volumes
        var volumes: [ComposeVolume] = []
        for (key, value) in root["volumes"]?.map ?? [] {
            let external = try bool(value["external"], "volumes.\(key).external") || value["external"]?.map != nil
            // As for networks: an external volume without `name:` is the volume called like its key.
            let engineName = value["name"]?.string ?? value["external"]?["name"]?.string
                ?? (external ? key : ComposeNames.resource(project: name, key: key))
            for other in value.keys where !["name", "external", "labels", "driver"].contains(other) && !other.hasPrefix("x-") {
                warn("volumes.\(key).\(other) is ignored.")
            }
            if let driver = value["driver"]?.string, driver != "local" { warn("volumes.\(key): driver \(driver) is ignored.") }
            volumes.append(ComposeVolume(key: key, name: engineName, external: external,
                                         labels: try pairs(value["labels"], "volumes.\(key).labels").map { ($0.key, $0.value ?? "") }))
        }
        // Secrets (for builds)
        var secrets: [String: ComposeSecret] = [:]
        for (key, value) in root["secrets"]?.map ?? [] {
            secrets[key] = ComposeSecret(file: value["file"]?.string.map(absolute), environment: value["environment"]?.string)
        }

        // Services
        guard let serviceEntries = root["services"]?.map, !serviceEntries.isEmpty else { throw ArcaError.message("\(file) defines no services.") }
        var services: [ComposeService] = []
        var usesDefaultNetwork = false
        for (serviceName, value) in serviceEntries {
            let at = "services.\(serviceName)"
            guard value.map != nil else { throw ArcaError.message("\(at) is not a mapping.") }
            guard serviceName.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil else {
                throw ArcaError.message("Service name “\(serviceName)” isn't usable (letters, digits, _ . -).")
            }
            var service = ComposeService(
                name: serviceName, image: value["image"]?.string, build: nil, containerName: value["container_name"]?.string,
                command: try commandLine(value["command"], "\(at).command"), entrypoint: try commandLine(value["entrypoint"], "\(at).entrypoint"),
                environment: [], envFiles: [], ports: [], mounts: [], networks: [], dependsOn: [], healthcheck: nil,
                workingDir: value["working_dir"]?.string, user: value["user"]?.string,
                labels: try pairs(value["labels"], "\(at).labels").map { ($0.key, $0.value ?? "") },
                platform: value["platform"]?.string, initProcess: try bool(value["init"], "\(at).init"),
                readOnly: try bool(value["read_only"], "\(at).read_only"), shmSize: value["shm_size"]?.string,
                ulimits: [], dns: try strings(value["dns"], "\(at).dns"), dnsSearch: try strings(value["dns_search"], "\(at).dns_search"),
                dnsOptions: try strings(value["dns_opt"], "\(at).dns_opt"),
                capAdd: try strings(value["cap_add"], "\(at).cap_add"), capDrop: try strings(value["cap_drop"], "\(at).cap_drop"),
                privileged: try bool(value["privileged"], "\(at).privileged"), sysctls: [], memory: nil, cpus: nil,
                size: value["x-arca-size"]?.string, profiles: try strings(value["profiles"], "\(at).profiles"),
                stdinOpen: try bool(value["stdin_open"], "\(at).stdin_open"), tty: try bool(value["tty"], "\(at).tty"),
                stopSignal: value["stop_signal"]?.string, stopGracePeriod: nil, pullPolicy: value["pull_policy"]?.string)

            // Refused: what one VM per container can't do.
            if let mode = value["network_mode"]?.string {
                if mode.hasPrefix("service:") || mode.hasPrefix("container:") {
                    throw ArcaError.message("\(at): network_mode \(mode) shares a network namespace, which Apple Container can't (each container is its own VM). "
                                            + "Put both on the same network and use the service name instead of localhost.")
                }
                throw ArcaError.message("\(at): network_mode \(mode) isn't supported; use networks:.")
            }
            for key in ["pid", "ipc"] where value[key] != nil {
                throw ArcaError.message("\(at): \(key): shares a namespace between containers, which Apple Container can't (each container is its own VM).")
            }
            for key in ["devices", "gpus", "extends"] where value[key] != nil {
                throw ArcaError.message("\(at): \(key): is not supported by arca.")
            }
            if let replicas = value["deploy"]?["replicas"]?.string ?? value["scale"]?.string, replicas != "1" {
                throw ArcaError.message("\(at): replicas/scale \(replicas) is not supported; arca runs exactly one container per service (names are unique).")
            }
            // Without them the container would start missing the files it expects.
            for key in ["secrets", "configs"] where value[key] != nil {
                throw ArcaError.message("\(at).\(key) is not supported by arca yet; mount the files with volumes: (a folder) instead.")
            }
            if value["restart"] != nil { warn("\(at).restart is ignored: arca has no daemon to restart containers.") }
            for key in ["hostname", "domainname", "extra_hosts", "logging", "expose", "mac_address", "security_opt", "cgroup_parent",
                        "oom_score_adj", "mem_reservation", "memswap_limit", "healthcheck_disabled", "links", "external_links"]
            where value[key] != nil {
                warn("\(at).\(key) is ignored.")
            }
            let known: Set<String> = ["image", "build", "container_name", "command", "entrypoint", "environment", "env_file", "ports",
                                      "volumes", "tmpfs", "networks", "depends_on", "healthcheck", "working_dir", "user", "labels",
                                      "platform", "init", "read_only", "shm_size", "ulimits", "dns", "dns_search", "dns_opt", "cap_add",
                                      "cap_drop", "privileged", "sysctls", "mem_limit", "memory", "cpus", "deploy", "profiles",
                                      "stdin_open", "tty", "stop_signal", "stop_grace_period", "pull_policy", "restart", "hostname",
                                      "domainname", "extra_hosts", "logging", "expose", "mac_address", "security_opt", "cgroup_parent",
                                      "oom_score_adj", "mem_reservation", "memswap_limit", "links", "external_links", "secrets", "configs",
                                      "scale", "x-arca-size"]
            for key in value.keys where !known.contains(key) && !key.hasPrefix("x-") { warn("\(at).\(key) is ignored.") }

            // Build
            if let build = value["build"] {
                if let context = build.string {
                    service.build = .init(context: absolute(context), dockerfile: nil, args: [], target: nil, secrets: [], labels: [], platforms: [], noCache: false)
                } else if build.map != nil {
                    var secretArgs: [String] = []
                    for entry in build["secrets"]?.list ?? [] {
                        let id = entry.string ?? entry["source"]?.string ?? ""
                        guard let secret = secrets[id] else { throw ArcaError.message("\(at).build.secrets: no top-level secret \(id).") }
                        if let file = secret.file { secretArgs.append("id=\(entry["target"]?.string ?? id),src=\(file)") }
                        else if let env = secret.environment { secretArgs.append("id=\(entry["target"]?.string ?? id),env=\(env)") }
                        else { throw ArcaError.message("secrets.\(id) needs file: or environment:.") }
                    }
                    for key in build.keys where !["context", "dockerfile", "args", "target", "secrets", "labels", "platforms", "no_cache"].contains(key) && !key.hasPrefix("x-") {
                        warn("\(at).build.\(key) is ignored.")
                    }
                    service.build = .init(context: absolute(build["context"]?.string ?? "."), dockerfile: build["dockerfile"]?.string,
                                          args: try pairs(build["args"], "\(at).build.args"), target: build["target"]?.string,
                                          secrets: secretArgs, labels: try pairs(build["labels"], "\(at).build.labels").map { ($0.key, $0.value ?? "") },
                                          platforms: try strings(build["platforms"], "\(at).build.platforms"),
                                          noCache: try bool(build["no_cache"], "\(at).build.no_cache"))
                } else { throw ArcaError.message("\(at).build is a path or a mapping.") }
            }
            guard service.image != nil || service.build != nil else { throw ArcaError.message("\(at) needs image: or build:.") }

            // Environment: env_file values first, environment: wins (both go to `container`, which applies them in order).
            for entry in try list(value["env_file"], "\(at).env_file") {
                if let path = entry.string { service.envFiles.append(absolute(path)); continue }
                guard let path = entry["path"]?.string else { throw ArcaError.message("\(at).env_file entries need a path.") }
                let required = entry["required"].map { try? bool($0, "") } ?? true
                let full = absolute(path)
                if required != false || FileManager.default.fileExists(atPath: full) { service.envFiles.append(full) }
            }
            service.environment = try pairs(value["environment"], "\(at).environment").map { pair in
                pair.value.map { "\(pair.key)=\($0)" } ?? pair.key
            }

            // Ports
            for entry in try list(value["ports"], "\(at).ports") {
                if let text = entry.string {
                    guard text.contains(":") else {
                        throw ArcaError.message("\(at).ports: “\(text)” publishes to a random host port, which Apple Container can't; write HOST:\(text).")
                    }
                    service.ports.append(text)
                } else if let target = entry["target"]?.string {
                    guard let published = entry["published"]?.string else {
                        throw ArcaError.message("\(at).ports: target \(target) needs published: (Apple Container has no random host ports).")
                    }
                    var spec = (entry["host_ip"]?.string.map { "\($0):" } ?? "") + "\(published):\(target)"
                    if let proto = entry["protocol"]?.string, proto != "tcp" { spec += "/\(proto)" }
                    service.ports.append(spec)
                } else { throw ArcaError.message("\(at).ports entries are \"HOST:CONTAINER\" or a mapping with target and published.") }
            }

            // Mounts
            for entry in try list(value["volumes"], "\(at).volumes") {
                if let text = entry.string {
                    let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                    guard parts.count >= 2 else {
                        throw ArcaError.message("\(at).volumes: “\(text)” is an anonymous volume, which arca doesn't create; name it (NAME:\(text)) and declare it under volumes:.")
                    }
                    let options = parts.count > 2 ? parts[2].split(separator: ",").map(String.init) : []
                    let readOnly = options.contains("ro")
                    let source = parts[0]
                    if source.hasPrefix(".") || source.hasPrefix("/") || source.hasPrefix("~") {
                        service.mounts.append(.bind(source: absolute(source), target: parts[1], readOnly: readOnly))
                    } else {
                        service.mounts.append(.volume(key: source, target: parts[1], readOnly: readOnly))
                    }
                } else {
                    let type = entry["type"]?.string ?? "volume"
                    guard let target = entry["target"]?.string else { throw ArcaError.message("\(at).volumes entries need a target.") }
                    let readOnly = try bool(entry["read_only"], "\(at).volumes.read_only")
                    switch type {
                    case "bind":
                        guard let source = entry["source"]?.string else { throw ArcaError.message("\(at).volumes: a bind mount needs a source.") }
                        service.mounts.append(.bind(source: absolute(source), target: target, readOnly: readOnly))
                    case "volume":
                        guard let source = entry["source"]?.string else {
                            throw ArcaError.message("\(at).volumes: \(target) is an anonymous volume, which arca doesn't create; give it a source.")
                        }
                        service.mounts.append(.volume(key: source, target: target, readOnly: readOnly))
                    case "tmpfs": service.mounts.append(.tmpfs(target: target))
                    default: throw ArcaError.message("\(at).volumes: type \(type) is not supported.")
                    }
                }
            }
            for path in try strings(value["tmpfs"], "\(at).tmpfs") { service.mounts.append(.tmpfs(target: path)) }
            for mount in service.mounts {
                if case .volume(let key, _, _) = mount, volumes.first(where: { $0.key == key }) == nil {
                    throw ArcaError.message("\(at).volumes uses volume \(key), which is not declared under the top-level volumes:.")
                }
            }

            // Networks
            if let nets = value["networks"] {
                if let names = nets.list {
                    for entry in names {
                        guard let key = entry.string else { throw ArcaError.message("\(at).networks entries are names.") }
                        service.networks.append(.init(key: key, aliases: []))
                    }
                } else if let entries = nets.map {
                    for (key, options) in entries {
                        if options["ipv4_address"] != nil || options["ipv6_address"] != nil {
                            throw ArcaError.message("\(at).networks.\(key): fixed addresses are not supported by Apple Container.")
                        }
                        service.networks.append(.init(key: key, aliases: try strings(options["aliases"], "\(at).networks.\(key).aliases")))
                    }
                }
            }
            if service.networks.isEmpty { service.networks = [.init(key: "default", aliases: [])]; usesDefaultNetwork = true }
            for use in service.networks where use.key != "default" && networks.first(where: { $0.key == use.key }) == nil {
                throw ArcaError.message("\(at) uses network \(use.key), which is not declared under the top-level networks:.")
            }
            if service.networks.contains(where: { $0.key == "default" }) { usesDefaultNetwork = true }

            // depends_on
            if let deps = value["depends_on"] {
                if let names = deps.list {
                    service.dependsOn = try names.map {
                        guard let n = $0.string else { throw ArcaError.message("\(at).depends_on entries are service names.") }
                        return .init(service: n, condition: .started, required: true)
                    }
                } else if let entries = deps.map {
                    service.dependsOn = try entries.map { key, options in
                        let raw = options["condition"]?.string ?? "service_started"
                        guard let condition = ComposeService.Condition(rawValue: raw) else {
                            throw ArcaError.message("\(at).depends_on.\(key): condition \(raw) is not one of service_started, service_healthy, service_completed_successfully.")
                        }
                        return .init(service: key, condition: condition, required: try options["required"].map { try bool($0, "") } ?? true)
                    }
                }
            }

            // Healthcheck
            if let check = value["healthcheck"], check.map != nil {
                var test: [String] = []
                if try bool(check["disable"], "\(at).healthcheck.disable") { test = [] }
                else if let text = check["test"]?.string { test = ["sh", "-c", text] }
                else if let items = check["test"]?.list?.compactMap(\.string), let kind = items.first {
                    switch kind {
                    case "CMD": test = Array(items.dropFirst())
                    case "CMD-SHELL": test = ["sh", "-c", items.dropFirst().joined(separator: " ")]
                    case "NONE": test = []
                    default: test = items
                    }
                }
                service.healthcheck = .init(test: test,
                                            interval: try duration(check["interval"], "\(at).healthcheck.interval") ?? 5,
                                            timeout: try duration(check["timeout"], "\(at).healthcheck.timeout") ?? 30,
                                            retries: Int(check["retries"]?.string ?? "") ?? 3,
                                            startPeriod: try duration(check["start_period"], "\(at).healthcheck.start_period") ?? 0)
            }

            // Limits
            for (key, limit) in value["ulimits"]?.map ?? [] {
                if let single = limit.string { service.ulimits.append("\(key)=\(single)") }
                else if let soft = limit["soft"]?.string { service.ulimits.append("\(key)=\(soft):\(limit["hard"]?.string ?? soft)") }
                else { throw ArcaError.message("\(at).ulimits.\(key) is a number or soft/hard.") }
            }
            if let entries = value["sysctls"]?.map { service.sysctls = entries.map { "\($0.key)=\($0.value.string ?? "")" } }
            else { service.sysctls = try strings(value["sysctls"], "\(at).sysctls") }
            let limits = value["deploy"]?["resources"]?["limits"]
            if let memory = value["mem_limit"]?.string ?? value["memory"]?.string ?? limits?["memory"]?.string {
                service.memory = try memorySize(memory, "\(at).mem_limit")
            }
            if let cpus = value["cpus"]?.string ?? limits?["cpus"]?.string {
                guard let number = Double(cpus), number > 0, number <= 1_024 else { throw ArcaError.message("\(at).cpus: “\(cpus)” is not a number of CPUs.") }
                service.cpus = max(1, Int(number.rounded(.up)))
                if service.cpus.map(Double.init) != number { warn("\(at).cpus \(cpus) is rounded up to \(service.cpus!) (Apple Container gives whole CPUs).") }
            }
            if let deploy = value["deploy"] {
                for key in deploy.keys where !["resources", "replicas"].contains(key) { warn("\(at).deploy.\(key) is ignored.") }
                if deploy["resources"]?["reservations"] != nil { warn("\(at).deploy.resources.reservations is ignored.") }
            }
            if let grace = try duration(value["stop_grace_period"], "\(at).stop_grace_period") { service.stopGracePeriod = Int(grace.rounded(.up)) }
            if let policy = service.pullPolicy, !["always", "missing", "if_not_present", "never", "build"].contains(policy) {
                throw ArcaError.message("\(at).pull_policy \(policy) is not always, missing, never or build.")
            }
            // Apple Container volumes are ext4 images, so their root holds lost+found, and postgres refuses to
            // initialise a data folder that isn't empty.
            if service.image?.lowercased().contains("postgres") == true,
               service.mounts.contains(where: { if case .volume(_, "/var/lib/postgresql/data", _) = $0 { return true }; return false }),
               !service.environment.contains(where: { $0.hasPrefix("PGDATA=") }) {
                warn("\(at): postgres won't initialise /var/lib/postgresql/data on an Apple Container volume (its root holds lost+found); "
                     + "add PGDATA: /var/lib/postgresql/data/pgdata to environment.")
            }
            services.append(service)
        }
        // Dependencies must name services.
        for service in services {
            for dep in service.dependsOn where !services.contains(where: { $0.name == dep.service }) {
                if dep.required { throw ArcaError.message("services.\(service.name).depends_on names \(dep.service), which is not a service.") }
            }
            for dep in service.dependsOn where dep.condition == .healthy {
                guard let target = services.first(where: { $0.name == dep.service }) else { continue }
                guard let check = target.healthcheck, !check.test.isEmpty else {
                    throw ArcaError.message("services.\(service.name) waits for \(dep.service) to be healthy, but \(dep.service) has no healthcheck.")
                }
            }
        }
        if usesDefaultNetwork, networks.first(where: { $0.key == "default" }) == nil {
            networks.append(ComposeNetwork(key: "default", name: ComposeNames.resource(project: name, key: "default"), external: false,
                                           hostOnly: false, subnets: [], labels: []))
        }
        // Names the engine would refuse halfway through `up`: aliases come from DNS labels, so `a.b` and `a-b` clash.
        var labels: [String: String] = [:]
        for service in services {
            let label = ComposeNames.dnsLabel(service.name)
            guard !label.isEmpty else { throw ArcaError.message("services.\(service.name): the name has no letters or digits for a DNS name.") }
            if let other = labels.updateValue(service.name, forKey: label) {
                throw ArcaError.message("services \(other) and \(service.name) get the same DNS name (\(label)); rename one.")
            }
            let containerName = service.containerName ?? ComposeNames.container(project: name, service: service.name)
            guard containerName.count <= 63, containerName.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else {
                throw ArcaError.message("services.\(service.name): container name \(containerName) isn't allowed by Apple Container "
                                        + "(letters, digits, _ . -, up to 63); set container_name: or a shorter -p.")
            }
        }
        return ComposeProject(name: name, ownName: ComposeNames.project(ownRawName), directory: directory, file: file,
                              services: services, networks: networks, volumes: volumes, secrets: secrets, warnings: warnings)
    }

    // MARK: Field readers

    static func bool(_ value: ComposeValue?, _ at: String) throws -> Bool {
        guard let value, !value.isNull else { return false }
        if value.map != nil { return false }
        switch value.string?.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0", "": return false
        default: throw ArcaError.message("\(at) is true or false.")
        }
    }

    static func list(_ value: ComposeValue?, _ at: String) throws -> [ComposeValue] {
        guard let value, !value.isNull else { return [] }
        if let items = value.list { return items }
        if value.string != nil { return [value] }
        throw ArcaError.message("\(at) is a list.")
    }

    static func strings(_ value: ComposeValue?, _ at: String) throws -> [String] {
        try list(value, at).map {
            guard let s = $0.string else { throw ArcaError.message("\(at) is a list of strings.") }
            return s
        }
    }

    /// A mapping or a `KEY=VALUE` list; `KEY` alone (or a null value) has no value.
    static func pairs(_ value: ComposeValue?, _ at: String) throws -> [(key: String, value: String?)] {
        guard let value, !value.isNull else { return [] }
        if let entries = value.map {
            return try entries.map { entry in
                if entry.value.isNull { return (entry.key, nil) }
                guard let s = entry.value.string else { throw ArcaError.message("\(at).\(entry.key) is not a plain value.") }
                return (entry.key, s)
            }
        }
        return try strings(value, at).map { item in
            guard let equals = item.firstIndex(of: "=") else { return (item, nil) }
            return (String(item[..<equals]), String(item[item.index(after: equals)...]))
        }
    }

    /// A string runs through the argument tokenizer (quotes, no shell); a list is taken as is.
    static func commandLine(_ value: ComposeValue?, _ at: String) throws -> [String]? {
        guard let value, !value.isNull else { return nil }
        if let text = value.string { return try ArgumentTokenizer.split(text) }
        return try strings(value, at)
    }

    /// `1m30s`, `10s`, `500ms`, `2h`, or bare seconds.
    static func duration(_ value: ComposeValue?, _ at: String) throws -> TimeInterval? {
        guard let text = value?.string, !text.isEmpty else { return nil }
        // Up to a year; also keeps `inf`, `nan` and `1e30` out of the whole seconds made from this later.
        func checked(_ seconds: TimeInterval) throws -> TimeInterval {
            guard seconds >= 0, seconds <= 31_536_000 else { throw ArcaError.message("\(at): “\(text)” is not a duration such as 10s or 1m30s.") }
            return seconds
        }
        if let seconds = Double(text) { return try checked(seconds) }
        var total: TimeInterval = 0
        var number = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            let c = rest.first!
            if c.isNumber || c == "." { number.append(c); rest = rest.dropFirst(); continue }
            var unit = ""
            while let u = rest.first, u.isLetter { unit.append(u); rest = rest.dropFirst() }
            guard let n = Double(number) else { throw ArcaError.message("\(at): “\(text)” is not a duration such as 10s or 1m30s.") }
            switch unit {
            case "ms": total += n / 1000
            case "s": total += n
            case "m": total += n * 60
            case "h": total += n * 3600
            default: throw ArcaError.message("\(at): “\(text)” is not a duration such as 10s or 1m30s.")
            }
            number = ""
        }
        guard number.isEmpty else { throw ArcaError.message("\(at): “\(text)” is not a duration such as 10s or 1m30s.") }
        return try checked(total)
    }

    /// `512m`, `1g`, `1gb`, `2048` (bytes) → what `container --memory` takes.
    static func memorySize(_ text: String, _ at: String) throws -> String {
        let lowered = text.lowercased().replacingOccurrences(of: " ", with: "")
        if let bytes = Int64(lowered), bytes > 0 {
            // Rounded up without adding first, which would overflow near `Int64.max`.
            return "\(bytes / 1_048_576 + (bytes % 1_048_576 == 0 ? 0 : 1))m"
        }
        var trimmed = lowered
        if trimmed.hasSuffix("ib") { trimmed.removeLast(2) } else if trimmed.hasSuffix("b") { trimmed.removeLast() }
        guard let unit = trimmed.last, "kmgt".contains(unit), let size = Double(trimmed.dropLast()), size > 0, size.isFinite else {
            throw ArcaError.message("\(at): “\(text)” is not a memory size such as 512m or 2g.")
        }
        return trimmed
    }
}
