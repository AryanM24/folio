import AppKit
import FolioKit
import SwiftUI

/// Every export of this window, in order: waiting, running (with progress and Cancel) and
/// finished (with Show in Finder, warnings and errors).
struct ExportQueueView: View {
    let editor: TimelineEditor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Queue").font(.system(size: 17, weight: .semibold)).foregroundStyle(Hero.foreground)
            if editor.exportJobs.isEmpty {
                Text("Nothing queued. Choose Export… to add a render; several can wait here and run one after another.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(editor.exportJobs.reversed()) { job in row(job) }
                    }
                }
                .frame(maxHeight: 320)
            }
            HStack {
                Button("Clear Finished") { editor.exportQueue.clearFinished() }
                    .buttonStyle(.hero(.tertiary))
                    .disabled(!editor.exportJobs.contains { $0.status.isFinished })
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
    }

    private func row(_ job: ExportQueue.Job) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(job.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                HeroChip(label(job.status), tone: tone(job.status))
                if !job.status.isFinished && job.status != .canceling {
                    Button {
                        editor.exportQueue.cancel(job.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Hero.muted)
                    .accessibilityLabel("Cancel \(job.title)")
                } else if job.status == .completed {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: job.output)]) }
                        .buttonStyle(.hero(.tertiary, size: .sm))
                }
            }
            if job.status == .preparing || job.status == .exporting {
                ProgressView(value: job.progress).tint(Hero.accent)
                Text("\(Int(job.progress * 100)) % · \(job.message)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Hero.muted)
            }
            if let error = job.error {
                Text(error).font(.system(size: 12)).foregroundStyle(Hero.danger).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(job.warnings, id: \.self) { warning in
                Text(warning).font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue("\(label(job.status)), \(Int(job.progress * 100)) percent")
    }

    private func label(_ status: ExportQueue.Status) -> String {
        switch status {
        case .waiting: "Waiting"
        case .preparing: "Preparing"
        case .exporting: "Exporting"
        case .canceling: "Cancelling"
        case .completed: "Done"
        case .failed: "Failed"
        case .canceled: "Cancelled"
        }
    }

    private func tone(_ status: ExportQueue.Status) -> HeroChip.Tone {
        switch status {
        case .failed: .danger
        case .completed: .success
        case .waiting, .canceled, .canceling: .default
        case .preparing, .exporting: .accent
        }
    }
}
