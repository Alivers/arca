import Foundation

// MARK: - Labels and state

/// Labels `arca up` puts on what it creates, so `down`, `ps` and a second `up` find them with `list --label`.
public enum ComposeLabels {
    public static let project = "com.arca.compose.project"
    public static let service = "com.arca.compose.service"
    public static let network = "com.arca.compose.network"
    public static let volume = "com.arca.compose.volume"
    /// A hash of the `run` arguments; a container is recreated only when it changes.
    public static let configHash = "com.arca.compose.config-hash"
    public static let file = "com.arca.compose.file"

    /// FNV-1a, 64 bits, as 16 hex digits: enough to notice a changed configuration.
    public static func hash(_ parts: [String]) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: "\u{0}").utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        return String(value, radix: 16).leftPadded(to: 16)
    }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String { count >= width ? self : String(repeating: "0", count: width - count) + self }
}

/// What the engine has: the reads behind a plan.
public struct ComposeState: Sendable {
    public var containers: [ContainerRow]
    public var networks: [NetworkRecord]
    public var volumes: [VolumeRecord]
    public var images: [ImageRow]
    /// The engine's `[container.dns]` defaults: `--dns-search` replaces them, so the planner appends them.
    public var dnsDefaults: ContainerDNSDefaults
    public init(containers: [ContainerRow] = [], networks: [NetworkRecord] = [], volumes: [VolumeRecord] = [], images: [ImageRow] = [],
                dnsDefaults: ContainerDNSDefaults = ContainerDNSDefaults()) {
        self.containers = containers; self.networks = networks; self.volumes = volumes; self.images = images; self.dnsDefaults = dnsDefaults
    }

    public func projectContainers(_ project: String) -> [ContainerRow] {
        containers.filter { $0.details?.labels[ComposeLabels.project] == project }
    }

    /// Reads the engine's containers, networks, volumes and images (`image list` may skip unreadable ones).
    public static func read(_ config: RuntimeConfig) async throws -> ComposeState {
        let containerJSON = try await Runner.checked(config.nativeCommand(["list", "--all", "--format", "json"]), timeout: 20)
        let networkJSON = try await Runner.checked(config.nativeCommand(["network", "list", "--format", "json"]), timeout: 20)
        let volumeJSON = try await Runner.checked(config.nativeCommand(["volume", "list", "--format", "json"]), timeout: 20)
        let imageResult = try await Runner.run(config.nativeCommand(["image", "list", "--format", "json"]), timeout: 60)
        let properties = try? await Runner.checked(config.nativeCommand(["system", "property", "list", "--format", "json"]), timeout: 20)
        return ComposeState(containers: try NativeParser.containers(containerJSON),
                            networks: try NetworkRecord.parseJSON(networkJSON),
                            volumes: try VolumeRecord.parseJSON(volumeJSON),
                            images: try NativeParser.imageListing(output: imageResult.output, errorOutput: imageResult.errorOutput,
                                                                  status: imageResult.status).rows,
                            dnsDefaults: properties.map { ContainerDNSDefaults.inUse(properties: $0) } ?? ContainerDNSDefaults())
    }
}

// MARK: - Plan

public struct ComposeStep: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Run `container` with `arguments`.
        case command
        /// Run in the foreground and require exit status 0 (`service_completed_successfully`).
        case runToCompletion
        /// Poll `container exec <container> <test>` until it exits 0 (`service_healthy`).
        /// `test` runs every `interval` and may take `checkTimeout`; the service fails after `timeout` (or once it exits).
        case waitHealthy(container: String, test: [String], interval: TimeInterval, checkTimeout: TimeInterval, timeout: TimeInterval)
        /// Create a missing bind-mount folder (docker compose does the same).
        case makeFolder(String)
    }
    public var kind: Kind
    /// `container` arguments (empty for waits and folders).
    public var arguments: [String]
    /// One line for the user: `Create network demo_default`.
    public var summary: String
    public var service: String?
}

public struct ComposeUpOptions: Equatable, Sendable {
    public var services: [String] = []
    public var build = false
    public var noBuild = false
    public var forceRecreate = false
    public var noRecreate = false
    public var removeOrphans = false
    public var profiles: [String] = []
    /// The plan's pulls already ran (`arca up` pulls first, reads the engine again and plans the rest, so a pull that
    /// moved a tag to a new image recreates the containers that use it).
    public var pulled = false
    public init() {}
}

