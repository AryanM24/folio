import AVFoundation
import CryptoKit
import Foundation
import Synchronization
import VideoToolbox

/// Matroska and WebM. A pure-Swift demuxer (Matroska/) hands every frame to AVAssetWriter untouched, so a
/// remux to MOV or MP4 is lossless and verified by hashing the samples. Every other target goes through a
/// temporary MOV that VideoConverter then finishes (transcode, audio extract, GIF).
nonisolated enum MatroskaConverter: FamilyConverter {
    static let family: Format.Family = .video

    static func targets(from source: Format) -> [Target] {
        let remux = VideoConverter.containers.map {
            Target(
                to: $0, fidelity: .lossless, losslessAvailable: true, drops: ["subtitles"],
                notes: "Copies the frames as they are when the container holds the codecs; otherwise re-encodes to HEVC.")
        }
        return remux + [
            Target(
                to: .m4a, fidelity: .lossless, losslessAvailable: true, drops: ["video"],
                notes: "Copies AAC sound as is; other codecs are encoded to AAC."),
            Target(to: .wav, fidelity: .lossless, losslessAvailable: true, drops: ["video"], notes: "Decoded PCM: lossless from here."),
            Target(
                to: .gif, fidelity: .lossy, losslessAvailable: false, drops: ["audio", "anything after 10 s"],
                notes: "480 px at 15 fps (small: 320 px at 10 fps)."),
        ]
    }

    /// A straight copy into the target container: lossless, or balanced without a size budget or a downscale.
    static func copies(_ job: Job, longestSide: Int?) -> Bool {
        let downscale = job.maxDimension.map { limit in (longestSide ?? 0) > limit } ?? false
        // m4a too: copying the AAC packets beats exporting a temporary MOV, which on macOS 26 gains priming packets.
        return (VideoConverter.containers.contains(job.target) || job.target == .m4a)
            && (job.quality == .lossless || (job.quality == .balanced && job.maxBytes == nil && !downscale))
    }

    static func resource(for job: Job) -> Resource {
        copies(job, longestSide: .max) ? .io : VideoConverter.resource(for: inner(job, input: job.input, progress: job.progress))
    }

    /// The same job, read from the temporary MOV.
    static func inner(_ job: Job, input: URL, progress: @escaping @Sendable (Double) -> Void) -> Job {
        Job(
            input: input, source: .mov, target: job.target, quality: job.quality, maxBytes: job.maxBytes, maxDimension: job.maxDimension,
            stripMetadata: job.stripMetadata, verify: job.verify, output: job.output, progress: progress)
    }

    static func convert(_ job: Job) async throws -> Outcome {
        let summary = try await offPool { try Summary(url: job.input) }
        let side = summary.tracks.first { $0.kind == .video }.map { max($0.width, $0.height) }
        if job.quality == .lossless, job.maxBytes != nil || (job.maxDimension ?? .max) < (side ?? 0) {
            throw ConvertError(
                .losslessUnavailable, "Resizing or fitting a size budget means re-encoding, which isn't lossless.",
                hint: "Use quality balanced, or drop max_dimension and max_bytes.")
        }
        if copies(job, longestSide: side) {
            do {
                return try await remux(job)
            } catch let error as ConvertError where error.code == .losslessUnavailable && job.quality != .lossless {
                try? FileManager.default.removeItem(at: job.output)  // the fallback below writes the same path
            }
        }
        return try await viaMOV(job)
    }

    static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        try await offPool { try Summary(url: url).json }
    }

    /// Copies the frames straight into the target container, then hashes them back out of it.
    static func remux(_ job: Job) async throws -> Outcome {
        let sound = job.target == .m4a
        try VideoConverter.preflight(job, bytes: Engine.fileSize(job.input))
        let cancel = Cancel()
        let copied = try await withTaskCancellationHandler {
            try await offPool {
                let copied = try Remux.run(
                    job.input, to: job.output, type: VideoConverter.fileType(job.target), keep: sound ? [.audio] : [.video, .audio],
                    strict: true,
                    cancel: cancel, progress: { job.progress($0 * 0.9) })
                return (copied, try Remux.digests(job.output))
            }
        } onCancel: {
            cancel.set()
        }
        let verification = Remux.compare(copied.0.digests, copied.1)
        let details =
            try await sound ? AudioConverter.inspect(job.output, format: .m4a) : VideoConverter.inspect(job.output, format: job.target)
        return Outcome(
            fidelity: .lossless, method: sound ? "extract" : "remux", details: details,
            dropped: (sound ? ["video"] : []) + copied.0.dropped, warnings: copied.0.warnings, verification: verification)
    }

    /// Demux into a temporary MOV (it holds every codec AVFoundation knows), then let VideoConverter finish.
    static func viaMOV(_ job: Job) async throws -> Outcome {
        let temp = job.output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: temp) }
        try VideoConverter.preflight(job, bytes: Engine.fileSize(job.input))
        let keep: Set<AVMediaType> =
            switch job.target {
            case .m4a, .wav: [.audio]
            case .gif: [.video]
            default: [.video, .audio]
            }
        let cancel = Cancel()
        let copied = try await withTaskCancellationHandler {
            try await offPool {
                try Remux.run(
                    job.input, to: temp, type: .mov, keep: keep, strict: false, cancel: cancel, progress: { job.progress($0 * 0.3) })
            }
        } onCancel: {
            cancel.set()
        }
        try Task.checkCancellation()
        _ = registerDecoders
        var outcome = try await VideoConverter.convert(inner(job, input: temp, progress: { job.progress(0.3 + $0 * 0.7) }))
        outcome.dropped += copied.dropped.filter { !outcome.dropped.contains($0) }
        outcome.warnings += copied.warnings
        return outcome
    }

    /// VP9 decodes only after this one call (research section 1.2); AV1 and the rest are built in.
    static let registerDecoders: Void = VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)

    final class Cancel: Sendable {
        private let flag = Atomic<Bool>(false)
        func set() { flag.store(true, ordering: .relaxed) }
        var isSet: Bool { flag.load(ordering: .relaxed) }
    }

    /// The headers, read once: what inspect reports and convert plans with.
    struct Summary {
        var docType: String
        var tracks: [MatroskaTrack]
        var duration: Double?

        init(url: URL) throws {
            let demuxer = try MatroskaDemuxer(url: url)
            docType = demuxer.docType
            tracks = demuxer.tracks
            duration = demuxer.duration
        }

        var json: [String: JSONValue] {
            var meta: [String: JSONValue] = ["container": .string(docType)]
            if let duration, duration.isFinite { meta["duration_s"] = .double((duration * 1000).rounded() / 1000) }
            meta["tracks"] = .array(tracks.map(Self.describe))
            let video = tracks.first { $0.kind == .video }
            let audio = tracks.first { $0.kind == .audio }
            if let video {
                meta["width"] = .int(Int64(video.displayWidth > 0 ? video.displayWidth : video.width))
                meta["height"] = .int(Int64(video.displayHeight > 0 ? video.displayHeight : video.height))
                meta["video_codec"] = .string(CodecConfig.name(video.codecID))
            }
            if let audio { meta["audio_codec"] = .string(CodecConfig.name(audio.codecID)) }
            meta["has_audio"] = .bool(audio != nil)
            // Lossless to MP4 when AVAssetWriter takes every audio and video track as it is.
            let media = tracks.filter { $0.kind == .video || $0.kind == .audio }
            let probe = try? AVAssetWriter(
                outputURL: FileManager.default.temporaryDirectory.appending(path: "folio-probe-\(UUID().uuidString).mp4"), fileType: .mp4)
            let blocked = media.filter { track in
                guard let format = CodecConfig.description(track), let probe else { return true }
                return !probe.canAdd(
                    AVAssetWriterInput(mediaType: track.kind == .video ? .video : .audio, outputSettings: nil, sourceFormatHint: format))
            }
            meta["mp4_remux_lossless"] = .bool(!media.isEmpty && blocked.isEmpty)
            let dropped =
                tracks.filter { $0.kind == .subtitle }.map { "subtitles (\(CodecConfig.name($0.codecID)))" }
                + blocked.map { "\(CodecConfig.name($0.codecID)) \($0.kind.rawValue)" }
            meta["dropped_on_mp4_remux"] = .array(dropped.map(JSONValue.string))
            return meta
        }

        static func describe(_ t: MatroskaTrack) -> JSONValue {
            var o: [String: JSONValue] = [
                "number": .int(Int64(clamping: t.number)), "type": .string(t.kind.rawValue), "codec": .string(CodecConfig.name(t.codecID)),
                "codec_id": .string(t.codecID),
            ]
            if let language = t.language { o["language"] = .string(language) }
            if let name = t.name { o["name"] = .string(name) }
            if t.kind == .video {
                o["width"] = .int(Int64(t.width))
                o["height"] = .int(Int64(t.height))
            }
            if t.kind == .audio {
                o["sample_rate"] = .double(t.sampleRate)
                o["channels"] = .int(Int64(t.channels))
            }
            return .object(o)
        }
    }
}

