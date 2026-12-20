import SwiftUI
import AppKit
import QuartzCore
import HarborCore

/// Environment gate for the inert UI performance harness.
/// `HARBOR_PERF_DIR=<dir>` runs a scripted, read-only scenario against the real engine, writes `perf.json`
/// and `perf.txt` into `<dir>` and terminates. Completely inert whenever unset.
enum PerfMode {
    private static let env = ProcessInfo.processInfo.environment

    static let outputDirectory: String? = {
        let dir = env["HARBOR_PERF_DIR"] ?? ""
        return dir.isEmpty ? nil : dir
    }()

    static var isEnabled: Bool { outputDirectory != nil }
    /// Repetitions per step (at least 5 unless `HARBOR_PERF_REPS` says otherwise).
    static var repetitions: Int { max(1, Int(env["HARBOR_PERF_REPS"] ?? "") ?? 5) }
    /// Seconds to idle on the Stats tab and on Logs.
    static var idleSeconds: Double { Double(env["HARBOR_PERF_IDLE"] ?? "") ?? 60 }
    /// A second, unmeasured pass with `/usr/bin/sample` attached (`HARBOR_PERF_SAMPLE=0` skips it).
    static var samplePass: Bool { env["HARBOR_PERF_SAMPLE"] != "0" }
    /// `HARBOR_PERF_MEASURE=0` skips the measured pass (samples only).
    static var measuredPass: Bool { env["HARBOR_PERF_MEASURE"] != "0" }
    static var label: String { env["HARBOR_PERF_LABEL"] ?? "" }
}

/// Main-thread intervals the store marks while the harness runs (list refresh, stats batch, slow refresh).
/// A no-op unless `HARBOR_PERF_DIR` is set.
@MainActor
enum PerfProbe {
    struct Event { let name: String; let start: CFTimeInterval; let end: CFTimeInterval }
    static let enabled = PerfMode.isEnabled
    private(set) static var events: [Event] = []

    static func begin() -> CFTimeInterval { enabled ? CACurrentMediaTime() : 0 }

    static func end(_ name: String, _ start: CFTimeInterval) {
        guard enabled else { return }
        events.append(Event(name: name, start: start, end: CACurrentMediaTime()))
    }
}

/// Records main-thread busy intervals (run loop `afterWaiting` → `beforeWaiting`, observed last so the
/// Core Animation commit is included) and display-link callbacks (one per refresh while the main thread is free).
@MainActor
private final class PerfMonitor: NSObject {
    private(set) var busy: [(start: CFTimeInterval, end: CFTimeInterval)] = []
    private(set) var frames: [CFTimeInterval] = []
    private(set) var refreshInterval: CFTimeInterval = 1.0 / 60
    private var busyStart: CFTimeInterval?
    private var observer: CFRunLoopObserver?
    private var link: CADisplayLink?

