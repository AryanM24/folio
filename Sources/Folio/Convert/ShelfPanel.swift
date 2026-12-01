import AppKit
import FolioCode
import FolioConvert
import FolioKit

/// What the shelf's Clipboard and Captures sections show and do. It looks at the clipboard
/// when the popover opens, and runs the Captures query only while the popover is open.
@Observable
final class ShelfPanel {
    static let shared = ShelfPanel()
    static let clipboardKey = "clipboard"

    nonisolated struct Capture: Identifiable, Hashable, Sendable {
        let url: URL
        let kind: CaptureRules.Kind
        let created: Date
        /// The capture app that made it, when the name says so.
        let app: CaptureRules.App?
        var id: URL { url }
    }

    private(set) var clipboard: ClipboardKind?
    private(set) var captures: [Capture] = []
    /// Files last opened in Folio that still exist, newest first.
    private(set) var recentFiles: [URL] = []
    /// The capture apps that are installed, and where.
    private(set) var captureApps: [CaptureRules.App: URL] = [:]
    /// Rows doing long work (the clipboard row, or a capture's path) and their last message.
    private(set) var busy: Set<String> = []
    private(set) var notes: [String: String] = [:]
    /// Closes the popover; set by the shelf.
    @ObservationIgnored var close: () -> Void = {}

    @ObservationIgnored private var search: SpotlightSearch?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let log = Log.make("Shelf")

    // MARK: Open and close

