import Foundation

/// Plain-text find for read-only panes such as Inspect JSON.
public enum TextSearch {
    /// Most matches reported; a one-letter query in a large document stops here.
    public static let defaultLimit = 5_000

    /// The last line with something on it, read from the end so a long job output isn't split whole.
    public static func lastLine(of text: String) -> String? {
        var end = text.endIndex
        while end > text.startIndex {
            let head = text[..<end]
            let start = head.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
            let line = text[start..<end]
            if !line.allSatisfy(\.isWhitespace) { return String(line) }
            guard start > text.startIndex else { return nil }
            end = text.index(before: start)
        }
        return nil
    }

    /// How well a resource's name answers a `⌘K` query, lower first: the exact name, a name starting with it, a name
    /// containing it, then resources only another field found.
    public static func nameRank(_ name: String, query: String) -> Int {
        let name = name.lowercased(), query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name == query { return 0 }
        if name.hasPrefix(query) { return 1 }
        return name.contains(query) ? 2 : 3
    }

    /// UTF-16 ranges (as `NSString` and `NSTextView` count) of every case-insensitive match of `query`, in order and
    /// without overlaps. Leading and trailing whitespace in the query is ignored; an empty query matches nothing.
    public static func ranges(of query: String, in text: String, limit: Int = defaultLimit) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, !text.isEmpty, limit > 0 else { return [] }
        let haystack = text as NSString
        var found: [NSRange] = []
        var start = 0
        while start < haystack.length, found.count < limit {
            let match = haystack.range(of: needle, options: [.caseInsensitive], range: NSRange(location: start, length: haystack.length - start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            found.append(match)
            start = NSMaxRange(match)
        }
        return found
    }

    /// The lines of `text` that contain `query` (case-insensitive, surrounding whitespace ignored), each with its line
    /// break; all of `text` for an empty query. Jumps from match to match, so filtering a long log stays fast.
    public static func lines(containing query: String, in text: String) -> String {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return text }
        let haystack = text as NSString
        var kept = ""
        var start = 0
        while start < haystack.length {
            let match = haystack.range(of: needle, options: [.caseInsensitive], range: NSRange(location: start, length: haystack.length - start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            let line = haystack.lineRange(for: match)
            kept += haystack.substring(with: line)
            start = NSMaxRange(line)
        }
        return kept
    }

    /// The match index after stepping `by` from `current` (wrapping both ways), or nil without matches.
    public static func step(_ current: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current, current >= 0, current < count else { return delta < 0 ? count - 1 : 0 }
        return ((current + delta) % count + count) % count
    }
}

/// Where a position in JSON text sits, written as a jq path.
public enum JSONPath {
    /// The jq path (`.[0].config.labels["com.example.role"]`) of the key or value at `utf16Offset` in JSON text,
    /// `.` at the top level, or nil when the text does not start like a JSON object or array. Only scans the text;
    /// it does not need the whole document to be valid, so it also works on truncated output.
    public static func at(utf16Offset: Int, in text: String) -> String? {
        let units = Array(text.utf16)
        guard let first = units.firstIndex(where: { !isSpace($0) }),
              units[first] == brace || units[first] == bracket else { return nil }

        var frames: [Frame] = []
        var inString = false, escaped = false, stringIsKey = false
        var keyUnits: [UInt16] = []
        let stop = min(max(utf16Offset, 0), units.count)
        var index = 0

        while index < units.count {
            // Past the offset, only finish the key being read so a match inside a key names that key.
            if index >= stop && !(inString && stringIsKey) && !(index == stop && startsKey(units[index], frames.last)) { break }
            let unit = units[index]
            index += 1
            if inString {
                if escaped {
                    escaped = false
                    if stringIsKey { keyUnits.append(unescaped(unit)) }
                } else if unit == backslash {
                    escaped = true
                } else if unit == quote {
                    inString = false
                    if stringIsKey, case .object? = frames.last {
                        frames[frames.count - 1] = .object(key: String(decoding: keyUnits, as: UTF16.self), awaitingKey: false)
                    }
                } else if stringIsKey {
                    keyUnits.append(unit)
                }
                continue
            }
            switch unit {
            case quote:
                inString = true
                if case .object(_, true)? = frames.last { stringIsKey = true; keyUnits = [] } else { stringIsKey = false }
            case brace:
                frames.append(.object(key: nil, awaitingKey: true))
            case bracket:
                frames.append(.array(index: 0))
            case closeBrace, closeBracket:
                if !frames.isEmpty { frames.removeLast() }
            case comma:
                switch frames.last {
                case .array(let i): frames[frames.count - 1] = .array(index: i + 1)
                case .object: frames[frames.count - 1] = .object(key: nil, awaitingKey: true)
                case nil: break
                }
            default:
                break
            }
        }

        var path = ""
        for frame in frames {
            switch frame {
            case .array(let i):
                path += path.isEmpty ? ".[\(i)]" : "[\(i)]"
            case .object(let key?, _):
                if isIdentifier(key) {
                    path += "." + key
                } else {
                    let escapedKey = key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    path += path.isEmpty ? ".[\"\(escapedKey)\"]" : "[\"\(escapedKey)\"]"
                }
            case .object(nil, _):
                break
            }
        }
        return path.isEmpty ? "." : path
    }

    private enum Frame { case object(key: String?, awaitingKey: Bool), array(index: Int) }

    private static let quote = UInt16(UInt8(ascii: "\"")), backslash = UInt16(UInt8(ascii: "\\"))
    private static let brace = UInt16(UInt8(ascii: "{")), closeBrace = UInt16(UInt8(ascii: "}"))
    private static let bracket = UInt16(UInt8(ascii: "[")), closeBracket = UInt16(UInt8(ascii: "]"))
    private static let comma = UInt16(UInt8(ascii: ","))

    private static func startsKey(_ unit: UInt16, _ frame: Frame?) -> Bool {
        guard unit == quote, case .object(_, true)? = frame else { return false }
        return true
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x0A || unit == 0x0D || unit == 0x09 }

    private static func unescaped(_ unit: UInt16) -> UInt16 {
        switch unit {
        case UInt16(UInt8(ascii: "n")): return 0x0A
        case UInt16(UInt8(ascii: "t")): return 0x09
        case UInt16(UInt8(ascii: "r")): return 0x0D
        default: return unit
        }
    }

    private static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return false }
        return key.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) }
    }
}
