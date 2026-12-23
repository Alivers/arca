import SwiftUI
import AppKit
import ArcaCore

/// Shown in the Switchboard stage when Apple Container CLI is missing or stopped.
struct EngineSetupView: View {
    @Environment(Store.self) private var store

    var body: some View {
        if store.engine == .checking {
            ProgressView("Connecting to Apple Container…")
                .font(SBFont.body)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Set up Apple Container")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.sbInk)
                        Text("Arca drives Apple's official container CLI directly. Install it and start the engine; Switchboard connects automatically.")
                            .font(SBFont.body)
                            .foregroundStyle(Color.sbInk2)
                    }
                    SetupGuide()
                }
                .padding(24)
                .frame(maxWidth: 660, alignment: .leading)
                .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.sbWire, lineWidth: 1)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

enum SetupStepState { case pending, current, working, done }

struct SetupGuide: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !HostInfo.isAppleSilicon {
                HStack(spacing: 6) {
                    SBStatusGlyph(status: .warn, size: 9, decorative: true)
                    Text("Apple Container runs only on Macs with Apple silicon.")
                        .font(SBFont.body)
                        .foregroundStyle(Color.sbWarn)
                }
            }
            SetupStep(number: 1, title: "Install Apple Container", state: installState) {
                switch installState {
                case .done:
                    Text(store.config.container).font(SBFont.mono).foregroundStyle(Color.sbInk2).textSelection(.enabled)
                case .working:
                    progress(of: store.installJob)
                case .current, .pending:
                    installOptions
                }
            }
            SetupStep(number: 2, title: "Start the engine", state: startState) {
                switch startState {
                case .done:
                    Text("Running.").font(SBFont.body).foregroundStyle(Color.sbOk)
                case .working:
                    progress(of: store.jobs.first { ($0.subject == "engine" || $0.subject == Store.installSubject) && $0.isRunning })
                    Text("The first start downloads the recommended Linux kernel, which can take a few minutes.")
                        .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                case .current:
                    failure(of: store.jobs.first { $0.subject == "engine" }, prefix: "The last start failed")
                    if case .stopped(let reason) = store.engine {
                        Text(reason).font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).lineLimit(3).textSelection(.enabled)
                    }
                    Button("Start engine") { store.startEngine() }
                        .buttonStyle(SBButtonStyle(tone: .primary))
                case .pending:
                    Text("Starts automatically once installation finishes.").font(SBFont.body).foregroundStyle(Color.sbInk2)
                }
            }
            SetupStep(number: 3, title: "Run your first container", state: readyState) {
                if readyState == .pending {
                    Text("Available once the engine runs.").font(SBFont.body).foregroundStyle(Color.sbInk2)
                } else {
                    HStack(spacing: 8) {
                        Button("Run container") { store.dismissSheet(); store.openCreate(mode: .run) }
                            .buttonStyle(SBButtonStyle(tone: .primary))
                        Button("Pull image") { store.dismissSheet(); store.openCreate(mode: .pull) }
                            .buttonStyle(SBButtonStyle(tone: .normal))
                    }
                }
            }
        }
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
        return store.userContainers.isEmpty ? .current : .done
    }

    @ViewBuilder private var installOptions: some View {
        failure(of: store.installJob, prefix: "The last attempt failed")
        HStack(spacing: 8) {
            if store.homebrew != nil {
                Button("Install with Homebrew") { store.installWithHomebrew() }
                    .buttonStyle(SBButtonStyle(tone: .primary))
                Button("Download official installer") { store.installWithOfficialInstaller() }
                    .buttonStyle(SBButtonStyle(tone: .normal))
            } else {
                Button("Download official installer") { store.installWithOfficialInstaller() }
                    .buttonStyle(SBButtonStyle(tone: .primary))
            }
            Menu("Other options") {
                if store.homebrew != nil { Button("Install with Homebrew in Terminal") { store.installWithHomebrewInTerminal() } }
                Link("Open the releases page", destination: InstallerPackage.releasesPage)
                Button("Use an existing CLI…") { store.openSettings() }
            }
            .fixedSize()
        }
        .disabled(!HostInfo.isAppleSilicon)
        Text(store.homebrew != nil
             ? "Homebrew installs it without a password. Arca then starts the engine for you."
             : "The installer asks for your administrator password in macOS Installer; Arca never sees it. Arca then starts the engine for you.")
            .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
    }

    @ViewBuilder private func progress(of job: Job?) -> some View {
        if let job {
            Text(TextSearch.lastLine(of: job.output) ?? "Working…")
                .font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).lineLimit(2)
            HStack(spacing: 6) {
                Button("Show output") { store.present(.output(job)) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                Button("Cancel") { job.cancel() }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
    }

    @ViewBuilder private func failure(of job: Job?, prefix: String) -> some View {
        if let job, job.status == .failed {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(prefix + ": " + (TextSearch.lastLine(of: job.output) ?? "see the output"))
                    .font(SBFont.body).foregroundStyle(Color.sbBad).lineLimit(2)
                Button("Show output") { store.present(.output(job)) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let state: SetupStepState
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(badgeFill)
                    .frame(width: 24, height: 24)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(state == .pending ? Color.sbBorder : Color.sbAccentLine, lineWidth: 1)
                    }
                switch state {
                case .done:
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.sbOnFill)
                case .working:
                    ProgressView().controlSize(.mini)
                case .current, .pending:
                    Text("\(number)").font(SBFont.monoSmallMedium)
                        .foregroundStyle(state == .current ? Color.sbOnFill : Color.sbInk2)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(SBFont.bodySemibold)
                    .foregroundStyle(state == .pending ? Color.sbInk2 : Color.sbInk)
                content
            }
            Spacer(minLength: 0)
        }
    }

    private var badgeFill: Color {
        switch state {
        case .done, .current: .sbFill
        case .working: .sbAccentSoft
        case .pending: .sbWell
        }
    }
}

