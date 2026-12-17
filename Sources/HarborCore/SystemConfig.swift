import Foundation

/// `[container.dns]` in the user's `config.toml`: the DNS settings `container run`, `container build` and
/// `container builder start` use when no `--dns`, `--dns-search`, `--dns-option` or `--dns-domain` flag is given.
/// The engine reads the file when it starts, so a change applies after `container system stop` and `start`.
public struct ContainerDNSDefaults: Equatable, Sendable {
    public var domain = ""
    public var nameservers: [String] = []
    public var searchDomains: [String] = []
    public var options: [String] = []
    public init(domain: String = "", nameservers: [String] = [], searchDomains: [String] = [], options: [String] = []) {
        self.domain = domain; self.nameservers = nameservers; self.searchDomains = searchDomains; self.options = options
    }
    public var isEmpty: Bool { domain.isEmpty && nameservers.isEmpty && searchDomains.isEmpty && options.isEmpty }

    /// The file the CLI copies into the engine at start: `$XDG_CONFIG_HOME/container/config.toml`, or
    /// `~/.config/container/config.toml` without that variable.
    public static func configFile(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> URL {
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        return URL(fileURLWithPath: base).appendingPathComponent("container").appendingPathComponent("config.toml")
    }

    /// What the running engine uses, from `container system property list --format json` (`container.dns`).
    public static func inUse(properties json: String) -> ContainerDNSDefaults {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let dns = (root["container"] as? [String: Any])?["dns"] as? [String: Any] else { return ContainerDNSDefaults() }
        return ContainerDNSDefaults(domain: dns["domain"] as? String ?? "", nameservers: dns["nameservers"] as? [String] ?? [],
                                    searchDomains: dns["searchDomains"] as? [String] ?? [], options: dns["options"] as? [String] ?? [])
    }

    public var problem: String? {
        if !domain.isEmpty && !Self.isDomain(domain) { return "“\(domain)” is not a DNS domain." }
        if let bad = nameservers.first(where: { !Self.isAddress($0) }) { return "“\(bad)” is not an IP address." }
        if let bad = searchDomains.first(where: { !Self.isDomain($0) }) { return "“\(bad)” is not a DNS domain." }
        if let bad = options.first(where: { $0.range(of: #"^[A-Za-z0-9_.:-]+$"#, options: .regularExpression) == nil }) {
            return "“\(bad)” is not a resolver option such as ndots:2."
        }
        return nil
    }

    // MARK: config.toml

    /// The section as it stands in `toml`, or nil when the file has none. Throws when the section holds lines this
    /// editor does not write (multi-line arrays, other keys) or when `container.dns` is set some other way, so
    /// Harbor never rewrites what it cannot read back.
    public static func read(toml: String) throws -> ContainerDNSDefaults? {
        let lines = toml.components(separatedBy: "\n")
        try checkNoOtherSpelling(lines)
        guard let range = sectionRange(lines) else { return nil }
        var result = ContainerDNSDefaults()
        for line in lines[(range.lowerBound + 1)..<range.upperBound] {
            let text = stripComment(line).trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            let parts = text.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { throw unreadable }
            switch parts[0] {
            case "domain": result.domain = try string(parts[1])
            case "nameservers": result.nameservers = try array(parts[1])
            case "searchDomains": result.searchDomains = try array(parts[1])
            case "options": result.options = try array(parts[1])
            default: throw unreadable
            }
        }
        return result
    }

    /// `toml` with `[container.dns]` replaced by these values (appended when missing, removed when empty).
    /// Every other line stays as written.
    public func applied(to toml: String) throws -> String {
        if let problem { throw HarborError.message(problem) }
        var lines = toml.isEmpty ? [] : toml.components(separatedBy: "\n")
        try Self.checkNoOtherSpelling(lines)
        _ = try Self.read(toml: toml)
        let section = isEmpty ? [] : tomlLines
        if let range = Self.sectionRange(lines) {
            // Keep the blank lines that separated the section from the next one.
            var end = range.upperBound
            while end > range.lowerBound + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
            lines.replaceSubrange(range.lowerBound..<end, with: section)
            if section.isEmpty, range.lowerBound < lines.count, range.lowerBound > 0,
               lines[range.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty,
               lines[range.lowerBound - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                lines.remove(at: range.lowerBound)
            }
        } else if !section.isEmpty {
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            if !lines.isEmpty { lines.append("") }
            lines += section
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The section as Harbor writes it.
    public var tomlLines: [String] {
        var lines = ["[container.dns]"]
        if !domain.isEmpty { lines.append("domain = " + Self.quoted(domain)) }
        if !nameservers.isEmpty { lines.append("nameservers = " + Self.list(nameservers)) }
        if !searchDomains.isEmpty { lines.append("searchDomains = " + Self.list(searchDomains)) }
        if !options.isEmpty { lines.append("options = " + Self.list(options)) }
        return lines
    }

    private static var unreadable: HarborError { HarborError.message("The [container.dns] section of config.toml has lines Harbor cannot read back. Edit it in a text editor.") }

    /// The header's line and the index of the next table header (or the end).
    private static func sectionRange(_ lines: [String]) -> Range<Int>? {
        guard let start = lines.firstIndex(where: { isHeader($0, named: "container.dns") }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { stripComment($0).trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        return start..<end
    }
    /// `container.dns` set as dotted keys (`dns.domain = …` under `[container]`, `container.dns.… =` at the top)
    /// or inline (`dns = { … }`) can't sit beside a `[container.dns]` table, so Harbor leaves such files alone.
    private static func checkNoOtherSpelling(_ lines: [String]) throws {
        var table = ""
        for line in lines {
            let text = stripComment(line).trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("[") { table = text.filter { !$0.isWhitespace }; continue }
            let key = text.prefix { $0 != "=" }.filter { !$0.isWhitespace }
            if (table == "" && key.hasPrefix("container.dns")) || (table == "[container]" && (key == "dns" || key.hasPrefix("dns."))) {
                throw HarborError.message("config.toml sets container.dns without a [container.dns] table. Edit it in a text editor.")
            }
        }
    }
    private static func isHeader(_ line: String, named name: String) -> Bool {
        stripComment(line).filter { !$0.isWhitespace } == "[" + name + "]"
    }
    /// The line without a trailing `# comment` outside quotes.
    private static func stripComment(_ line: String) -> String {
        var quote: Character?, escaped = false, result = ""
        for c in line {
            if escaped { escaped = false; result.append(c); continue }
            if c == "\\" && quote == "\"" { escaped = true; result.append(c); continue }
            if let q = quote { if c == q { quote = nil } }
            else if c == "\"" || c == "'" { quote = c }
            else if c == "#" { break }
            result.append(c)
        }
        return result
    }
    private static func string(_ value: String) throws -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { throw unreadable }
        let body = String(value.dropFirst().dropLast())
        if first == "'" { return body }
        if body.contains("\\") { throw unreadable }
        return body
    }
    private static func array(_ value: String) throws -> [String] {
        guard value.hasPrefix("["), value.hasSuffix("]") else { throw unreadable }
        let body = value.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
        if body.isEmpty { return [] }
        return try body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map(string)
    }
    private static func quoted(_ value: String) -> String { "\"" + value + "\"" }
    private static func list(_ values: [String]) -> String { "[" + values.map(quoted).joined(separator: ", ") + "]" }

    static func isDomain(_ text: String) -> Bool {
        text.count <= 253 && text.range(of: #"^[A-Za-z0-9_]([A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?)*\.?$"#,
                                         options: .regularExpression) != nil
    }
    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isNumber) && (Int($0) ?? 256) <= 255 }) { return true }
        return text.contains(":") && text.range(of: #"^[0-9A-Fa-f:.]+$"#, options: .regularExpression) != nil
    }
}

/// `debug` in the `[build]` table of the user's `config.toml` (1.8.0): every builder starts with debug logging and
/// with pprof (port 10000) and BuildKit debug (port 10001) endpoints reachable at its address without authentication,
/// as `builder start --debug` and `build --debug` do. The engine reads the file when it starts.
public enum BuilderDebugDefault {
    public static let warning = "The builder's pprof (port 10000) and BuildKit debug (port 10001) endpoints are reachable at its address without authentication. A builder running with the other setting is recreated, which stops any build in progress."

    /// What the running engine uses, from `container system property list --format json` (`build.debug`).
    public static func inUse(properties json: String) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return false }
        return ((root["build"] as? [String: Any])?["debug"] as? Bool) ?? false
    }

    /// The `debug` key of `[build]`, or nil when the file does not set it. Throws when it is set some other way
    /// (`build.debug = …` at the top, `build = { … }`) or to something other than `true`/`false`.
    public static func read(toml: String) throws -> Bool? {
        let lines = toml.components(separatedBy: "\n")
        try checkNoOtherSpelling(lines)
        guard let index = debugLine(lines) else { return nil }
        switch value(lines[index]) {
        case "true": return true
        case "false": return false
        default: throw unreadable
        }
    }

    /// `toml` with `debug = true` under `[build]` (the table is appended when missing), or without the key when off.
    /// Every other line stays as written.
    public static func applied(_ debug: Bool, to toml: String) throws -> String {
        var lines = toml.isEmpty ? [] : toml.components(separatedBy: "\n")
        _ = try read(toml: toml)
        if let index = debugLine(lines) {
            if debug { lines[index] = "debug = true" } else { lines.remove(at: index) }
        } else if debug {
            if let header = lines.firstIndex(where: { isBuildHeader($0) }) {
                lines.insert("debug = true", at: header + 1)
            } else {
                while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
                if !lines.isEmpty { lines.append("") }
                lines += ["[build]", "debug = true", ""]
            }
        }
        return lines.joined(separator: "\n")
    }

    private static var unreadable: HarborError {
        HarborError.message("config.toml sets build.debug in a way Harbor cannot read back. Edit it in a text editor.")
    }
    private static func stripped(_ line: String) -> String {
        // Values here are bare booleans, so a `#` always starts a comment.
        String(line.prefix { $0 != "#" }).trimmingCharacters(in: .whitespaces)
    }
    private static func key(_ line: String) -> String { stripped(line).prefix { $0 != "=" }.filter { !$0.isWhitespace } }
    private static func value(_ line: String) -> String {
        let text = stripped(line)
        guard let equals = text.firstIndex(of: "=") else { return "" }
        return text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    }
    private static func isBuildHeader(_ line: String) -> Bool { stripped(line).filter { !$0.isWhitespace } == "[build]" }
    /// The `debug = …` line inside `[build]`.
    private static func debugLine(_ lines: [String]) -> Int? {
        guard let header = lines.firstIndex(where: { isBuildHeader($0) }) else { return nil }
        let end = lines[(header + 1)...].firstIndex { stripped($0).hasPrefix("[") } ?? lines.count
        return lines[(header + 1)..<end].firstIndex { key($0) == "debug" }
    }
    private static func checkNoOtherSpelling(_ lines: [String]) throws {
        var table = ""
        for line in lines {
            let text = stripped(line)
            if text.hasPrefix("[") { table = text.filter { !$0.isWhitespace }; continue }
            let name = key(line)
            if table == "" && (name == "build" || name.hasPrefix("build.")) { throw unreadable }
            // A quoted `"debug"` key is the same key; adding `debug = true` beside it would duplicate it.
            if table == "[build]" && (name == "\"debug\"" || name == "'debug'") { throw unreadable }
        }
    }
}