    func start(view: NSView) {
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            let now = CACurrentMediaTime()
            MainActor.assumeIsolated { self?.handle(activity, at: now) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
        busyStart = CACurrentMediaTime()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate(); link = nil
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }

    private func handle(_ activity: CFRunLoopActivity, at now: CFTimeInterval) {
        if activity == .afterWaiting {
            busyStart = now
        } else if activity == .beforeWaiting {
            if let start = busyStart { busy.append((start, now)) }
            busyStart = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        frames.append(CACurrentMediaTime())
        let interval = link.targetTimestamp - link.timestamp
        if interval > 0.004 && interval < 0.05 { refreshInterval = interval }
    }

    /// Main-thread busy time overlapping `[from, to]`, including a segment still open at `to`.
    func busyTime(from: CFTimeInterval, to: CFTimeInterval) -> CFTimeInterval {
        var total: CFTimeInterval = 0
        for segment in busy.reversed() {
            if segment.end < from { break }
            total += max(0, min(segment.end, to) - max(segment.start, from))
        }
        if let open = busyStart, open < to { total += to - max(open, from) }
        return total
    }

    /// Time from `t0` until the main run loop next went to sleep (after the frame commit).
    func timeToIdle(after t0: CFTimeInterval) -> CFTimeInterval? {
        busy.first(where: { $0.end >= t0 }).map { $0.end - t0 }
    }

    func timeToFrame(after t0: CFTimeInterval) -> CFTimeInterval? {
        frames.first(where: { $0 > t0 }).map { $0 - t0 }
    }

    struct FrameStats { var late = 0; var missed = 0; var longest: CFTimeInterval = 0; var count = 0 }

    /// Frame intervals inside `[from, to]` (the first interval starts at the last callback before `from`).
    func frameStats(from: CFTimeInterval, to: CFTimeInterval) -> FrameStats {
        var stats = FrameStats()
        guard let firstIndex = frames.firstIndex(where: { $0 >= from }) else { return stats }
        var previous = firstIndex > 0 ? frames[firstIndex - 1] : from
        var index = firstIndex
        while index < frames.count, frames[index] <= to {
            let delta = frames[index] - previous
            stats.count += 1
            stats.longest = max(stats.longest, delta)
            if delta > refreshInterval * 1.5 {
                stats.late += 1
                stats.missed += max(1, Int((delta / refreshInterval).rounded()) - 1)
            }
            previous = frames[index]
            index += 1
        }
        // A main thread still blocked at `to` delays the next callback: count that stall too.
        let tail = to - previous
        if tail > refreshInterval * 1.5 {
            stats.late += 1
            stats.missed += max(1, Int((tail / refreshInterval).rounded()) - 1)
            stats.longest = max(stats.longest, tail)
        }
        return stats
    }
}

/// One measured repetition of a step.
private struct PerfSample: Codable {
    var group: String
    var step: String
    var toIdleMs: Double
    var toFrameMs: Double
    var busyMs: Double
    var lateFrames: Int
    var missedFrames: Int
    var longestFrameMs: Double
}

private struct PerfSummary: Codable {
    var group: String
    var step: String
    var count: Int
    var toIdleMedian: Double, toIdleP95: Double
    var toFrameMedian: Double, toFrameP95: Double
    var busyMedian: Double, busyP95: Double
    var lateFramesMedian: Double, lateFramesP95: Double, lateFramesTotal: Int
    var missedFramesTotal: Int
    var longestFrameMedian: Double, longestFrameMax: Double
}

private struct PerfIdleReport: Codable {
    var scenario: String
    var seconds: Double
    var busyMsPerSecond: Double
    var lateFramesPerMinute: Double
    var longestFrameMs: Double
    var events: [String: PerfIdleEventStats]
}

private struct PerfIdleEventStats: Codable {
    var count: Int
    var mainThreadMsMedian: Double
    var mainThreadMsP95: Double
    var mainThreadMsMax: Double
}

private struct PerfReport: Codable {
    var label: String
    var date: String
    var system: String
    var refreshHz: Double
    var repetitions: Int
    var resources: [String: Int]
    var notes: [String]
    var summaries: [PerfSummary]
    var groups: [PerfSummary]
    var idle: [PerfIdleReport]
    var samples: [PerfSample]
}

private func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let rank = p * Double(sorted.count - 1)
    let lower = Int(rank.rounded(.down)), upper = Int(rank.rounded(.up))
    return sorted[lower] + (sorted[upper] - sorted[lower]) * (rank - Double(lower))
}

private func summarize(_ samples: [PerfSample], group: String, step: String) -> PerfSummary {
    let idle = samples.map(\.toIdleMs), frame = samples.map(\.toFrameMs), busy = samples.map(\.busyMs)
    let late = samples.map { Double($0.lateFrames) }, longest = samples.map(\.longestFrameMs)
    return PerfSummary(
        group: group, step: step, count: samples.count,
        toIdleMedian: percentile(idle, 0.5), toIdleP95: percentile(idle, 0.95),
        toFrameMedian: percentile(frame, 0.5), toFrameP95: percentile(frame, 0.95),
        busyMedian: percentile(busy, 0.5), busyP95: percentile(busy, 0.95),
        lateFramesMedian: percentile(late, 0.5), lateFramesP95: percentile(late, 0.95),
        lateFramesTotal: samples.reduce(0) { $0 + $1.lateFrames },
        missedFramesTotal: samples.reduce(0) { $0 + $1.missedFrames },
        longestFrameMedian: percentile(longest, 0.5), longestFrameMax: longest.max() ?? 0
    )
}

@MainActor
private final class PerfRunner {
    let store: Store
    let directory: URL
    let monitor = PerfMonitor()
    var window: NSWindow!
    var samples: [PerfSample] = []
    var idle: [PerfIdleReport] = []
    var notes: [String] = []
    var measuring = true
    let window1s: Double = 1.0