/// Detailed Engine lifecycle, update, `[container.dns]` defaults editor, and System operations modal.
struct EngineModalView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let busy = store.isBusy("engine")
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    SBIcon(kind: .engine, size: 16, color: store.engine.isRunning ? .sbOk : .sbInk2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline).font(SBFont.wordmark).foregroundStyle(Color.sbInk)
                        Text(store.config.container)
                            .font(SBFont.monoSmall)
                            .foregroundStyle(Color.sbInk2)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    if store.engine.isRunning {
                        Button("Restart engine") {
                            store.confirmRestartEngine()
                        }
                        .buttonStyle(SBButtonStyle(tone: .normal))
                        .disabled(busy)
                        Button("Stop engine") {
                            store.confirmStopEngine()
                        }
                        .buttonStyle(SBButtonStyle(tone: .normal))
                        .disabled(busy)
                    } else if case .stopped = store.engine {
                        Button(busy ? "Starting…" : "Start engine") { store.startEngine() }
                            .buttonStyle(SBButtonStyle(tone: .primary))
                            .disabled(busy)
                    }
                }
                .padding(12)
                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbWire, lineWidth: 1) }

                if let old = store.unsupportedVersion {
                    HStack(alignment: .top, spacing: 10) {
                        SBStatusGlyph(status: .warn, size: 10, decorative: true).padding(.top, 3)
                        Text("Arca needs Apple Container \(ReleaseVersion.minimumSupported) or later, and this Mac has \(old). Update Apple Container to use every \(ReleaseVersion.minimumSupported) feature.")
                            .font(SBFont.body)
                            .foregroundStyle(Color.sbWarn)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Link("Releases", destination: InstallerPackage.releasesPage)
                            .font(SBFont.bodySemibold)
                    }
                    .padding(12)
                    .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1) }
                }

                if let update = store.availableUpdate {
                    UpdateCard(update: update, busy: busy) {
                        store.confirmUpdateEngine(update)
                    }
                }

                if !setUp {
                    SBFormSection(title: "Setup") {
                        SetupGuide()
                    }
                }

                if store.engine.isInstalled {
                    ContainerResourcesCard()
                    ContainerDNSDefaultsCard()
                    BuilderDebugCard()
                }

                SBFormSection(title: "System operations", footer: "⌘Q asks whether to stop the engine and every container too, or to quit only Arca.") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(NativeOperation.operations(in: "System")) { OperationTile(operation: $0) }
                    }
                }
            }
            .padding(16)
        }
    }

    private var setUp: Bool { store.engine.isRunning && !store.userContainers.isEmpty }
    private var headline: String {
        switch store.engine {
        case .checking: "Connecting…"
        case .missingCLI: "Apple Container is not installed"
        case .stopped: "Engine stopped"
        case .running: "Engine running" + (store.installedVersion.map { " · \($0)" } ?? "")
        }
    }
}