    func opened() {
        notes = [:]
        clipboard = Self.readClipboard()
        recentFiles = Array(
            NSDocumentController.shared.recentDocumentURLs
                .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
                .prefix(3))
        captureApps = Dictionary(
            uniqueKeysWithValues: CaptureRules.App.allCases.compactMap { app in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID).map { (app, $0) }
            })
        guard search == nil else { return }
        let folder = AutoOptimizer.screenshotsFolder
        let predicate = CaptureRules.predicate(folder: folder, since: Date().addingTimeInterval(-CaptureRules.window))
        let search = SpotlightSearch(
            predicate: predicate, scopes: [NSMetadataQueryUserHomeScope, folder.path(percentEncoded: false)]
        ) { [weak self] results in self?.refresh(results.map(\.url)) }
        self.search = search
        search.start()
    }

    func closed() {
        search?.stop()
        search = nil
        generation += 1
    }

    /// Resource values for a few hundred files: read off the main thread.
    private func refresh(_ urls: [URL]) {
        generation += 1
        let current = generation
        Task {
            let found = await Task.detached(priority: .utility) { Self.pick(urls) }.value
            if current == generation, search != nil { captures = found }
        }
    }

    nonisolated static func pick(_ urls: [URL], now: Date = Date()) -> [Capture] {
        let since = now.addingTimeInterval(-CaptureRules.window)
        let found = urls.compactMap { url -> Capture? in
            guard !SpotlightSearch.isNoise(url), let kind = CaptureRules.kind(of: url),
                let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate, created >= since
            else { return nil }
            return Capture(url: url, kind: kind, created: created, app: CaptureRules.app(of: url))
        }
        return Array(found.sorted { $0.created > $1.created }.prefix(CaptureRules.limit))
    }

    private static func readClipboard() -> ClipboardKind? {
        let pasteboard = NSPasteboard.general
        let types = (pasteboard.types ?? []).map(\.rawValue)
        let urls = types.contains("public.file-url") ? fileURLs() : []
        var length = 0
        if types.contains(where: { $0.hasSuffix("plain-text") || $0.hasSuffix("markdown") || $0 == "NSStringPboardType" }) {
            // Only the start matters: "at least 20 characters" never needs a megabyte of text.
            length = String((pasteboard.string(forType: .string) ?? "").prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        return ClipboardKind.detect(types: types, fileExtensions: urls.map(\.pathExtension), textLength: length)
    }

    private static func fileURLs() -> [URL] {
        NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Runs `work` with a spinner on the row `key`, then shows what it returns under the name.
    private func perform(_ key: String, _ work: @escaping () async -> String?) {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        notes[key] = nil
        Task {
            let note = await work()
            busy.remove(key)
            notes[key] = note
        }
    }

    // MARK: Quick actions

    func convertFiles() {
        close()
        ConvertFlow.present([])
    }

    /// Asks for files, then compresses each to its own format, like Finder's "Compress with Folio".
    func compressFiles() {
        close()
        NSApp.activate()
        Task { ConvertFlow.compress(await Exporter.pick(types: ConvertFlow.readableTypes, window: nil)) }
    }

    func makePDF() {
        guard let tool = ToolCatalog.tool(id: "pdf.imagesToPDF") else { return }
        close()
        NSApp.activate()
        ToolRunner.shared.start(tool)
    }

    func showTools() {
        close()
        ConvertFlow.showWorkspace()
        WorkspaceModel.shared.go(.tools)
    }

    func open(_ url: URL) {
        close()
        WorkspaceModel.shared.openFile(url)
    }

    // MARK: Clipboard actions

    func optimizeClipboard() {
        perform(Self.clipboardKey) {
            let optimizer = AutoOptimizer.shared
            let before = optimizer.history.first?.id
            guard optimizer.optimizeClipboard() else { return "Nothing to optimize" }
            while optimizer.clipboardBusy { try? await Task.sleep(for: .milliseconds(100)) }
            guard let item = optimizer.history.first, item.id != before else { return "Already as small as it gets" }
            return "Optimized, \(ConvertSummary.change(item.bytesIn, item.bytesOut))"
        }
    }

    func saveClipboardImage(as format: Format) {
        ConvertFlow.convertClipboard(to: format)
        close()
    }

    func copyClipboardText() {
        let pasteboard = NSPasteboard.general
        let types = ["public.png", "public.tiff", "public.jpeg", "public.heic"].map { NSPasteboard.PasteboardType($0) }
        let data = types.lazy.compactMap { pasteboard.data(forType: $0) }.first ?? NSImage(pasteboard: pasteboard)?.tiffRepresentation
        perform(Self.clipboardKey) {
            guard let data else { return "Nothing to read" }
            return await Self.deliver(Task.detached { try? TextRecognizer.text(from: data) }.value)
        }
    }

    func convertCopiedFiles() {
        ConvertFlow.present(Self.fileURLs())
        close()
    }

    func makePDFOfCopiedImages() {
        let urls = Self.fileURLs()
        guard let tool = ToolCatalog.tool(id: "pdf.imagesToPDF") else { return }
        perform(Self.clipboardKey) {
            await ToolRunner.shared.run(tool, inputs: urls.filter(tool.accepts), options: [:])
            return nil
        }
    }

    /// The clipboard's text, typeset with the designed PDF renderer.
    func saveClipboardTextAsPDF() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        savePDF(named: ClipboardKind.pdfName(forText: text)) { try DesignedPDF.render(markdown: text).data }
    }

    func saveClipboardPDF() {
        guard let data = NSPasteboard.general.data(forType: NSPasteboard.PasteboardType("com.adobe.pdf")) else { return }
        savePDF(named: "Clipboard") { data }
    }

    func compressClipboardPDF() {
        guard let data = NSPasteboard.general.data(forType: NSPasteboard.PasteboardType("com.adobe.pdf")) else { return }
        perform(Self.clipboardKey) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "Folio Clipboard/\(UUID().uuidString)")
            let input = folder.appending(path: "Clipboard.pdf")
            let wrote = await Task.detached {
                (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
                    && (try? data.write(to: input)) != nil
            }.value
            guard wrote else { return "Couldn't read the PDF" }
            let request = ConvertRequest(
                inputs: [input], target: nil, quality: .balanced, outputDirectory: ConvertFlow.clipboardDestination)
            ConvertFlow.run(request, primary: .reveal, cleanup: [folder])
            self.close()
            return nil
        }
    }

    /// Writes `render()` into the clipboard destination under a free name, then shows it like any result.
    private func savePDF(named name: String, render: @escaping @Sendable () throws -> Data) {
        perform(Self.clipboardKey) {
            let destination = ConvertFlow.clipboardDestination
            let saved = await Task.detached { () -> Result<ConvertRow, any Error> in
                Result {
                    let data = try render()
                    let url = FolioTool.unique(in: destination, name: name, ext: "pdf")
                    try data.write(to: url, options: .atomic)
                    return ConvertRow(name: url.lastPathComponent, output: url, bytesIn: Int64(data.count))
                }
            }.value
            switch saved {
            case .success(let row):
                ConvertHistory.shared.add([row])
                ResultCard.show([row])
                self.close()
                return nil
            case .failure(let error):
                self.log.error("Couldn't save the clipboard as PDF: \(error.localizedDescription, privacy: .public)")
                return "Couldn't save: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Capture actions

    func optimize(_ capture: Capture) {
        perform(capture.url.path(percentEncoded: false)) {
            let optimizer = AutoOptimizer.shared
            let before = optimizer.history.first?.id
            await optimizer.optimizeScreenshot(capture.url)
            guard let item = optimizer.history.first, item.id != before else { return "Already as small as it gets" }
            return "Optimized, \(ConvertSummary.change(item.bytesIn, item.bytesOut))"
        }
    }

    func copyText(_ capture: Capture) {
        let url = capture.url
        perform(url.path(percentEncoded: false)) {
            await Self.deliver(Task.detached { try? TextRecognizer.text(at: url) }.value)
        }
    }

    func convert(_ capture: Capture) {
        ConvertFlow.present([capture.url])
        close()
    }

    /// Runs a tool such as `media.compress` on a capture, with its default options.
    func run(toolID: String, on capture: Capture) {
        guard let tool = ToolCatalog.tool(id: toolID) else { return }
        perform(capture.url.path(percentEncoded: false)) {
            await ToolRunner.shared.run(tool, inputs: [capture.url], options: [:])
            return nil
        }
    }

    func reveal(_ capture: Capture) {
        NSWorkspace.shared.activateFileViewerSelecting([capture.url])
    }

    func open(_ app: CaptureRules.App) {
        guard let url = captureApps[app] else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        close()
    }

    /// Puts recognized text on the clipboard and says how much.
    private static func deliver(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "No text found" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return "Copied \(text.count) character\(text.count == 1 ? "" : "s")"
    }
}
