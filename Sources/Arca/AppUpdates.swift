import SwiftUI
import AppKit
import ArcaCore

/// Checking for updates and bringing Arca itself up to date. One check covers Arca (a source build's commit against
/// `main` on GitHub, or for a downloaded copy the newest GitHub release, `AppUpdater.swift`) and Apple Container (its newest release, and what Homebrew offers when Homebrew installed it); the
/// BuildKit builder follows the engine (`BuilderImage`). `updateEngine` in `Setup.swift` installs a new engine.
extension Store {
    static let arcaUpdateSubject = "arca update"

    // MARK: What the last check found

    var engineUpdateState: EngineUpdateState {
        let homebrew = homebrewOffer != nil && ReleaseVersion.managedByHomebrew(config.container) ? homebrewOffer : nil
        return EngineUpdateState.of(installed: installedVersion, latest: latestRelease, homebrew: homebrew)
    }
    /// A newer Apple Container this Mac can get now: not while Homebrew, which installed it, still offers the old one.
    var availableUpdate: InstallerPackage? {
        if case .available(let package) = engineUpdateState { return package }
        return nil
    }
    /// The comparison for this very build; one saved before an update says nothing any more.
    var arcaComparison: SourceUpdate? {
        guard let arcaBuild, let arcaUpdate, arcaUpdate.base == arcaBuild.commit else { return nil }
        return arcaUpdate
    }
    /// New changes on `main`. A build of a branch isn't an old `main`, so it is never offered one.
    var availableArcaUpdate: SourceUpdate? {
        arcaComparison.flatMap { $0.count > 0 && !$0.diverged ? $0 : nil }
    }
    /// The line behind the update dot, in the host popover and the menu bar panel; nil with nothing to update, or while Settings
    /// has the daily check off.
    var updateSummary: String? {
        guard updateCheckEnabled else { return nil }
        let arca = availableArcaUpdate.map { "Arca has \($0.summary)" } ?? availableArcaRelease.map { "Arca \($0.version) available" }
        return switch (arca, availableUpdate) {
        case (nil, nil): nil
        case (let arca?, nil): arca
        case (nil, let engine?): "Apple Container \(engine.version) available"
        case (_?, let engine?): "Arca and Apple Container \(engine.version) available"
        }
    }
    /// The builder was made by an earlier engine; the next build replaces it.
    var builderOutdated: Bool {
        engine.isRunning && BuilderImage.isOutdated(builderStatus, configured: configuredBuilderImage)
    }

    struct EngineUpdatePlan {
        var text: String
        /// Whether Arca can install it.
        var inPlace: Bool
    }
    /// How `update` gets onto this Mac.
    func engineUpdatePlan(_ update: InstallerPackage) -> EngineUpdatePlan {
        let path = config.container
        if let installedVersion, ReleaseVersion.isMajorUpgrade(update.version, from: installedVersion) {
            return .init(text: "A new major version may need its own upgrade steps; review the release notes first.", inPlace: false)
        }
        if ReleaseVersion.managedByHomebrew(path) {
            return .init(text: "Arca updates it with Homebrew (brew upgrade container).", inPlace: true)
        }
        guard ReleaseVersion.installedByPackage(path) else {
            return .init(text: "Apple's installer replaces \(ReleaseVersion.packagePath), not \(path); update that copy yourself.", inPlace: false)
        }
        return .init(text: "Arca downloads Apple's signed installer; macOS Installer asks for your password, Arca never sees it.", inPlace: true)
    }

    // MARK: Checking

    /// Asks for new versions. The automatic check runs once a day, only while Settings has it on, and is quiet about
    /// failures; `manual` (the Updates sheet) always asks.
    func checkForUpdates(manual: Bool = false) async {
        guard !SnapshotMode.isSampleMode, !PerfMode.isEnabled, !checkingUpdates else { return }
        let now = Date()
        guard manual || (updateCheckEnabled
            && UpdateSchedule.isDue(now: now, lastCheck: lastUpdateCheck, lastAttempt: lastUpdateAttempt)) else { return }
        lastUpdateAttempt = now
        checkingUpdates = true
        defer { checkingUpdates = false }

        async let engineDone = checkEngine()
        async let arcaDone = checkArca()
        let done = await (engineDone, arcaDone)
        guard done.0, done.1 else { return }
        lastUpdateCheck = Date()
        UserDefaults.standard.set(lastUpdateCheck, forKey: Preference.lastUpdateCheck)
    }

