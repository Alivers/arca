import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct Command: Sendable {
    public var executable: String
    public var arguments: [String]
    public var directory: String?
    public var environment: [String: String]
    /// Stopping the command also stops what it started, for scripts whose children would otherwise carry on alone.
    public var stopsChildren = false
    public init(_ executable: String, _ arguments: [String], directory: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable; self.arguments = arguments
        self.directory = directory; self.environment = environment
    }
    public var display: String { ([executable] + arguments).map(Self.quote).joined(separator: " ") }
    /// POSIX single quoting; words made only of safe characters stay bare so copied commands read naturally.
    public static func quote(_ s: String) -> String {
        if !s.isEmpty, s.first != "=", s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
    // A leading "=" is quoted anyway because zsh expands `=name` to a command path.
    private static let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@+=:,./_-")
}

/// The only shell path: a command typed into Terminal.app, with every argument and the working directory quoted separately.
public enum TerminalScript {
    public static func shellLine(_ command: Command, admin: Bool = false) -> String {
        (command.directory.map { "cd " + Command.quote($0) + " && " } ?? "") + (admin ? "sudo " : "") + command.display
    }
    public static func appleScript(_ command: Command, admin: Bool = false) -> String {
        let line = shellLine(command, admin: admin).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "tell application \"Terminal\"\nactivate\ndo script \"\(line)\"\nend tell"
    }
}

public struct CommandResult: Sendable {
    public let output: String
    public let errorOutput: String
    public let status: Int32
    public var combined: String { [output, errorOutput].filter { !$0.isEmpty }.joined(separator: "\n") }
}

public enum ArcaError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let s) = self { return s }; return nil }
}

public enum Runner {
    /// Default per-stream output cap; anything larger belongs in Terminal.
    public static let outputLimit: UInt64 = 2 * 1024 * 1024

