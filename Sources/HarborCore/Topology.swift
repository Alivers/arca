import Foundation

/// Ownership and lease metadata for an agent-managed container sandbox.
public struct SandboxLease: Hashable, Sendable {
    public var containerID: String
    public var agentName: String
    public var session: String
    public var ttlSeconds: TimeInterval?
    public var startedAt: Date?
    public var takenOver: Bool
    public var snapshotReference: String?

    public init(containerID: String, agentName: String, session: String = "", ttlSeconds: TimeInterval? = nil,
                startedAt: Date? = nil, takenOver: Bool = false, snapshotReference: String? = nil) {
        self.containerID = containerID
        self.agentName = agentName
        self.session = session
        self.ttlSeconds = ttlSeconds
        self.startedAt = startedAt
        self.takenOver = takenOver
        self.snapshotReference = snapshotReference
    }

    /// Standard label keys that agents or Harbor can attach to container runs.
    public enum Label {
        public static let actor = "harbor.actor"
        public static let agent = "harbor.agent"
        public static let session = "harbor.session"
        public static let ttl = "harbor.ttl"
    }

    public var displayOrigin: String {
        session.isEmpty ? agentName : "\(agentName) \(session)"
    }

    public var expiresAt: Date? {
        guard let ttlSeconds, ttlSeconds > 0, let startedAt else { return nil }
        return startedAt.addingTimeInterval(ttlSeconds)
    }

    /// Remaining lease duration in seconds, or nil when frozen by takeover or without a TTL.
    public func remaining(at now: Date = Date()) -> TimeInterval? {
        guard !takenOver, let expiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSince(now))
    }

    /// Fraction of the original TTL still remaining (0...1), or 1 while frozen by human takeover.
    public func fractionRemaining(at now: Date = Date()) -> Double? {
        if takenOver { return 1 }
        guard let ttlSeconds, ttlSeconds > 0, let rem = remaining(at: now) else { return nil }
        return min(1, max(0, rem / ttlSeconds))
    }

    public func remainingLabel(at now: Date = Date()) -> String {
        if takenOver { return "TTL FROZEN" }
        guard let rem = remaining(at: now) else { return "AGENT" }
        let total = Int(rem.rounded())
        if total <= 0 { return "EXPIRED" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 { return String(format: "TTL %dh %02dm", hours, minutes) }
        return String(format: "TTL %02d:%02d", minutes, seconds)
    }

    /// Parses durations like "900", "15m", "1h", "45s".
    public static func parseDuration(_ raw: String?) -> TimeInterval? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if let seconds = TimeInterval(s), seconds > 0 { return seconds }
        let suffix = s.last
        let number = String(s.dropLast())
        guard let value = TimeInterval(number), value > 0 else { return nil }
        switch suffix {
        case "s": return value
        case "m": return value * 60
        case "h": return value * 3600
        case "d": return value * 86_400
        default: return nil
        }
    }

    private static let heuristicTokens = ["claude", "codex", "cursor", "opencode", "aider", "sandbox", "agent"]

    /// Derives a lease when the container carries agent labels, matches agent naming heuristics, or was marked by the user.
    public static func detect(for container: ContainerRow, markedAgentIDs: Set<String> = [],
                              takenOverIDs: Set<String> = [], snapshots: [String: String] = [:]) -> SandboxLease? {
        let labels = container.details?.labels ?? [:]
        let actor = labels[Label.actor]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if actor == "human" && !markedAgentIDs.contains(container.id) { return nil }

        let explicitAgent = labels[Label.agent]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicitSession = labels[Label.session]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ttl = parseDuration(labels[Label.ttl])
        let loweredName = container.name.lowercased()

        let detectedAgent: String?
        if actor == "agent" || !explicitAgent.isEmpty {
            detectedAgent = explicitAgent.isEmpty ? "agent" : explicitAgent
        } else if markedAgentIDs.contains(container.id) {
            detectedAgent = "agent"
        } else if let token = heuristicTokens.first(where: { loweredName.contains($0) }) {
            detectedAgent = token
        } else {
            detectedAgent = nil
        }
        guard let agentName = detectedAgent else { return nil }
        return SandboxLease(
            containerID: container.id,
            agentName: agentName,
            session: explicitSession,
            ttlSeconds: ttl,
            startedAt: container.details?.started ?? container.details?.created,
            takenOver: takenOverIDs.contains(container.id),
            snapshotReference: snapshots[container.id]
        )
    }
}

