import Foundation
import Security

/// Install-and-go credentials: one persistent device id + one random API token in the Keychain.
/// Matches client-api per-device TOFU auth (Bearer token >= 16 chars + X-SG-Device-Id).
enum DeviceCredentialStore {
    private static let service = "com.dropthemasquerade.SoundGuard.device"
    private static let deviceAccount = "device_id"
    private static let tokenAccount = "device_api_token"

    /// Stable device id (UUID). Created once and kept across launches until the Keychain is wiped.
    static func deviceID() -> String {
        if let existing = get(deviceAccount), !existing.isEmpty { return existing }
        let created = UUID().uuidString
        set(created, for: deviceAccount)
        return created
    }

    /// Unique Bearer token for this install. Format `sg_dev_<uuid>` (>= 16 chars for server TOFU).
    /// Prefer this over an empty Secrets.xcconfig so a fresh install can sync immediately.
    static func apiToken() -> String {
        if let existing = get(tokenAccount), existing.count >= 16 { return existing }
        let created = "sg_dev_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        set(created, for: tokenAccount)
        return created
    }

    /// Masked form for Settings UI (never show the full token in screenshots).
    static func maskedToken() -> String {
        let token = apiToken()
        guard token.count > 12 else { return "••••" }
        return String(token.prefix(10)) + "…" + String(token.suffix(4))
    }

    private static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    @discardableResult
    private static func set(_ value: String, for account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