    // Separate temporary files drain both streams without pipe-buffer deadlocks.
    // Commands run off the main thread; timeout/cancellation terminates this process only (unless `stopsChildren`), and so does
    // output beyond `outputLimit`, so a chatty command cannot fill the disk before it exits.
    // `onOutput` receives new complete lines about every 250 ms while the command runs, then the unterminated rest.
    // A stream the caller consumes as it arrives (followed logs, job output) can pass a larger `outputLimit`, and a
    // `resultLimit` so the result holds only the last bytes of each stream instead of reading all of it back.
    public static func run(_ command: Command, timeout: TimeInterval = 30, outputLimit: UInt64 = Runner.outputLimit,
                           resultLimit: UInt64? = nil, onOutput: (@Sendable (String) -> Void)? = nil) async throws -> CommandResult {
        let tooLarge = tooLargeMessage(outputLimit)
        let job = Task.detached(priority: .userInitiated) { () throws -> CommandResult in
            let fm = FileManager.default
            guard fm.isExecutableFile(atPath: command.executable) else {
                throw ArcaError.message("Executable not found: \(command.executable)\nInstall the tool, or fix its path in Settings.")
            }
            let dir = fm.temporaryDirectory.appendingPathComponent("arca-" + UUID().uuidString)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            let out = try Capture(dir.appendingPathComponent("stdout")), err = try Capture(dir.appendingPathComponent("stderr"))
            defer { out.close(); err.close() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command.executable)
            process.arguments = command.arguments; process.environment = command.environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out.writer; process.standardError = err.writer
            if let directory = command.directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
            try process.run()
            // Foundation starts every command as the leader of its own process group, which most children stay in.
            let group = process.processIdentifier
            let stopsGroup = command.stopsChildren && getpgid(group) == group
            let aftermath = stopsGroup ? "" : " The backend task may still be running; refresh to check its state."
            func stop(_ reason: String) throws -> Never {
                if stopsGroup {
                    // swift build gives each compiler a group of its own, so those are found by parent, and before their
                    // parent ends: afterwards nothing tells whose they were.
                    let targets = [-group] + descendants(of: group).filter { getpgid($0) != group }
                    for target in targets { kill(target, SIGTERM) }
                    // They may need a moment; a group exists until its last process is gone.
                    for _ in 0..<100 where targets.contains(where: { kill($0, 0) == 0 }) { usleep(50_000) }
                    for target in targets { kill(target, SIGKILL) }
                }
                process.terminate()
                for _ in 0..<10 where process.isRunning { usleep(50_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                // Polled rather than waitUntilExit, which on macOS 27 can block forever in this thread's run loop.
                while process.isRunning { usleep(10_000) }
                throw ArcaError.message(reason)
            }
            func publish(final: Bool) throws {
                guard let onOutput else { return }
                let text = try out.newText(final: final) + err.newText(final: final)
                if !text.isEmpty { onOutput(text) }
            }
            let started = Date()
            let deadline = started.addingTimeInterval(timeout)
            var nextPublish = Date()
            while process.isRunning {
                if Task.isCancelled { try stop("Operation canceled.\(aftermath)") }
                if Date() > deadline { try stop("Command timed out (\(Int(timeout))s).\(aftermath)") }
                if try max(out.size(), err.size()) > outputLimit { try stop(tooLarge) }
                if Date() >= nextPublish { try publish(final: false); nextPublish = Date().addingTimeInterval(0.25) }
                try? await Task.sleep(for: pollInterval(elapsed: Date().timeIntervalSince(started), streaming: onOutput != nil))
            }
            if try max(out.size(), err.size()) > outputLimit { throw ArcaError.message(tooLarge) }
            try publish(final: true)
            return try CommandResult(output: out.text(last: resultLimit), errorOutput: err.text(last: resultLimit), status: process.terminationStatus)
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
    public static func checked(_ command: Command, timeout: TimeInterval = 30) async throws -> String {
        let result = try await run(command, timeout: timeout)
        guard result.status == 0 else { throw ArcaError.message(result.combined.isEmpty ? "Command failed with exit code \(result.status)" : result.combined) }
        return result.output
    }
    /// How long to wait before looking at the process again: list reads finish within tens of milliseconds, so the first
    /// checks come quickly, while a build or a followed log that runs for minutes is checked a few times a second.
    /// Cancelling wakes the wait at once.
    public static func pollInterval(elapsed: TimeInterval, streaming: Bool) -> Duration {
        if elapsed < 0.25 { return .milliseconds(5) }
        if elapsed < 2 { return .milliseconds(20) }
        return .milliseconds(streaming ? 100 : 50)
    }
    /// Every process below `root`, whatever its process group. Empty on Linux, where only the checks run.
    static func descendants(of root: pid_t) -> [pid_t] {
        #if canImport(Darwin)
        var found: [pid_t] = [], next = [root]
        while let parent = next.popLast() {
            var children = [pid_t](repeating: 0, count: 1024)
            let count = Int(proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
            let new = children.prefix(max(0, count)).filter { $0 > 0 && !found.contains($0) }
            found += new; next += new
        }
        return found
        #else
        return []
        #endif
    }
    static func tooLargeMessage(_ limit: UInt64) -> String {
        let size = limit >= 1_048_576 ? "\(limit / 1_048_576) MB" : "\(limit / 1024) KB"
        return "Command output exceeds \(size); view it in Terminal."
    }
}

/// One captured output stream: the child process writes the file, the runner reads it back.
private final class Capture {
    let writer: FileHandle
    private let reader: FileHandle
    private var published: UInt64 = 0
    init(_ url: URL) throws {
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        writer = try FileHandle(forWritingTo: url); reader = try FileHandle(forReadingFrom: url)
    }
    func size() throws -> UInt64 { try reader.seekToEnd() }
    /// Text written since the previous call, cut after the last line break unless `final`.
    /// Line breaks are ASCII, so the cut never splits a UTF-8 sequence. A carriage return at the very end waits for the
    /// next read, because it may be the first half of a CRLF.
    func newText(final: Bool) throws -> String {
        try reader.seek(toOffset: published)
        let data = try reader.readToEnd() ?? Data()
        let searched = data.last == 0x0D ? data.dropLast() : data
        let end = final ? data.endIndex : (searched.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }).map { $0 + 1 } ?? data.startIndex)
        published += UInt64(end - data.startIndex)
        return String(decoding: data[data.startIndex..<end], as: UTF8.self)
    }
    /// Everything written, or only the last `last` bytes.
    func text(last: UInt64? = nil) throws -> String {
        let size = try reader.seekToEnd()
        try reader.seek(toOffset: last.map { size > $0 ? size - $0 : 0 } ?? 0)
        return String(decoding: try reader.readToEnd() ?? Data(), as: UTF8.self)
    }
    func close() { try? writer.close(); try? reader.close() }
}

public struct RuntimeConfig: Codable, Equatable, Sendable {
    /// Where Homebrew and the official installers put the tools, in lookup order.
    public static let toolDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    /// PATH for child processes; an app launched from Finder inherits only a minimal one.
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    public var container: String
    public init(container: String = Self.find("container")) {
        self.container = container
    }
    public static func find(_ name: String) -> String { locate(name) ?? toolDirectories[0] + "/" + name }
    /// The first executable named `name` in `toolDirectories`, if any.
    public static func locate(_ name: String) -> String? {
        toolDirectories.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Environment for tools Arca runs directly (container, brew): inherited, with a full PATH.
    public static var toolEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        return env
    }
    public func nativeCommand(_ args: [String]) -> Command { Command(container, args, environment: Self.toolEnvironment) }
}
