import Foundation

/// Immutable backend configuration snapshot used to build signed requests from any
/// isolation context.
struct BackendConfig: Sendable, Equatable {
    var baseURL: String
    var token: String
    var signingSecret: String
    var bundleID: String
    var deviceID: String
    var enabled: Bool

    /// Signing is only attempted when a secret is present; the server likewise only
    /// enforces HMAC when soundguard.signing_secret is configured.
    var signsRequests: Bool {
        !signingSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasCredentials: Bool {
        !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static let empty = BackendConfig(
        baseURL: "", token: "", signingSecret: "", bundleID: "", deviceID: "", enabled: false
    )
}

/// Stateless signed-request helper shared by every SoundGuard network caller.
enum SoundGuardAPI {
    struct Response: Sendable {
        var status: Int
        var data: Data
        var rttMs: Int
        var ok: Bool { (200...299).contains(status) }
    }

    enum APIError: Error { case badURL, notConfigured }

    static func normalizedBase(_ base: String) -> String {
        var text = SoundGuardSecrets.sanitizeBackendURL(base)
        while text.hasSuffix("/") { text.removeLast() }
        // sanitizeBackendURL already guarantees a usable host; still append the client prefix
        // when a caller passes only the gateway origin (e.g. https://admin.huangliji.tech).
        if !text.contains("/v1/hlj/client") { text += "/v1/hlj/client" }
        // Re-validate after appending — never return a host-less string.
        return SoundGuardSecrets.sanitizeBackendURL(text)
    }

    /// Builds a fully signed URLRequest. `path` is relative to the client prefix,
    /// e.g. "soundguard/ping".
    static func request(config: BackendConfig,
                        method: String,
                        path: String,
                        query: [URLQueryItem] = [],
                        body: Data? = nil,
                        contentType: String? = "application/json",
                        timeout: TimeInterval = 60) -> URLRequest? {
        let base = normalizedBase(config.baseURL)
        guard var comps = URLComponents(string: base + "/" + path) else { return nil }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        let payload = body ?? Data()
        if method != "GET", method != "HEAD" {
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            req.httpBody = payload
        }

        let token = config.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        req.setValue(config.bundleID, forHTTPHeaderField: RequestSigner.headerBundleID)
        req.setValue(config.deviceID, forHTTPHeaderField: RequestSigner.headerDeviceID)

        if config.signsRequests {
            var signPath = comps.percentEncodedPath
            if let raw = comps.percentEncodedQuery, !raw.isEmpty { signPath += "?" + raw }
            let ts = RequestSigner.timestamp()
            let nonce = RequestSigner.nonce()
            let sig = RequestSigner.signature(
                secret: config.signingSecret, method: method, path: signPath,
                timestamp: ts, nonce: nonce, body: payload
            )
            req.setValue(ts, forHTTPHeaderField: RequestSigner.headerTimestamp)
            req.setValue(nonce, forHTTPHeaderField: RequestSigner.headerNonce)
            req.setValue(sig, forHTTPHeaderField: RequestSigner.headerSignature)
        }
        return req
    }

    static func send(_ request: URLRequest, session: URLSession = .shared) async -> Result<Response, Error> {
        let start = Date()
        do {
            let (data, resp) = try await session.data(for: request)
            let rtt = Int(Date().timeIntervalSince(start) * 1000)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return .success(Response(status: status, data: data, rttMs: rtt))
        } catch {
            return .failure(error)
        }
    }

    /// Unwraps the rest.MakeResponse envelope: { data: {...} } or a bare object.
    static func unwrap(_ data: Data) -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        if let inner = json["data"] as? [String: Any] { return inner }
        return json
    }

    static func jsonBody(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
