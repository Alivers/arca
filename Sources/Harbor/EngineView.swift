import SwiftUI
import AppKit
import HarborCore

/// Shown on the Containers and Images pages until the engine runs.
struct EngineSetupView: View {
    @Environment(Store.self) private var store
    var body: some View {
        if store.engine == .checking {
            ProgressView("Connecting to Apple Container…").huggingGlassPanel(height: 200)
        } else {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Set Up Apple Container").font(.system(size: 20, weight: .bold))
                    Text("Harbor drives Apple's official container runtime. Install it and start the engine; Harbor connects on its own.")
                        .foregroundStyle(Color.harborSub)
                }
                SetupGuide()
            }
            .card(padding: 28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .paneScroll()
        }
    }
}

enum SetupStepState { case pending, current, working, done }

/// Install, start, run: each step shows what is done, what is happening, and the one thing to do next.
struct SetupGuide: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !HostInfo.isAppleSilicon {
                Label("Apple Container runs only on Macs with Apple silicon.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.harborTakeover)
            }
            SetupStep(number: 1, title: "Install Apple Container", state: installState) {
                switch installState {
                case .done: Text(store.config.container).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                case .working: progress(of: store.installJob)
                case .current, .pending: installOptions
                }
            }
            SetupStep(number: 2, title: "Start the engine", state: startState) {
                switch startState {
                case .done:
                    Text("Running.").foregroundStyle(.secondary)
                case .working:
                    progress(of: store.jobs.first { ($0.subject == "engine" || $0.subject == Store.installSubject) && $0.isRunning })
                    Text("The first start downloads the recommended Linux kernel, which can take a few minutes.").font(.caption).foregroundStyle(.secondary)
                case .current:
                    failure(of: store.jobs.first { $0.subject == "engine" }, prefix: "The last start failed")
                    if case .stopped(let reason) = store.engine {
                        Text(reason).font(.caption).foregroundStyle(.tertiary).lineLimit(3).textSelection(.enabled)
                    }
                    Button("Start Engine") { store.startEngine() }.buttonStyle(OpticalButtonStyle(tone: .primary))
                case .pending:
                    Text("Starts by itself once the installation finishes.").font(.callout).foregroundStyle(.secondary)
                }
            }
            SetupStep(number: 3, title: "Run your first container", state: readyState) {
                if readyState == .pending {
                    Text("Available once the engine runs.").font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button("Run Container") { store.present(.run(RunOptions())) }.buttonStyle(OpticalButtonStyle(tone: .primary))
                        Button("Pull Image") { store.present(.pull) }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    }
                }
            }
        }
        .animation(.smooth, value: store.engine)
        .animation(.smooth, value: installState)
        .animation(.smooth, value: startState)
    }

    private var installState: SetupStepState {
        if store.engine.isInstalled { return .done }
        return store.isBusy(Store.installSubject) ? .working : .current
    }
    private var startState: SetupStepState {
        if store.engine.isRunning { return .done }
        if store.isBusy("engine") || (store.engine.isInstalled && store.isBusy(Store.installSubject)) { return .working }
        return store.engine.isInstalled ? .current : .pending
    }
    private var readyState: SetupStepState {
        guard store.engine.isRunning else { return .pending }
        return store.containers.isEmpty ? .current : .done
    }

    @ViewBuilder private var installOptions: some View {
        failure(of: store.installJob, prefix: "The last attempt failed")
        HStack(spacing: 10) {
            if store.homebrew != nil {
                Button("Install with Homebrew") { store.installWithHomebrew() }.buttonStyle(OpticalButtonStyle(tone: .primary))
                Button("Download Official Installer") { store.installWithOfficialInstaller() }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            } else {
                Button("Download Official Installer") { store.installWithOfficialInstaller() }.buttonStyle(OpticalButtonStyle(tone: .primary))
            }
            Menu("Other Options") {
                if store.homebrew != nil { Button("Install with Homebrew in Terminal") { store.installWithHomebrewInTerminal() } }
                Link("Open the Releases Page", destination: InstallerPackage.releasesPage)
                Button("Use an Existing CLI…") { store.present(.settings) }
            }
            .fixedSize()
        }
        .disabled(!HostInfo.isAppleSilicon)
        Text(store.homebrew != nil
             ? "Homebrew installs it without a password. Harbor then starts the engine for you."
             : "The installer asks for your administrator password in macOS Installer; Harbor never sees it. Harbor then starts the engine for you.")
            .font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private func progress(of job: Job?) -> some View {
        if let job {
            Text(Self.lastLine(of: job.output) ?? "Working…").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Button("Show Output") { store.present(.output(job)) }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                Button("Cancel") { job.cancel() }.buttonStyle(OpticalButtonStyle(tone: .destructive, compact: true))
            }
        }
    }
    @ViewBuilder private func failure(of job: Job?, prefix: String) -> some View {
        if let job, job.status == .failed {
            HStack(alignment: .firstTextBaseline) {
                Label(prefix + ": " + (Self.lastLine(of: job.output) ?? "see the output"), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(Color.harborDanger).lineLimit(2)
                Button("Show Output") { store.present(.output(job)) }.buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            }
            .font(.callout)
        }
    }
    private static func lastLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map { String($0) }
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let state: SetupStepState
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(badgeFill).frame(width: 28, height: 28)
                switch state {
                case .done: Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                case .working: ProgressView().controlSize(.small)
                case .current, .pending: Text("\(number)").font(.callout.weight(.semibold)).foregroundStyle(state == .current ? Color.white : Color.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline).foregroundStyle(state == .pending ? Color.secondary : Color.primary)
                content
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .opacity(state == .pending ? 0.75 : 1)
    }
    private var badgeFill: Color { switch state {
    case .done, .current: .harbor
    case .working: Color.harbor.opacity(0.15)
    case .pending: Color.secondary.opacity(0.15)
    } }
}

