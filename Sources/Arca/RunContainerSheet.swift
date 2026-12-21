import SwiftUI
import AppKit
import ArcaCore

/// Full advanced Run Container modal sheet (DNS aliases, labels, init, read-only root, arch, extra flags).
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
                VStack(alignment: .leading, spacing: 12) {
                    SBFormSection(title: "Container") {
                        SBFormRow("Image") {
                            HStack(spacing: 6) {
                                SBFormTextField("nginx:alpine", text: $options.image, monospaced: true)
                                if !store.images.isEmpty {
                                    Menu {
                                        ForEach(store.images) { image in
                                            Button(image.reference) { options.image = image.reference }
                                        }
                                    } label: {
                                        Text("Images ▾")
                                    }
                                    .menuStyle(.button)
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                }
                            }
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Name") { SBFormTextField("Generated when empty", text: $options.name, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Network") {
                            Picker("Network", selection: $options.network) {
                                Text("Default").tag("")
                                ForEach(networks.filter { $0 != "default" }, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            Spacer()
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Architecture") {
                            Picker("Architecture", selection: $options.architecture) {
                                Text("This Mac (arm64)").tag("")
                                Text("Intel (amd64)").tag("amd64")
                            }
                            .labelsHidden()
                            Spacer()
                        }
                    }

                    SBFormSection(title: "Published ports", footer: "Host port, then container port. Prefix 127.0.0.1: to keep it bound to this Mac.") {
                        EntryListEditor(entries: $ports, placeholder: "127.0.0.1:8080:80", addTitle: "Add port")
                    }

                    SBFormSection(title: "Volumes & mounts", footer: "Change the path after the colon to where the data belongs inside the container.") {
                        EntryListEditor(entries: $volumes, placeholder: "/host/path:/container/path or name:/path", addTitle: "Add volume")
                        HStack(spacing: 8) {
                            Button("Mount folder…", action: chooseFolder)
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            if !namedVolumes.isEmpty {
                                Menu {
                                    ForEach(namedVolumes, id: \.self) { name in
                                        Button(name) { volumes.append(Entry(text: name + ":/data")) }
                                    }
                                } label: {
                                    Text("Use named volume ▾")
                                }
                                .menuStyle(.button)
                                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                .menuIndicator(.hidden)
                                .fixedSize()
                            }
                        }
                    }

                    SBFormSection(title: "Environment", footer: "Values are passed literally; nothing is evaluated by a shell.") {
                        EntryListEditor(entries: $environment, placeholder: "KEY=value", addTitle: "Add variable")
                    }

                    SBFormSection(title: "DNS aliases", footer: "Extra names on \(options.network.isEmpty ? "the default network" : options.network), such as api.test or .gateway.test.") {
                        EntryListEditor(entries: $aliases, placeholder: "api.test or .gateway.test", addTitle: "Add alias")
                    }

                    SBFormSection(title: "Resources & behavior") {
                        SBFormRow("CPUs") {
                            Stepper("\(options.cpus)", value: $options.cpus, in: 1...max(cores, 1))
                            Spacer()
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Memory") {
                            HStack(spacing: 6) {
                                SBFormTextField("1g", text: $options.memory, monospaced: true)
                                MemorySuggestionButton(name: options.name, memory: $options.memory, compact: false)
                            }
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Delete the container when it stops").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.removeWhenStopped).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Run an init process (forwards signals, reaps zombies)").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.useInit).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        HStack {
                            Text("Read-only root filesystem").font(SBFont.bodyMedium)
                            Spacer()
                            Toggle("", isOn: $options.readOnly).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }

                    SBFormSection(title: "Process") {
                        SBFormRow("Command") { SBFormTextField("Image default", text: $options.command, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Entrypoint") { SBFormTextField("Image default", text: $options.entrypoint, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Working dir") { SBFormTextField("Image default, e.g. /app", text: $options.workingDirectory, monospaced: true) }
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("User") { SBFormTextField("Image default, e.g. 1000:1000", text: $options.user, monospaced: true) }
                    }

                    SBFormSection(title: "Labels & extra arguments", footer: "Any other container run option. Quotes group words; there is no shell expansion.") {
                        EntryListEditor(entries: $labels, placeholder: "key=value", addTitle: "Add label")
                        Rectangle().fill(Color.sbDivider).frame(height: 1)
                        SBFormRow("Extra flags") { SBFormTextField("--dns 1.1.1.1", text: $options.extraOptions, monospaced: true) }
                    }
                }
                .padding(16)
            }

            SheetFooter(
                problem: !store.engine.isRunning ? "Start the engine first." : problem,
                showProblem: !store.engine.isRunning || !options.image.isEmpty,
                action: "Run",
                perform: submit
            )
        }
        .task {
            networks = await store.names(["network", "list"])
            namedVolumes = await store.names(["volume", "list"])
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel(); panel.title = "Choose a folder to mount"
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        volumes.append(Entry(text: url.path + ":/mnt/" + url.lastPathComponent))
    }

    private func submit() {
        guard (try? store.runContainer(resolved)) != nil else { return }
        store.dismissSheet()
    }
}

/// Suggests a memory limit for a container about to run under `name`: the 7-day peak of containers that had this
/// name × 1.25 (`Store.memorySuggestion`, the same as `arca run --memory auto`). Disabled, with why, without history.
struct MemorySuggestionButton: View {
    @Environment(Store.self) private var store
    let name: String
    @Binding var memory: String
    /// Icon only (the Deck's narrow field), else `Use 768m`.
    let compact: Bool
    /// The last lookup and the name it was for: while a new name's lookup is pending, the old answer isn't offered.
    @ViewState<SuggestionLookup?> private var lookup: SuggestionLookup? = nil

    private struct SuggestionLookup { var name: String; var advice: MemoryAdvice.Resolution? }

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let advice = lookup?.name == trimmed ? lookup?.advice : nil
        let applied = advice.map { $0.memory.caseInsensitiveCompare(memory.trimmingCharacters(in: .whitespaces)) == .orderedSame } ?? false
        let help = advice.map { $0.formNote(name: trimmed) }
            ?? (trimmed.isEmpty ? "Name the container to get a memory suggestion from how much earlier containers with that name used."
                                : "No stats history for \(trimmed) in the last 7 days, so there is nothing to suggest from.")
        Button {
            if let advice { memory = advice.memory }
        } label: {
            if compact {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(advice == nil || applied ? Color.sbPlaceholder : Color.sbAccent)
            } else {
                Text(advice.map { applied ? "Suggested" : "Use \($0.memory)" } ?? "Suggest")
            }
        }
        .modifier(MemorySuggestionStyle(compact: compact))
        .disabled(advice == nil || applied)
        .help(help)
        .accessibilityLabel(advice.map { "Use suggested memory \($0.memory)" } ?? "Suggest memory")
        .accessibilityHint(help)
        .task(id: trimmed) {
            // Typing a name changes it per keystroke; look up once it settles.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = await store.memorySuggestion(name: trimmed)
            if !Task.isCancelled { lookup = SuggestionLookup(name: trimmed, advice: found) }
        }
    }
}

private struct MemorySuggestionStyle: ViewModifier {
    let compact: Bool
    func body(content: Content) -> some View {
        if compact {
            content.buttonStyle(.plain).fixedSize()
        } else {
            content.buttonStyle(SBButtonStyle(tone: .normal, compact: true)).fixedSize()
        }
    }
}