public struct ComposePlan: Equatable, Sendable {
    public var project: String
    public var steps: [ComposeStep]
    /// Containers of this project whose service is no longer in the file.
    public var orphans: [String]
    public var notes: [String]
    public var commands: [[String]] { steps.filter { !$0.arguments.isEmpty }.map(\.arguments) }
}

public enum ComposePlanner {
    /// The services `up` starts, in dependency order: the named ones (or every service whose profiles are active)
    /// plus what they depend on.
    public static func order(_ project: ComposeProject, services named: [String], profiles: [String]) throws -> [ComposeService] {
        for name in named where project.service(name) == nil { throw ArcaError.message("No service \(name) in \(project.file).") }
        let roots = named.isEmpty
            ? project.services.filter { $0.profiles.isEmpty || !Set($0.profiles).isDisjoint(with: profiles) }.map(\.name)
            : named
        var ordered: [String] = []
        var visiting: Set<String> = []
        func visit(_ name: String, path: [String]) throws {
            if ordered.contains(name) { return }
            guard !visiting.contains(name) else {
                throw ArcaError.message("depends_on has a cycle: \((path + [name]).joined(separator: " → ")).")
            }
            guard let service = project.service(name) else { return }
            visiting.insert(name)
            for dep in service.dependsOn where project.service(dep.service) != nil { try visit(dep.service, path: path + [name]) }
            visiting.remove(name)
            ordered.append(name)
        }
        for name in roots { try visit(name, path: []) }
        return ordered.compactMap(project.service)
    }

    public static func containerName(_ service: ComposeService, project: ComposeProject) -> String {
        service.containerName ?? ComposeNames.container(project: project.name, service: service.name)
    }

    /// The image a service runs: `image:`, else `<project>-<service>` for one it builds.
    public static func imageName(_ service: ComposeService, project: ComposeProject) -> String {
        service.image ?? "\(project.name)-\(service.name.lowercased())"
    }

    /// The `build` arguments of a service that has `build:`.
    public static func buildArguments(_ service: ComposeService, project: ComposeProject) -> [String]? {
        guard let build = service.build else { return nil }
        var options = BuildOptions(context: build.context)
        if let dockerfile = build.dockerfile {
            options.dockerfile = dockerfile.hasPrefix("/") ? dockerfile : URL(fileURLWithPath: build.context).appendingPathComponent(dockerfile).standardizedFileURL.path
        }
        options.tags = [imageName(service, project: project)]
        options.buildArgs = build.args.map { pair in pair.value.map { "\(pair.key)=\($0)" } ?? pair.key }
        options.labels = build.labels.map { "\($0.key)=\($0.value)" }
        options.secrets = build.secrets
        options.target = build.target ?? ""
        options.platform = build.platforms.joined(separator: ",")
        options.noCache = build.noCache
        return options.commandArguments()
    }

