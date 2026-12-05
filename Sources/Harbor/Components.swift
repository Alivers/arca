import SwiftUI
import AppKit
import HarborCore

/// Read-only monospaced text for command output and logs. Backed by TextKit 2 `NSTextView` so multi-megabyte
/// output stays fast, multi-line drag selection copies clean text, and Command-F opens the system find bar.
struct LogTextView: NSViewRepresentable {
    var text: String
    /// Identifies where the text comes from; a new source replaces the content instead of appending.
    var source: AnyHashable
    /// Follow the end of growing output (logs) rather than starting at the top (help, JSON).
    var followsEnd = true
    /// Renders alternating logical-line bands and subtle row dividers for log clarity.
    var showLineChrome: Bool? = nil

    private var effectiveLineChrome: Bool { showLineChrome ?? followsEnd }

    final class Coordinator { var source: AnyHashable?; var length = 0; var lastText = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        layoutManager.textContainer = container

        let textView = StyledLogTextView(frame: .zero, textContainer: container)
        textView.showLineChrome = effectiveLineChrome
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 8, height: 8)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        return scrollView
    }
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? StyledLogTextView else { return }
        let lineChrome = effectiveLineChrome
        if textView.showLineChrome != lineChrome { textView.showLineChrome = lineChrome }
        let attrs = lineChrome ? Self.chromeAttributes : Self.plainAttributes
        let coordinator = context.coordinator, length = text.utf16.count
        if !followsEnd {
            if coordinator.source != source || coordinator.lastText != text {
                textView.replaceText(text, attributes: attrs)
                if coordinator.source != source { textView.scrollToBeginningOfDocument(nil) }
            }
            coordinator.lastText = text
        } else if coordinator.source != source || length < coordinator.length {
            textView.replaceText(text, attributes: attrs)
            textView.scrollToEndOfDocument(nil)
            coordinator.lastText = ""
        } else if length > coordinator.length {
            let atEnd = scrollView.contentView.bounds.maxY >= textView.bounds.maxY - 24
            let chunk = (text as NSString).substring(from: coordinator.length)
            textView.appendText(chunk, atOffset: coordinator.length, attributes: attrs)
            if atEnd { textView.scrollToEndOfDocument(nil) }
            coordinator.lastText = ""
        }
        coordinator.source = source; coordinator.length = length
    }

    private static let chromeParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2.5
        style.paragraphSpacingBefore = 3.5
        style.paragraphSpacing = 5.5
        return style
    }()
    private static let plainParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2.0
        style.paragraphSpacing = 1.5
        return style
    }()
    private static let chromeAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: chromeParagraph
    ]
    private static let plainAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: plainParagraph
    ]
}

/// TextKit 2 NSTextView subclass that draws per-logical-line alternating bands and horizontal dividers
/// directly in the background so multi-line drag selection copies clean log lines unobstructed.
private final class StyledLogTextView: NSTextView {
    var showLineChrome = true
    private var lineStarts: [Int] = [0]

    func replaceText(_ text: String, attributes: [NSAttributedString.Key: Any]) {
        lineStarts = Self.computeLineStarts(in: text as NSString, baseOffset: 0, includeBase: true)
        guard let storage = textStorage else { return }
        let attributed = NSAttributedString(string: text, attributes: attributes)
        if let contentStorage = textContentStorage {
            contentStorage.performEditingTransaction { storage.setAttributedString(attributed) }
        } else {
            storage.setAttributedString(attributed)
        }
        needsDisplay = true
    }

