import AppKit
import Foundation
import UniformTypeIdentifiers
import ArcaCore

// Compose stacks in the Switchboard: the `arca up` projects found by their labels, joined with their compose files.
// Up, Restart and Down run the bundled `arca` command, so the app does exactly what the Terminal command does.

/// When a compose file (with the `.env` beside it and the env files its services name) was last read, and for which
/// project name.
struct ComposeFileStamp: Equatable, Sendable {
    /// The modification date of each of those files, compose file first (nil: missing). Kept per file rather than the
    /// newest one, so deleting an env file or moving an older copy into place also counts as a change.
    var modified: [Date?]
    var projectName: String?
}

/// Arca's own health probe of one container (Apple Container keeps no health state).
struct ComposeProbeState {
    var failures = 0
    var lastProbe = Date.distantPast
    var running = false
    /// The container's start date the probes belong to: a restart (or a recreate under the same name) starts over.
    var started: Date?
}

struct ComposeStacksKey: Equatable {
    let containers: [ContainerRow]
    let networks: [NetworkRecord]
    let files: [String: ComposeFileRead]
    let recents: [String]
}

struct ComposePlansKey: Equatable {
    let stacks: [ComposeStack]
    let containers: [ContainerRow]
    let networks: [NetworkRecord]
    let volumes: [VolumeRecord]
    let images: [ImageRow]
    let dnsDefaults: ContainerDNSDefaults
    let presets: [SizePreset]
    let envTexts: [String: String]
}

extension Store {
    // MARK: Derived

    /// Every stack: those with containers (from their labels) and remembered files whose stack is down.
    var composeStacks: [ComposeStack] {
        let key = ComposeStacksKey(containers: containers, networks: networks, files: composeFiles, recents: composeRecents)
        return composeStacksMemo.get(for: key) {
            ComposeStacks.build(containers: key.containers, networks: key.networks, files: key.files, remembered: key.recents)
        }
    }

    func composeStack(_ name: String) -> ComposeStack? { composeStacks.first { $0.name == name } }

    /// The stack a container belongs to, if `arca up` made it.
    func composeStackName(ofContainer id: String) -> String? {
        ComposeStacks.project(of: containers.first { $0.id == id }?.details?.labels)
    }

    /// What `arca up` would do to each stack whose file could be read, by stack name.
    var composePlans: [String: ComposeStackPlan] {
        let stacks = composeStacks
        let key = ComposePlansKey(stacks: stacks, containers: containers, networks: networks, volumes: volumes, images: images,
                                  dnsDefaults: dnsDefaults, presets: CLIDefaults.load().sizePresets, envTexts: composeEnvTexts)
        return composePlansMemo.get(for: key) {
            let state = ComposeState(containers: key.containers, networks: key.networks, volumes: key.volumes, images: key.images,
                                     dnsDefaults: key.dnsDefaults)
            var plans: [String: ComposeStackPlan] = [:]
            for stack in key.stacks {
                // An env file not read yet (or unreadable) falls back to reading it here, as `arca up` would.
                let plan = ComposeStackPlan.compute(stack, state: state, presets: key.presets,
                                                    envFileText: { key.envTexts[$0] ?? ComposePlanner.readText($0) })
                if let plan { plans[stack.name] = plan }
            }
            return plans
        }
    }

    /// Containers on a network that no stack owns, for Column 01's network groups (stack services show in their stack,
    /// the builder on its own line).
    func plainContainers(on networkName: String) -> [ContainerRow] {
        containers(on: networkName).filter { !$0.isBuilder && ComposeStacks.project(of: $0.details?.labels) == nil }
    }

    /// Networks for Column 01's network groups: the ones `arca up` made show inside their stack instead, unless a
    /// container outside the stack is attached to one (`container run --network shop_front …`), which would
    /// otherwise show nowhere.
    var plainNetworks: [NetworkRecord] {
        effectiveNetworks.filter { ComposeStacks.project(of: $0.labels) == nil || !plainContainers(on: $0.name).isEmpty }
    }

