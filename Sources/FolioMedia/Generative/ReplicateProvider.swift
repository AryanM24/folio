import FolioKit
import Foundation

/// Replicate's predictions API: `POST /v1/models/<owner>/<name>/predictions`, then poll the
/// `urls.get` it returns. Files up to 256 KB go inline as data URLs; larger ones are uploaded
/// to Replicate's Files API first.
nonisolated struct ReplicateProvider: GenerationProvider {
    let id = GenerationProviderID.replicate
    static let base = "https://api.replicate.com/v1"

    private func request(_ url: URL, key: String, method: String, body: Data? = nil, type: String = "application/json") -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func upload(_ file: URL, key: String, http: HTTP) async throws -> String {
        if (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 256 * 1024 { return try RequestFiles.dataURI(file) }
        var form = Multipart()
        form.file("content", file.lastPathComponent, try RequestFiles.read(file))
        let (data, _) = try await http.send(
            request(URL(string: "\(Self.base)/files")!, key: key, method: "POST", body: form.body, type: form.contentType), secret: key)
        guard let urls = try http.json(data)["urls"] as? [String: Any], let get = urls["get"] as? String,
            URL(string: get)?.scheme == "https"
        else {
            throw FolioError("Replicate didn't accept the file upload.")
        }
        return get
    }

    func start(_ request: GenerationRequest, key: String, http: HTTP) async throws -> Started {
        let model = request.model.model
        guard model.range(of: "^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$", options: .regularExpression) != nil,
            let url = URL(string: "\(Self.base)/models/\(model)/predictions")
        else { throw FolioError("“\(model)” isn't a Replicate model (owner/name).") }
        var files: [String: [String]] = [:]
        for (input, urls) in request.files { files[input] = try await urls.asyncMap { try await upload($0, key: key, http: http) } }
        let body = try JSONSerialization.data(withJSONObject: ["input": try ModelBody.build(request, files: files)])
        let (data, _) = try await http.send(self.request(url, key: key, method: "POST", body: body), secret: key)
        return try interpret(try http.json(data), http: http)
    }

    private func interpret(_ o: [String: Any], http: HTTP) throws -> Started {
        guard let rid = o["id"] as? String, let urls = o["urls"] as? [String: Any],
            let get = (urls["get"] as? String).flatMap(URL.init(string:)),
            http.provider.isTrusted(get)
        else { throw FolioError("Replicate's answer had no job address.") }
        var job = RemoteJob(id: rid)
        job.urls["get"] = get
        if let c = (urls["cancel"] as? String).flatMap(URL.init(string:)), http.provider.isTrusted(c) { job.urls["cancel"] = c }
        return .queued(job)
    }

    func poll(_ job: RemoteJob, key: String, http: HTTP) async throws -> JobState {
        guard let get = job.urls["get"] else { throw FolioError("Lost track of the Replicate job.") }
        let (data, _) = try await http.send(request(get, key: key, method: "GET"), secret: key)
        let o = try http.json(data)
        switch o["status"] as? String {
        case "succeeded":
            let urls = Self.urlStrings(o["output"] as Any)
            guard !urls.isEmpty else { throw FolioError("Replicate finished but returned no file.") }
            return .done(urls.map { .remote($0, authenticated: false) })
        case "failed", "canceled":
            let why = (o["error"] as? String) ?? "the job \(o["status"] as? String ?? "failed")"
            return .failed("Replicate: \(String(why.prefix(300)))")
        case "starting": return .running(nil, "starting")
        default: return .running(nil, "generating")
        }
    }

    func cancel(_ job: RemoteJob, key: String, http: HTTP) async {
        guard let url = job.urls["cancel"] else { return }
        _ = try? await http.send(request(url, key: key, method: "POST"), secret: key)
    }

    /// Outputs are a URL string, a list of them, or an object holding them.
    static func urlStrings(_ value: Any) -> [URL] {
        if let s = value as? String { return URL(string: s).flatMap { $0.scheme == "https" ? [$0] : [] } ?? [] }
        if let a = value as? [Any] { return a.flatMap(urlStrings) }
        if let o = value as? [String: Any] { return o.keys.sorted().flatMap { urlStrings(o[$0] as Any) } }
        return []
    }
}

nonisolated extension Sequence where Element: Sendable {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var out: [T] = []
        for e in self { out.append(try await transform(e)) }
        return out
    }
}

/// multipart/form-data, built in memory (files are capped at 50 MB).
nonisolated struct Multipart {
    private let boundary = "folio-" + UUID().uuidString
    private var parts = Data()
    /// The finished body.
    var body: Data { parts + Data("--\(boundary)--\r\n".utf8) }

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    private mutating func add(_ string: String) { parts.append(Data(string.utf8)) }

    mutating func field(_ name: String, _ value: String) {
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
    }

    mutating func file(_ name: String, _ filename: String, _ data: Data) {
        let safe = filename.filter { $0.isLetter || $0.isNumber || ".-_ ".contains($0) }
        add(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(safe)\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        )
        parts.append(data)
        add("\r\n")
    }
}
