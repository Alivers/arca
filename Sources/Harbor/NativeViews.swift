import SwiftUI
import AppKit
import HarborCore

extension Page {
    /// The read-only listing at the top of a resource stage.
    var listing: [String] { switch self {
    case .build: ["builder", "status"]; case .networks: ["network", "list"]; case .volumes: ["volume", "list"]
    case .machines: ["machine", "list"]; case .kubernetes: ["cluster", "list"]; case .registries: ["registry", "list"]
    default: []
    } }
    /// Catalog commands that act on one listed resource, named by the table's first column.
    /// Each one's example must end with the resource name (see `NativeOperation.example(naming:)`).
    var rowActions: [String] { switch self {
    case .networks: ["network inspect", "network delete"]
    case .volumes: ["volume inspect", "volume delete"]
    case .machines: ["machine inspect", "machine logs", "machine set-default", "machine stop", "machine delete"]
    case .kubernetes: ["cluster write-config", "cluster delete"]
    case .registries: ["registry logout"]
    default: []
    } }
    var note: String? { switch self {
    case .kubernetes: "Kubernetes is an experimental plugin. Creating a cluster pulls node images and adds it to ~/.kube/config; deleting one can leave kubectl with no current context. There is no cluster start; Harbor never creates clusters on its own. To use local images without a registry, enable Share local image store when creating a cluster."
    case .machines: "A machine is much less isolated than a container: it mounts your home folder read-write by default, can use your SSH agent, runs with every Linux capability and gives its user passwordless sudo. Create machines only from images you trust. The example uses --home-mount none."
    default: nil
    } }
}

extension NativeOperation {
    var symbol: String { switch path.last ?? "" {
    case "list", "df": "list.bullet"; case "inspect", "status", "version", "property": "info.circle"
    case "create", "run": "plus.circle"; case "delete", "prune", "clean": "trash"
    case "start": "play.circle"; case "stop", "kill": "stop.circle"; case "logs": "text.alignleft"
    case "login": "person.badge.key"; case "logout": "rectangle.portrait.and.arrow.right"
    case "pull", "load": "arrow.down.circle"; case "push", "save", "export": "arrow.up.circle"
    case "build": "hammer"; case "exec": "terminal"; case "copy": "doc.on.doc"; case "tag": "tag"
    default: "chevron.left.forwardslash.chevron.right"
    } }
}

/// Spatial resource stage used inside `Artifacts` and `Machines` lenses: parsed CLI table with Orbit dependency links + native command tiles.
struct SpatialResourceStage: View {
    @Environment(Store.self) private var store
    let page: Page
    var forceClusterNodes: Bool = false
    @ViewState<String?> private var failure: String?

    private var listingArguments: [String] {
        page == .kubernetes && forceClusterNodes ? ["cluster", "list", "--nodes"] : page.listing
    }

