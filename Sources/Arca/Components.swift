import SwiftUI
import AppKit
import ArcaCore

/// Read-only monospaced text for command output and logs. Backed by TextKit 2 `NSTextView` so multi-megabyte
/// output stays fast and multi-line drag selection copies clean text. `highlights` (UTF-16 ranges, e.g. from
/// `TextSearch.ranges`) get a find tint, and the `currentHighlight` one a stronger tint, is scrolled into view and bounces.
struct LogTextView: NSViewRepresentable {
    var text: String
    var source: AnyHashable
    var followsEnd = true
    var showLineChrome: Bool? = nil
    var highlights: [NSRange] = []
    var currentHighlight: Int? = nil

    private var effectiveLineChrome: Bool { showLineChrome ?? followsEnd }

    final class Coordinator {
        var source: AnyHashable?; var text = ""
        var highlights: [NSRange] = []; var currentHighlight: Int?
    }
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
        textView.textContainerInset = NSSize(width: 8, height: 6)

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
        // A disabled container (the Switchboard under the Settings panel) keeps the text out of the Tab order:
        // an unselectable NSTextView refuses first responder.
        let selectable = context.environment.isEnabled
        if textView.isSelectable != selectable { textView.isSelectable = selectable }
        let lineChrome = effectiveLineChrome
        if textView.showLineChrome != lineChrome { textView.showLineChrome = lineChrome }
        let attrs = lineChrome ? Self.chromeAttributes : Self.plainAttributes
        let coordinator = context.coordinator
        let sourceChanged = coordinator.source != source
        let change = TextChange(from: coordinator.text, to: text)
        // A new source, and output the reader has at its end, show the newest line; a reader who scrolled up stays put.
        let atEnd = scrollView.contentView.bounds.maxY >= textView.bounds.maxY - 24
        var replaced = false, endReplaced = false
        switch change {
        case .none:
            break
        case .append(let offset) where !sourceChanged:
            textView.appendText((text as NSString).substring(from: offset), atOffset: offset, attributes: attrs)
        case .replaceEnd(let offset) where !sourceChanged:
            textView.replaceEnd((text as NSString).substring(from: offset), fromOffset: offset, attributes: attrs)
            endReplaced = true
        case .append, .replaceEnd, .replace:
            let top = followsEnd && !sourceChanged && !atEnd ? textView.topVisibleOffset() : nil
            textView.replaceText(text, attributes: attrs)
            replaced = true
            if let top, let moved = TextChange.offset(of: top, in: coordinator.text, movedTo: text) { textView.scrollToTop(offset: moved) }
        }
        if sourceChanged || (followsEnd && atEnd && change != .none) {
            if followsEnd { textView.scrollToEndOfDocument(nil) } else { textView.scrollToBeginningOfDocument(nil) }
        }
        coordinator.source = source; coordinator.text = text
        updateHighlights(textView, coordinator: coordinator, replaced: replaced, endReplaced: endReplaced)
    }

    private func updateHighlights(_ textView: StyledLogTextView, coordinator: Coordinator, replaced: Bool, endReplaced: Bool) {
        let rangesChanged = coordinator.highlights != highlights
        let currentChanged = coordinator.currentHighlight != currentHighlight
        guard replaced || rangesChanged || currentChanged || (endReplaced && !highlights.isEmpty) else { return }
        // Replacing the text already dropped the old tints; otherwise clear them before tinting again.
        textView.setHighlights(highlights, current: currentHighlight, clearing: replaced ? [] : coordinator.highlights)
        if rangesChanged || currentChanged, let current = currentHighlight, highlights.indices.contains(current) {
            textView.reveal(highlights[current])
        }
        coordinator.highlights = highlights; coordinator.currentHighlight = currentHighlight
    }

    private static let chromeParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2.5
        style.paragraphSpacingBefore = 2.5
        style.paragraphSpacing = 3.5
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
        .foregroundColor: NSColor.sbInkNS,
        .paragraphStyle: chromeParagraph
    ]
    private static let plainAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: NSColor.sbInkNS,
        .paragraphStyle: plainParagraph
    ]
}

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

    /// Replaces everything from `offset`, the start of the last line.
    func replaceEnd(_ chunk: String, fromOffset offset: Int, attributes: [NSAttributedString.Key: Any]) {
        while let last = lineStarts.last, last > offset { lineStarts.removeLast() }
        lineStarts.append(contentsOf: Self.computeLineStarts(in: chunk as NSString, baseOffset: offset, includeBase: false))
        guard let storage = textStorage, offset <= storage.length else { return }
        let attributed = NSAttributedString(string: chunk, attributes: attributes)
        let range = NSRange(location: offset, length: storage.length - offset)
        if let contentStorage = textContentStorage {
            contentStorage.performEditingTransaction { storage.replaceCharacters(in: range, with: attributed) }
        } else {
            storage.replaceCharacters(in: range, with: attributed)
        }
        needsDisplay = true
    }

    func setHighlights(_ ranges: [NSRange], current: Int?, clearing old: [NSRange]) {
        guard let storage = textStorage else { return }
        let length = storage.length
        let edit = {
            storage.beginEditing()
            for range in old where NSMaxRange(range) <= length { storage.removeAttribute(.backgroundColor, range: range) }
            for (index, range) in ranges.enumerated() where NSMaxRange(range) <= length {
                storage.addAttribute(.backgroundColor, value: index == current ? NSColor.sbFindCurrentNS : NSColor.sbFindMatchNS, range: range)
            }
            storage.endEditing()
        }
        if let contentStorage = textContentStorage { contentStorage.performEditingTransaction(edit) } else { edit() }
        needsDisplay = true
    }

    func reveal(_ range: NSRange) {
        guard let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        // TextKit 2 lays text out lazily; scrolling to a match past the laid-out part used estimated line heights and
        // stopped a couple of lines short of it. Lay out everything up to the match first.
        if let layout = textLayoutManager, let content = textContentStorage,
           let end = content.location(content.documentRange.location, offsetBy: NSMaxRange(range)),
           let prefix = NSTextRange(location: content.documentRange.location, end: end) {
            layout.ensureLayout(for: prefix)
        }
        scrollRangeToVisible(range)
        showFindIndicator(for: range)
    }

    /// The UTF-16 offset of the first line in view.
    func topVisibleOffset() -> Int? {
        guard let layout = textLayoutManager, let content = textContentStorage else { return nil }
        let point = CGPoint(x: 0, y: max(0, visibleRect.minY - textContainerOrigin.y))
        guard let line = layout.textLayoutFragment(for: point)?.rangeInElement.location else { return nil }
        return content.offset(from: content.documentRange.location, to: line)
    }

    /// Scrolls so that the line at `offset` is the first one in view.
    func scrollToTop(offset: Int) {
        guard let layout = textLayoutManager, let content = textContentStorage,
              let location = content.location(content.documentRange.location, offsetBy: offset) else { return }
        if let prefix = NSTextRange(location: content.documentRange.location, end: location) { layout.ensureLayout(for: prefix) }
        guard let line = layout.textLayoutFragment(for: location) else { return }
        scroll(NSPoint(x: 0, y: line.layoutFragmentFrame.minY + textContainerOrigin.y))
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard showLineChrome,
              let layoutManager = textLayoutManager,
              let contentStorage = textContentStorage,
              let storage = textStorage,
              storage.length > 0 else { return }

        let origin = textContainerOrigin
        let startLocation = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, rect.minY - origin.y)))?.rangeInElement.location
            ?? contentStorage.documentRange.location
        let bandColor = NSColor.sbLogBandNS
        let ruleColor = NSColor.sbLogRuleNS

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
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func computeLineStarts(in text: NSString, baseOffset: Int, includeBase: Bool) -> [Int] {
        var starts: [Int] = includeBase ? [baseOffset] : []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let found = text.range(of: "\n", options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            starts.append(baseOffset + NSMaxRange(found))
            search = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
        }
        return starts
    }
}