/// `[container.dns]` editor in `~/.config/container/config.toml`.
private struct ContainerDNSDefaultsCard: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var domain = ""
    @ViewState<String> private var nameservers = ""
    @ViewState<String> private var searchDomains = ""
    @ViewState<String> private var options = ""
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
        SBFormSection(title: "DNS defaults",
                      footer: "Used by container run, build and builder start when no --dns* flag is given. Separate multiple values with commas.") {
            HStack(spacing: 6) {
                Text(file.path).font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).lineLimit(1).truncationMode(.middle)
                Text("· container.dns").font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).fixedSize()
                Spacer()
                Button("Open config.toml") { NSWorkspace.shared.open(file) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(!FileManager.default.fileExists(atPath: file.path))
            }
            SBFormRow("Domain") { SBFormTextField("corp.local", text: $domain, monospaced: true) }
            SBFormRow("Nameservers") { SBFormTextField("1.1.1.1, 8.8.8.8", text: $nameservers, monospaced: true) }
            SBFormRow("Search domains") { SBFormTextField("corp.local, lab.corp.local", text: $searchDomains, monospaced: true) }
            SBFormRow("Options") { SBFormTextField("ndots:2, timeout:1", text: $options, monospaced: true) }

            HStack(spacing: 8) {
                if let problem = failure ?? edited.problem {
                    Text(problem).font(SBFont.secondary).foregroundStyle(Color.sbWarn).lineLimit(2)
                } else if pendingRestart {
                    Text("Saved. Restart the engine to apply these DNS defaults.")
                        .font(SBFont.secondary).foregroundStyle(Color.sbAccent)
                }
                Spacer(minLength: 4)
                if pendingRestart {
                    Button("Restart engine") {
                        store.confirmRestartEngine()
                    }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(store.isBusy("engine"))
                }
                Button("Save", action: save)
                    .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                    .disabled(edited.problem != nil || edited == (saved ?? ContainerDNSDefaults()))
            }
        }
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
            let target = file.resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: target, atomically: true, encoding: .utf8)
            saved = value; failure = nil
            store.showToast("Saved DNS defaults to config.toml")
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// `cpus` and `memory` under `[container]` in `config.toml`: the size of a container that sets neither flag.
private struct ContainerResourcesCard: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var cpus = ""
    @ViewState<String> private var memory = ""
    @ViewState<ContainerResourceDefaults.Values?> private var saved: ContainerResourceDefaults.Values?
    @ViewState<String?> private var failure: String?
    private let file = ContainerDNSDefaults.configFile()

    private var edited: ContainerResourceDefaults.Values {
        let c = cpus.trimmingCharacters(in: .whitespaces), m = memory.trimmingCharacters(in: .whitespaces)
        return .init(cpus: c.isEmpty ? nil : Int(c), memory: m.isEmpty ? nil : m)
    }
    private var problem: String? { failure ?? ContainerResourceDefaults.problem(cpus: cpus, memory: memory) }
    /// The file differs from what the running engine reports (missing keys count as the built-in defaults).
    private var pendingRestart: Bool {
        guard store.engine.isRunning, failure == nil, let saved else { return false }
        let inUse = store.containerResourceDefaults
        guard inUse.cpus != nil || inUse.memory != nil else { return false }
        let savedMemory = saved.memory ?? ContainerResourceDefaults.builtInMemory
        return (saved.cpus ?? ContainerResourceDefaults.builtInCPUs) != inUse.cpus
            || !Self.sameSize(savedMemory, inUse.memory ?? "")
    }

    var body: some View {
        SBFormSection(title: "Container defaults",
                      footer: "Used by container run and create when no --cpus or --memory is given. Each container reserves its whole memory size while it runs, so a smaller default leaves more for everything else. Leave a field empty for Apple Container's default (\(ContainerResourceDefaults.builtInCPUs) CPUs, \(ContainerResourceDefaults.builtInMemory)).") {
            SBFormRow("CPUs") { SBFormTextField("\(ContainerResourceDefaults.builtInCPUs)", text: $cpus, monospaced: true) }
            SBFormRow("Memory") { SBFormTextField(ContainerResourceDefaults.builtInMemory, text: $memory, monospaced: true) }
            HStack(spacing: 8) {
                if let problem {
                    Text(problem).font(SBFont.secondary).foregroundStyle(Color.sbWarn).lineLimit(2)
                } else if pendingRestart {
                    Text("Saved. Restart the engine to apply these defaults.")
                        .font(SBFont.secondary).foregroundStyle(Color.sbAccent)
                }
                Spacer(minLength: 4)
                Button("Save", action: save)
                    .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                    .disabled(problem != nil || edited == (saved ?? .init()))
            }
        }
        .task(id: "\(store.engine.isRunning) \(store.changeCount)") { load() }
    }

    /// `1g`, `1gb` and `1024mb` name the same size; the engine reports sizes as `<n>gb`/`<n>mb`.
    static func sameSize(_ a: String, _ b: String) -> Bool { bytes(a) != nil && bytes(a) == bytes(b) }
    private static func bytes(_ text: String) -> Int64? {
        let lower = text.lowercased()
        guard let unitIndex = lower.firstIndex(where: { !$0.isNumber }), let value = Int64(lower[..<unitIndex]) else { return Int64(lower) }
        let shifts: [Character: Int64] = ["b": 0, "k": 10, "m": 20, "g": 30, "t": 40]
        guard let shift = shifts[lower[unitIndex]] else { return nil }
        return value << shift
    }

    private func load() {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            let current = try ContainerResourceDefaults.read(toml: text)
            if saved != current {
                saved = current
                cpus = current.cpus.map(String.init) ?? ""
                memory = current.memory ?? ""
            }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func save() {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            let value = edited
            let updated = try ContainerResourceDefaults.applied(value, to: text)
            let target = file.resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: target, atomically: true, encoding: .utf8)
            saved = value; failure = nil
            store.showToast("Container defaults saved to config.toml")
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// `debug` under `[build]` in `config.toml` (1.8.0): every builder starts with debug endpoints.
private struct BuilderDebugCard: View {
    @Environment(Store.self) private var store
    @ViewState<Bool?> private var saved: Bool?
    @ViewState<String?> private var failure: String?
    private let file = ContainerDNSDefaults.configFile()

    private var pendingRestart: Bool { store.engine.isRunning && failure == nil && (saved ?? false) != store.builderDebugDefault }

    var body: some View {
        SBFormSection(title: "Builder debug", footer: BuilderDebugDefault.warning) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Always start the builder with debug endpoints").font(SBFont.bodyMedium)
                    Text("build.debug · pprof :10000 · BuildKit :10001").font(SBFont.monoSmall).foregroundStyle(Color.sbInk2)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { saved ?? false }, set: { save($0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(failure != nil)
            }
            if let failure {
                Text(failure).font(SBFont.secondary).foregroundStyle(Color.sbWarn).lineLimit(2)
            } else if pendingRestart {
                Text("Saved. Restart the engine to apply it; the next build recreates the builder.")
                    .font(SBFont.secondary).foregroundStyle(Color.sbAccent)
            }
        }
        .task(id: "\(store.engine.isRunning) \(store.changeCount)") { load() }
    }

    private func load() {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            saved = try BuilderDebugDefault.read(toml: text) ?? false
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }

    private func save(_ on: Bool) {
        do {
            let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : ""
            let updated = try BuilderDebugDefault.applied(on, to: text)
            let target = file.resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: target, atomically: true, encoding: .utf8)
            saved = on; failure = nil
            store.showToast(on ? "Builder debug on in config.toml" : "Builder debug off in config.toml")
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct UpdateCard: View {
    @Environment(Store.self) private var store
    let update: InstallerPackage
    let busy: Bool
    let start: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Apple Container \(update.version) is available")
                    .font(SBFont.wordmark).foregroundStyle(Color.sbInk)
                Text("Installed: \(store.installedVersion ?? "older"). " + plan.text)
                    .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Release notes", destination: ReleaseVersion.notes(update.version))
                    .font(SBFont.secondaryMedium)
            }
            Spacer(minLength: 4)
            if plan.inPlace {
                Button(busy ? "Updating…" : "Update", action: start)
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .disabled(busy)
            }
        }
        .padding(12)
        .background(Color.sbAccentSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbAccentLine, lineWidth: 1) }
    }

    private var plan: (text: String, inPlace: Bool) {
        let path = store.config.container
        if let installed = store.installedVersion, ReleaseVersion.isMajorUpgrade(update.version, from: installed) {
            return ("A new major version may need its own upgrade steps; review the release notes first.", false)
        }
        if ReleaseVersion.managedByHomebrew(path) {
            return ("Arca updates it with Homebrew (brew upgrade container) once Homebrew offers it.", true)
        }
        guard ReleaseVersion.installedByPackage(path) else {
            return ("Apple's installer replaces \(ReleaseVersion.packagePath), not \(path); update that copy yourself.", false)
        }
        return ("Arca downloads Apple's signed installer; macOS Installer asks for your password, Arca never sees it.", true)
    }
}

