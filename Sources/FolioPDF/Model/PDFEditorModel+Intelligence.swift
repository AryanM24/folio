import PDFKit

extension PDFEditorModel {
    /// The text layer, page by page, for the Summary and Translate panels. Stops at about 150,000
    /// characters, past what the summarizer reads anyway.
    var plainText: String {
        var text = ""
        for index in 0..<pdf.pageCount where text.count < 150_000 {
            text += (pdf.page(at: index)?.string ?? "") + "\n\n"
        }
        return text
    }
}
