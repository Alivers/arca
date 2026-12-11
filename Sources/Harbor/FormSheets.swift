import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HarborCore

/// Shared bottom bar for form sheets: the first problem on the left, Cancel and the action on the right.
struct SheetFooter: View {
    @Environment(Store.self) private var store
    let problem: String?
    var showProblem = true
    let action: String
    let perform: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            if showProblem, let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.harborTakeover)
                    .lineLimit(2)
                    .transition(.opacity)
            }
            Spacer()
            Button("Cancel", role: .cancel) { store.dismissSheet() }
                .buttonStyle(OpticalButtonStyle(tone: .neutral))
                .keyboardShortcut(.cancelAction)
            Button(action, action: perform)
                .buttonStyle(OpticalButtonStyle(tone: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
        }
        .padding(14)
        .animation(.easeOut(duration: 0.16), value: problem)
    }
}

/// Build Image: context folder, Dockerfile, tags and build arguments → `container build`.
struct BuildImageSheet: View {
    typealias Entry = EntryListEditor.Entry
    @Environment(Store.self) private var store
    @ViewState<BuildOptions> private var options: BuildOptions
    @ViewState<[Entry]> private var tags: [Entry]
    @ViewState<[Entry]> private var buildArgs: [Entry] = []

    init(options: BuildOptions) {
        _options = ViewState(initialValue: options)
        let suggested = options.context.isEmpty ? "" : "local/" + URL(fileURLWithPath: options.context).lastPathComponent.lowercased() + ":dev"
        _tags = ViewState(initialValue: [Entry(text: options.tags.first ?? suggested)])
    }

    private var resolved: BuildOptions {
        var result = options
        result.tags = tags.map(\.text); result.buildArgs = buildArgs.map(\.text)
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpatialFormSection(title: "Source", footer: "You can also drop a folder or a Dockerfile directly onto the Harbor window.") {
                        SpatialFieldRow("Context") {
                            HStack(spacing: 8) {
                                Text(options.context.isEmpty ? "No folder chosen" : options.context)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(options.context.isEmpty ? Color.harborSub : Color.harborInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button("Choose…") { choose(folder: true) }
                                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            }
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Dockerfile") {
                            HStack(spacing: 8) {
                                Text(options.dockerfile.isEmpty ? "Dockerfile or Containerfile in context" : options.dockerfile)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(options.dockerfile.isEmpty ? Color.harborSub : Color.harborInk)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                if !options.dockerfile.isEmpty {
                                    Button("Clear") { options.dockerfile = "" }
                                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                }
                                Button("Choose…") { choose(folder: false) }
                                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            }
                        }
                    }

                    SpatialFormSection(title: "Tags") {
                        EntryListEditor(entries: $tags, placeholder: "local/app:dev", addTitle: "Add Tag")
                    }

                    SpatialFormSection(title: "Build Arguments") {
                        EntryListEditor(entries: $buildArgs, placeholder: "KEY=value", addTitle: "Add Build Argument")
                    }

                    SpatialFormSection(title: "Options") {
                        SpatialFieldRow("Target stage") {
                            SpatialTextField("Last stage", text: $options.target, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Platform") {
                            Picker("Platform", selection: $options.platform) {
                                Text("This Mac (linux/arm64)").tag("")
                                Text("linux/amd64").tag("linux/amd64")
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Pull newer base images").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.pull).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Build without cache").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.noCache).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
                .padding(18)
            }

            Divider().opacity(0.24)
            SheetFooter(problem: store.engine.isRunning ? resolved.problem : "Start the engine first.", action: "Build") {
                guard (try? store.build(resolved)) != nil else { return }
                store.dismissSheet()
            }
        }
    }

    private func choose(folder: Bool) {
        let panel = NSOpenPanel()
        panel.title = folder ? "Choose the Build Context" : "Choose a Dockerfile"
        panel.canChooseDirectories = folder; panel.canChooseFiles = !folder
        if !options.context.isEmpty { panel.directoryURL = URL(fileURLWithPath: options.context) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if folder {
            options.context = url.path
            if tags.allSatisfy({ $0.text.isEmpty }) { tags = [Entry(text: "local/" + url.lastPathComponent.lowercased() + ":dev")] }
        } else {
            options.dockerfile = url.path
            if options.context.isEmpty { options.context = url.deletingLastPathComponent().path }
        }
    }
}

/// Tag Image: a second name for an existing image, for example before pushing to a registry.
struct TagImageSheet: View {
    @Environment(Store.self) private var store
    let image: ImageRow
    @ViewState<String> private var target = ""
    private var trimmed: String { target.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var problem: String? {
        if !ImageReference.isNewName(trimmed) { return "Enter a new name, like registry.example.com/team/app:1.0." }
        if trimmed == image.reference { return "The new name is the same as the current one." }
        return nil
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SpatialFieldRow("Current", labelWidth: 88) {
                    Text(image.reference)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                }
                Divider().opacity(0.18)
                SpatialFieldRow("New tag", labelWidth: 88) {
                    SpatialTextField("registry.example.com/team/app:1.0", text: $target, monospaced: true)
                }
                Text("The image keeps its current name too. Push the new name to publish it.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.harborSub)
            }
            .spatialWell(radius: 11, padding: 14)
            .padding(18)

            Spacer(minLength: 0)
            Divider().opacity(0.24)
            SheetFooter(problem: problem, showProblem: !target.isEmpty && target != image.repository + ":", action: "Tag") {
                guard problem == nil else { return }
                store.tag(image, as: trimmed); store.dismissSheet()
            }
        }
        .onAppear { target = image.repository + ":" }
    }
}

/// Commit to Image: a new image from a container's root filesystem (`container commit`).
struct CommitContainerSheet: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<String> private var reference = ""
    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SpatialFieldRow("Container", labelWidth: 88) {
                    Text(container.name)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                }
                Divider().opacity(0.18)
                SpatialFieldRow("Image tag", labelWidth: 88) {
                    SpatialTextField("local/web:snapshot", text: $reference, monospaced: true)
                }
                Text((container.running ? "The container keeps running while a filesystem snapshot is taken. " : "")
                     + "Volumes and mounted folders are not included in the committed image.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.harborSub)
            }
            .spatialWell(radius: 11, padding: 14)
            .padding(18)

            Spacer(minLength: 0)
            Divider().opacity(0.24)
            SheetFooter(problem: ContainerCommit.problem(trimmed), action: "Commit") {
                guard (try? store.commit(container, as: trimmed)) != nil else { return }
                store.dismissSheet()
            }
        }
        .onAppear { reference = ContainerCommit.suggestedReference(for: container.name) }
    }
}

