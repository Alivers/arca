import SwiftUI
import HarborCore

/// Second top-level lens: cold artifacts, heavy environments and system tooling, differentiated by physical archetype
/// rather than a uniform grid of identical cards.
struct LibraryView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<String> private var imageSearch = ""

    private var filteredImages: [ImageRow] {
        imageSearch.isEmpty ? store.images : store.images.filter { $0.reference.localizedCaseInsensitiveContains(imageSearch) }
    }

    var body: some View {
        Group {
            if let focus = store.libraryFocus {
                focusedDetail(focus)
            } else {
                overview
            }
        }
    }

    private func focusedDetail(_ focus: LibraryFocus) -> some View {
        Group {
            switch focus {
            case .engine: EngineView()
            case .commands: CatalogView()
            case .images: ImagesView()
            case .networks, .volumes, .build, .machines, .kubernetes, .registries:
                ResourceView(page: focus.page).id(focus.page)
            }
        }
        .environment(\.libraryBack, { store.libraryFocus = nil })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var overview: some View {
        VStack(spacing: 12) {
            // Main 2-column differentiated inventory:
            // Left: OCI Images layered catalog (high-frequency artifacts)
            // Right: Hardware Chassis (Linux Machines & Kubernetes) + Volumes/Networks mirroring Orbit's visual language
            HStack(alignment: .top, spacing: 14) {
                imagesCatalog
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 12) {
                    environmentsChassis
                    dataAndMeshPair
                        .frame(maxHeight: .infinity)
                }
                .frame(width: 410)
                .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom System Instrument Shelf (Builder / Registries / Engine / All 67 CLI)
            utilityRail
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.overview")
    }

    // MARK: 1. OCI Images Layered Catalog

    private var imagesCatalog: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text("OCI Images").font(.system(size: 14, weight: .bold))
                        Text("\(store.images.count) local")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                    }
                    if let warning = store.imageWarning {
                        Text(warning).font(.system(size: 10)).foregroundStyle(Color.harborTakeover).lineLimit(1)
                    }
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(Color.harborSub)
                    TextField("Filter images…", text: $imageSearch)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: 110)
                    if !imageSearch.isEmpty {
                        Button { imageSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.harborSub)
                        }
                        .buttonStyle(.plain)
                        .help("Clear image filter")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.black.opacity(scheme == .dark ? 0.28 : 0.05), in: .capsule)

                Button("Pull") { store.present(.pull) }
                    .buttonStyle(MiniButtonStyle())
                    .disabled(!store.engine.isRunning)
                    .accessibilityIdentifier("library.images.pull")
                Button("Build") { store.present(.build(BuildOptions())) }
                    .buttonStyle(MiniButtonStyle())
                    .disabled(!store.engine.isRunning)
                    .accessibilityIdentifier("library.images.build")
                Button { store.libraryFocus = .images } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 15)
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                .help("Open full Images manager")
                .accessibilityIdentifier("library.images.expand")
            }

            if !store.engine.isRunning {
                ContentUnavailableView {
                    Label("Engine Not Running", systemImage: "square.3.layers.3d")
                } description: {
                    Text("Start Apple Container to inspect and pull local OCI images.")
                } actions: {
                    Button("Set Up Engine") { store.libraryFocus = .engine }
                        .buttonStyle(OpticalButtonStyle(tone: .primary))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredImages.isEmpty {
                ContentUnavailableView {
                    Label("No Images", systemImage: "square.3.layers.3d")
                } description: {
                    Text(imageSearch.isEmpty ? "Pull or build an OCI image to populate the catalog." : "No images match “\(imageSearch)”.")
                } actions: {
                    if imageSearch.isEmpty {
                        Button("Pull Image") { store.present(.pull) }
                            .buttonStyle(OpticalButtonStyle(tone: .primary))
                    } else {
                        Button("Clear Filter") { imageSearch = "" }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredImages) { image in
                            ImageLayerCard(image: image) { chosen in
                                store.confirm(
                                    title: "Delete “\(chosen.reference)”?",
                                    message: "Containers that still use an image keep it from being deleted.",
                                    confirmTitle: "Delete",
                                    destructive: true
                                ) { store.delete(chosen) }
                            }
                        }
                    }
                    .padding(.trailing, 2)
                }
                .scrollIndicators(.automatic)
            }
        }
        .padding(14)
        .opticalSlab(radius: 16, elevation: .resting)
    }

    // MARK: 2. Heavy Environments Hardware Chassis (Linux Machines & Kubernetes)

    private var environmentsChassis: some View {
        let machineCount = tableRowCount(for: ["machine", "list"])
        let clusterCount = tableRowCount(for: ["cluster", "list"])
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Environments").font(.system(size: 13, weight: .bold))
                Text("VM & Cluster").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.harborSub)
                Spacer()
                Text("CHASSIS")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.white.opacity(scheme == .dark ? 0.08 : 0.6), in: .capsule)
            }

            chassisModule(
                title: "Linux Machines",
                specs: machineCount > 0 ? "\(machineCount) CONFIGURED · ARM64 VIRTUALIZATION" : "ISOLATED LINUX VM · HOME MOUNT OFF BY DEFAULT",
                actionTitle: "Manage",
                identifier: "library.chassis.machines"
            ) { store.libraryFocus = .machines }

            chassisModule(
                title: "Kubernetes Clusters",
                specs: clusterCount > 0 ? "\(clusterCount) CLUSTER\(clusterCount == 1 ? "" : "S") · LOCAL KUBECONFIG" : "EXPERIMENTAL · SHARED IMAGE STORE READY",
                actionTitle: "Manage",
                identifier: "library.chassis.kubernetes"
            ) { store.libraryFocus = .kubernetes }
        }
        .padding(13)
        .opticalChassis(radius: 15)
    }

    private func chassisModule(title: String, specs: String, actionTitle: String, identifier: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.harborInk)
                Text(specs).font(.system(size: 9, design: .monospaced)).foregroundStyle(Color.harborSub).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .buttonStyle(MiniButtonStyle())
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.black.opacity(scheme == .dark ? 0.26 : 0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(scheme == .dark ? 0.10 : 0.65), lineWidth: 0.8) }
    }

    // MARK: 3. Volumes (Stacked Platter) & Networks (Bus Rail) Matching Orbit Metaphors

    private var dataAndMeshPair: some View {
        let volumes = parsedNames(for: ["volume", "list"])
        let networks = parsedNames(for: ["network", "list"])
        let dark = scheme == .dark

        return HStack(spacing: 11) {
            // Volumes — Stacked Platter style
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("VOLUMES · \(volumes.count)")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(Color.harborSub)
                    Spacer()
                    Button { store.present(.createVolume) } label: { Image(systemName: "plus").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        .disabled(!store.engine.isRunning).help("Create Volume")
                }
                if volumes.isEmpty {
                    Text("No named volumes").font(.system(size: 10.5)).foregroundStyle(Color.harborSub)
                } else {
                    ForEach(volumes.prefix(4), id: \.self) { name in
                        let resID = "vol:\(name)"
                        let refs = store.topology.dependents(ofResource: resID).count
                        Button {
                            if store.topology.resource(id: resID) != nil {
                                store.activeLens = .orbit
                                store.libraryFocus = nil
                                store.selectedOrbitTarget = resID
                            } else {
                                store.libraryFocus = .volumes
                            }
                        } label: {
                            HStack {
                                Text(name).font(.system(size: 11, weight: .semibold, design: .monospaced)).lineLimit(1)
                                Spacer()
                                if refs > 0 {
                                    Text("\(refs) ref").font(.system(size: 9, design: .monospaced)).foregroundStyle(Color.harborSub)
                                }
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .opticalHoverPill(cornerRadius: 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
                Button("All Volumes →") { store.libraryFocus = .volumes }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .accessibilityIdentifier("library.volumes.open")
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(dark ? Color(hex: 0x1A1F2E).opacity(0.82) : Color.white.opacity(0.80), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(dark ? 0.24 : 0.92), lineWidth: 1) }
            .background {
                let s = RoundedRectangle(cornerRadius: 12, style: .continuous)
                ZStack {
                    s.fill(dark ? Color(hex: 0x121622) : Color(hex: 0xDDE5F2)).padding(.horizontal, 6).offset(y: 7)
                    s.fill(dark ? Color(hex: 0x161B29) : Color(hex: 0xE7EDF8)).padding(.horizontal, 3).offset(y: 3.5)
                }
                .allowsHitTesting(false)
            }
            .padding(.bottom, 7)

            // Networks — Cyan Bus Spine style
            let busShape = UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, bottomTrailingRadius: 13, topTrailingRadius: 13, style: .continuous)
            HStack(spacing: 0) {
                Rectangle().fill(Color.harborBus).frame(width: 4)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("NETWORKS · \(networks.count)")
                            .font(.system(size: 8.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Color.harborBus)
                        Spacer()
                        Button { store.present(.createNetwork) } label: { Image(systemName: "plus").font(.system(size: 10, weight: .bold)) }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            .disabled(!store.engine.isRunning).help("Create Network")
                    }
                    if networks.isEmpty {
                        Text("Default bridge").font(.system(size: 10.5)).foregroundStyle(Color.harborSub)
                    } else {
                        ForEach(networks.prefix(4), id: \.self) { name in
                            let resID = "net:\(name)"
                            let refs = store.topology.dependents(ofResource: resID).count
                            Button {
                                if store.topology.resource(id: resID) != nil {
                                    store.activeLens = .orbit
                                    store.libraryFocus = nil
                                    store.selectedOrbitTarget = resID
                                } else {
                                    store.libraryFocus = .networks
                                }
                            } label: {
                                HStack {
                                    Text(name).font(.system(size: 11, weight: .semibold, design: .monospaced)).lineLimit(1)
                                    Spacer()
                                    if refs > 0 {
                                        Text("\(refs)").font(.system(size: 9, design: .monospaced)).foregroundStyle(Color.harborBus)
                                    }
                                }
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .opticalHoverPill(cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("All Networks →") { store.libraryFocus = .networks }
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        .accessibilityIdentifier("library.networks.open")
                }
                .padding(11)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                LinearGradient(
                    colors: [Color.harborBus.opacity(dark ? 0.14 : 0.10), dark ? Color(hex: 0x161A26).opacity(0.75) : Color.white.opacity(0.78)],
                    startPoint: .leading, endPoint: .trailing
                ),
                in: busShape
            )
            .clipShape(busShape)
            .overlay { busShape.strokeBorder(Color.harborBus.opacity(0.35), lineWidth: 1) }
            .padding(.bottom, 7)
        }
    }

    // MARK: 4. Bottom System Instrument Rail

    private var utilityRail: some View {
        HStack(spacing: 8) {
            railItem(icon: "hammer", title: "Builder", detail: store.listing(["builder", "status"]) == nil ? "status" : "ready", id: "library.rail.builder") {
                store.libraryFocus = .build
            }
            railItem(icon: "server.rack", title: "Registries", detail: "\(tableRowCount(for: ["registry", "list"])) active", id: "library.rail.registries") {
                store.libraryFocus = .registries
            }
            railItem(icon: "cpu", title: "Engine", detail: store.installedVersion ?? (store.engine.isRunning ? "running" : "setup"), id: "library.rail.engine") {
                store.libraryFocus = .engine
            }
            railItem(icon: "terminal", title: "All \(NativeOperation.all.count) CLI", detail: "catalog", id: "library.rail.commands") {
                store.libraryFocus = .commands
            }
        }
        .padding(6)
        .opticalSlab(radius: 14, elevation: .resting)
    }

    private func railItem(icon: String, title: String, detail: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.harborInk.opacity(0.82))
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.harborInk).lineLimit(1)
                Text(detail).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.harborSub).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color.harborSub.opacity(0.85))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 22)
        }
        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
        .accessibilityIdentifier(id)
    }

    private func parsedNames(for args: [String]) -> [String] {
        guard let raw = store.listing(args), let table = TextTable.parse(raw) else { return [] }
        return table.rows.compactMap(\.first).filter { !$0.isEmpty }
    }

    private func tableRowCount(for args: [String]) -> Int {
        parsedNames(for: args).count
    }
}