    /// False when an answer is missing, so the check is tried again sooner.
    private func checkEngine() async -> Bool {
        let managed = ReleaseVersion.managedByHomebrew(config.container)
        async let formula = managed ? Self.homebrewVersion() : nil
        do {
            let package = try await Self.latestPackage()
            let offer = await formula
            engineCheckError = nil
            if latestRelease != package {
                latestRelease = package
                UserDefaults.standard.set(try? JSONEncoder().encode(package), forKey: Preference.latestRelease)
            }
            // Without an answer the last known offer stays, so a brew that lagged a moment ago isn't taken as current.
            if !managed || offer != nil, homebrewOffer != offer {
                homebrewOffer = offer
                UserDefaults.standard.set(offer, forKey: Preference.homebrewOffer)
            }
            homebrewSilent = managed && offer == nil
            // With nothing newer released, what Homebrew offers doesn't matter.
            return !homebrewSilent || engineUpdateState == .upToDate
        } catch {
            _ = await formula
            engineCheckError = error.localizedDescription
            return false
        }
    }

    private static func homebrewVersion() async -> String? {
        guard let (data, response) = try? await URLSession.shared.data(from: HomebrewFormula.containerAPI),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return HomebrewFormula.stable(data)
    }

    private func checkArca() async -> Bool {
        guard let build = arcaBuild else {
            // A downloaded copy records no commit; it compares versions with GitHub's releases instead.
            if AppInfo.isPackaged { return await checkArcaRelease() }
            return true
        }
        await readArcaCheckout()
        do {
            var request = URLRequest(url: SourceUpdate.compareAPI(base: build.commit))
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 404 {
                setArcaUpdate(nil)
                arcaCheckError = "GitHub doesn't have commit \(build.shortCommit), which this copy was built from, so there is nothing to compare it with."
                return true
            }
            try Self.expectSuccess(response, from: "GitHub")
            guard let update = SourceUpdate.parse(data, base: build.commit) else {
                throw ArcaError.message("GitHub's answer could not be read. Try again later.")
            }
            arcaCheckError = nil
            setArcaUpdate(update)
            return true
        } catch {
            arcaCheckError = error.localizedDescription
            return false
        }
    }

    private func setArcaUpdate(_ update: SourceUpdate?) {
        guard arcaUpdate != update else { return }
        arcaUpdate = update
        UserDefaults.standard.set(update.flatMap { try? JSONEncoder().encode($0) }, forKey: Preference.arcaUpdate)
    }

    // MARK: Updating Arca

    private static func git(_ folder: String, _ arguments: [String]) -> Command {
        Command("/usr/bin/git", ["-C", folder] + arguments, environment: SourceCheckout.gitEnvironment(RuntimeConfig.toolEnvironment))
    }

