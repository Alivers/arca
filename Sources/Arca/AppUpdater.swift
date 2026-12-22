import SwiftUI
import AppKit
import CryptoKit
import Security
import ArcaCore

/// This copy of Arca: its version as `scripts/build-app.sh` wrote it, and how it was signed.
enum AppInfo {
    static func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
    /// The full version (`1.0.0-rc.1`), from `ArcaVersion`; `CFBundleShortVersionString` holds only `1.0.0`.
    static var version: String { info(AppUpdateRoute.versionKey) ?? info("CFBundleShortVersionString") ?? "development build" }
    static var build: String { info("CFBundleVersion") ?? "0" }
    static var parsedVersion: AppVersion? { AppVersion(version) }
    /// `release` for builds `scripts/release.sh` signed with a Developer ID; anything else is a source build.
    static var distribution: String? { info(AppUpdateRoute.distributionKey) }
    static var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? LegacyMigration.bundleIdentifier }
    /// The Developer ID team that signed the running app, nil when ad-hoc signed.
    static let teamIdentifier: String? = AppSignature.teamIdentifierOfRunningApp()

    /// The standard About panel, with the full version (the default shows only `CFBundleShortVersionString`).
    static func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationVersion: version,
            .version: distribution == "release" ? "build \(build)" : "built from source, build \(build)"])
    }
}

/// Code signature checks for an update: the new bundle must be signed by the same Developer ID team as the running
/// app, with the same bundle identifier, and pass a strict check of all nested code.
enum AppSignature {
    static func teamIdentifierOfRunningApp() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let team = values[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }

    static func verify(_ app: URL, team: String, identifier: String) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            throw ArcaError.message("The downloaded Arca has no readable code signature. Nothing was replaced.")
        }
        // Apple's Developer ID requirement: issued by the Developer ID CA (intermediate marker), a Developer ID
        // Application leaf (its marker extension) of this team, for this bundle identifier.
        let text = "anchor apple generic and identifier \"\(identifier)\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw ArcaError.message("Could not build the signature requirement for team \(team). Nothing was replaced.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(staticCode, flags, requirement)
        guard status == errSecSuccess else {
            let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
            throw ArcaError.message("The downloaded Arca is not signed by the same developer (\(reason)). Nothing was replaced.")
        }
    }

    /// Lowercase hex SHA-256 of a file, read in 1 MiB pieces.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Arca's own updates: a daily check of Alivers/arca's GitHub releases (only for Developer ID builds; source builds
/// update with git), and installing one in place (download, checksum, Developer ID and Gatekeeper checks, replace,
/// relaunch) or with Homebrew when Arca came from its cask.
extension Store {
    static let appUpdateSubject = "arca update"

    var appUpdateRoute: AppUpdateRoute {
        let fm = FileManager.default
        return AppUpdateRoute.of(distribution: AppInfo.distribution, appPath: Bundle.main.bundlePath,
                                 exists: { fm.fileExists(atPath: $0) }, brew: homebrew,
                                 writable: { fm.isWritableFile(atPath: $0) })
    }
    /// Release candidates are offered to people running one, unless Settings says otherwise.
    static var appUpdatesIncludePrereleases: Bool {
        UserDefaults.standard.object(forKey: Preference.appUpdatePrereleases) as? Bool ?? (AppInfo.parsedVersion?.isPrerelease ?? false)
    }

