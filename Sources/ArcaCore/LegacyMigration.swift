import Foundation

/// One-time carry-over from the app's earlier identities, so an existing install keeps its settings and statistics
/// history: the pre-release bundle identifier `dev.local.arca` and the old name Harbor (`dev.local.harbor`,
/// `Application Support/Harbor`). Both steps are idempotent and never overwrite anything Arca already has.
public enum LegacyMigration {
    /// The bundle identifier since 1.0.0-rc.1.
    public static let bundleIdentifier = "dev.aliver.arca"
    /// Earlier bundle identifiers, newest first. Settings come from the newest one that has any: `dev.local.arca`
    /// already holds whatever it took over from Harbor, and keys removed there since must stay removed.
    public static let legacyBundleIdentifiers = ["dev.local.arca", "dev.local.harbor"]
    public static let legacyFolderName = "Harbor"
    /// The app's folder in `Application Support` (holds `stats.sqlite`).
    public static let currentFolderName = "Arca"
    public static let legacyDockerHelperName = "harbor-docker"
    /// Set in the new defaults once an old domain has been copied, so later deletions there are not undone.
    public static let defaultsMigratedKey = "migratedLegacyDefaults"
    /// The marker `dev.local.arca` set after copying Harbor's settings; never copied.
    public static let harborMigratedKey = "migratedFromHarbor"

    /// Copies every key of the newest old defaults domain that has any (`legacyDomains`, in the order of
    /// `legacyBundleIdentifiers`) that the new one doesn't have yet. Runs once per install. Returns the keys copied.
    @discardableResult
    public static func migrateDefaults(into defaults: UserDefaults = .standard,
                                       legacyDomains: [[String: Any]?] = legacyBundleIdentifiers.map { UserDefaults.standard.persistentDomain(forName: $0) }) -> [String] {
        guard !defaults.bool(forKey: defaultsMigratedKey) else { return [] }
        let source = legacyDomains.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? [:]
        let copied = keysToCopy(legacy: source, hasValue: { defaults.object(forKey: $0) != nil })
        for key in copied { defaults.set(source[key], forKey: key) }
        defaults.set(true, forKey: defaultsMigratedKey)
        return copied
    }

    /// The old keys worth carrying: those the new domain lacks, minus the markers. Sorted for stable output.
    public static func keysToCopy(legacy: [String: Any], hasValue: (String) -> Bool) -> [String] {
        legacy.keys.filter { $0 != defaultsMigratedKey && $0 != harborMigratedKey && !hasValue($0) }.sorted()
    }

    /// Moves the old `Application Support/Harbor` contents (stats.sqlite with its -wal/-shm files) into the new folder,
    /// unless the new folder already has a stats database. Removes the old folder once it is empty.
    /// Returns the names of the items that were moved.
    @discardableResult
    public static func migrateSupportFolder(from legacy: URL, to current: URL, databaseName: String = "stats.sqlite",
                                            fileManager: FileManager = .default) throws -> [String] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue,
              !fileManager.fileExists(atPath: current.appendingPathComponent(databaseName).path) else { return [] }
        try fileManager.createDirectory(at: current, withIntermediateDirectories: true)
        // The database itself moves last: once it is in the new folder the migration counts as done, so a move
        // that fails halfway must not leave it there without the -wal file that may hold its newest pages.
        let sidecars = Set(["-wal", "-shm", "-journal"].map { databaseName + $0 })
        let names = try fileManager.contentsOfDirectory(atPath: legacy.path).sorted()
        var moved: [String] = []
        for name in names.filter({ $0 != databaseName }) + names.filter({ $0 == databaseName }) {
            let destination = current.appendingPathComponent(name)
            if fileManager.fileExists(atPath: destination.path) {
                // A -wal/-shm with no database next to it is left over (say, from a failed earlier move) and would be
                // replayed into the moved database, so the old database's own copy replaces it. Anything else stays.
                guard sidecars.contains(name) else { continue }
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: legacy.appendingPathComponent(name), to: destination)
            moved.append(name)
        }
        if (try? fileManager.contentsOfDirectory(atPath: legacy.path))?.isEmpty == true {
            try? fileManager.removeItem(at: legacy)
        }
        return moved
    }

    /// The old and new support folders under `Application Support`.
    public static func supportFolders(base: URL, currentName: String = currentFolderName) -> (legacy: URL, current: URL) {
        (base.appendingPathComponent(legacyFolderName, isDirectory: true),
         base.appendingPathComponent(currentName, isDirectory: true))
    }
}