    /// Reads whether the folder this copy was built in can be updated, into `arcaUpdateProblem`.
    @discardableResult
    private func readArcaCheckout() async -> String? {
        guard let build = arcaBuild else { return nil }
        let problem: String?
        if !FileManager.default.fileExists(atPath: build.folder + "/scripts/build-app.sh") {
            problem = "The folder this copy was built in, \(build.folder), is gone. Clone Arca again and build it there."
        } else if !FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) {
            problem = "Arca can't replace itself in \(Bundle.main.bundleURL.deletingLastPathComponent().path)."
        } else if let output = try? await Runner.checked(Self.git(build.folder, SourceCheckout.statusArguments), timeout: 20),
                  let checkout = SourceCheckout(status: output) {
            problem = checkout.problem
        } else {
            problem = "git can't read \(build.folder)."
        }
        if arcaUpdateProblem != problem { arcaUpdateProblem = problem }
        return problem
    }

    /// Fast-forwards the folder this copy was built in to `main`, builds it beside the running app, then swaps the new
    /// bundle in and reopens Arca. The running copy stays as it is until the build has succeeded; the engine and its
    /// containers aren't touched.
    func updateArca() {
        guard let build = arcaBuild else { return }
        let app = Bundle.main.bundleURL
        run("Update Arca", subject: Self.arcaUpdateSubject, showOutput: true) { [self] job in
            if let problem = await readArcaCheckout() { throw ArcaError.message(problem) }
            job.note("Fetching \(SourceUpdate.branch) from \(SourceUpdate.remote)…")
            try await stream(Self.git(build.folder, ["fetch", "--no-tags", SourceUpdate.remote, SourceUpdate.branch]), into: job, timeout: 300)
            // The commit itself: FETCH_HEAD moves if anything else fetches in this folder meanwhile.
            let latest = try await commit("FETCH_HEAD", in: build.folder)
            job.note("Updating \(build.folder) to \(latest.prefix(7))…")
            try await stream(Self.git(build.folder, ["merge", "--ff-only", latest]), into: job, timeout: 120)
            guard try await commit("HEAD", in: build.folder) == latest else {
                throw ArcaError.message("\(build.folder) has commits that aren't on GitHub, so it is not \(SourceUpdate.branch). Update it with git yourself.")
            }

            job.note("Building. Arca keeps running meanwhile; this takes a few minutes…")
            let staged = URL(fileURLWithPath: build.folder).appendingPathComponent(".build/update/Arca.app")
            try? FileManager.default.removeItem(at: staged)
            var environment = SourceCheckout.gitEnvironment(RuntimeConfig.toolEnvironment)
            environment["ARCA_APP_PATH"] = staged.path
            var script = Command("/bin/bash", [build.folder + "/scripts/build-app.sh"], directory: build.folder, environment: environment)
            // Cancel must end swift build too, or it keeps compiling and holds the lock on .build.
            script.stopsChildren = true
            try await stream(script, into: job, timeout: 3600)
            let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
            guard SourceBuild(info: { info?[$0] })?.commit == latest else {
                throw ArcaError.message("The build isn't \(latest.prefix(7)). The running Arca was not replaced.")
            }
            try await stream(Command("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]), into: job, timeout: 60)

            try await waitUntilIdle(job)
            job.note("Replacing \(app.path) and reopening Arca…")
            try replace(app, with: staged)
            try relaunch(app)
        }
    }

    private func commit(_ name: String, in folder: String) async throws -> String {
        try await Runner.checked(Self.git(folder, ["rev-parse", "--verify", name + "^{commit}"]), timeout: 20)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reopening ends running jobs and drops typed input, so it waits for both.
    func waitUntilIdle(_ job: Job) async throws {
        var told = false
        while jobs.contains(where: { $0.isRunning && $0.id != job.id }) || confirmation != nil
            || sheet?.dismissesOnBackdropTap == false || hasOpenDraft {
            if !told { job.note("Built. Arca reopens once running jobs have finished and open forms are closed."); told = true }
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// The Deck's New panel is open with something typed in the form it shows; its drafts aren't saved. (The build
    /// folder is, and Run's other fields start with a value.)
    private var hasOpenDraft: Bool {
        guard deckMode == .create else { return false }
        return switch createSubMode {
        case .run: [runDraftImage, runDraftName, runDraftHostPort, runDraftContainerPort, runDraftVolume, runDraftEnv].contains { !$0.isEmpty }
        case .pull: !pullDraftRef.isEmpty
        case .build: !buildDraftCommand.isEmpty
        }
    }

    private func replace(_ app: URL, with staged: URL) throws {
        let fm = FileManager.default
        // On the app's own volume, so the swap is a rename.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        let copy = work.appendingPathComponent(app.lastPathComponent)
        try fm.moveItem(at: staged, to: copy)
        _ = try fm.replaceItemAt(app, withItemAt: copy)
    }

    /// Starts the new bundle's `arca-cli __relaunch`, which opens Arca again once this process has exited, then quits.
    func relaunch(_ app: URL) throws {
        let helper = Process()
        helper.executableURL = app.appendingPathComponent("Contents/MacOS/\(DockerCommand.helperName)")
        helper.arguments = [ArcaCLI.relaunchCommand, String(ProcessInfo.processInfo.processIdentifier), app.path]
        try helper.run()
        // Reopening is a launch, which would start an engine that was stopped on purpose.
        if case .stopped = engine {
            UserDefaults.standard.set(Date().addingTimeInterval(180), forKey: Preference.keepEngineStoppedUntil)
        }
        Task { @MainActor in
            // Long enough for the job to end as succeeded.
            try? await Task.sleep(for: .milliseconds(500))
            quitNow()
        }
    }

    // MARK: The builder

    /// Makes the builder again with the engine's image now instead of at the next build.
    func confirmRecreateBuilder() {
        guard let builder = builderStatus, let image = configuredBuilderImage else { return }
        let debug = builderDebugRunning
        let start = ["builder", "start"] + (debug ? ["--debug"] : [])
        confirm(
            title: "Recreate the builder?",
            message: "Its build cache is deleted, so the next build starts from scratch." + (builder.running ? " Any build in progress stops." : ""),
            items: [.builder(builder.id, "\(BuilderImage.version(builder.image)) → \(BuilderImage.version(image))")],
            commands: [Self.cli(start)] + (builder.running ? [] : [Self.cli(["builder", "stop"])]),
            confirmTitle: "Recreate"
        ) { [self] in
            let snapshot = config
            run("Recreate builder", subject: "builder", cliPreview: Self.cli(start), target: .builder) { [self] job in
                try await stream(snapshot.nativeCommand(start), into: job, timeout: 600)
                // One that was stopped stays stopped.
                if !builder.running { try await stream(snapshot.nativeCommand(["builder", "stop"]), into: job, timeout: 120) }
            }
        }
    }

    /// Sample values for the Updates sheet's captures.
    func applySnapshotUpdates(pending: Bool) {
        guard SnapshotMode.isSampleMode else { return }
        let build = SourceBuild(commit: String(repeating: "9c4a5c90", count: 5), folder: "/Users/dev/arca", modified: false)
        let image = "ghcr.io/apple/container-builder-shim/builder:"
        arcaBuild = build
        arcaUpdate = SourceUpdate(base: build.commit, count: pending ? 3 : 0, changes: pending ? [
            "Check for Arca, Apple Container and builder updates in one place (#48)",
            "Keep the BuildKit builder out of the container lists (#47)",
            "Start a stopped engine when Arca opens, with a switch in Settings (#46)"] : [], diverged: false)
        latestRelease = InstallerPackage(version: pending ? "1.8.1" : "1.8.0", url: InstallerPackage.releasesPage, size: 0)
        configuredBuilderImage = pending ? image + "0.14.0" : builderStatus?.image
        lastUpdateCheck = Date()
    }
}

// MARK: - Updates sheet

/// Arca ▸ Check for Updates…: Arca, Apple Container and the builder, each with its version, what is new and the one
/// button that updates it. Opening it checks.
struct UpdatesView: View {
    @Environment(Store.self) private var store
    @AppStorage(Preference.updateCheck) private var checkDaily = true
    @AppStorage(Preference.appUpdatePrereleases) private var includePrereleases = AppInfo.parsedVersion?.isPrerelease ?? false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    arcaCard
                    engineCard
                    builderCard
                }
                .padding(16)
            }
            Rectangle().fill(Color.sbDivider).frame(height: 1)
            HStack(spacing: 8) {
                Toggle("Check every day", isOn: $checkDaily)
                    .toggleStyle(.checkbox).font(SBFont.body)
                    .onChange(of: checkDaily) { _, enabled in store.updateCheckEnabled = enabled }
                Spacer()
                if store.checkingUpdates {
                    ProgressView().controlSize(.small)
                } else if store.lastUpdateCheck != .distantPast {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(checkedText(now: context.date)).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
                    }
                }
                Button(store.checkingUpdates ? "Checking…" : "Check again") { Task { await store.checkForUpdates(manual: true) } }
                    .buttonStyle(SBButtonStyle(tone: .normal))
                    .disabled(store.checkingUpdates)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.sbWell)
        }
        .onAppear {
            // Coming back from an update's output doesn't ask GitHub again. Its own task, not `.task`: closing the sheet
            // would cancel the check, leave "cancelled" as its answer and hold the daily check back for an hour.
            guard Date().timeIntervalSince(store.lastUpdateCheck) > 60 else { return }
            Task { await store.checkForUpdates(manual: true) }
        }
    }

    private func checkedText(now: Date) -> String {
        guard now.timeIntervalSince(store.lastUpdateCheck) >= 60 else { return "Checked just now" }
        return "Checked " + store.lastUpdateCheck.formatted(.relative(presentation: .named).locale(Locale(identifier: "en_US")))
    }

    // MARK: Arca

    private var arcaVersion: String {
        AppInfo.version + (store.arcaBuild.map { " · \($0.shortCommit)" + ($0.modified ? " with local changes" : "") } ?? "")
    }

    @ViewBuilder private var arcaCard: some View {
        if AppInfo.isPackaged { releaseCard } else { sourceCard }
    }

    /// A downloaded copy: the newest release on GitHub.
    @ViewBuilder private var releaseCard: some View {
        let release = store.availableArcaRelease
        let route = store.appUpdateRoute
        UpdateRow(name: "Arca", version: arcaVersion, available: release != nil, status: releaseStatus(release, route: route)) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
        } details: {
            if let release {
                Link("Release notes", destination: release.page).font(SBFont.secondaryMedium)
            }
            Toggle("Include release candidates", isOn: $includePrereleases)
                .toggleStyle(.checkbox).font(SBFont.secondary)
                // A check that is already running would ignore the change.
                .disabled(store.checkingUpdates)
                .onChange(of: includePrereleases) { _, _ in
                    store.setArcaRelease(nil)
                    Task { await store.checkForUpdates(manual: true) }
                }
        } action: {
            if let job = store.jobs.first(where: { $0.subject == Store.arcaUpdateSubject && $0.isRunning }) {
                Button("Show progress") { store.present(.output(job)) }.buttonStyle(SBButtonStyle(tone: .normal))
            } else if let release {
                switch route {
                case .inPlace, .homebrew:
                    Button("Update and reopen") { store.installArcaRelease(release) }
                        .buttonStyle(SBButtonStyle(tone: .primary))
                        .help(route == .inPlace
                              ? "Downloads the release, checks its checksum, Developer ID signature and notarization, then reopens Arca. Containers keep running."
                              : "Runs brew upgrade --cask \(AppUpdateRoute.caskName), then reopens Arca. Containers keep running.")
                case .source, .manual:
                    Button("Download") { NSWorkspace.shared.open(release.diskImage ?? release.page) }
                        .buttonStyle(SBButtonStyle(tone: .primary))
                }
            }
        }
    }

    private func releaseStatus(_ release: AppRelease?, route: AppUpdateRoute) -> String {
        if let release {
            let text = "\(release.version) is available."
            switch route {
            case .inPlace: return text + " Arca checks the download, replaces itself and reopens; containers keep running."
            case .homebrew: return text + " Arca updates it with Homebrew and reopens; containers keep running."
            case .manual(let reason): return text + " " + reason
            case .source: return text
            }
        }
        if let error = store.arcaCheckError { return error }
        guard store.lastUpdateCheck != .distantPast else { return store.checkingUpdates ? "Checking…" : "Not checked yet" }
        return store.checkingUpdates ? "Checking…" : "Up to date" + (Store.appUpdatesIncludePrereleases ? ", release candidates included" : "")
    }

    /// A build from a checkout: what `main` has that it lacks.
    @ViewBuilder private var sourceCard: some View {
        let update = store.availableArcaUpdate
        UpdateRow(name: "Arca", version: arcaVersion, available: update != nil, status: arcaStatus) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
        } details: {
            if let update {
                ChangeList(update: update)
                if let problem = store.arcaUpdateProblem {
                    Text(problem).font(SBFont.secondary).foregroundStyle(Color.sbWarn).fixedSize(horizontal: false, vertical: true)
                }
            }
        } action: {
            if let job = store.jobs.first(where: { $0.subject == Store.arcaUpdateSubject && $0.isRunning }) {
                Button("Show progress") { store.present(.output(job)) }.buttonStyle(SBButtonStyle(tone: .normal))
            } else if update != nil {
                Button("Update and reopen") { store.updateArca() }
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .disabled(store.arcaUpdateProblem != nil)
                    .help("Pulls and builds Arca's source, then reopens Arca. Containers keep running.")
            }
        }
    }

    private var arcaStatus: String {
        guard store.arcaBuild != nil else {
            return "This copy doesn't say which commit it was built from. Build it with scripts/build-app.sh in a git checkout to check for updates."
        }
        if let error = store.arcaCheckError { return error }
        guard let comparison = store.arcaComparison else { return store.checkingUpdates ? "Checking…" : "Not checked yet" }
        if comparison.diverged {
            return "Built from a branch" + (comparison.count > 0 ? "; main has \(comparison.summary) it lacks." : " that is ahead of main.")
        }
        return comparison.count == 0 ? "Up to date with main" : "\(comparison.summary) on main. Arca rebuilds itself and reopens; containers keep running."
    }

    // MARK: Apple Container

    @ViewBuilder private var engineCard: some View {
        let update = store.availableUpdate
        UpdateRow(name: "Apple Container", version: store.installedVersion ?? "", available: update != nil, status: engineStatus(update)) {
            SBIcon(kind: .engine, size: 16, color: .sbInk2)
        } details: {
            if let release = newerRelease {
                Link("Release notes", destination: ReleaseVersion.notes(release)).font(SBFont.secondaryMedium)
            }
        } action: {
            if let job = store.jobs.first(where: { $0.subject == "engine" && $0.isRunning }) {
                Button("Show progress") { store.present(.output(job)) }.buttonStyle(SBButtonStyle(tone: .normal))
            } else if let update, store.engineUpdatePlan(update).inPlace {
                Button("Update") { store.confirmUpdateEngine(update) }.buttonStyle(SBButtonStyle(tone: .primary))
            } else if store.engine == .missingCLI {
                Button("Set up") { store.present(.engine) }.buttonStyle(SBButtonStyle(tone: .normal))
            }
        }
    }

    private var newerRelease: String? {
        switch store.engineUpdateState {
        case .available(let package): package.version
        case .waitingForHomebrew(let version, _): version
        case .unknown, .upToDate: nil
        }
    }

    private func engineStatus(_ update: InstallerPackage?) -> String {
        if store.engine == .missingCLI { return "Not installed" }
        if let update {
            if store.homebrewSilent {
                return "\(update.version) is out, but Homebrew didn't answer, so it may not have it yet. Update asks it again before anything stops."
            }
            return "\(update.version) is available. " + store.engineUpdatePlan(update).text
        }
        if let error = store.engineCheckError { return error }
        switch store.engineUpdateState {
        case .waitingForHomebrew(let version, let homebrew):
            return "\(version) is out, but Homebrew still has \(homebrew). Arca offers it once Homebrew does."
        case .upToDate: return "Up to date"
        case .unknown, .available: return store.checkingUpdates ? "Checking…" : "Not checked yet"
        }
    }

    // MARK: Builder

    @ViewBuilder private var builderCard: some View {
        let outdated = store.builderOutdated
        UpdateRow(name: "BuildKit builder", version: builderVersion, available: false, status: builderStatusText) {
            SBIcon(kind: .builder, size: 16, color: .sbInk2)
        } details: {
        } action: {
            if outdated || store.isBusy("builder") {
                Button(store.isBusy("builder") ? "Working…" : "Recreate now") { store.confirmRecreateBuilder() }
                    .buttonStyle(SBButtonStyle(tone: .normal))
                    .disabled(store.isBusy("builder"))
            }
        }
    }

    private var builderVersion: String {
        (store.builderStatus?.image).flatMap { $0.isEmpty ? nil : BuilderImage.version($0) } ?? store.configuredBuilderImage.map(BuilderImage.version) ?? ""
    }

    private var builderStatusText: String {
        guard store.engine.isRunning else { return "Follows Apple Container. Start the engine to see its version." }
        if store.builderOutdated, let image = store.configuredBuilderImage {
            return "Made by an earlier engine; this one uses \(BuilderImage.version(image)). The next build recreates it, and its build cache starts over."
        }
        guard store.builderStatus != nil else { return "Follows Apple Container. The first build creates it." }
        return "Follows Apple Container, and matches the installed version"
    }
}