    func appendText(_ chunk: String, atOffset offset: Int, attributes: [NSAttributedString.Key: Any]) {
        lineStarts.append(contentsOf: Self.computeLineStarts(in: chunk as NSString, baseOffset: offset, includeBase: false))
        guard let storage = textStorage else { return }
        let attributed = NSAttributedString(string: chunk, attributes: attributes)
        if let contentStorage = textContentStorage {
            contentStorage.performEditingTransaction { storage.append(attributed) }
        } else {
            storage.append(attributed)
        }
        needsDisplay = true
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard showLineChrome,
              let layoutManager = textLayoutManager,
              let contentStorage = textContentStorage,
              let storage = textStorage,
              storage.length > 0 else { return }

        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let origin = textContainerOrigin

        let startLocation = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, rect.minY - origin.y)))?.rangeInElement.location
            ?? contentStorage.documentRange.location
        let bandColor = dark ? NSColor.white.withAlphaComponent(0.032) : NSColor(srgbRed: 0.12, green: 0.18, blue: 0.35, alpha: 0.036)
        let ruleColor = dark ? NSColor.white.withAlphaComponent(0.075) : NSColor(srgbRed: 0.14, green: 0.20, blue: 0.38, alpha: 0.095)

        layoutManager.enumerateTextLayoutFragments(from: startLocation, options: [.ensuresLayout]) { fragment in
            let fragFrame = fragment.layoutFragmentFrame
            let rowMinY = origin.y + fragFrame.minY
            if rowMinY > rect.maxY { return false }

            let offset = contentStorage.offset(from: contentStorage.documentRange.location, to: fragment.rangeInElement.location)
            if offset >= storage.length { return true }

            let rowRect = CGRect(x: 0, y: rowMinY, width: bounds.width, height: fragFrame.height)
            let idx = lineIndex(forUTF16Offset: offset)

            if idx % 2 == 1 {
                bandColor.setFill()
                rowRect.fill()
            }

            ruleColor.setFill()
            CGRect(x: 0, y: rowRect.maxY - 0.5, width: bounds.width, height: 0.5).fill()
            return true
        }
    }

    private func lineIndex(forUTF16Offset offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func computeLineStarts(in text: NSString, baseOffset: Int, includeBase: Bool) -> [Int] {
        var starts: [Int] = includeBase ? [baseOffset] : []
        let count = text.length
        for i in 0..<count where text.character(at: i) == 0x000A {
            starts.append(baseOffset + i + 1)
        }
        return starts
    }
}

/// A log or report panel: text in a lighter well, with a placeholder while empty.
struct OutputPanel: View {
    var text: String
    var source: AnyHashable
    var followsEnd = true
    var placeholder = "No output."
    var showLineChrome: Bool? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        LogTextView(text: text, source: source, followsEnd: followsEnd, showLineChrome: showLineChrome)
            .overlay { if text.isEmpty { Text(placeholder).foregroundStyle(Color.harborSub) } }
            .background(scheme == .dark ? Color.black.opacity(0.22) : Color.white.opacity(0.55), in: shape)
            .overlay { shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.1 : 0.7)).allowsHitTesting(false) }
    }
}

/// Running or stopped, as the design's small pill: deep violet on a violet wash, or muted.
struct StateBadge: View {
    let state: String
    let running: Bool
    var body: some View {
        Text(state.capitalized)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(running ? Color.harborLive : Color.harborSub)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background((running ? Color.harborLive.opacity(0.16) : Color.harborSub.opacity(0.14)), in: .capsule)
            .contentTransition(.interpolate)
    }
}

/// Published ports as links that open the service in the browser.
struct PortLinks: View {
    let mappings: [PortMapping]
    var limit = 2
    var running = true
    var body: some View {
        ForEach(mappings.prefix(limit), id: \.self) { port in
            if let url = port.url {
                Link(destination: url) {
                    Label(port.label, systemImage: "arrow.up.forward").labelStyle(.titleAndIcon)
                        .foregroundStyle(running ? Color.harborLive : Color.harborSub)
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .help("Open \(url.absoluteString)")
            } else {
                Text(port.label).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Color.harborSub)
            }
        }
        if mappings.count > limit { Text("+\(mappings.count - limit)").font(.system(size: 11)).foregroundStyle(Color.harborSub) }
    }
}

/// The design's icon tile for list rows: violet on a violet wash when active, muted otherwise.
struct RowIcon: View {
    let systemName: String
    var active = true
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(active ? Color.harbor : Color.harborSub)
            .frame(width: 34, height: 34)
            .background((active ? Color.harbor.opacity(0.16) : Color.harborSub.opacity(0.14)), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// An editable list of single-line entries, such as port mappings, for grouped forms.
struct EntryListEditor: View {
    struct Entry: Identifiable, Hashable { var id = UUID(); var text = "" }
    @Binding var entries: [Entry]
    let placeholder: String
    let addTitle: String
    var body: some View {
        ForEach($entries) { $entry in
            HStack {
                TextField(addTitle, text: $entry.text, prompt: Text(placeholder)).labelsHidden().font(.body.monospaced())
                Button { withAnimation(.smooth) { entries.removeAll { $0.id == entry.id } } } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove")
            }
        }
        Button { withAnimation(.smooth) { entries.append(Entry()) } } label: { Label(addTitle, systemImage: "plus.circle") }
            .buttonStyle(.borderless)
    }
}
