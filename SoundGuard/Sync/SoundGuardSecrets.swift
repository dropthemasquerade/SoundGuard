import Foundation

/// Compile-time defaults injected from a gitignored `Config/Secrets.xcconfig` through
/// Info.plist. SoundGuard is a PUBLIC repo, so never commit real values — the xcconfig
/// and real secrets stay on-device only. When nothing is injected these read as empty.
enum SoundGuardSecrets {
    /// Production admin gateway for the client-api SoundGuard endpoints.
    static let defaultBackendURL = "https://admin.huangliji.tech/v1/hlj/client"

    private static func info(_ key: String) -> String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return "" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Unresolved xcconfig placeholders surface as "$(SG_...)" — treat as empty.
        if trimmed.hasPrefix("$(") || trimmed == "(null)" { return "" }
        return trimmed
    }

    /// Returns true when `text` parses as an http(s) URL with a usable host.
    /// Rejects truncated xcconfig values like `"https:"` (caused by `//` comments).
    static func isValidBackendURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return host == "localhost" || host.contains(".")
    }

    /// Sanitizes a candidate URL; falls back to `defaultBackendURL` when invalid.
    static func sanitizeBackendURL(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidBackendURL(trimmed) { return trimmed }
        return defaultBackendURL
    }

    /// Bundled default backend URL, falling back to the production gateway.
    /// Also rejects truncated `"https:"` values left by an unescaped //.xcconfig URL.
    static var bundledBackendURL: String {
        sanitizeBackendURL(info("SGBackendURL"))
    }

    static var bundledAPIToken: String { info("SGAPIToken") }

    static var bundledSigningSecret: String { info("SGSigningSecret") }

    /// Bundle id sent in X-SG-Bundle-Id; must be on the server allow-list.
    static var configuredBundleID: String {
        let value = info("SGBundleID")
        if !value.isEmpty { return value }
        return Bundle.main.bundleIdentifier ?? "com.dropthemasquerade.SoundGuard"
    }
}