/// One thing that can be updated: icon, name and version, a line on where it stands, details and its button.
private struct UpdateRow<Icon: View, Details: View, Action: View>: View {
    let name: String
    let version: String
    let available: Bool
    let status: String
    @ViewBuilder let icon: Icon
    @ViewBuilder let details: Details
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(name).font(SBFont.wordmark).foregroundStyle(Color.sbInk)
                    if !version.isEmpty { Text(version).font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).textSelection(.enabled) }
                    if available {
                        Circle().fill(Color.sbAccent).frame(width: 6, height: 6).accessibilityLabel("Update available")
                    }
                }
                Text(status).font(SBFont.body).foregroundStyle(Color.sbInk2).fixedSize(horizontal: false, vertical: true)
                details
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
        .padding(12)
        .background(available ? Color.sbAccentSoft : Color.sbWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(available ? Color.sbAccentLine : Color.sbHairline, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The titles of the newest changes, and all of them on GitHub.
private struct ChangeList: View {
    let update: SourceUpdate
    private let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(update.changes.prefix(shown).enumerated()), id: \.offset) { _, change in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(Color.sbInk3).accessibilityHidden(true)
                    Text(change).foregroundStyle(Color.sbInk).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(change)
                }
                .font(SBFont.body)
            }
            Link(update.count > shown ? "All \(update.count) on GitHub" : "Show on GitHub", destination: update.page).font(SBFont.secondaryMedium)
        }
    }
}