/// Detailed Engine lifecycle, update and system operations modal opened from the Engine popover or Go menu.
struct EngineModalView: View {
    @Environment(Store.self) private var store
    var body: some View {
        let busy = store.isBusy("engine")
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    RowIcon(systemName: "cpu", active: store.engine.isRunning).symbolEffect(.pulse, isActive: busy)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(headline).font(.system(size: 14, weight: .bold))
                        Text(store.config.container)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color.harborSub)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    if store.engine.isRunning {
                        Button("Stop Engine") {
                            store.confirm(
                                title: "Stop Apple Container?",
                                message: "All running containers stop with it.",
                                confirmTitle: "Stop Engine",
                                destructive: true
                            ) { store.stopEngine() }
                        }
                        .buttonStyle(MiniButtonStyle()).disabled(busy)
                    } else if case .stopped = store.engine {
                        Button(busy ? "Starting…" : "Start Engine") { store.startEngine() }
                            .buttonStyle(OpticalButtonStyle(tone: .primary)).disabled(busy)
                    }
                }
                .spatialWell(radius: 12, padding: 14)

                if let old = store.unsupportedVersion {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.harborTakeover)
                        Text("Harbor needs Apple Container \(ReleaseVersion.minimumSupported) or later, and this Mac has \(old). Clusters, live CPU and DNS defaults read data that older versions don't write. Update Apple Container to use Harbor.")
                            .font(.system(size: 11.5))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Link("Releases", destination: InstallerPackage.releasesPage).font(.system(size: 11.5, weight: .semibold))
                    }
                    .spatialWell(radius: 12, padding: 14)
                }

                if let update = store.availableUpdate {
                    UpdateCard(update: update, busy: busy) {
                        store.confirm(
                            title: "Update Apple Container to \(update.version)?",
                            message: store.engine.isRunning ? "The engine stops for the update, and every running container with it; it starts again afterwards. Containers do not restart on their own." : "The engine stays stopped afterwards.",
                            confirmTitle: "Update",
                            destructive: true
                        ) { store.updateEngine(to: update) }
                    }
                }

                if !setUp {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Setup").font(.system(size: 12.5, weight: .bold))
                        SetupGuide()
                    }
                    .spatialWell(radius: 12, padding: 14)
                }

                if store.engine.isInstalled { ContainerDNSDefaultsCard() }

                VStack(alignment: .leading, spacing: 10) {
                    Text("System Operations").font(.system(size: 12.5, weight: .bold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                        ForEach(NativeOperation.operations(in: "System")) { OperationTile(operation: $0) }
                    }
                    Text("Quitting Harbor leaves the Apple Container engine and running containers untouched.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.harborSub)
                }
                .spatialWell(radius: 12, padding: 14)
            }
            .padding(16)
        }
    }

    private var setUp: Bool { store.engine.isRunning && !store.containers.isEmpty }
    private var headline: String {
        switch store.engine {
        case .checking: "Connecting…"
        case .missingCLI: "Apple Container is not installed"
        case .stopped: "Engine stopped"
        case .running: "Engine running" + (store.installedVersion.map { " · \($0)" } ?? "")
        }
    }
}

