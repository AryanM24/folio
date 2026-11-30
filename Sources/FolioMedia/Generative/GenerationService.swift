import FolioKit
public import Foundation

public nonisolated struct GenerationResult: Sendable, Equatable {
    public var files: [URL]
    /// Set by voice cloning.
    public var voiceID: String?
    public var model: String
    public var jobID: String?
}

/// Runs one generation end to end: checks the opt-in and the inputs, submits, polls (cancellably,
/// with progress), downloads into a folder without overwriting anything, and returns the files.
public nonisolated struct GenerationService: Sendable {
    public var settings: GenerativeSettings
    public var session: URLSession
    public var pollInterval: Duration
    public var timeout: Duration

    public init(
        settings: GenerativeSettings = .shared, session: URLSession = GenerationService.defaultSession,
        pollInterval: Duration = .seconds(3),
        timeout: Duration = .seconds(1800)
    ) {
        self.settings = settings
        self.session = session
        self.pollInterval = pollInterval
        self.timeout = timeout
    }

    /// No cookies, no cache, no credentials stored.
    public static var defaultSession: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }

    public static func adapter(_ id: GenerationProviderID) -> any GenerationProvider {
        switch id {
        case .fal: FalProvider()
        case .replicate: ReplicateProvider()
        case .elevenlabs: ElevenLabsProvider()
        }
    }

    public typealias Progress = @Sendable (Double, String) -> Void

    /// The account's ElevenLabs voices.
    public func voices() async throws -> [[String: String]] {
        let key = try settings.authorize(.elevenlabs)
        return try await ElevenLabsProvider.voices(key: key, http: HTTP(session: session, provider: .elevenlabs))
    }

    public func run(
        _ request: GenerationRequest, into folder: URL, name: String, progress: Progress? = nil
    ) async throws -> GenerationResult {
        let provider = request.model.provider
        let key = try settings.authorize(provider)  // before anything else: with Generative AI off, nothing is built or sent
        try request.validate()
        let adapter = Self.adapter(provider)
        let http = HTTP(session: session, provider: provider)
        progress?(0.02, "Sending to \(provider.title)")
        let started = try await adapter.start(request, key: key, http: http)
        var outputs: [GenerationOutput]
        var jobID: String?
        switch started {
        case .finished(let o): outputs = o
        case .queued(let job):
            jobID = job.id
            outputs = try await wait(job, adapter: adapter, key: key, http: http, progress: progress)
        }
        if let voice = outputs.compactMap({ if case .voice(let v) = $0 { v } else { nil } }).first {
            return GenerationResult(files: [], voiceID: voice, model: request.model.id, jobID: jobID)
        }
        progress?(0.9, "Downloading")
        let files = try await Downloader(session: session, provider: provider, key: key).save(
            outputs, kind: request.model.task.output, into: folder, name: name)
        progress?(1, "Done")
        return GenerationResult(files: files, voiceID: nil, model: request.model.id, jobID: jobID)
    }

    private func wait(
        _ job: RemoteJob, adapter: any GenerationProvider, key: String, http: HTTP, progress: Progress?
    ) async throws -> [GenerationOutput] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var polls = 0
        do {
            while true {
                try Task.checkCancellation()
                switch try await adapter.poll(job, key: key, http: http) {
                case .done(let outputs): return outputs
                case .failed(let message): throw FolioError(message)
                case .running(let fraction, let word):
                    polls += 1
                    // Providers rarely say how far along they are: creep towards 85% instead.
                    progress?(0.05 + (fraction ?? (1 - 1 / (1 + Double(polls) / 8))) * 0.8, word)
                }
                guard clock.now < deadline else {
                    await adapter.cancel(job, key: key, http: http)
                    throw FolioError(
                        "\(adapter.id.title) took longer than \(Int(timeout.components.seconds / 60)) minutes; the job was cancelled.")
                }
                try await Task.sleep(for: pollInterval)
            }
        } catch is CancellationError {
            // The task is cancelled, but the provider should still hear about it.
            await Task.detached { await adapter.cancel(job, key: key, http: http) }.value
            throw CancellationError()
        }
    }
}