/// A log or report panel: text in a Switchboard well with a placeholder while empty.
struct OutputPanel: View {
    var text: String
    var source: AnyHashable
    var followsEnd = true
    var placeholder = "No output."
    var showLineChrome: Bool? = nil

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(6)), isUniform: true)
        LogTextView(text: text, source: source, followsEnd: followsEnd, showLineChrome: showLineChrome)
            .overlay {
                if text.isEmpty {
                    Text(placeholder)
                        .font(SBFont.mono)
                        .foregroundStyle(Color.sbInk2)
                }
            }
            .background(Color.sbWell, in: shape)
            .overlay { shape.stroke(Color.sbBorder, lineWidth: 1).allowsHitTesting(false) }
            .clipShape(shape)
    }
}

/// Editable list of single-line entries for modal forms.
struct EntryListEditor: View {
    struct Entry: Identifiable, Hashable { var id = UUID(); var text = "" }
    @Binding var entries: [Entry]
    let placeholder: String
    let addTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($entries) { $entry in
                HStack(spacing: 6) {
                    SBFormTextField(placeholder, text: $entry.text, monospaced: true)
                    Button {
                        entries.removeAll { $0.id == entry.id }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .help("Remove")
                    .accessibilityLabel("Remove")
                }
            }
            Button("+ \(addTitle)") {
                entries.append(Entry())
            }
            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
        }
    }
}