/// Pure, deterministic topology derived from live containers and their ports, networks, volumes and mounts.
public struct TopologyGraph: Hashable, Sendable {
    public enum WorkloadGroup: Hashable, Sendable {
        case sandbox(agent: String, session: String)
        case standalone

        public var id: String {
            switch self {
            case .sandbox(let agent, let session): "sandbox:\(agent):\(session)"
            case .standalone: "standalone"
            }
        }
        public var title: String {
            switch self {
            case .sandbox(let agent, let session): session.isEmpty ? agent : "\(agent) \(session)"
            case .standalone: "LOCAL CONTAINERS"
            }
        }
        public var badge: String {
            switch self {
            case .sandbox: "SANDBOX"
            case .standalone: "LOCAL"
            }
        }
        public var isSandbox: Bool {
            if case .sandbox = self { return true }
            return false
        }
    }

    public struct IngressNode: Identifiable, Hashable, Sendable {
        public var id: String
        public var containerID: String
        public var port: PortMapping
        public var running: Bool
        public var accessibilityID: String { "ingress.\(port.hostPort)" }
        public var label: String { ":\(port.hostPort)" }
    }

    public struct WorkloadNode: Identifiable, Hashable, Sendable {
        public var id: String { container.id }
        public var container: ContainerRow
        public var group: WorkloadGroup
        public var lease: SandboxLease?
        public var accessibilityID: String { "node.\(container.name)" }
        public var isSandbox: Bool { lease != nil }
        public var isTakenOver: Bool { lease?.takenOver == true }
    }

    public struct WorkloadCluster: Identifiable, Hashable, Sendable {
        public var id: String { group.id }
        public var group: WorkloadGroup
        public var nodes: [WorkloadNode]
    }

    public enum ResourceKind: String, Codable, Hashable, Sendable {
        case network
        case volume
        case readOnlyMount
        case writableMount
    }

    public struct ResourceNode: Identifiable, Hashable, Sendable {
        public var id: String
        public var kind: ResourceKind
        public var name: String
        public var detail: String
        public var attachedContainerIDs: [String]
        public var hasWritableAttachment: Bool
        public var accessibilityID: String {
            switch kind {
            case .network: "network.\(name)"
            case .volume: "volume.\(name)"
            case .readOnlyMount, .writableMount: "mount.\(name)"
            }
        }
    }

    /// Four orthogonal wire types: geometry encodes connection kind while brightness/color encodes focus and ownership.
    public enum WireKind: String, Codable, Hashable, Sendable {
        /// Host port -> container ingress: thin solid wire with directional pulse.
        case ingress
        /// Container <-> network bus: cyan-accented routing wire into bus spine.
        case network
        /// Container <-> writable volume or rw bind mount: heavier solid wire with filled terminals.
        case volumeRW
        /// Container <-> read-only mount or ro volume: dashed wire with hollow terminals.
        case mountRO
    }

    public struct Edge: Identifiable, Hashable, Sendable {
        public var id: String { "\(fromID)->\(toID):\(kind.rawValue):\(label)" }
        public var fromID: String
        public var toID: String
        public var containerID: String
        public var kind: WireKind
        public var label: String
    }

    public struct FocusState: Hashable, Sendable {
        public var targetID: String?
        public var primaryNodeIDs: Set<String>
        public var primaryEdgeIDs: Set<String>
        /// Neighbor containers sharing a network or volume with the focused container.
        public var neighborNodeIDs: Set<String>
        /// Secondary half-lit wires connecting neighbors to those shared resources.
        public var neighborEdgeIDs: Set<String>
    }

    public var ingress: [IngressNode]
    public var clusters: [WorkloadCluster]
    public var workloads: [WorkloadNode]
    public var resources: [ResourceNode]
    public var edges: [Edge]

