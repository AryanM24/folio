import FolioKit
public import Foundation
import Security

/// The services Folio can send a prompt (and sometimes a clip) to, once the person has turned
/// Generative AI on and added their own key. Nothing else in Folio talks to the network.
public nonisolated enum GenerationProviderID: String, Codable, CaseIterable, Sendable {
    case fal, replicate, elevenlabs

    public var title: String {
        switch self {
        case .fal: "fal.ai"
        case .replicate: "Replicate"
        case .elevenlabs: "ElevenLabs"
        }
    }

    /// The only hosts the provider's API key is ever sent to.
    public func isTrusted(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        switch self {
        case .fal: return host == "fal.run" || host.hasSuffix(".fal.run")
        case .replicate: return host == "api.replicate.com"
        case .elevenlabs: return host == "api.elevenlabs.io"
        }
    }

    /// Hosts results may be downloaded from: the provider's own API and CDN, https only. Anything
    /// else (an IP address, a look-alike, another service) is refused, however the name resolves.
    public func isDownloadHost(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.port == nil || url.port == 443, let host = url.host()?.lowercased() else {
            return false
        }
        func within(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        switch self {
        case .fal:
            return within("fal.media") || within("fal.run") || (host == "storage.googleapis.com" && url.path.hasPrefix("/falserverless/"))
        case .replicate: return within("replicate.delivery") || host == "api.replicate.com"
        case .elevenlabs: return host == "api.elevenlabs.io"
        }
    }
}

/// Stops a redirect from leaving the provider's hosts (and so from taking a key or a download elsewhere).
nonisolated final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allows: @Sendable (URL) -> Bool
    init(allows: @escaping @Sendable (URL) -> Bool) { self.allows = allows }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, allows(url) else { return nil }
        return request
    }
}

/// API keys in the Keychain (generic passwords, one per provider). The CLI and MCP server read
/// the same items as the app.
public nonisolated struct APIKeyStore: Sendable {
    public let service: String
    public static let standard = APIKeyStore(service: "app.folio.generative")

    public init(service: String) { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func key(for provider: GenerationProviderID) -> String? { key(account: provider.rawValue) }

    /// The key saved under `account`, for stores that aren't keyed by a generation provider.
    public func key(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Keys go into HTTP headers, so anything with spaces or control characters is refused.
    public static func isPlausible(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 512 && key.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0.value < 127 }
    }

    public func set(_ key: String, for provider: GenerationProviderID) throws { try set(key, account: provider.rawValue) }

    public func set(_ key: String, account: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlausible(key) else { throw FolioError("That doesn't look like an API key (no spaces or line breaks).") }
        let data = Data(key.utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw FolioError("The Keychain refused the key (error \(status)).") }
    }

    public func remove(for provider: GenerationProviderID) { remove(account: provider.rawValue) }

    public func remove(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// The opt-in for cloud generation, and where its keys are. Off by default; while it's off every
/// cloud tool and op fails before any request is made.
public nonisolated struct GenerativeSettings: @unchecked Sendable {
    public static let appID = "app.folio.Folio"
    public static let enabledKey = "generative.enabled"

    public let defaults: UserDefaults
    public let keys: APIKeyStore

    public init(defaults: UserDefaults, keys: APIKeyStore) {
        self.defaults = defaults
        self.keys = keys
    }

    /// The app's own preferences, from the app itself or from the CLI / MCP helper (a separate
    /// process that reads the app's preference domain).
    public static var shared: GenerativeSettings {
        let defaults =
            Bundle.main.bundleIdentifier == appID ? UserDefaults.standard : (UserDefaults(suiteName: appID) ?? .standard)
        return GenerativeSettings(defaults: defaults, keys: .standard)
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    public static let disclosure =
        "Generative AI sends your prompts, and any images, video or audio you choose to use, off this Mac to the service you pick (fal.ai, Replicate or ElevenLabs), using your own account and key. Those services keep their own terms and charge your account. Nothing is sent while this is off."

    /// The key for `provider`, or an error that says what to switch on. Called before any request.
    public func authorize(_ provider: GenerationProviderID) throws -> String {
        guard isEnabled else {
            throw FolioError(
                "Generative AI is off, so nothing was sent. Turn it on in Folio › Settings › Generative AI to send prompts and media to \(provider.title)."
            )
        }
        guard let key = keys.key(for: provider) else {
            throw FolioError("There's no \(provider.title) API key. Add yours in Folio › Settings › Generative AI.")
        }
        return key
    }

    /// Providers with a key stored.
    public var configuredProviders: [GenerationProviderID] {
        GenerationProviderID.allCases.filter { keys.key(for: $0) != nil }
    }
}
