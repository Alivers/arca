import SwiftUI
import AppKit
import ArcaCore

// MARK: - Unified macOS 27 Switchboard Toolbar

struct SwitchboardToolbar: ToolbarContent {
    @Environment(Store.self) private var store

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HeaderWordmark()
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .navigation) {
            HostEnginePill()
        }

        ToolbarItem(placement: .navigation) {
            HeaderHealthBadge()
        }

        ToolbarItem(placement: .principal) {
            HeaderCommandSearchField()
        }

        // The toolbar keeps five things: engine pill, issues, search, "Since" (only when something changed or a
        // job runs), and New. Disk lives on the Deck's Disk button, appearance in View ▸ Appearance and Settings,
        // and the legend in Help ▸ Arca Legend (⌘/), so nothing in the toolbar repeats another control.
        ToolbarItem(placement: .primaryAction) {
            if !store.runningJobs.isEmpty || store.unseenChangeCount > 0 {
                HeaderChangesButton()
                    .padding(.horizontal, 4)
            }
        }

        ToolbarItem(placement: .primaryAction) {
            HeaderNewButton()
        }
    }
}

// MARK: - Wordmark (anchor of the legend popover)

/// The legend has no toolbar button any more: Help ▸ Arca Legend (⌘/) toggles `store.legendPopoverOpen`,
/// and the popover hangs from the wordmark so it still opens at the top-left of the window.
private struct HeaderWordmark: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var bindable = store
        Text("Arca")
            .font(SBFont.wordmark)
            .foregroundStyle(Color.sbInk)
            .padding(.horizontal, 4)
            .fixedSize()
            .popover(isPresented: $bindable.legendPopoverOpen, arrowEdge: .bottom) {
                LegendPopover()
                    .environment(store)
            }
    }
}

// MARK: - Healthy Badge or Neutral "N issues" Menu

private struct HeaderHealthBadge: View {
    @Environment(Store.self) private var store

    var body: some View {
        let faults = store.activeFaults
        let alerts = store.activeAlerts
        let count = faults.count + alerts.count
        if count == 0 {
            HStack(spacing: 5) {
                SBStatusGlyph(status: store.engine.isRunning ? .ok : .idle, size: 8, decorative: true)
                Text(store.engine.isRunning ? "Healthy" : "Connecting…")
                    .font(SBFont.secondaryMedium)
                    .foregroundStyle(store.engine.isRunning ? Color.sbOk : Color.sbInk2)
            }
            .padding(.horizontal, 6)
            .fixedSize()
            .accessibilityIdentifier("header.healthyBadge")
        } else {
            let hasContainerFault = faults.contains { fault in
                if case .container = fault.target { return true }
                return false
            }
            let tooltipLines = faults.map { "\($0.name): \($0.reason)" } + alerts.map { "\($0.title) (\($0.detail))" }
            // The strip is gone, so this menu is where every fault and active alert keeps its one-click action,
            // including read errors, engine version, cluster nodes outside Column 01, and resource alerts.
            // The triangle sits outside the Menu: a toolbar Menu label drops custom shapes and re-templates any
            // image (even a non-template NSImage) in the accent colour, so only the text is the menu's label.
            HStack(spacing: 5) {
                SBStatusGlyph(status: .bad, size: 8, decorative: true)
                Menu {
                    ForEach(faults) { fault in
                        Section("\(fault.name) · \(fault.reason)") {
                            Button(fault.primaryLabel) { store.runFaultAction(fault.primaryAction) }
                            if let label = fault.secondaryLabel, let action = fault.secondaryAction {
                                Button(label) { store.runFaultAction(action) }
                            }
                        }
                    }
                    if !faults.isEmpty && !alerts.isEmpty {
                        Divider()
                    }
                    ForEach(alerts) { alert in
                        Section("\(alert.title) · \(alert.detail)") {
                            Button("Open Stats") {
                                store.focus(.container(alert.containerID), subTab: .stats, forceTrace: true)
                            }
                        }
                    }
                    if hasContainerFault {
                        Divider()
                        Button("Show issues in Column 01") {
                            store.setColumn(.containers, collapsed: false)
                            store.containerFilter = .issues
                        }
                    }
                } label: {
                    Text(count == 1 ? "1 issue" : "\(count) issues")
                        .font(SBFont.buttonCompact)
                        .foregroundStyle(Color.sbInk)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(tooltipLines.joined(separator: "\n"))
                .accessibilityLabel(count == 1 ? "1 issue" : "\(count) issues")
                .accessibilityIdentifier("header.issuesButton")
            }
            .fixedSize()
        }
    }
}

// MARK: - Native Toolbar Search Keyboard Navigation & Command Actions (⌘K, ↑/↓/↵, Esc)

enum SwitchboardCommandActions {
    @MainActor
    static func moveSelection(_ step: SwitchboardDropdownSelection.Step, store: Store) -> Bool {
        store.hostPopoverOpen = false
        store.legendPopoverOpen = false
        store.commandDropdownDismissed = false
        if store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.commandStartersOpen = true
        }
        let entries = CommandDropdownSearch.entries(store: store)
        guard !entries.isEmpty else {
            store.commandSelectedIndex = nil
            return false
        }
        store.commandSelectedIndex = SwitchboardDropdownSelection.move(
            current: store.commandSelectedIndex,
            step: step,
            count: entries.count
        )
        return true
    }

    /// A click outside the field and the dropdown: close the list but keep a typed query as the live
    /// Switchboard filter, and end editing.
    @MainActor
    static func dismissForOutsideClick(store: Store, window: NSWindow?) {
        store.commandStartersOpen = false
        store.commandSelectedIndex = nil
        if !store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.commandDropdownDismissed = true
        }
        window?.makeFirstResponder(nil)
    }

    @MainActor
    static func closeDropdown(store: Store) {
        store.commandStartersOpen = false
        store.commandSelectedIndex = nil
        if store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.commandDropdownDismissed = false
        } else {
            store.commandDropdownDismissed = true
        }
    }

    @MainActor
    static func submit(store: Store) -> (handled: Bool, keepFocus: Bool) {
        let entries = CommandDropdownSearch.entries(store: store)
        guard !entries.isEmpty else { return (false, true) }
        let q = store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetIndex: Int? = if let idx = SwitchboardDropdownSelection.clamp(store.commandSelectedIndex, count: entries.count) {
            idx
        } else if !q.isEmpty {
            0
        } else {
            nil
        }
        guard let targetIndex else { return (false, true) }
        var keepFocus = false
        CommandDropdownSearch.activate(entries[targetIndex], store: store, keepFocus: &keepFocus)
        return (true, keepFocus)
    }
}

