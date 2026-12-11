import Foundation
import XCTest
@testable import SoundGuard

final class SecretsConfigTests: XCTestCase {
    func testDefaultBackendURL() {
        XCTAssertEqual(
            SoundGuardSecrets.defaultBackendURL,
            "https://admin.huangliji.tech/v1/hlj/client"
        )
    }

    func testNormalizedBaseAppendsPrefix() {
        XCTAssertEqual(
            SoundGuardAPI.normalizedBase("https://admin.huangliji.tech"),
            "https://admin.huangliji.tech/v1/hlj/client"
        )
        XCTAssertEqual(
            SoundGuardAPI.normalizedBase("https://admin.huangliji.tech/v1/hlj/client/"),
            "https://admin.huangliji.tech/v1/hlj/client"
        )
        XCTAssertEqual(
            SoundGuardAPI.normalizedBase(""),
            "https://admin.huangliji.tech/v1/hlj/client"
        )
    }

    /// .xcconfig treats "//" as a comment, so an unescaped https:// URL becomes "https:".
    /// Those truncated values must fall back to the production gateway (t382u).
    func testTruncatedXcconfigURLFallsBack() {
        XCTAssertFalse(SoundGuardSecrets.isValidBackendURL("https:"))
        XCTAssertFalse(SoundGuardSecrets.isValidBackendURL("http:"))
        XCTAssertFalse(SoundGuardSecrets.isValidBackendURL("https:/"))
        XCTAssertFalse(SoundGuardSecrets.isValidBackendURL("https:///v1/hlj/client"))
        XCTAssertFalse(SoundGuardSecrets.isValidBackendURL(""))

        XCTAssertEqual(
            SoundGuardSecrets.sanitizeBackendURL("https:"),
            SoundGuardSecrets.defaultBackendURL
        )
        XCTAssertEqual(
            SoundGuardSecrets.sanitizeBackendURL("http:"),
            SoundGuardSecrets.defaultBackendURL
        )
        XCTAssertEqual(
            SoundGuardAPI.normalizedBase("https:"),
            SoundGuardSecrets.defaultBackendURL
        )
        XCTAssertEqual(
            SoundGuardAPI.normalizedBase("http:"),
            SoundGuardSecrets.defaultBackendURL
        )

        // Valid URLs are preserved.
        XCTAssertTrue(SoundGuardSecrets.isValidBackendURL("https://admin.huangliji.tech/v1/hlj/client"))
        XCTAssertEqual(
            SoundGuardSecrets.sanitizeBackendURL("https://admin.huangliji.tech/v1/hlj/client"),
            "https://admin.huangliji.tech/v1/hlj/client"
        )
    }

    func testRequestBuildsSignedHeaders() throws {
        let config = BackendConfig(
            baseURL: "https://admin.huangliji.tech/v1/hlj/client",
            token: "tok",
            signingSecret: "sec",
            bundleID: "com.dropthemasquerade.SoundGuard",
            deviceID: "dev-1",
            enabled: true
        )
        let body = SoundGuardAPI.jsonBody(["a": 1])
        let req = try XCTUnwrap(SoundGuardAPI.request(
            config: config, method: "POST", path: "soundguard/text", body: body
        ))
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(req.value(forHTTPHeaderField: RequestSigner.headerBundleID), "com.dropthemasquerade.SoundGuard")
        XCTAssertEqual(req.value(forHTTPHeaderField: RequestSigner.headerDeviceID), "dev-1")
        XCTAssertFalse((req.value(forHTTPHeaderField: RequestSigner.headerTimestamp) ?? "").isEmpty)
        XCTAssertFalse((req.value(forHTTPHeaderField: RequestSigner.headerNonce) ?? "").isEmpty)
        let sig = try XCTUnwrap(req.value(forHTTPHeaderField: RequestSigner.headerSignature))
        XCTAssertEqual(sig.count, 64)
        XCTAssertEqual(sig, sig.lowercased())
    }

    func testRequestOmitsSignatureWithoutSecret() throws {
        let config = BackendConfig(
            baseURL: "https://admin.huangliji.tech/v1/hlj/client",
            token: "tok", signingSecret: "", bundleID: "b", deviceID: "d", enabled: true
        )
        let req = try XCTUnwrap(SoundGuardAPI.request(
            config: config, method: "GET", path: "soundguard/ping"
        ))
        XCTAssertNil(req.value(forHTTPHeaderField: RequestSigner.headerSignature))
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }
}
