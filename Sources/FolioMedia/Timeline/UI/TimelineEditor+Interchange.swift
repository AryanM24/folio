import AppKit
import FolioKit
import UniformTypeIdentifiers

/// Interchange files, project packages and frame capture from the editor's menus.
extension TimelineEditor {
    nonisolated private static func write(_ data: Data, to url: URL) async throws {
        try await MediaExport.writeAtomically(to: url) { try data.write(to: $0) }
    }

    // MARK: NLE interchange

    /// Writes the timeline as Final Cut Pro or Premiere XML where the person chooses.
    func exportInterchange(_ format: InterchangeFormat) {
        guard project.tracks.contains(where: { !$0.clips.isEmpty }) else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .xml]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultExportName
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let timeline = InterchangeTimeline(project, name: defaultExportName)
        let data: Data
        switch format {
        case .xmeml: data = XMEMLExport.data(timeline)
        case .fcpxml(let version): data = FCPXMLExport.data(timeline, version: version)
        }
        Task {
            do {
                try await Self.write(data, to: url)
                lastExport = url
                if let note = timeline.warnings.first {
                    let alert = NSAlert()
                    alert.messageText = "Exported “\(url.lastPathComponent)”"
                    alert.informativeText = note
                    if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
                }
            } catch {
                report(error, title: "Couldn’t export “\(url.lastPathComponent)”")
            }
        }
    }

    // MARK: Project package

    /// Copies the media into a new package folder and queues it like an export, so it shows
    /// in the queue with progress and Cancel. Anything skipped is listed when it finishes.
    func exportPackage() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.message = "Choose a name for the project package folder. Media is copied into it."
        panel.nameFieldStringValue = defaultExportName + "." + ProjectPackage.folderExtension
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension != ProjectPackage.folderExtension { url.appendPathExtension(ProjectPackage.folderExtension) }
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return report(
                FolioError("\(url.lastPathComponent) already exists. Pick a new name; Folio never replaces a folder."),
                title: "Couldn’t make the package")
        }
        let snapshot = project
        let target = url
        exportQueue.enqueue(title: "Package \(url.lastPathComponent)", output: url) { report in
            let result = try await ProjectPackage.create(snapshot, at: target, progress: { report($0, "copying media") })
            var warnings = result.skipped.map { "Not copied: \($0.name) (\($0.reason))." }
            if !result.missing.isEmpty { warnings.append("Missing, so not copied: \(result.missing.joined(separator: ", ")).") }
            return ExportQueue.Outcome(warnings: warnings)
        }
        showsExportQueue = true
    }

    /// Asks for a package folder and opens the project inside it. Sources resolve inside the folder.
    static func openPackage() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a project package (.\(ProjectPackage.folderExtension))"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard let file = ProjectPackage.projectFile(in: folder) else {
            let alert = NSAlert()
            alert.messageText = "No project in “\(folder.lastPathComponent)”"
            alert.informativeText = "A project package holds a .\(VideoAgent.projectExtension) file next to its Media folder."
            alert.runModal()
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, _ in }
    }

    // MARK: Frames

    /// Saves the frame at the playhead, as the timeline renders it, as PNG, JPEG or HEIC.
    func captureFrame(as type: UTType) {
        guard project.duration > .zero else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultExportName + " frame"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = project
        let at = min(playhead, max(.zero, snapshot.duration - snapshot.frameDuration))
        Task {
            do {
                var options = RenderOptions()
                options.analysis = CachedAnalysis()
                let render = try await TimelineBuilder.build(snapshot, options: options)
                let image = try await TimelineExport.still(TimelineMovie(render, project: snapshot), at: at.cmTime)
                let data = try VideoAgent.encoded(image, as: type, quality: 0.9)
                try await Self.write(data, to: url)
                lastExport = url
            } catch {
                report(error, title: "Couldn’t save the frame")
            }
        }
    }
}