/// Create Cluster: a local Kubernetes cluster from the experimental `cluster` plugin.
struct CreateClusterSheet: View {
    @Environment(Store.self) private var store
    @ViewState<ClusterOptions> private var options = ClusterOptions()
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpatialFormSection(
                        title: "Cluster",
                        footer: options.workerGroups.isEmpty
                            ? "With no workers, the control-plane node runs pods too."
                            : "The control-plane node is tainted, so pods run on the workers."
                    ) {
                        SpatialFieldRow("Name") {
                            SpatialTextField("cluster-dev", text: $options.name, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Share local image store").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.sharedImageStore).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Text(options.sharedImageStore
                             ? ClusterOptions.sharedImageStoreWarning
                             : "Off: nodes pull every image from a registry. On: pods can also run images you build or pull locally, by name.")
                            .font(.system(size: 11))
                            .foregroundStyle(options.sharedImageStore ? Color.harborTakeover : Color.harborSub)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    SpatialFormSection(
                        title: options.workerGroups.isEmpty ? "Node" : "Control Plane",
                        footer: "By default a node gets a quarter of this Mac's cores and memory, at least 2 CPUs and 2 GB."
                    ) {
                        SpatialFieldRow("CPUs") {
                            Stepper(options.cpus == 0 ? "Default" : "\(options.cpus)", value: $options.cpus, in: 0...max(cores, 1))
                            Spacer()
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Memory") {
                            SpatialTextField("Default, or e.g. 8g", text: $options.memory, monospaced: true)
                        }
                    }

                    SpatialFormSection(title: "Workers", footer: workersFooter) {
                        ForEach($options.workerGroups) { $group in
                            let index = options.workerGroups.firstIndex { $0.id == group.id } ?? 0
                            if index > 0 { Divider().opacity(0.18) }
                            HStack(spacing: 10) {
                                Stepper("\(group.count) × ", value: $group.count, in: 1...64)
                                    .font(.system(size: 12, weight: .medium))
                                    .fixedSize()
                                Stepper(group.cpus == 0 ? "Default CPUs" : "\(group.cpus) CPU", value: $group.cpus, in: 0...max(cores, 1))
                                    .font(.system(size: 12))
                                    .fixedSize()
                                SpatialTextField("Default memory", text: $group.memory, monospaced: true)
                                Button {
                                    options.workerGroups.removeAll { $0.id == group.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.harborSub)
                                .help("Remove this worker group")
                            }
                        }
                        Button {
                            options.workerGroups.append(.init())
                        } label: {
                            Label(options.workerGroups.isEmpty ? "Add Workers" : "Add Worker Group", systemImage: "plus.circle")
                        }
                        .buttonStyle(MiniButtonStyle())
                    }

                    SpatialFormSection(
                        title: "Pod Network",
                        footer: options.network == .none ? "Nodes stay Not Ready until you apply a network plugin with kubectl apply." : nil
                    ) {
                        SpatialFieldRow("Plugin") {
                            Picker("Plugin", selection: $options.network) {
                                Text("Bundled (kindnet)").tag(ClusterOptions.Network.bundled)
                                Text("None").tag(ClusterOptions.Network.none)
                                Text("From a Manifest File").tag(ClusterOptions.Network.manifest)
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        if options.network == .manifest {
                            Divider().opacity(0.18)
                            SpatialFieldRow("Manifest") {
                                HStack(spacing: 8) {
                                    Text(options.manifest.isEmpty ? "No manifest chosen" : options.manifest)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(options.manifest.isEmpty ? Color.harborSub : Color.harborInk)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Button("Choose…", action: chooseManifest)
                                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                }
                            }
                        }
                    }

                    SpatialFormSection(
                        title: "Advanced",
                        footer: options.removeWhenStopped ? "The cluster stays listed as stopped until you delete it." : nil
                    ) {
                        SpatialFieldRow("Node image") {
                            SpatialTextField("CLI kindest/node default", text: $options.nodeImage, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Remove node containers when they stop").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.removeWhenStopped).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
                .padding(18)
            }

            Divider().opacity(0.24)
            SheetFooter(problem: store.engine.isRunning ? options.problem : "Start the engine first.", action: "Create") {
                guard (try? store.createCluster(options)) != nil else { return }
                store.dismissSheet()
            }
        }
    }

    private var workersFooter: String {
        guard !options.workerGroups.isEmpty else { return "Add a group of identical workers; add more groups for workers of different sizes." }
        let names = options.workers == 1 ? "\(options.name)-worker-1" : "\(options.name)-worker-1 … -\(options.workers)"
        return "\(options.workers) worker\(options.workers == 1 ? "" : "s"), named \(names) across groups. Sizes left at default get a quarter of this Mac's cores and memory, at least 2 CPUs and 2 GB."
    }

    private func chooseManifest() {
        let panel = NSOpenPanel(); panel.title = "Choose a CNI Manifest"
        panel.canChooseDirectories = false; panel.allowedContentTypes = [.yaml, .json]
        if panel.runModal() == .OK, let url = panel.url { options.manifest = url.path }
    }
}

struct CreateNetworkSheet: View {
    typealias Entry = EntryListEditor.Entry
    @Environment(Store.self) private var store
    @ViewState<NetworkOptions> private var options = NetworkOptions()
    @ViewState<[Entry]> private var labels: [Entry] = []
    private var resolved: NetworkOptions { var result = options; result.labels = labels.map(\.text); return result }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpatialFormSection(
                        title: "Network",
                        footer: "Containers on the same network reach each other by name and wire together on the Orbit canvas."
                    ) {
                        SpatialFieldRow("Name") {
                            SpatialTextField("dev-net", text: $options.name, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Subnet") {
                            SpatialTextField("Automatic, or e.g. 192.168.100.0/24", text: $options.subnet, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Host-only (no internet access)").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.hostOnly).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }

                    SpatialFormSection(title: "Labels") {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add Label")
                    }
                }
                .padding(18)
            }

            Divider().opacity(0.24)
            SheetFooter(problem: options.name.isEmpty ? "Enter a name." : resolved.problem, action: "Create") {
                guard (try? store.createNetwork(resolved)) != nil else { return }
                store.dismissSheet()
            }
        }
    }
}

struct CreateVolumeSheet: View {
    typealias Entry = EntryListEditor.Entry
    @Environment(Store.self) private var store
    @ViewState<VolumeOptions> private var options = VolumeOptions()
    @ViewState<[Entry]> private var labels: [Entry] = []
    private var resolved: VolumeOptions { var result = options; result.labels = labels.map(\.text); return result }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpatialFormSection(
                        title: "Volume",
                        footer: "Volumes persist data across container deletes. Attach one in Run Container with “Use a Named Volume”."
                    ) {
                        SpatialFieldRow("Name") {
                            SpatialTextField("app-data", text: $options.name, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Size") {
                            SpatialTextField("Default, or e.g. 10g", text: $options.size, monospaced: true)
                        }
                    }

                    SpatialFormSection(title: "Labels") {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add Label")
                    }
                }
                .padding(18)
            }

            Divider().opacity(0.24)
            SheetFooter(problem: options.name.isEmpty ? "Enter a name." : resolved.problem, action: "Create") {
                guard (try? store.createVolume(resolved)) != nil else { return }
                store.dismissSheet()
            }
        }
    }
}
