import Foundation

/// What a container's boot log says about its last exit: whether the engine was asked to end it.
///
/// `containerWait` only answers with an exit code, and the code can't tell a stop from a failure: the BuildKit
/// builder exits with 1 on every `builder stop`, a program that handles SIGTERM may exit with anything, and 137 is
/// both a stop that ran into its timeout and an out-of-memory kill. The guest's init (`vminitd`) logs each signal the
/// engine passes on (`container stop`, `kill`, `delete --force`, `builder stop`, `system stop`, from any program)
/// under the container's ID; an exit of its own, an out-of-memory kill and a signal sent inside the container leave
/// no such line. 1.8.0 appends every start to the same file (what `container logs --boot` prints):
///
///     2026-12-24T07:10:13.375Z info vminitd: id: buildkit sending signal 15 to process 114
///     2026-12-24T07:10:13.396Z info vminitd: id: buildkit, status: 1 managed process exit
public enum BootLog {
    /// How much of the end of the log is read: the signals of a stop are right before the exit, but execs log there too.
    public static let tailBytes: UInt64 = 256 * 1024

    public static func path(appRoot: String, id: String) -> String {
        (appRoot as NSString).appendingPathComponent("containers/\(id)/vminitd.log")
    }

    /// The signals the engine sent to the container's main process during the last run in `text`, oldest first.
    /// Lines of exec processes (their IDs are UUIDs) and of earlier runs don't count.
    public static func engineSignals(in text: String, containerID: String) -> [Int32] {
        let subject = "id: \(containerID)"
        var signals: [Int32] = []
        var ended = false
        for line in text.split(whereSeparator: \.isNewline) {
            guard let mark = line.range(of: " vminitd: ") else { continue }
            let message = line[mark.upperBound...]
            if message.contains("vminitd booting") {
                signals = []
                ended = false
                continue
            }
            // "id: web" must not match "id: web-2".
            guard message.hasPrefix(subject), let next = message.dropFirst(subject.count).first, next == " " || next == "," else { continue }
            if message.hasSuffix(" started managed process") {
                signals = []
                ended = false
            } else if message.hasSuffix(" managed process exit") {
                ended = true
            } else if let sent = message.range(of: " sending signal "),
                      let number = message[sent.upperBound...].split(separator: " ").first.flatMap({ Int32($0) }) {
                if ended { signals = []; ended = false }
                signals.append(number)
            }
        }
        return signals
    }

    /// Reads the end of an open boot log. A container run with `--rm` is deleted as it stops, but a handle opened
    /// while it ran still reads the lines about its exit.
    public static func tail(_ handle: FileHandle) -> String {
        guard let size = try? handle.seekToEnd() else { return "" }
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        guard let data = try? handle.readToEnd() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether signals the engine sent explain an exit, so that it was asked for rather than a failure.
    /// SIGKILL, SIGTERM and SIGINT end a container, and so does its image's own stop signal; any other signal counts
    /// only when the exit code says it was the one that ended it (128 + signal), because programs take SIGHUP or
    /// SIGUSR1 as "reload" (Java prints its threads on SIGQUIT) and may fail by themselves later.
    public static func isRequestedStop(signals: [Int32], exitCode: Int32, stopSignal: String = "") -> Bool {
        let own = signalNumber(stopSignal)
        return signals.contains { [2, 9, 15].contains($0) || $0 == own || exitCode == 128 + $0 }
    }

    /// The Linux number of a stop signal as images write it: `SIGHUP`, `hup`, `1` or `SIGRTMIN+3`.
    static func signalNumber(_ name: String) -> Int32? {
        var name = name.trimmingCharacters(in: .whitespaces).uppercased()
        if let number = Int32(name) { return number }
        if name.hasPrefix("SIG") { name.removeFirst(3) }
        if name == "RTMIN" { return 34 }
        if name.hasPrefix("RTMIN+") { return Int32(name.dropFirst(6)).map { 34 + $0 } }
        if name == "RTMAX" { return 64 }
        if name.hasPrefix("RTMAX-") { return Int32(name.dropFirst(6)).map { 64 - $0 } }
        return numbers[name]
    }

    private static let numbers: [String: Int32] = [
        "HUP": 1, "INT": 2, "QUIT": 3, "ABRT": 6, "KILL": 9, "USR1": 10, "USR2": 12, "PIPE": 13, "ALRM": 14, "TERM": 15,
        "CONT": 18, "WINCH": 28, "IO": 29, "PWR": 30,
    ]
}
