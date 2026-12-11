import Foundation
import CryptoKit

/// HMAC-SHA256 request signer that mirrors client-api internal/soundguard/auth.go
/// SignPayload: method \n path(+?rawquery) \n timestamp \n nonce \n hex(sha256(body)).
enum RequestSigner {
    static let headerBundleID = "X-SG-Bundle-Id"
    static let headerDeviceID = "X-SG-Device-Id"
    static let headerTimestamp = "X-SG-Timestamp"
    static let headerNonce = "X-SG-Nonce"
    static let headerSignature = "X-SG-Signature"

    static func hexSHA256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Lowercase hex HMAC-SHA256 digest over the canonical payload.
    static func signature(secret: String,
                          method: String,
                          path: String,
                          timestamp: String,
                          nonce: String,
                          body: Data) -> String {
        let payload = [method, path, timestamp, nonce, hexSHA256(body)].joined(separator: "\n")
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// RFC3339 (no fractional seconds) to match Go time.Parse(time.RFC3339, ...).
    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// 8..128 char unique nonce for server-side anti-replay.
    static func nonce() -> String {
        UUID().uuidString + String(UUID().uuidString.prefix(8))
    }
}
