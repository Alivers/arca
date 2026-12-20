import SwiftUI
import AppKit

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
            .sbFocusRing(focused, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