/// `[container.dns]` in the user's config.toml: DNS defaults for `run`, `build` and `builder start` without `--dns*` flags.
/// The engine reads the file when it starts, so saving offers a restart while it runs.
private struct ContainerDNSDefaultsCard: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var domain = ""
    @ViewState<String> private var nameservers = ""
    @ViewState<String> private var searchDomains = ""
    @ViewState<String> private var options = ""
    /// What config.toml holds, and what the running engine reported (`system property list`).
    @ViewState<ContainerDNSDefaults?> private var saved: ContainerDNSDefaults?
    @ViewState<ContainerDNSDefaults?> private var inUse: ContainerDNSDefaults?
    @ViewState<String?> private var failure: String?
    private let file = ContainerDNSDefaults.configFile()

    private var edited: ContainerDNSDefaults {
        func list(_ text: String) -> [String] { text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) }
        return ContainerDNSDefaults(domain: domain.trimmingCharacters(in: .whitespaces), nameservers: list(nameservers),
                                    searchDomains: list(searchDomains), options: list(options))
    }
    private var pendingRestart: Bool {
        guard store.engine.isRunning, let inUse else { return false }
        return (saved ?? ContainerDNSDefaults()) != inUse
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Container DNS Defaults").font(.system(size: 12.5, weight: .bold))
                Spacer()
                Button("Open config.toml") { NSWorkspace.shared.open(file) }
                    .buttonStyle(MiniButtonStyle())
                    .disabled(!FileManager.default.fileExists(atPath: file.path))
            }
            Text("Used by container run, build and builder start when no --dns, --dns-search, --dns-option or --dns-domain is given. Separate several values with commas.")
                .font(.system(size: 11))
                .foregroundStyle(Color.harborSub)
                .fixedSize(horizontal: false, vertical: true)
            SpatialFieldRow("Domain") { SpatialTextField("corp.local", text: $domain, monospaced: true) }
            SpatialFieldRow("Nameservers") { SpatialTextField("1.1.1.1, 8.8.8.8", text: $nameservers, monospaced: true) }
            SpatialFieldRow("Search domains") { SpatialTextField("corp.local, lab.corp.local", text: $searchDomains, monospaced: true) }
            SpatialFieldRow("Options") { SpatialTextField("ndots:2, timeout:1", text: $options, monospaced: true) }
            HStack(spacing: 8) {
                if let problem = failure ?? edited.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color.harborTakeover)
                } else if pendingRestart {
                    Label("Saved. The engine uses these after it restarts.", systemImage: "arrow.clockwise.circle").foregroundStyle(Color.harborSub)
                } else {
                    Text(file.path).foregroundStyle(Color.harborSub).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if pendingRestart {
                    Button("Restart Engine") {
                        store.confirm(title: "Restart Apple Container?", message: "All running containers stop, and do not start again on their own.",
                                      confirmTitle: "Restart", destructive: true) { store.restartEngine() }
                    }
                    .buttonStyle(MiniButtonStyle())
                    .disabled(store.isBusy("engine"))
                }
                Button("Save", action: save)
                    .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                    .disabled(edited.problem != nil || edited == (saved ?? ContainerDNSDefaults()))
            }
            .font(.system(size: 11))
        }
        .spatialWell(radius: 12, padding: 14)
        .task(id: "\(store.engine.isRunning) \(store.changeCount)") { await load() }
    }

    private func load() async {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            let current = try ContainerDNSDefaults.read(toml: text) ?? ContainerDNSDefaults()
            if saved != current { saved = current; show(current) }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        if store.engine.isRunning, let json = try? await store.read(["system", "property", "list", "--format", "json"]) {
            inUse = ContainerDNSDefaults.inUse(properties: json)
        } else {
            inUse = nil
        }
    }
    private func show(_ value: ContainerDNSDefaults) {
        domain = value.domain
        nameservers = value.nameservers.joined(separator: ", ")
        searchDomains = value.searchDomains.joined(separator: ", ")
        options = value.options.joined(separator: ", ")
    }
    private func save() {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            let value = edited
            let updated = try value.applied(to: text)
            // An atomic write replaces a symlink with a plain file, so write through to a linked config.toml (dotfiles).
            let target = file.resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: target, atomically: true, encoding: .utf8)
            saved = value; failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// A newer Apple Container release than the installed one, with what updating does and how.
