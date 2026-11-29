import AppKit
import Synchronization
import Testing

@testable import FolioMedia

// Cloud generation, with no network: a URLProtocol answers every request. Covers the opt-in
// gate, the Keychain wrapper, each provider's request building, polling and download, the
// allow-lists, cancelling, and the on-device reframe maths and op.

/// Answers requests from a closure and records them.
nonisolated final class MockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?
    static let seen = Mutex<[URLRequest]>([])

    static func reset(_ h: @escaping @Sendable (URLRequest) -> (Int, [String: String], Data)) {
        seen.withLock { $0 = [] }
        handler = h
    }

    static var requests: [URLRequest] { seen.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            request.httpBody = data
        }
        Self.seen.withLock { $0.append(request) }
        let (status, headers, body) = Self.handler?(request) ?? (500, [:], Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
nonisolated struct GenerativeTests {
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    /// A service with its own defaults, Keychain service and mock session.
    func service(enabled: Bool = true, keys: [GenerationProviderID] = [.fal, .replicate, .elevenlabs]) -> (GenerationService, APIKeyStore) {
        let defaults = UserDefaults(suiteName: "folio.tests.generative.\(UUID().uuidString)")!
        defaults.set(enabled, forKey: GenerativeSettings.enabledKey)
        let store = APIKeyStore(service: "app.folio.generative.test-\(UUID().uuidString)")
        for k in keys { try? store.set("secret-\(k.rawValue)", for: k) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockProtocol.self]
        let service = GenerationService(
            settings: GenerativeSettings(defaults: defaults, keys: store), session: URLSession(configuration: config),
            pollInterval: .milliseconds(1), timeout: .seconds(20))
        return (service, store)
    }

    func cleanup(_ store: APIKeyStore) { for p in GenerationProviderID.allCases { store.remove(for: p) } }

    func folder() throws -> URL { try TestMedia.folder() }

    func json(_ data: Data?) throws -> [String: Any] {
        guard let data, let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FolioErrorForTest() }
        return o
    }

    func reply(_ object: Any) -> (Int, [String: String], Data) {
        (200, ["Content-Type": "application/json"], (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    func request(_ id: String, task: GenerationTask) throws -> GenerationRequest {
        GenerationRequest(model: try GenerationCatalogue.model(id, task: task))
    }

    // MARK: Opt-in and keys

    @Test("With Generative AI off, a request fails before anything is built or sent")
    func gate() async throws {
        let (service, store) = service(enabled: false)
        defer { cleanup(store) }
        MockProtocol.reset { _ in (200, [:], Data()) }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "a cat"
        await #expect(throws: (any Error).self) { try await service.run(r, into: try folder(), name: "x") }
        do { _ = try await service.run(r, into: try folder(), name: "x") } catch {
            #expect("\(error.localizedDescription)".contains("off"))
        }
        #expect(MockProtocol.requests.isEmpty)
        #expect(!GenerativeSettings(defaults: UserDefaults(suiteName: "folio.tests.generative.fresh")!, keys: store).isEnabled)
    }

    @Test("On but without a key: a clear error and no request")
    func noKey() async throws {
        let (service, store) = service(keys: [])
        defer { cleanup(store) }
        MockProtocol.reset { _ in (200, [:], Data()) }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "a cat"
        do { _ = try await service.run(r, into: try folder(), name: "x") } catch {
            #expect("\(error.localizedDescription)".contains("API key"))
        }
        #expect(MockProtocol.requests.isEmpty)
    }

    @Test("The Keychain wrapper stores, replaces and removes a key, and refuses odd ones")
    func keychain() throws {
        let store = APIKeyStore(service: "app.folio.generative.test-\(UUID().uuidString)")
        defer { cleanup(store) }
        #expect(store.key(for: .fal) == nil)
        try store.set("  abc123  ", for: .fal)
        #expect(store.key(for: .fal) == "abc123")
        try store.set("def456", for: .fal)
        #expect(store.key(for: .fal) == "def456")
        #expect(store.key(for: .replicate) == nil)
        #expect(throws: (any Error).self) { try store.set("has space", for: .fal) }
        #expect(throws: (any Error).self) { try store.set("line\nbreak", for: .fal) }
        store.remove(for: .fal)
        #expect(store.key(for: .fal) == nil)
    }

    // MARK: Providers

    @Test("fal.ai: submit, queue, complete, download; a second run never overwrites")
    func fal() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        let polls = Mutex(0)
        let image = png
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            let url = r.url!.absoluteString
            if r.httpMethod == "POST" {
                return reply([
                    "request_id": "r1", "status_url": "https://queue.fal.run/fal-ai/flux/requests/r1/status",
                    "response_url": "https://queue.fal.run/fal-ai/flux/requests/r1",
                    "cancel_url": "https://queue.fal.run/fal-ai/flux/requests/r1/cancel",
                ])
            }
            if url.hasSuffix("/status") {
                let n = polls.withLock { (n: inout Int) -> Int in
                    n += 1; return n
                }
                return reply(
                    n < 2 ? ["status": "IN_QUEUE", "queue_position": 0] as [String: Any] : ["status": "COMPLETED"] as [String: Any])
            }
            if url.hasSuffix("/requests/r1") { return reply(["images": [["url": "https://v3.fal.media/files/a/out.png"]]]) }
            return (200, ["Content-Type": "image/png"], image)
        }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "a cat"
        r.aspectRatio = "16:9"
        r.seed = 7
        let out = try folder()
        let steps = Mutex<[Double]>([])
        let first = try await service.run(r, into: out, name: "a cat") { f, _ in steps.withLock { $0.append(f) } }
        let second = try await service.run(r, into: out, name: "a cat")
        #expect(first.files.count == 1 && second.files.count == 1 && first.files != second.files)
        #expect(try Data(contentsOf: first.files[0]) == png)
        #expect(steps.withLock { $0 }.last == 1)
        let post = try #require(MockProtocol.requests.first)
        #expect(post.url?.absoluteString == "https://queue.fal.run/fal-ai/flux/schnell")
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Key secret-fal")
        let body = try json(post.httpBody)
        #expect(body["prompt"] as? String == "a cat" && body["image_size"] as? String == "landscape_16_9" && body["seed"] as? Int == 7)
        // The key goes nowhere but fal.run.
        for q in MockProtocol.requests where !(q.url!.host()!.hasSuffix("fal.run")) {
            #expect(q.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    @Test("fal.ai image to video sends the first and last frame as data URLs, with the right duration format")
    func falFrames() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" {
                return reply([
                    "request_id": "r", "status_url": "https://queue.fal.run/x/requests/r/status",
                    "response_url": "https://queue.fal.run/x/requests/r",
                ])
            }
            if r.url!.path.hasSuffix("/status") { return reply(["status": "COMPLETED"]) }
            if r.url!.path.hasSuffix("/requests/r") { return reply(["video": ["url": "https://v3.fal.media/f/v.mp4"]]) }
            return (200, ["Content-Type": "video/mp4"], Data(repeating: 1, count: 64))
        }
        let dir = try folder()
        let (a, b) = (dir.appending(path: "a.png"), dir.appending(path: "b.png"))
        try png.write(to: a)
        try png.write(to: b)
        var r = try request("fal:fal-ai/kling-video/v2.5-turbo/pro/image-to-video", task: .imageToVideo)
        r.prompt = "morph"
        r.files = ["first_frame": [a], "last_frame": [b]]
        r.duration = 5
        let result = try await service.run(r, into: dir, name: "clip")
        #expect(result.files[0].pathExtension == "mp4")
        let body = try json(MockProtocol.requests[0].httpBody)
        #expect((body["image_url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
        #expect((body["tail_image_url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
        #expect(body["duration"] as? String == "5")
    }

    @Test("Replicate: predictions, polling, failure messages and download")
    func replicate() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        let polls = Mutex(0)
        let image = png
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" {
                return reply([
                    "id": "p1", "status": "starting",
                    "urls": [
                        "get": "https://api.replicate.com/v1/predictions/p1",
                        "cancel": "https://api.replicate.com/v1/predictions/p1/cancel",
                    ],
                ])
            }
            if r.url!.host() == "api.replicate.com" {
                let n = polls.withLock { (n: inout Int) -> Int in
                    n += 1; return n
                }
                return reply(
                    n < 2
                        ? ["status": "processing"] as [String: Any]
                        : ["status": "succeeded", "output": ["https://replicate.delivery/x/out.png"]] as [String: Any])
            }
            return (200, ["Content-Type": "image/png"], image)
        }
        var r = try request("replicate:black-forest-labs/flux-schnell", task: .textToImage)
        r.prompt = "a dog"
        let result = try await service.run(r, into: try folder(), name: "dog")
        #expect(result.files.count == 1)
        let post = MockProtocol.requests[0]
        #expect(post.url?.absoluteString == "https://api.replicate.com/v1/models/black-forest-labs/flux-schnell/predictions")
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer secret-replicate")
        #expect((try json(post.httpBody)["input"] as? [String: Any])?["prompt"] as? String == "a dog")

        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            r.httpMethod == "POST"
                ? reply(["id": "p2", "urls": ["get": "https://api.replicate.com/v1/predictions/p2"]])
                : reply(["status": "failed", "error": "NSFW content detected"])
        }
        do { _ = try await service.run(r, into: try folder(), name: "dog") } catch {
            #expect("\(error.localizedDescription)".contains("NSFW"))
        }
    }

    @Test("ElevenLabs: speech comes back as audio; a rejected key reads clearly and never echoes the key")
    func elevenLabs() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        MockProtocol.reset { _ in (200, ["Content-Type": "audio/mpeg"], Data(repeating: 7, count: 32)) }
        var r = try request("elevenlabs:eleven_multilingual_v2", task: .textToSpeech)
        r.text = "Hello there"
        r.voice = "21m00Tcm4TlvDq8ikWAM"
        let result = try await service.run(r, into: try folder(), name: "hello")
        #expect(result.files[0].pathExtension == "mp3")
        let post = MockProtocol.requests[0]
        #expect(post.url?.path == "/v1/text-to-speech/21m00Tcm4TlvDq8ikWAM")
        #expect(post.value(forHTTPHeaderField: "xi-api-key") == "secret-elevenlabs")
        #expect(try json(post.httpBody)["text"] as? String == "Hello there")

        MockProtocol.reset { _ in (401, [:], Data(#"{"detail":{"message":"Invalid key secret-elevenlabs"}}"#.utf8)) }
        do { _ = try await service.run(r, into: try folder(), name: "hello"); Issue.record("should fail") } catch {
            let text = error.localizedDescription
            #expect(text.contains("refused") && !text.contains("secret-elevenlabs"))
        }
    }

    @Test("ElevenLabs dubbing is polled, then downloaded with the key")
    func dubbing() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        let polls = Mutex(0)
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" { return reply(["dubbing_id": "d1"]) }
            if r.url!.path == "/v1/dubbing/d1" {
                let n = polls.withLock { (n: inout Int) -> Int in
                    n += 1; return n
                }
                return reply(["status": n < 2 ? "dubbing" : "dubbed"])
            }
            return (200, ["Content-Type": "video/mp4"], Data(repeating: 2, count: 40))
        }
        let dir = try folder()
        let source = dir.appending(path: "in.mp4")
        try Data(repeating: 3, count: 100).write(to: source)
        var r = try request("elevenlabs:dubbing", task: .dubbing)
        r.files["video"] = [source]
        r.language = "es"
        let result = try await service.run(r, into: dir, name: "dub")
        #expect(result.files[0].pathExtension == "mp4")
        let download = try #require(MockProtocol.requests.last)
        #expect(download.url?.path == "/v1/dubbing/d1/audio/es")
        #expect(download.value(forHTTPHeaderField: "xi-api-key") == "secret-elevenlabs")
    }

    // MARK: Safety

    @Test("Download hosts are an allow-list per provider; look-alikes, IPs, http and ports are refused")
    func allowList() {
        func ok(_ p: GenerationProviderID, _ s: String) -> Bool { p.isDownloadHost(URL(string: s)!) }
        #expect(ok(.fal, "https://v3.fal.media/files/a.png"))
        #expect(ok(.replicate, "https://pbxt.replicate.delivery/a.png"))
        #expect(ok(.elevenlabs, "https://api.elevenlabs.io/v1/dubbing/x/audio/es"))
        #expect(!ok(.fal, "https://fal.media.evil.com/a.png"))
        #expect(!ok(.fal, "https://evilfal.media/a.png"))
        #expect(!ok(.fal, "http://v3.fal.media/a.png"))
        #expect(!ok(.fal, "https://127.0.0.1/a.png"))
        #expect(!ok(.fal, "https://2130706433/a.png"))
        #expect(!ok(.fal, "https://v3.fal.media:8443/a.png"))
        #expect(!ok(.fal, "https://user@v3.fal.media/a.png"))
        #expect(!ok(.replicate, "https://v3.fal.media/a.png"))
        #expect(!ok(.fal, "https://storage.googleapis.com/other/a.png"))
        #expect(ok(.fal, "https://storage.googleapis.com/falserverless/a.png"))
    }

    @Test("A result on a host outside the allow-list is never fetched")
    func foreignResult() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" {
                return reply([
                    "request_id": "r", "status_url": "https://queue.fal.run/x/requests/r/status",
                    "response_url": "https://queue.fal.run/x/requests/r",
                ])
            }
            if r.url!.path.hasSuffix("/status") { return reply(["status": "COMPLETED"]) }
            return reply(["images": [["url": "https://169.254.169.254/latest/meta-data"]]])
        }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "x"
        await #expect(throws: (any Error).self) { try await service.run(r, into: try folder(), name: "x") }
        #expect(!MockProtocol.requests.contains { $0.url?.host() == "169.254.169.254" })
    }

    @Test("A redirect off the provider's hosts is refused")
    func redirects() async throws {
        let guardian = RedirectGuard { GenerationProviderID.fal.isDownloadHost($0) }
        let task = URLSession.shared.dataTask(with: URL(string: "https://v3.fal.media/a")!)
        let response = HTTPURLResponse(url: URL(string: "https://v3.fal.media/a")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let away = URLRequest(url: URL(string: "http://127.0.0.1/secret")!)
        let stay = URLRequest(url: URL(string: "https://v3b.fal.media/b")!)
        #expect(await guardian.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: away) == nil)
        #expect(await guardian.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: stay) != nil)
    }

    @Test("Wrong file types and sizes are refused after download, and nothing is left behind")
    func contentChecks() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" {
                return reply([
                    "request_id": "r", "status_url": "https://queue.fal.run/x/requests/r/status",
                    "response_url": "https://queue.fal.run/x/requests/r",
                ])
            }
            if r.url!.path.hasSuffix("/status") { return reply(["status": "COMPLETED"]) }
            if r.url!.path.hasSuffix("/requests/r") { return reply(["images": [["url": "https://v3.fal.media/a/payload.exe"]]]) }
            return (200, ["Content-Type": "application/x-msdownload"], Data(repeating: 1, count: 10))
        }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "x"
        let dir = try folder()
        await #expect(throws: (any Error).self) { try await service.run(r, into: dir, name: "x") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).isEmpty)
    }

    @Test("Requests are checked against the model before sending")
    func validation() throws {
        var r = try request("fal:fal-ai/kling-video/v2.5-turbo/pro/text-to-video", task: .textToVideo)
        #expect(throws: (any Error).self) { try r.validate() }  // no prompt
        r.prompt = "x"
        r.duration = 7
        #expect(throws: (any Error).self) { try r.validate() }  // 5 or 10 only
        r.duration = 5
        r.aspectRatio = "4:3"
        #expect(throws: (any Error).self) { try r.validate() }
        r.aspectRatio = "9:16"
        try r.validate()
        r.voice = "abc"
        #expect(throws: (any Error).self) { try r.validate() }  // not an input of this model
    }

    @Test("Cancelling stops polling and tells the provider")
    func cancelling() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        MockProtocol.reset { [self] (r: URLRequest) -> (Int, [String: String], Data) in
            if r.httpMethod == "POST" {
                return reply([
                    "request_id": "r", "status_url": "https://queue.fal.run/x/requests/r/status",
                    "response_url": "https://queue.fal.run/x/requests/r", "cancel_url": "https://queue.fal.run/x/requests/r/cancel",
                ])
            }
            return reply(["status": "IN_PROGRESS"])
        }
        var r = try request("fal:fal-ai/flux/schnell", task: .textToImage)
        r.prompt = "x"
        let dir = try folder()
        let task = Task { try await service.run(r, into: dir, name: "x") }
        while MockProtocol.requests.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(MockProtocol.requests.contains { $0.httpMethod == "PUT" && $0.url?.path.hasSuffix("/cancel") == true })
    }

    @Test("list_models reports the opt-in and marks models ready only with a key")
    func listModels() throws {
        let (service, store) = service(keys: [.fal])
        defer { cleanup(store) }
        let data = try VideoGenerate.listModels(Data(#"{"task":"text_to_image"}"#.utf8), settings: service.settings)
        let o = try json(data)
        #expect(o["generative_ai_enabled"] as? Bool == true)
        let models = try #require(o["models"] as? [[String: Any]])
        #expect(models.contains { $0["id"] as? String == "fal:fal-ai/flux/schnell" && $0["ready"] as? Bool == true })
        #expect(models.contains { $0["id"] as? String == "replicate:black-forest-labs/flux-schnell" && $0["ready"] as? Bool == false })
        #expect(Set(GenerationCatalogue.all.map(\.task)).count >= 15)
    }

    // MARK: Tool layer

    @Test("generate() checks input paths before sending and places results in the project")
    func generateTool() async throws {
        let (service, store) = service()
        defer { cleanup(store) }
        let dir = try folder()
        let tone = try Data(contentsOf: try TestMedia.tone(in: try folder()))
        MockProtocol.reset { (r: URLRequest) -> (Int, [String: String], Data) in (200, ["Content-Type": "audio/wav"], tone) }
        let project = dir.appending(path: "p.folio-video")
        _ = try await VideoAgent.create(project, sources: [], request: Data("{}".utf8))
        let allow: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }
        let out = try await VideoGenerate.generate(
            .audio, request: Data(#"{"mode":"sfx","prompt":"door slam","project":"\#(project.path())"}"#.utf8), check: allow,
            service: service)
        let o = try json(out)
        let files = try #require(o["files"] as? [String])
        #expect(files[0].contains("/Generated/") && o["sent_to"] as? String == "ElevenLabs")
        #expect(o["placed"] != nil)
        #expect(try VideoAgent.load(project).sources.count == 1)

        let deny: VideoAgent.PathCheck = { path, _ in throw FolioErrorForTest() }
        MockProtocol.reset { _ in (200, [:], Data()) }
        await #expect(throws: (any Error).self) {
            try await VideoGenerate.generate(
                .video, request: Data(#"{"video":"/etc/hosts","audio":"/etc/hosts","output_folder":"/tmp"}"#.utf8), check: deny,
                service: service)
        }
        #expect(MockProtocol.requests.isEmpty)
    }

    // MARK: Reframe

    @Test("The reframe path holds still inside the dead zone, follows a real move, and is thinned")
    func smoothing() {
        let jitter = (0..<50).map { AutoReframe.Point(time: Double($0) * 0.2, x: 0.5 + ($0 % 2 == 0 ? 0.01 : -0.01), y: 0.5) }
        let steady = AutoReframe.smooth(jitter, smoothing: 0.5)
        #expect(steady.allSatisfy { abs($0.x - 0.5) < 0.012 })
        let move = (0..<50).map { AutoReframe.Point(time: Double($0) * 0.2, x: $0 < 25 ? 0.3 : 0.7, y: 0.5) }
        let followed = AutoReframe.smooth(move, smoothing: 0.2)
        #expect(followed[10].x < 0.35 && followed[49].x > 0.65)
        #expect(zip(followed, followed.dropFirst()).allSatisfy { abs($1.x - $0.x) < 0.2 })
        #expect(AutoReframe.thinned(steady).count < steady.count)
        let line = (0..<20).map { AutoReframe.Point(time: Double($0), x: Double($0) / 40, y: 0.5) }
        #expect(AutoReframe.thinned(line).count == 2)
    }

    @Test("Crop position centres the subject and never shows a bar")
    func cropMaths() {
        // 16:9 into 9:16: the layer is about 3.16 canvases wide.
        let mid = AutoReframe.position(subjectX: 0.5, subjectY: 0.5, sourceAspect: 16.0 / 9, canvasAspect: 9.0 / 16, zoom: 1)
        #expect(abs(mid.x) < 1e-9 && abs(mid.y) < 1e-9)
        let left = AutoReframe.position(subjectX: 0.0, subjectY: 0.5, sourceAspect: 16.0 / 9, canvasAspect: 9.0 / 16, zoom: 1)
        let width = (16.0 / 9) / (9.0 / 16)
        #expect(abs(left.x - (width - 1) / 2) < 1e-9)
        #expect(left.y == 0)
        let high = AutoReframe.position(subjectX: 0.5, subjectY: 0, sourceAspect: 9.0 / 16, canvasAspect: 16.0 / 9, zoom: 1)
        #expect(high.y < 0 && high.x == 0)
    }

    @Test("The reframe op sets the canvas, fills it, and keyframes the position when it finds a subject")
    func reframeOp() async throws {
        var p = Project()
        var wide = MediaSource(name: "wide.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: false)
        wide.width = 192
        wide.height = 108
        p.sources = [wide]
        let id = try p.append([Clip(source: wide, frameRate: .fps30)], track: p.tracks[0].id)[0]
        let context = VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: nil)
        let results = try await VideoOps.apply(
            [["op": "reframe", "clips": "all", "aspect": "9:16", "subject": "center"]], to: &p, context: context)
        #expect(p.settings.canvas.width < p.settings.canvas.height)
        let clip = try #require(p.clip(id))
        #expect(clip.transform.fit == .fill && !clip.transform.position.isAnimated)
        #expect(results[0]["op"] as? String == "reframe")
        await #expect(throws: (any Error).self) {
            var q = p
            _ = try await VideoOps.apply([["op": "reframe", "clips": "all", "zoom": 9]], to: &q, context: context)
        }
    }

    @Test("Reframe follows a subject through a real file (smoke test on generated video)")
    func reframeFile() async throws {
        let dir = try folder()
        let url = try await TestMedia.video(in: dir, seconds: 1, width: 128, height: 72)
        var p = Project(editing: try await MediaImport.source(for: url))
        let context = VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: nil)
        _ = try await VideoOps.apply([["op": "reframe", "clips": "all", "aspect": "1:1", "subject": "salient"]], to: &p, context: context)
        #expect(p.settings.canvas.width == p.settings.canvas.height)
    }
}

nonisolated struct FolioErrorForTest: Error {}
