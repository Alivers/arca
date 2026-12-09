import SwiftUI
import HarborCore

struct ActivityList: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Activity").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Clear Finished") { store.clearFinishedJobs() }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                    .disabled(!store.jobs.contains { !$0.isRunning })
                Button { store.collapseActivity() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                .help("Close")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider().opacity(0.22)
            if store.jobs.isEmpty {
                ContentUnavailableView("No Activity Yet", systemImage: "clock", description: Text("Background pulls, builds and container commands appear here with their output."))
                    .frame(height: 190)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) { ForEach(store.jobs) { JobRow(job: $0) } }.padding(6)
                }
                .frame(maxHeight: 400)
            }
        }
    }
}

private struct JobRow: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let job: Job
    @ViewState<Bool> private var hovering = false
    var body: some View {
        HStack(spacing: 10) {
            JobStatusIcon(status: job.status).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(job.started, style: .time).font(.system(size: 11)).foregroundStyle(Color.harborSub)
            }
            Spacer()
            if job.isRunning {
                Button("Stop") { job.cancel() }
                    .buttonStyle(OpticalButtonStyle(tone: .destructive, compact: true))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(hovering ? Color.white.opacity(scheme == .dark ? 0.08 : 0.55) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { store.collapseActivity(); store.present(.output(job)) }
    }
}

struct JobStatusIcon: View {
    let status: Job.Status
    var body: some View {
        switch status {
        case .running: ProgressView().controlSize(.small)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.harborLive)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.harborDanger)
        case .canceled: Image(systemName: "stop.circle").foregroundStyle(Color.harborSub)
        }
    }
}

/// A job's output while it runs and after it ends.
struct JobOutputSheet: View {
    @Environment(Store.self) private var store
    let job: Job
    private var statusText: String {
        switch job.status {
        case .running: "Streaming output…"
        case .succeeded: "Completed"
        case .failed: "Failed"
        case .canceled: "Canceled"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                JobStatusIcon(status: job.status)
                Text(statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(job.status == .failed ? Color.harborDanger : Color.harborSub)
                Spacer()
                if job.isRunning { Button("Stop") { job.cancel() }.buttonStyle(OpticalButtonStyle(tone: .destructive, compact: true)) }
                Button { store.copy(job.output) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(OpticalButtonStyle(tone: .neutral, compact: true))
                Button("Done") { store.dismissSheet() }
                    .buttonStyle(OpticalButtonStyle(tone: .primary, compact: true))
                    .keyboardShortcut(.defaultAction)
            }
            OutputPanel(text: job.output, source: job.id, placeholder: job.isRunning ? "Waiting for output…" : "No output.")
            Text(job.isRunning ? "Output streams in as the command writes it. Stopping does not undo work the engine already started."
                               : "Output can include environment variables or tokens; review it before sharing.")
                .font(.system(size: 11)).foregroundStyle(Color.harborSub)
        }
        .padding(18)
    }
}