    func stackStatusKind(_ stack: ComposeStack) -> SBStatusKind {
        guard engine.isRunning, !stack.isDown else { return .idle }
        let rows = stack.containers
        if rows.contains(where: { containerIssueText($0) != nil }) {
            return .bad
        }
        // One-shot services (another service waits for them to complete) are done when they have exited.
        let oneShots = Set(stack.services.flatMap { $0.dependsOn.filter { $0.condition == .completed }.map(\.service) })
        let longRunning = stack.services.filter { !oneShots.contains($0.name) && !$0.isOrphan }
        let up = longRunning.filter { $0.container?.running == true }.count
        if up == longRunning.count { return .ok }
        return up == 0 ? .idle : .warn
    }

    /// `running/expected` for a stack header, counting one-shot services only while they run.
    func stackCountText(_ stack: ComposeStack) -> String {
        let oneShots = Set(stack.services.flatMap { $0.dependsOn.filter { $0.condition == .completed }.map(\.service) })
        let expected = stack.services.filter { !oneShots.contains($0.name) && !$0.isOrphan }
        // Count the same services on both sides, so a running one-shot or orphan never reads as "4/3 up".
        return "\(expected.filter { $0.container?.running == true }.count)/\(expected.count) up"
    }

    func toggleStackFold(_ name: String) {
        if foldedStacks.contains(name) { foldedStacks.remove(name) } else { foldedStacks.insert(name) }
    }

    /// Clicking a stack header opens its topology and traces it; clicking it again while traced clears the trace.
    func selectStack(_ name: String) {
        let target = SwitchboardResourceID.stack(name)
        if traceActive && tracedTarget == target && deckMode == .resource && activeTarget == target {
            clearTrace()
        } else {
            focus(target, forceTrace: true)
        }
    }

    // MARK: Sync (after every successful container list)

    func syncCompose() {
        guard !SnapshotMode.isSampleMode else { return }
        // Remember every file a stack was started from, so it still shows (as down) after `arca down`.
        var recents = composeRecents
        for row in containers {
            guard let file = row.details?.labels[ComposeLabels.file], !file.isEmpty, !recents.contains(file) else { continue }
            recents = ComposeRecents.adding(file, to: recents)
        }
        if recents != composeRecents { setComposeRecents(recents) }
        reloadComposeFiles()
        probeComposeHealth()
        observeInventory(SwitchboardInventory(stacks: Set(composeStacks.map(\.name))))
    }

    func setComposeRecents(_ list: [String]) {
        composeRecents = list
        UserDefaults.standard.set(list, forKey: Preference.composeRecents)
        let names = composeRecentNames.filter { list.contains($0.key) }
        if names != composeRecentNames { setComposeRecentNames(names) }
    }

    func setComposeRecentNames(_ names: [String: String]) {
        composeRecentNames = names
        UserDefaults.standard.set(names, forKey: Preference.composeRecentNames)
    }

    /// The project name to read a compose file under: the label of a stack that is up from it, else the `-p` name its
    /// stack last ran under (nil: the file's own name).
    func composeProjectName(forFile path: String) -> String? {
        for row in containers {
            guard let labels = row.details?.labels, labels[ComposeLabels.file] == path,
                  let name = ComposeStacks.project(of: labels) else { continue }
            return name
        }
        return composeRecentNames[path]
    }