/// Switchboard modal form section box.
struct SBFormSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
        VStack(alignment: .leading, spacing: 6) {
            SBSectionHeader(title)
                .padding(.horizontal, 2)
            VStack(alignment: .leading, spacing: 9) {
                content
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sbWell, in: shape)
            .overlay {
                shape.stroke(contrast == .increased ? Color.sbWire : Color.sbHairline, lineWidth: 1)
            }
            .clipShape(shape)
            .containerShape(.rect(cornerRadius: 8))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }
}

/// Labeled horizontal row inside a modal form section.
struct SBFormRow<Control: View>: View {
    let label: String
    var labelWidth: CGFloat = 114
    @ViewBuilder var control: Control

    init(_ label: String, labelWidth: CGFloat = 114, @ViewBuilder control: () -> Control) {
        self.label = label; self.labelWidth = labelWidth; self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(SBFont.bodyMedium)
                .foregroundStyle(Color.sbInk)
                .frame(width: labelWidth, alignment: .leading)
            control
        }
    }
}

/// Monospace or sans input field styled strictly with Switchboard tokens.
struct SBFormTextField: View {
    let prompt: String
    @Binding var text: String
    var monospaced: Bool = false
    /// Called on Return and when the field loses focus (for values that only apply once typed out).
    var onCommit: (() -> Void)?
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ prompt: String, text: Binding<String>, monospaced: Bool = false, onCommit: (() -> Void)? = nil) {
        self.prompt = prompt; self._text = text; self.monospaced = monospaced; self.onCommit = onCommit
    }

    var body: some View {
        let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(5)), isUniform: true)
        TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Color.sbPlaceholder))
            .textFieldStyle(.plain)
            .font(monospaced ? SBFont.mono : SBFont.body)
            .foregroundStyle(Color.sbInk)
            .focused($isFocused)
            .onSubmit { onCommit?() }
            .onChange(of: isFocused) { _, focused in
                if !focused { onCommit?() }
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .frame(maxWidth: .infinity)
            .background(Color.sbSurface, in: shape)
            .overlay {
                shape.stroke(contrast == .increased ? Color.sbWire : Color.sbBorder, lineWidth: 1)
            }
            .clipShape(shape)
            .sbFocusRing(isFocused, in: shape)
    }
}