    init(store: Store, directory: URL) {
        self.store = store
        self.directory = directory
    }

    // MARK: Driver

    func run() async {
        for _ in 0..<300 {
            if store.initialRefreshCompleted { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) ?? NSApp.windows.first,
              let content = window.contentView else {
            NSApp.terminate(nil); return
        }
        self.window = window
        NSApp.appearance = nil
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try? await Task.sleep(for: .seconds(3))
        monitor.start(view: content)
        try? await Task.sleep(for: .seconds(1))

        if PerfMode.measuredPass {
            for phase in Phase.allCases { await run(phase, repetitions: PerfMode.repetitions) }
            await idleScenarios()
            writeReport()
        }

        if PerfMode.samplePass {
            // Unmeasured: `sample` suspends the process while it reads stacks, so these timings would be skewed.
            measuring = false
            for phase in Phase.allCases {
                let started = CACurrentMediaTime()
                let sampler = startSampler(name: "sample-\(phase.rawValue).txt", seconds: 900)
                await run(phase, repetitions: 2)
                await stopSampler(sampler)
                notes.append(String(format: "sample-%@.txt: %.0f s", phase.rawValue, CACurrentMediaTime() - started))
            }
            for (name, tab) in [("idle-stats", DeckSubTab.stats), ("idle-logs", .logsExec)] {
                focusRunningContainer(tab: tab, range: nil)
                try? await Task.sleep(for: .seconds(2))
                let sampler = startSampler(name: "sample-\(name).txt", seconds: 30)
                try? await Task.sleep(for: .seconds(30))
                await stopSampler(sampler)
            }
            writeReport()
        }
        monitor.stop()
        NSApp.terminate(nil)
    }

    private func startSampler(name: String, seconds: Int) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = [String(ProcessInfo.processInfo.processIdentifier), String(seconds), "1", "-mayDie",
                             "-file", directory.appendingPathComponent(name).path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { notes.append("sample failed: \(error.localizedDescription)"); return nil }
        return process
    }

    /// `sample` writes its report when interrupted.
    private func stopSampler(_ process: Process?) async {
        guard let process else { return }
        if process.isRunning { process.interrupt() }
        await Task.detached { process.waitUntilExit() }.value
    }

    // MARK: Measurement

    private func measure(_ group: String, _ step: String, window span: Double? = nil, _ action: () -> Void) async {
        let t0 = CACurrentMediaTime()
        action()
        await settle(group, step, from: t0, span: span ?? window1s)
    }

    private func settle(_ group: String, _ step: String, from t0: CFTimeInterval, span: Double) async {
        try? await Task.sleep(for: .seconds(span))
        let t1 = t0 + span
        guard measuring else { try? await Task.sleep(for: .milliseconds(150)); return }
        let frames = monitor.frameStats(from: t0, to: t1)
        samples.append(PerfSample(
            group: group, step: step,
            toIdleMs: (monitor.timeToIdle(after: t0) ?? span) * 1000,
            toFrameMs: (monitor.timeToFrame(after: t0) ?? span) * 1000,
            busyMs: monitor.busyTime(from: t0, to: t1) * 1000,
            lateFrames: frames.late, missedFrames: frames.missed,
            longestFrameMs: frames.longest * 1000
        ))
        try? await Task.sleep(for: .milliseconds(150))
    }

    // MARK: Scenario

    private var targets: [SwitchboardResourceID] {
        var list: [SwitchboardResourceID] = store.containers.map { .container($0.id) }
        list += store.effectiveNetworks.prefix(3).map { .network($0.name) }
        list += store.volumes.prefix(3).map { .volume($0.name) }
        list += store.images.prefix(4).map { .image($0.reference) }
        for cluster in store.clusters.prefix(1) {
            list.append(.cluster(cluster.name))
            list += cluster.nodes.prefix(2).map { .clusterNode(cluster: cluster.name, node: $0.name) }
        }
        list += store.machines.prefix(2).map { .machine($0.name) }
        list += [.engine, .builder]
        return list
    }

    private func select(_ target: SwitchboardResourceID) {
        if case .network(let name) = target { store.selectNetwork(name) } else { store.focus(target) }
    }

    private func focusRunningContainer(tab: DeckSubTab, range: StatsTimeRange?) {
        let id = store.containers.first(where: \.running)?.id ?? store.containers.first?.id
        store.preferredStatsRange = range
        if let id { store.focus(.container(id), subTab: tab, noTrace: true) } else { store.focus(.engine, subTab: tab, noTrace: true) }
    }

    enum Phase: String, CaseIterable { case selection, subtabs, deck, layout, scroll, commandBar = "command-bar", appearance }

    private func run(_ phase: Phase, repetitions: Int) async {
        store.deckMode = .resource
        store.deckHeight = .std
        switch phase {
        case .selection: await selectionPhase(repetitions: repetitions)
        case .subtabs: await subTabPhase(repetitions: repetitions)
        case .deck: await deckPhase(repetitions: repetitions)
        case .layout: await layoutPhase(repetitions: repetitions)
        case .scroll: await scrollPhase(repetitions: repetitions)
        case .commandBar: await commandBarPhase(repetitions: repetitions)
        case .appearance: await appearancePhase(repetitions: repetitions)
        }
    }

    private func selectionPhase(repetitions: Int) async {
        let targets = self.targets
        // Selection switching with each deck sub-tab held.
        let held: [(String, DeckSubTab, StatsTimeRange?)] = [
            ("Logs + Exec", .logsExec, nil), ("Overview", .overview, nil),
            ("Stats Live", .stats, .live), ("Stats 1H", .stats, .oneHour), ("Stats 24H", .stats, .twentyFourHours),
            ("Stats 7D", .stats, .sevenDays), ("Files", .files, nil), ("Inspect", .inspect, nil)
        ]
        for (name, tab, range) in held {
            store.preferredDeckSubTab = tab
            store.preferredStatsRange = range
            store.focus(targets.last ?? .engine, subTab: tab, noTrace: true)
            try? await Task.sleep(for: .milliseconds(600))
            for _ in 0..<repetitions {
                for target in targets {
                    await measure("select [\(name)]", target.id) { select(target) }
                }
            }
        }
        store.preferredStatsRange = nil
    }

    private func subTabPhase(repetitions: Int) async {
        if let id = store.containers.first(where: \.running)?.id ?? store.containers.first?.id {
            let target = SwitchboardResourceID.container(id)
            store.focus(target, subTab: .logsExec, noTrace: true)
            try? await Task.sleep(for: .milliseconds(600))
            for _ in 0..<repetitions {
                for tab in target.supportedDeckTabs + [.logsExec] where tab != store.deckSubTab || tab == .logsExec {
                    await measure("sub-tab", "→ \(tab.rawValue)") { store.selectDeckSubTab(tab) }
                }
            }
        }
    }

    private func deckPhase(repetitions: Int) async {
        focusRunningContainer(tab: .logsExec, range: nil)
        try? await Task.sleep(for: .milliseconds(600))
        for _ in 0..<repetitions {
            for height in [DeckHeight.min, .std, .tall, .std] {
                await measure("deck height", "→ \(height.rawValue)") { store.deckHeight = height }
            }
            await measure("deck mode", "Disk on") { store.openUtility(.disk) }
            await measure("deck mode", "Disk off") { store.openUtility(.disk) }
            await measure("deck mode", "Changes on") { store.openUtility(.changes) }
            await measure("deck mode", "Changes off") { store.openUtility(.changes) }
            await measure("trace", "on") { store.traceActiveResource() }
            await measure("trace", "off") { store.clearTrace() }
        }
    }

    private func layoutPhase(repetitions: Int) async {
        for _ in 0..<repetitions {
            for size in [NSSize(width: 1120, height: 700), NSSize(width: 1440, height: 900), NSSize(width: 1920, height: 1080), NSSize(width: 1440, height: 900)] {
                await measure("window resize", "→ \(Int(size.width))x\(Int(size.height))") { window.setContentSize(size) }
            }
            for column in SwitchboardColumn.allCases {
                await measure("columns", "collapse \(column)") { store.setColumn(column, collapsed: true) }
                await measure("columns", "expand \(column)") { store.setColumn(column, collapsed: false) }
            }
        }
        window.setContentSize(NSSize(width: 1440, height: 900))
    }

    /// Every scrollable column, then the logs and Inspect panes.
    private func scrollPhase(repetitions: Int) async {
        try? await Task.sleep(for: .milliseconds(500))
        await scrollAll(label: "columns", repetitions: repetitions, textOnly: false)
        focusRunningContainer(tab: .logsExec, range: nil)
        store.deckHeight = .tall
        try? await Task.sleep(for: .seconds(2))
        await scrollAll(label: "logs", repetitions: repetitions, textOnly: true)
        store.selectDeckSubTab(.inspect)
        try? await Task.sleep(for: .seconds(1.5))
        await scrollAll(label: "inspect", repetitions: repetitions, textOnly: true)
        store.deckHeight = .std
    }

    /// Focus, then type char by char.
    private func commandBarPhase(repetitions: Int) async {
        let name = store.containers.first?.name ?? "engine"
        for query in [name, "logs \(name)"] {
            for _ in 0..<repetitions {
                await measure("⌘K", "focus") { store.focusCommandBar() }
                for character in query {
                    await measure("⌘K type \"\(query)\"", "keystroke", window: 0.5) { typeText(String(character)) }
                }
                await measure("⌘K", "clear") {
                    store.commandQuery = ""
                    store.commandStartersOpen = false
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    private func appearancePhase(repetitions: Int) async {
        for _ in 0..<repetitions {
            await measure("appearance", "→ dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
            await measure("appearance", "→ light") { NSApp.appearance = NSAppearance(named: .aqua) }
        }
        NSApp.appearance = nil
        try? await Task.sleep(for: .milliseconds(500))
    }

    private func typeText(_ text: String) {
        if let editor = window.firstResponder as? NSTextView {
            editor.insertText(text, replacementRange: editor.selectedRange())
        } else {
            store.commandQuery += text
        }
    }

    private func scrollViews(in view: NSView, textOnly: Bool) -> [NSScrollView] {
        var found: [NSScrollView] = []
        func walk(_ v: NSView) {
            if let scroll = v as? NSScrollView, v.window != nil, !v.isHiddenOrHasHiddenAncestor,
               let doc = scroll.documentView, doc.frame.height > scroll.contentView.bounds.height + 40,
               textOnly == (doc is NSTextView) {
                found.append(scroll)
            }
            v.subviews.forEach(walk)
        }
        walk(view)
        return found
    }

    private func scrollAll(label: String, repetitions: Int, textOnly: Bool) async {
        guard let root = window.contentView else { return }
        let views = scrollViews(in: root, textOnly: textOnly)
        if measuring, !textOnly {
            var all: [String] = []
            func walk(_ v: NSView) {
                if let scroll = v as? NSScrollView, !v.isHiddenOrHasHiddenAncestor, let doc = scroll.documentView {
                    all.append("\(type(of: doc)) \(Int(doc.frame.height))/\(Int(scroll.contentView.bounds.height))pt")
                }
                v.subviews.forEach(walk)
            }
            walk(root)
            notes.append("all scroll views (content/visible): " + all.joined(separator: ", "))
        }
        if measuring { notes.append("scroll \(label): \(views.count) scrollable view(s): " + views.map { "\(type(of: $0.documentView!)) \(Int($0.documentView!.frame.height))pt" }.joined(separator: ", ")) }
        for (index, scroll) in views.enumerated() {
            for _ in 0..<repetitions {
                let clip = scroll.contentView
                let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
                let flipped = scroll.documentView?.isFlipped ?? true
                let t0 = CACurrentMediaTime()
                for frame in 0...60 {
                    let fraction = Double(frame <= 30 ? frame : 60 - frame) / 30
                    let y = flipped ? maxY * fraction : maxY * (1 - fraction)
                    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
                    scroll.reflectScrolledClipView(clip)
                    try? await Task.sleep(for: .milliseconds(16))
                }
                await settle("scroll \(label)", "view \(index + 1) (\(type(of: scroll.documentView!)))", from: t0, span: CACurrentMediaTime() - t0 + 0.1)
            }
        }
    }

    // MARK: Idle

    private func idleScenarios() async {
        focusRunningContainer(tab: .stats, range: nil)
        try? await Task.sleep(for: .seconds(2))
        await idlePhase("Stats tab (Live)")
        focusRunningContainer(tab: .logsExec, range: nil)
        try? await Task.sleep(for: .seconds(2))
        await idlePhase("Logs + Exec")
    }

    private func idlePhase(_ name: String) async {
        let seconds = PerfMode.idleSeconds
        let t0 = CACurrentMediaTime()
        let firstEvent = PerfProbe.events.count
        try? await Task.sleep(for: .seconds(seconds))
        let t1 = CACurrentMediaTime()
        let frames = monitor.frameStats(from: t0, to: t1)
        var byName: [String: [Double]] = [:]
        for event in PerfProbe.events[firstEvent...] where event.end <= t1 {
            // The work a pass causes on the main thread: its own main-actor slices plus the redraw it triggers.
            byName[event.name, default: []].append(monitor.busyTime(from: event.start, to: event.end + 0.25) * 1000)
        }
        idle.append(PerfIdleReport(
            scenario: name, seconds: t1 - t0,
            busyMsPerSecond: monitor.busyTime(from: t0, to: t1) * 1000 / (t1 - t0),
            lateFramesPerMinute: Double(frames.late) * 60 / (t1 - t0),
            longestFrameMs: frames.longest * 1000,
            events: byName.mapValues { values in
                PerfIdleEventStats(count: values.count, mainThreadMsMedian: percentile(values, 0.5),
                                   mainThreadMsP95: percentile(values, 0.95), mainThreadMsMax: values.max() ?? 0)
            }
        ))
    }

    // MARK: Report

    private func writeReport() {
        var keys: [String] = [], grouped: [String: [PerfSample]] = [:], groupOrder: [String] = [], byGroup: [String: [PerfSample]] = [:]
        for sample in samples {
            let key = sample.group + "\u{1}" + sample.step
            if grouped[key] == nil { keys.append(key) }
            grouped[key, default: []].append(sample)
            if byGroup[sample.group] == nil { groupOrder.append(sample.group) }
            byGroup[sample.group, default: []].append(sample)
        }
        let summaries = keys.map { key -> PerfSummary in
            let parts = key.components(separatedBy: "\u{1}")
            return summarize(grouped[key]!, group: parts[0], step: parts[1])
        }
        let groups = groupOrder.map { summarize(byGroup[$0]!, group: $0, step: "all") }
        let formatter = ISO8601DateFormatter()
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let report = PerfReport(
            label: PerfMode.label, date: formatter.string(from: Date()), system: "macOS \(os)",
            refreshHz: 1 / monitor.refreshInterval, repetitions: PerfMode.repetitions,
            resources: ["containers": store.containers.count, "runningContainers": store.containers.filter(\.running).count,
                        "networks": store.effectiveNetworks.count, "volumes": store.volumes.count, "images": store.images.count,
                        "clusters": store.clusters.count, "machines": store.machines.count],
            notes: notes, summaries: summaries, groups: groups, idle: idle, samples: samples
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: directory.appendingPathComponent("perf.json"))
        }
        try? text(report).write(to: directory.appendingPathComponent("perf.txt"), atomically: true, encoding: .utf8)
    }

    private func text(_ report: PerfReport) -> String {
        func f(_ v: Double) -> String { String(format: "%7.1f", v) }
        func row(_ s: PerfSummary, name: String) -> String {
            name.padding(toLength: 52, withPad: " ", startingAt: 0)
                + String(format: "%4d ", s.count)
                + f(s.toIdleMedian) + f(s.toIdleP95) + " " + f(s.busyMedian) + f(s.busyP95) + " "
                + String(format: "%5.1f %5.1f %5d ", s.lateFramesMedian, s.lateFramesP95, s.lateFramesTotal)
                + f(s.longestFrameMedian) + f(s.longestFrameMax)
        }
        var lines: [String] = []
        lines.append("Harbor UI performance \(report.label.isEmpty ? "" : "(\(report.label)) ")— \(report.date), \(report.system)")
        lines.append(String(format: "Display %.0f Hz; %d repetitions per step; resources: ", report.refreshHz, report.repetitions)
                     + report.resources.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        lines.append("Times in ms. idle = state change → main run loop asleep after the frame commit; busy = main-thread busy")
        lines.append("time in the 1 s after the step; late = frame intervals > 1.5× refresh in that second; longest = longest frame interval.")
        lines.append("")
        let header = "step".padding(toLength: 52, withPad: " ", startingAt: 0)
            + "   n  idle50  idle95  busy50  busy95  late50 late95 lateΣ  long50  longMax"
        lines.append("== Groups"); lines.append(header)
        for g in report.groups { lines.append(row(g, name: g.group)) }
        lines.append(""); lines.append("== Steps"); lines.append(header)
        var lastGroup = ""
        for s in report.summaries {
            if s.group != lastGroup { lines.append("[\(s.group)]"); lastGroup = s.group }
            lines.append(row(s, name: "  " + s.step))
        }
        lines.append(""); lines.append("== Idle")
        for i in report.idle {
            lines.append(String(format: "%@: %.0f s, main thread %.1f ms/s, %.1f late frames/min, longest frame %.1f ms",
                                i.scenario, i.seconds, i.busyMsPerSecond, i.lateFramesPerMinute, i.longestFrameMs))
            for (name, e) in i.events.sorted(by: { $0.key < $1.key }) {
                lines.append(String(format: "  %@ ×%d: main thread median %.1f ms, p95 %.1f ms, max %.1f ms",
                                    name, e.count, e.mainThreadMsMedian, e.mainThreadMsP95, e.mainThreadMsMax))
            }
        }
        if !report.notes.isEmpty { lines.append(""); lines.append("== Notes"); lines += report.notes }
        return lines.joined(separator: "\n") + "\n"
    }
}

private struct PerfHarnessModifier: ViewModifier {
    let store: Store
    @ViewState<Bool> private var started = false

    func body(content: Content) -> some View {
        content.task {
            guard !started, let dir = PerfMode.outputDirectory else { return }
            started = true
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            await PerfRunner(store: store, directory: url).run()
        }
    }
}

extension View {
    /// Inert unless `HARBOR_PERF_DIR` is set; see `PerfMode`.
    func perfHarness(store: Store) -> some View {
        modifier(PerfHarnessModifier(store: store))
    }
}