    /// Reads the compose files of every stack and remembered file again when they, their `.env` or their services'
    /// env files changed. Off main. A remembered file whose stack is down is read under the `-p` name it last ran under.
    func reloadComposeFiles(force: Bool = false) {
        guard !composeFilesReading else { return }
        var wanted: [String: String?] = [:]
        for row in containers {
            guard let labels = row.details?.labels, let file = labels[ComposeLabels.file], !file.isEmpty else { continue }
            if wanted[file] == nil { wanted[file] = .some(labels[ComposeLabels.project]) }
        }
        for path in composeRecents where wanted[path] == nil { wanted[path] = .some(composeRecentNames[path]) }
        let paths = wanted
        let stamps = force ? [:] : composeFileStamps
        let known = Set(composeFiles.keys)
        let envFiles = composeFiles.mapValues(Self.envFiles)
        composeFilesReading = true
        Task {
            let environment = ProcessInfo.processInfo.environment
            let result = await Task.detached(priority: .utility) { () -> [String: (ComposeFileStamp, ComposeFileRead, [String: String])] in
                var out: [String: (ComposeFileStamp, ComposeFileRead, [String: String])] = [:]
                for (path, projectName) in paths {
                    let stamp = ComposeFileStamp(modified: Self.modified(path, envFiles: envFiles[path] ?? []), projectName: projectName)
                    if known.contains(path), stamps[path] == stamp { continue }
                    let read = ComposeFileRead.read(path: path, projectName: projectName, environment: environment)
                    // Stamp with the env files this read names, so the next pass compares the same set.
                    let names = Self.envFiles(read)
                    let fresh = ComposeFileStamp(modified: Self.modified(path, envFiles: names), projectName: projectName)
                    out[path] = (fresh, read, Self.readEnvTexts(names))
                }
                return out
            }.value
            composeFilesReading = false
            var files = composeFiles
            var texts = composeEnvTexts
            var names = composeRecentNames
            for (path, (stamp, read, envTexts)) in result {
                composeFileStamps[path] = stamp
                files[path] = read
                for name in Self.envFiles(read) { texts[name] = envTexts[name] }
                // A stack up under another name than the file's own (`arca up -p custom`) keeps that name once down.
                if let label = paths[path] ?? nil, let project = read.project, project.name == label {
                    names[path] = project.ownName == label ? nil : label
                }
            }
            // Drop files no stack or remembered entry needs any more, and env files no read file names.
            for path in files.keys where paths[path] == nil { files[path] = nil; composeFileStamps[path] = nil }
            let used = Set(files.values.flatMap(Self.envFiles))
            texts = texts.filter { used.contains($0.key) }
            if files != composeFiles { composeFiles = files }
            if texts != composeEnvTexts { composeEnvTexts = texts }
            if names != composeRecentNames { setComposeRecentNames(names) }
        }
    }

    /// The env files a read compose file's services name.
    nonisolated static func envFiles(_ read: ComposeFileRead) -> [String] {
        Array(Set(read.project?.services.flatMap(\.envFiles) ?? [])).sorted()
    }

    nonisolated static func readEnvTexts(_ paths: [String]) -> [String: String] {
        var texts: [String: String] = [:]
        for path in paths { texts[path] = ComposePlanner.readText(path) }
        return texts
    }