/// Settings content (appearance, menu bar extra, notifications, update checks, stats history, alerts, Terminal, and
/// container CLI path), shown in the main window's floating `SettingsPanel`.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @ViewState<RuntimeConfig?> private var draft: RuntimeConfig?
    @AppStorage(Preference.menuBarExtra) private var showMenuBarExtra = true
    @AppStorage(Preference.menuBarColourIcon) private var colourMenuBarIcon = true
    @AppStorage(Preference.menuBarShowsUsage) private var menuBarShowsUsage = false
    @AppStorage(Preference.notifications) private var notify = true
    @AppStorage(Preference.updateCheck) private var checkUpdates = true
    @AppStorage(Preference.collapseClustersAtLaunch) private var collapseClustersAtLaunch = false
    @AppStorage(Preference.startEngineAtLaunch) private var startEngineAtLaunch = true

    var body: some View {
        let edited = Binding(get: { draft ?? store.config }, set: { draft = $0 })
        let containerMissing = !FileManager.default.isExecutableFile(atPath: edited.wrappedValue.container)

        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                settingsBody(edited: edited, containerMissing: containerMissing)
                ScrollView {
                    settingsBody(edited: edited, containerMissing: containerMissing)
                }
            }

            Rectangle().fill(Color.sbDivider).frame(height: 1)

            HStack(spacing: 8) {
                Button("Detect automatically") { draft = RuntimeConfig() }
                    .buttonStyle(SBButtonStyle(tone: .normal))
                Spacer()
                Button("Apply", action: apply)
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || draft == store.config)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.sbWell)
        }
        .onDisappear(perform: apply)
    }

    @ViewBuilder
    private func settingsBody(edited: Binding<RuntimeConfig>, containerMissing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SBFormSection(
                title: "General",
                footer: "Closing the window keeps Arca running: in the menu bar, or in the background with its Dock icon when it isn't shown there. ⌘Q quits, and can stop every container and the engine with it. The daily release check queries GitHub; nothing installs until you choose Update."
            ) {
                HStack {
                    Text("Appearance").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    AppearanceSegmentedControl(compact: false)
                }
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start the engine when Arca opens").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                        Text("Containers stay stopped until you start them")
                            .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    }
                    Spacer()
                    Toggle("Start the engine when Arca opens", isOn: $startEngineAtLaunch)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    Text("Collapse Clusters & VMs at launch").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Toggle("Collapse Clusters & VMs at launch", isOn: $collapseClustersAtLaunch)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: collapseClustersAtLaunch) { _, collapsed in
                            store.setColumn(.clusters, collapsed: collapsed)
                        }
                }
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    Text("Show Arca in the menu bar").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Toggle("", isOn: $showMenuBarExtra)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    Text("Menu bar icon in colour").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Toggle("Menu bar icon in colour", isOn: $colourMenuBarIcon)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .disabled(!showMenuBarExtra)
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show CPU and memory in the menu bar").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                        Text("Every running container together, updated every 10 seconds while stats history is on")
                            .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    }
                    Spacer()
                    Toggle("Show CPU and memory in the menu bar", isOn: $menuBarShowsUsage)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .disabled(!showMenuBarExtra)
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    Text("Notify when a job finishes in the background").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Toggle("", isOn: $notify).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                Rectangle().fill(Color.sbHairline).frame(height: 1)
                HStack {
                    Text("Check for new Apple Container releases").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Toggle("", isOn: $checkUpdates)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: checkUpdates) { _, enabled in store.updateCheckChanged(enabled) }
                }
            }

            StatsHistorySection()

            AlertsSettingsSection()

            TerminalSection()

            SBFormSection(
                title: "Apple Container CLI",
                footer: "Every action runs this executable directly with argv arrays, never through a shell."
            ) {
                PathField(title: "container CLI", path: edited.container)
                if containerMissing {
                    VStack(alignment: .leading, spacing: 8) {
                        if store.isBusy(Store.installSubject) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Installing Apple Container…").font(SBFont.bodyMedium)
                                Spacer()
                                if let job = store.installJob {
                                    Button("Show output") { store.present(.output(job)) }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                }
                            }
                        } else if !HostInfo.isAppleSilicon {
                            Text("Apple Container requires Apple silicon.").font(SBFont.secondary).foregroundStyle(Color.sbWarn)
                        } else {
                            Text("No container CLI found at this path. Install Apple Container or pick an existing binary:")
                                .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                            HStack(spacing: 8) {
                                if store.homebrew != nil {
                                    Button("Install with Homebrew") { store.installWithHomebrew() }
                                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                                    Button("Download official installer") { store.installWithOfficialInstaller() }
                                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                                } else {
                                    Button("Download official installer") { store.installWithOfficialInstaller() }
                                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                                }
                            }
                        }
                    }
                    .padding(.leading, 106)
                }
            }
        }
        .padding(16)
    }

    private func apply() {
        if let draft { store.applySettings(draft) }
        draft = nil
    }
}

