import Foundation

// `docker ps`, `docker images` and `docker port` for Arca's Terminal `docker`: read from `container`'s JSON lists
// and printed in docker's layout, so scripts and habits that read docker's output keep working.

/// One `-f KEY=VALUE` filter.
public struct DockerFilter: Equatable, Sendable {
    public var key: String
    public var value: String
    static func parse(_ text: String, keys: [String], command: String) throws -> DockerFilter {
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
            throw ArcaError.message("A docker \(command) filter is written KEY=VALUE, like \(keys[0])=….")
        }
        let key = String(text[..<equals]).lowercased()
        guard keys.contains(key) else {
            throw ArcaError.message("docker \(command) can filter by \(keys.joined(separator: ", ")) here, not \(key).")
        }
        return DockerFilter(key: key, value: String(text[text.index(after: equals)...]))
    }
}

/// A docker `--format`: `table` (the default), `json` (one object per line) or a Go template such as
/// `table {{.Names}}\t{{.Status}}`. Templates support `{{.Field}}`, `{{json .}}`, `{{json .Field}}` and
/// `{{.Label "key"}}`; `if`, `range`, `printf` and the like aren't available.
public struct DockerFormat: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        case text(String)
        case field(String)
        case jsonField(String)
        case jsonRecord
        case label(String)
    }
    public var table: Bool
    public var json: Bool
    public var parts: [Part]

    public static func parse(_ text: String?, defaultTable: String, fields: [String], command: String) throws -> DockerFormat {
        let text = text ?? "table"
        if text == "json" { return DockerFormat(table: false, json: true, parts: []) }
        var template = text
        var table = false
        if template == "table" { template = defaultTable }
        if template.hasPrefix("table ") || template == "table" {
            table = true
            template = String(template.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if template.isEmpty { template = String(defaultTable.dropFirst(6)) }
        }
        // docker reads a typed \t or \n as a tab or newline.
        template = template.replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\n", with: "\n")
        var parts: [Part] = []
        var rest = template[...]
        while let open = rest.range(of: "{{") {
            if open.lowerBound > rest.startIndex { parts.append(.text(String(rest[..<open.lowerBound]))) }
            guard let close = rest[open.upperBound...].range(of: "}}") else {
                throw ArcaError.message("--format has an unclosed {{.")
            }
            var action = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if action.hasPrefix("-") { action = action.dropFirst().trimmingCharacters(in: .whitespaces) }
            if action.hasSuffix("-") { action = action.dropLast().trimmingCharacters(in: .whitespaces) }
            parts.append(try part(action, fields: fields, command: command))
            rest = rest[close.upperBound...]
        }
        if !rest.isEmpty { parts.append(.text(String(rest))) }
        return DockerFormat(table: table, json: false, parts: parts)
    }

    static func part(_ action: String, fields: [String], command: String) throws -> Part {
        func field(_ name: String) throws -> String {
            guard name.hasPrefix("."), fields.contains(String(name.dropFirst())) else {
                throw ArcaError.message("\(name) isn't a field of docker \(command); the fields are \(fields.map { "." + $0 }.joined(separator: ", ")).")
            }
            return String(name.dropFirst())
        }
        let words = action.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        switch words.count {
        case 1 where action.hasPrefix("."): return .field(try field(action))
        case 2 where words[0] == "json": return words[1] == "." ? .jsonRecord : .jsonField(try field(words[1]))
        case 2 where words[0] == ".Label" || words[0] == ".Labels.Label":
            return .label(words[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        default:
            throw ArcaError.message("--format supports {{.Field}}, {{json .}} and {{.Label \"key\"}} here, not {{\(action)}}; --format json with jq does the rest.")
        }
    }

    /// One header cell for `table` templates, as docker names the columns.
    func header(_ headers: [String: String]) -> String {
        parts.map { part in
            switch part {
            case .text(let text): return text
            case .field(let name), .jsonField(let name): return headers[name] ?? name.uppercased()
            case .jsonRecord: return ""
            case .label(let key): return key.uppercased()
            }
        }.joined()
    }

    public func render(_ records: [DockerRecord], headers: [String: String]) -> String {
        if json { return records.map { DockerRecord.jsonText($0.values) }.joined(separator: "\n") }
        let lines = records.map { record in
            parts.map { part -> String in
                switch part {
                case .text(let text): return text
                case .field(let name): return record.values[name] ?? ""
                case .jsonField(let name): return DockerRecord.jsonText(record.values[name] ?? "")
                case .jsonRecord: return DockerRecord.jsonText(record.values)
                case .label(let key): return record.labels[key] ?? ""
                }
            }.joined()
        }
        return table ? DockerFormat.tabulate([header(headers)] + lines) : lines.joined(separator: "\n")
    }

    /// Go's `text/tabwriter` as docker sets it up (minimum width 10, padding 3): every tab-ended cell is padded to
    /// its column's widest cell; the last cell of a line isn't.
    public static func tabulate(_ lines: [String]) -> String {
        let rows = lines.flatMap { $0.components(separatedBy: "\n") }.map { $0.components(separatedBy: "\t") }
        var widths: [Int] = []
        for row in rows {
            for (index, cell) in row.dropLast().enumerated() {
                if widths.count <= index { widths.append(10) }
                widths[index] = max(widths[index], cell.count + 3)
            }
        }
        return rows.map { row in
            row.enumerated().map { index, cell in
                index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
            }.joined()
        }.joined(separator: "\n")
    }
}

/// One row of `docker ps` or `docker images`: docker's field names and their text.
public struct DockerRecord: Equatable, Sendable {
    public var values: [String: String]
    public var labels: [String: String] = [:]

    static func jsonText(_ value: Any) -> String {
        if let text = value as? String {
            let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
            return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
        }
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Docker's way of writing times.
public enum DockerTime {
    /// go-units `HumanDuration`: "Less than a second", "About a minute", "3 hours", "2 weeks", …
    public static func human(_ interval: TimeInterval) -> String {
        let seconds = Int(interval)
        if seconds < 1 { return "Less than a second" }
        if seconds == 1 { return "1 second" }
        if seconds < 60 { return "\(seconds) seconds" }
        let minutes = Int(interval / 60)
        if minutes == 1 { return "About a minute" }
        if minutes < 60 { return "\(minutes) minutes" }
        let hours = Int(interval / 3600 + 0.5)
        if hours == 1 { return "About an hour" }
        if hours < 48 { return "\(hours) hours" }
        if hours < 24 * 7 * 2 { return "\(hours / 24) days" }
        if hours < 24 * 30 * 2 { return "\(hours / 24 / 7) weeks" }
        if hours < 24 * 365 * 2 { return "\(hours / 24 / 30) months" }
        return "\(hours / 24 / 365) years"
    }

    /// Go's `2006-01-02 15:04:05 -0700 MST`.
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let abbreviation = timeZone.abbreviation(for: date) ?? ""
        return formatter.string(from: date) + (abbreviation.isEmpty ? "" : " " + abbreviation)
    }

    /// go-units `HumanSizeWithPrecision(size, 3)`: decimal units, three significant digits ("187MB", "7.8MB").
    public static func size(_ bytes: Int64) -> String {
        var value = Double(bytes)
        var unit = 0
        let units = ["B", "kB", "MB", "GB", "TB", "PB"]
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        return String(format: "%.3g", value) + units[unit]
    }
}

/// A shell-style pattern, as docker's `reference=` filter matches it: `*` and `?` don't cross a `/`.
func dockerGlob(_ pattern: String, _ text: String) -> Bool {
    let p = Array(pattern), t = Array(text)
    func match(_ i: Int, _ j: Int) -> Bool {
        if i == p.count { return j == t.count }
        switch p[i] {
        case "*":
            var k = j
            while true {
                if match(i + 1, k) { return true }
                guard k < t.count, t[k] != "/" else { return false }
                k += 1
            }
        case "?": return j < t.count && t[j] != "/" && match(i + 1, j + 1)
        default: return j < t.count && t[j] == p[i] && match(i + 1, j + 1)
        }
    }
    return match(0, 0)
}

// MARK: - docker ps

public struct DockerPS: Equatable, Sendable {
    public var all = false
    public var quiet = false
    /// `-n N` / `-l`: only the newest N containers (of every state).
    public var last: Int?
    public var noTrunc = false
    public var format: DockerFormat
    public var filters: [DockerFilter] = []
    public var notes: [String] = []

    public static let fields = ["ID", "Image", "Command", "CreatedAt", "RunningFor", "Ports", "State", "Status", "Size",
                                "Names", "Labels", "Mounts", "Networks", "LocalVolumes", "Platform"]
    static let headers = ["ID": "CONTAINER ID", "Image": "IMAGE", "Command": "COMMAND", "CreatedAt": "CREATED AT",
                          "RunningFor": "CREATED", "Ports": "PORTS", "State": "STATE", "Status": "STATUS", "Size": "SIZE",
                          "Names": "NAMES", "Labels": "LABELS", "Mounts": "MOUNTS", "Networks": "NETWORKS",
                          "LocalVolumes": "LOCAL VOLUMES", "Platform": "PLATFORM"]
    static let defaultTable = "table {{.ID}}\t{{.Image}}\t{{.Command}}\t{{.RunningFor}}\t{{.Status}}\t{{.Ports}}\t{{.Names}}"
    static let filterKeys = ["name", "id", "label", "status", "ancestor", "network"]

    public static let usage = """
        Usage: docker ps [-a] [-q] [-n N|-l] [--no-trunc] [-f KEY=VALUE] [--format table|json|TEMPLATE]
        Lists Apple Container's containers in docker's layout. A container's ID is its name.
          -f name=…, id=…, label=KEY[=VALUE], status=running|exited|created, ancestor=IMAGE, network=NAME
        """

    public static func parse(_ arguments: [String]) throws -> DockerPS {
        var ps = DockerPS(format: try DockerFormat.parse(nil, defaultTable: defaultTable, fields: fields, command: "ps"))
        var formatText: String?
        var args = arguments.flatMap { DockerCommand.expandShort($0, ["a", "q", "l", "s"]) }[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-a", "--all": ps.all = true
            case "-q", "--quiet": ps.quiet = true
            case "-l", "--latest": ps.last = 1
            case "-n", "--last":
                let text = try DockerCommand.value(flag, inline, &args)
                guard let count = Int(text) else { throw ArcaError.message("-n takes a number of containers.") }
                ps.last = count < 0 ? nil : count
            case _ where token.hasPrefix("-n") && Int(token.dropFirst(2)) != nil: ps.last = Int(token.dropFirst(2))
            case "--no-trunc": ps.noTrunc = true
            case "-s", "--size": ps.notes.append("-s is left out: Apple Container doesn't list a container's size here (arca prune -n and Arca's Disk panel show sizes).")
            case "--format": formatText = try DockerCommand.value(flag, inline, &args)
            case "-f", "--filter": ps.filters.append(try DockerFilter.parse(try DockerCommand.value(flag, inline, &args), keys: filterKeys, command: "ps"))
            case "-h", "--help": throw DockerHelp(text: usage)
            default: throw ArcaError.message("docker ps doesn't know \(token) here.")
            }
        }
        ps.format = try DockerFormat.parse(formatText, defaultTable: defaultTable, fields: fields, command: "ps")
        return ps
    }

    /// Docker's state words: a stopped container that never ran is `created`, one that ran is `exited`.
    public static func state(_ row: ContainerRow) -> String {
        switch row.state.lowercased() {
        case "running": return "running"
        case "stopped": return row.details?.started == nil ? "created" : "exited"
        case "stopping": return "running"
        case let other: return other
        }
    }

    public static func status(_ row: ContainerRow, now: Date) -> String {
        switch state(row) {
        case "running":
            let since = row.details?.started ?? row.details?.created
            return since.map { "Up " + DockerTime.human(now.timeIntervalSince($0)) } ?? "Up"
        case "exited": return "Exited"   // Apple Container keeps neither the exit code nor the stop time
        case "created": return "Created"
        case let other: return other.prefix(1).uppercased() + other.dropFirst()
        }
    }

    /// `0.0.0.0:8080->80/tcp`, as docker writes a published port (`0.0.0.0:8000-8002->9000-9002/tcp` for a range).
    public static func port(_ mapping: PortMapping) -> String {
        "\(hostAddress(mapping.hostAddress)):\(PortMapping.range(mapping.hostPort, mapping.count))->"
            + "\(PortMapping.range(mapping.containerPort, mapping.count))/\(mapping.transport)"
    }
    static func hostAddress(_ address: String) -> String {
        if address.isEmpty { return "0.0.0.0" }
        return address.contains(":") && !address.hasPrefix("[") ? "[\(address)]" : address
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public func record(_ row: ContainerRow, now: Date, timeZone: TimeZone = .current) -> DockerRecord {
        let details = row.details
        var command = (details?.command ?? []).joined(separator: " ")
        if !noTrunc && command.count > 20 { command = String(command.prefix(19)) + "…" }
        let labels = details?.labels ?? [:]
        let mounts = details?.mounts ?? []
        let values: [String: String] = [
            "ID": row.id,
            "Image": row.image,
            "Command": Self.quoted(command),
            "CreatedAt": details?.created.map { DockerTime.stamp($0, timeZone: timeZone) } ?? "",
            "RunningFor": details?.created.map { DockerTime.human(now.timeIntervalSince($0)) + " ago" } ?? "",
            "Ports": row.portMappings.map(Self.port).joined(separator: ", "),
            "State": Self.state(row),
            "Status": Self.status(row, now: now),
            "Size": "N/A",
            "Names": row.name,
            "Labels": labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","),
            "Mounts": mounts.map { $0.source.isEmpty ? $0.destination : $0.source }.joined(separator: ","),
            "Networks": (details?.networks ?? []).map(\.name).joined(separator: ","),
            "LocalVolumes": String(mounts.filter { $0.kind == "volume" }.count),
            "Platform": details?.platform ?? "",
        ]
        return DockerRecord(values: values, labels: labels)
    }

    /// The containers docker would list, newest first.
    public func select(_ rows: [ContainerRow]) -> [ContainerRow] {
        let byStatus = filters.contains { $0.key == "status" }
        var chosen = rows.filter { all || last != nil || byStatus || $0.running }
        for key in Set(filters.map(\.key)) {
            let values = filters.filter { $0.key == key }.map(\.value)
            chosen = chosen.filter { row in
                // Different keys must all match; several values of one key match any (labels: all).
                key == "label" ? values.allSatisfy { Self.matches(key, $0, row) } : values.contains { Self.matches(key, $0, row) }
            }
        }
        chosen.sort { a, b in
            let (x, y) = (a.details?.created ?? .distantPast, b.details?.created ?? .distantPast)
            return x != y ? x > y : a.id < b.id
        }
        if let last { chosen = Array(chosen.prefix(last)) }
        return chosen
    }

    static func matches(_ key: String, _ value: String, _ row: ContainerRow) -> Bool {
        switch key {
        case "name": return row.name.contains(value)
        case "id": return row.id.hasPrefix(value)
        case "status": return state(row) == value.lowercased()
        case "network": return (row.details?.networks ?? []).contains { $0.name == value }
        case "label":
            guard let filter = try? ContainerLabelFilter(value) else { return false }
            return filter.matches(row.details?.labels ?? [:])
        case "ancestor":
            if ImageReference.sameImage(row.image, value) { return true }
            // A name without a tag matches every tag of it, as docker's ancestor= does.
            let wanted = ImageReference.canonical(value)
            return !value.contains(":") && !value.contains("@")
                && ImageReference.split(ImageReference.canonical(row.image)).repository == ImageReference.split(wanted).repository
        default: return false
        }
    }

    public func render(_ rows: [ContainerRow], now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let chosen = select(rows)
        if quiet { return chosen.map(\.id).joined(separator: "\n") }
        return format.render(chosen.map { record($0, now: now, timeZone: timeZone) }, headers: Self.headers)
    }
}

/// Thrown by a parser for `--help`: the text to print instead of running anything.
public struct DockerHelp: Error, Equatable {
    public var text: String
}

// MARK: - docker images

public struct DockerImages: Equatable, Sendable {
    public var quiet = false
    public var digests = false
    public var noTrunc = false
    public var format: DockerFormat
    public var filters: [DockerFilter] = []
    /// `docker images REPOSITORY[:TAG]`.
    public var reference: String?

    public static let fields = ["Repository", "Tag", "ID", "Digest", "CreatedSince", "CreatedAt", "Size", "Containers",
                                "VirtualSize", "SharedSize", "UniqueSize", "Platforms"]
    static let headers = ["Repository": "REPOSITORY", "Tag": "TAG", "ID": "IMAGE ID", "Digest": "DIGEST",
                          "CreatedSince": "CREATED", "CreatedAt": "CREATED AT", "Size": "SIZE", "Containers": "CONTAINERS",
                          "VirtualSize": "SIZE", "SharedSize": "SHARED SIZE", "UniqueSize": "UNIQUE SIZE", "Platforms": "PLATFORMS"]
    static let defaultTable = "table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.CreatedSince}}\t{{.Size}}"
    static let digestTable = "table {{.Repository}}\t{{.Tag}}\t{{.Digest}}\t{{.ID}}\t{{.CreatedSince}}\t{{.Size}}"
    static let filterKeys = ["dangling", "reference"]

    public static let usage = """
        Usage: docker images [-q] [--digests] [--no-trunc] [-f dangling=true|false] [-f reference=PATTERN] [--format …] [REPOSITORY[:TAG]]
        Lists Apple Container's images in docker's layout. -q prints image names (container image commands take names).
        """

    public static func parse(_ arguments: [String]) throws -> DockerImages {
        var images = DockerImages(format: try DockerFormat.parse(nil, defaultTable: defaultTable, fields: fields, command: "images"))
        var formatText: String?
        var args = arguments.flatMap { DockerCommand.expandShort($0, ["a", "q"]) }[...]
        while let token = args.popFirst() {
            let (flag, inline) = RunFlags.split(token)
            switch flag {
            case "-a", "--all": break   // Apple Container has no intermediate images to hide
            case "-q", "--quiet": images.quiet = true
            case "--digests": images.digests = true
            case "--no-trunc": images.noTrunc = true
            case "--format": formatText = try DockerCommand.value(flag, inline, &args)
            case "-f", "--filter":
                let filter = try DockerFilter.parse(try DockerCommand.value(flag, inline, &args), keys: filterKeys, command: "images")
                if filter.key == "dangling" && !["true", "false", "1", "0"].contains(filter.value.lowercased()) {
                    throw ArcaError.message("dangling= takes true or false.")
                }
                images.filters.append(filter)
            case "-h", "--help": throw DockerHelp(text: usage)
            default:
                guard !token.hasPrefix("-"), images.reference == nil else { throw ArcaError.message("docker images doesn't know \(token) here.") }
                images.reference = token
            }
        }
        images.format = try DockerFormat.parse(formatText, defaultTable: images.digests ? digestTable : defaultTable,
                                              fields: fields, command: "images")
        return images
    }

    /// How docker writes a Docker Hub name: `nginx`, `grafana/grafana`; other registries stay as they are.
    public static func familiar(_ repository: String) -> String {
        for prefix in ["docker.io/library/", "index.docker.io/library/", "docker.io/", "index.docker.io/"] where repository.hasPrefix(prefix) {
            return String(repository.dropFirst(prefix.count))
        }
        return repository
    }

    static func parts(_ row: ImageRow) -> (repository: String, tag: String) {
        if row.reference.hasPrefix("sha256:") { return ("<none>", "<none>") }
        let (repository, tag) = ImageReference.split(row.reference)
        return (familiar(repository), tag)
    }

    public func select(_ rows: [ImageRow]) -> [ImageRow] {
        var chosen = rows
        for filter in filters {
            switch filter.key {
            case "dangling":
                let wanted = ["true", "1"].contains(filter.value.lowercased())
                chosen = chosen.filter { $0.isDangling == wanted }
            default:
                chosen = chosen.filter { Self.matches(reference: filter.value, $0) }
            }
        }
        if let reference { chosen = chosen.filter { Self.matches(reference: reference, $0) } }
        return chosen.sorted { a, b in
            let (x, y) = (a.created ?? .distantPast, b.created ?? .distantPast)
            return x != y ? x > y : a.reference < b.reference
        }
    }

    /// docker's reference filter: the pattern matches the repository, or repository:tag.
    static func matches(reference pattern: String, _ row: ImageRow) -> Bool {
        let (repository, tag) = parts(row)
        guard repository != "<none>" else { return false }   // an untagged image has no name to match
        let pattern = familiar(pattern)
        return dockerGlob(pattern, repository) || dockerGlob(pattern, repository + ":" + tag)
    }

    public func record(_ row: ImageRow, containers: [ContainerRow], now: Date, timeZone: TimeZone = .current) -> DockerRecord {
        let (repository, tag) = Self.parts(row)
        let hex = row.digest.hasPrefix("sha256:") ? String(row.digest.dropFirst(7)) : row.digest
        let size = row.sizeBytes.map(DockerTime.size) ?? "N/A"
        let users = containers.filter { ImageReference.sameImage($0.image, row.reference) }.count
        let values: [String: String] = [
            "Repository": repository,
            "Tag": tag,
            "ID": noTrunc ? row.digest : String(hex.prefix(12)),
            "Digest": row.digest.isEmpty ? "<none>" : row.digest,
            "CreatedSince": row.created.map { DockerTime.human(now.timeIntervalSince($0)) + " ago" } ?? "N/A",
            "CreatedAt": row.created.map { DockerTime.stamp($0, timeZone: timeZone) } ?? "",
            "Size": size,
            "VirtualSize": size,
            "SharedSize": "N/A",
            "UniqueSize": "N/A",
            "Containers": String(users),
            "Platforms": row.variants.map(\.platform).joined(separator: ","),
        ]
        return DockerRecord(values: values)
    }

    public func render(_ rows: [ImageRow], containers: [ContainerRow], now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let chosen = select(rows)
        if quiet {
            var seen = Set<String>()
            return chosen.map { row -> String in
                let (repository, tag) = Self.parts(row)
                return repository == "<none>" ? row.reference : repository + ":" + tag
            }.filter { seen.insert($0).inserted }.joined(separator: "\n")
        }
        return format.render(chosen.map { record($0, containers: containers, now: now, timeZone: timeZone) }, headers: Self.headers)
    }
}

// MARK: - docker port

public enum DockerPort {
    /// `docker port CONTAINER [PRIVATE_PORT[/PROTO]]`: `80/tcp -> 0.0.0.0:8080` per published port, or only the
    /// host side of one private port.
    /// A range (`-p 8000-8002:9000-9002`) is listed port by port, as docker does.
    public static func render(_ row: ContainerRow, privatePort: String?) throws -> String {
        let ports = row.portMappings.flatMap { mapping in
            (0..<mapping.count).map { offset in
                (container: mapping.containerPort + offset, transport: mapping.transport,
                 host: "\(DockerPS.hostAddress(mapping.hostAddress)):\(mapping.hostPort + offset)")
            }
        }
        guard let privatePort else {
            return ports.map { "\($0.container)/\($0.transport) -> \($0.host)" }.joined(separator: "\n")
        }
        let pieces = privatePort.split(separator: "/", maxSplits: 1).map(String.init)
        guard let port = pieces.first.flatMap({ Int($0) }) else { throw ArcaError.message("\(privatePort) isn't a port such as 80 or 80/tcp.") }
        let proto = pieces.count > 1 ? pieces[1].lowercased() : "tcp"
        let found = ports.filter { $0.container == port && $0.transport == proto }
        guard !found.isEmpty else { throw ArcaError.message("No public port '\(port)/\(proto)' published for \(row.name)") }
        return found.map(\.host).joined(separator: "\n")
    }
}
