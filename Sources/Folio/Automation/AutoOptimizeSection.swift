import FolioKit
import SwiftUI

/// The auto-optimize switches and the last few results with Undo. Shown in the menu-bar
/// shelf and in the workspace's Automations view; both read the same `AutoOptimizer`.
struct AutoOptimizeSection: View {
    @Bindable var optimizer: AutoOptimizer
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Auto-optimize")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.muted)
            Toggle(isOn: $optimizer.clipboardEnabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Copied images")
                    Text("Shrinks them on the clipboard, keeps the original for Undo")
                        .font(.system(size: 11))
                        .foregroundStyle(Hero.muted)
                }
            }
            .toggleStyle(.hero)
            Toggle(isOn: $optimizer.screenshotsEnabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("New screenshots")
                    Text("In \(FileManager.default.displayName(atPath: AutoOptimizer.screenshotsFolder.path)); originals go to the Trash")
                        .font(.system(size: 11))
                        .foregroundStyle(Hero.muted)
                }
            }
            .toggleStyle(.hero)
            ForEach(optimizer.history) { item in
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.foreground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(item.undone ? "Undone" : ConvertSummary.change(item.bytesIn, item.bytesOut))
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                        .monospacedDigit()
                    if !item.undone {
                        Button("Undo") { optimizer.undo(item.id) }
                            .buttonStyle(.hero(.ghost, size: .sm))
                            .accessibilityLabel("Undo optimizing \(item.name)")
                    }
                }
                .frame(height: 28)
                .accessibilityElement(children: .contain)
            }
        }
        // Each result has its own Undo here; Edit › Undo in this window reaches the latest too.
        .onChange(of: optimizer.history.first?.id) { _, id in
            guard let id, let item = optimizer.history.first, !item.undone, let undoManager else { return }
            undoManager.registerUndo(withTarget: optimizer) { $0.undo(id) }
            undoManager.setActionName("Optimize \(item.name)")
        }
    }
}
