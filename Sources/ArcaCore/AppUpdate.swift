import Foundation

/// A semantic version of Arca itself (`1.0.0`, `1.0.0-rc.1`), as the `VERSION` file, the `ArcaVersion` Info.plist
/// key and the GitHub release tags (`v1.0.0-rc.1`) spell it. Ordered by semantic-versioning precedence: a
/// pre-release comes before its release (`1.0.0-rc.2 < 1.0.0`), numeric identifiers compare as numbers
/// (`rc.10 > rc.9`), and build metadata (`+…`) is ignored.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int
    /// The dot-separated identifiers after `-`, empty for a release.
    public var prerelease: [String]

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        var pre: [String] = []
        if let dash = text.firstIndex(of: "-") {
            pre = text[text.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !pre.isEmpty, pre.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
            text = String(text[..<dash])
        }
        let core = text.split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3, core.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(core[0]), let minor = Int(core[1]), let patch = Int(core[2]) else { return nil }
        self.major = major; self.minor = minor; self.patch = patch; self.prerelease = pre
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }
    /// `1.0.0` for `1.0.0-rc.1`: what `CFBundleShortVersionString` holds, which macOS wants as three numbers.
    public var marketing: String { "\(major).\(minor).\(patch)" }
    public var description: String { marketing + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: ".")) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let x = [a.major, a.minor, a.patch], y = [b.major, b.minor, b.patch]
        if x != y { return x.lexicographicallyPrecedes(y) }
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true), (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (p, q) in zip(a.prerelease, b.prerelease) where p != q {
            switch (Int(p), Int(q)) {
            case let (m?, n?): return m < n
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return p < q
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

/// A published Arca release on GitHub with the assets `scripts/release.sh` makes: `Arca-<version>.zip` (the
/// notarized, stapled app, which Arca installs itself) and `Arca-<version>.dmg` (for people downloading by hand).
public struct AppRelease: Equatable, Codable, Sendable {
    public static let owner = "Alivers"
    public static let repository = "arca"
    /// Newest first, pre-releases included (`releases/latest` leaves them out); drafts are only visible with push access.
    public static let releasesAPI = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases?per_page=30")!
    public static let releasesPage = URL(string: "https://github.com/\(owner)/\(repository)/releases")!
    public static func archiveName(_ version: String) -> String { "Arca-\(version).zip" }
    public static func diskImageName(_ version: String) -> String { "Arca-\(version).dmg" }

    /// Without the tag's `v`.
    public var version: String
    public var prerelease: Bool
    public var page: URL
    /// The zipped app.
    public var archive: URL
    public var archiveSize: Int64
    /// Lowercase hex SHA-256 of the archive, from the asset's `digest` when GitHub gives one.
    public var archiveSHA256: String?
    public var diskImage: URL?
    /// The release notes (Markdown), cut to a few thousand characters.
    public var notes: String

    /// The newest release in a `GET /repos/{owner}/{repo}/releases` answer that is later than `current`, leaving out
    /// drafts, pre-releases unless `includePrereleases`, tags that aren't versions, and releases without an archive
    /// served over HTTPS from this repository's own release downloads.
    public static func newest(in data: Data, after current: AppVersion, includePrereleases: Bool) -> AppRelease? {
        candidates(in: data).filter { candidate in
            guard let version = AppVersion(candidate.version), version > current else { return false }
            return includePrereleases || !(candidate.prerelease || version.isPrerelease)
        }.max { AppVersion($0.version)! < AppVersion($1.version)! }
    }

    /// Every usable release in the answer, in its order.
    public static func candidates(in data: Data) -> [AppRelease] {
        struct Asset: Decodable {
            var name: String; var url: URL; var size: Int64?; var digest: String?
            enum CodingKeys: String, CodingKey { case name, url = "browser_download_url", size, digest }
        }
        struct Release: Decodable {
            var tag: String; var draft: Bool?; var prerelease: Bool?; var page: URL; var body: String?; var assets: [Asset]
            enum CodingKeys: String, CodingKey { case tag = "tag_name", draft, prerelease, page = "html_url", body, assets }
        }
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else { return [] }
        let downloads = "/\(owner)/\(repository)/releases/download/".lowercased()
        func official(_ asset: Asset, named name: String) -> Bool {
            asset.name == name && asset.url.scheme == "https" && asset.url.host() == "github.com"
                && asset.url.path.lowercased().hasPrefix(downloads) && asset.url.lastPathComponent == name
        }
        return releases.compactMap { release in
            guard release.draft != true, let version = AppVersion(release.tag) else { return nil }
            let name = version.description
            guard let zip = release.assets.first(where: { official($0, named: archiveName(name)) }) else { return nil }
            let dmg = release.assets.first { official($0, named: diskImageName(name)) }
            let digest = zip.digest.flatMap { value -> String? in
                guard value.lowercased().hasPrefix("sha256:") else { return nil }
                let hex = value.dropFirst("sha256:".count).lowercased()
                return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? String(hex) : nil
            }
            return AppRelease(version: name, prerelease: release.prerelease ?? false, page: release.page,
                              archive: zip.url, archiveSize: zip.size ?? 0, archiveSHA256: digest,
                              diskImage: dmg?.url, notes: String((release.body ?? "").prefix(4000)))
        }
    }
}

/// How this copy of Arca gets a new version.
public enum AppUpdateRoute: Equatable, Sendable {
    /// Built from source (`scripts/build-app.sh` without a Developer ID): updates come from git, not GitHub releases.
    case source
    /// Installed with `brew install --cask arca`: `brew upgrade --cask arca` replaces it.
    case homebrew(brew: String)
    /// A signed release Arca replaces in place.
    case inPlace
    /// A signed release in a folder Arca can't replace it in (a translocated or read-only copy).
    case manual(reason: String)

    /// Info.plist's `ArcaDistribution`: `release` for builds signed with a Developer ID, `unsigned` for the ad-hoc
    /// signed DMG of `scripts/release.sh --unsigned`, `source` for everything else.
    public static let distributionKey = "ArcaDistribution"
    public static let releaseDistribution = "release"
    public static let unsignedDistribution = "unsigned"
    /// Installed from a release download rather than built from a checkout, so updates come from GitHub releases.
    public static func isPackaged(_ distribution: String?) -> Bool {
        distribution == releaseDistribution || distribution == unsignedDistribution
    }
    /// Info.plist's full version (`1.0.0-rc.1`); `CFBundleShortVersionString` only holds `1.0.0`.
    public static let versionKey = "ArcaVersion"
    /// The cask, qualified with this project's tap so another `arca` cask can't be meant.
    public static let caskName = "alivers/arca/arca"
    /// Where Homebrew keeps installed casks.
    public static let caskrooms = ["/opt/homebrew/Caskroom/arca", "/usr/local/Caskroom/arca"]

    /// - Parameters:
    ///   - distribution: the bundle's `ArcaDistribution`.
    ///   - appPath: the running bundle.
    ///   - exists: whether a path exists (a Caskroom folder).
    ///   - brew: the brew executable, if found.
    ///   - writable: whether a folder is writable.
    public static func of(distribution: String?, appPath: String, exists: (String) -> Bool, brew: String?,
                          writable: (String) -> Bool) -> AppUpdateRoute {
        guard isPackaged(distribution) else { return .source }
        // Without a Developer ID there is nothing to check a download against, so Arca never replaces itself with one.
        guard distribution == releaseDistribution else {
            return .manual(reason: "This copy isn't signed with a Developer ID, so Arca can't verify a download before it replaces itself. Download the new version from the release page.")
        }
        if appPath.contains("/AppTranslocation/") {
            return .manual(reason: "macOS runs this copy of Arca from a temporary location. Move Arca to Applications, open it from there, and check again.")
        }
        if appPath == "/Applications/Arca.app", caskrooms.contains(where: exists) {
            guard let brew else { return .manual(reason: "Arca was installed with Homebrew, but brew was not found. Run brew upgrade --cask \(caskName) in Terminal.") }
            return .homebrew(brew: brew)
        }
        let folder = (appPath as NSString).deletingLastPathComponent
        guard writable(folder) else {
            return .manual(reason: "Arca can't replace itself in \(folder). Download the new version from the release page instead.")
        }
        return .inPlace
    }
}

/// Checks on a downloaded update made before anything is unpacked or trusted.
public enum AppUpdateArchive {
    /// Why a zip must not be unpacked, from `zipinfo -1` (one entry name per line) and `zipinfo` (the long listing,
    /// whose first column is the entry's Unix mode): every entry must sit inside `Arca.app/` (or ditto's
    /// `__MACOSX/`), with no absolute path,
    /// no `..` component and no symbolic link, so unpacking can't write outside the work folder or through a link.
    /// The app bundle itself holds no links.
    public static func problem(names: String, listing: String) -> String? {
        let entries = names.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        guard !entries.isEmpty else { return "The download is an empty archive." }
        for name in entries {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            if name.hasPrefix("/") || parts.contains("..") || name.contains("\\") {
                return "The download has an entry outside its folder (\(name))."
            }
            // ditto may keep extended attributes as AppleDouble files under __MACOSX/.
            guard parts.count > 1, parts[0] == "Arca.app" || parts[0] == "__MACOSX" else {
                return "The download holds more than Arca.app (\(name))."
            }
        }
        if listing.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("l") }) {
            return "The download contains a symbolic link."
        }
        return nil
    }

    /// Whether `spctl --assess --verbose=2` said the app is a notarized Developer ID app. With Gatekeeper turned off
    /// spctl accepts anything (`override=security disabled`), so its exit status alone proves nothing.
    public static func notarized(spctlOutput: String) -> Bool {
        spctlOutput.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == "source=Notarized Developer ID" }
    }
}
