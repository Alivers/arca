import Foundation

/// Browsing a running container's files with the container's own `ls`, and copying with `container copy`.
public enum ContainerFiles {
    public struct Entry: Identifiable, Hashable, Sendable {
        public var name: String
        public var isDirectory: Bool
        public var id: String { name }
        public init(name: String, isDirectory: Bool) { self.name = name; self.isDirectory = isDirectory }
    }
    /// `ls -1Ap` prints one name per line, hidden files included, with a slash after directories;
    /// BusyBox and GNU coreutils agree on it. The path is absolute, so it can never read as an option.
    public static func listArguments(container: String, path: String) -> [String] { ["exec", container, "ls", "-1Ap", path] }
    /// Folders first, then files, each in Finder order.
    public static func parse(_ output: String) -> [Entry] {
        output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line -> Entry? in
            let name = String(line)
            if name == "./" || name == "../" { return nil }
            return name.hasSuffix("/") ? Entry(name: String(name.dropLast()), isDirectory: true) : Entry(name: name, isDirectory: false)
        }
        .sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// An absolute path with single slashes and no trailing slash; nil for a relative path.
    public static func normalize(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/"), !trimmed.contains(where: \.isNewline) else { return nil }
        var parts: [Substring] = []
        for part in trimmed.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
    public static func join(_ directory: String, _ name: String) -> String { directory == "/" ? "/" + name : directory + "/" + name }
    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), path != "/" else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
    /// `container copy` tells the sides apart by `id:path`, so a local path with a colon would be misread.
    public static func localPathProblem(_ path: String) -> String? {
        path.contains(":") ? "Local paths with a colon cannot be copied; rename the file or folder first." : nil
    }
    public static func downloadArguments(container: String, path: String, to localFolder: String) throws -> [String] {
        if let problem = localPathProblem(localFolder) { throw HarborError.message(problem) }
        return ["copy", container + ":" + path, localFolder]
    }
    public static func uploadArguments(_ localPath: String, container: String, folder: String) throws -> [String] {
        if let problem = localPathProblem(localPath) { throw HarborError.message(problem) }
        return ["copy", localPath, container + ":" + (folder.hasSuffix("/") ? folder : folder + "/")]
    }
}
