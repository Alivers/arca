import SwiftUI
import AppKit

/// Room in the Switchboard header for the window's close, minimize and zoom buttons. The system's own title-bar
/// buttons are moved onto this spot and centred on the header, so they keep their look, hover symbols, key and
/// main states, and zoom menu. They stay in the title bar: copies made with `NSWindow.standardWindowButton(_:for:)`
/// and hosted in the content view draw nothing on macOS 27, which left the header without window buttons.
struct WindowControls: NSViewRepresentable {
    func makeNSView(context: Context) -> ControlsView { ControlsView() }
    func updateNSView(_ view: ControlsView, context: Context) { view.place() }

    final class ControlsView: NSView {
        private static let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        private var observers: [NSObjectProtocol] = []
        private var spacing: CGFloat = 20
        private var buttonSize = NSSize(width: 14, height: 16)
        private var placing = false

        override var intrinsicContentSize: NSSize {
            NSSize(width: buttonSize.width + spacing * CGFloat(Self.types.count - 1), height: buttonSize.height)
        }

        // Clicks between the buttons go to the header's drag area underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            guard let window else { return }
            measure(in: window)
            let center = NotificationCenter.default
            // AppKit lays the title bar out again after these, which puts the buttons back in its corner.
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                         NSWindow.didExitFullScreenNotification, NSWindow.didChangeScreenNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                         NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            if let close = window.standardWindowButton(.closeButton) {
                close.postsFrameChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: close, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            place()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            place()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            place()
        }

        /// Takes the button size and spacing from the system's layout, before the buttons are moved.
        private func measure(in window: NSWindow) {
            guard let close = window.standardWindowButton(.closeButton),
                  let minimize = window.standardWindowButton(.miniaturizeButton) else { return }
            let gap = minimize.frame.minX - close.frame.minX
            if gap > 0 { spacing = gap }
            if close.frame.width > 0 { buttonSize = close.frame.size }
            invalidateIntrinsicContentSize()
        }

        /// Grows the title bar to the header's height around this view's centre and lines the buttons up on it.
        func place() {
            guard !placing, let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let titlebar = close.superview, let container = titlebar.superview,
                  bounds.width > 0 else { return }
            placing = true
            defer { placing = false }
            let spot = convert(bounds, to: nil)
            let windowHeight = window.frame.height
            let height = ((windowHeight - spot.midY) * 2).rounded()
            guard height > 0, height < windowHeight else { return }
            var frame = container.frame
            if frame.height != height || frame.minY != windowHeight - height {
                frame.size.height = height
                frame.origin.y = windowHeight - height
                container.frame = frame
                container.layoutSubtreeIfNeeded()
            }
            let local = titlebar.convert(spot, from: nil)
            for (index, type) in Self.types.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                let origin = NSPoint(x: (local.minX + CGFloat(index) * spacing).rounded(),
                                     y: (local.midY - button.frame.height / 2).rounded())
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
            }
        }
    }
}

/// Empty header space that drags the window; double-click zooms or minimizes per macOS system preference.
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
            .onTapGesture(count: 2) {
                guard let window = NSApp.keyWindow else { return }
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            }
    }
}

/// Keyboard- and multi-select-capable vertical row list styled with Switchboard tokens.
struct SelectableRows<Item: Identifiable, Row: View, MenuContent: View>: View where Item.ID == String {
    let items: [Item]
    @Binding var selection: Set<String>
    var rowHeight: CGFloat = 28
    var onOpen: (Item) -> Void = { _ in }
    var onDelete: (([Item]) -> Void)?
    @ViewBuilder var row: (Item) -> Row
    @ViewBuilder var menu: ([Item]) -> MenuContent
    @FocusState private var focused: Bool
    @ViewState<String?> private var anchor: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(items) { item in
                        let selected = selection.contains(item.id)
                        row(item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .frame(height: rowHeight)
                            .background(selected ? Color.sbSelected : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.sbAccentLine, lineWidth: 1)
                                }
                            }
                            .contentShape(.rect)
                            .gesture(TapGesture().onEnded { click(item) })
                            .simultaneousGesture(TapGesture(count: 2).onEnded { selection = [item.id]; onOpen(item) })
                            .contextMenu { menu(targets(for: item)) }
                            .id(item.id)
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onMoveCommand { direction in move(direction, proxy: proxy) }
            .onKeyPress(.return) {
                guard let item = items.first(where: { selection.contains($0.id) }) else { return .ignored }
                onOpen(item); return .handled
            }
            .onDeleteCommand {
                let chosen = items.filter { selection.contains($0.id) }
                if !chosen.isEmpty { onDelete?(chosen) }
            }
        }
    }

    private func targets(for item: Item) -> [Item] {
        selection.contains(item.id) ? items.filter { selection.contains($0.id) } : [item]
    }

    private func click(_ item: Item) {
        focused = true
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.command) {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
            anchor = item.id
        } else if modifiers.contains(.shift), let anchor, let from = items.firstIndex(where: { $0.id == anchor }),
                  let to = items.firstIndex(where: { $0.id == item.id }) {
            selection = Set(items[min(from, to)...max(from, to)].map(\.id))
        } else {
            selection = [item.id]
            anchor = item.id
        }
    }

    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        guard !items.isEmpty, direction == .up || direction == .down else { return }
        let current = items.lastIndex { selection.contains($0.id) }
        let next: Int
        if let current { next = direction == .up ? max(current - 1, 0) : min(current + 1, items.count - 1) }
        else { next = direction == .up ? items.count - 1 : 0 }
        let id = items[next].id
        selection = [id]; anchor = id
        proxy.scrollTo(id)
    }
}
