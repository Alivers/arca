import SwiftUI
import AppKit

// MARK: - Confirmation Sheet

/// Presents `store.confirmation` as a window sheet. `active` is false on the window while another sheet is up,
/// so the confirmation attaches to that sheet instead.
struct ConfirmationSheetModifier: ViewModifier {
    @Environment(Store.self) private var store
    let active: Bool

    func body(content: Content) -> some View {
        // Only clear the request this sheet was shown for, so a follow-up confirmation raised by the
        // action survives SwiftUI writing `nil` back after the sheet closes.
        let shownID = store.confirmation?.id
        let item = Binding<ConfirmationRequest?>(
            get: { active ? store.confirmation : nil },
            set: { request in
                if request == nil, let shownID, store.confirmation?.id == shownID { store.dismissConfirmation() }
            }
        )
        content.sheet(item: item) { request in
            ConfirmationSheet(
                request: request,
                onCancel: {
                    if store.confirmation?.id == request.id { store.dismissConfirmation() }
                },
                onConfirm: { action in
                    if store.confirmation?.id == request.id { store.dismissConfirmation() }
                    action()
                }
            )
        }
    }
}

/// One layout for every confirmation: title, the affected items one per line, one short line on what happens,
/// the exact command in small type, then Cancel and the action. Destructive confirms make Cancel the default
/// (Return) and keep the action button neutral, never red.
struct ConfirmationSheet: View {
    let request: ConfirmationRequest
    let onCancel: () -> Void
    /// Closes the sheet and runs the chosen action (the request's own or its alternate).
    let onConfirm: (@MainActor () -> Void) -> Void

    /// Rows shown before the list scrolls.
    private static let visibleRows = 8
    private static let rowHeight: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title)
                .font(.headline)
                .foregroundStyle(Color.sbInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if !request.groups.isEmpty {
                itemList
            }

            if !request.message.isEmpty {
                Text(request.message)
                    .font(SBFont.body)
                    .foregroundStyle(Color.sbInk2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !request.commands.isEmpty {
                commandLines
            }

            buttons
                .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .background {
            // Esc always cancels, also when Cancel holds Return.
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("confirmation.sheet")
    }

    // MARK: Items

    private var rowCount: Int {
        let titled = request.groups.count > 1 ? request.groups.filter { $0.title != nil }.count : 0
        return request.groups.reduce(0) { $0 + $1.items.count } + titled
    }

    @ViewBuilder
    private var itemList: some View {
        let list = VStack(alignment: .leading, spacing: 0) {
            let showTitles = request.groups.count > 1
            ForEach(Array(request.groups.enumerated()), id: \.element.id) { groupIndex, group in
                if showTitles, let title = group.title {
                    HStack(spacing: 6) {
                        SBSectionHeader(title)
                        Spacer(minLength: 4)
                        Text("\(group.items.count)")
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.rowHeight)
                    .overlay(alignment: .top) {
                        if groupIndex > 0 { Rectangle().fill(Color.sbHairline).frame(height: 1) }
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                    row(item)
                        .overlay(alignment: .top) {
                            if index > 0 {
                                Rectangle().fill(Color.sbHairline).frame(height: 1).padding(.leading, 34)
                            } else if groupIndex > 0 && !(showTitles && group.title != nil) {
                                Rectangle().fill(Color.sbHairline).frame(height: 1)
                            }
                        }
                }
            }
        }
        .padding(.vertical, 2)

        Group {
            if rowCount > Self.visibleRows {
                // Half a row shows past the edge, so the list reads as scrollable. `.never`, not `.hidden`:
                // with a mouse attached macOS keeps a legacy scroller gutter for `.hidden`.
                ScrollView { list.frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollIndicators(.never)
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .frame(height: CGFloat(Self.visibleRows) * Self.rowHeight + Self.rowHeight / 2)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1)
        }
    }

    private func row(_ item: ConfirmItem) -> some View {
        HStack(alignment: item.monospaced ? .firstTextBaseline : .center, spacing: 8) {
            Image(systemName: item.symbol)
                .font(.system(size: 11))
                .foregroundStyle(Color.sbInk2)
                .frame(width: 16)
                .accessibilityHidden(true)
            if item.monospaced {
                Text(item.name)
                    .font(SBFont.mono)
                    .foregroundStyle(Color.sbInk)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 5)
            } else {
                Text(item.name)
                    .font(SBFont.bodyMedium)
                    .foregroundStyle(Color.sbInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // A long image reference shortens before the name does.
                    .layoutPriority(1)
                    .help(item.name)
            }
            Spacer(minLength: 8)
            if let detail = item.detail, !detail.isEmpty {
                Text(detail)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: Self.rowHeight)
        .accessibilityElement(children: .combine)
    }

    // MARK: Command

    /// One line per command with a hanging indent past the `$`, so a wrapped argument list never reads as a new command.
    private var commandLines: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(request.commands.enumerated()), id: \.offset) { _, command in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("$").accessibilityHidden(true)
                    Text(command)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(command)
                }
            }
        }
        .font(SBFont.monoSmall)
        .foregroundStyle(Color.sbInk2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Command: " + request.commands.joined(separator: ", then "))
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack(spacing: 8) {
            if let alternate = request.alternate {
                Button { onConfirm(alternate.action) } label: { Text(alternate.title).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            if request.destructive {
                Button(action: onCancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button { onConfirm(request.action) } label: { Text(request.confirmTitle).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            } else {
                Button(action: onCancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { onConfirm(request.action) } label: { Text(request.confirmTitle).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .buttonBorderShape(.capsule)
    }
}