private struct PathField: View {
    let title: String
    @Binding var path: String
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let found = FileManager.default.isExecutableFile(atPath: path)
        HStack(spacing: 8) {
            Text(title).font(SBFont.bodyMedium).foregroundStyle(Color.sbInk).frame(width: 98, alignment: .leading)
            SBFormTextField(title, text: $path, monospaced: true)
                .focused($fieldFocused)
            Button("Choose…") { chooseExecutable() }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            HStack(spacing: 4) {
                SBStatusGlyph(status: found ? .ok : .warn, size: 8, decorative: true)
                Text(found ? "Found" : "Missing")
                    .font(SBFont.secondaryMedium)
                    .foregroundStyle(found ? Color.sbOk : Color.sbWarn)
            }
            .padding(.horizontal, 7).frame(height: 22)
            .background(found ? Color.sbOkSoft : Color.sbControlFill, in: Capsule())
            .fixedSize()
        }
        .onAppear {
            fieldFocused = false
        }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose \(title)"
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.showsHiddenFiles = true
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) { panel.directoryURL = parent }
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

/// Settings → Stats history: on/off, Delete after N days, Sample every N seconds, and Clear stats history.
private struct StatsHistorySection: View {
    @Environment(Store.self) private var store
    @AppStorage(Preference.statsRetention) private var retentionRaw = StatsRetention.sevenDays.rawValue
    @AppStorage(StatsHistory.sampleIntervalKey) private var intervalSeconds = Int(StatsHistory.sampleIntervalSeconds)
    @ViewState<StatsStorageSummary> private var storageSummary = StatsStorageSummary()
    @ViewState<String> private var daysText = ""
    @ViewState<String> private var intervalText = ""
    /// The days to keep when history is turned on again.
    @ViewState<Int> private var lastDays = StatsRetention.sevenDays.days

