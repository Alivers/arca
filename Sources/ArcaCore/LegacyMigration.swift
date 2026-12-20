import Foundation

/// One-time carry-over from the app's old name (Harbor, bundle id `dev.local.harbor`), so a renamed install keeps
/// its settings and statistics history. Both steps are idempotent and never overwrite anything Arca already has.
public enum LegacyMigration {
    public static let legacyBundleIdentifier = "dev.local.harbor"
    public static let legacyFolderName = "Harbor"
    /// The app's folder in `Application Support` (holds `stats.sqlite`).
    public static let currentFolderName = "Arca"
    public static let legacyDockerHelperName = "harbor-docker"
    /// Set in the new defaults once the old domain has been copied, so later deletions there are not undone.
    public static let defaultsMigratedKey = "migratedFromHarbor"

    /// Copies every key of the old defaults domain that the new one doesn't have yet. Runs once per install.
    /// Returns the keys that were copied.
    @discardableResult
    public static func migrateDefaults(into defaults: UserDefaults = .standard,
                                       legacyDomain: [String: Any]? = UserDefaults.standard.persistentDomain(forName: legacyBundleIdentifier)) -> [String] {
        guard !defaults.bool(forKey: defaultsMigratedKey) else { return [] }
        let copied = keysToCopy(legacy: legacyDomain ?? [:], hasValue: { defaults.object(forKey: $0) != nil })
        for key in copied { defaults.set(legacyDomain?[key], forKey: key) }
        defaults.set(true, forKey: defaultsMigratedKey)
        return copied
    }

    /// The old keys worth carrying: those the new domain lacks, minus the marker itself. Sorted for stable output.
    public static func keysToCopy(legacy: [String: Any], hasValue: (String) -> Bool) -> [String] {
        legacy.keys.filter { $0 != defaultsMigratedKey && !hasValue($0) }.sorted()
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
