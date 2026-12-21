import Foundation

// Compose projects ("stacks") as Arca's Switchboard shows them: grouped by the labels `arca up` puts on what it
// creates, joined with the compose file when it can be read (for depends_on, health checks and the Up plan),
// laid out by start order and network, and summarised as the plan Up would run.

// MARK: - Files

/// A compose file Arca read for a stack: the parsed project, or why it couldn't be used.
public enum ComposeFileRead: Equatable, Sendable {
    case loaded(ComposeProject)
    case failed(String)

    public var project: ComposeProject? { if case .loaded(let p) = self { return p }; return nil }
    public var problem: String? { if case .failed(let text) = self { return text }; return nil }

    /// Reads `path` (and `.env` beside it) the way `arca up -f path` does. `projectName` is the stack's label when
    /// the stack exists, so a project started with `-p` keeps its name; nil for a remembered file whose stack is down.
    public static func read(path: String, projectName: String?, environment: [String: String]) -> ComposeFileRead {
        let url = URL(fileURLWithPath: path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return .failed(FileManager.default.fileExists(atPath: path) ? "Can't read \(path)." : "\(path) no longer exists.")
        }
        let directory = url.deletingLastPathComponent().path
        let dotEnv = try? String(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(".env"), encoding: .utf8)
        do {
            return .loaded(try ComposeLoader.load(text: text, file: path, directory: directory, projectName: projectName,
                                                  environment: environment, dotEnv: dotEnv))
        } catch {
            return .failed("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}

/// Compose files Arca remembers, newest first, so a stack that is down (its containers and networks deleted, so no
/// labels are left) still shows with an Up button.
public enum ComposeRecents {
    public static let limit = 20

    /// `list` with `path` moved to the front (added if new), capped at `limit`.
    public static func adding(_ path: String, to list: [String]) -> [String] {
        guard !path.isEmpty else { return list }
        return Array(([path] + list.filter { $0 != path }).prefix(limit))
    }
}

// MARK: - Model

public struct ComposeStackNetwork: Equatable, Sendable, Identifiable {
    /// The engine's network name (`shop_front`, or an external name).
    public var name: String
    /// The key in the file (`front`); the engine name when the file is unknown.
    public var key: String
    public var external: Bool
    public var subnet: String
    public var id: String { name }
}

public struct ComposeStackService: Equatable, Sendable, Identifiable {
    /// The compose service name.
    public var name: String
    /// The container `arca up` gives this service.
    public var containerName: String
    /// The container, when it exists.
    public var container: ContainerRow?
    /// Engine network names, in the file's order (or the container's when the file is unknown).
    public var networks: [String]
    public var dependsOn: [ComposeService.Dependency]
    public var healthcheck: ComposeService.Healthcheck?
    public var image: String
    /// A container labelled with this stack whose service is no longer in the file.
    public var isOrphan: Bool
    public var id: String { name }

    public var hasHealthcheck: Bool { !(healthcheck?.test.isEmpty ?? true) }
}

public struct ComposeStack: Equatable, Sendable, Identifiable {
    public var name: String
    /// The compose file, from the `com.arca.compose.file` label or the remembered list.
    public var file: String?
    public var project: ComposeProject?
    /// Why the file couldn't be used (gone, unreadable, invalid); the stack still shows from its labels.
    public var fileProblem: String?
    /// Services in start order (dependencies first).
    public var services: [ComposeStackService]
    public var networks: [ComposeStackNetwork]
    public var id: String { name }

    public var containers: [ContainerRow] { services.compactMap(\.container) }
    public var runningCount: Int { containers.filter(\.running).count }
    /// No container exists: the stack is down (or was never up), known only from a remembered file.
    public var isDown: Bool { containers.isEmpty }
    public func service(_ name: String) -> ComposeStackService? { services.first { $0.name == name } }
    public func service(containerID: String) -> ComposeStackService? { services.first { $0.container?.id == containerID } }
}

public enum ComposeStacks {
    /// The project label of a container, network or volume, if `arca up` made it.
    public static func project(of labels: [String: String]?) -> String? {
        guard let value = labels?[ComposeLabels.project], !value.isEmpty else { return nil }
        return value
    }

    /// Stacks from the engine's containers and networks, joined with the compose files read for them (keyed by
    /// path) and the remembered files whose stack has no containers (shown as down). Sorted by name.
    public static func build(containers: [ContainerRow], networks: [NetworkRecord], files: [String: ComposeFileRead],
                             remembered: [String]) -> [ComposeStack] {
        var rowsByProject: [String: [ContainerRow]] = [:]
        for row in containers {
            guard let name = project(of: row.details?.labels) else { continue }
            rowsByProject[name, default: []].append(row)
        }
        var stacks: [ComposeStack] = []
        for (name, rows) in rowsByProject {
            let file = rows.lazy.compactMap { $0.details?.labels[ComposeLabels.file] }.first { !$0.isEmpty }
            let read = file.flatMap { files[$0] }
            var problem = read?.problem
            var project = read?.project
            if let loaded = project, loaded.name != name {
                problem = "\(URL(fileURLWithPath: loaded.file).lastPathComponent) now names project \(loaded.name), not \(name)."
                project = nil
            }
            stacks.append(stack(name: name, file: file, project: project, problem: problem, rows: rows, networks: networks))
        }
        let present = Set(stacks.map(\.name))
        var seenDown: Set<String> = []
        for path in remembered {
            guard let project = files[path]?.project, !present.contains(project.name), seenDown.insert(project.name).inserted else { continue }
            stacks.append(stack(name: project.name, file: path, project: project, problem: nil, rows: [], networks: networks))
        }
        return stacks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func stack(name: String, file: String?, project: ComposeProject?, problem: String?, rows: [ContainerRow],
                      networks engineNetworks: [NetworkRecord]) -> ComposeStack {
        func row(for service: String) -> ContainerRow? { rows.first { $0.details?.labels[ComposeLabels.service] == service } }
        let subnets = Dictionary(engineNetworks.map { ($0.name, $0.subnet) }, uniquingKeysWith: { a, _ in a })
        var services: [ComposeStackService] = []
        var networks: [ComposeStackNetwork] = []
        if let project {
            // Start order for the active profiles, then any other service that has a container.
            var ordered = (try? ComposePlanner.order(project, services: [], profiles: [])) ?? project.services
            for service in project.services where !ordered.contains(where: { $0.name == service.name }) && row(for: service.name) != nil {
                ordered.append(service)
            }
            for service in ordered {
                let names = service.networks.map { project.network($0.key)?.name ?? $0.key }
                services.append(ComposeStackService(
                    name: service.name, containerName: ComposePlanner.containerName(service, project: project), container: row(for: service.name),
                    networks: names, dependsOn: service.dependsOn.filter { dep in ordered.contains { $0.name == dep.service } },
                    healthcheck: service.healthcheck, image: ComposePlanner.imageName(service, project: project), isOrphan: false))
            }
            let used = Set(services.flatMap(\.networks))
            for network in project.networks where used.contains(network.name) {
                networks.append(ComposeStackNetwork(name: network.name, key: network.key, external: network.external,
                                                    subnet: subnets[network.name] ?? network.subnets.first ?? ""))
            }
        }
        // Containers of this stack that the file doesn't account for (no file, or a service removed from it).
        let known = Set(services.map(\.name))
        let extra = rows.filter { row in !known.contains(row.details?.labels[ComposeLabels.service] ?? row.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for row in extra {
            let service = row.details?.labels[ComposeLabels.service] ?? row.id
            services.append(ComposeStackService(
                name: service, containerName: row.id, container: row, networks: row.details?.networks.map(\.name) ?? [],
                dependsOn: [], healthcheck: nil, image: row.image, isOrphan: project != nil))
        }
        // Networks seen only on containers (no file, or attached outside it), keyed by their engine name.
        for network in services.flatMap(\.networks) where !networks.contains(where: { $0.name == network }) {
            let record = engineNetworks.first { $0.name == network }
            let ours = ComposeStacks.project(of: record?.labels) == name
            networks.append(ComposeStackNetwork(name: network, key: ours ? (record?.labels[ComposeLabels.network] ?? network) : network,
                                                external: !ours, subnet: record?.subnet ?? ""))
        }
        return ComposeStack(name: name, file: file, project: project, fileProblem: problem, services: services, networks: networks)
    }

    /// Engine networks that belong to a stack (created by `arca up`), which Column 01 shows inside the stack instead
    /// of as network groups of their own.
    public static func ownedNetworkNames(_ networks: [NetworkRecord]) -> Set<String> {
        Set(networks.filter { project(of: $0.labels) != nil }.map(\.name))
    }
}

// MARK: - Layout

/// Where each service of a stack goes in the deck's topology: columns are start stages (a service's stage is one
/// more than the deepest stage it waits for), rows are grouped into bands by the set of networks a service is on.
/// A service on two networks sits in a band of its own between theirs ("front + back"), so nothing overlaps.
public struct ComposeStackLayout: Equatable, Sendable {
    public struct Band: Equatable, Sendable, Identifiable {
        /// The networks' keys, joined with " + " for a service on several.
        public var title: String
        /// The engine names of the networks, in stack order.
        public var networks: [String]
        public var detail: String
        public var firstRow: Int
        public var rowCount: Int
        public var isShared: Bool { networks.count > 1 }
        public var id: String { networks.joined(separator: "|") }
    }
    public struct Node: Equatable, Sendable, Identifiable {
        public var service: String
        public var stage: Int
        public var row: Int
        public var id: String { service }
    }
    public struct Edge: Equatable, Sendable, Identifiable {
        /// The service waited for.
        public var from: String
        /// The service that waits.
        public var to: String
        public var condition: ComposeService.Condition
        public var id: String { from + ">" + to }
    }

    public var stageTitles: [String]
    public var bands: [Band]
    public var nodes: [Node]
    public var edges: [Edge]
    public var rowCount: Int { bands.last.map { $0.firstRow + $0.rowCount } ?? 0 }
    public var stageCount: Int { stageTitles.count }

    public func node(_ service: String) -> Node? { nodes.first { $0.service == service } }

    public static func compute(_ stack: ComposeStack) -> ComposeStackLayout {
        let names = Set(stack.services.map(\.name))
        // Stages: longest chain of depends_on below each service (cycles are cut, which `arca up` refuses anyway).
        var stage: [String: Int] = [:]
        func depth(_ name: String, _ visiting: Set<String>) -> Int {
            if let known = stage[name] { return known }
            guard let service = stack.service(name), !visiting.contains(name) else { return 0 }
            let deps = service.dependsOn.map(\.service).filter(names.contains)
            let value = deps.map { depth($0, visiting.union([name])) + 1 }.max() ?? 0
            stage[name] = value
            return value
        }
        for service in stack.services { _ = depth(service.name, []) }
        let stageCount = (stage.values.max() ?? 0) + 1

        var titles: [String] = []
        for index in 0..<stageCount {
            if index == 0 { titles.append("1 · start"); continue }
            var waits: [String] = []
            for service in stack.services where stage[service.name] == index {
                for dep in service.dependsOn where names.contains(dep.service) {
                    let text = switch dep.condition {
                    case .started: dep.service
                    case .healthy: dep.service + " healthy"
                    case .completed: dep.service + " done"
                    }
                    if !waits.contains(text) { waits.append(text) }
                }
            }
            titles.append("\(index + 1) · after " + waits.joined(separator: ", "))
        }

        // Bands: one per distinct set of networks, ordered by their first and last network in stack order.
        let order = Dictionary(stack.networks.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { a, _ in a })
        func key(_ service: ComposeStackService) -> [String] {
            let nets = service.networks.filter { order[$0] != nil }
            return Array(Set(nets)).sorted { order[$0]! < order[$1]! }
        }
        var sets: [[String]] = []
        for service in stack.services where !sets.contains(key(service)) { sets.append(key(service)) }
        sets.sort { a, b in
            let (a0, a1) = (a.first.flatMap { order[$0] } ?? Int.max, a.last.flatMap { order[$0] } ?? Int.max)
            let (b0, b1) = (b.first.flatMap { order[$0] } ?? Int.max, b.last.flatMap { order[$0] } ?? Int.max)
            return (a0, a1, a.count) < (b0, b1, b.count)
        }
        let byName = Dictionary(stack.networks.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var bands: [Band] = []
        var nodes: [Node] = []
        var nextRow = 0
        for set in sets {
            let members = stack.services.filter { key($0) == set }
            var perStage: [Int: Int] = [:]
            for service in members {
                let s = stage[service.name] ?? 0
                let index = perStage[s, default: 0]
                perStage[s] = index + 1
                nodes.append(Node(service: service.name, stage: s, row: nextRow + index))
            }
            let rows = max(1, perStage.values.max() ?? 1)
            let nets = set.compactMap { byName[$0] }
            let title = nets.isEmpty ? "no network" : nets.map(\.key).joined(separator: " + ")
            let detail = nets.count == 1 ? (nets[0].external ? "external" : nets[0].subnet) : nets.count > 1 ? "on \(nets.count) networks" : ""
            bands.append(Band(title: title, networks: set, detail: detail, firstRow: nextRow, rowCount: rows))
            nextRow += rows
        }
        var edges: [Edge] = []
        for service in stack.services {
            for dep in service.dependsOn where names.contains(dep.service) {
                edges.append(Edge(from: dep.service, to: service.name, condition: dep.condition))
            }
        }
        return ComposeStackLayout(stageTitles: titles, bands: bands, nodes: nodes, edges: edges)
    }
}

// MARK: - Up plan

/// What `arca up` would do to a stack, per service, for the deck and the "changed" mark on the stack header.
public struct ComposeStackPlan: Equatable, Sendable {
    public enum Action: String, Equatable, Sendable {
        /// `rerun`: a one-shot service (`service_completed_successfully`) whose kept container runs again; not a change.
        case create, recreate, start, rerun, build, pull, keep
    }
    public struct Item: Equatable, Sendable, Identifiable {
        public var action: Action
        public var service: String
        public var reason: String
        public var id: String { action.rawValue + ":" + service }
    }

    /// One item per service and action; services with nothing to do are `keep`.
    public var items: [Item]
    /// Networks, volumes and folders `up` would create.
    public var resources: [String]
    public var notes: [String]
    /// Set when the planner refused (a missing external network, a name clash); nothing else is filled then.
    public var problem: String?

    public var changes: [Item] { items.filter { $0.action != .keep && $0.action != .rerun } }
    public var isUpToDate: Bool { problem == nil && changes.isEmpty && resources.isEmpty }
    /// Services whose container `up` would replace because their configuration changed.
    public var changedServices: [String] { items.filter { $0.action == .recreate }.map(\.service) }

    public init(items: [Item], resources: [String] = [], notes: [String] = [], problem: String? = nil) {
        self.items = items; self.resources = resources; self.notes = notes; self.problem = problem
    }

    public static func failed(_ problem: String) -> ComposeStackPlan { ComposeStackPlan(items: [], problem: problem) }

    /// Reads `plan`'s steps per service. `services` is the stack's start order.
    public static func summarize(_ plan: ComposePlan, services: [String]) -> ComposeStackPlan {
        var items: [Item] = []
        var resources: [String] = []
        var touched: Set<String> = []
        var recreated: Set<String> = []
        for step in plan.steps {
            if case .makeFolder(let path) = step.kind { resources.append("folder " + path); continue }
            if case .waitHealthy = step.kind { continue }
            guard let service = step.service else {
                if step.arguments.starts(with: ["network", "create"]) { resources.append("network " + (step.arguments.last ?? "")) }
                if step.arguments.starts(with: ["volume", "create"]) { resources.append("volume " + (step.arguments.last ?? "")) }
                continue
            }
            let verb = step.arguments.first ?? ""
            switch verb {
            case "build":
                items.append(Item(action: .build, service: service, reason: step.summary))
            case "image":
                items.append(Item(action: .pull, service: service, reason: step.summary))
            case "delete":
                recreated.insert(service)
                let reason = step.summary.range(of: "(").map { String(step.summary[$0.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "()")) }
                items.append(Item(action: .recreate, service: service, reason: reason ?? "configuration changed"))
            case "run":
                if !recreated.contains(service) { items.append(Item(action: .create, service: service, reason: "no container yet")) }
            case "start":
                items.append(step.kind == .runToCompletion ? Item(action: .rerun, service: service, reason: "runs to completion again")
                                                           : Item(action: .start, service: service, reason: "stopped"))
            default:
                continue
            }
            touched.insert(service)
        }
        for service in services where !touched.contains(service) {
            items.append(Item(action: .keep, service: service, reason: "up to date"))
        }
        // Start order, so the deck reads top to bottom like `up` runs.
        let rank = Dictionary(services.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let actionRank: [Action: Int] = [.build: 0, .pull: 1, .recreate: 2, .create: 3, .start: 4, .rerun: 5, .keep: 6]
        items = items.enumerated().sorted { a, b in
            (rank[a.element.service] ?? Int.max, actionRank[a.element.action] ?? 9, a.offset)
                < (rank[b.element.service] ?? Int.max, actionRank[b.element.action] ?? 9, b.offset)
        }.map(\.element)
        // "x is up to date." is what `keep` already says.
        let notes = plan.notes.filter { !$0.hasSuffix(" is up to date.") }
        return ComposeStackPlan(items: items, resources: resources, notes: notes)
    }

    /// The plan for `stack`'s file against the engine state, or why there is none.
    /// `envFileText` gives the contents of the services' env files (part of the config hash); the app passes the
    /// texts it read with the compose file, so an edited env file changes the plan.
    public static func compute(_ stack: ComposeStack, state: ComposeState, presets: [SizePreset],
                               envFileText: (String) -> String? = ComposePlanner.readText) -> ComposeStackPlan? {
        guard let project = stack.project else { return nil }
        do {
            let plan = try ComposePlanner.up(project, state: state, presets: presets, envFileText: envFileText)
            return summarize(plan, services: stack.services.map(\.name))
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

// MARK: - Health

/// A service's health as Arca's own probe sees it: Apple Container has no health state, so Arca runs the
/// compose `healthcheck.test` with `container exec` while the app is open, like `arca up` does when it waits.
public enum ComposeHealth: String, Equatable, Sendable {
    case starting, healthy, unhealthy

    /// Health after one more probe. `failures` counts failed probes in a row (this one included when it failed);
    /// a check is unhealthy after `retries` failures once `startPeriod` has passed since the container started.
    public static func next(passed: Bool, failures: Int, retries: Int, sinceStart: TimeInterval?, startPeriod: TimeInterval,
                            previous: ComposeHealth?) -> ComposeHealth {
        if passed { return .healthy }
        let inStartPeriod = (sinceStart ?? .infinity) < startPeriod
        if inStartPeriod && previous != .healthy { return .starting }
        return failures >= max(1, retries) ? .unhealthy : (previous ?? .starting)
    }

    /// Whether a failed probe counts towards `retries`: as in Docker, failures during the start period don't, unless a
    /// probe already passed (the service has started).
    public static func countsFailure(sinceStart: TimeInterval?, startPeriod: TimeInterval, previous: ComposeHealth?) -> Bool {
        previous == .healthy || (sinceStart ?? .infinity) >= startPeriod
    }

    /// Seconds between probes: the check's interval, but not more often than every `floor` seconds.
    public static func probeInterval(_ check: ComposeService.Healthcheck, floor: TimeInterval = 10) -> TimeInterval {
        max(floor, check.interval)
    }
}

// MARK: - Logs

/// The last lines of each service's log, merged into one list for the stack's Logs tab: lines that start with an
/// ISO 8601 time are ordered by it; lines without one stay after the line before them (a log without any time goes last).
public enum ComposeStackLogs {
    public struct Line: Equatable, Sendable, Identifiable {
        public var service: String
        public var text: String
        public var id: Int
    }

    public static func merge(_ logs: [(service: String, text: String)]) -> [Line] {
        var entries: [(service: String, text: String, time: Date?, order: Int)] = []
        var order = 0
        for log in logs {
            var last: Date?
            for line in log.text.split(separator: "\n", omittingEmptySubsequences: true) {
                let text = String(line)
                let time = timestamp(text) ?? last
                last = time
                entries.append((log.service, text, time, order))
                order += 1
            }
        }
        // Timed lines interleave; a service whose lines carry no time at all comes last, in its own order.
        let sorted = entries.sorted { a, b in
            (a.time ?? .distantFuture, a.order) < (b.time ?? .distantFuture, b.order)
        }
        return sorted.enumerated().map { Line(service: $0.element.service, text: $0.element.text, id: $0.offset) }
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func timestamp(_ line: String) -> Date? {
        // `2026-12-20T18:04:31Z`, `2026-12-20T18:04:31.123456Z`, `2026-12-20 18:04:31` (first 19+ characters).
        let head = line.prefix(35)
        guard head.count >= 19 else { return nil }
        let chars = Array(head)
        guard chars[4] == "-", chars[7] == "-", chars[10] == "T" || chars[10] == " ", chars[13] == ":", chars[16] == ":" else { return nil }
        var end = 19
        if end < chars.count, chars[end] == "." || chars[end] == "," {
            end += 1
            while end < chars.count, chars[end].isNumber { end += 1 }
        }
        var zone = ""
        if end < chars.count, chars[end] == "Z" { zone = "Z" }
        else if end + 6 <= chars.count, chars[end] == "+" || chars[end] == "-" { zone = String(chars[end..<end + 6]) }
        let base = String(chars[0..<19]).replacingOccurrences(of: " ", with: "T")
        let fraction = end > 20 ? Double("0." + String(chars[20..<end])) ?? 0 : 0
        let date = isoFormatter.date(from: base + (zone.isEmpty ? "Z" : zone))
        return date.map { $0.addingTimeInterval(fraction) }
    }
}
