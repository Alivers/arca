import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HarborCore

/// Shared bottom bar for modal form sheets.
struct SheetFooter: View {
    @Environment(Store.self) private var store
    let problem: String?
    var showProblem = true
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if showProblem, let problem {
                HStack(spacing: 6) {
                    SBStatusGlyph(status: .warn, size: 9, decorative: true)
                    Text(problem)
                        .font(SBFont.secondary)
                        .foregroundStyle(Color.sbWarn)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button("Cancel", role: .cancel) { store.dismissSheet() }
                .buttonStyle(SBButtonStyle(tone: .normal))
                .keyboardShortcut(.cancelAction)
            Button(action, action: perform)
                .buttonStyle(SBButtonStyle(tone: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.sbWell)
        .overlay(alignment: .top) { Rectangle().fill(Color.sbDivider).frame(height: 1) }
    }
}

/// Pull Image modal sheet.
struct PullImageSheet: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var reference = ""
    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SBFormSection(title: "Image reference", footer: "Pulls in the background using macOS Keychain credentials; track progress in Changes.") {
                    SBFormRow("Reference", labelWidth: 88) {
                        SBFormTextField("nginx:alpine or registry.example.com/team/app:tag", text: $reference, monospaced: true)
                            .onSubmit(pull)
                    }
                }
            }
            .padding(16)
            Spacer(minLength: 0)
            SheetFooter(problem: ImageReference.isValid(trimmed) ? nil : "Enter a valid image reference.", showProblem: !reference.isEmpty, action: "Pull", perform: pull)
        }
    }

    private func pull() {
        guard ImageReference.isValid(trimmed) else { return }
        store.pull(trimmed); store.dismissSheet()
    }
}

/// Build Image: context folder, Dockerfile, tags, arguments, secrets and platforms → `container build`. A pasted
/// `docker build …` line fills the form.
struct BuildImageSheet: View {
    typealias Entry = EntryListEditor.Entry
    @Environment(Store.self) private var store
    @ViewState<BuildOptions> private var options: BuildOptions
    @ViewState<[Entry]> private var tags: [Entry]
    @ViewState<[Entry]> private var buildArgs: [Entry]
    @ViewState<[Entry]> private var labels: [Entry]
    @ViewState<[Entry]> private var secrets: [Entry]
    @ViewState<String> private var pasted = ""
    @ViewState<[String]> private var notes: [String] = []
    @ViewState<String?> private var pasteProblem: String? = nil

    init(options: BuildOptions) {
        _options = ViewState(initialValue: options)
        let suggested = options.context.isEmpty ? "" : BuildOptions.suggestedTag(for: options.context)
        _tags = ViewState(initialValue: options.tags.isEmpty ? [Entry(text: suggested)] : options.tags.map { Entry(text: $0) })
        _buildArgs = ViewState(initialValue: options.buildArgs.map { Entry(text: $0) })
        _labels = ViewState(initialValue: options.labels.map { Entry(text: $0) })
        _secrets = ViewState(initialValue: options.secrets.map { Entry(text: $0) })
    }

    private var resolved: BuildOptions {
        var result = options
        result.tags = tags.map(\.text); result.buildArgs = buildArgs.map(\.text)
        result.labels = labels.map(\.text); result.secrets = secrets.map(\.text)
        return result
    }