    /// Reads an `env_file` for the config hash (nil when it can't be read).
    public static func readText(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// `run -d --name … <flags> IMAGE [ARGS]`, with the config-hash label computed over everything else and the
    /// contents of the service's env files (`--env-file` passes only their paths, so an edited file would otherwise
    /// keep the old container).
    public static func runArguments(_ service: ComposeService, project: ComposeProject, presets: [SizePreset] = SizePreset.builtIn,
                                    detach: Bool = true, envFileText: (String) -> String? = ComposePlanner.readText,
                                    dnsDefaults: ContainerDNSDefaults = ContainerDNSDefaults())
        throws -> (arguments: [String], hash: String, notes: [String]) {
        let at = "services.\(service.name)"
        var notes: [String] = []
        var flags: [String] = []
        flags += ["--label", "\(ComposeLabels.project)=\(project.name)", "--label", "\(ComposeLabels.service)=\(service.name)",
                  "--label", "\(ComposeLabels.file)=\(project.file)"]
        for label in service.labels { flags += ["--label", "\(label.key)=\(label.value)"] }
        for file in service.envFiles { flags += ["--env-file", file] }
        for item in service.environment { flags += ["--env", item] }

        // Networks: `svc.project` on the first, `svc.<network>.project` on the others (1.8.0 refuses one alias on two
        // networks), user aliases below the project unless they already have a domain.
        let serviceLabel = ComposeNames.dnsLabel(service.name), projectLabel = ComposeNames.dnsLabel(project.name)
        var claimed: Set<String> = []
        for (index, use) in service.networks.enumerated() {
            guard let network = project.network(use.key) else { throw ArcaError.message("\(at) uses network \(use.key), which isn't declared.") }
            var aliases = [index == 0 ? "\(serviceLabel).\(projectLabel)" : "\(serviceLabel).\(ComposeNames.dnsLabel(use.key)).\(projectLabel)"]
            for alias in use.aliases {
                let full = alias.contains(".") ? alias.lowercased() : "\(ComposeNames.dnsLabel(alias)).\(projectLabel)"
                aliases.append(full)
            }
            aliases = aliases.filter { alias in
                guard claimed.insert(alias).inserted else {
                    notes.append("\(at): alias \(alias) is only set on its first network (an alias can't be on two networks).")
                    return false
                }
                return true
            }
            guard aliases.count <= 32 else { throw ArcaError.message("\(at).networks.\(use.key) has more than 32 aliases.") }
            flags += ["--network", ([network.name] + aliases.map { "alias=\($0)" }).joined(separator: ",")]
        }
        // `--dns-search` replaces the engine's default search list and domain (and the last `search` line wins over
        // `domain` in resolv.conf), so they follow the project to keep resolving other containers' short names.
        var searches: [String] = []
        for search in [projectLabel] + service.dnsSearch + dnsDefaults.searchDomains + [dnsDefaults.domain]
        where !search.isEmpty && !searches.contains(search) { searches.append(search) }
        for search in searches { flags += ["--dns-search", search] }
        for server in service.dns { flags += ["--dns", server] }
        for option in service.dnsOptions { flags += ["--dns-option", option] }
        for port in service.ports { flags += ["--publish", port] }

        for mount in service.mounts {
            switch mount {
            case .volume(let key, let target, let readOnly):
                guard let volume = project.volume(key) else { throw ArcaError.message("\(at) uses volume \(key), which isn't declared.") }
                flags += ["--mount", "type=volume,source=\(volume.name),target=\(target)" + (readOnly ? ",readonly" : "")]
            case .bind(let source, let target, let readOnly):
                guard !source.contains(","), !target.contains(",") else {
                    throw ArcaError.message("\(at): mount paths with a comma can't be passed to container --mount.")
                }
                flags += ["--mount", "type=bind,source=\(source),target=\(target)" + (readOnly ? ",readonly" : "")]
            case .tmpfs(let target): flags += ["--tmpfs", target]
            }
        }
        if let dir = service.workingDir { flags += ["--workdir", dir] }
        if let user = service.user { flags += ["--user", user] }
        if let platform = service.platform { flags += ["--platform", platform] }
        if service.initProcess { flags.append("--init") }
        if service.readOnly { flags.append("--read-only") }
        if let shm = service.shmSize { flags += ["--shm-size", shm] }
        for limit in service.ulimits { flags += ["--ulimit", limit] }
        if service.privileged {
            flags += ["--cap-add", "ALL", "--read-only-path", "NONE", "--masked-path", "NONE"]
        } else {
            for cap in service.capAdd { flags += ["--cap-add", cap] }
        }
        for cap in service.capDrop { flags += ["--cap-drop", cap] }
        for sysctl in service.sysctls {
            let (args, note) = try RunFlags.sysctlArguments(sysctl)
            flags += args
            if let note { notes.append("\(at): \(note)") }
        }
        var cpus = service.cpus.map(String.init), memory = service.memory
        if let sizeName = service.size {
            guard let preset = presets.first(where: { $0.name == sizeName }) else {
                throw ArcaError.message("\(at): x-arca-size \(sizeName) is not one of \(presets.map(\.name).joined(separator: ", ")).")
            }
            cpus = cpus ?? String(preset.cpus); memory = memory ?? preset.memory
        }
        if let cpus { flags += ["--cpus", cpus] }
        if let memory { flags += ["--memory", memory] }
        if service.stdinOpen { flags.append("--interactive") }
        if service.tty { flags.append("--tty") }
        var trailing: [String] = []
        if let entrypoint = service.entrypoint {
            if let first = entrypoint.first { flags += ["--entrypoint", first] }
            trailing += entrypoint.dropFirst()
        }
        trailing += service.command ?? []

        let name = containerName(service, project: project)
        let head = ["run"] + (detach ? ["--detach"] : []) + ["--name", name]
        let body = flags + [imageName(service, project: project)] + trailing
        let envFiles = service.envFiles.map { "env_file \($0)\n" + (envFileText($0) ?? "") }
        let hash = ComposeLabels.hash(head.filter { $0 != "--detach" } + body + envFiles)
        return (head + ["--label", "\(ComposeLabels.configHash)=\(hash)"] + body, hash, notes)
    }

    /// `arca up`.
    public static func up(_ project: ComposeProject, state: ComposeState, options: ComposeUpOptions = ComposeUpOptions(),
                          presets: [SizePreset] = SizePreset.builtIn,
                          fileExists: (String) -> (exists: Bool, isFolder: Bool) = ComposePlanner.fileInfo,
                          envFileText: (String) -> String? = ComposePlanner.readText) throws -> ComposePlan {
        let services = try order(project, services: options.services, profiles: options.profiles)
        var steps: [ComposeStep] = []
        var notes: [String] = []

        // Networks and volumes the chosen services use.
        let networkKeys = services.flatMap { $0.networks.map(\.key) }
        for network in project.networks where networkKeys.contains(network.key) {
            let existing = state.networks.first { $0.name == network.name }
            if network.external {
                if existing == nil { throw ArcaError.message("External network \(network.name) doesn't exist; create it first (container network create \(network.name)).") }
                continue
            }
            if let existing {
                let owner = existing.labels[ComposeLabels.project]
                if owner != nil && owner != project.name {
                    throw ArcaError.message("Network \(network.name) belongs to project \(owner!); pass -p to choose another project name.")
                }
                if owner == nil { notes.append("Using the existing network \(network.name) (not created by arca, so down keeps it).") }
                // A network can't be changed in place; like docker compose, stop rather than run on the old subnet.
                let have = [existing.subnet, existing.ipv6Subnet].filter { !$0.isEmpty }
                if owner == project.name, let wanted = network.subnets.first(where: { !have.contains($0) }) {
                    throw ArcaError.message("Network \(network.name) exists with subnet \(have.joined(separator: ", ")), but the file asks for \(wanted); "
                                            + "arca down removes the project's networks, then arca up creates them again.")
                }
                continue
            }
            var args = ["network", "create", "--label", "\(ComposeLabels.project)=\(project.name)", "--label", "\(ComposeLabels.network)=\(network.key)"]
            for label in network.labels { args += ["--label", "\(label.key)=\(label.value)"] }
            if network.hostOnly { args.append("--internal") }
            for subnet in network.subnets { args += [subnet.contains(":") ? "--subnet-v6" : "--subnet", subnet] }
            steps.append(ComposeStep(kind: .command, arguments: args + [network.name], summary: "Create network \(network.name)", service: nil))
        }
        let volumeKeys = services.flatMap { $0.mounts.compactMap { mount -> String? in if case .volume(let key, _, _) = mount { return key }; return nil } }
        for volume in project.volumes where volumeKeys.contains(volume.key) {
            let existing = state.volumes.first { $0.name == volume.name }
            if volume.external {
                if existing == nil { throw ArcaError.message("External volume \(volume.name) doesn't exist; create it first (container volume create \(volume.name)).") }
                continue
            }
            if let existing {
                let owner = existing.labels[ComposeLabels.project]
                if owner != nil && owner != project.name {
                    throw ArcaError.message("Volume \(volume.name) belongs to project \(owner!); pass -p to choose another project name.")
                }
                continue
            }
            var args = ["volume", "create", "--label", "\(ComposeLabels.project)=\(project.name)", "--label", "\(ComposeLabels.volume)=\(volume.key)"]
            for label in volume.labels { args += ["--label", "\(label.key)=\(label.value)"] }
            steps.append(ComposeStep(kind: .command, arguments: args + [volume.name], summary: "Create volume \(volume.name)", service: nil))
        }
        // Bind sources: folders only in 1.8.0; a missing one is created like docker compose does.
        var folders: Set<String> = []
        for service in services {
            for mount in service.mounts {
                guard case .bind(let source, _, _) = mount else { continue }
                let info = fileExists(source)
                if info.exists && !info.isFolder {
                    throw ArcaError.message("services.\(service.name) bind-mounts the file \(source); Apple Container 1.8.0 mounts folders only, so mount the folder that holds it.")
                }
                if !info.exists, folders.insert(source).inserted {
                    steps.append(ComposeStep(kind: .makeFolder(source), arguments: [], summary: "Create folder \(source)", service: service.name))
                }
            }
        }

        // Builds and pulls. A service whose image is built here gets a new container, as with docker compose
        // `up --build`: its `run` arguments don't change, so the config hash alone would keep the old image running.
        var rebuilt: Set<String> = [], pulling: Set<String> = []
        for service in services {
            let image = imageName(service, project: project)
            let present = state.images.contains { ImageReference.sameImage($0.reference, image) }
            if let args = buildArguments(service, project: project) {
                let wanted = !options.noBuild && (options.build || !present || service.pullPolicy == "build")
                if wanted {
                    steps.append(ComposeStep(kind: .command, arguments: args, summary: "Build \(image)", service: service.name))
                    rebuilt.insert(service.name)
                }
                else if !present { throw ArcaError.message("services.\(service.name): \(image) isn't built yet; drop --no-build.") }
            } else if service.pullPolicy == "always" && !options.pulled {
                pulling.insert(service.name)
                let pull = ["image", "pull"] + (service.platform.map { ["--platform", $0] } ?? ["--platform", HostPlatform.platform]) + [image]
                steps.append(ComposeStep(kind: .command, arguments: pull, summary: "Pull \(image)", service: service.name))
            } else if service.pullPolicy == "never" && !present {
                throw ArcaError.message("services.\(service.name): pull_policy is never and \(image) isn't here.")
            }
        }

        // Containers, dependencies first.
        let chosen = Set(services.map(\.name))
        for service in services {
            let name = containerName(service, project: project)
            let completes = services.contains { other in other.dependsOn.contains { $0.service == service.name && $0.condition == .completed } }
            let run = try runArguments(service, project: project, presets: presets, detach: !completes, envFileText: envFileText,
                                      dnsDefaults: state.dnsDefaults)
            notes += run.notes
            let existing = state.containers.first { $0.id == name }
            var needsRun = true
            if let existing {
                let labels = existing.details?.labels ?? [:]
                guard labels[ComposeLabels.project] == project.name else {
                    throw ArcaError.message("A container named \(name) already exists and isn't part of project \(project.name); delete or rename it.")
                }
                let current = labels[ComposeLabels.configHash] == run.hash
                let imageBuilt = rebuilt.contains(service.name)
                // The tag now names another image than the one the container was created from (a pull or a build since).
                let image = imageName(service, project: project)
                let have = existing.details?.imageDigest ?? ""
                let imageMoved = !imageBuilt && !have.isEmpty
                    && state.images.contains { ImageReference.sameImage($0.reference, image) && !$0.digest.isEmpty && $0.digest != have }
                if options.noRecreate || (current && !options.forceRecreate && !imageBuilt && !imageMoved) {
                    needsRun = false
                    if completes {
                        steps.append(ComposeStep(kind: .runToCompletion, arguments: ["start", "--attach", name], summary: "Run \(name) to completion", service: service.name))
                    } else if !existing.running {
                        steps.append(ComposeStep(kind: .command, arguments: ["start", name], summary: "Start \(name)", service: service.name))
                    } else if pulling.contains(service.name) && !options.noRecreate {
                        notes.append("\(name) is up to date, unless the pull of \(image) brings a new image (then it is recreated).")
                    } else {
                        notes.append("\(name) is up to date.")
                    }
                } else {
                    steps.append(ComposeStep(kind: .command, arguments: ["delete", "--force", name],
                                             summary: "Recreate \(name)" + (!current ? " (its configuration changed)" : imageBuilt ? " (its image is rebuilt)"
                                                                             : imageMoved ? " (\(image) names another image now)" : ""),
                                             service: service.name))
                }
            }
            if needsRun {
                steps.append(ComposeStep(kind: completes ? .runToCompletion : .command, arguments: run.arguments,
                                         summary: completes ? "Run \(name) to completion" : "Start \(name)", service: service.name))
            }
            let awaitsHealth = services.contains { other in other.dependsOn.contains { $0.service == service.name && $0.condition == .healthy } }
            if awaitsHealth, let check = service.healthcheck, !check.test.isEmpty {
                // Poll at the configured interval, but at least every 2 s; give up after start_period + interval × retries (at least 30 s).
                let window = max(30, check.startPeriod + check.interval * Double(max(1, check.retries)))
                steps.append(ComposeStep(kind: .waitHealthy(container: name, test: check.test, interval: min(check.interval, 2),
                                                                   checkTimeout: max(1, check.timeout), timeout: window),
                                         arguments: [], summary: "Wait for \(name) to be healthy", service: service.name))
            }
        }

        // Orphans: this project's containers whose service is gone.
        let known = Set(project.services.map(\.name))
        let orphans = state.projectContainers(project.name).filter { row in
            guard let service = row.details?.labels[ComposeLabels.service] else { return false }
            return !known.contains(service) && !chosen.contains(service)
        }.map(\.id)
        if !orphans.isEmpty {
            if options.removeOrphans {
                steps.append(ComposeStep(kind: .command, arguments: ["delete", "--force"] + orphans,
                                         summary: "Remove orphans \(orphans.joined(separator: ", "))", service: nil))
            } else {
                notes.append("Containers of services no longer in the file: \(orphans.joined(separator: ", ")); --remove-orphans deletes them.")
            }
        }
        return ComposePlan(project: project.name, steps: steps, orphans: orphans, notes: project.warnings + notes)
    }

    public struct DownOptions: Equatable, Sendable {
        public var volumes = false
        public var timeout: Int?
        public init(volumes: Bool = false, timeout: Int? = nil) { self.volumes = volumes; self.timeout = timeout }
    }

    /// `arca down`: everything labelled with the project, so it works without the file too. Running containers are
    /// stopped first (with each service's `stop_grace_period` and `stop_signal` when the file is known), then deleted; networks after
    /// them; volumes only with `-v`.
    public static func down(project name: String, state: ComposeState, file: ComposeProject?, options: DownOptions = DownOptions()) -> ComposePlan {
        var steps: [ComposeStep] = []
        let containers = state.projectContainers(name)
        let running = containers.filter(\.running).map { (id: $0.id, service: $0.details?.labels[ComposeLabels.service]) }
        for stop in stopCommands(running, file: file, timeout: options.timeout) {
            let ids = stop.dropFirst(stop.count > 3 && stop[3] == "--signal" ? 5 : 3)
            steps.append(ComposeStep(kind: .command, arguments: stop, summary: "Stop \(ids.joined(separator: ", "))", service: nil))
        }
        if !containers.isEmpty {
            steps.append(ComposeStep(kind: .command, arguments: ["delete", "--force"] + containers.map(\.id),
                                     summary: "Delete \(containers.map(\.id).joined(separator: ", "))", service: nil))
        }
        let networks = state.networks.filter { $0.labels[ComposeLabels.project] == name }.map(\.name)
        if !networks.isEmpty {
            steps.append(ComposeStep(kind: .command, arguments: ["network", "delete"] + networks,
                                     summary: "Delete network\(networks.count == 1 ? "" : "s") \(networks.joined(separator: ", "))", service: nil))
        }
        var notes: [String] = []
        let volumes = state.volumes.filter { $0.labels[ComposeLabels.project] == name }.map(\.name)
        if options.volumes, !volumes.isEmpty {
            steps.append(ComposeStep(kind: .command, arguments: ["volume", "delete"] + volumes,
                                     summary: "Delete volume\(volumes.count == 1 ? "" : "s") \(volumes.joined(separator: ", "))", service: nil))
        } else if !volumes.isEmpty {
            notes.append("Kept volume\(volumes.count == 1 ? "" : "s") \(volumes.joined(separator: ", ")); -v deletes \(volumes.count == 1 ? "it" : "them").")
        }
        return ComposePlan(project: name, steps: steps, orphans: [], notes: notes)
    }

    /// Seconds `stop` waits before killing a service without `stop_grace_period` (docker compose's default; `container
    /// stop` alone waits 5).
    public static let defaultStopGrace = 10

    /// `stop` commands for running containers: one per distinct (grace period, signal), each service with its own
    /// `stop_grace_period` (or `timeout`, or `defaultStopGrace`) and `stop_signal` when the file is known (1.8.0's
    /// `run` has no stop-signal flag, so it is given to `stop`).
    public static func stopCommands(_ running: [(id: String, service: String?)], file: ComposeProject?, timeout: Int?) -> [[String]] {
        var groups: [(grace: Int, signal: String?, ids: [String])] = []
        for container in running {
            let service = container.service.flatMap { file?.service($0) }
            let grace = timeout ?? service?.stopGracePeriod ?? defaultStopGrace
            let signal = service?.stopSignal
            if let index = groups.firstIndex(where: { $0.grace == grace && $0.signal == signal }) {
                groups[index].ids.append(container.id)
            } else {
                groups.append((grace, signal, [container.id]))
            }
        }
        return groups.map { ["stop", "--time", String($0.grace)] + ($0.signal.map { ["--signal", $0] } ?? []) + $0.ids }
    }

    /// The containers of `services` (all when empty) that exist, by name.
    public static func containers(_ project: String, services: [String], state: ComposeState) throws -> [ContainerRow] {
        let rows = state.projectContainers(project)
        guard !services.isEmpty else { return rows.sorted { $0.id < $1.id } }
        return try services.map { service in
            guard let row = rows.first(where: { $0.details?.labels[ComposeLabels.service] == service }) else {
                throw ArcaError.message("Service \(service) has no container in project \(project); run arca up first.")
            }
            return row
        }
    }

    public static func fileInfo(_ path: String) -> (exists: Bool, isFolder: Bool) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return (exists, isDirectory.boolValue)
    }
}

