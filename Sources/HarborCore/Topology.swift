import Foundation

/// Pure, deterministic container topology backing Harbor's agent context JSON export (`harbor.context.v1`).
public struct TopologyGraph: Hashable, Sendable {
    private struct Lease: Hashable, Sendable {
        var agentName: String
        var session: String
        var takenOver: Bool
        var snapshotReference: String?
    }

    private struct Workload: Hashable, Sendable {
        var container: ContainerRow
        var lease: Lease?
        var accessibilityID: String { "node.\(container.name)" }
        var isTakenOver: Bool { lease?.takenOver == true }
    }

    private enum ResourceKind: String, Hashable, Sendable {
        case network
        case volume
        case readOnlyMount
        case writableMount
    }

    private struct Resource: Hashable, Sendable {
        var id: String
        var kind: ResourceKind
        var name: String
        var attachedContainerIDs: [String]
        var accessibilityID: String {
            switch kind {
            case .network: "network.\(name)"
            case .volume: "volume.\(name)"
            case .readOnlyMount, .writableMount: "mount.\(name)"
            }
        }
    }

    private enum WireKind: String, Hashable, Sendable {
        case ingress
        case network
        case volumeRW
        case mountRO
    }

    private struct Edge: Hashable, Sendable {
        var fromID: String
        var toID: String
        var containerID: String
        var kind: WireKind
        var label: String
    }

    private var workloads: [Workload]
    private var resources: [Resource]
    private var edges: [Edge]

    public static func build(containers: [ContainerRow],
                             markedAgentIDs: Set<String> = [],
                             takenOverIDs: Set<String> = [],
                             snapshots: [String: String] = [:]) -> TopologyGraph {
        let sorted = containers.sorted {
            if $0.running != $1.running { return $0.running }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        var workloads: [Workload] = []
        var edges: [Edge] = []

        var netMap: [String: [String]] = [:]
        var volMap: [String: [String]] = [:]
        var mountMap: [String: (name: String, containers: [String], rw: Bool)] = [:]

        for container in sorted {
            let lease = detectLease(for: container, markedAgentIDs: markedAgentIDs,
                                    takenOverIDs: takenOverIDs, snapshots: snapshots)
            workloads.append(Workload(container: container, lease: lease))

            for port in container.portMappings {
                let portID = "port:\(container.id):\(port.hostAddress):\(port.hostPort)->\(port.containerPort)/\(port.transport)"
                edges.append(Edge(fromID: portID, toID: container.id, containerID: container.id, kind: .ingress, label: port.label))
            }

            if let details = container.details {
                for net in details.networks {
                    let netID = "net:\(net.name)"
                    var attached = netMap[net.name] ?? []
                    if !attached.contains(container.id) { attached.append(container.id) }
                    netMap[net.name] = attached
                    edges.append(Edge(fromID: container.id, toID: netID, containerID: container.id, kind: .network, label: net.name))
                }

                for mount in details.mounts {
                    if mount.kind == "volume", !mount.source.isEmpty {
                        let volID = "vol:\(mount.source)"
                        var attached = volMap[mount.source] ?? []
                        if !attached.contains(container.id) { attached.append(container.id) }
                        volMap[mount.source] = attached
                        edges.append(Edge(fromID: container.id, toID: volID, containerID: container.id,
                                          kind: mount.readOnly ? .mountRO : .volumeRW, label: mount.destination))
                    } else if mount.kind == "bind" || mount.kind == "tmpfs" {
                        let rawKey = mount.source.isEmpty ? mount.destination : mount.source
                        let shortName = URL(fileURLWithPath: rawKey).lastPathComponent
                        let displayName = shortName.isEmpty ? rawKey : shortName
                        let mountID = "mount:\(rawKey)"
                        var entry = mountMap[mountID] ?? (name: displayName, containers: [], rw: false)
                        if !entry.containers.contains(container.id) { entry.containers.append(container.id) }
                        if !mount.readOnly { entry.rw = true }
                        mountMap[mountID] = entry
                        edges.append(Edge(fromID: container.id, toID: mountID, containerID: container.id,
                                          kind: mount.readOnly ? .mountRO : .volumeRW, label: mount.destination))
                    }
                }
            }
        }

        var resources: [Resource] = []
        for name in netMap.keys.sorted() {
            resources.append(Resource(id: "net:\(name)", kind: .network, name: name, attachedContainerIDs: netMap[name]!))
        }
        for name in volMap.keys.sorted() {
            resources.append(Resource(id: "vol:\(name)", kind: .volume, name: name, attachedContainerIDs: volMap[name]!))
        }
        for key in mountMap.keys.sorted() {
            let info = mountMap[key]!
            resources.append(Resource(id: key, kind: info.rw ? .writableMount : .readOnlyMount, name: info.name,
                                      attachedContainerIDs: info.containers))
        }

        return TopologyGraph(workloads: workloads, resources: resources, edges: edges)
    }

    /// Produces a deterministic JSON diagnostic bundle suitable for handing off to an AI agent.
    public func agentContextJSON(for containerID: String?, recentLogs: String? = nil) -> String {
        var root: [String: Any] = ["schema": "harbor.context.v1"]
        if let containerID, let node = workloads.first(where: { $0.container.id == containerID }) {
            let neighbors = sharedNeighbors(of: containerID)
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

    /// Names of other containers sharing a non-default network, volume, or mount with `containerID`.
    private func sharedNeighbors(of containerID: String) -> [String] {
        var touchedResources: Set<String> = []
        for edge in edges where edge.containerID == containerID {
            if (edge.toID.hasPrefix("net:") && edge.toID != "net:default")
                || edge.toID.hasPrefix("vol:")
                || edge.toID.hasPrefix("mount:") {
                touchedResources.insert(edge.toID)
            }
        }
        var neighborIDs: Set<String> = []
        for edge in edges where edge.containerID != containerID && touchedResources.contains(edge.toID) {
            neighborIDs.insert(edge.containerID)
        }
        return workloads.filter { neighborIDs.contains($0.container.id) }.map(\.container.name)
    }

    private static func hasPositiveDuration(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return false }
        if let seconds = TimeInterval(s), seconds > 0 { return true }
        guard let suffix = s.last, ["s", "m", "h", "d"].contains(suffix),
              let value = TimeInterval(s.dropLast()), value > 0 else { return false }
        return true
    }

    private static func detectLease(for container: ContainerRow, markedAgentIDs: Set<String>,
                                    takenOverIDs: Set<String>, snapshots: [String: String]) -> Lease? {
        let labels = container.details?.labels ?? [:]
        let actor = labels["harbor.actor"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if actor == "human" && !markedAgentIDs.contains(container.id) { return nil }

        let explicitAgent = labels["harbor.agent"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicitSession = labels["harbor.session"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasTTL = hasPositiveDuration(labels["harbor.ttl"])

        let agentName: String
        if actor == "agent" || !explicitAgent.isEmpty || hasTTL {
            agentName = explicitAgent.isEmpty ? "agent" : explicitAgent
        } else if markedAgentIDs.contains(container.id) {
            agentName = "agent"
        } else {
            return nil
        }
        return Lease(
            agentName: agentName,
            session: explicitSession,
            takenOver: takenOverIDs.contains(container.id),
            snapshotReference: snapshots[container.id]
        )
    }
}
