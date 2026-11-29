import AVFoundation
import AppKit
import FolioKit
import ImageIO
import Testing

@testable import FolioMedia

private func object(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

private func dimensions(_ url: URL) throws -> (Int, Int, String) {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (
        props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0,
        CGImageSourceGetType(source) as String? ?? ""
    )
}

@Suite("Frames and inspection", .timeLimit(.minutes(1)))
struct FrameToolsTests {
    @Test("A timeline frame saves as PNG, JPEG and HEIC, full size or fitted, and never over a file")
    func captureTimeline() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 320, height: 180)
        let project = folder.appending(path: "cut.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())

        let full = try await VideoAgent.captureFrame(project: project, media: nil, to: nil, request: Data(#"{"time_s":0.5}"#.utf8))
        let png = URL(filePath: try #require(try object(full.info)["path"] as? String))
        #expect(png.pathExtension == "png" && png.lastPathComponent.hasPrefix("cut frame 0m00.500s"))
        let (w, h, type) = try dimensions(png)
        #expect((w, h) == (320, 180) && type == "public.png")
        #expect(full.preview.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))

        let jpg = folder.appending(path: "small.jpg")
        let small = try await VideoAgent.captureFrame(
            project: project, media: nil, to: jpg, request: Data(#"{"width":160,"quality":0.5}"#.utf8))
        #expect(try dimensions(jpg).0 == 160 && (try dimensions(jpg).1) == 90 && (try object(small.info)["format"] as? String) == "jpg")
        let heic = folder.appending(path: "frame.heic")
        _ = try await VideoAgent.captureFrame(project: project, media: nil, to: heic, request: Data(#"{"max_dimension":16384}"#.utf8))
        #expect(try dimensions(heic).2 == "public.heic")

        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.captureFrame(project: project, media: nil, to: jpg, request: Data())
        }
        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.captureFrame(
                project: project, media: nil, to: folder.appending(path: "x.png"), request: Data(#"{"format":"heic"}"#.utf8))
        }
    }

    @Test("A media frame needs no project, and an image file passes through")
    func captureMedia() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 128, height: 64)
        let out = folder.appending(path: "grab.png")
        let result = try await VideoAgent.captureFrame(project: nil, media: video, to: out, request: Data(#"{"time_s":99}"#.utf8))
        #expect(try dimensions(out).0 == 128 && (try object(result.info)["time_s"] as? Double ?? 99) < 1)
        let again = folder.appending(path: "again.png")
        _ = try await VideoAgent.captureFrame(project: nil, media: out, to: again, request: Data())
        #expect(try dimensions(again).0 == 128)
    }

    @Test("inspect_media returns facts, a labelled contact sheet and the transcript slot")
    func inspect() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 2, width: 160, height: 90)
        let result = try await VideoAgent.inspectMedia(video, request: Data(#"{"frames":4,"transcript":false,"max_dimension":400}"#.utf8))
        let info = try object(result.info)
        #expect((info["video"] as? [String: Any])?["width"] as? Int == 160)
        let sheet = try #require(info["contact_sheet"] as? [String: Any])
        #expect((sheet["times_s"] as? [Double]) == [0.25, 0.75, 1.25, 1.75] && sheet["columns"] as? Int == 2)
        #expect(result.sheet?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(info["transcript"] == nil)
        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.inspectMedia(video, request: Data(#"{"nope":1}"#.utf8))
        }
    }

    @Test("The package export asks the path check about every file and lists what it skips")
    func packageChecks() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 128, height: 64)
        let project = folder.appending(path: "p.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())
        let info = try object(
            try await VideoAgent.exportPackage(
                project, to: nil,
                check: { path, write in
                    #expect(!write)
                    throw FolioError("PATH_NOT_ALLOWED \(path)")
                }))
        #expect(info["files_copied"] as? Int == 0)
        let skipped = try #require(info["skipped"] as? [[String: String]])
        #expect(skipped.count == 1 && skipped[0]["reason"]?.contains("not allowed") == true)
        #expect((info["warnings"] as? [String])?.first?.contains("Not copied") == true)
    }
}

@Suite("Export options, formats")
struct ExportFormatOptionTests {
    @Test("A named resolution and HDR reshape the canvas and the job; ProRes keeps its codec in HDR")
    func resolutionAndHDR() {
        var options = ExportOptions()
        options.target = .custom
        options.resolution = .p4k
        options.hdr = .pq
        let project = Project()
        let prepared = options.prepared(project)
        #expect(prepared.settings.canvas == CanvasSize(width: 3840, height: 2160))
        #expect(prepared.settings.colorSpace == .rec2020PQ)
        guard case .encode(let hevc) = options.job(renderSize: CGSize(width: 3840, height: 2160)) else {
            Issue.record("no encode")
            return
        }
        #expect(hevc.video?.hdr == .pq && hevc.video?.tenBit == true && hevc.video?.codec == .hevc)
        options.codec = .proRes422
        guard case .encode(let prores) = options.job(renderSize: CGSize(width: 3840, height: 2160)) else {
            Issue.record("no encode")
            return
        }
        #expect(prores.video?.codec == .proRes422 && prores.video?.hdr == .pq && prores.fileType == .mov)
        options.codec = .h264
        #expect(options.prepared(project).settings.colorSpace == .rec709)
    }

    @Test("The agent's render plan knows resolutions, h265 and ProRes HDR, and refuses clashes")
    func plan() throws {
        func plan(_ json: String) throws -> VideoRender.Plan {
            var p = Project()
            return try VideoRender.plan(try AgentArgs.parse(Data(json.utf8), context: "render"), project: &p)
        }
        var p = Project()
        let a = try VideoRender.plan(try AgentArgs.parse(Data(#"{"codec":"h265","resolution":"2k"}"#.utf8)), project: &p)
        #expect(a.codec == .hevc && p.settings.canvas == CanvasSize(width: 2560, height: 1440))
        let hdr = try plan(#"{"codec":"prores_4444","dynamic_range":"hdr_hlg"}"#)
        guard case .encode(let s) = hdr.job(renderSize: CGSize(width: 1920, height: 1080)) else {
            Issue.record("no encode")
            return
        }
        #expect(s.video?.codec == .proRes4444 && s.video?.hdr == .hlg && s.fileType == .mov)
        #expect(throws: FolioError.self) { _ = try plan(#"{"codec":"h264","dynamic_range":"hdr_pq"}"#) }
        #expect(throws: FolioError.self) { _ = try plan(#"{"preset":"youtube_4k","resolution":"4k"}"#) }
        #expect(throws: FolioError.self) { _ = try plan(#"{"resolution":"4k","height":720}"#) }
        #expect(throws: FolioError.self) { _ = try plan(#"{"resolution":"8k"}"#) }
    }
}