/// OCI image row with compact repository + tag/digest pill formatting and zero-hover Run / Menu actions.
private struct ImageLayerCard: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let image: ImageRow
    let onDelete: (ImageRow) -> Void

    var body: some View {
        let busy = store.isBusy("image " + image.reference)
        let display = ImageReference.displayParts(image.reference, digest: image.digest)
        let users = store.containers.filter { ImageReference.sameImage($0.image, image.reference) }
        let subtitleParts = [
            image.size,
            (!display.isDigestBadge && !image.digest.isEmpty) ? ImageReference.shortDigest(image.digest) : nil,
            display.registry
        ].compactMap { $0 }.filter { !$0.isEmpty }

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(display.name)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.harborInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !display.badge.isEmpty {
                        Text(display.badge)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.harborSub.opacity(0.14), in: .capsule)
                            .lineLimit(1)
                    }
                    if !users.isEmpty {
                        Text(users.count == 1 ? "In use" : "\(users.count) in use")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.harborLive)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.harborLive.opacity(0.16), in: .capsule)
                            .help(users.map(\.name).joined(separator: ", "))
                    }
                }
                .help(image.reference)
                Text(subtitleParts.joined(separator: " · "))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Button("Run") { store.present(.run(RunOptions(image: image.reference))) }
                    .buttonStyle(MiniButtonStyle())
                    .accessibilityIdentifier("library.image.run.\(image.reference)")
                Menu {
                    Button("Tag…") { store.present(.tag(image)) }
                    Button("Inspect JSON") { store.inspect(image) }
                    Button("Copy Reference") { store.copy(image.reference) }
                    Button("Save Archive…") { store.save([image]) }
                    Divider()
                    Button("Delete…", role: .destructive) { onDelete(image) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(width: 22, height: 16)
                }
                .menuStyle(.button)
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                .menuIndicator(.hidden)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(Color.black.opacity(scheme == .dark ? 0.28 : 0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(scheme == .dark ? 0.10 : 0.7), lineWidth: 0.8) }
    }
}
