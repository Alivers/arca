import SwiftUI
import AppKit
import HarborCore

/// The Run Container form, styled with Harbor's unified optical glass wells so no opaque system gray form appears.
struct RunContainerSheet: View {
    typealias Entry = EntryListEditor.Entry
    @Environment(Store.self) private var store
    @ViewState<RunOptions> private var options: RunOptions
    @ViewState<[Entry]> private var ports: [Entry]
    @ViewState<[Entry]> private var environment: [Entry]
    @ViewState<[Entry]> private var volumes: [Entry]
    @ViewState<[Entry]> private var labels: [Entry]
    @ViewState<[Entry]> private var aliases: [Entry]
    @ViewState<[String]> private var networks: [String] = []
    @ViewState<[String]> private var namedVolumes: [String] = []
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    init(options: RunOptions) {
        _options = ViewState(initialValue: options)
        _ports = ViewState(initialValue: options.ports.map { Entry(text: $0) })
        _environment = ViewState(initialValue: options.environment.map { Entry(text: $0) })
        _volumes = ViewState(initialValue: options.volumes.map { Entry(text: $0) })
        _labels = ViewState(initialValue: options.labels.map { Entry(text: $0) })
        _aliases = ViewState(initialValue: options.aliases.map { Entry(text: $0) })
    }

    private var resolved: RunOptions {
        var result = options
        result.ports = ports.map(\.text)
        result.environment = environment.map(\.text)
        result.volumes = volumes.map(\.text)
        result.labels = labels.map(\.text)
        result.aliases = aliases.map(\.text)
        return result
    }

    var body: some View {
        let problem = resolved.problem
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SpatialFormSection(title: "Container") {
                        SpatialFieldRow("Image") {
                            HStack(spacing: 6) {
                                SpatialTextField("nginx:alpine", text: $options.image, monospaced: true)
                                if !store.images.isEmpty {
                                    Menu {
                                        ForEach(store.images) { image in
                                            Button(image.reference) { options.image = image.reference }
                                        }
                                    } label: {
                                        Image(systemName: "square.3.layers.3d")
                                            .frame(width: 22, height: 18)
                                    }
                                    .menuStyle(.button)
                                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                    .menuIndicator(.hidden)
                                    .help("Choose a local image")
                                }
                            }
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Name") {
                            SpatialTextField("Generated when empty", text: $options.name, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Network") {
                            Picker("Network", selection: $options.network) {
                                Text("Default").tag("")
                                ForEach(networks.filter { $0 != "default" }, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Architecture") {
                            Picker("Architecture", selection: $options.architecture) {
                                Text("This Mac (arm64)").tag("")
                                Text("Intel (amd64)").tag("amd64")
                            }
                            .labelsHidden()
                            Spacer()
                        }
                    }

                    SpatialFormSection(
                        title: "Published Ports",
                        footer: "Host port, then container port. Prefix 127.0.0.1: to keep it bound to this Mac."
                    ) {
                        EntryListEditor(entries: $ports, placeholder: "127.0.0.1:8080:80", addTitle: "Add Port")
                    }

                    SpatialFormSection(
                        title: "Volumes & Mounts",
                        footer: "Change the path after the colon to where the data belongs inside the container."
                    ) {
                        EntryListEditor(entries: $volumes, placeholder: "/host/path:/container/path or name:/path", addTitle: "Add Volume")
                        HStack(spacing: 8) {
                            Button { chooseFolder() } label: {
                                Label("Mount Folder…", systemImage: "folder.badge.plus")
                            }
                            .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))

                            if !namedVolumes.isEmpty {
                                Menu {
                                    ForEach(namedVolumes, id: \.self) { name in
                                        Button(name) {
                                            withAnimation(.easeOut(duration: 0.14)) {
                                                volumes.append(Entry(text: name + ":/data"))
                                            }
                                        }
                                    }
                                } label: {
                                    Label("Use Named Volume", systemImage: "externaldrive.badge.plus")
                                }
                                .menuStyle(.button)
                                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                            }
                        }
                    }

                    SpatialFormSection(
                        title: "Environment",
                        footer: "Values are passed literally; nothing is evaluated by a shell."
                    ) {
                        EntryListEditor(entries: $environment, placeholder: "KEY=value", addTitle: "Add Variable")
                    }

                    SpatialFormSection(
                        title: "DNS Aliases",
                        footer: "Extra names on \(options.network.isEmpty ? "the default network" : options.network), such as api.test or .gateway.test."
                    ) {
                        EntryListEditor(entries: $aliases, placeholder: "api.test or .gateway.test", addTitle: "Add Alias")
                    }

                    SpatialFormSection(title: "Resources & Behavior") {
                        SpatialFieldRow("CPUs") {
                            Stepper("\(options.cpus)", value: $options.cpus, in: 1...max(cores, 1))
                            Spacer()
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Memory") {
                            SpatialTextField("1g", text: $options.memory, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Delete the container when it stops").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.removeWhenStopped).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Run an init process (forwards signals, reaps zombies)").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.useInit).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Divider().opacity(0.18)
                        HStack {
                            Text("Read-only root filesystem").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Toggle("", isOn: $options.readOnly).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }

                    SpatialFormSection(title: "Process") {
                        SpatialFieldRow("Command") {
                            SpatialTextField("Image default", text: $options.command, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Entrypoint") {
                            SpatialTextField("Image default", text: $options.entrypoint, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("Working dir") {
                            SpatialTextField("Image default, e.g. /app", text: $options.workingDirectory, monospaced: true)
                        }
                        Divider().opacity(0.18)
                        SpatialFieldRow("User") {
                            SpatialTextField("Image default, e.g. 1000:1000", text: $options.user, monospaced: true)
                        }
                    }

                    SpatialFormSection(
                        title: "Labels & Extra Arguments",
                        footer: "Any other `container run` option. Quotes group words; there is no shell expansion."
                    ) {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add Label")
                        Divider().opacity(0.18)
                        SpatialFieldRow("Extra flags") {
                            SpatialTextField("--dns 1.1.1.1", text: $options.extraOptions, monospaced: true)
                        }
                    }
                }
                .padding(18)
            }

            Divider().opacity(0.24)
            SheetFooter(
                problem: !store.engine.isRunning ? "Start the engine first." : problem,
                showProblem: !store.engine.isRunning || !options.image.isEmpty,
                action: "Run"
            ) {
                submit()
            }
        }
        .task {
            networks = await store.names(["network", "list"])
            namedVolumes = await store.names(["volume", "list"])
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel(); panel.title = "Choose a Folder to Mount"
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        withAnimation(.easeOut(duration: 0.14)) {
            volumes.append(Entry(text: url.path + ":/mnt/" + url.lastPathComponent))
        }
    }

    private func submit() {
        guard (try? store.runContainer(resolved)) != nil else { return }
        store.dismissSheet()
    }
}
