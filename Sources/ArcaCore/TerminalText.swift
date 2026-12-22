import Foundation

/// Program output made for a terminal, turned into the plain text Arca's log and output views show.
public enum TerminalText {
    /// `text` as a terminal would leave it on screen, without colours: escape sequences (colours, cursor moves, titles)
    /// and other control characters are removed, CRLF becomes a line feed, and a line redrawn after a lone carriage
    /// return (a progress bar) keeps only its last version. Text without control characters is returned as it is.
    public static func clean(_ text: String) -> String {
        var text = text
        return text.withUTF8 { bytes -> String? in
            guard bytes.contains(where: isControl) else { return nil }
            return String(decoding: cleaned(bytes).bytes, as: UTF8.self)
        } ?? text
    }

    /// One piece of streamed output, cleaned on its own (off the main thread) and ready to be joined to what came before.
    public struct Chunk: Equatable, Sendable {
        public let text: String
        /// The piece writes over, or erases, the line it starts on.
        let rewritesLine: Bool
        /// The piece ends in a lone carriage return, so the next one may rewrite its last line.
        let leavesLineOpen: Bool

        public init(_ raw: String) {
            var raw = raw
            (text, rewritesLine, leavesLineOpen) = raw.withUTF8 { bytes in
                guard bytes.contains(where: TerminalText.isControl) else {
                    return (String(decoding: bytes, as: UTF8.self), bytes.first.map { $0 != TerminalText.lineFeed } ?? false, false)
                }
                let result = TerminalText.cleaned(bytes)
                return (String(decoding: result.bytes, as: UTF8.self), result.rewritesLine, bytes.last == TerminalText.carriageReturn)
            }
        }
    }

    /// `text` followed by `chunk`. When the previous chunk left its last line open (`lineOpen`), the new one takes that
    /// line's place, so a progress bar stays one line however its output was cut into chunks.
    public static func joined(_ text: String, _ chunk: Chunk, lineOpen: inout Bool) -> String {
        var kept = text[...]
        if lineOpen, kept.utf8.last == lineFeed {
            kept.removeLast()
            if chunk.rewritesLine { kept = kept.utf8.lastIndex(of: lineFeed).map { kept[...$0] } ?? "" }
        }
        lineOpen = chunk.leavesLineOpen
        return kept + chunk.text
    }

    /// The end of `text`, at most `limit` UTF-8 bytes and cut at a line start, under a line saying that earlier lines are
    /// gone. Text within `limit` is returned as it is. Pass a smaller `keep` than `limit` so growing text isn't cut again
    /// with every new line.
    public static func tail(_ text: String, limit: Int, keep: Int) -> String {
        var text = text
        guard text.utf8.count > limit else { return text }
        return text.withUTF8 { bytes in
            let start = max(0, bytes.count - max(0, min(keep, limit)))
            let lineStart = bytes[start...].firstIndex(of: lineFeed).map { $0 + 1 } ?? start
            return droppedNote + String(decoding: bytes[lineStart...], as: UTF8.self)
        }
    }

    public static let droppedNote = "[Earlier lines dropped]\n"

    private static let lineFeed: UInt8 = 0x0A, carriageReturn: UInt8 = 0x0D, tab: UInt8 = 0x09
    private static let escape: UInt8 = 0x1B, bell: UInt8 = 0x07, backspace: UInt8 = 0x08

    private static func isControl(_ byte: UInt8) -> Bool {
        (byte < 0x20 && byte != lineFeed && byte != tab) || byte == 0x7F
    }

