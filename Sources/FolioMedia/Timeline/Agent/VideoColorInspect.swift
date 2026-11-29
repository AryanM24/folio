import FolioKit
public import Foundation

public nonisolated extension VideoAgent {
    /// Histogram (RGB and luma), waveform and vectorscope numbers for the frame at timeline
    /// `time` of a project, or of one clip alone (`clip`: an id, as `folio_video_project`
    /// describes it). With `image`, a PNG of the three scopes comes back too.
    static func inspectColor(
        _ project: URL, time: Double, clip: String?, image: Bool, finished: Bool = true
    ) async throws -> (json: Data, png: Data?) {
        let p = try load(project)
        var clipID: ClipID?
        if let clip {
            guard let uuid = UUID(uuidString: clip), p.clip(ClipID(uuid)) != nil else { throw FolioError("No clip \(clip).") }
            clipID = ClipID(uuid)
        }
        let frame = try await ClipFrame.render(p, clip: clipID, at: Time(seconds: max(0, time)), maxDimension: 640, captions: finished)
        let scopes = ColorScopes(frame)
        var info: [String: Any] = scopes.summary()
        info["project"] = project.path(percentEncoded: false)
        info["time_s"] = round3(time)
        if let clip { info["clip"] = clip }
        info["frame"] = ["width": frame.width, "height": frame.height]
        info["color_space"] = "display-encoded sRGB; levels are 0 (black) to 1 (white)"
        return (try encode(info), image ? scopes.png() : nil)
    }
}
