import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// "Insert Scanned Pages…": photos of documents, flattened, cleaned and made searchable.
struct ScanSheet: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var images: [URL] = []
    @State private var filter = Scanner.Filter.color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Insert scanned pages").font(.system(size: 15, weight: .semibold))
                Text("Folio finds the page in each photo, straightens it, cleans it up and recognizes its text.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            HStack(spacing: 12) {
                Button("Choose Images…", action: choose).buttonStyle(.hero(.secondary))
                Text(images.isEmpty ? "No images chosen" : images.count == 1 ? images[0].lastPathComponent : "\(images.count) images")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 12) {
                Text("Look").font(.system(size: 13))
                HeroTabs(Scanner.Filter.allCases.map { ($0, $0.title, nil) }, selection: $filter).frame(width: 340)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(images.count > 1 ? "Insert \(images.count) Pages" : "Insert Page") {
                    let (images, filter) = (images, filter)
                    dismiss()
                    Task { await model.insertScans(images, filter: filter) }
                }
                .buttonStyle(.hero(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(images.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose photos of documents, in page order"
        if panel.runModal() == .OK { images = panel.urls }
    }
}