    private static func cleaned(_ bytes: UnsafeBufferPointer<UInt8>) -> (bytes: [UInt8], rewritesLine: Bool) {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var lineStart = 0
        var index = 0
        // After a lone carriage return the line stays until something is written over it or it is erased, so one that only
        // resets its colours or shows the cursor again (`100%\r ESC[0m`) keeps its text.
        var redrawing = false
        var rewritesLine = false
        func redraw() {
            if lineStart == 0 { rewritesLine = true }
            if redrawing { out.removeSubrange(lineStart...); redrawing = false }
        }
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case escape:
                let end = endOfEscape(bytes, from: index)
                if end - index > 2, bytes[index + 1] == UInt8(ascii: "["), bytes[end - 1] == UInt8(ascii: "K") { redraw() }
                index = end
                continue
            case carriageReturn:
                var next = index + 1
                while next < bytes.count, bytes[next] == carriageReturn { next += 1 }
                if next == bytes.count || bytes[next] == lineFeed {
                    out.append(lineFeed)
                    lineStart = out.count
                    redrawing = false
                    index = min(next + 1, bytes.count)
                } else {
                    redrawing = true
                    index = next
                }
                continue
            case backspace where redrawing:
                break // Already at the start of the line.
            case backspace:
                // Erase one character: its continuation bytes, then its first byte.
                while out.count > lineStart, let last = out.last, last & 0xC0 == 0x80 { out.removeLast() }
                if out.count > lineStart { out.removeLast() }
            case lineFeed:
                out.append(byte)
                lineStart = out.count
                redrawing = false
            default:
                if !isControl(byte) { redraw(); out.append(byte) }
            }
            index += 1
        }
        return (out, rewritesLine)
    }

    /// The index after the escape sequence that starts at `start`.
    private static func endOfEscape(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
        var index = start + 1
        guard index < bytes.count else { return index }
        switch bytes[index] {
        case UInt8(ascii: "["):
            // CSI: parameters and intermediates (0x20–0x3F), then one final byte (0x40–0x7E).
            index += 1
            while index < bytes.count, (0x20...0x3F).contains(bytes[index]) { index += 1 }
            return index < bytes.count && (0x40...0x7E).contains(bytes[index]) ? index + 1 : index
        case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
            // OSC and the other strings run to BEL or ESC \; one that never ends stops at the line break.
            index += 1
            while index < bytes.count, bytes[index] != lineFeed {
                if bytes[index] == bell { return index + 1 }
                if bytes[index] == escape { return index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "\\") ? index + 2 : index }
                index += 1
            }
            return index
        default:
            // Two-byte sequences, with intermediates before the final byte (`ESC ( B`).
            while index < bytes.count, (0x20...0x2F).contains(bytes[index]) { index += 1 }
            return index < bytes.count && (0x30...0x7E).contains(bytes[index]) ? index + 1 : index
        }
    }
}

/// How the text in a log view gets from what it shows to what it should show.
public enum TextChange: Equatable, Sendable {
    case none
    /// The old text is the start of the new one: only what follows this UTF-16 offset is added.
    case append(from: Int)
    /// Only the last line differs (a progress bar): everything from this UTF-16 offset is replaced.
    case replaceEnd(from: Int)
    /// The text differs earlier (a sliding window of log lines, a trimmed log): it is replaced.
    case replace

    public init(from old: String, to new: String) {
        if Self.isPrefix(old, of: new) {
            self = old.utf8.count == new.utf8.count ? .none : .append(from: old.utf16.count)
        } else if let lineStart = Self.lastLineStart(of: old), Self.isPrefix(String(old[..<lineStart]), of: new) {
            self = .replaceEnd(from: old.utf16.distance(from: old.startIndex, to: lineStart))
        } else {
            self = .replace
        }
    }

    /// Where the last line that holds text starts; nil when it is the only one.
    private static func lastLineStart(of text: String) -> String.Index? {
        let line = text.utf8.last == 0x0A ? text.utf8.dropLast() : text.utf8[...]
        return line.lastIndex(of: 0x0A).map { text.utf8.index(after: $0) }
    }

    private static func isPrefix(_ old: String, of new: String) -> Bool {
        guard old.utf8.count <= new.utf8.count else { return false }
        var old = old, new = new
        return old.withUTF8 { a in new.withUTF8 { b in a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 } }
    }

    /// Where the text at UTF-16 `offset` of `old` is in `new`, so a reader who scrolled up keeps their place when the
    /// text is replaced. Nil when that part is gone.
    public static func offset(of offset: Int, in old: String, movedTo new: String, sample: Int = 400) -> Int? {
        let before = old as NSString, after = new as NSString
        guard offset >= 0, offset < before.length else { return nil }
        let text = before.substring(with: NSRange(location: offset, length: min(sample, before.length - offset)))
        let found = after.range(of: text, options: [.literal, .backwards])
        return found.location == NSNotFound ? nil : found.location
    }
}
