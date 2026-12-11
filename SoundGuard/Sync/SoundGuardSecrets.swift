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

    /// Bundled default backend URL, falling back to the production gateway.
    static var bundledBackendURL: String {
        let value = info("SGBackendURL")
        return value.isEmpty ? defaultBackendURL : value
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