    public static func build(containers: [ContainerRow],
                             networkSubnets: [String: String] = [:],
                             markedAgentIDs: Set<String> = [],
                             takenOverIDs: Set<String> = [],
                             snapshots: [String: String] = [:]) -> TopologyGraph {
        let sorted = containers.sorted {
            if $0.running != $1.running { return $0.running }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        var ingress: [IngressNode] = []
        var workloads: [WorkloadNode] = []
        var edges: [Edge] = []

        var netMap: [String: (detail: String, containers: [String])] = [:]
        var volMap: [String: (containers: [String], rw: Bool)] = [:]
        var mountMap: [String: (name: String, source: String, containers: [String], rw: Bool)] = [:]

        for container in sorted {
            let lease = SandboxLease.detect(for: container, markedAgentIDs: markedAgentIDs,
                                            takenOverIDs: takenOverIDs, snapshots: snapshots)
            let group: WorkloadGroup = if let lease {
                .sandbox(agent: lease.agentName, session: lease.session)
            } else {
                .standalone
            }

            let workload = WorkloadNode(container: container, group: group, lease: lease)
            workloads.append(workload)

            for port in container.portMappings {
                let portID = "port:\(container.id):\(port.hostAddress):\(port.hostPort)->\(port.containerPort)/\(port.transport)"
                ingress.append(IngressNode(id: portID, containerID: container.id, port: port, running: container.running))
                edges.append(Edge(fromID: portID, toID: container.id, containerID: container.id, kind: .ingress, label: port.label))
            }

            if let details = container.details {
                for net in details.networks {
                    let netID = "net:\(net.name)"
                    var entry = netMap[net.name] ?? (detail: networkSubnets[net.name] ?? net.gateway, containers: [])
                    if !entry.containers.contains(container.id) { entry.containers.append(container.id) }
                    if entry.detail.isEmpty, !net.address.isEmpty { entry.detail = net.address }
                    netMap[net.name] = entry
                    edges.append(Edge(fromID: container.id, toID: netID, containerID: container.id, kind: .network, label: net.name))
                }

                for mount in details.mounts {
                    if mount.kind == "volume", !mount.source.isEmpty {
                        let volID = "vol:\(mount.source)"
                        var entry = volMap[mount.source] ?? (containers: [], rw: false)
                        if !entry.containers.contains(container.id) { entry.containers.append(container.id) }
                        if !mount.readOnly { entry.rw = true }
                        volMap[mount.source] = entry
                        edges.append(Edge(fromID: container.id, toID: volID, containerID: container.id,
                                          kind: mount.readOnly ? .mountRO : .volumeRW, label: mount.destination))
                    } else if mount.kind == "bind" || mount.kind == "tmpfs" {
                        let rawKey = mount.source.isEmpty ? mount.destination : mount.source
                        let shortName = URL(fileURLWithPath: rawKey).lastPathComponent
                        let displayName = shortName.isEmpty ? rawKey : shortName
                        let mountID = "mount:\(rawKey)"
                        var entry = mountMap[mountID] ?? (name: displayName, source: rawKey, containers: [], rw: false)
                        if !entry.containers.contains(container.id) { entry.containers.append(container.id) }
                        if !mount.readOnly { entry.rw = true }
                        mountMap[mountID] = entry
                        edges.append(Edge(fromID: container.id, toID: mountID, containerID: container.id,
                                          kind: mount.readOnly ? .mountRO : .volumeRW, label: mount.destination))
                    }
                }
            }
        }

        // Order clusters: Standalone containers first, then Agent Sandboxes.
        var grouped: [String: (group: WorkloadGroup, nodes: [WorkloadNode])] = [:]
        var order: [String] = []
        for node in workloads {
            if grouped[node.group.id] == nil {
                order.append(node.group.id)
                grouped[node.group.id] = (node.group, [node])
            } else {
                grouped[node.group.id]?.nodes.append(node)
            }
        }
        let rank: (WorkloadGroup) -> Int = { group in
            switch group {
            case .standalone: 0
            case .sandbox: 1
            }
        }
        let clusters = order
            .compactMap { grouped[$0] }
            .sorted { a, b in
                let ra = rank(a.group), rb = rank(b.group)
                if ra != rb { return ra < rb }
                return a.group.title.localizedStandardCompare(b.group.title) == .orderedAscending
            }
            .map { WorkloadCluster(group: $0.group, nodes: $0.nodes) }

        var resources: [ResourceNode] = []
        for name in netMap.keys.sorted() {
            let info = netMap[name]!
            resources.append(ResourceNode(id: "net:\(name)", kind: .network, name: name,
                                          detail: info.detail, attachedContainerIDs: info.containers, hasWritableAttachment: false))
        }
        for name in volMap.keys.sorted() {
            let info = volMap[name]!
            resources.append(ResourceNode(id: "vol:\(name)", kind: .volume, name: name,
                                          detail: "\(info.containers.count) \(info.containers.count == 1 ? "ref" : "refs")",
                                          attachedContainerIDs: info.containers, hasWritableAttachment: info.rw))
        }
        for key in mountMap.keys.sorted() {
            let info = mountMap[key]!
            resources.append(ResourceNode(id: key, kind: info.rw ? .writableMount : .readOnlyMount, name: info.name,
                                          detail: info.source, attachedContainerIDs: info.containers, hasWritableAttachment: info.rw))
        }

        return TopologyGraph(ingress: ingress, clusters: clusters, workloads: workloads, resources: resources, edges: edges)
    }

    public func workload(id: String) -> WorkloadNode? { workloads.first { $0.id == id } }
    public func resource(id: String) -> ResourceNode? { resources.first { $0.id == id } }

    /// Computes primary focused nodes/edges plus secondary shared-resource neighbor hints.
    public func focus(on targetID: String?) -> FocusState {
        guard let targetID else {
            return FocusState(targetID: nil, primaryNodeIDs: [], primaryEdgeIDs: [], neighborNodeIDs: [], neighborEdgeIDs: [])
        }
        var primaryNodes: Set<String> = [targetID]
        var primaryEdges: Set<String> = []
        var neighborNodes: Set<String> = []
        var neighborEdges: Set<String> = []

        if workload(id: targetID) != nil {
            var touchedResources: Set<String> = []
            for edge in edges where edge.containerID == targetID {
                primaryEdges.insert(edge.id)
                primaryNodes.insert(edge.fromID)
                primaryNodes.insert(edge.toID)
                if edge.toID.hasPrefix("net:") || edge.toID.hasPrefix("vol:") || edge.toID.hasPrefix("mount:") {
                    touchedResources.insert(edge.toID)
                }
            }
            // Shared-resource neighbor hints: reveal other containers touching the same volume or network.
            for edge in edges where edge.containerID != targetID && touchedResources.contains(edge.toID) {
                neighborEdges.insert(edge.id)
                neighborNodes.insert(edge.containerID)
            }
        } else if let res = resource(id: targetID) {
            for edge in edges where edge.toID == res.id || edge.fromID == res.id {
                primaryEdges.insert(edge.id)
                primaryNodes.insert(edge.fromID)
                primaryNodes.insert(edge.toID)
            }
        } else if let port = ingress.first(where: { $0.id == targetID }) {
            return focus(on: port.containerID)
        }

        return FocusState(targetID: targetID, primaryNodeIDs: primaryNodes, primaryEdgeIDs: primaryEdges,
                          neighborNodeIDs: neighborNodes, neighborEdgeIDs: neighborEdges)
    }

    /// Containers impacted if a resource (volume, network or mount) is modified or removed.
    public func dependents(ofResource resourceID: String) -> [WorkloadNode] {
        guard let res = resource(id: resourceID) else { return [] }
        let set = Set(res.attachedContainerIDs)
        return workloads.filter { set.contains($0.id) }
    }

    /// Produces a deterministic JSON diagnostic bundle suitable for handing off to an AI agent.
    public func agentContextJSON(for containerID: String?, recentLogs: String? = nil) -> String {
        var root: [String: Any] = ["schema": "harbor.context.v1"]
        if let containerID, let node = workload(id: containerID) {
            let state = focus(on: containerID)
            let neighbors = workloads.filter { state.neighborNodeIDs.contains($0.id) }.map { $0.container.name }
            var containerObj: [String: Any] = [
                "id": node.container.id,
                "name": node.container.name,
                "image": node.container.image,
                "state": node.container.state,
                "accessibilityId": node.accessibilityID,
                "actor": node.lease != nil ? "agent" : "human",
                "ports": node.container.portMappings.map(\.label),
                "networks": node.container.details?.networks.map { ["name": $0.name, "address": $0.address] } ?? [],
                "mounts": node.container.details?.mounts.map { ["kind": $0.kind, "source": $0.source, "destination": $0.destination, "readOnly": $0.readOnly] } ?? [],
                "sharedNeighbors": neighbors,
                "cli": [
                    "logs": "container logs -n 200 \(Command.quote(node.container.id))",
                    "exec": "container exec --interactive --tty \(Command.quote(node.container.id)) /bin/sh",
                    "inspect": "container inspect \(Command.quote(node.container.id))"
                ]
            ]
            if let lease = node.lease {
                var leaseObj: [String: Any] = [
                    "agent": lease.agentName,
                    "session": lease.session,
                    "takenOver": lease.takenOver
                ]
                if let snap = lease.snapshotReference { leaseObj["snapshot"] = snap }
                containerObj["lease"] = leaseObj
            }
            if let recentLogs, !recentLogs.isEmpty {
                let tail = recentLogs.split(whereSeparator: \.isNewline).suffix(40).map(String.init)
                containerObj["recentLogsTail"] = tail
            }
            root["container"] = containerObj
        } else {
            root["containers"] = workloads.map { node in
                [
                    "id": node.container.id,
                    "name": node.container.name,
                    "image": node.container.image,
                    "state": node.container.state,
                    "actor": node.lease != nil ? "agent" : "human",
                    "takenOver": node.isTakenOver,
                    "accessibilityId": node.accessibilityID
                ] as [String: Any]
            }
            root["resources"] = resources.map { res in
                [
                    "id": res.id,
                    "kind": res.kind.rawValue,
                    "name": res.name,
                    "attached": res.attachedContainerIDs,
                    "accessibilityId": res.accessibilityID
                ] as [String: Any]
            }
            root["edges"] = edges.map { edge in
                ["from": edge.fromID, "to": edge.toID, "kind": edge.kind.rawValue, "label": edge.label]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Parses inline Command Deck input (⌘K) into safe argv-based intents without shell evaluation.
public enum CommandDeckParser {
    public enum Intent: Equatable, Sendable {
        case run(arguments: [String], image: String)
        case pull(reference: String)
        case takeover(containerName: String)
        case exec(containerName: String, shell: [String])
        case native(arguments: [String])
        case search(query: String)
    }

    public static func parse(_ raw: String) -> Intent {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let tokens = try? ArgumentTokenizer.split(trimmed), let first = tokens.first else {
            return .search(query: trimmed)
        }
        let verb = first.lowercased()
        let rest = Array(tokens.dropFirst())
        switch verb {
        case "run" where !rest.isEmpty:
            var args = ["run"]
            if !rest.contains("-d") && !rest.contains("--detach") { args.append("--detach") }
            args += rest
            let image = rest.last(where: { !$0.hasPrefix("-") }) ?? rest.last ?? ""
            return .run(arguments: args, image: image)
        case "pull" where rest.count == 1 && ImageReference.isValid(rest[0]):
            return .pull(reference: rest[0])
        case "takeover" where !rest.isEmpty:
            return .takeover(containerName: rest[0])
        case "exec" where !rest.isEmpty:
            let shell = rest.count > 1 ? Array(rest.dropFirst()) : ["/bin/sh"]
            return .exec(containerName: rest[0], shell: shell)
        case "container" where !rest.isEmpty:
            return .native(arguments: rest)
        default:
            return .search(query: trimmed)
        }
    }

    /// Human-readable CLI preview for an intent, or nil for plain search queries.
    public static func preview(for intent: Intent) -> String? {
        switch intent {
        case .run(let args, _): "container " + args.map(Command.quote).joined(separator: " ")
        case .pull(let ref): "container image pull " + Command.quote(ref)
        case .takeover(let name): "lock agent lease · freeze TTL · focus \(name)"
        case .exec(let name, let shell): "container exec -it \(Command.quote(name)) " + shell.map(Command.quote).joined(separator: " ")
        case .native(let args): "container " + args.map(Command.quote).joined(separator: " ")
        case .search: nil
        }
    }
}
