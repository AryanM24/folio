import AppKit
import FolioKit
public import SwiftUI
public import UniformTypeIdentifiers

/// A `.tex` file.
///
/// Like `CodeDocument`, the text lives in the editor's `NSTextStorage` once a window is open,
/// so typing never copies the document; ``snapshot(contentType:)`` copies it once per save.
/// NSDocument (through `DocumentGroup`) gives autosave in place and Versions ("Revert To").
///
/// Threading: see `CodeDocument`. NSDocument blocks the main thread while its background
/// writer takes the snapshot, so nothing mutates concurrently.
public final class LaTeXDocument: ReferenceFileDocument, @unchecked Sendable {
    public nonisolated static var readableContentTypes: [UTType] { FileKind.latex.readableTypes }

    private(set) var loadedText: String
    nonisolated(unsafe) weak var liveText: NSTextStorage?
    /// Files that weren't UTF-8 are written back in Latin-1 so nothing is lost.
    private let encoding: String.Encoding

    public nonisolated init() {
        loadedText = ""
        encoding = .utf8
    }

    /// A new file with a template's text, for the workspace's New menu.
    public nonisolated static func templateData(_ template: TeXTemplate = .article) -> Data { Data(template.source.utf8) }

    public nonisolated init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw FolioError("This file couldn’t be read. It may have been moved, or it may not be a text file.")
        }
        if let text = String(data: data, encoding: .utf8) {
            loadedText = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            encoding = .utf8
        } else {
            loadedText = String(decoding: data, as: UTF8.self)
            encoding = String(data: data, encoding: .isoLatin1) != nil ? .isoLatin1 : .utf8
            if encoding == .isoLatin1, let latin = String(data: data, encoding: .isoLatin1) { loadedText = latin }
        }
    }

    var text: String { liveText?.string ?? loadedText }

    @MainActor func editorWillClose(text: String) { loadedText = text }

    /// Replaces the whole text (templates) before an editor exists.
    @MainActor func setInitialText(_ text: String) { loadedText = text }

    public nonisolated func snapshot(contentType: UTType) throws -> String {
        readDuringSave { text }
    }

    public nonisolated func fileWrapper(snapshot: String, configuration: WriteConfiguration) throws -> FileWrapper {
        guard let data = snapshot.data(using: encoding) ?? snapshot.data(using: .utf8) else {
            throw FolioError("This text couldn’t be saved.")
        }
        return FileWrapper(regularFileWithContents: data)
    }
}
