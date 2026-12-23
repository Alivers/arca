import Foundation

/// How the menu bar panel lists containers, so that many of them still read at a glance: containers with an issue
/// first, compose stacks as one group each, plainly stopped containers folded away, single-line rows once the list
/// is long, and stacks folded by default once it is very long.
public struct MenuBarList: Equatable, Sendable {
    public struct Stack: Equatable, Sendable, Identifiable {
        public var name: String
        /// Issues first, then running, then stopped services, each by name.
        public var rows: [ContainerRow]
        public var hasIssue: Bool
        /// Listed ahead of the running containers: it has an issue, or had one a moment ago (`recent`).
        public var leads: Bool
        public var id: String { name }
    }

    public enum Group: Equatable, Sendable, Identifiable {
        case container(ContainerRow)
        case stack(Stack)

        public var id: String {
            switch self {
            case .container(let row): "container " + row.id
            case .stack(let stack): "stack " + stack.name
            }
        }
    }

    /// Issue containers, stacks with an issue, running containers, then the other stacks.
    public private(set) var groups: [Group] = []
    /// Containers that are simply stopped, including those of stacks with nothing running.
    public private(set) var stopped: [ContainerRow] = []
    /// The running builder, on one line under everything else. A stopped one isn't listed: the next build starts it. One
    /// with an issue is in `groups` like any container.
    public private(set) var builder: ContainerRow?
    /// Rows above the Stopped fold with every stack open, stack headers included.
    public private(set) var rowCount = 0

    /// More rows than this are drawn on one line each.
    public static let compactAbove = 8
    /// With more rows than this, stacks without an issue start folded.
    public static let foldAbove = 16

    public var isCompact: Bool { rowCount > Self.compactAbove }

    /// Whether a stack shows its services until the user folds or unfolds it.
    public func opensByDefault(_ stack: Stack) -> Bool { stack.leads || rowCount <= Self.foldAbove }

    /// `issues` are the ids of the containers that need attention. `recent` are those that did since the panel opened:
    /// they keep their place, so a row or its stack doesn't move away or fold right after a Restart fixed it.
    public init(containers: [ContainerRow], issues: Set<String>, recent: Set<String> = []) {
        let leading = issues.union(recent)
        func rank(_ row: ContainerRow) -> Int { leading.contains(row.id) ? 0 : (row.running ? 1 : 2) }
        func ordered(_ rows: [ContainerRow]) -> [ContainerRow] {
            rows.sorted { a, b in
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                return Self.precedes(Self.title(of: a, inStack: true), Self.title(of: b, inStack: true))
            }
        }
        var loose: [ContainerRow] = []
        var projects: [String: [ContainerRow]] = [:]
        for row in containers {
            if row.isBuilder, !leading.contains(row.id) {
                if row.running { builder = row }
            } else if let project = ComposeStacks.project(of: row.details?.labels) {
                projects[project, default: []].append(row)
            } else {
                loose.append(row)
            }
        }
        var stacks: [Stack] = []
        for (name, rows) in projects {
            // One container needs no group around it, and a stack with nothing up belongs under Stopped.
            if rows.count > 1, rows.contains(where: { rank($0) < 2 }) {
                stacks.append(Stack(name: name, rows: ordered(rows), hasIssue: rows.contains { issues.contains($0.id) },
                                    leads: rows.contains { rank($0) == 0 }))
            } else {
                loose += rows
            }
        }
        stacks.sort { Self.precedes($0.name, $1.name) }
        loose.sort { Self.precedes($0.name, $1.name) }
        groups = loose.filter { rank($0) == 0 }.map(Group.container)
            + stacks.filter(\.leads).map(Group.stack)
            + loose.filter { rank($0) == 1 }.map(Group.container)
            + stacks.filter { !$0.leads }.map(Group.stack)
        stopped = loose.filter { rank($0) == 2 }
        rowCount = groups.reduce(0) { count, group in
            switch group {
            case .container: count + 1
            case .stack(let stack): count + 1 + stack.rows.count
            }
        }
    }

    /// The name a row shows: inside its stack the service, because the stack's name is already above it.
    public static func title(of row: ContainerRow, inStack: Bool) -> String {
        guard inStack, let service = row.details?.labels[ComposeLabels.service], !service.isEmpty else { return row.name }
        return service
    }

    /// The panel's height limit on a screen with `visibleHeight` points between the menu bar and the Dock: most of a
    /// large screen, nearly all of a small one, and never past its end.
    public static func panelHeight(visibleHeight: Double) -> Double {
        max(320, min(visibleHeight - 16, max(640, visibleHeight * 0.8)))
    }

    private static func precedes(_ a: String, _ b: String) -> Bool {
        let order = a.localizedStandardCompare(b)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }
}