private struct UpdateCard: View {
    @Environment(Store.self) private var store
    let update: InstallerPackage
    let busy: Bool
    let start: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            RowIcon(systemName: "arrow.down.circle")
            VStack(alignment: .leading, spacing: 4) {
                Text("Apple Container \(update.version) is available").font(.system(size: 13, weight: .semibold))
                Text("You have \(store.installedVersion ?? "an older version"). " + plan.text)
                    .font(.system(size: 11)).foregroundStyle(Color.harborSub).fixedSize(horizontal: false, vertical: true)
                Link("Release notes", destination: ReleaseVersion.notes(update.version)).font(.system(size: 11, weight: .medium))
            }
            Spacer(minLength: 0)
            if plan.inPlace { Button(busy ? "Updating…" : "Update", action: start).buttonStyle(OpticalButtonStyle(tone: .primary)).disabled(busy) }
        }
        .card()
    }
    /// How the update happens, and whether Harbor does it in place. It leaves a new major version, which may need
    /// its own upgrade path, and a CLI outside /usr/local, which Apple's package does not replace, to the person.
    private var plan: (text: String, inPlace: Bool) {
        let path = store.config.container
        if let installed = store.installedVersion, ReleaseVersion.isMajorUpgrade(update.version, from: installed) {
            return ("A new major version can need its own upgrade steps, so Harbor leaves it to you: read the release notes first.", false)
        }
        if ReleaseVersion.managedByHomebrew(path) { return ("Harbor updates it with Homebrew (brew upgrade container) once Homebrew offers it.", true) }
        guard ReleaseVersion.installedByPackage(path) else {
            return ("Apple's installer replaces \(ReleaseVersion.packagePath), not the copy Harbor uses, so update that copy yourself.", false)
        }
        return ("Harbor downloads Apple's signed installer; macOS Installer asks for your password, Harbor never sees it.", true)
    }
}

