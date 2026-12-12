import SwiftUI
import HarborCore

struct JobStatusIcon: View {
    let status: Job.Status
    var body: some View {
        switch status {
        case .running: ProgressView().controlSize(.small)
        case .succeeded: SBStatusGlyph(status: .ok, size: 9, decorative: true)
        case .failed: SBStatusGlyph(status: .bad, size: 9, decorative: true)
        case .canceled: SBStatusGlyph(status: .idle, size: 9, decorative: true)
        }
    }
}

/// A job's streaming output while it runs and after it ends.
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                JobStatusIcon(status: job.status)
                Text(statusText)
                    .font(SBFont.bodyMedium)
                    .foregroundStyle(job.status == .failed ? Color.sbBad : Color.sbInk2)
                if !job.cliPreview.isEmpty {
                    Text("$ " + job.cliPreview)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if job.isRunning {
                    Button("Stop") { job.cancel() }
                        .buttonStyle(SBButtonStyle(tone: .danger, compact: true))
                }
                Button("Copy") { store.copy(job.output); store.showToast("Copied job output") }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                Button("Done") { store.dismissSheet() }
                    .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                    .keyboardShortcut(.defaultAction)
            }
            OutputPanel(text: job.output, source: job.id, placeholder: job.isRunning ? "Waiting for output…" : "No output.")
            Text(job.isRunning
                 ? "Output streams in as the command writes it. Stopping does not undo work the engine already started."
                 : "Output can include environment variables or tokens; review it before sharing.")
                .font(SBFont.secondary)
                .foregroundStyle(Color.sbInk2)
        }
        .padding(14)
    }
}
