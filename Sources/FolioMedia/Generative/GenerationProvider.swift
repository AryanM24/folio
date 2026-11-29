import FolioConvert
import FolioKit
public import Foundation
import UniformTypeIdentifiers

/// Everything one generation needs, in Folio's own terms. Files are local; an adapter sends them.
public nonisolated struct GenerationRequest: Sendable {
    public var model: GenerationModel
    public var prompt: String?
    public var negativePrompt: String?
    public var text: String?
    /// image, first_frame, last_frame, reference, video, audio → local files.
    public var files: [String: [URL]] = [:]
    public var duration: Double?
    public var aspectRatio: String?
    public var seed: Int?
    public var scale: Double?
    public var voice: String?
    public var language: String?

    public init(model: GenerationModel) { self.model = model }

    /// The inputs the caller gave, by Folio's names.
    var given: [String] {
        var out: [String] = []
        if prompt != nil { out.append("prompt") }
        if negativePrompt != nil { out.append("negative_prompt") }
        if text != nil { out.append("text") }
        out += files.filter { !$0.value.isEmpty }.keys
        if duration != nil { out.append("duration") }
        if aspectRatio != nil { out.append("aspect_ratio") }
        if seed != nil { out.append("seed") }
        if scale != nil { out.append("scale") }
        if voice != nil { out.append("voice") }
        if language != nil { out.append("language") }
        return out.sorted()
    }

    /// Checks the request against the model before anything is sent.
    public func validate() throws {
        let known = Set(model.fields.keys)
        for input in given where !known.contains(input) {
            throw FolioError("\(model.title) doesn't take “\(input)”. It takes: \(model.inputs.joined(separator: ", ")).")
        }
        let have = Set(given)
        for need in model.required {
            let alias = need == "first_frame" ? "image" : need == "image" ? "first_frame" : need
            guard have.contains(need) || have.contains(alias) else {
                throw FolioError("\(model.title) needs “\(need == "first_frame" ? "first_frame (or image)" : need)”.")
            }
        }
        if let d = duration, let allowed = model.durations, !allowed.contains(Int(d.rounded())) {
            throw FolioError("\(model.title) makes \(allowed.map(String.init).joined(separator: ", ")) second clips; “duration” was \(d).")
        }
        if let a = aspectRatio, let allowed = model.aspects, !allowed.contains(a) {
            throw FolioError("\(model.title) takes aspect_ratio \(allowed.joined(separator: ", ")); got “\(a)”.")
        }
        if let d = duration, !(d > 0 && d <= 600) { throw FolioError("“duration” must be between 0 and 600 seconds.") }
        for list in files.values {
            for url in list where !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                throw FolioError("No file at \(url.path(percentEncoded: false)).")
            }
        }
    }
}

/// What a finished job hands back.
public nonisolated enum GenerationOutput: Sendable, Equatable {
    /// A file to download; `authenticated` when it sits behind the provider's key.
    case remote(URL, authenticated: Bool)
    case data(Data, ext: String)
    case voice(String)
}

public nonisolated struct RemoteJob: Sendable, Equatable {
    public var id: String
    public var urls: [String: URL] = [:]
    public var info: [String: String] = [:]
}

public nonisolated enum JobState: Sendable, Equatable {
    /// Progress 0…1 when the provider says, and a short word for the status.
    case running(Double?, String)
    case done([GenerationOutput])
    case failed(String)
}

public nonisolated enum Started: Sendable, Equatable {
    case finished([GenerationOutput])
    case queued(RemoteJob)
}

/// One cloud service behind the same shape: start a job, poll it, cancel it.
public nonisolated protocol GenerationProvider: Sendable {
    var id: GenerationProviderID { get }
    func start(_ request: GenerationRequest, key: String, http: HTTP) async throws -> Started
    func poll(_ job: RemoteJob, key: String, http: HTTP) async throws -> JobState
    func cancel(_ job: RemoteJob, key: String, http: HTTP) async
}