    private var output: String? { store.listing(listingArguments) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            listingCard
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(page.group ?? page.title) Operations")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("container " + listingArguments.joined(separator: " "))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                    ForEach(NativeOperation.operations(in: page.group ?? "")) {
                        OperationTile(operation: $0)
                    }
                }
                if let note = page.note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.harborSub)
                }
            }
            .card()
        }
        .paneScroll()
        .task(id: "\(store.changeCount) \(store.engine.isRunning) \(listingArguments.joined(separator: "_"))") {
            await load()
        }
    }

    @ViewBuilder
    private var listingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.harborTakeover)
                    .textSelection(.enabled)
                    .lineLimit(6)
                Text("A stopped engine, an older CLI or a missing plugin can cause this.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.harborSub)
            } else if let output {
                if let table = TextTable.parse(output) {
                    if table.rows.isEmpty {
                        Text("Nothing configured yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.harborSub)
                    } else {
                        ResourceTable(
                            page: page,
                            table: table,
                            actions: page.rowActions.compactMap(NativeOperation.named),
                            usedBy: usedBy
                        )
                    }
                } else {
                    ScrollView(.horizontal) {
                        Text(output.isEmpty ? "No output." : output)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 110)
            }
        }
        .card()
        .animation(.smooth, value: output)
    }

    private var usedBy: ((String) -> [ContainerRow])? {
        let containers = store.containers
        switch page {
        case .volumes:
            return { name in containers.filter { $0.details?.volumeNames.contains(name) == true } }
        case .networks:
            return { name in containers.filter { $0.details?.networks.contains(where: { $0.name == name }) == true } }
        default:
            return nil
        }
    }

    private func load() async {
        do { try await store.readListing(listingArguments); failure = nil }
        catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct ResourceTable: View {
    @Environment(Store.self) private var store
    let page: Page
    let table: TextTable
    let actions: [NativeOperation]
    var usedBy: ((String) -> [ContainerRow])?

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
            GridRow {
                ForEach(table.columns.indices, id: \.self) { i in
                    Text(table.columns[i].capitalized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.harborSub)
                }
                if usedBy != nil {
                    Text("Used By")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.harborSub)
                }
            }
            PaneDivider().padding(.horizontal, -14)
            ForEach(table.rows.indices, id: \.self) { r in
                let resourceName = table.rows[r].first ?? ""
                GridRow {
                    ForEach(table.columns.indices, id: \.self) { i in
                        Text(table.rows[r][i])
                            .font(.system(size: 12, weight: i == 0 ? .semibold : .regular, design: i == 0 ? .monospaced : .default))
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    if let usedBy {
                        let users = usedBy(resourceName)
                        if users.isEmpty {
                            Text("—").font(.system(size: 12)).foregroundStyle(Color.harborSub)
                        } else {
                            Button {
                                let resID = page == .volumes ? "vol:\(resourceName)" : "net:\(resourceName)"
                                store.activeLens = .orbit
                                store.selectedOrbitTarget = store.topology.resource(id: resID) != nil ? resID : users[0].id
                            } label: {
                                Text(users.map(\.name).joined(separator: ", "))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.harborLive)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help("Focus in Orbit: " + users.map(\.name).joined(separator: ", "))
                        }
                    }
                    if !actions.isEmpty, !resourceName.isEmpty, r == 0 || table.rows[r - 1].first != resourceName {
                        HStack(spacing: 5) {
                            ForEach(actions) { op in
                                Button(shortVerb(for: op)) {
                                    store.present(.operation(NativeRequest(op, arguments: op.example(naming: resourceName))))
                                }
                                .buttonStyle(OpticalButtonStyle(tone: op.destructive ? .destructive : .neutral, compact: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private func shortVerb(for op: NativeOperation) -> String {
        switch op.path.last ?? "" {
        case "inspect": "Inspect"
        case "delete": "Delete"
        case "logout": "Log Out"
        case "logs": "Logs"
        case "stop": "Stop"
        case "set-default": "Default"
        case "write-config": "kubeconfig"
        default: op.title
        }
    }
}

struct OperationTile: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let operation: NativeOperation
    @ViewState<Bool> private var hovering = false
    var body: some View {
        Button { store.present(.operation(NativeRequest(operation))) } label: {
            HStack(spacing: 10) {
                Image(systemName: operation.symbol)
                    .foregroundStyle(operation.destructive ? Color.harborDanger : Color.harbor)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(operation.title).font(.system(size: 12, weight: .semibold))
                    Text("container " + operation.id)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if operation.admin {
                    Image(systemName: "lock").foregroundStyle(Color.harborSub)
                        .help("Asks for an administrator password in Terminal")
                } else if operation.terminal {
                    Image(systemName: "arrow.up.forward.app").foregroundStyle(Color.harborSub)
                        .help("Opens in Terminal")
                }
            }
            .padding(12)
            .background(Color.white.opacity(scheme == .dark ? (hovering ? 0.10 : 0.05) : (hovering ? 0.72 : 0.48)),
                        in: .rect(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(scheme == .dark ? 0.10 : 0.75))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Every catalog command of a group, as menu items.
struct NativeActionItems: View {
    @Environment(Store.self) private var store
    let group: String
    var body: some View {
        ForEach(NativeOperation.operations(in: group)) { op in
            Button(op.title) { store.present(.operation(NativeRequest(op))) }
        }
    }
}

/// A submenu with every catalog command of a group.
struct NativeActionsMenu: View {
    let group: String
    var body: some View {
        Menu { NativeActionItems(group: group) } label: { Label("Native Actions", systemImage: "terminal") }
            .help("All native \(group.lowercased()) commands")
    }
}

/// Modal catalog of all 67 native commands + custom command launcher.
struct CatalogModalView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @ViewState<String> private var search = ""
    @ViewState<String> private var custom = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(Color.harborSub)
                    TextField("Search \(NativeOperation.all.count) commands…", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.harborSub)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.black.opacity(scheme == .dark ? 0.28 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                HStack(spacing: 6) {
                    Text("container")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.harborSub)
                    TextField("custom args (e.g. system status)", text: $custom)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onSubmit(openCustom)
                    Button("Open", action: openCustom)
                        .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                        .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.black.opacity(scheme == .dark ? 0.28 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .padding(14)

            Divider().opacity(0.22)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(NativeOperation.groups, id: \.self) { group in
                        let ops = NativeOperation.operations(in: group).filter {
                            search.isEmpty || ($0.title + " " + $0.id + " " + group).localizedCaseInsensitiveContains(search)
                        }
                        if !ops.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color.harborSub)
                                    .padding(.horizontal, 6)
                                ForEach(ops) { CatalogRow(operation: $0) }
                            }
                            .spatialWell(radius: 11, padding: 8)
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func openCustom() {
        let text = custom.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        store.present(.operation(NativeRequest(NativeOperation("Custom", "Custom Command", "", text))))
    }
}

private struct CatalogRow: View {
    @Environment(Store.self) private var store
    let operation: NativeOperation
    @ViewState<Bool> private var hovering = false
    var body: some View {
        Button { store.present(.operation(NativeRequest(operation))) } label: {
            HStack(spacing: 10) {
                Image(systemName: operation.symbol)
                    .foregroundStyle(operation.destructive ? Color.harborDanger : Color.harbor)
                    .frame(width: 20)
                Text(operation.title).font(.system(size: 12.5, weight: .medium))
                Spacer()
                Text("container " + operation.id)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.harborSub)
                if operation.admin { Image(systemName: "lock").foregroundStyle(Color.harborSub) }
                else if operation.terminal { Image(systemName: "arrow.up.forward.app").foregroundStyle(Color.harborSub) }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(hovering ? Color.harbor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Edit a native command's arguments, check them against the local help, then run it.
struct NativeOperationSheet: View {
    enum HelpState { case loading, verified, unavailable }
    @Environment(Store.self) private var store
    let request: NativeRequest
    @ViewState<String> private var arguments = ""
    @ViewState<String> private var directory = ""
    @ViewState<String> private var help = ""
    @ViewState<HelpState> private var helpState: HelpState = .loading
    @ViewState<Bool> private var terminal = false
    @ViewState<String?> private var validation: String?
    private var operation: NativeOperation { request.operation }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Arguments").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.harborSub)
                    Spacer()
                    helpBadge
                }
                SpatialTextField("Arguments", text: $arguments, monospaced: true)
                HStack(spacing: 8) {
                    SpatialTextField("Working directory (optional)", text: $directory, monospaced: true)
                    Button("Choose…", action: chooseDirectory)
                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                }
                Toggle("Run in Terminal, for interactive input or streaming logs", isOn: $terminal)
                    .font(.system(size: 12))
                    .disabled(operation.terminal)
                notes
            }
            .spatialWell(radius: 11, padding: 12)

            if let validation {
                Label(validation, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.harborTakeover)
                    .font(.system(size: 12))
            }

            OutputPanel(text: help, source: operation.id, followsEnd: false, placeholder: "Reading local help…", showLineChrome: false)

            HStack(spacing: 10) {
                Button("Copy Command", action: copyCommand)
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                Spacer()
                Button("Cancel", role: .cancel) { store.dismissSheet() }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                    .keyboardShortcut(.cancelAction)
                Button(terminal ? "Open in Terminal" : "Run", action: attempt)
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(helpState != .verified)
            }
        }
        .padding(16)
        .task { arguments = request.arguments; terminal = operation.terminal; await loadHelp() }
        .animation(.smooth, value: validation)
    }

    @ViewBuilder private var helpBadge: some View {
        switch helpState {
        case .loading:
            ProgressView().controlSize(.small)
        case .verified:
            Label("Help verified", systemImage: "checkmark.seal.fill")
                .foregroundStyle(Color.harborLive)
                .font(.system(size: 11.5, weight: .medium))
        case .unavailable:
            HStack(spacing: 8) {
                Label("Not available in this CLI", systemImage: "xmark.seal")
                    .foregroundStyle(Color.harborTakeover)
                    .font(.system(size: 11.5, weight: .medium))
                Button { Task { await loadHelp() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Read the help again")
            }
        }
    }
    @ViewBuilder private var notes: some View {
        if operation.admin {
            Label("Runs with sudo in Terminal, where macOS asks for your password. Harbor never sees it.", systemImage: "lock")
                .font(.system(size: 11)).foregroundStyle(Color.harborSub)
        }
        if operation.path == ["cluster", "create"] || operation.path == ["cluster", "write-config"] {
            Label("Updates your kubeconfig as the official CLI does; check the cluster name.", systemImage: "info.circle")
                .font(.system(size: 11)).foregroundStyle(Color.harborSub)
        }
    }
    private func loadHelp() async {
        helpState = .loading; help = ""
        do {
            let text = try await store.read(operation.path + ["--help"], timeout: 10)
            if NativeHelp.matches(text, path: operation.path) { help = text; helpState = .verified }
            else { help = "The CLI did not return help for this command. Check the version, engine status or plugins.\n\n" + text; helpState = .unavailable }
        } catch {
            help = error.localizedDescription + "\n\nCould not read help for this command. Check the CLI path, version and plugins."
            helpState = .unavailable
        }
    }
    private func makeCommand() throws -> Command {
        var command = store.config.nativeCommand(operation.path + (try ArgumentTokenizer.split(arguments)))
        guard !command.arguments.isEmpty else { throw HarborError.message("Enter a subcommand, for example: system status") }
        let folder = directory.trimmingCharacters(in: .whitespaces)
        if !folder.isEmpty {
            var isDirectory: ObjCBool = false
            guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw HarborError.message("The working directory must be an existing folder, given as an absolute path.")
            }
            command.directory = folder
        }
        return command
    }
    private func copyCommand() {
        do { store.copy(TerminalScript.shellLine(try makeCommand(), admin: operation.admin)); validation = nil }
        catch { validation = error.localizedDescription }
    }
    private func attempt() {
        do { _ = try makeCommand(); validation = nil } catch { validation = error.localizedDescription; return }
        if operation.destructive {
            store.confirm(
                title: "Run “\(operation.title)”?",
                message: "This stops services or deletes resources. Check the names in the arguments.",
                confirmTitle: "Run",
                destructive: true
            ) { execute() }
        } else {
            execute()
        }
    }
    private func execute() {
        guard let command = try? makeCommand() else { return }
        if terminal {
            store.dismissSheet()
            store.openInTerminal(command, admin: operation.admin, title: operation.title)
        } else {
            store.perform(operation.title, command: command, showOutput: true, timeout: 1800)
        }
    }
    private func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }
}