    /// Asks GitHub for Arca's releases. The automatic check runs at most once a day, only while it is on, and only for
    /// Developer ID builds; it offers a version once per launch until it is skipped. `manual` (Arca ▸ Check for
    /// Updates…) always asks and always answers.
    func checkForAppUpdate(manual: Bool) async {
        if !manual {
            guard appUpdateRoute != .source, Preference.enabled(Preference.appUpdateCheck),
                  Date().timeIntervalSince(lastAppUpdateCheck) >= 86_400 else { return }
        }
        guard !appUpdateChecking else { return }
        appUpdateChecking = true
        defer { appUpdateChecking = false }
        lastAppUpdateCheck = Date()
        UserDefaults.standard.set(lastAppUpdateCheck, forKey: Preference.lastAppUpdateCheck)
        guard let current = AppInfo.parsedVersion else {
            if manual { showAppUpdateMessage("This build has no version", "Build Arca with scripts/build-app.sh to check for updates.") }
            return
        }
        do {
            var request = URLRequest(url: AppRelease.releasesAPI)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                throw ArcaError.message("GitHub answered HTTP \(status). Try again later.")
            }
            let found = AppRelease.newest(in: data, after: current, includePrereleases: Self.appUpdatesIncludePrereleases)
            appUpdate = found
            if let found {
                let skipped = UserDefaults.standard.string(forKey: Preference.appUpdateSkipped)
                if manual || (skipped != found.version && !appUpdatePrompted.contains(found.version)) {
                    appUpdatePrompted.insert(found.version)
                    offerAppUpdate(found, automatic: !manual)
                }
            } else if manual {
                showAppUpdateMessage("Arca is up to date", "\(AppInfo.version) is the newest version" + (Self.appUpdatesIncludePrereleases ? ", release candidates included." : "."))
            }
        } catch {
            if manual { showAppUpdateMessage("Could not check for updates", error.localizedDescription) }
        }
    }

    /// Turning the check off hides what it found; turning it on checks at the next poll.
    func appUpdateCheckChanged(_ enabled: Bool) {
        lastAppUpdateCheck = .distantPast
        UserDefaults.standard.removeObject(forKey: Preference.lastAppUpdateCheck)
        if !enabled { appUpdate = nil }
    }

    private func showAppUpdateMessage(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    /// The new version, its notes and what Install does for this copy of Arca.
    func offerAppUpdate(_ release: AppRelease, automatic: Bool) {
        let route = appUpdateRoute
        let alert = NSAlert()
        alert.messageText = "Arca \(release.version) is available"
        var text = "You have \(AppInfo.version)."
        let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { text += "\n\n" + (notes.count > 700 ? String(notes.prefix(700)) + "…" : notes) }
        let install: String?
        switch route {
        case .inPlace: install = "Install and relaunch"
        case .homebrew: install = "Update with Homebrew"
        case .source:
            install = nil
            text += "\n\nThis Arca was built from source. Pull and rebuild it, or download the release."
        case .manual(let reason):
            install = nil
            text += "\n\n" + reason
        }
        alert.informativeText = text
        if let install { alert.addButton(withTitle: install) }
        alert.addButton(withTitle: install == nil ? "Open release page" : "Release notes")
        alert.addButton(withTitle: "Later")
        if automatic {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Skip this version"
        }
        NSApp.activate()
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(release.version, forKey: Preference.appUpdateSkipped)
        }
        switch (answer, install) {
        case (.alertFirstButtonReturn, .some): installAppUpdate(release, route: route)
        case (.alertFirstButtonReturn, nil), (.alertSecondButtonReturn, .some): NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    /// Replaces this copy of Arca with the release and relaunches it. Nothing is replaced unless every check passes.
    func installAppUpdate(_ release: AppRelease, route: AppUpdateRoute) {
        run("Update Arca to \(release.version)", subject: Self.appUpdateSubject, showOutput: true) { [self] job in
            let app = Bundle.main.bundleURL
            switch route {
            case .homebrew(let brew):
                var environment = RuntimeConfig.toolEnvironment
                environment["HOMEBREW_NO_ENV_HINTS"] = "1"; environment["HOMEBREW_NO_COLOR"] = "1"
                job.note("Updating with Homebrew: brew upgrade --cask \(AppUpdateRoute.caskName)")
                try await stream(Command(brew, ["update"], environment: environment), into: job, timeout: 600)
                environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
                try await stream(Command(brew, ["upgrade", "--cask", AppUpdateRoute.caskName], environment: environment), into: job, timeout: 1800)
                let installed = (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?[AppUpdateRoute.versionKey] as? String)
                guard installed.flatMap(AppVersion.init) == AppVersion(release.version) else {
                    throw ArcaError.message("Homebrew left Arca at \(installed ?? AppInfo.version); its cask may not offer \(release.version) yet. Try again later.")
                }
            case .inPlace:
                try await replaceInPlace(app, with: release, job: job)
            case .source, .manual:
                throw ArcaError.message("This copy of Arca can't update itself. Download \(release.version) from the release page.")
            }
            job.note("Arca \(release.version) is installed. Relaunching…")
            try relaunch(app)
        }
    }

    private func replaceInPlace(_ app: URL, with release: AppRelease, job: Job) async throws {
        let fm = FileManager.default
        guard let team = AppInfo.teamIdentifier else {
            throw ArcaError.message("This Arca isn't signed with a Developer ID, so there is nothing to check a download against.")
        }
        job.note("Downloading \(AppRelease.archiveName(release.version)) (\(ByteCountFormatter.string(fromByteCount: release.archiveSize, countStyle: .file)))…")
        let (download, response) = try await URLSession.shared.download(from: release.archive)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw ArcaError.message("GitHub's download server answered HTTP \(status). Try again later.")
        }
        // On the app's own volume, so the final replace is a rename.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        let archive = work.appendingPathComponent(AppRelease.archiveName(release.version))
        try fm.moveItem(at: download, to: archive)
        // GitHub records a digest for every asset it stores, so a release without one is not installed.
        guard let expected = release.archiveSHA256 else {
            throw ArcaError.message("GitHub lists no SHA-256 for \(AppRelease.archiveName(release.version)), so the download can't be checked. Nothing was replaced; download it from the release page instead.")
        }
        let actual = try AppSignature.sha256(of: archive)
        guard actual == expected else {
            throw ArcaError.message("The download's SHA-256 (\(actual)) is not the one GitHub lists (\(expected)). Nothing was replaced.")
        }
        job.note("SHA-256 matches the release.")
        let names = try await Runner.checked(Command("/usr/bin/zipinfo", ["-1", archive.path]), timeout: 60)
        let listing = try await Runner.checked(Command("/usr/bin/zipinfo", [archive.path]), timeout: 60)
        if let problem = AppUpdateArchive.problem(names: names, listing: listing) {
            throw ArcaError.message(problem + " Nothing was unpacked or replaced.")
        }
        let unpacked = work.appendingPathComponent("unpacked")
        try await stream(Command("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path]), into: job, timeout: 300)
        let newApp = unpacked.appendingPathComponent("Arca.app")
        // A real folder, not a link to some other copy elsewhere on disk.
        let kind = try? newApp.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard kind?.isSymbolicLink == false, kind?.isDirectory == true else {
            throw ArcaError.message("The download has no Arca.app folder. Nothing was replaced.")
        }
        let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == AppInfo.bundleIdentifier,
              (info?[AppUpdateRoute.versionKey] as? String).flatMap(AppVersion.init) == AppVersion(release.version) else {
            throw ArcaError.message("The download is not Arca \(release.version). Nothing was replaced.")
        }
        job.note("Checking its Developer ID signature (team \(team))…")
        try AppSignature.verify(newApp, team: team, identifier: AppInfo.bundleIdentifier)
        job.note("Asking Gatekeeper…")
        let assessment = try await Runner.run(Command("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", newApp.path]), timeout: 120)
        job.note(assessment.combined)
        guard assessment.status == 0, AppUpdateArchive.notarized(spctlOutput: assessment.combined) else {
            throw ArcaError.message("Gatekeeper doesn't confirm the download as a notarized Developer ID app. Nothing was replaced.")
        }
        job.note("Replacing \(app.path)…")
        _ = try fm.replaceItemAt(app, withItemAt: newApp)
    }

    /// Starts the new bundle's `arca-cli __relaunch`, which opens Arca again once this process has exited, then quits.
    private func relaunch(_ app: URL) throws {
        let helper = Process()
        helper.executableURL = app.appendingPathComponent("Contents/MacOS/\(DockerCommand.helperName)")
        helper.arguments = [ArcaCLI.relaunchCommand, String(ProcessInfo.processInfo.processIdentifier), app.path]
        try helper.run()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            NSApp.terminate(nil)
        }
    }
}

