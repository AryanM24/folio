public import FolioKit
import Foundation
import UniformTypeIdentifiers

/// The archive tools for `folio_run`, the CLI and the app: extract an archive, or make one from files and folders.
/// Neither takes a password: an encrypted archive fails with `ENCRYPTED` (the Archive window asks for it instead).
public nonisolated enum ArchiveTools {
    public static let all: [FolioTool] = [extract, create]

    static let extract = FolioTool(
        id: "archive.extract", title: "Extract Archive", subtitle: "Unpack zip, rar, 7z, tar and disk images next to them",
        symbol: "archivebox", inputTypes: FileKind.archive.readableTypes
    ) { inputs, _ in
        var outputs: [URL] = []
        for input in inputs {
            outputs.append(try await offPool { try LibArchive.extract(input, into: input.deletingLastPathComponent()) })
        }
        return outputs
    }

    static let create = FolioTool(
        id: "archive.create", title: "Make Archive", subtitle: "Pack files and folders, leaving out .DS_Store and __MACOSX",
        symbol: "archivebox.fill", inputTypes: [.item],
        options: [
            FolioTool.Option(
                id: "format", label: "Format",
                choices: [("zip", "Zip"), ("tar.gz", "tar.gz"), ("tar.xz", "tar.xz"), ("7z", "7-Zip")], defaultValue: "zip")
        ]
    ) { inputs, options in
        let format = Format(id: options["format"] ?? "zip") ?? .zip
        return [try await offPool { try createNextTo(inputs, format: format) }]
    }

    /// One archive next to the first input: named after it, or "Archive" for several. Written to a hidden file first.
    static func createNextTo(_ inputs: [URL], format: Format) throws -> URL {
        guard let first = inputs.first else { throw FolioError("Choose files to archive.") }
        let name = inputs.count == 1 ? Format.stem(of: first) : "Archive"
        let output = FolioTool.unique(in: first.deletingLastPathComponent(), name: name, ext: format.fileExtension)
        let temp = output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try LibArchive.create(inputs, to: temp, format: format)
        try FileManager.default.moveItem(at: temp, to: output)
        return output
    }
}