/// Borderless `NSSearchField` for the toolbar's glass capsule.
///
/// Without a bezel, AppKit on macOS 27 starts the text and placeholder at the field's left edge, under the
/// magnifier, and draws a square focus ring around the text line instead of the capsule. So this field lays
/// out its own parts (magnifier, text line centred vertically, clear button), draws a capsule focus ring, and
/// fills the item's full height so the ring sits exactly on the toolbar's capsule.
/// It also notifies SwiftUI immediately upon becoming first responder (since `controlTextDidBeginEditing`
/// only fires on the first keystroke, not on click/focus).
private final class ToolbarSearchField: NSSearchField {
    static let height: CGFloat = 24
    private static let leadingInset: CGFloat = 8
    private static let iconSize: CGFloat = 14
    private static let iconTextGap: CGFloat = 5
    private static let textCancelGap: CGFloat = 2
    private static let trailingInset: CGFloat = 6
    private static let cancelSize: CGFloat = 14

    var onBecomeFirstResponder: (() -> Void)?
    /// A mouse-down elsewhere in the toolbar. The dropdown's backdrop covers only the content area, so clicks on
    /// empty toolbar space would otherwise leave the list open.
    var onToolbarClickOutside: (() -> Void)?
    private var mouseMonitor: Any?

    override class var cellClass: AnyClass? {
        get { ToolbarSearchFieldCell.self }
        set { super.cellClass = newValue }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onBecomeFirstResponder?()
        }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        guard window != nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            let point = event.locationInWindow
            let windowNumber = event.windowNumber
            MainActor.assumeIsolated {
                self?.handleMouseDown(at: point, windowNumber: windowNumber)
            }
            return event
        }
    }

    private func handleMouseDown(at point: NSPoint, windowNumber: Int) {
        guard let window, window.windowNumber == windowNumber else { return }
        // Only the toolbar strip: clicks in the content area go to the dropdown or its backdrop.
        guard point.y > window.contentLayoutRect.maxY else { return }
        guard !bounds.contains(convert(point, from: nil)) else { return }
        onToolbarClickOutside?()
    }

    // MARK: Layout

    override func rectForSearchButton(whenCentered isCentered: Bool) -> NSRect {
        Self.searchButtonRect(in: bounds)
    }

    override func rectForSearchText(whenCentered isCentered: Bool) -> NSRect {
        Self.textRect(in: bounds, font: font)
    }

    override func rectForCancelButton(whenCentered isCentered: Bool) -> NSRect {
        Self.cancelButtonRect(in: bounds)
    }

    static func searchButtonRect(in bounds: NSRect) -> NSRect {
        NSRect(
            x: bounds.minX + leadingInset,
            y: bounds.midY - iconSize / 2,
            width: iconSize,
            height: iconSize
        ).integral
    }

    static func cancelButtonRect(in bounds: NSRect) -> NSRect {
        NSRect(
            x: bounds.maxX - trailingInset - cancelSize,
            y: bounds.midY - cancelSize / 2,
            width: cancelSize,
            height: cancelSize
        ).integral
    }

    /// One text line, centred vertically, between the magnifier and the clear button.
    static func textRect(in bounds: NSRect, font: NSFont?) -> NSRect {
        let font = font ?? NSFont.preferredFont(forTextStyle: .callout)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let minX = bounds.minX + leadingInset + iconSize + iconTextGap
        let maxX = bounds.maxX - trailingInset - cancelSize - textCancelGap
        return NSRect(
            x: minX,
            y: (bounds.minY + (bounds.height - lineHeight) / 2).rounded(),
            width: max(0, maxX - minX),
            height: min(lineHeight, bounds.height)
        )
    }

    // MARK: Focus ring

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        Self.capsule(in: bounds).fill()
    }

    static func capsule(in rect: NSRect) -> NSBezierPath {
        let radius = rect.height / 2
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
}

/// Cell for `ToolbarSearchField`: the same layout and capsule focus ring, because AppKit asks the cell (not the
/// view) for the text frame while editing and for the focus ring of the field editor.
private final class ToolbarSearchFieldCell: NSSearchFieldCell {
    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        ToolbarSearchField.searchButtonRect(in: rect)
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        ToolbarSearchField.textRect(in: rect, font: font)
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        ToolbarSearchField.cancelButtonRect(in: rect)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        ToolbarSearchField.textRect(in: rect, font: font)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        ToolbarSearchField.textRect(in: rect, font: font)
    }

    // A borderless search cell hands the field editor the whole cell frame, so the text (and the placeholder,
    // which the field editor draws while focused) would start under the magnifier at the top edge.
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, event: event)
        Self.place(textObj, in: rect, font: font)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        Self.place(textObj, in: rect, font: font)
    }

    override func resetCursorRect(_ cellFrame: NSRect, in controlView: NSView) {
        super.resetCursorRect(cellFrame, in: controlView)
        if let editor = (controlView as? NSControl)?.currentEditor() {
            Self.place(editor, in: cellFrame, font: font)
        }
    }

    /// Moves the field editor onto the text line. AppKit wraps it in a clip view, so the clip view is what moves.
    private static func place(_ editor: NSText, in cellFrame: NSRect, font: NSFont?) {
        let target = ToolbarSearchField.textRect(in: cellFrame, font: font)
        if let clip = editor.superview as? NSClipView, clip.superview != nil {
            if clip.frame != target { clip.frame = target }
            if editor.frame.origin != .zero { editor.setFrameOrigin(.zero) }
        } else if editor.frame != target {
            editor.frame = target
        }
    }

    override func focusRingMaskBounds(forFrame cellFrame: NSRect, in controlView: NSView) -> NSRect {
        cellFrame
    }

    override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {
        ToolbarSearchField.capsule(in: cellFrame).fill()
    }
}