/// Edits a draft so half-typed paths never reach the running app; Apply or closing the modal commits it.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Backdrop.self) private var backdrop
    @Environment(\.colorScheme) private var scheme
    @ViewState<RuntimeConfig?> private var draft: RuntimeConfig?
    @AppStorage(Preference.menuBarExtra) private var showMenuBarExtra = true
    @AppStorage(Preference.notifications) private var notify = true
    @AppStorage(Preference.updateCheck) private var checkUpdates = true
    @AppStorage(Preference.glassStyle) private var glassStyle = GlassStyle.clear.rawValue

    var body: some View {
        let dark = scheme == .dark
        let edited = Binding(get: { draft ?? store.config }, set: { draft = $0 })
        let containerMissing = !FileManager.default.isExecutableFile(atPath: edited.wrappedValue.container)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Appearance
                    settingsSection("Appearance", footer: "Spatial Optics draws a calm studio atmosphere with a subtle coordinate dot field so topology wires and floating glass panels stay legible.") {
                        settingRow("Background") {
                            HStack(spacing: 8) {
                                Picker("Background", selection: Binding(get: { backdrop.style }, set: { backdrop.select($0) })) {
                                    ForEach(BackdropStyle.allCases) { Text($0.rawValue).tag($0) }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                                if backdrop.style == .custom {
                                    Text(backdrop.picturePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "None")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Color.harborSub)
                                        .lineLimit(1).truncationMode(.middle)
                                    Button("Choose…") { backdrop.choosePicture() }
                                        .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                }
                            }
                        }
                        Divider().opacity(0.18)
                        settingRow("Panels") {
                            HStack(spacing: 3) {
                                ForEach(GlassStyle.allCases) { styleOption in
                                    let on = glassStyle == styleOption.rawValue
                                    Button { glassStyle = styleOption.rawValue } label: {
                                        Text(styleOption.rawValue)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(on ? Color.harborInk : Color.harborSub)
                                            .padding(.horizontal, 12).padding(.vertical, 4.5)
                                            .background(on ? Color.white.opacity(dark ? 0.16 : 0.88) : .clear, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                            .overlay {
                                                if on {
                                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                                        .strokeBorder(Color.white.opacity(dark ? 0.24 : 0.96), lineWidth: 0.8)
                                                }
                                            }
                                            .opticalHoverPill(cornerRadius: 6.5, active: on)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(3)
                            .background(Color.black.opacity(dark ? 0.26 : 0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }

                    // 2. General
                    settingsSection("General", footer: "The menu bar shows the engine and running containers even when the window is closed. Notifications cover jobs that fail or take longer than a few seconds. The release check asks GitHub once a day; nothing is installed until you choose Update on the Engine page.") {
                        settingRow("Show Harbor in the menu bar") {
                            Toggle("Show Harbor in the menu bar", isOn: $showMenuBarExtra).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Divider().opacity(0.18)
                        settingRow("Notify when a job finishes in the background") {
                            Toggle("Notify when a job finishes in the background", isOn: $notify).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        Divider().opacity(0.18)
                        settingRow("Check for new Apple Container releases") {
                            Toggle("Check for new Apple Container releases", isOn: $checkUpdates)
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .onChange(of: checkUpdates) { _, enabled in store.updateCheckChanged(enabled) }
                        }
                    }

                    // 3. Apple Container (with direct installation controls if missing)
                    settingsSection("Apple Container", footer: "Every native action runs this executable directly, never through a shell.") {
                        PathField(
                            title: "container CLI",
                            path: edited.container,
                            helpHint: "Install Apple Container directly below, or pick an existing binary."
                        )
                        if containerMissing {
                            VStack(alignment: .leading, spacing: 8) {
                                if store.isBusy(Store.installSubject) {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Installing Apple Container…").font(.system(size: 11.5, weight: .medium))
                                        Spacer()
                                        if let job = store.installJob {
                                            Button("Show Output") { store.present(.output(job)) }
                                                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                        }
                                    }
                                } else if !HostInfo.isAppleSilicon {
                                    Label("Apple Container requires Apple silicon.", systemImage: "exclamationmark.triangle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.harborTakeover)
                                } else {
                                    Text("No container CLI found at this path. Install Apple Container now or choose an existing binary:")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.harborSub)
                                    HStack(spacing: 8) {
                                        if store.homebrew != nil {
                                            Button("Install with Homebrew") { store.installWithHomebrew() }
                                                .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                                            Button("Download Official Installer") { store.installWithOfficialInstaller() }
                                                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                                        } else {
                                            Button("Download Official Installer") { store.installWithOfficialInstaller() }
                                                .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                                        }
                                    }
                                }
                            }
                            .padding(.leading, 106)
                        }
                    }
                }
                .padding(18)
            }
            .scrollIndicators(.automatic)

            Divider().opacity(0.24)

            // Bottom action footer
            HStack(spacing: 10) {
                Button("Detect Automatically") { draft = RuntimeConfig() }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral))
                Spacer()
                Button("Apply", action: apply)
                    .buttonStyle(OpticalButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || draft == store.config)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.white.opacity(dark ? 0.04 : 0.38))
        }
        .onDisappear(perform: apply)
    }

    private func settingsSection<Content: View>(_ title: String, footer: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(Color.harborInk)
                .padding(.horizontal, 2)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .card(padding: 13)
            Text(footer)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.harborSub)
                .padding(.horizontal, 4)
        }
    }

    private func settingRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 12)
            control()
        }
    }

    private func apply() {
        if let draft { store.applySettings(draft) }
        draft = nil
    }
}

private struct PathField: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var path: String
    let helpHint: String

    var body: some View {
        let dark = scheme == .dark
        let found = FileManager.default.isExecutableFile(atPath: path)
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 98, alignment: .leading)
            TextField(title, text: $path)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(Color.black.opacity(dark ? 0.30 : 0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(dark ? 0.12 : 0.72), lineWidth: 0.8)
                }
            Button("Choose…") { chooseExecutable() }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
            Label(
                found ? "Found" : "Missing",
                systemImage: found ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(found ? Color.harborLive : Color.harborTakeover)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((found ? Color.harborLive : Color.harborTakeover).opacity(found ? 0.14 : 0.16), in: .capsule)
            .overlay {
                Capsule().strokeBorder((found ? Color.harborLive : Color.harborTakeover).opacity(0.32), lineWidth: 0.8)
            }
            .fixedSize()
            .help(found ? "Executable verified at \(path)" : "No executable at \(path). \(helpHint)")
        }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose \(title)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) { panel.directoryURL = parent }
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}