/// The AVAssetWriter side: Matroska frames become CMSampleBuffers on passthrough inputs.
/// Everything here blocks, so it runs on a GCD thread through offPool.
nonisolated enum Remux {
    struct Copied {
        var digests: [MediaVerify.TrackDigest]
        var dropped: [String]
        var warnings: [String]
    }

    /// Bytes of frames held in memory, waiting for the writer, before Folio stops reading ahead.
    static let readAhead = 256 << 20

    /// Strict: every audio and video track must go in as it is, or this throws LOSSLESS_UNAVAILABLE.
    /// Otherwise tracks that can't be copied are left out and reported.
    static func run(
        _ input: URL, to url: URL, type: AVFileType, keep: Set<AVMediaType>, strict: Bool, cancel: MatroskaConverter.Cancel,
        progress: (Double) -> Void
    ) throws -> Copied {
        let demuxer = try MatroskaDemuxer(url: input)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: type) } catch {
            throw ConvertError(.internal, "Couldn't start writing: \(error.localizedDescription)")
        }
        let container = type == .mov ? "MOV" : type == .mp4 ? "MP4" : "M4V"
        var lanes: [UInt64: Lane] = [:]
        var order: [Lane] = []
        var dropped: [String] = []
        var warnings: [String] = []
        for track in demuxer.tracks {
            if track.kind == .subtitle, !dropped.contains("subtitles") { dropped.append("subtitles") }
            guard track.kind == .video || track.kind == .audio else { continue }
            let media: AVMediaType = track.kind == .video ? .video : .audio
            guard keep.contains(media) else { continue }
            let what = "\(CodecConfig.name(track.codecID)) \(track.kind == .video ? "video" : "sound")"
            let format = CodecConfig.description(track)
            let input = format.map { AVAssetWriterInput(mediaType: media, outputSettings: nil, sourceFormatHint: $0) }
            guard let format, let input, writer.canAdd(input) else {
                if strict {
                    throw format == nil
                        ? ConvertError(
                            .losslessUnavailable, "Folio can't copy \(what) yet.",
                            hint: "Use quality balanced to convert the rest without it.")
                        : ConvertError(
                            .losslessUnavailable, "\(container) can't hold this file's \(what) as it is.",
                            hint: "Try mov, which holds almost anything, or quality balanced.")
                }
                dropped.append(what)
                warnings.append("Left out the \(what): Folio can't copy it into \(container) yet.")
                continue
            }
            input.expectsMediaDataInRealTime = false
            // Video tracks default to a 1/600 s timescale, which moves Matroska's 1 ms times by up to 1.7 ms.
            // Use the file's own tick instead (1000 for the usual 1 ms TimestampScale).
            if media == .video, demuxer.scale > 0, 1_000_000_000 % demuxer.scale == 0,
                let ticks = Int32(exactly: 1_000_000_000 / demuxer.scale)
            {
                input.mediaTimeScale = ticks
            }
            writer.add(input)
            let lane = Lane(track: track, input: input, format: format, media: media, exact: strict || !keep.contains(.video))
            lanes[track.number] = lane
            order.append(lane)
        }
        guard !order.isEmpty else {
            throw ConvertError(
                .unsupportedInput,
                keep == [.audio] ? "This video has no sound Folio can read." : "This file has no video or sound Folio can read.")
        }
        let video = Set(order.filter { $0.media == .video }.map(\.track.number))
        let scan = video.isEmpty ? 0 : 0.2
        if !video.isEmpty {
            let delays = try decodeDelays(input, tracks: video, cancel: cancel, progress: { progress($0 * scan) })
            for number in video { lanes[number]?.delays = delays[number] ?? [] }
        }
        guard writer.startWriting() else {
            throw ConvertError(.internal, "Couldn't start writing: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        do {
            try pump(demuxer, writer, lanes, order, warnings: &warnings, cancel: cancel, progress: { progress(scan + $0 * (1 - scan)) })
        } catch {
            let reason = writer.error?.localizedDescription
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            if let reason, (error as? ConvertError)?.code == .internal {
                throw ConvertError(.internal, "Couldn't write the file: \(reason)")
            }
            throw error
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw ConvertError(.internal, "Couldn't finish the file: \(writer.error?.localizedDescription ?? "unknown error")")
        }
        return Copied(digests: order.map(\.digest), dropped: dropped, warnings: warnings)
    }

    /// Matroska stores presentation times only. Frames arrive in decode order, so the n-th smallest presentation time
    /// is the n-th decode time, moved back by the deepest reordering anywhere in the track. That takes one read of the
    /// whole file before copying, so a stream that starts plain and reorders deeper later still decodes before it shows.
    /// Per video track and non-empty frame in file order: decode time minus presentation time (zero or less).
    ///
    /// The times come from the file, so their count is bounded: empty laces aren't recorded (`emit` skips them too),
    /// and more than one frame per 16 bytes of file (all tracks together, at most 64 of them) is refused rather than
    /// allocated. Reordering of more than 2 s (beyond Int32 nanoseconds) isn't a real stream either.
    static func decodeDelays(
        _ input: URL, tracks: Set<UInt64>, cancel: MatroskaConverter.Cancel, progress: (Double) -> Void
    ) throws -> [UInt64: [Int32]] {
        let demuxer = try MatroskaDemuxer(url: input)
        guard tracks.count <= 64 else { throw ConvertError(.tooLarge, "This Matroska file has more than 64 video tracks.") }
        let limit = max(1024, Int(clamping: demuxer.reader.length / 16))
        var shown: [UInt64: [Int64]] = [:]
        var recorded = 0  // across every track, so many tracks can't multiply the limit
        while let frame = try demuxer.next() {
            if cancel.isSet { throw CancellationError() }
            guard tracks.contains(frame.track), !frame.data.isEmpty else { continue }
            recorded += 1
            guard recorded <= limit else {
                throw ConvertError(.tooLarge, "This Matroska file holds more video frames than its size allows.")
            }
            shown[frame.track, default: []].append(frame.time)
            progress(demuxer.progress)
        }
        return try shown.mapValues { times in
            var decode = times.sorted()
            var lead: Int64 = 0
            for i in decode.indices {
                decode[i] = decode[i] &- times[i]
                lead = max(lead, decode[i])
            }
            return try decode.map {
                guard let delay = Int32(exactly: $0 &- lead) else { throw EBML.corrupt("has frames reordered too far apart") }
                return delay
            }
        }
    }

    /// Reads ahead of the writer while it's busy, and feeds each input whenever it's ready, so one demuxer
    /// stream serves every track without the interleaving writer waiting on a track Folio hasn't reached.
    private static func pump(
        _ demuxer: MatroskaDemuxer, _ writer: AVAssetWriter, _ lanes: [UInt64: Lane], _ order: [Lane], warnings: inout [String],
        cancel: MatroskaConverter.Cancel, progress: (Double) -> Void
    ) throws {
        var started = false
        var finished = false
        var shift: Int64 = 0
        var idle = 0
        while true {
            if cancel.isSet { throw CancellationError() }
            var moved = false
            for lane in order {
                if try lane.drain() { moved = true }
                // The writer interleaves by time, so it waits on any input that isn't finished.
                if finished || idle > 2000, lane.isEmpty, !lane.closed { lane.close() }
            }
            if writer.status == .failed { throw ConvertError(.internal, "The writer stopped.") }
            if !finished, order.reduce(0, { $0 + $1.queuedBytes }) < readAhead {
                guard let frame = try demuxer.next() else {
                    finished = true
                    for lane in order { try lane.flush() }
                    continue
                }
                guard let lane = lanes[frame.track] else { continue }
                if !started {
                    shift = max(0, 0 &- frame.time)  // nothing may start before zero
                    writer.startSession(atSourceTime: .zero)
                    started = true
                }
                if lane.closed {
                    if lane.late == 0 {
                        warnings.append(
                            "Left out the end of the \(CodecConfig.name(lane.track.codecID)) track: it's stored far from the rest.")
                    }
                    lane.late += 1
                } else {
                    try lane.push(frame, shift: shift)
                }
                progress(demuxer.progress)
                continue
            }
            if finished, order.allSatisfy(\.isEmpty) { break }
            if moved {
                idle = 0
            } else {
                idle += 1
                guard idle < 60_000 else { throw ConvertError(.unsupportedInput, "This file's tracks are stored too far apart to copy.") }
                usleep(1000)
            }
        }
        guard started, order.contains(where: { $0.count > 0 }) else { throw EBML.corrupt("has no frames") }
        for lane in order where !lane.closed { lane.close() }
    }

    /// One track on its way into the writer.
    final class Lane {
        let track: MatroskaTrack
        let input: AVAssetWriterInput
        let format: CMFormatDescription
        let media: AVMediaType
        /// Per video frame in file order, decode time minus presentation time (from `decodeDelays`).
        var delays: [Int32] = []
        let rate: Int32
        /// Samples per packet when the codec fixes it (AAC 1024, AC-3 1536, MP3 1152).
        let fixed: Int64?
        let opus: Bool
        private(set) var closed = false
        private(set) var queuedBytes = 0
        var late = 0
        private var pending: [MatroskaFrame] = []
        private var emitted = 0
        private var ready: [CMSampleBuffer] = []
        private var head = 0
        private var hasher = SHA256()
        private(set) var count = 0
        private var next: Int64?
        private var last: Int64 = 1
        /// Opus CodecDelay (pre-skip) in samples: block times include it, so audio starts that much earlier,
        /// and the first samples are marked to be trimmed after decoding. AudioToolbox doesn't apply
        /// OpusHead's pre-skip itself (probed on macOS 27: every decoded sample came out).
        private let delay: Int64
        private var trim: Int64

        init(track: MatroskaTrack, input: AVAssetWriterInput, format: CMFormatDescription, media: AVMediaType, exact: Bool) {
            self.track = track
            self.input = input
            self.format = format
            self.media = media
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            rate = Int32(asbd?.mSampleRate ?? 0)  // CodecConfig.audio keeps it within 1 kHz to 768 kHz
            let sizes: [AudioFormatID: Int64] = [
                kAudioFormatMPEG4AAC: 1024, kAudioFormatAC3: 1536, kAudioFormatEnhancedAC3: 1536, kAudioFormatMPEGLayer3: 1152,
            ]
            fixed = asbd.flatMap { sizes[$0.mFormatID] }
            opus = asbd?.mFormatID == kAudioFormatOpus
            delay = opus ? Self.samples(Int64(clamping: track.codecDelay), rate) : 0
            // AAC starts with encoder priming, which Matroska rarely records. Unmarked, the macOS 26 writer
            // stores ~2112 samples of priming packets of its own in front, so the copy isn't exact.
            // Only for exact copies and sound-only output: re-encodes check durations, and marking priming trims ~44 ms.
            let aac = exact && asbd?.mFormatID == kAudioFormatMPEG4AAC
            trim = aac ? (track.codecDelay > 0 ? Self.samples(Int64(clamping: track.codecDelay), rate) : 2112) : delay
        }

        var isEmpty: Bool { pending.isEmpty && head == ready.count }
        var digest: MediaVerify.TrackDigest { MediaVerify.TrackDigest(type: media, samples: count, sha: hasher.finalize()) }

        func close() {
            input.markAsFinished()
            closed = true
        }

        func push(_ frame: MatroskaFrame, shift: Int64) throws {
            let time = frame.time &+ shift
            pending.append(
                MatroskaFrame(
                    track: frame.track, time: time, duration: frame.duration, keyframe: frame.keyframe, data: frame.data,
                    discard: frame.discard))
            queuedBytes += frame.data.count
            // One frame held back: audio times its packets from the next one's start.
            if pending.count > 1 { try emit() }
        }

        func flush() throws {
            while !pending.isEmpty { try emit() }
        }

        private func emit() throws {
            let frame = pending.removeFirst()
            guard !frame.data.isEmpty else { return }  // an empty lace: nothing to show
            let index = emitted
            emitted += 1
            let delay = index < delays.count ? Int64(delays[index]) : 0
            let timing = media == .video ? videoTiming(frame, dts: frame.time &+ delay) : audioTiming(frame)
            let buffer = try sampleBuffer(frame, timing)
            if trim > 0 {
                let cut = min(trim, timing.duration.value)
                trim -= cut
                CMSetAttachment(
                    buffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart,
                    value: CMTimeCopyAsDictionary(CMTime(value: cut, timescale: rate), allocator: nil),
                    attachmentMode: kCMAttachmentMode_ShouldPropagate)
            }
            if media == .audio, frame.discard > 0 {
                // DiscardPadding: the encoder's padding after the last real sample (Opus end trimming).
                let cut = min(Self.samples(frame.discard, rate), timing.duration.value)
                CMSetAttachment(
                    buffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd,
                    value: CMTimeCopyAsDictionary(CMTime(value: cut, timescale: rate), allocator: nil),
                    attachmentMode: kCMAttachmentMode_ShouldPropagate)
            }
            ready.append(buffer)
            hasher.update(data: frame.data)
            count += 1
        }

        private func videoTiming(_ frame: MatroskaFrame, dts: Int64) -> CMSampleTimingInfo {
            let ns = { (value: Int64) in CMTime(value: value, timescale: 1_000_000_000) }
            let duration = frame.duration ?? track.defaultDuration.map { Int64(clamping: $0) }
            return CMSampleTimingInfo(
                duration: duration.map(ns) ?? .invalid, presentationTimeStamp: ns(frame.time), decodeTimeStamp: ns(dts))
        }

        /// Audio times count samples. Matroska rounds to the millisecond, so packets of a known size are laid
        /// end to end, and only a real gap (over 5 ms) moves the clock to the stored time.
        private func audioTiming(_ frame: MatroskaFrame) -> CMSampleTimingInfo {
            let at = Self.samples(frame.time, rate) &- delay
            let size = fixed ?? (opus ? CodecConfig.opusSamples(frame.data).map(Int64.init) : nil)
            let start = next.flatMap { ($0 &- at).magnitude <= UInt64(rate / 200) ? $0 : nil } ?? at
            var length =
                size ?? frame.duration.map { Self.samples($0, rate) } ?? pending.first.map { Self.samples($0.time, rate) &- start } ?? last
            if length <= 0 { length = last }
            next = start &+ length
            last = length
            return CMSampleTimingInfo(
                duration: CMTime(value: length, timescale: rate), presentationTimeStamp: CMTime(value: start, timescale: rate),
                decodeTimeStamp: .invalid)
        }

        static func samples(_ nanoseconds: Int64, _ rate: Int32) -> Int64 {
            let (value, overflow) = nanoseconds.multipliedReportingOverflow(by: Int64(rate))
            return overflow ? 0 : value / 1_000_000_000
        }

        private func sampleBuffer(_ frame: MatroskaFrame, _ timing: CMSampleTimingInfo) throws -> CMSampleBuffer {
            let data = frame.data
            guard !data.isEmpty else { throw EBML.corrupt("has an empty frame") }
            var block: CMBlockBuffer?
            let made = CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard made == noErr, let block else { throw ConvertError(.internal, "Couldn't allocate a frame.") }
            let copied = data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
                return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
            }
            var timing = timing
            var size = data.count
            var buffer: CMSampleBuffer?
            let wrapped = CMSampleBufferCreateReady(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer)
            guard copied == noErr, wrapped == noErr, let buffer else { throw ConvertError(.internal, "Couldn't wrap a frame for writing.") }
            if media == .video, !frame.keyframe, let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
                CFArrayGetCount(attachments) > 0
            {
                let sample = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                CFDictionarySetValue(
                    sample, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            return buffer
        }

        /// Hands the writer what it will take now; true when anything went in.
        func drain() throws -> Bool {
            var moved = false
            while head < ready.count, input.isReadyForMoreMediaData {
                let buffer = ready[head]
                guard input.append(buffer) else { throw ConvertError(.internal, "The writer refused a frame.") }
                queuedBytes -= CMSampleBufferGetTotalSampleSize(buffer)
                head += 1
                moved = true
            }
            if head > 256, head * 2 > ready.count {
                ready.removeFirst(head)
                head = 0
            }
            return moved
        }
    }

    /// MediaVerify.digests, but on this GCD thread: per track, the sample count and SHA-256 of every compressed sample.
    static func digests(_ url: URL) throws -> [MediaVerify.TrackDigest] {
        let asset = AVURLAsset(url: url)
        let tracks = try wait { try await asset.load(.tracks) }
        let media = tracks.filter { $0.mediaType == .video || $0.mediaType == .audio }
        if let stored = try MediaVerify.storedDigests(url, media) { return stored }
        var result: [MediaVerify.TrackDigest] = []
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw ConvertError(.internal, "Couldn't read \(url.lastPathComponent) back.") }
            var hasher = SHA256()
            var count = 0
            while let buffer = output.copyNextSampleBuffer() {
                count += CMSampleBufferGetNumSamples(buffer)
                if let data = buffer.dataBuffer { hasher.update(data: try data.dataBytes()) }
            }
            guard reader.status != .failed else { throw ConvertError(.internal, "Couldn't read \(url.lastPathComponent) back.") }
            result.append(MediaVerify.TrackDigest(type: track.mediaType, samples: count, sha: hasher.finalize()))
        }
        return result
    }

    static func compare(_ expected: [MediaVerify.TrackDigest], _ actual: [MediaVerify.TrackDigest]) -> Verification {
        let passed = !expected.isEmpty && expected == actual
        var checks = [
            "opens", expected.count == actual.count ? "track count" : "track count differs (\(expected.count) vs \(actual.count))",
        ]
        if expected.map(\.samples) == actual.map(\.samples) {
            checks.append("sample count")
        } else {
            let pairs = zip(expected, actual).map { "\($0.type == .video ? "video" : "sound") \($0.samples) vs \($1.samples)" }
            checks.append("sample count differs (\(pairs.joined(separator: ", ")))")
        }
        checks.append(passed ? "compressed samples identical (SHA-256)" : "compressed samples differ")
        let samples = expected.reduce(0) { $0 + $1.samples }
        return Verification(passed: passed, checks: checks, metrics: ["samples": Double(samples), "tracks": Double(expected.count)])
    }

    /// Blocks this GCD thread on an async AVFoundation load (the load itself doesn't hold a pool thread).
    static func wait<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {

        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}

/// Carries an async result back to the GCD thread waiting on it.
nonisolated final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, any Error>?
}
