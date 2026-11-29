import FolioConvert
import FolioKit
import Foundation

// Shared by the tools that read a file and write an edited copy (folio_sheet, folio_pdf_form,
// folio_docx_fill) and the read-only ones (folio_find, folio_diff).

extension Agent {
    /// Where an edited copy goes: `output` if given (never an existing file), else a free name
    /// next to `input` ("report filled.pdf").
    static func copyDestination(_ output: String?, for input: URL, suffix: String, context: ToolContext) throws -> URL {
        if let output {
            let url = try context.policy.check(output, .write)
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw ConvertError(.outputExists, "\(output) already exists.", hint: "Folio never overwrites. Pick a new output path.")
            }
            return url
        }
        let folder = input.deletingLastPathComponent()
        _ = try context.policy.check(folder.path, .write)
        return FolioTool.unique(in: folder, name: input.deletingPathExtension().lastPathComponent + suffix, ext: input.pathExtension)
    }

    /// Writes `data` to `url` without replacing anything that appeared there in the meantime.
    static func writeNew(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: url, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {
            throw ConvertError(.outputExists, "\(url.path) already exists.", hint: "Folio never overwrites. Pick a new output path.")
        }
    }

    /// A successful answer with the call's duration, which every file tool reports.
    static func done(
        _ structured: [String: JSONValue], text: String, start: ContinuousClock.Instant, ok: Int = 1, failed: Int = 0
    ) -> ToolOutput {
        var structured = structured
        structured["duration_ms"] = .int(Int64(milliseconds(since: start)))
        return ToolOutput(structured: .object(structured), text: text, image: nil, isError: false, ok: ok, failed: failed)
    }

    /// Reads `url` through the policy and checks it exists.
    static func existingFile(_ path: String, context: ToolContext) throws -> URL {
        let url = try context.policy.check(path, .read)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ConvertError(.notFound, "No file at \(path).") }
        return url
    }
}