/// Settings → General's update rows.
struct AppUpdateSettingsRows: View {
    @Environment(Store.self) private var store
    @AppStorage(Preference.appUpdateCheck) private var checkAppUpdates = true
    @AppStorage(Preference.appUpdatePrereleases) private var includePrereleases = AppInfo.parsedVersion?.isPrerelease ?? false

    var body: some View {
        let source = store.appUpdateRoute == .source
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Check for Arca updates").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
                Text(status(source: source)).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
            }
            Spacer()
            if let update = store.appUpdate, !source {
                Button("Update to \(update.version)") { store.offerAppUpdate(update, automatic: false) }
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .disabled(store.isBusy(Store.appUpdateSubject))
            } else {
                Button(store.appUpdateChecking ? "Checking…" : "Check now") { Task { await store.checkForAppUpdate(manual: true) } }
                    .buttonStyle(SBButtonStyle(tone: .normal))
                    .disabled(store.appUpdateChecking)
            }
            Toggle("Check for Arca updates", isOn: $checkAppUpdates)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .onChange(of: checkAppUpdates) { _, enabled in store.appUpdateCheckChanged(enabled) }
                .disabled(source)
        }
        Rectangle().fill(Color.sbHairline).frame(height: 1)
        HStack {
            Text("Include release candidates").font(SBFont.bodyMedium).foregroundStyle(Color.sbInk)
            Spacer()
            Toggle("Include release candidates", isOn: $includePrereleases)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .onChange(of: includePrereleases) { _, _ in store.appUpdate = nil; store.appUpdateCheckChanged(checkAppUpdates) }
        }
        .disabled(source || !checkAppUpdates)
    }

    private func status(source: Bool) -> String {
        if source { return "Arca \(AppInfo.version), built from source: pull and rebuild to update" }
        if let update = store.appUpdate { return "Arca \(AppInfo.version) · \(update.version) is available" }
        return "Arca \(AppInfo.version) · checks GitHub once a day"
    }
}