    /// ` (1.2 MB, 9 containers)`, or nothing when no history is stored.
    private var savedAmount: String {
        guard !storageSummary.isEmpty else { return "" }
        let count = storageSummary.containerCount
        return " (\(StatsStorageSummary.formatSize(storageSummary.sizeBytes)), \(count) container\(count == 1 ? "" : "s"))"
    }
    @ViewState<Bool> private var confirmClear = false
    @ViewState<Bool> private var confirmTurnOff = false
    @ViewState<Bool> private var clearing = false

    private var retention: StatsRetention {
        StatsRetention(rawValue: retentionRaw) ?? .sevenDays
    }

    private var typedDays: Int? {
        Int(daysText.trimmingCharacters(in: .whitespaces)).flatMap { StatsRetention.dayRange.contains($0) ? $0 : nil }
    }

    private var typedInterval: Int? {
        Int(intervalText.trimmingCharacters(in: .whitespaces)).flatMap { StatsHistory.sampleIntervalRange.contains($0) ? $0 : nil }
    }

    private var footer: String {
        let every = StatsHistory.configuredInterval(intervalSeconds)
        let pace = every == 1 ? "every second" : "every \(every) seconds"
        return "Sampled \(pace) while Arca is running (also in the background). Keeps those samples and "
            + "1-minute buckets for 24 hours (1-second samples take about 5 MB a day per running container), then "
            + "5-minute buckets until they are deleted. arca stats CONTAINER --record 1s samples a container more "
            + "often for a while. The arca stats and arca usage commands read the history in Terminal."
    }