/// Saves outputs as new files after checking what they are.
nonisolated struct Downloader: Sendable {
    let session: URLSession
    let provider: GenerationProviderID
    let key: String

    static let extensions: [String: Set<String>] = [
        "image": ["png", "jpg", "jpeg", "webp", "heic"],
        "video": ["mp4", "mov", "m4v", "webm"],
        "audio": ["mp3", "wav", "m4a", "aac", "flac", "aiff", "ogg", "opus"],
    ]
    static let maxBytes: [String: Int] = ["image": 100_000_000, "video": 2_000_000_000, "audio": 300_000_000]
    static let types = [
        "image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/heic": "heic", "video/mp4": "mp4",
        "video/quicktime": "mov", "video/webm": "webm", "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/wav": "wav", "audio/x-wav": "wav",
        "audio/wave": "wav", "audio/mp4": "m4a", "audio/aac": "aac", "audio/flac": "flac", "audio/ogg": "ogg",
    ]

    /// `kind` is image, video, audio or video_or_audio (dubbing).
    func save(_ outputs: [GenerationOutput], kind: String, into folder: URL, name: String) async throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved: [URL] = []
        for output in outputs {
            do {
                switch output {
                case .data(let data, let ext):
                    let k = try Self.kind(ext: ext, type: nil, wanted: kind)
                    guard data.count <= Self.maxBytes[k]! else { throw FolioError("The result is larger than Folio accepts.") }
                    let temp = FileManager.default.temporaryDirectory.appending(path: "folio-gen-\(UUID().uuidString)")
                    try data.write(to: temp)
                    saved.append(try Self.place(temp, name: name, ext: ext, in: folder))
                case .remote(let url, let authenticated):
                    saved.append(try await download(url, authenticated: authenticated, kind: kind, into: folder, name: name))
                case .voice: continue
                }
            } catch {
                for file in saved { try? FileManager.default.removeItem(at: file) }
                throw error
            }
        }
        return saved
    }

    private func download(_ url: URL, authenticated: Bool, kind: String, into folder: URL, name: String) async throws -> URL {
        guard provider.isDownloadHost(url) else {
            throw FolioError(
                "Folio only downloads results from \(provider.title)'s own servers; \(url.host() ?? "that address") isn't one.")
        }
        let host = url.host() ?? ""
        var request = URLRequest(url: url)
        if authenticated {
            guard provider.isTrusted(url) else { throw FolioError("Refusing to send a key to \(host).") }
            request.setValue(key, forHTTPHeaderField: provider == .elevenlabs ? "xi-api-key" : "Authorization")
        }
        let provider = self.provider
        // Streamed (not session.download) so the headers can refuse an oversized result before its body is fetched.
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard { provider.isDownloadHost($0) })
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw FolioError("The result couldn't be downloaded (status \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").split(separator: ";").first.map { String($0).lowercased() }
        let ext = Self.types[type ?? ""] ?? url.pathExtension.lowercased()
        let k = try Self.kind(ext: ext, type: type, wanted: kind)
        let cap = Self.maxBytes[k]!
        guard http.expectedContentLength <= Int64(cap) else { throw FolioError("The result is larger than Folio accepts.") }
        let temp = FileManager.default.temporaryDirectory.appending(path: "folio-download-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path(percentEncoded: false), contents: nil) else {
            throw FolioError("Folio couldn't save the result.")
        }
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }
        var chunk = Data()
        var total = 0
        for try await byte in bytes {
            total += 1
            // A server can omit or understate the length, so the cap holds for what actually arrives.
            guard total <= cap else { throw FolioError("The result is larger than Folio accepts.") }
            chunk.append(byte)
            if chunk.count >= 1 << 20 {
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        try handle.write(contentsOf: chunk)
        try handle.close()
        guard total > 0 else { throw FolioError("The result was empty or larger than Folio accepts.") }
        return try Self.place(temp, name: name, ext: ext, in: folder)
    }

    /// Which kind of media `ext` is, and that it's what was asked for.
    static func kind(ext: String, type: String?, wanted: String) throws -> String {
        guard let found = extensions.first(where: { $0.value.contains(ext) })?.key else {
            throw FolioError("The result was a “\(type ?? ext)” file, which Folio doesn't take.")
        }
        guard wanted == found || (wanted == "video_or_audio" && found != "image") else {
            throw FolioError("Expected \(wanted) but the provider returned \(found).")
        }
        return found
    }

    /// The first unused `name.ext`, `name 2.ext`… in `folder`.
    static func freeURL(name: String, ext: String, in folder: URL, after n: Int = 1) -> URL {
        let base = String(name.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }.prefix(60)).trimmingCharacters(in: .whitespaces)
        var n = n
        while true {
            let target = folder.appending(path: "\(base.isEmpty ? "Generated" : base)\(n == 1 ? "" : " \(n)").\(ext)")
            if !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) { return target }
            n += 1
        }
    }

    /// Moves `file` to a new name in `folder`; never replaces an existing file.
    static func place(_ file: URL, name: String, ext: String, in folder: URL) throws -> URL {
        var n = 1
        while n < 10_000 {
            let target = freeURL(name: name, ext: ext, in: folder, after: n)
            do {
                try FileManager.default.moveItem(at: file, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                n += 1  // taken since we looked
            }
        }
        throw FolioError("Couldn't find a free file name in \(folder.lastPathComponent).")
    }
}
