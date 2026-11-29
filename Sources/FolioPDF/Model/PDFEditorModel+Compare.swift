import AppKit
import FolioKit
import PDFKit

/// One comparison of the open PDF (the revision) with another file (the original).
nonisolated struct CompareSession: Identifiable {
    let id = UUID()
    let original: URL
    let result: PDFComparer.Result
    /// Difference images for the pages whose pixels changed, by 1-based page number.
    let images: [Int: NSImage]
}

/// "Compare with…": read-only. Nothing in the open document changes; the marked-up
/// copy is a separate export.
extension PDFEditorModel {
    func compareWithFile() async {
        guard let url = await Exporter.pick(types: [.pdf], multiple: false, window: pdfView?.window).first else { return }
        await compare(with: url)
    }

    func compare(with url: URL) async {
        guard busyMessage == nil else { return }
        busyMessage = "Comparing…"
        defer { busyMessage = nil }
        let access = document.access
        do {
            let session = try await Background.run {
                let original = try PDFOperations.load(url)
                return access.withLock { revision in
                    let result = PDFComparer.compare(original, revision)
                    var images: [Int: NSImage] = [:]
                    for change in result.pages where change.onlyIn == nil {
                        guard let a = original.page(at: (change.originalPage ?? change.page) - 1),
                            let b = revision.page(at: change.page - 1),
                            let image = PDFComparer.visualDiff(a, b, makeImage: true)?.image
                        else { continue }
                        images[change.page] = NSImage(cgImage: image, size: .zero)
                    }
                    return Unchecked(value: CompareSession(original: url, result: result, images: images))
                }
            }.value
            comparison = session
        } catch {
            show(error, title: "Couldn't compare")
        }
    }

    /// Saves a copy of the open PDF with the changes marked as annotations.
    func exportChanges(_ session: CompareSession) async {
        let access = document.access
        let url = session.original
        await Exporter.save(suggestedName: "\(title) changes", type: .pdf, window: pdfView?.window) {
            try await Background.run {
                let original = try PDFOperations.load(url)
                return try access.withLock { revision in
                    let result = PDFComparer.compare(original, revision)
                    return try PDFOperations.data(PDFComparer.changesDocument(original: original, revision: revision, result: result))
                }
            }
        }
    }
}