    var body: some View {
        SBFormSection(title: "Stats history", footer: footer) {
            HStack {
                Text("Keep stats history").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                Spacer()
                Toggle("", isOn: Binding(get: { retention.isEnabled }, set: { on in
                    if on {
                        let kept = StatsRetention(days: typedDays ?? lastDays)
                        retentionRaw = kept.rawValue
                        store.setStatsRetention(kept)
                    } else if retention.isEnabled {
                        confirmTurnOff = true
                    }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            SBFormRow("Delete after") {
                numberField(text: $daysText, unit: "days", valid: typedDays != nil,
                            hint: "\(StatsRetention.dayRange.lowerBound) to \(StatsRetention.dayRange.upperBound)") {
                    guard let days = typedDays else { return }
                    lastDays = days
                    guard retention.isEnabled, days != retention.days else { return }
                    let kept = StatsRetention(days: days)
                    retentionRaw = kept.rawValue
                    store.setStatsRetention(kept)
                }
                .disabled(!retention.isEnabled)
            }
            SBFormRow("Sample every") {
                numberField(text: $intervalText, unit: "seconds", valid: typedInterval != nil,
                            hint: "\(StatsHistory.sampleIntervalRange.lowerBound) to \(StatsHistory.sampleIntervalRange.upperBound)") {
                    guard let seconds = typedInterval, seconds != intervalSeconds else { return }
                    intervalSeconds = seconds
                }
            }
            Rectangle().fill(Color.sbHairline).frame(height: 1)
            HStack(spacing: 8) {
                Text(storageSummary.label)
                    .font(SBFont.secondary)
                    .foregroundStyle(Color.sbInk2)
                Spacer()
                Button(clearing ? "Clearing…" : "Clear stats history") {
                    confirmClear = true
                }
                .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                .disabled(clearing || storageSummary.isEmpty)
            }
        }
        .onAppear {
            if retention.isEnabled { lastDays = retention.days }
            daysText = String(lastDays)
            intervalText = String(StatsHistory.configuredInterval(intervalSeconds))
        }
        .task(id: store.statsHistoryRevision) {
            storageSummary = await store.statsStorageSummary()
        }
        .alert("Turn off stats history?", isPresented: $confirmTurnOff) {
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button("Turn off") {
                retentionRaw = StatsRetention.off.rawValue
                store.setStatsRetention(.off)
            }
        } message: {
            Text("Stops recording and deletes the saved history\(savedAmount).")
        }
        .alert("Clear stats history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button("Clear history") {
                clearing = true
                Task {
                    await store.clearStatsHistory()
                    storageSummary = await store.statsStorageSummary()
                    clearing = false
                }
            }
        } message: {
            Text("Deletes the saved history of every container and cluster node\(savedAmount).")
        }
    }
}

extension StatsHistorySection {
    /// A short number field with its unit; the value applies on Return or when the field loses focus, so typing "30"
    /// never applies "3" on the way. Out of range shows the range instead of the unit.
    fileprivate func numberField(text: Binding<String>, unit: String, valid: Bool, hint: String,
                                 apply: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            SBFormTextField("", text: text, monospaced: true, onCommit: apply)
                .frame(width: 64)
            Text(valid ? unit : "\(unit): \(hint)")
                .font(SBFont.secondary)
                .foregroundStyle(valid ? Color.sbInk2 : Color.sbBad)
            Spacer()
        }
    }
}

/// Settings → Alerts: resource alert toggles and threshold/duration pickers.
private struct AlertsSettingsSection: View {
    @Environment(Store.self) private var store

    private var settings: ResourceAlertSettings { store.alertSettings }

    private func binding<T>(_ keyPath: WritableKeyPath<ResourceAlertSettings, T>) -> Binding<T> {
        Binding(
            get: { store.alertSettings[keyPath: keyPath] },
            set: { newValue in
                var copy = store.alertSettings
                copy[keyPath: keyPath] = newValue
                store.updateAlertSettings(copy)
            }
        )
    }

    var body: some View {
        SBFormSection(
            title: "Alerts",
            footer: "Alerts only evaluate while Arca is running (also in the background; CPU and memory alerts there need stats history). Sustained alerts clear 10 points below threshold, with a 30-minute notification cooldown."
        ) {
            HStack {
                Text("Enable resource alerts").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                Spacer()
                Toggle("Enable resource alerts", isOn: binding(\.masterEnabled))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }

            Rectangle().fill(Color.sbHairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                let cpuThresholds = Set(ResourceAlertSettings.cpuThresholdChoices + [settings.cpuThresholdPercent]).sorted()
                let cpuDurations = Set(ResourceAlertSettings.durationChoicesSeconds + [settings.cpuDurationSeconds]).sorted()
                let memThresholds = Set(ResourceAlertSettings.memoryThresholdChoices + [settings.memoryThresholdPercent]).sorted()
                let memDurations = Set(ResourceAlertSettings.durationChoicesSeconds + [settings.memoryDurationSeconds]).sorted()

                HStack(spacing: 8) {
                    Text("High CPU").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Picker("CPU threshold", selection: binding(\.cpuThresholdPercent)) {
                        ForEach(cpuThresholds, id: \.self) { pct in
                            Text("≥ \(pct)%").tag(pct)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 80)
                    .disabled(!settings.masterEnabled || !settings.cpuEnabled)

                    Picker("CPU duration", selection: binding(\.cpuDurationSeconds)) {
                        ForEach(cpuDurations, id: \.self) { secs in
                            Text("for \(ResourceAlertSettings.durationLabel(secs))").tag(secs)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 100)
                    .disabled(!settings.masterEnabled || !settings.cpuEnabled)

                    Toggle("High CPU alert", isOn: binding(\.cpuEnabled))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!settings.masterEnabled)
                }

                Rectangle().fill(Color.sbHairline).frame(height: 1)

                HStack(spacing: 8) {
                    Text("High memory").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Spacer()
                    Picker("Memory threshold", selection: binding(\.memoryThresholdPercent)) {
                        ForEach(memThresholds, id: \.self) { pct in
                            Text("≥ \(pct)%").tag(pct)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 80)
                    .disabled(!settings.masterEnabled || !settings.memoryEnabled)

                    Picker("Memory duration", selection: binding(\.memoryDurationSeconds)) {
                        ForEach(memDurations, id: \.self) { secs in
                            Text("for \(ResourceAlertSettings.durationLabel(secs))").tag(secs)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 100)
                    .disabled(!settings.masterEnabled || !settings.memoryEnabled)

                    Toggle("High memory alert", isOn: binding(\.memoryEnabled))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!settings.masterEnabled)
                }

                Rectangle().fill(Color.sbHairline).frame(height: 1)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Restart loops").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                        Text("3 or more starts within 10 minutes").font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    }
                    Spacer()
                    Toggle("Restart loops alert", isOn: binding(\.restartLoopEnabled))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!settings.masterEnabled)
                }

                Rectangle().fill(Color.sbHairline).frame(height: 1)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Non-zero exits").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                        Text("Unexpected exit code other than 0 (ignores Arca-issued stops)").font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    }
                    Spacer()
                    Toggle("Non-zero exits alert", isOn: binding(\.nonZeroExitEnabled))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!settings.masterEnabled)
                }
            }
            .opacity(settings.masterEnabled ? 1 : 0.55)
        }
    }
}

