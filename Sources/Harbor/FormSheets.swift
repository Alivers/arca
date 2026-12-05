import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HarborCore

/// Shared bottom bar for form sheets: the first problem on the left, Cancel and the action on the right.
private struct SheetFooter: View {
    @Environment(Store.self) private var store
    let problem: String?
    var showProblem = true
    let action: String
    let perform: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            if showProblem, let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.harborTakeover).lineLimit(2).transition(.opacity)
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
        .font(.callout)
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
            Form {
                Section {
                    LabeledContent("Context") {
                        HStack {
                            Text(options.context.isEmpty ? "None" : options.context).foregroundStyle(options.context.isEmpty ? .secondary : .primary)
                                .lineLimit(1).truncationMode(.middle)
                            Button("Choose…") { choose(folder: true) }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        }
                    }
                    LabeledContent("Dockerfile") {
                        HStack {
                            Text(options.dockerfile.isEmpty ? "Dockerfile or Containerfile in the context" : options.dockerfile)
                                .foregroundStyle(options.dockerfile.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                            if !options.dockerfile.isEmpty { Button("Clear") { options.dockerfile = "" }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true)) }
                            Button("Choose…") { choose(folder: false) }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                        }
                    }
                } header: { Text("Source") } footer: { Text("You can also drop a folder or a Dockerfile onto the Harbor window.") }
                Section {
                    EntryListEditor(entries: $tags, placeholder: "local/app:dev", addTitle: "Add Tag")
                } header: { Text("Tags") }
                Section {
                    EntryListEditor(entries: $buildArgs, placeholder: "KEY=value", addTitle: "Add Build Argument")
                } header: { Text("Build Arguments") }
                Section {
                    TextField("Target stage", text: $options.target, prompt: Text("Last stage"))
                    Picker("Platform", selection: $options.platform) {
                        Text("This Mac (linux/arm64)").tag("")
                        Text("linux/amd64").tag("linux/amd64")
                    }
                    Toggle("Pull newer base images", isOn: $options.pull)
                    Toggle("Build without cache", isOn: $options.noCache)
                } header: { Text("Options") }
            }
            .formStyle(.grouped)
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
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Image") { Text(image.reference).font(.body.monospaced()).textSelection(.enabled) }
                TextField("New name", text: $target, prompt: Text("registry.example.com/team/app:1.0"))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced())
                Text("The image keeps its current name too. Push the new name to publish it.").font(.callout).foregroundStyle(Color.harborSub)
            }
            .padding(20)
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

/// Commit to Image: a new image from a container's root filesystem (`container commit`, 1.6.0).
struct CommitContainerSheet: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<String> private var reference = ""
    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Container") { Text(container.name).font(.body.monospaced()).textSelection(.enabled) }
                TextField("Image name", text: $reference, prompt: Text("local/web:snapshot"))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced())
                Text((container.running ? "The container keeps running; the CLI takes a snapshot of it first. " : "")
                     + "The image holds the container's own files; volumes and mounted folders are not part of it. It starts the container's command unless you give another.")
                    .font(.callout).foregroundStyle(Color.harborSub)
            }
            .padding(20)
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

