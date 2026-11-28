public import FolioKit
import Foundation
import UniformTypeIdentifiers

/// The on-device AI tools for the Tools view, File › Tools, Finder Quick Actions and `folio_run`.
///
/// Summaries, questions and names have no tool on purpose: an agent calling Folio is a better
/// model than the one on the Mac, and in the app they live in the editors and the rename sheet.
public enum IntelligenceTools {
    public nonisolated static let all: [FolioTool] = [translate, tablesFromScans, upscaleVideo]

    nonisolated static let translate = FolioTool(
        id: "docs.translate",
        title: "Translate",
        subtitle: "On-device copies of documents, PDFs and subtitles in another language",
        symbol: "translate",
        inputTypes: Translator.inputTypes,
        options: [
            .init(id: "to", label: "Translate to", choices: Translator.languages.map { ($0.id, $0.name) }, defaultValue: "en")
        ]
    ) { inputs, options in
        var outputs: [URL] = []
        for url in inputs {
            try Task.checkCancellation()
            outputs.append(try await Translator.translateFile(url, to: options["to"] ?? "en"))
        }
        return outputs
    }

    nonisolated static let tablesFromScans = FolioTool(
        id: "sheets.fromScan",
        title: "Tables to Spreadsheet",
        subtitle: "Read the tables in scans and photos into Excel or CSV (macOS 26)",
        symbol: "tablecells.badge.ellipsis",
        inputTypes: DocumentTables.inputTypes,
        options: [.init(id: "format", label: "Save as", choices: [("xlsx", "Excel (.xlsx)"), ("csv", "CSV")], defaultValue: "xlsx")]
    ) { inputs, options in
        [try await DocumentTables.spreadsheet(from: inputs, format: options["format"] ?? "xlsx")]
    }

    nonisolated static let upscaleVideo = FolioTool(
        id: "media.upscale",
        title: "Upscale Video 2×",
        subtitle: VideoUpscaler.methodDescription + ", up to 4K",
        symbol: "arrow.up.left.and.arrow.down.right",
        inputTypes: [.movie]
    ) { inputs, _ in
        var outputs: [URL] = []
        for url in inputs { outputs.append(try await VideoUpscaler.upscale(url)) }
        return outputs
    }
}