/// Settings → Terminal: the `arca` command, the optional `docker` link, and the defaults both share with the app.
private struct TerminalSection: View {
    @AppStorage(CLIDefaults.pullAllPlatformsKey) private var pullAllPlatforms = false
    @AppStorage(CLIDefaults.removeWhenStoppedKey) private var removeWhenStopped = false

    var body: some View {
        SBFormSection(
            title: "Terminal",
            footer: "arca is container with a few Docker habits: run --privileged, --sysctl and --size, pulls of this Mac's platform only, and prune that shows what it frees before asking. Every other command goes to container unchanged. The docker link runs docker command lines (ps, run, logs, exec, build, …) as container commands and never calls another docker. Arca never replaces a command it didn't install; while its docker link is in /opt/homebrew/bin, `brew install docker` can't link its own, so remove it first."
        ) {
            TerminalLinkRow(link: .arca, title: "arca command", done: "arca is ready in Terminal", removed: "Removed the arca command")
            Rectangle().fill(Color.sbHairline).frame(height: 1)
            TerminalLinkRow(link: .docker, title: "docker uses Apple Container", done: "docker now uses Apple Container",
                            removed: "Removed Arca's docker command")
            Rectangle().fill(Color.sbHairline).frame(height: 1)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pull only this Mac's platform").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Text("Pull and arca pull fetch \(HostPlatform.platform) instead of every platform an image has")
                        .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                }
                Spacer()
                Toggle("Pull only this Mac's platform", isOn: Binding(get: { !pullAllPlatforms }, set: { pullAllPlatforms = !$0 }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Rectangle().fill(Color.sbHairline).frame(height: 1)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Remove containers when they stop").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                    Text("arca run and arca create add --rm; --keep opts out")
                        .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                }
                Spacer()
                Toggle("Remove containers when they stop", isOn: $removeWhenStopped)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }
    }
}

/// One Terminal link: install, reinstall when it points at another Arca.app, or remove.
private struct TerminalLinkRow: View {
    @Environment(Store.self) private var store
    let link: TerminalLink
    let title: String
    let done: String
    let removed: String
    @ViewState<String?> private var installed: String? = nil
    @ViewState<String?> private var problem: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                Text(status).font(SBFont.secondary).foregroundStyle(problem == nil ? Color.sbInk2 : Color.sbWarn)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if installed == nil {
                Button("Install") { change(install: true) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    .disabled(!TerminalLink.helperExists || link.target == nil)
            } else {
                if let installed, link.isStale(installed) {
                    Button("Reinstall") { change(install: true) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(!TerminalLink.helperExists)
                }
                Button("Remove") { change(install: false) }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
        .onAppear { installed = link.installed }
    }

    private var status: String {
        if let problem { return problem }
        if let installed, link.isStale(installed) {
            return "\(installed) points at an Arca.app that moved, is gone, or is older. Reinstall links it to this one."
        }
        if let installed {
            let others = link.others
            let otherNote = others.isEmpty ? "" : " Another \(link.name) is at \(others.joined(separator: ", ")); Terminal runs whichever comes first on PATH (which -a \(link.name) shows the order)."
            return "Installed at \(installed)" + (link.needsPathNote(for: installed)
                ? ". Add \((installed as NSString).deletingLastPathComponent) to PATH, before any other \(link.name)." : ".") + otherNote
        }
        if !TerminalLink.helperExists { return "Not part of this Arca build." }
        guard let target = link.target else { return "Not installed: another \(link.name) already sits in every folder Arca would use." }
        return "Not installed. Install links \(link.name) at \(target)."
    }

    private func change(install: Bool) {
        do {
            if install { _ = try link.install() } else { try link.remove() }
            problem = nil
            store.showToast(install ? done : removed)
        } catch {
            problem = error.localizedDescription
        }
        installed = link.installed
    }
}