    private var platformChoices: [String] {
        BuildOptions.platforms + (BuildOptions.platforms.contains(options.platform) ? [] : [options.platform])
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SBFormSection(title: "From a command", footer: "Paste a docker build, buildx build or container build line; relative paths resolve in the context folder, or the project folder when none is chosen yet.") {
                        HStack(spacing: 8) {
                            SBFormTextField("docker build -t app:dev -f docker/Dockerfile .", text: $pasted, monospaced: true)
                                .onSubmit(fill)
                            Button("Fill form", action: fill)
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if let pasteProblem {
                            Text(pasteProblem).font(SBFont.secondary).foregroundStyle(Color.sbWarn)
                        }
                        ForEach(notes, id: \.self) { note in
                            Text(note).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    SBFormSection(title: "Source", footer: "You can also drop a folder or a Dockerfile directly onto the Harbor window.") {
                        SBFormRow("Context") {
                            HStack(spacing: 8) {
                                Text(options.context.isEmpty ? "No folder chosen" : options.context)
                                    .font(SBFont.mono)
                                    .foregroundStyle(options.context.isEmpty ? Color.sbInk2 : Color.sbInk)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button("Choose…") { choose(folder: true) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Dockerfile") {
                            HStack(spacing: 8) {
                                Text(options.dockerfile.isEmpty ? "Dockerfile or Containerfile in context" : options.dockerfile)
                                    .font(SBFont.mono)
                                    .foregroundStyle(options.dockerfile.isEmpty ? Color.sbInk2 : Color.sbInk)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                if !options.dockerfile.isEmpty {
                                    Button("Clear") { options.dockerfile = "" }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                }
                                Button("Choose…") { choose(folder: false) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                        }
                    }

                    SBFormSection(title: "Tags") {
                        EntryListEditor(entries: $tags, placeholder: "local/app:dev", addTitle: "Add tag")
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Push the tags after building").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.push).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }

                    SBFormSection(title: "Build arguments") {
                        EntryListEditor(entries: $buildArgs, placeholder: "KEY=value", addTitle: "Add build argument")
                    }

                    SBFormSection(title: "Secrets and SSH", footer: "Secrets reach RUN --mount=type=secret steps without landing in the image. A secret read from an environment variable, or an SSH agent Harbor can't see, builds in Terminal.") {
                        EntryListEditor(entries: $secrets, placeholder: "id=npm,src=/Users/me/.npmrc", addTitle: "Add secret")
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Forward the SSH agent (--ssh default)").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.ssh).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }

                    SBFormSection(title: "Labels") {
                        EntryListEditor(entries: $labels, placeholder: "org.opencontainers.image.source=https://…", addTitle: "Add label")
                    }

                    SBFormSection(title: "Options") {
                        SBFormRow("Target stage") { SBFormTextField("Last stage", text: $options.target, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Platform") {
                            Picker("Platform", selection: $options.platform) {
                                ForEach(platformChoices, id: \.self) { platform in
                                    Text(platformTitle(platform)).tag(platform)
                                }
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Builder size") {
                            HStack(spacing: 6) {
                                SBFormTextField("CPUs", text: $options.cpus, monospaced: true).frame(width: 70)
                                SBFormTextField("Memory, e.g. 8G", text: $options.memory, monospaced: true).frame(width: 130)
                                Text("Empty keeps the builder's size").font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                                Spacer()
                            }
                        }
                        if !options.output.isEmpty {
                            Rectangle().fill(Color.sbDivider).frame(height: 1)
                            SBFormRow("Output") {
                                HStack(spacing: 8) {
                                    Text(options.output).font(SBFont.mono).foregroundStyle(Color.sbInk)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Button("Clear") { options.output = "" }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                }
                            }
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Pull newer base images").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.pull).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Build without cache").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.noCache).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Debug the builder").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.debug).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        if options.debug {
                            Text(BuilderDebugDefault.warning)
                                .font(SBFont.secondary).foregroundStyle(Color.sbWarn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
            }

            SheetFooter(problem: store.engine.isRunning ? resolved.problem : "Start the engine first.",
                        action: resolved.terminalReason() == nil ? "Build" : "Build in Terminal") {
                guard (try? store.build(resolved, folder: options.context, keepBuilderDebug: false)) != nil else { return }
                store.dismissSheet()
            }
        }
        // A build without --debug would recreate a debug builder without it, so start from what is running.
        .onAppear { if store.builderDebugRunning { options.debug = true } }
    }

    private func platformTitle(_ platform: String) -> String {
        switch platform {
        case "": return "This Mac (linux/arm64)"
        case "linux/arm64,linux/amd64": return "Both (linux/arm64 and linux/amd64)"
        default: return platform
        }
    }

    /// Replaces the form with what the pasted command says.
    private func fill() {
        let folder = options.context.isEmpty ? (store.buildDraftFolder as NSString).expandingTildeInPath : options.context
        do {
            let line = try BuildCommandLine.parse(pasted, folder: folder)
            var next = line.options
            next.debug = options.debug
            options = next
            tags = next.tags.isEmpty ? [Entry(text: BuildOptions.suggestedTag(for: next.context))] : next.tags.map { Entry(text: $0) }
            buildArgs = next.buildArgs.map { Entry(text: $0) }
            labels = next.labels.map { Entry(text: $0) }
            secrets = next.secrets.map { Entry(text: $0) }
            notes = line.notes; pasteProblem = nil
        } catch {
            pasteProblem = error.localizedDescription; notes = []
        }
    }

    private func choose(folder: Bool) {
        let panel = NSOpenPanel()
        panel.title = folder ? "Choose the build context" : "Choose a Dockerfile"
        panel.canChooseDirectories = folder; panel.canChooseFiles = !folder
        if !options.context.isEmpty { panel.directoryURL = URL(fileURLWithPath: options.context) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if folder {
            options.context = url.path
            if tags.allSatisfy({ $0.text.isEmpty }) { tags = [Entry(text: BuildOptions.suggestedTag(for: url.path))] }
        } else {
            options.dockerfile = url.path
            if options.context.isEmpty { options.context = url.deletingLastPathComponent().path }
        }
    }
}

/// Tag Image sheet.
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
                SBFormSection(title: "Tag", footer: "The image keeps its current name too. Push the new name to publish it.") {
                    SBFormRow("Current", labelWidth: 88) {
                        Text(image.reference).font(SBFont.mono).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                    }
                    Rectangle().fill(Color.sbDivider).frame(height: 1)
                    SBFormRow("New tag", labelWidth: 88) {
                        SBFormTextField("registry.example.com/team/app:1.0", text: $target, monospaced: true)
                    }
                }
            }
            .padding(16)
            Spacer(minLength: 0)
            SheetFooter(problem: problem, showProblem: !target.isEmpty && target != image.repository + ":", action: "Tag") {
                guard problem == nil else { return }
                store.tag(image, as: trimmed); store.dismissSheet()
            }
        }
        .onAppear { target = image.repository + ":" }
    }
}

/// Commit container to image (`container commit`).
struct CommitContainerSheet: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<String> private var reference = ""
    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                SBFormSection(
                    title: "Commit snapshot",
                    footer: (container.running ? "The container keeps running while a filesystem snapshot is taken. " : "")
                        + "Volumes and mounted folders are not included in the committed image."
                ) {
                    SBFormRow("Container", labelWidth: 88) {
                        Text(container.name).font(SBFont.nameBold).textSelection(.enabled)
                        Spacer()
                    }
                    Rectangle().fill(Color.sbDivider).frame(height: 1)
                    SBFormRow("Image tag", labelWidth: 88) {
                        SBFormTextField("local/web:snapshot", text: $reference, monospaced: true)
                    }
                }
            }
            .padding(16)
            Spacer(minLength: 0)
            SheetFooter(problem: ContainerCommit.problem(trimmed), action: "Commit") {
                guard (try? store.commit(container, as: trimmed)) != nil else { return }
                store.dismissSheet()
            }
        }
        .onAppear { reference = ContainerCommit.suggestedReference(for: container.name) }
    }
}

/// Create Cluster form (`container cluster create`).
struct CreateClusterSheet: View {
    @Environment(Store.self) private var store
    @ViewState<ClusterOptions> private var options = ClusterOptions()
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SBFormSection(
                        title: "Cluster",
                        footer: options.workerGroups.isEmpty
                            ? "With no workers, the control-plane node runs pods too."
                            : "The control-plane node is tainted, so pods run on the workers."
                    ) {
                        SBFormRow("Name") { SBFormTextField("cluster-dev", text: $options.name, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Share local image store").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.sharedImageStore).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Text(options.sharedImageStore
                             ? ClusterOptions.sharedImageStoreWarning
                             : "Off: nodes pull every image from a registry. On: pods can also run local images by name.")
                            .font(SBFont.secondary)
                            .foregroundStyle(options.sharedImageStore ? Color.sbWarn : Color.sbInk2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    SBFormSection(
                        title: options.workerGroups.isEmpty ? "Node" : "Control plane",
                        footer: "Default gets a quarter of this Mac's cores and memory (at least 2 CPUs and 2 GB)."
                    ) {
                        SBFormRow("CPUs") {
                            Stepper(options.cpus == 0 ? "Default" : "\(options.cpus)", value: $options.cpus, in: 0...max(cores, 1))
                            Spacer()
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Memory") { SBFormTextField("Default, or e.g. 8g", text: $options.memory, monospaced: true) }
                    }

                    SBFormSection(title: "Workers", footer: workersFooter) {
                        ForEach($options.workerGroups) { $group in
                            let index = options.workerGroups.firstIndex { $0.id == group.id } ?? 0
                            if index > 0 { Rectangle().fill(Color.sbDivider).frame(height: 1) }
                            HStack(spacing: 8) {
                                Stepper("\(group.count) ×", value: $group.count, in: 1...64).font(SBFont.bodyMedium).fixedSize()
                                Stepper(group.cpus == 0 ? "Default CPUs" : "\(group.cpus) CPU", value: $group.cpus, in: 0...max(cores, 1)).font(SBFont.body).fixedSize()
                                SBFormTextField("Default memory", text: $group.memory, monospaced: true)
                                Button {
                                    options.workerGroups.removeAll { $0.id == group.id }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                    .help("Remove this worker group")
                                    .accessibilityLabel("Remove worker group")
                            }
                        }
                        Button(options.workerGroups.isEmpty ? "+ Add workers" : "+ Add worker group") {
                            options.workerGroups.append(.init())
                        }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    }

                    SBFormSection(
                        title: "Pod network",
                        footer: options.network == .none ? "Nodes stay Not Ready until you apply a network plugin with kubectl apply." : nil
                    ) {
                        SBFormRow("Plugin") {
                            Picker("Plugin", selection: $options.network) {
                                Text("Bundled (kindnet)").tag(ClusterOptions.Network.bundled)
                                Text("None").tag(ClusterOptions.Network.none)
                                Text("From a manifest file").tag(ClusterOptions.Network.manifest)
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        if options.network == .manifest {
                            Rectangle().fill(Color.sbDivider).frame(height: 1)
                            SBFormRow("Manifest") {
                                HStack(spacing: 8) {
                                    Text(options.manifest.isEmpty ? "No manifest chosen" : options.manifest)
                                        .font(SBFont.mono).foregroundStyle(options.manifest.isEmpty ? Color.sbInk2 : Color.sbInk)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Button("Choose…", action: chooseManifest)
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                }
                            }
                        }
                    }

                    SBFormSection(
                        title: "Advanced",
                        footer: options.removeWhenStopped ? "The cluster stays listed as stopped until you delete it." : nil
                    ) {
                        SBFormRow("Node image") { SBFormTextField("CLI kindest/node default", text: $options.nodeImage, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Remove node containers when they stop").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.removeWhenStopped).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                }
                .padding(16)
            }

            SheetFooter(problem: store.engine.isRunning ? options.problem : "Start the engine first.", action: "Create") {
                guard (try? store.createCluster(options)) != nil else { return }
                store.dismissSheet()
            }
        }
    }

    private var workersFooter: String {
        guard !options.workerGroups.isEmpty else { return "Add a group of identical workers; add more groups for workers of different sizes." }
        let names = options.workers == 1 ? "\(options.name)-worker-1" : "\(options.name)-worker-1 … -\(options.workers)"
        return "\(options.workers) worker\(options.workers == 1 ? "" : "s"), named \(names) across groups."
    }

    private func chooseManifest() {
        let panel = NSOpenPanel(); panel.title = "Choose a CNI manifest"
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
                VStack(alignment: .leading, spacing: 12) {
                    SBFormSection(title: "Network", footer: "Containers on the same network reach each other by name and appear together under that network's rail in Column 01.") {
                        SBFormRow("Name") { SBFormTextField("dev-net", text: $options.name, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Subnet") { SBFormTextField("Automatic, or e.g. 192.168.100.0/24", text: $options.subnet, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Host-only (no internet access)").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.hostOnly).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                    SBFormSection(title: "Labels") {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add label")
                    }
                }
                .padding(16)
            }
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
                VStack(alignment: .leading, spacing: 12) {
                    SBFormSection(title: "Volume", footer: "Volumes persist data across container deletes and appear as pills in Column 02.") {
                        SBFormRow("Name") { SBFormTextField("app-data", text: $options.name, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Size") { SBFormTextField("Default, or e.g. 10g", text: $options.size, monospaced: true) }
                    }
                    SBFormSection(title: "Journal", footer: options.journal.detail + " Fixed when the volume is created.") {
                        SBFormRow("Mode") {
                            Picker("Mode", selection: $options.journal) {
                                ForEach(VolumeOptions.Journal.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        if options.journal != .off {
                            Rectangle().fill(Color.sbDivider).frame(height: 1)
                            SBFormRow("Journal size") { SBFormTextField("Kernel default, or e.g. 64m", text: $options.journalSize, monospaced: true) }
                        }
                    }
                    SBFormSection(title: "Labels") {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add label")
                    }
                }
                .padding(16)
            }
            SheetFooter(problem: options.name.isEmpty ? "Enter a name." : resolved.problem, action: "Create") {
                guard (try? store.createVolume(resolved)) != nil else { return }
                store.dismissSheet()
            }
        }
    }
}