/// Create Cluster: a local Kubernetes cluster from the experimental `cluster` plugin, optionally with worker nodes.
struct CreateClusterSheet: View {
    @Environment(Store.self) private var store
    @ViewState<ClusterOptions> private var options = ClusterOptions()
    private let cores = ProcessInfo.processInfo.activeProcessorCount
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $options.name, prompt: Text("cluster-dev"))
                    Stepper(options.workers == 0 ? "Workers: none" : "Workers: \(options.workers)", value: $options.workers, in: 0...ClusterOptions.maxWorkers)
                    Toggle("Share local image store", isOn: $options.sharedImageStore)
                } header: { Text("Cluster") } footer: {
                    Text(options.sharedImageStore
                         ? "Pods can run images you build or pull locally without a registry. Any root or privileged pod on a node can read every image in your local store, and sharing cannot be changed after creation."
                         : "With no workers, the control-plane node runs pods too. Turn on Share local image store to let pods use locally built images without a registry.")
                }
                Section {
                    Stepper(options.cpus == 0 ? "CPUs: default" : "CPUs: \(options.cpus)", value: $options.cpus, in: 0...max(cores, 1))
                    TextField("Memory", text: $options.memory, prompt: Text("Default, or e.g. 8g"))
                } header: { Text(options.workers > 0 ? "Control Plane" : "Node") } footer: {
                    Text("By default a node gets a quarter of this Mac's cores and memory, at least 2 CPUs and 2 GB.")
                }
                if options.workers > 0 {
                    Section {
                        Stepper(options.workerCPUs == 0 ? "CPUs: default" : "CPUs: \(options.workerCPUs)", value: $options.workerCPUs, in: 0...max(cores, 1))
                        TextField("Memory", text: $options.workerMemory, prompt: Text("Default, or e.g. 8g"))
                    } header: { Text("Each Worker") } footer: {
                        Text("Workers are named \(options.name)-worker-1, -2… and default to a quarter of this Mac's cores and memory, at least 2 CPUs and 2 GB.")
                    }
                }
                Section {
                    Picker("Network plugin", selection: $options.network) {
                        Text("Bundled (kindnet)").tag(ClusterOptions.Network.bundled)
                        Text("None").tag(ClusterOptions.Network.none)
                        Text("From a Manifest File").tag(ClusterOptions.Network.manifest)
                    }
                    if options.network == .manifest {
                        LabeledContent("Manifest") {
                            HStack {
                                Text(options.manifest.isEmpty ? "None" : options.manifest).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(options.manifest.isEmpty ? .secondary : .primary)
                                Button("Choose…", action: chooseManifest).buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            }
                        }
                    }
                } header: { Text("Pod Network") } footer: {
                    if options.network == .none { Text("Nodes stay Not Ready until you apply a network plugin with kubectl apply.") }
                }
                Section {
                    TextField("Node image", text: $options.nodeImage, prompt: Text("The CLI's kindest/node image")).font(.body.monospaced())
                    Toggle("Delete the cluster when it stops", isOn: $options.removeWhenStopped)
                } header: { Text("Advanced") }
            }
            .formStyle(.grouped)
            Divider().opacity(0.24)
            SheetFooter(problem: store.engine.isRunning ? options.problem : "Start the engine first.", action: "Create") {
                guard (try? store.createCluster(options)) != nil else { return }
                store.dismissSheet()
            }
        }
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
            Form {
                Section {
                    TextField("Name", text: $options.name, prompt: Text("dev-net"))
                    TextField("Subnet", text: $options.subnet, prompt: Text("Automatic, or e.g. 192.168.100.0/24"))
                    Toggle("Host-only (no internet access)", isOn: $options.hostOnly)
                } header: { Text("Network") } footer: { Text("Containers on the same network reach each other by name. Pick it in the Run Container form.") }
                Section { EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add Label") } header: { Text("Labels") }
            }
            .formStyle(.grouped)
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
            Form {
                Section {
                    TextField("Name", text: $options.name, prompt: Text("app-data"))
                    TextField("Size", text: $options.size, prompt: Text("Default, or e.g. 10g"))
                } header: { Text("Volume") } footer: { Text("Volumes keep data when containers are deleted. Mount one in the Run Container form with “Use a Named Volume”.") }
                Section { EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add Label") } header: { Text("Labels") }
            }
            .formStyle(.grouped)
            Divider().opacity(0.24)
            SheetFooter(problem: options.name.isEmpty ? "Enter a name." : resolved.problem, action: "Create") {
                guard (try? store.createVolume(resolved)) != nil else { return }
                store.dismissSheet()
            }
        }
    }
}