/// Isolated toolbar item view so `commandQuery` and `commandFocusRequest` updates do not invalidate `SwitchboardToolbar`.
private struct HeaderCommandSearchField: View {
    @Environment(Store.self) private var store

    var body: some View {
        NativeToolbarSearchField(
            text: Binding(get: { store.commandQuery }, set: { store.commandQuery = $0 }),
            focusRequest: store.commandFocusRequest,
            store: store
        )
        .frame(minWidth: 120, idealWidth: 165, maxWidth: 320)
        .frame(height: ToolbarSearchField.height)
    }
}

/// Native macOS `NSSearchField` hosted in the unified toolbar's `.principal` slot.
/// Provides native Liquid Glass search bezel, system clear button, and focus ring while preserving
/// exact width constraints down to 1120 pt and `NSSearchFieldDelegate` handling for `↑`/`↓`/`↵`/`Esc`.
private struct NativeToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let store: Store

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, text: $text)
    }

    func makeNSView(context: Context) -> ToolbarSearchField {
        let field = ToolbarSearchField()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchFieldAction(_:))
        field.onBecomeFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.didFocusSearchField()
        }
        field.onToolbarClickOutside = { [weak coordinator = context.coordinator, weak field] in
            guard let field else { return }
            coordinator?.toolbarClickOutside(field)
        }
        field.placeholderString = "Find or run (⌘K)"
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.controlSize = .regular
        field.font = NSFont.preferredFont(forTextStyle: .callout)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.focusRingType = .default
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier("header.commandInput")
        field.stringValue = text
        return field
    }

    /// Always the full item height, so the capsule focus ring matches the toolbar's glass capsule.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToolbarSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 165, height: ToolbarSearchField.height)
    }

    func updateNSView(_ nsView: ToolbarSearchField, context: Context) {
        context.coordinator.store = store
        context.coordinator.text = $text
        nsView.onBecomeFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.didFocusSearchField()
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            Task { @MainActor in
                guard let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectedRange = NSRange(location: (nsView.stringValue as NSString).length, length: 0)
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var store: Store
        var text: Binding<String>
        var lastFocusRequest: Int = 0

        init(store: Store, text: Binding<String>) {
            self.store = store
            self.text = text
        }

        /// Closes the list (and ends editing) when it is open or the field is editing; any other toolbar click
        /// leaves focus where it is, e.g. in a Deck filter field.
        func toolbarClickOutside(_ field: NSSearchField) {
            let editing = field.currentEditor() != nil
            let query = store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let listOpen = !store.commandDropdownDismissed && (store.commandStartersOpen || !query.isEmpty)
            guard editing || listOpen else { return }
            SwitchboardCommandActions.dismissForOutsideClick(store: store, window: editing ? field.window : nil)
        }

        func didFocusSearchField() {
            // Focusing the search (a click or Tab) leaves Settings, like any other toolbar click; its list would
            // otherwise open under the Settings backdrop.
            store.closeSettings()
            store.hostPopoverOpen = false
            store.legendPopoverOpen = false
            store.commandDropdownDismissed = false
            if store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.commandStartersOpen = true
            }
        }

        /// Handles the system clear (`×`) button even when the search field is not actively editing.
        @objc func searchFieldAction(_ sender: Any?) {
            guard let field = sender as? NSSearchField else { return }
            let value = field.stringValue
            if text.wrappedValue != value {
                text.wrappedValue = value
            }
            if value.isEmpty {
                store.commandStartersOpen = false
                store.commandDropdownDismissed = false
                store.commandSelectedIndex = nil
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            didFocusSearchField()
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            let value = field.stringValue
            if text.wrappedValue != value {
                text.wrappedValue = value
            }
            store.commandDropdownDismissed = false
            store.commandSelectedIndex = nil
            if !value.isEmpty {
                store.hostPopoverOpen = false
                store.legendPopoverOpen = false
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard store.sheet == nil, store.confirmation == nil, !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                return SwitchboardCommandActions.moveSelection(.down, store: store)
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                return SwitchboardCommandActions.moveSelection(.up, store: store)
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let result = SwitchboardCommandActions.submit(store: store)
                if result.handled {
                    if result.keepFocus {
                        if let field = control as? NSSearchField {
                            field.stringValue = store.commandQuery
                            if let editor = field.currentEditor() {
                                editor.selectedRange = NSRange(location: (store.commandQuery as NSString).length, length: 0)
                            }
                        }
                    } else {
                        control.window?.makeFirstResponder(nil)
                    }
                    return true
                }
                return false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                let trimmed = store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if store.commandStartersOpen || (!trimmed.isEmpty && !store.commandDropdownDismissed) {
                    SwitchboardCommandActions.closeDropdown(store: store)
                    control.window?.makeFirstResponder(nil)
                    return true
                }
                if !trimmed.isEmpty {
                    store.commandQuery = ""
                    if let field = control as? NSSearchField { field.stringValue = "" }
                    store.commandDropdownDismissed = false
                    store.commandSelectedIndex = nil
                }
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

// MARK: - Trailing Toolbar Actions (Since/Changes, + New)

private struct HeaderChangesButton: View {
    @Environment(Store.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        let unseen = store.unseenChangeCount
        let running = store.runningJobs.count
        let active = store.isChangesDeckActive
        let label = running > 0 ? "Running \(running)" : (unseen > 0 ? "Since \(store.lastVisitTimeLabel) · \(unseen)" : "Changes")
        Button {
            store.openUtility(.changes)
        } label: {
            HStack(spacing: 5) {
                if running > 0 {
                    ProgressView().controlSize(.mini)
                } else if unseen > 0 {
                    Circle().fill(Color.sbAccent).frame(width: 6.5, height: 6.5)
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(SBFont.buttonCompact.monospacedDigit())
                    .foregroundStyle(active ? Color.sbAccent : Color.sbInk)
                    .contentTransition(.numericText())
                    .sbAnimation(value: label)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .sbFocusRing(isFocused, in: Capsule())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .fixedSize()
        .help("Changes and jobs since your last visit")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("header.changesPill")
    }
}

/// A click on a transient popover's anchor while it is open first closes the popover (mouse-down outside it) and
/// then reaches the anchor's button; without this check the button's toggle would open it again at once.
enum PopoverAnchor {
    static func justClosed(isOpen: Bool, closedAt: Date) -> Bool {
        !isOpen && Date.now.timeIntervalSince(closedAt) < 0.35
    }
}

private struct HeaderNewButton: View {
    @Environment(Store.self) private var store

    var body: some View {
        Button {
            store.openUtility(.create)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                Text("New")
                    .font(SBFont.button)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(Color.sbFill)
        .fixedSize()
        .help("Run container, pull image, or build image (⌘N)")
        .accessibilityIdentifier("header.newButton")
    }
}

// MARK: - Engine Pill in Toolbar

/// One toolbar pill for the whole host: the worst of the engine and builder status, the installed Apple
/// Container version, a blue dot when an update is available, and a chevron. It opens `HostFabricPopover`,
/// which holds the engine, builder, DNS and registry tiles that used to be separate toolbar segments.
private struct HostEnginePill: View {
    @Environment(Store.self) private var store
    @ViewState<Date> private var closedAt: Date = .distantPast
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool

    private var worstStatus: SBStatusKind {
        let kinds = [store.statusKind(for: .engine), store.statusKind(for: .builder)]
        if kinds.contains(.bad) { return .bad }
        if kinds.contains(.warn) { return .warn }
        return kinds.first ?? .none
    }

    /// The status dot is decorative, so VoiceOver hears the engine and builder states in the label instead.
    private static func spoken(_ kind: SBStatusKind) -> String? {
        switch kind {
        case .ok: "running"
        case .idle: "stopped"
        case .bad: "fault"
        case .warn: "degraded"
        case .none: nil
        }
    }

    var body: some View {
        @Bindable var bindable = store
        let open = store.hostPopoverOpen
        let version = store.installedVersion ?? (store.engine.isRunning ? "\(ReleaseVersion.minimumSupported)+" : "off")
        let update = store.updateSummary != nil
        let spokenParts: [String?] = [
            "This Mac and engine, Apple Container \(version)",
            Self.spoken(store.statusKind(for: .engine)).map { "engine \($0)" },
            Self.spoken(store.statusKind(for: .builder)).map { "builder \($0)" },
            update ? "update available" : nil,
        ]
        Button {
            // As the old host bar's chevron did: never leave the ⌘K starters list open under the popover.
            store.commandStartersOpen = false
            guard !PopoverAnchor.justClosed(isOpen: store.hostPopoverOpen, closedAt: closedAt) else { return }
            store.hostPopoverOpen.toggle()
        } label: {
            HStack(spacing: 5) {
                SBStatusGlyph(status: worstStatus, size: 8, decorative: true)
                Text(version)
                    .font(SBFont.monoSmallMedium)
                    .foregroundStyle(open ? Color.sbAccent : Color.sbInk)
                if update {
                    Circle().fill(Color.sbAccent).frame(width: 5.5, height: 5.5)
                        .accessibilityHidden(true)
                }
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.sbInk2)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(open ? Color.sbAccentSoft : (hovering ? Color.sbHover : Color.clear), in: Capsule())
            .sbFocusRing(isFocused, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .fixedSize()
        .popover(isPresented: $bindable.hostPopoverOpen, arrowEdge: .bottom) {
            HostFabricPopover()
                .environment(store)
        }
        .onChange(of: store.hostPopoverOpen) { wasOpen, isOpen in
            if wasOpen && !isOpen { closedAt = .now }
        }
        .help("This Mac & engine: builder, DNS, registries (⇧⌘E)")
        .accessibilityLabel(spokenParts.compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("header.enginePill")
    }
}

// MARK: - Host Fabric Popover

struct HostFabricPopover: View {
    @Environment(Store.self) private var store

    var body: some View {
        let engineBusy = store.isBusy("engine")
        let builderBusy = store.isBusy("builder")
        let bldRunning = store.builderStatus?.running == true
        let dnsSub: String = {
            if !store.dnsDomains.isEmpty {
                return store.dnsDomains.map(\.domain).joined(separator: ", ") + " · config.toml"
            }
            if !store.dnsDefaults.domain.isEmpty {
                return "default domain \(store.dnsDefaults.domain) · config.toml"
            }
            return "No custom domains · ~/.config/container/config.toml"
        }()
        let regSub: String = {
            if store.registries.isEmpty {
                return "No saved logins · macOS Keychain"
            }
            return store.registries.map { $0.username.isEmpty ? $0.hostname : "\($0.hostname) (\($0.username))" }.joined(separator: ", ")
        }()
        let engSub: String = {
            var parts: [String] = []
            if let v = store.installedVersion { parts.append(v) }
            if let info = store.systemStatus {
                parts.append(info.hostArch)
                if info.hostCPUs > 0 { parts.append("\(info.hostCPUs) CPU") }
            }
            parts.append(store.engine.isRunning ? "running" : "stopped")
            return parts.joined(separator: " · ")
        }()

        let macOS = ProcessInfo.processInfo.operatingSystemVersion
        let macOSLabel = "macOS \(macOS.majorVersion)" + (macOS.minorVersion > 0 ? ".\(macOS.minorVersion)" : "")

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("This Mac · \(macOSLabel)")
                    .font(SBFont.bodySemibold)
                    .foregroundStyle(Color.sbInk)
                Spacer()
                Button("Close") { store.hostPopoverOpen = false }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }

            if let summary = store.updateSummary {
                HStack(spacing: 8) {
                    Text(summary)
                        .font(SBFont.secondaryMedium)
                        .foregroundStyle(Color.sbAccent)
                    Spacer()
                    Button("View") { store.present(.updates) }
                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Color.sbAccentSoft, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.sbAccentLine, lineWidth: 1)
                }
            }

            // Engine tile
            hostTile(
                id: .engine,
                icon: .engine,
                status: store.statusKind(for: .engine),
                name: "engine",
                code: "ENG",
                sub: engSub
            ) {
                if store.engine.isRunning {
                    Button("Restart") {
                        store.hostPopoverOpen = false
                        store.confirmRestartEngine()
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(engineBusy)
                } else if store.engine.isInstalled {
                    Button(engineBusy ? "Starting…" : "Start") { store.startEngine() }
                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                        .disabled(engineBusy)
                }
            }

            // Builder tile
            hostTile(
                id: .builder,
                icon: .builder,
                status: store.statusKind(for: .builder),
                name: store.builderStatus?.id ?? "builder",
                code: "BLD",
                sub: store.engine.isRunning
                    ? (store.builderStatus?.summary ?? "BuildKit · not started") + (store.builderOutdated ? " · older image" : "")
                    : "BuildKit · engine stopped"
            ) {
                Button(builderBusy ? "Working…" : (bldRunning ? "Stop" : "Start")) {
                    bldRunning ? store.stopBuilder() : store.startBuilder()
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .disabled(builderBusy || !store.engine.isRunning)
            }

            // DNS tile
            hostTile(
                id: .dns,
                icon: .dns,
                status: .none,
                name: store.displayName(for: .dns),
                code: "DNS",
                sub: dnsSub
            ) {
                Button("Defaults") { store.present(.engine) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }

            // Registry tile
            let regTarget = SwitchboardResourceID.registry(store.registries.first?.hostname ?? "")
            let regHighlighted = store.highlightedHostTarget == regTarget
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button {
                        store.focus(regTarget, forceTrace: true)
                    } label: {
                        HStack(spacing: 6) {
                            SBIcon(kind: .registry, size: 12, color: .sbInk2)
                            Text("Registries")
                                .font(SBFont.rowName)
                                .foregroundStyle(Color.sbInk)
                                .lineLimit(1)
                            SBTag(text: "REG")
                            Spacer(minLength: 4)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if let op = NativeOperation.named("registry login") {
                        Button(store.registries.isEmpty ? "Log in" : "Add…") {
                            store.present(.operation(NativeRequest(op)))
                        }
                        .buttonStyle(SBButtonStyle(tone: store.registries.isEmpty ? .normal : .ghost, compact: true))
                    }
                }

                if store.registries.isEmpty {
                    Text(regSub)
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    ForEach(store.registries) { reg in
                        let busy = store.isBusy("registry " + reg.hostname)
                        HStack(spacing: 6) {
                            Text(reg.username.isEmpty ? reg.hostname : "\(reg.hostname) (\(reg.username))")
                                .font(SBFont.monoSmall)
                                .foregroundStyle(Color.sbInk2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Button(busy ? "Logging out…" : "Log out") {
                                store.confirmLogoutRegistry(reg.hostname)
                            }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            .disabled(busy || !store.engine.isRunning)
                        }
                    }
                }
            }
            .sbHostTile(kind: .registry, highlighted: regHighlighted)
            .sbRowTap(cornerRadius: 5) { store.focus(regTarget, forceTrace: true) }

            Rectangle().fill(Color.sbHairline).frame(height: 1)

            HStack(spacing: 6) {
                Button("Engine & DNS") { store.present(.engine) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                Button("All \(NativeOperation.all.count) CLI") { store.present(.catalog) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                Spacer()
                Button("Settings") {
                    store.hostPopoverOpen = false
                    store.openSettings()
                }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
        .padding(12)
        .frame(width: 392)
        .accessibilityIdentifier("header.hostPopover")
    }

    private func hostTile<Action: View>(
        id: SwitchboardResourceID,
        icon: SBIconKind,
        status: SBStatusKind,
        name: String,
        code: String,
        sub: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        let highlighted = store.highlightedHostTarget == id
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    store.focus(id, forceTrace: true)
                } label: {
                    HStack(spacing: 6) {
                        SBIcon(kind: icon, size: 12, color: .sbInk2)
                        if status != .none { SBStatusGlyph(status: status, size: 8.5) }
                        Text(name)
                            .font(SBFont.rowName)
                            .foregroundStyle(Color.sbInk)
                            .lineLimit(1)
                        SBTag(text: code)
                        Spacer(minLength: 4)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                action()
            }
            Text(sub)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .sbHostTile(kind: icon, highlighted: highlighted)
        .sbRowTap(cornerRadius: 5) { store.focus(id, forceTrace: true) }
    }
}

// MARK: - Visual Legend Popover (Opened from Header "?" Button)

struct LegendPopover: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Visual legend")
                    .font(SBFont.bodySemibold)
                    .foregroundStyle(Color.sbInk)
                Spacer()
                Button("Close") { store.legendPopoverOpen = false }
                    .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            }

            VStack(alignment: .leading, spacing: 6) {
                SBSectionHeader("Status")
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        statusRow(.ok, "Running / healthy")
                        statusRow(.idle, "Stopped")
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        statusRow(.bad, "Fault / unknown")
                        statusRow(.warn, "Degraded cluster")
                    }
                }
            }

            Rectangle().fill(Color.sbHairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 7) {
                SBSectionHeader("Switchboard cues")

                cueRow(label: "Network or cluster membership rail") {
                    HStack(spacing: 3) {
                        Rectangle().fill(Color.sbRail).frame(width: 1, height: 14)
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1).fill(Color.sbControlHover).frame(width: 16, height: 3)
                            RoundedRectangle(cornerRadius: 1).fill(Color.sbControlHover).frame(width: 12, height: 3)
                        }
                    }
                    .frame(width: 24, height: 14, alignment: .leading)
                }

                cueRow(label: "Published host port (click to open)") {
                    DPlugShape()
                        .fill(Color.sbAccentSoft)
                        .overlay { DPlugShape().strokeBorder(Color.sbAccentLine, lineWidth: 1) }
                        .frame(width: 22, height: 13)
                }

                cueRow(label: "Unused volume or image (safe to prune)") {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(Color.sbWire, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(width: 24, height: 14)
                }

                cueRow(label: "Kind tag in Deck, tabs, Trace & ⌘K") {
                    SBTag(text: "CTR")
                }
            }

            Rectangle().fill(Color.sbHairline).frame(height: 1)

            Text("Click any row to select and trace its connected neighbors across columns.")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 312)
        .accessibilityIdentifier("header.legendPopover")
    }

    private func statusRow(_ kind: SBStatusKind, _ title: String) -> some View {
        HStack(spacing: 6) {
            SBStatusGlyph(status: kind, size: 8.5, decorative: true)
            Text(title)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk)
        }
    }

    private func cueRow<Preview: View>(label: String, @ViewBuilder preview: () -> Preview) -> some View {
        HStack(spacing: 8) {
            preview()
                .frame(width: 34, alignment: .leading)
                .accessibilityHidden(true)
            Text(label)
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Inline ⌘K Command Dropdown

struct CommandDropdownOverlay: View {
    @Environment(Store.self) private var store
    let snapshot: CommandDropdownSearch.Snapshot

    var body: some View {
        let parsed = snapshot.parsed
        let starters = snapshot.starters
        let resources = snapshot.resources
        let ops = snapshot.operations
        let showStarters = !starters.isEmpty

        let parsedIndex = 0
        let startersOffset = parsed != nil ? 1 : 0
        let resourcesOffset = startersOffset + starters.count
        let opsOffset = resourcesOffset + resources.count
        let totalCount = opsOffset + ops.count
        let selectedIdx = SwitchboardDropdownSelection.clamp(store.commandSelectedIndex, count: totalCount)

        if totalCount > 0 {
            VStack(alignment: .leading, spacing: 6) {
                if let parsed {
                    parsedCard(parsed, selected: selectedIdx == parsedIndex)
                }

                if showStarters {
                    startersList(starters: starters, offset: startersOffset, selectedIdx: selectedIdx)
                }

                if !resources.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        SBSectionHeader("Matching resources")
                            .padding(.horizontal, 5)
                        ForEach(Array(resources.enumerated()), id: \.element.id) { idx, hit in
                            resourceRow(hit, selected: selectedIdx == resourcesOffset + idx)
                        }
                        if snapshot.moreResources > 0 {
                            Text("+\(snapshot.moreResources) more")
                                .font(SBFont.secondary)
                                .foregroundStyle(Color.sbInk2)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                        }
                    }
                }

                if !ops.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        SBSectionHeader("Native CLI commands")
                            .padding(.horizontal, 5)
                        ForEach(Array(ops.enumerated()), id: \.element.id) { idx, op in
                            let isSelected = selectedIdx == opsOffset + idx
                            Button {
                                store.commandQuery = ""
                                store.commandStartersOpen = false
                                store.commandSelectedIndex = nil
                                store.present(.operation(NativeRequest(op)))
                            } label: {
                                HStack(spacing: 6) {
                                    SBTag(text: op.group.uppercased())
                                    Text(op.title)
                                        .font(SBFont.bodyMedium)
                                        .foregroundStyle(Color.sbInk)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("container " + op.id)
                                        .font(SBFont.monoSmall)
                                        .foregroundStyle(Color.sbInk2)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6).frame(height: 26)
                                .contentShape(.rect)
                            }
                            .buttonStyle(DropdownRowButtonStyle(selected: isSelected))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(8)
            .frame(width: 480)
            .sbGlassSurface(
                in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                fallbackFill: .sbSurface,
                fallbackStroke: .sbBorder
            )
            .shadow(color: Color.sbShadow, radius: 20, y: 10)
            .accessibilityIdentifier("header.commandDropdown")
        }
    }

    private func parsedCard(_ parsed: SwitchboardCommandParser.Parsed, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let activate: () -> Void = {
            if parsed.action == .noClusters {
                store.commandQuery = ""
                store.commandStartersOpen = false
                store.commandSelectedIndex = nil
                store.present(.createCluster)
            } else {
                store.executeCommand(parsed)
            }
        }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if parsed.isWarning {
                    SBStatusGlyph(status: .warn, size: 8.5, decorative: true)
                }
                Text(parsed.title)
                    .font(SBFont.bodySemibold)
                    .foregroundStyle(parsed.isWarning ? Color.sbWarn : Color.sbInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Button(parsed.buttonLabel, action: activate)
                    .buttonStyle(SBButtonStyle(tone: (parsed.action == .noClusters || parsed.requiresConfirmation) ? .normal : .primary, compact: true))
            }
            if !parsed.cliPreview.isEmpty {
                SBCommandTokensView(tokens: SwitchboardCommandTokens.split(parsed.cliPreview))
            }
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 7)
        .background(selected ? Color.sbSelected : Color.sbWell, in: shape)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.sbAccent).frame(width: 3)
        }
        .clipShape(shape)
        .sbRowTap(cornerRadius: 5, activate)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func startersList(starters: [(phrase: String, cli: String)], offset: Int, selectedIdx: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                SBSectionHeader("Run a command or filter any resource")
                Spacer()
                Button("All \(NativeOperation.all.count) CLI") {
                    store.commandStartersOpen = false
                    store.commandSelectedIndex = nil
                    store.present(.catalog)
                }
                .buttonStyle(SBButtonStyle(tone: .ghost, compact: true))
            }
            .padding(.horizontal, 4)

            ForEach(Array(starters.enumerated()), id: \.element.phrase) { idx, s in
                let isSelected = selectedIdx == offset + idx
                Button {
                    store.commandQuery = s.phrase
                    store.commandStartersOpen = false
                    store.commandDropdownDismissed = false
                    store.commandSelectedIndex = 0
                    store.commandFocusRequest += 1
                } label: {
                    HStack(spacing: 8) {
                        Text(s.phrase)
                            .font(SBFont.mono)
                            .foregroundStyle(Color.sbInk)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text("$ " + s.cli)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbAccent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 6).frame(height: 26)
                    .contentShape(.rect)
                }
                .buttonStyle(DropdownRowButtonStyle(selected: isSelected))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func resourceRow(_ hit: CommandDropdownSearch.ResourceHit, selected: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                store.focus(hit.id, forceTrace: true)
            } label: {
                HStack(spacing: 6) {
                    SBIcon(kind: hit.icon, size: 12, color: .sbInk2)
                    SBTag(text: hit.id.code)
                    Text(hit.name)
                        .font(SBFont.rowName)
                        .foregroundStyle(Color.sbInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if hit.isBad {
                        SBStatusGlyph(status: .bad, size: 8, decorative: true)
                    }
                    Text(hit.meta)
                        .font(SBFont.secondary.monospacedDigit())
                        .foregroundStyle(hit.isBad ? Color.sbBad : Color.sbInk2)
                        .lineLimit(1)
                }
                .padding(.horizontal, 5).frame(height: 26)
                .contentShape(.rect)
            }
            .buttonStyle(DropdownRowButtonStyle(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])

            if let port = hit.port, let url = hit.portURL {
                Button("\(port) ↗") {
                    store.commandQuery = ""
                    store.commandStartersOpen = false
                    store.openPort(url, for: hit.id)
                }
                .buttonStyle(SBButtonStyle(tone: .plug, compact: true))
            }
            if hit.canLogs {
                Button("Logs") { store.focus(hit.id, subTab: .logsExec, forceTrace: true) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
            if hit.canShell {
                Button("Shell") {
                    store.focus(hit.id, subTab: .logsExec, rememberSubTab: false, forceTrace: true)
                    if case .container(let id) = hit.id, let c = store.containers.first(where: { $0.id == id }) {
                        store.openShell(c)
                    } else if case .clusterNode(_, let node) = hit.id {
                        store.openNodeShell(node)
                    } else if case .machine(let name) = hit.id {
                        store.openMachineInTerminal(name)
                    }
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
        .sbRowTap { store.focus(hit.id, forceTrace: true) }
    }
}

private struct DropdownRowButtonStyle: ButtonStyle {
    var selected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        HoverView(configuration: configuration, selected: selected)
    }
    private struct HoverView: View {
        let configuration: Configuration
        let selected: Bool
        @ViewState<Bool> private var hovering = false
        @Environment(\.isFocused) private var isFocused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
            configuration.label
                .background(
                    selected ? Color.sbSelected : (hovering || configuration.isPressed ? Color.sbHover : Color.clear),
                    in: shape
                )
                .sbFocusRing(isFocused, in: shape)
                .onHover { hovering = $0 }
        }
    }
}

enum CommandDropdownSearch {
    enum DropdownItem {
        case parsed(SwitchboardCommandParser.Parsed)
        case starter(phrase: String, cli: String)
        case resource(ResourceHit)
        case operation(NativeOperation)
    }

    struct ResourceHit: Identifiable {
        let id: SwitchboardResourceID
        let icon: SBIconKind
        let name: String
        let meta: String
        let isBad: Bool
        let port: String?
        let portURL: URL?
        let canLogs: Bool
        let canShell: Bool
    }

    @MainActor
    static func starters(for store: Store) -> [(phrase: String, cli: String)] {
        let firstCtr = store.userContainers.first?.name ?? "web"
        return [
            ("run nginx on 8080:80", "container run --detach --name nginx-8080 --publish 8080:80 nginx"),
            ("logs \(firstCtr)", "container logs -f \(firstCtr)"),
            ("pull alpine:latest", "container image pull alpine:latest"),
            store.recentBuilds.first.map { ("rebuild \($0.tag)", SwitchboardCommandParser.buildPreview($0.options)) }
                ?? ("docker build -t app:dev .", "container build --tag app:dev <project folder>"),
            ("shell \(firstCtr)", "container exec -it \(firstCtr) /bin/sh"),
            ("label:env=prod", "container list --all --label env=prod"),
            ("system df", "container system df"),
            ("kubeconfig", "container cluster write-config")
        ]
    }

    struct Snapshot {
        let parsed: SwitchboardCommandParser.Parsed?
        let starters: [(phrase: String, cli: String)]
        let resources: [ResourceHit]
        /// How many matches the list leaves out.
        let moreResources: Int
        let operations: [NativeOperation]

        var isEmpty: Bool {
            parsed == nil && starters.isEmpty && resources.isEmpty && operations.isEmpty
        }
    }

    @MainActor
    static func snapshot(store: Store) -> Snapshot {
        let q = store.commandQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = q.isEmpty ? nil : store.parsedCommand
        let starters = (store.commandStartersOpen && q.isEmpty) ? starters(for: store) : []
        let matches = q.isEmpty ? [] : matchingResources(query: q, store: store)
        // A label filter is a list the user asked for, so it shows more of it.
        let resources = Array(matches.prefix(ContainerLabelFilter.query(q) == nil ? 6 : 12))
        let operations = q.isEmpty ? [] : matchingOperations(query: q)
        return Snapshot(parsed: parsed, starters: starters, resources: resources, moreResources: matches.count - resources.count, operations: operations)
    }

    @MainActor
    static func entries(store: Store) -> [DropdownItem] {
        let snap = snapshot(store: store)
        var items: [DropdownItem] = []
        if let parsed = snap.parsed {
            items.append(.parsed(parsed))
        }
        items += snap.starters.map { .starter(phrase: $0.phrase, cli: $0.cli) }
        items += snap.resources.map(DropdownItem.resource)
        items += snap.operations.map(DropdownItem.operation)
        return items
    }

    @MainActor
    static func activate(_ item: DropdownItem, store: Store, keepFocus: inout Bool) {
        switch item {
        case .parsed(let parsed):
            keepFocus = false
            if parsed.action == .noClusters {
                store.commandQuery = ""
                store.commandStartersOpen = false
                store.commandSelectedIndex = nil
                store.present(.createCluster)
            } else {
                store.executeCommand(parsed)
            }
        case .starter(let phrase, _):
            store.commandQuery = phrase
            store.commandStartersOpen = false
            store.commandDropdownDismissed = false
            store.commandSelectedIndex = 0
            keepFocus = true
        case .resource(let hit):
            keepFocus = false
            store.focus(hit.id, forceTrace: true)
        case .operation(let op):
            keepFocus = false
            store.commandQuery = ""
            store.commandStartersOpen = false
            store.commandSelectedIndex = nil
            store.present(.operation(NativeRequest(op)))
        }
    }

    @MainActor
    static func matchingResources(query: String, store: Store) -> [ResourceHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var hits: [ResourceHit] = []
        // `label:env=prod` / `-l env`: only containers, matched as `container list --label` does.
        let labelFilters = ContainerLabelFilter.query(query.trimmingCharacters(in: .whitespacesAndNewlines))

        func matches(_ fields: [String]) -> Bool {
            fields.contains { $0.lowercased().contains(q) }
        }

        for c in store.containers {
            let nets = c.details?.networks.map(\.name).joined(separator: " ") ?? "default"
            let ips = c.details?.networks.map(\.address).joined(separator: " ") ?? ""
            let hit = labelFilters.map { ContainerLabelFilter.matches(c.details?.labels ?? [:], all: $0) }
                ?? matches([c.name, c.image, c.state, c.ports, nets, ips, "ctr"])
            if hit {
                let firstPort = c.portMappings.first(where: { $0.url != nil })
                let bad = store.containerIssueText(c) != nil
                hits.append(ResourceHit(
                    id: .container(c.id),
                    icon: c.isBuilder ? .builder : .container,
                    name: c.name,
                    meta: store.liveMetrics[c.id]?.compactLabel ?? c.state,
                    isBad: bad,
                    port: firstPort.map { ":\($0.hostPort)" },
                    portURL: firstPort?.url,
                    canLogs: true,
                    canShell: c.running
                ))
            }
        }

        if labelFilters != nil { return hits }

        for net in store.effectiveNetworks where matches([net.name, net.subnet, "net", "network"]) {
            let count = store.containers(on: net.name).count
            hits.append(ResourceHit(
                id: .network(net.name), icon: .network, name: net.name,
                meta: "\(count) container\(count == 1 ? "" : "s")", isBad: false, port: nil, portURL: nil, canLogs: false, canShell: false
            ))
        }

        if store.engine.isRunning {
            for stack in store.composeStacks where matches([stack.name, "stack", "compose"]) {
                hits.append(ResourceHit(
                    id: .stack(stack.name), icon: .stack, name: stack.name, meta: stack.isDown ? "down" : store.stackCountText(stack),
                    isBad: false, port: nil, portURL: nil, canLogs: !stack.isDown, canShell: false
                ))
            }
        }

        for clu in store.clusters {
            if matches([clu.name, clu.kubernetesVersion, clu.stateText, "clu", "k8s"]) {
                hits.append(ResourceHit(
                    id: .cluster(clu.name), icon: .cluster, name: clu.name, meta: clu.stateText,
                    isBad: clu.state == .degraded, port: nil, portURL: nil, canLogs: true, canShell: false
                ))
            }
            for node in clu.nodes where matches([node.name, clu.name, node.roleText, node.state, "node"]) {
                hits.append(ResourceHit(
                    id: .clusterNode(cluster: clu.name, node: node.name), icon: .node, name: node.name,
                    meta: node.state, isBad: !node.running, port: nil, portURL: nil, canLogs: true, canShell: node.running
                ))
            }
        }

        for vm in store.machines where matches([vm.name, vm.state, vm.ip, "vm", "machine"]) {
            hits.append(ResourceHit(
                id: .machine(vm.name), icon: .machine, name: vm.name, meta: vm.metaSummary,
                isBad: false, port: nil, portURL: nil, canLogs: true, canShell: vm.running
            ))
        }

        for vs in store.volumeSummaries where matches([vs.volume.name, vs.mountSummary, "vol"]) {
            hits.append(ResourceHit(
                id: .volume(vs.volume.name), icon: .volume, name: vs.volume.name, meta: vs.volume.usedLabel,
                isBad: false, port: nil, portURL: nil, canLogs: false, canShell: false
            ))
        }

        for img in store.images where matches([img.reference, img.repository, img.tag, "img"]) {
            hits.append(ResourceHit(
                id: .image(img.reference), icon: .image, name: store.displayName(for: .image(img.reference)),
                meta: img.size, isBad: false, port: nil, portURL: nil, canLogs: false, canShell: false
            ))
        }

        // Names that match come before resources found through an image, a network or a state, whatever their kind.
        let ranked = hits.map { (hit: $0, rank: TextSearch.nameRank($0.name, query: q)) }.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
        return ranked.map(\.element.hit)
    }

    static func matchingOperations(query: String) -> [NativeOperation] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var hits: [NativeOperation] = []
        hits.reserveCapacity(5)
        for op in NativeOperation.all {
            if op.title.localizedCaseInsensitiveContains(q)
                || op.id.localizedCaseInsensitiveContains(q)
                || op.group.localizedCaseInsensitiveContains(q) {
                hits.append(op)
                if hits.count == 5 { break }
            }
        }
        return hits
    }
}

// MARK: - Appearance Segmented Control (Settings)

struct AppearanceSegmentedControl: View {
    var compact: Bool = false
    var inToolbar: Bool = false
    @AppStorage(Preference.appearance) private var appearanceRaw = AppAppearance.system.rawValue
    @Namespace private var appearanceNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        let row = HStack(spacing: 2) {
            ForEach(AppAppearance.allCases) { mode in
                AppearanceSegmentItem(mode: mode, active: current == mode, compact: compact, inToolbar: inToolbar, namespace: appearanceNS) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.20, extraBounce: 0.02)) {
                        appearanceRaw = mode.rawValue
                        mode.apply()
                    }
                }
            }
        }
        Group {
            if inToolbar {
                row
            } else {
                GlassEffectContainer(spacing: 2) { row }
                    .sbSegmentedTrack()
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
        .accessibilityIdentifier(compact ? "header.appearance" : "settings.appearance")
    }
}

private struct AppearanceSegmentItem: View {
    let mode: AppAppearance
    let active: Bool
    let compact: Bool
    var inToolbar: Bool = false
    let namespace: Namespace.ID
    let action: () -> Void
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let cornerRadius: CGFloat = inToolbar ? 10 : 4.5
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: compact ? 3 : 4) {
                Image(systemName: mode.symbol)
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                    .accessibilityHidden(true)
                // The header shows icons only so it fits the 1120 pt minimum window;
                // Settings keeps the labelled control, and the label stays in help and accessibility.
                if !compact {
                    Text(mode.label)
                        .font(SBFont.buttonCompact)
                }
            }
            .foregroundStyle(active || hovering ? Color.sbInk : Color.sbInk2)
            .padding(.horizontal, compact ? 6 : 8)
            .frame(height: compact ? 20 : 22)
            .modifier(SBSegmentThumbModifier(
                active: active,
                hovering: hovering,
                inToolbar: inToolbar,
                shape: shape,
                namespace: namespace,
                id: "sb.appearance.active"
            ))
            .sbFocusRing(isFocused, in: shape)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help("Appearance: \(mode.label)")
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
