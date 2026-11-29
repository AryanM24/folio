import FolioKit
public import Foundation

/// Export for agents: queued renders, NLE interchange files and self-contained packages.
/// Requests and results are JSON, like the rest of `VideoAgent`.
public nonisolated extension VideoAgent {
    // MARK: Queued renders

    /// Queues a render of `project` (the arguments `render` takes) and returns at once with
    /// the job: `job_id`, `status`, `output`. It runs after the jobs ahead of it. Poll with
    /// `exportJobs`, stop it with `cancelExport`, or `ExportQueue.wait` for it.
    static func queueRender(_ project: URL, to requested: URL?, request: Data, queue: ExportQueue = .shared) throws -> Data {
        var output = try renderOutput(project, requested: requested, request: request)
        if queue.reserves(output.path(percentEncoded: false)) {
            guard requested == nil else { throw FolioError("An export to \(output.lastPathComponent) is already queued.") }
            let folder = output.deletingLastPathComponent()
            let name = output.deletingPathExtension().lastPathComponent
            var n = 2
            repeat {
                output = folder.appending(path: "\(name) \(n)").appendingPathExtension(output.pathExtension)
                n += 1
            } while queue.reserves(output.path(percentEncoded: false))
                || FileManager.default.fileExists(atPath: output.path(percentEncoded: false))
        }
        let target = output
        let job = queue.enqueue(title: "Render \(project.deletingPathExtension().lastPathComponent)", output: target) { report in
            let json = try await render(project, to: target, request: request) { report($0, $1) }
            let warnings = (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?["warnings"] as? [String] ?? []
            return ExportQueue.Outcome(warnings: warnings, result: json)
        }
        return try encode(jobInfo(job, queue: queue))
    }

    /// One job, or all of them, as JSON (`jobs`, newest first).
    static func exportJobs(id: String?, queue: ExportQueue = .shared) throws -> Data {
        if let id {
            guard let job = queue.job(id) else { throw FolioError("There's no export with id \(id).") }
            return try encode(jobInfo(job, queue: queue))
        }
        return try encode(["jobs": queue.jobs().reversed().map { jobInfo($0, queue: queue) }])
    }

    /// Cancels a job and says what became of it.
    static func cancelExport(id: String, queue: ExportQueue = .shared) throws -> Data {
        guard let before = queue.job(id) else { throw FolioError("There's no export with id \(id).") }
        let requested = queue.cancel(id)
        var info = jobInfo(queue.job(id) ?? before, queue: queue)
        info["cancellation_requested"] = requested
        return try encode(info)
    }

    static func jobInfo(_ job: ExportQueue.Job, queue: ExportQueue) -> [String: Any] {
        var info: [String: Any] = [
            "job_id": job.id, "title": job.title, "status": job.status.rawValue, "progress": round3(job.progress),
            "output": job.output,
        ]
        if !job.message.isEmpty { info["message"] = job.message }
        if job.status == .waiting { info["queue_position"] = queue.position(of: job.id) }
        if let error = job.error { info["error"] = error }
        if !job.warnings.isEmpty { info["warnings"] = job.warnings }
        if let data = job.result, let result = try? JSONSerialization.jsonObject(with: data) { info["result"] = result }
        return info
    }

    // MARK: Interchange

    /// Writes the project's timeline as an NLE interchange file: `format` `xmeml` (Premiere,
    /// Final Cut 7, Resolve) or `fcpxml` with `version` 1.10 … 1.14 (Final Cut Pro, Resolve).
    /// `requested` `nil` writes next to the project. Never replaces a file.
    static func exportInterchange(_ project: URL, to requested: URL?, request: Data) async throws -> Data {
        let a = try AgentArgs.parse(request, context: "interchange")
        try a.only(["format", "version"])
        let format: InterchangeFormat
        switch try a.string("format") ?? "fcpxml" {
        case "xmeml", "xml": format = .xmeml
        case "fcpxml":
            let version = try a.string("version") ?? "1.10"
            guard InterchangeFormat.fcpxmlVersions.contains(version) else {
                throw a.fail("“version” is one of: \(InterchangeFormat.fcpxmlVersions.joined(separator: ", ")).")
            }
            format = .fcpxml(version: version)
        default: throw a.fail("“format” is xmeml or fcpxml.")
        }
        let p = try load(project)
        let name = project.deletingPathExtension().lastPathComponent
        guard p.tracks.contains(where: { !$0.clips.isEmpty }) else {
            throw FolioError("The timeline is empty, so there's nothing to export.")
        }
        let output =
            requested ?? FolioTool.unique(in: project.deletingLastPathComponent(), name: name, ext: format.fileExtension)
        guard !FileManager.default.fileExists(atPath: output.path(percentEncoded: false)) else {
            throw FolioError("\(output.lastPathComponent) already exists. Pick a new name; Folio never replaces a file.")
        }
        let timeline = InterchangeTimeline(p, name: name)
        let data: Data
        var info: [String: Any] = ["project": project.path(percentEncoded: false), "path": output.path(percentEncoded: false)]
        switch format {
        case .xmeml:
            data = XMEMLExport.data(timeline)
            info["format"] = "xmeml"
        case .fcpxml(let version):
            data = FCPXMLExport.data(timeline, version: version)
            info["format"] = "fcpxml"
            info["version"] = version
        }
        try await MediaExport.writeAtomically(to: output) { try data.write(to: $0) }
        info["tracks"] = timeline.tracks.count
        info["clips"] = timeline.tracks.reduce(0) { $0 + $1.clips.count }
        info["markers"] = timeline.markers.count
        info["frame_rate"] = timeline.rate.description
        info["bytes"] = data.count
        var warnings = timeline.warnings
        let missing = p.sources.filter { if case .missing = $0.resolve() { true } else { false } }
        if !missing.isEmpty { warnings.append("\(missing.count) source file(s) are missing; the file still names them.") }
        info["warnings"] = warnings
        return try encode(info)
    }

    // MARK: Package

    /// Copies every source into a new package folder (`<name>.folio-package`) with the
    /// project rewritten to relative paths. Never replaces anything.
    static func exportPackage(_ project: URL, to requested: URL?, check: PathCheck? = nil, progress: Progress? = nil) async throws -> Data {
        let p = try load(project)
        let name = project.deletingPathExtension().lastPathComponent
        let folder =
            requested
            ?? FolioTool.unique(in: project.deletingLastPathComponent(), name: name, ext: ProjectPackage.folderExtension)
        let report = try await ProjectPackage.create(
            p, at: folder, permit: { _ = try check?($0.path(percentEncoded: false), false) }, progress: { progress?($0, "copying media") })
        var info: [String: Any] = [
            "package": report.folder.path(percentEncoded: false), "project": report.project.path(percentEncoded: false),
            "files_copied": report.copied, "bytes": report.bytes,
        ]
        if !report.missing.isEmpty {
            info["warnings"] = ["Missing, so not copied: \(report.missing.joined(separator: ", "))."]
        }
        if !report.skipped.isEmpty {
            info["skipped"] = report.skipped.map { ["file": $0.name, "reason": $0.reason] }
            info["warnings"] = ((info["warnings"] as? [String]) ?? []) + report.skipped.map { "Not copied: \($0.name) (\($0.reason))." }
        }
        return try encode(info)
    }
}
