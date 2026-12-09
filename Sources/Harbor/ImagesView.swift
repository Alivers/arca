import SwiftUI
import HarborCore

/// Canonical spatial Images stage inside the `Artifacts` lens: multi-select, inline Run & menu, and 1-click jump to Orbit users.
struct SpatialImagesStage: View {
    @Environment(Store.self) private var store
    @Binding var search: String
    @ViewState<Set<String>> private var selection: Set<String> = []

    private var rows: [ImageRow] {
        search.isEmpty ? store.images : store.images.filter { $0.reference.localizedCaseInsensitiveContains(search) }
    }

    private var readProblem: String? { store.imageError ?? store.imageWarning }

    var body: some View {
        if store.images.isEmpty {
            ContentUnavailableView {
                Label(readProblem == nil ? "No Images" : "Could Not Read Images", systemImage: "square.3.layers.3d")
            } description: {
                Text(readProblem ?? "Pull an image such as nginx:alpine or build from a Dockerfile.")
            } actions: {
                HStack(spacing: 10) {
                    Button("Pull Image") { store.present(.pull) }
                        .buttonStyle(OpticalButtonStyle(tone: .primary))
                    Button("Build Image") { store.present(.build(BuildOptions())) }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral))
                }
            }
            .opticalSlab(radius: 16, elevation: .resting)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: search)
                .opticalSlab(radius: 16, elevation: .resting)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let warning = store.imageWarning {
                    Label("Some images could not be read", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.harborTakeover)
                        .help(warning)
                        .padding(.leading, 4)
                }

                SelectableRows(
                    items: rows,
                    selection: $selection,
                    rowHeight: SpatialImageRow.height,
                    onOpen: { image in store.present(.run(RunOptions(image: image.reference))) },
                    onDelete: confirmDelete
                ) { image in
                    SpatialImageRow(image: image) { confirmDelete([image]) }
                } menu: { chosen in
                    if chosen.count == 1, let image = chosen.first {
                        Button("Run Container…") { store.present(.run(RunOptions(image: image.reference))) }
                        Divider()
                        Button("Tag…") { store.present(.tag(image)) }
                        Button("Push…") { confirmPush(image) }
                        Divider()
                        Button("Inspect JSON") { store.inspect(image) }
                        Button("Copy Reference") { store.copy(image.reference) }
                        Divider()
                    }
                    Button(chosen.count > 1 ? "Save \(chosen.count) Images…" : "Save as Archive…") { store.save(chosen) }
                        .disabled(chosen.isEmpty)
                    Divider()
                    Button(chosen.count > 1 ? "Delete \(chosen.count) Images…" : "Delete…", role: .destructive) { confirmDelete(chosen) }
                        .disabled(chosen.isEmpty)
                }
                .huggingGlassPanel(height: 12 + CGFloat(rows.count) * SpatialImageRow.height)
                .onChange(of: store.images.map(\.id)) { _, ids in selection.formIntersection(ids) }
            }
        }
    }

    private func confirmDelete(_ chosen: [ImageRow]) {
        guard !chosen.isEmpty else { return }
        store.confirm(
            title: chosen.count == 1 ? "Delete “\(chosen[0].reference)”?" : "Delete \(chosen.count) images?",
            message: "Containers that still use an image keep it from being deleted.",
            confirmTitle: "Delete",
            destructive: true
        ) { chosen.forEach { store.delete($0) } }
    }

    private func confirmPush(_ image: ImageRow) {
        let host = image.repository.split(separator: "/").first.map(String.init) ?? "the registry"
        store.confirm(
            title: "Push “\(image.reference)”?",
            message: "Uploads the image to \(host). Log in to the registry first if it needs credentials.",
            confirmTitle: "Push",
            destructive: false
        ) { store.push(image) }
    }
}

private struct SpatialImageRow: View {
    static let height: CGFloat = 58
    @Environment(Store.self) private var store
    let image: ImageRow
    let onDelete: () -> Void

    var body: some View {
        let busy = store.isBusy("image " + image.reference)
        let users = store.containers.filter { ImageReference.sameImage($0.image, image.reference) }
        let display = ImageReference.displayParts(image.reference, digest: image.digest)

        HStack(spacing: 12) {
            RowIcon(systemName: "square.3.layers.3d", active: !users.isEmpty)
                .symbolEffect(.pulse, isActive: busy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(display.name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !display.badge.isEmpty {
                        Text(display.badge)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.harborSub.opacity(0.14), in: .capsule)
                    }
                }
                .help(image.reference)

                HStack(spacing: 8) {
                    if !display.isDigestBadge && !image.digest.isEmpty {
                        Text(ImageReference.shortDigest(image.digest))
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                    }
                    if let registry = display.registry {
                        Text(registry)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                    }
                    if let created = image.created {
                        Text("Created \(created, format: .relative(presentation: .named))")
                            .help(created.formatted())
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(Color.harborSub)
            }
            .layoutPriority(1)

            Spacer(minLength: 12)

            if let firstUser = users.first {
                Button {
                    store.activeLens = .orbit
                    store.selectedOrbitTarget = firstUser.id
                } label: {
                    Text(users.count == 1 ? "In use · \(firstUser.name)" : "Used by \(users.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.harborLive)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Color.harborLive.opacity(0.16), in: .capsule)
                }
                .buttonStyle(.plain)
                .help("Focus container in Orbit: " + users.map(\.name).joined(separator: ", "))
            }

            Text(image.size)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.harborSub)

            if busy {
                ProgressView().controlSize(.small).frame(width: 58)
            } else {
                HStack(spacing: 5) {
                    Button("Run") { store.present(.run(RunOptions(image: image.reference))) }
                        .buttonStyle(MiniButtonStyle())
                    Menu {
                        Button("Tag…") { store.present(.tag(image)) }
                        Button("Inspect JSON") { store.inspect(image) }
                        Button("Copy Reference") { store.copy(image.reference) }
                        Button("Save Archive…") { store.save([image]) }
                        Divider()
                        Button("Delete…", role: .destructive) { onDelete() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 18)
                    }
                    .menuStyle(.button)
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .menuIndicator(.hidden)
                }
            }
        }
    }
}

struct PullImageSheet: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var reference = ""
    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SpatialFieldRow("Reference") {
                    SpatialTextField("nginx:alpine or registry.example.com/team/app:tag", text: $reference, monospaced: true)
                        .onSubmit(pull)
                }
                Text("The pull runs in the background; live progress appears in the top-right Activity pill.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.harborSub)
            }
            .spatialWell(radius: 12, padding: 14)
            .padding(18)

            Spacer(minLength: 0)
            Divider().opacity(0.24)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", role: .cancel) { store.dismissSheet() }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                    .keyboardShortcut(.cancelAction)
                Button("Pull", action: pull)
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ImageReference.isValid(trimmed))
            }
            .padding(14)
        }
    }
    private func pull() {
        guard ImageReference.isValid(trimmed) else { return }
        store.pull(trimmed); store.dismissSheet()
    }
}
