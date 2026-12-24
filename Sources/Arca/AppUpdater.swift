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
    /// `release` for builds signed with a Developer ID, `unsigned` for the ad-hoc signed DMG `scripts/release.sh
    /// --unsigned` makes; anything else is a source build.
    static var distribution: String? { info(AppUpdateRoute.distributionKey) }
    /// Installed from a DMG or the cask rather than built from a checkout: updates come from GitHub releases.
    static var isPackaged: Bool { AppUpdateRoute.isPackaged(distribution) }
    static var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? LegacyMigration.bundleIdentifier }
    /// The Developer ID team that signed the running app, nil when ad-hoc signed.
    static let teamIdentifier: String? = AppSignature.teamIdentifierOfRunningApp()

    /// The standard About panel, with the full version (the default shows only `CFBundleShortVersionString`).
    static func showAboutPanel() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationVersion: version,
            .version: isPackaged ? "build \(build)" : "built from source, build \(build)"])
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

/// Arca's own updates for a packaged copy (a DMG or the Homebrew cask, `AppInfo.isPackaged`): the daily check in
/// `checkForUpdates` asks for Alivers/arca's GitHub releases here, and a Developer ID release installs a newer one in
/// place (download, checksum, Developer ID and Gatekeeper checks, replace, relaunch) or with Homebrew. A source build
/// compares its commit with `main` instead (`AppUpdates.swift`).
extension Store {
    var appUpdateRoute: AppUpdateRoute {
        let fm = FileManager.default
        return AppUpdateRoute.of(distribution: AppInfo.distribution, appPath: Bundle.main.bundlePath,
                                 exists: { fm.fileExists(atPath: $0) }, brew: homebrew,
                                 writable: { fm.isWritableFile(atPath: $0) })
    }
    /// Release candidates are offered to people running one, unless the Updates sheet says otherwise.
    static var appUpdatesIncludePrereleases: Bool {
        UserDefaults.standard.object(forKey: Preference.appUpdatePrereleases) as? Bool ?? (AppInfo.parsedVersion?.isPrerelease ?? false)
    }
    /// The release the last check found, if it is still newer than this copy (one saved before an update isn't).
    var availableArcaRelease: AppRelease? {
        guard AppInfo.isPackaged, let arcaRelease, let current = AppInfo.parsedVersion,
              let version = AppVersion(arcaRelease.version), version > current else { return nil }
        return arcaRelease
    }

    /// Asks GitHub for Arca's releases. False when there was no answer, so the check is tried again sooner.
    func checkArcaRelease() async -> Bool {
        guard let current = AppInfo.parsedVersion else {
            arcaCheckError = "This copy has no version to compare. Download Arca again from its release page."
            return true
        }
        do {
            var request = URLRequest(url: AppRelease.releasesAPI)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            try Self.expectSuccess(response, from: "GitHub")
            setArcaRelease(AppRelease.newest(in: data, after: current, includePrereleases: Self.appUpdatesIncludePrereleases))
            arcaCheckError = nil
            return true
        } catch {
            arcaCheckError = error.localizedDescription
            return false
        }
    }

    func setArcaRelease(_ release: AppRelease?) {
        guard arcaRelease != release else { return }
        arcaRelease = release
        UserDefaults.standard.set(release.flatMap { try? JSONEncoder().encode($0) }, forKey: Preference.arcaRelease)
    }

    /// Replaces this copy of Arca with the release and reopens it. Nothing is replaced unless every check passes.
    func installArcaRelease(_ release: AppRelease) {
        let route = appUpdateRoute
        run("Update Arca to \(release.version)", subject: Self.arcaUpdateSubject, showOutput: true) { [self] job in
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
            try await waitUntilIdle(job)
            job.note("Arca \(release.version) is installed. Reopening…")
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
}
