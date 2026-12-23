import Foundation

/// Which commit this copy of Arca was built from, and where: `scripts/build-app.sh` writes it to Info.plist. Arca has
/// no published releases, so a build is compared with `main` on GitHub instead of with a version number.
public struct SourceBuild: Equatable, Sendable {
    public static let commitKey = "ArcaCommit"
    public static let folderKey = "ArcaSourceFolder"
    public static let modifiedKey = "ArcaSourceModified"

    /// The full commit hash.
    public var commit: String
    /// The checkout it was built in.
    public var folder: String
    /// Built with uncommitted changes.
    public var modified: Bool

    public init(commit: String, folder: String, modified: Bool) {
        self.commit = commit; self.folder = folder; self.modified = modified
    }

    /// Nil for a build that doesn't say (made before Arca recorded it, or outside a git checkout).
    public init?(info: (String) -> Any?) {
        guard let commit = info(Self.commitKey) as? String, Self.isCommit(commit),
              let folder = info(Self.folderKey) as? String, folder.hasPrefix("/") else { return nil }
        self.init(commit: commit, folder: folder, modified: info(Self.modifiedKey) as? Bool ?? false)
    }

    public var shortCommit: String { String(commit.prefix(7)) }

    public static func isCommit(_ text: String) -> Bool {
        text.count == 40 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

/// What `main` on GitHub has that a build lacks.
public struct SourceUpdate: Equatable, Codable, Sendable {
    public static let repository = URL(string: "https://github.com/Alivers/arca")!
    /// Where updates are fetched from, whatever the checkout's own `origin` is.
    public static let remote = "https://github.com/Alivers/arca.git"
    public static let branch = "main"
    static let keptChanges = 30

    /// The build's commit this was compared with; the comparison says nothing about another build.
    public var base: String
    /// Commits on `main` the build lacks.
    public var count: Int
    /// Their titles, newest first (at most `keptChanges`).
    public var changes: [String]
    /// The build has commits `main` lacks: a branch, not an older `main`.
    public var diverged: Bool

    public init(base: String, count: Int, changes: [String], diverged: Bool) {
        self.base = base; self.count = count; self.changes = changes; self.diverged = diverged
    }

    public static func compareAPI(base: String) -> URL {
        URL(string: "https://api.github.com/repos/Alivers/arca/compare/\(base)...\(branch)")!
    }
    /// The same comparison for people.
    public var page: URL { URL(string: "\(Self.repository.absoluteString)/compare/\(base)...\(Self.branch)")! }

    /// GitHub's answer to `compareAPI(base:)`; nil when it isn't one.
    public static func parse(_ data: Data, base: String) -> SourceUpdate? {
        struct Entry: Decodable { struct Commit: Decodable { var message: String }; var commit: Commit }
        struct Answer: Decodable {
            var status: String; var ahead: Int; var behind: Int; var commits: [Entry]
            enum CodingKeys: String, CodingKey { case status, ahead = "ahead_by", behind = "behind_by", commits }
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        // Oldest first in the answer.
        let titles = answer.commits.reversed().prefix(keptChanges).map { entry in
            entry.commit.message.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        }
        return SourceUpdate(base: base, count: answer.ahead, changes: titles.filter { !$0.isEmpty }, diverged: answer.behind > 0)
    }

    /// `4 new changes`.
    public var summary: String { count == 1 ? "1 new change" : "\(count) new changes" }
}

/// Whether Arca may bring the checkout it was built in up to `main`, from `git status --porcelain --branch
/// --untracked-files=no`. Only a clean `main` is touched, and only fast-forwarded.
public struct SourceCheckout: Equatable, Sendable {
    public static let statusArguments = ["status", "--porcelain", "--branch", "--untracked-files=no"]
    /// Nil when no branch is checked out.
    public var branch: String?
    public var modified: Bool

    public init?(status: String) {
        let lines = status.split(whereSeparator: \.isNewline).map(String.init)
        guard let head = lines.first, head.hasPrefix("## ") else { return nil }
        let text = String(head.dropFirst(3))
        branch = text.hasPrefix("HEAD (no branch)") ? nil : (text.components(separatedBy: "...").first?.split(separator: " ").first.map(String.init))
        modified = lines.count > 1
    }

    /// Why it can't be updated from Arca, or nil when it can.
    public var problem: String? {
        guard branch == SourceUpdate.branch else {
            return (branch.map { "The source folder is on \($0)" } ?? "The source folder has no branch checked out")
                + ", not \(SourceUpdate.branch). Switch it, or update it with git yourself."
        }
        if modified { return "The source folder has uncommitted changes. Commit or discard them, then update." }
        return nil
    }

    /// Git settings, as environment variables, that keep the URLs an update needs on HTTPS where the user's own
    /// config rewrites github.com to SSH (`url.<ssh>.insteadOf`), which would need an SSH key for public code. Git
    /// prefers the longest match, so naming the whole URL wins without changing any config.
    public static func gitEnvironment(_ environment: [String: String]) -> [String: String] {
        var env = environment
        var index = env["GIT_CONFIG_COUNT"].flatMap(Int.init) ?? 0
        for url in [SourceUpdate.remote, "https://github.com/jpsim/Yams.git"] {
            env["GIT_CONFIG_KEY_\(index)"] = "url.\(url).insteadOf"
            env["GIT_CONFIG_VALUE_\(index)"] = url
            index += 1
        }
        env["GIT_CONFIG_COUNT"] = String(index)
        // Fail instead of waiting for a password nobody can type.
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }
}

/// Where the installed Apple Container stands against its newest release.
public enum EngineUpdateState: Equatable, Sendable {
    /// Nothing to compare: not installed, or not checked yet.
    case unknown
    case upToDate
    /// Released, but Homebrew, which installed this copy, still offers an older version (`homebrew`).
    case waitingForHomebrew(version: String, homebrew: String)
    case available(InstallerPackage)

    /// `homebrew` is the version Homebrew offers, nil when Homebrew doesn't manage this copy or didn't answer.
    public static func of(installed: String?, latest: InstallerPackage?, homebrew: String?) -> EngineUpdateState {
        guard let installed, let latest else { return .unknown }
        guard ReleaseVersion.isNewer(latest.version, than: installed) else { return .upToDate }
        guard let homebrew, ReleaseVersion.isNewer(latest.version, than: homebrew) else { return .available(latest) }
        // Homebrew can be behind the newest release and still ahead of this Mac.
        guard ReleaseVersion.isNewer(homebrew, than: installed) else {
            return .waitingForHomebrew(version: latest.version, homebrew: homebrew)
        }
        var offered = latest
        offered.version = homebrew
        return .available(offered)
    }
}

/// Homebrew's published formula for Apple Container.
public enum HomebrewFormula {
    /// Always current, unlike `brew info`, which answers from the last `brew update`.
    public static let containerAPI = URL(string: "https://formulae.brew.sh/api/formula/container.json")!

    public static func stable(_ data: Data) -> String? {
        struct Formula: Decodable { struct Versions: Decodable { var stable: String? }; var name: String; var versions: Versions }
        guard let formula = try? JSONDecoder().decode(Formula.self, from: data), formula.name == "container" else { return nil }
        return formula.versions.stable
    }
}

/// The BuildKit builder's image. Every Apple Container release names the one it was made with (`[build] image`), so the
/// builder has no update of its own: it follows the engine, and a builder made by an earlier engine is replaced by the
/// next `container build` or `builder start`, which drops its build cache.
public enum BuilderImage {
    /// The image new builders get, from `container system property list --format json`.
    public static func configured(properties json: String) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let image = (root["build"] as? [String: Any])?["image"] as? String, !image.isEmpty else { return nil }
        return image
    }

    /// Whether the builder runs another image than the engine wants; the same comparison `builder start` makes.
    public static func isOutdated(_ builder: BuilderStatus?, configured: String?) -> Bool {
        guard let builder, !builder.image.isEmpty, let configured else { return false }
        return builder.image != configured
    }

    /// The version to show: the tag, or the short digest of a pinned image.
    public static func version(_ image: String) -> String {
        if let at = image.range(of: "@sha256:") { return String(image[at.upperBound...].prefix(12)) }
        guard let colon = image.lastIndex(of: ":"), !image[colon...].contains("/") else { return "latest" }
        return String(image[image.index(after: colon)...])
    }
}

/// When the daily check runs: a day after the last one that got every answer, and no more than once an hour while
/// they fail (offline, GitHub's rate limit).
public enum UpdateSchedule {
    public static func isDue(now: Date, lastCheck: Date, lastAttempt: Date) -> Bool {
        // A clock set back must not silence the check until it catches up.
        func passed(_ date: Date, _ seconds: TimeInterval) -> Bool { !(0..<seconds).contains(now.timeIntervalSince(date)) }
        return passed(lastCheck, 86_400) && passed(lastAttempt, 3_600)
    }
}