/// URLSession with errors that read well and never contain the key.
public nonisolated struct HTTP: Sendable {
    public let session: URLSession
    public let provider: GenerationProviderID

    public init(session: URLSession, provider: GenerationProviderID) {
        self.session = session
        self.provider = provider
    }

    /// Sends `request`, which must go to the provider's own host (the key is in its headers).
    public func send(_ request: URLRequest, secret: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, provider.isTrusted(url) else {
            throw FolioError("Folio won't send a \(provider.title) key to \(request.url?.host() ?? "that address").")
        }
        let (data, response): (Data, URLResponse)
        do {
            let provider = self.provider
            (data, response) = try await session.data(for: request, delegate: RedirectGuard { provider.isTrusted($0) })
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw FolioError("Couldn't reach \(provider.title): \((error as? URLError)?.localizedDescription ?? "network error").")
        }
        guard let http = response as? HTTPURLResponse else { throw FolioError("\(provider.title) gave an unreadable answer.") }
        guard (200..<300).contains(http.statusCode) else { throw FolioError(Self.message(provider, http.statusCode, data, secret)) }
        return (data, http)
    }

    static func message(_ provider: GenerationProviderID, _ status: Int, _ body: Data, _ secret: String) -> String {
        let lead: String
        switch status {
        case 401, 403: lead = "\(provider.title) refused the API key (\(status)). Check it in Settings › Generative AI."
        case 402: lead = "\(provider.title) says the account has no credit left (402)."
        case 404: lead = "\(provider.title) doesn't know that model or job (404)."
        case 422: lead = "\(provider.title) rejected the inputs (422)."
        case 429: lead = "\(provider.title) is rate limiting this account (429). Try again in a minute."
        default: lead = "\(provider.title) failed with status \(status)."
        }
        var detail = detailText(body)
        if !secret.isEmpty { detail = detail.replacingOccurrences(of: secret, with: "•••") }
        return detail.isEmpty ? lead : "\(lead) \(String(detail.prefix(400)))"
    }

    private static func detailText(_ body: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: body) else {
            return String(data: body.prefix(300), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        if let o = json as? [String: Any] {
            for key in ["detail", "error", "message", "title"] {
                if let s = o[key] as? String { return s }
                if let d = o[key] as? [String: Any], let s = d["message"] as? String { return s }
                if let list = o[key] as? [Any], let first = list.first {
                    if let s = first as? String { return s }
                    if let f = first as? [String: Any], let s = (f["msg"] ?? f["message"]) as? String { return s }
                }
            }
        }
        return ""
    }

    public func json(_ data: Data) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FolioError("\(provider.title) gave an answer Folio can't read.")
        }
        return o
    }
}

// MARK: Shared pieces for the adapters

nonisolated enum RequestFiles {
    static let maxBytes = 50_000_000

    /// A local file as a `data:` URL, for providers that take inline files.
    static func dataURI(_ url: URL) throws -> String {
        let data = try read(url)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return "data:\(type);base64,\(data.base64EncodedString())"
    }

    static func read(_ url: URL) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else {
            throw FolioError(
                "\(url.lastPathComponent) is \(size / 1_000_000) MB; Folio sends files up to \(maxBytes / 1_000_000) MB. Trim or compress it first."
            )
        }
        return try Data(contentsOf: url)
    }
}

nonisolated extension JSONValue {
    var any: Any {
        switch self {
        case .string(let s): s
        case .int(let i): i
        case .double(let d): d
        case .bool(let b): b
        case .array(let a): a.map(\.any)
        case .object(let o): o.mapValues(\.any)
        case .null: NSNull()
        }
    }
}

/// Folio's inputs → a model's JSON body (fal.ai and Replicate share this).
nonisolated enum ModelBody {
    /// First one set wins for single values, so a first frame beats `image`.
    static let order = [
        "prompt", "negative_prompt", "text", "first_frame", "image", "last_frame", "reference", "video", "audio", "voice", "language",
        "duration", "aspect_ratio", "seed", "scale",
    ]

    static func build(_ r: GenerationRequest, files: [String: [String]]) throws -> [String: Any] {
        let model = r.model
        var body = model.fixed.mapValues(\.any)
        for input in order {
            guard let field = model.fields[input] else { continue }
            var value: Any?
            switch input {
            case "prompt": value = r.prompt
            case "negative_prompt": value = r.negativePrompt
            case "text": value = r.text
            case "voice": value = r.voice
            case "language": value = r.language
            case "seed": value = r.seed
            case "scale": value = r.scale
            case "aspect_ratio": value = r.aspectRatio.map { model.aspectMap?[$0] ?? $0 }
            case "duration":
                value = r.duration.map { d -> Any in
                    switch model.durationFormat {
                    case .integer: Int(d.rounded())
                    case .string: String(Int(d.rounded()))
                    case .seconds: "\(Int(d.rounded()))s"
                    }
                }
            default:
                let list = files[input] ?? []
                if model.lists.contains(input) {
                    if !list.isEmpty { body[field] = ((body[field] as? [String]) ?? []) + list }
                    continue
                }
                value = list.first
            }
            if let value, body[field] == nil { body[field] = value }
        }
        return body
    }
}
