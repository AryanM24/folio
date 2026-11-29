import FolioKit
import Foundation

/// fal.ai's queue API: submit to `queue.fal.run/<model>`, then follow the status, result and
/// cancel URLs it returns (each checked to be on fal.run before the key goes there).
nonisolated struct FalProvider: GenerationProvider {
    let id = GenerationProviderID.fal

    private func request(_ url: URL, key: String, method: String, body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    func start(_ request: GenerationRequest, key: String, http: HTTP) async throws -> Started {
        let model = request.model.model
        guard model.range(of: "^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+$", options: .regularExpression) != nil,
            let url = URL(string: "https://queue.fal.run/\(model)")
        else { throw FolioError("“\(model)” isn't a fal.ai model id.") }
        var files: [String: [String]] = [:]
        for (input, urls) in request.files { files[input] = try urls.map(RequestFiles.dataURI) }
        let body = try JSONSerialization.data(withJSONObject: try ModelBody.build(request, files: files))
        let (data, _) = try await http.send(self.request(url, key: key, method: "POST", body: body), secret: key)
        let o = try http.json(data)
        guard let rid = o["request_id"] as? String else { throw FolioError("fal.ai didn't return a job id.") }
        var job = RemoteJob(id: rid)
        for (name, field) in [("status", "status_url"), ("result", "response_url"), ("cancel", "cancel_url")] {
            if let s = o[field] as? String, let u = URL(string: s), http.provider.isTrusted(u) { job.urls[name] = u }
        }
        guard job.urls["status"] != nil, job.urls["result"] != nil else { throw FolioError("fal.ai's answer had no status address.") }
        return .queued(job)
    }

    func poll(_ job: RemoteJob, key: String, http: HTTP) async throws -> JobState {
        guard let status = job.urls["status"], let result = job.urls["result"] else { throw FolioError("Lost track of the fal.ai job.") }
        let (data, _) = try await http.send(request(status, key: key, method: "GET"), secret: key)
        let o = try http.json(data)
        switch o["status"] as? String {
        case "COMPLETED":
            let (out, _) = try await http.send(request(result, key: key, method: "GET"), secret: key)
            let urls = Self.mediaURLs(in: try JSONSerialization.jsonObject(with: out))
            guard !urls.isEmpty else { throw FolioError("fal.ai finished but returned no file.") }
            return .done(urls.map { .remote($0, authenticated: false) })
        case "IN_QUEUE":
            let place = (o["queue_position"] as? Int).map { "queued (\($0 + 1))" } ?? "queued"
            return .running(nil, place)
        default: return .running(nil, "generating")
        }
    }

    func cancel(_ job: RemoteJob, key: String, http: HTTP) async {
        guard let url = job.urls["cancel"] else { return }
        _ = try? await http.send(request(url, key: key, method: "PUT"), secret: key)
    }

    /// Every `url` of a file object in a result, in order (images, then video, then audio).
    static func mediaURLs(in json: Any) -> [URL] {
        var found: [URL] = []
        func walk(_ value: Any) {
            if let o = value as? [String: Any] {
                if let s = o["url"] as? String, let u = URL(string: s), u.scheme == "https" { found.append(u) }
                for key in o.keys.sorted() where key != "url" { walk(o[key] as Any) }
            } else if let a = value as? [Any] {
                a.forEach(walk)
            }
        }
        walk(json)
        return found
    }
}