// MARK: - Command line

/// `arca up|down` and `arca compose <verb>`.
public struct ComposeCommand: Equatable, Sendable {
    public enum Verb: String, CaseIterable, Sendable {
        case up, down, ps, logs, exec, start, stop, restart, config, build, pull
    }
    public var verb: Verb
    /// `-f FILE` (relative to the current folder).
    public var file: String?
    /// `-p NAME`.
    public var projectName: String?
    public var profiles: [String] = []
    public var services: [String] = []
    // up
    public var detach = false
    public var up = ComposeUpOptions()
    // down
    public var down = ComposePlanner.DownOptions()
    // logs
    public var follow = false
    public var tail: String?
    // exec
    public var execFlags: [String] = []
    public var command: [String] = []
    public var noTTY = false
    // stop / restart
    public var timeout: String?
    // ps: extra arguments for `container list`
    public var listArguments: [String] = []
    // config
    public var servicesOnly = false
    /// `-h`/`--help` anywhere before a command `exec` runs.
    public var help = false
    /// `--dry-run` (and `-n` for `arca up`/`down`).
    public var dryRun = false

    public init(verb: Verb) { self.verb = verb }

    /// `arguments` starts after `up`/`down`, or after `compose`.
    public static func parse(_ arguments: [String], verb given: Verb? = nil) throws -> ComposeCommand {
        var args = arguments[...]
        // Project options may come before the verb (`arca compose -p demo up`).
        var file: String?, project: String?, profiles: [String] = []
        func takeValue(_ flag: String, _ inline: String?) throws -> String {
            if let inline { return inline }
            guard let next = args.first else { throw ArcaError.message("\(flag) needs a value.") }
            args = args.dropFirst()
            return next
        }
        func projectOption(_ token: String) throws -> Bool {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-f", "--file": file = try takeValue(flag, inline); return true
            case "-p", "--project-name": project = try takeValue(flag, inline); return true
            case "--profile": profiles.append(try takeValue(flag, inline)); return true
            default: return false
            }
        }
        var verb = given
        var help = false, dryRun = false
        if verb == nil {
            while let token = args.first {
                args = args.dropFirst()
                if try projectOption(token) { continue }
                if token == "-h" || token == "--help" || token == "help" { help = true; continue }
                if token == "--dry-run" { dryRun = true; continue }
                guard let parsed = Verb(rawValue: token) else {
                    throw ArcaError.message(token.hasPrefix("-") ? "arca compose doesn't know \(token)." : "arca compose has no \(token); see arca compose --help.")
                }
                verb = parsed
                break
            }
        }
        guard let verb else {
            if help { var command = ComposeCommand(verb: .up); command.help = true; return command }
            throw ArcaError.message("arca compose needs a command: \(Verb.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        var command = ComposeCommand(verb: verb)
        command.help = help; command.dryRun = dryRun
        while let token = args.first {
            args = args.dropFirst()
            // After `logs`, -f is --follow (as in docker compose); everywhere else it names the file.
            if !(verb == .logs && RunFlags.split(token).0 == "-f"), try projectOption(token) { continue }
            let (flag, inline) = RunFlags.split(token)
            if flag == "-h" || flag == "--help" { command.help = true; continue }
            if flag == "--dry-run" || (given != nil && flag == "-n" && (verb == .up || verb == .down)) { command.dryRun = true; continue }
            switch (verb, flag) {
            case (.exec, _) where command.services.isEmpty:
                // Flags before the service go to `container exec`; the service ends them.
                if flag == "-T" || flag == "--no-tty" { command.noTTY = true; continue }
                if token.hasPrefix("-") {
                    command.execFlags.append(token)
                    if ["-e", "--env", "-w", "--workdir", "-u", "--user", "--env-file", "--uid", "--gid"].contains(flag), inline == nil {
                        command.execFlags.append(try takeValue(flag, nil))
                    }
                    continue
                }
                command.services = [token]
                command.command = Array(args)
                args = []
            case (.up, "-d"), (.up, "--detach"): command.detach = true
            case (.up, "--build"): command.up.build = true
            case (.up, "--no-build"): command.up.noBuild = true
            case (.up, "--force-recreate"): command.up.forceRecreate = true
            case (.up, "--no-recreate"): command.up.noRecreate = true
            case (.up, "--remove-orphans"), (.down, "--remove-orphans"): command.up.removeOrphans = true
            case (.down, "-v"), (.down, "--volumes"): command.down.volumes = true
            case (.down, "-t"), (.down, "--timeout"), (.stop, "-t"), (.stop, "--timeout"), (.restart, "-t"), (.restart, "--timeout"):
                let value = try takeValue(flag, inline)
                guard let seconds = Int(value), seconds >= 0 else { throw ArcaError.message("\(flag) takes whole seconds.") }
                command.timeout = value; command.down.timeout = seconds
            case (.logs, "-f"), (.logs, "--follow"): command.follow = true
            case (.logs, "-n"), (.logs, "--tail"):
                let value = try takeValue(flag, inline)
                guard Int(value) != nil || value == "all" else { throw ArcaError.message("\(flag) takes a number of lines.") }
                command.tail = value == "all" ? nil : value
            case (.config, "--services"): command.servicesOnly = true
            case (.ps, _) where token.hasPrefix("-"):
                command.listArguments.append(token)
                if flag == "--format", inline == nil { command.listArguments.append(try takeValue(flag, nil)) }
            default:
                guard !token.hasPrefix("-") else { throw ArcaError.message("arca \(verb == .up || verb == .down ? "" : "compose ")\(verb.rawValue) doesn't know \(token).") }
                guard verb != .down else { throw ArcaError.message("arca down takes no services; it removes the whole project.") }
                command.services.append(token)
            }
        }
        if command.help { return command }
        if verb == .ps && command.services.count > 1 { throw ArcaError.message("arca compose ps takes at most one service.") }
        if verb == .exec && command.services.isEmpty { throw ArcaError.message("arca compose exec needs a service and a command.") }
        if verb == .exec && command.command.isEmpty { throw ArcaError.message("arca compose exec \(command.services[0]) needs a command.") }
        if command.up.build && command.up.noBuild { throw ArcaError.message("--build and --no-build don't go together.") }
        if command.up.forceRecreate && command.up.noRecreate { throw ArcaError.message("--force-recreate and --no-recreate don't go together.") }
        command.file = file; command.projectName = project; command.profiles = profiles
        command.up.services = verb == .up ? command.services : []
        command.up.profiles = profiles
        return command
    }

    /// Whether the verb needs the compose file (the others find the project by its labels).
    public var needsFile: Bool { [.up, .config, .build, .pull].contains(verb) }

    public static let usage = """
        Usage: arca up [-d] [SERVICE…]       start a compose project (compose.yaml in this folder)
               arca down [-v]                stop and delete its containers and networks (-v: volumes too)
               arca compose [-f FILE] [-p NAME] [--profile P] COMMAND
                 up [-d] [--build|--no-build] [--force-recreate|--no-recreate] [--remove-orphans] [SERVICE…]
                 down [-v] [-t SECONDS]
                 ps [container list options]   logs [-f] [-n N] [SERVICE…]
                 exec [-T] [exec options] SERVICE COMMAND…
                 start|stop|restart [-t SECONDS] [SERVICE…]
                 config [--services]           build [SERVICE…]   pull [SERVICE…]

        Each service is one container, <project>-<service>, on the project's networks (<project>_default unless the
        file names others). Containers find each other by service name: each gets the alias <service>.<project>
        (<service>.<network>.<project> on its other networks; DNS answers aren't per network, so list the network
        that services share with it first) and --dns-search <project>. Containers can't share a
        network namespace (each is its own VM), so network_mode: service:… and localhost between services don't work.
        Without -d, up follows the logs and stops the project on Ctrl-C. A container is recreated only when its
        configuration changed or its image did (rebuilt, or the tag pulled to a newer image). Unset $VARIABLES read as
        empty strings, with a warning. restart: policies are ignored (no daemon). -n prints the commands without
        running them.
        """
}
