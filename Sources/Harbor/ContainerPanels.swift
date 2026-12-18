import SwiftUI
import AppKit
import Charts
import HarborCore

/// Live CPU and memory for one running container or cluster node, using `cpuUtilization` from `container stats --format json`.
struct ContainerStatsView: View {
    @Environment(Store.self) private var store
    let targetID: String
    let targetName: String
    let running: Bool
    let isClusterNode: Bool

    init(container: ContainerRow) {
        self.targetID = container.id
        self.targetName = container.name
        self.running = container.running
        self.isClusterNode = false
    }

    init(id: String, name: String, running: Bool, isClusterNode: Bool = false) {
        self.targetID = id
        self.targetName = name
        self.running = running
        self.isClusterNode = isClusterNode
    }

    struct Sample: Identifiable {
        let time: Date
        let cpu: Double
        let memory: Double
        var id: Date { time }
    }

    @ViewState<[Sample]> private var samples: [Sample] = []
    @ViewState<ContainerStats?> private var latest: ContainerStats?
    @ViewState<(rx: Double?, tx: Double?)> private var network: (rx: Double?, tx: Double?) = (nil, nil)
    @ViewState<String?> private var failure: String?

    var body: some View {
        Group {
            if !running {
                Text(isClusterNode
                     ? "\(targetName) is stopped. Live stats are available while this cluster node is running."
                     : "Start \(targetName) to see live CPU, memory, and network metrics.")
                    .font(SBFont.body)
                    .foregroundStyle(Color.sbInk2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                VStack(spacing: 6) {
                    HStack(spacing: 5) {
                        SBStatusGlyph(status: .bad, size: 8.5, decorative: true)
                        Text("No statistics available").font(SBFont.bodySemibold).foregroundStyle(Color.sbBad)
                    }
                    Text(failure).font(SBFont.monoSmall).foregroundStyle(Color.sbInk2).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if latest == nil {
                ProgressView("Sampling container stats…")
                    .font(SBFont.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { content }
            }
        }
        .task(id: targetID + (running ? " running" : "")) { await sample() }
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                metricCard("CPU", samples.last.map { String(format: "%.1f%%", $0.cpu) } ?? "—", "100% = 1 core")
                metricCard("Memory", memoryText, "limit")
                metricCard("Net in / out", "\(network.rx.map(rate) ?? "—") / \(network.tx.map(rate) ?? "—")", "rate")
                metricCard("Processes", latest?.numProcesses.map { String($0) } ?? "—", "pids")
            }

            HStack(spacing: 10) {
                chart("CPU (%)", floor: 100) { $0.cpu }
                chart("Memory (MB)", floor: Double(latest?.memoryLimitBytes ?? 0) / 1_048_576) { $0.memory / 1_048_576 }
            }
        }
    }

    private func metricCard(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SBSectionHeader(title)
                Spacer()
                Text(sub).font(SBFont.secondary).foregroundStyle(Color.sbInk2)
            }
            Text(value).font(SBFont.deckTitle).foregroundStyle(Color.sbInk).lineLimit(1)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1) }
    }

    private func chart(_ title: String, floor: Double, value: @escaping (Sample) -> Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SBSectionHeader(title)
            Chart(samples) { sample in
                AreaMark(x: .value("Time", sample.time), y: .value(title, value(sample)))
                    .foregroundStyle(Color.sbAccentSoft)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", sample.time), y: .value(title, value(sample)))
                    .foregroundStyle(Color.sbAccent)
                    .interpolationMethod(.monotone)
            }
            .chartYScale(domain: 0...max(floor, samples.map(value).max() ?? 0, 1))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine(); AxisValueLabel() } }
            .frame(height: 110)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sbSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1) }
    }

    private var memoryText: String {
        guard let used = latest?.memoryUsageBytes else { return "—" }
        let limit = latest?.memoryLimitBytes.map { " / " + SystemDiskUsage.formatCompact(Int64($0)) } ?? ""
        return SystemDiskUsage.formatCompact(Int64(used)) + limit
    }

    private func rate(_ value: Double) -> String { SystemDiskUsage.formatCompact(Int64(value)) + "/s" }

    private func sample() async {
        samples = []; latest = nil; failure = nil; network = (nil, nil)
        guard !SnapshotMode.isSampleMode, running else { return }
        var previous: (ContainerStats, Date)?
        while !Task.isCancelled {
            do {
                let text = try await store.read(["stats", "--format", "json", "--no-stream", targetID], timeout: 20)
                guard let current = try NativeParser.stats(text).first(where: { $0.id == targetID }) else {
                    throw HarborError.message("The CLI returned no statistics for this container.")
                }
                let now = Date()
                if let previous {
                    let (earlier, then) = previous
                    let interval = now.timeIntervalSince(then)
                    network = (ContainerStats.rate(earlier.networkRxBytes, current.networkRxBytes, interval: interval),
                               ContainerStats.rate(earlier.networkTxBytes, current.networkTxBytes, interval: interval))
                }
                if let cpu = current.cpuPercent {
                    samples.append(Sample(time: now, cpu: cpu, memory: Double(current.memoryUsageBytes ?? 0)))
                    if samples.count > 60 { samples.removeFirst(samples.count - 60) }
                }
                latest = current; previous = (current, now); failure = nil
            } catch {
                if Task.isCancelled { return }
                failure = error.localizedDescription
                try? await Task.sleep(for: .seconds(3))
                continue
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// File browser for a running container: lists folders via `ls -1Ap`, downloads and uploads via `container copy`.
struct ContainerFilesView: View {
    @Environment(Store.self) private var store
    let container: ContainerRow
    @ViewState<String> private var path = "/"
    @ViewState<String> private var typedPath = "/"
    @ViewState<[ContainerFiles.Entry]> private var entries: [ContainerFiles.Entry] = []
    @ViewState<String?> private var failure: String?
    @ViewState<Bool> private var loading = false
    @ViewState<Set<String>> private var selection: Set<String> = []
    @ViewState<Bool> private var dropTargeted = false

    var body: some View {
        if !container.running {
            Text("Start \(container.name) to browse files with container copy.")
                .font(SBFont.body)
                .foregroundStyle(Color.sbInk2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button { go(ContainerFiles.parent(of: path)) } label: { Image(systemName: "chevron.up").font(.system(size: 11)) }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        .disabled(path == "/")
                        .help("Enclosing folder")
                        .accessibilityLabel("Enclosing folder")
                    SBFormTextField("Path", text: $typedPath, monospaced: true)
                        .onSubmit { go(typedPath) }
                    Button("Reload") { Task { await load() } }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                    Button("Upload…") { upload() }
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }

                if let failure {
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            SBStatusGlyph(status: .warn, size: 8.5, decorative: true)
                            Text("Cannot list \(path)").font(SBFont.bodySemibold).foregroundStyle(Color.sbWarn)
                        }
                        Text(failure + " — distroless/scratch images without ls cannot be browsed; Download still works for a known path.")
                            .font(SBFont.secondary).foregroundStyle(Color.sbInk2).multilineTextAlignment(.center)
                        if path != "/" {
                            Button("Download \(URL(fileURLWithPath: path).lastPathComponent)") {
                                store.download(path, from: container)
                            }
                            .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if loading && entries.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                    Spacer(minLength: 0)
                } else if entries.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.sbInk2)
                            .accessibilityHidden(true)
                        Text("Empty folder · drop files here or click Upload… to copy into \(path)")
                            .font(SBFont.secondary)
                            .foregroundStyle(Color.sbInk2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(dropTargeted ? Color.sbAccentSoft : Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.sbAccentLine, lineWidth: 1)
                        }
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        store.upload(urls, to: path, in: container); return true
                    } isTargeted: { dropTargeted = $0 }
                    Spacer(minLength: 0)
                } else {
                    SelectableRows(items: entries, selection: $selection, rowHeight: 26, onOpen: open, onDelete: nil) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                .font(.system(size: 11.5))
                                .foregroundStyle(entry.isDirectory ? Color.sbAccent : Color.sbInk2)
                            Text(entry.name)
                                .font(SBFont.mono)
                                .foregroundStyle(Color.sbInk)
                                .lineLimit(1)
                            Spacer()
                            if !entry.isDirectory {
                                Button("Download") { store.download(ContainerFiles.join(path, entry.name), from: container) }
                                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                            }
                        }
                    } menu: { chosen in
                        if let entry = chosen.first {
                            if entry.isDirectory { Button("Open") { go(ContainerFiles.join(path, entry.name)) } }
                            Button("Download…") { store.download(ContainerFiles.join(path, entry.name), from: container) }
                            Button("Copy path") { store.copy(ContainerFiles.join(path, entry.name)) }
                        }
                    }
                    .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(dropTargeted ? Color.sbAccent : Color.sbHairline, lineWidth: dropTargeted ? 1.5 : 1)
                    }
                    .dropDestination(for: URL.self) { urls, _ in
                        store.upload(urls, to: path, in: container); return true
                    } isTargeted: { dropTargeted = $0 }
                }
            }
            .task(id: "\(container.id) \(path) \(store.changeCount)") { await load() }
        }
    }

    private func go(_ target: String) {
        guard let normalized = ContainerFiles.normalize(target) else { typedPath = path; return }
        selection = []; path = normalized; typedPath = normalized
    }

    private func open(_ entry: ContainerFiles.Entry) {
        if entry.isDirectory { go(ContainerFiles.join(path, entry.name)) }
        else { store.download(ContainerFiles.join(path, entry.name), from: container) }
    }

    private func load() async {
        guard !SnapshotMode.isSampleMode else { return }
        loading = true; defer { loading = false }
        do {
            let output = try await store.read(ContainerFiles.listArguments(container: container.id, path: path), timeout: 15)
            entries = ContainerFiles.parse(output); failure = nil
        } catch {
            if !Task.isCancelled { entries = []; failure = error.localizedDescription }
        }
    }

    private func upload() {
        let panel = NSOpenPanel(); panel.title = "Upload to \(path)"
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        store.upload(panel.urls, to: path, in: container)
    }
}