    /// The modification dates of the file, the `.env` beside it and the given env files, in that order (nil for a missing
    /// one), so creating, editing or deleting any of them counts as a change.
    nonisolated static func modified(_ path: String, envFiles: [String] = []) -> [Date?] {
        let fm = FileManager.default
        let env = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(".env").path
        return ([path, env] + envFiles).map { (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
    }

    // MARK: Health

    /// Runs each running service's compose `healthcheck.test` with `container exec` when it is due (every interval, at
    /// least 10 s apart), like `arca up` does while it waits; only while Arca is active.
    func probeComposeHealth() {
        guard engine.isRunning else { return }
        let now = Date()
        var live: Set<String> = []
        for stack in composeStacks {
            for service in stack.services {
                guard let row = service.container, row.running, let check = service.healthcheck, !check.test.isEmpty else { continue }
                live.insert(row.id)
                var state = composeProbes[row.id] ?? ComposeProbeState(started: row.details?.started)
                if state.started != row.details?.started {
                    state = ComposeProbeState(started: row.details?.started)
                    composeProbes[row.id] = state
                    composeHealth[row.id] = nil
                }
                guard NSApplication.shared.isActive, !PerfMode.isEnabled, !state.running, now.timeIntervalSince(state.lastProbe) >= ComposeHealth.probeInterval(check) else { continue }
                state.running = true
                state.lastProbe = now
                composeProbes[row.id] = state
                let command = config.nativeCommand(["exec", row.id] + check.test)
                let started = row.details?.started
                let timeout = min(30, max(2, check.timeout))
                Task {
                    let passed = ((try? await Runner.run(command, timeout: timeout))?.status ?? 1) == 0
                    // A probe of a container that restarted meanwhile says nothing about the new run.
                    guard var state = composeProbes[row.id], state.started == started else { return }
                    state.running = false
                    let sinceStart = started.map { Date().timeIntervalSince($0) }
                    let previous = composeHealth[row.id]
                    if passed { state.failures = 0 }
                    else if ComposeHealth.countsFailure(sinceStart: sinceStart, startPeriod: check.startPeriod, previous: previous) {
                        state.failures += 1
                    }
                    composeProbes[row.id] = state
                    let health = ComposeHealth.next(passed: passed, failures: state.failures, retries: check.retries,
                                                    sinceStart: sinceStart, startPeriod: check.startPeriod, previous: previous)
                    if composeHealth[row.id] != health { composeHealth[row.id] = health }
                }
            }
        }
        // Stopped or deleted containers have no health.
        for id in composeProbes.keys where !live.contains(id) { composeProbes[id] = nil }
        for id in composeHealth.keys where !live.contains(id) { composeHealth[id] = nil }
    }

    // MARK: Actions

    private func arcaCommand(_ arguments: [String], folder: String?) -> Command? {
        guard TerminalLink.helperExists else {
            showToast("This Arca build has no arca command; rebuild it with scripts/build-app.sh")
            return nil
        }
        var environment = RuntimeConfig.toolEnvironment
        environment["ARCA_CONTAINER"] = config.container
        return Command(TerminalLink.helper, arguments, directory: folder, environment: environment)
    }

    private func runStack(_ title: String, _ stack: ComposeStack, _ arguments: [String], timeout: TimeInterval) {
        // Without a readable file, run where `arca` finds no compose file, so it goes by the stack's labels: in the
        // file's folder it would load that broken (or other project's) file and fail, and a deleted folder can't be
        // the working directory at all.
        let folder = stack.project == nil ? "/" : stack.file.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        guard let command = arcaCommand(arguments, folder: folder) else { return }
        // `arca` stops, deletes and starts the stack's containers itself: like Arca's own Stop/Start, those exits and
        // starts are not "unexpected exit" or "restart loop" alerts.
        markArcaIssuedLifecycle(containerIDs: Array(Set(stack.containers.map(\.id) + stack.services.map(\.containerName))))
        let preview = "arca " + arguments.map(Command.quote).joined(separator: " ")
        perform(title, command: command, subject: "stack " + stack.name, cliPreview: preview, timeout: timeout, target: .stack(stack.name))
    }

    /// The `-f FILE` arguments when the file can be read, so down/restart use its stop grace periods and signals.
    private func fileArguments(_ stack: ComposeStack) -> [String] {
        guard let file = stack.file, stack.project != nil else { return [] }
        return ["-f", file]
    }

    func stackUp(_ stack: ComposeStack) {
        guard let file = stack.file, stack.project != nil else {
            showToast(stack.fileProblem ?? "\(stack.name) has no compose file Arca can read")
            return
        }
        setComposeRecents(ComposeRecents.adding(file, to: composeRecents))
        // Builds and pulls can take a while; `arca up -d` returns once every service started (and waited-for ones are healthy).
        runStack("Up \(stack.name)", stack, ["up", "-d", "-f", file, "-p", stack.name], timeout: 3600)
    }

    func stackRestart(_ stack: ComposeStack) {
        runStack("Restart \(stack.name)", stack, ["compose"] + fileArguments(stack) + ["-p", stack.name, "restart"], timeout: 600)
    }

    func confirmStackDown(_ stack: ComposeStack) {
        let made = stack.networks.filter { !$0.external }
        // Up needs a readable compose file (`stackUp`), so only promise it when there is one.
        let file = stack.project == nil ? nil : stack.file.map { URL(fileURLWithPath: $0).lastPathComponent }
        confirm(
            title: "Take \(stack.name) down?",
            message: "Volumes stay." + (file.map { " Up starts it again from \($0)." } ?? ""),
            groups: [
                ConfirmGroup("Containers deleted", stack.containers.map { .container($0.name, $0.running ? "running" : $0.state) }),
                ConfirmGroup("Networks deleted", made.map { .network($0.name, $0.subnet.isEmpty ? nil : $0.subnet) })
            ],
            commands: ["arca " + (["down"] + fileArguments(stack) + ["-p", stack.name]).map(Command.quote).joined(separator: " ")],
            confirmTitle: "Down"
        ) { [self] in
            runStack("Down \(stack.name)", stack, ["down"] + fileArguments(stack) + ["-p", stack.name], timeout: 600)
        }
    }

    /// Stops showing a stack that is down (its file stays where it is).
    func forgetStack(_ stack: ComposeStack) {
        guard stack.isDown, let file = stack.file else { return }
        setComposeRecents(composeRecents.filter { $0 != file })
        if composeRecentNames[file] != nil { setComposeRecentNames(composeRecentNames.filter { $0.key != file }) }
        composeFiles[file] = nil
        composeFileStamps[file] = nil
        observeInventory(SwitchboardInventory(stacks: Set(composeStacks.map(\.name))))
    }

    /// Adds a compose file to the Switchboard (shown as a down stack until Up), then opens it.
    func addComposeFile(_ path: String) {
        setComposeRecents(ComposeRecents.adding(path, to: composeRecents))
        composeFileStamps[path] = nil
        // Under the name its stack runs (or last ran) under, the way the next reload reads it.
        let projectName = composeProjectName(forFile: path)
        let read = ComposeFileRead.read(path: path, projectName: projectName, environment: ProcessInfo.processInfo.environment)
        composeFiles[path] = read
        let envFiles = Self.envFiles(read)
        for (name, text) in Self.readEnvTexts(envFiles) { composeEnvTexts[name] = text }
        composeFileStamps[path] = ComposeFileStamp(modified: Self.modified(path, envFiles: envFiles), projectName: projectName)
        observeInventory(SwitchboardInventory(stacks: Set(composeStacks.map(\.name))))
        switch read {
        case .loaded(let project):
            if containers.contains(where: { ComposeStacks.project(of: $0.details?.labels) == project.name }) {
                showToast("\(project.name) is already up")
            }
            focus(.stack(project.name), subTab: .overview, rememberSubTab: false, noTrace: true)
        case .failed(let problem):
            showToast(problem)
        }
    }

    func chooseComposeFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.yaml]
        panel.message = "Choose a compose file to show as a stack"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addComposeFile(url.path)
    }

    static func isComposeFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"].contains(name)
            || (name.hasPrefix("compose.") || name.hasPrefix("docker-compose.")) && (name.hasSuffix(".yaml") || name.hasSuffix(".yml"))
    }

    func openComposeFileInEditor(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// The last lines of every service's log, merged in time order for the stack's Logs tab.
    func stackLogs(_ stack: ComposeStack, lines: Int = 200) async -> [ComposeStackLogs.Line] {
        if SnapshotMode.isSampleMode { return SnapshotSampleData.stackLogs(stack) }
        let config = self.config
        var logs: [(service: String, text: String)] = []
        await withTaskGroup(of: (Int, String, String).self) { group in
            for (index, service) in stack.services.enumerated() {
                guard let row = service.container else { continue }
                group.addTask {
                    let result = try? await Runner.run(config.nativeCommand(["logs", "-n", String(lines), row.id]), timeout: 15)
                    return (index, service.name, TerminalText.clean(result?.combined ?? ""))
                }
            }
            var collected: [(Int, String, String)] = []
            for await item in group { collected.append(item) }
            logs = collected.sorted { $0.0 < $1.0 }.map { (service: $0.1, text: $0.2) }
        }
        return ComposeStackLogs.merge(logs)
    }
}
