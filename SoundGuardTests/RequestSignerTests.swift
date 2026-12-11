import CryptoKit
import Foundation
import XCTest
@testable import SoundGuard

final class RequestSignerTests: XCTestCase {
    func testHexSHA256Empty() {
        // SHA256("") = e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        let empty = RequestSigner.hexSHA256(Data())
        XCTAssertEqual(empty, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testSignatureMatchesGoContract() {
        // Mirrors client-api internal/soundguard SignPayload formula:
        // METHOD\npath\ntimestamp\nnonce\nhex(sha256(body))
        let secret = "test-signing-secret"
        let method = "GET"
        let path = "/v1/hlj/client/soundguard/ping"
        let timestamp = "2026-12-12T00:10:00Z"
        let nonce = "nonce-abc-12345"
        let body = Data()

        let got = RequestSigner.signature(
            secret: secret, method: method, path: path,
            timestamp: timestamp, nonce: nonce, body: body
        )

        // Independently compute expected
        let bodyHash = RequestSigner.hexSHA256(body)
        let payload = [method, path, timestamp, nonce, bodyHash].joined(separator: "\n")
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        let expect = mac.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(got, expect)
        XCTAssertEqual(got.count, 64)
        XCTAssertEqual(got, got.lowercased())
    }

    func testSignatureIncludesQuery() {
        let a = RequestSigner.signature(
            secret: "s", method: "GET",
            path: "/v1/hlj/client/soundguard/records?device_id=abc&range=%5B0%2C49%5D",
            timestamp: "2026-12-12T00:10:00Z", nonce: "n1-abcdef", body: Data()
        )
        let b = RequestSigner.signature(
            secret: "s", method: "GET",
            path: "/v1/hlj/client/soundguard/records",
            timestamp: "2026-12-12T00:10:00Z", nonce: "n1-abcdef", body: Data()
        )
        XCTAssertNotEqual(a, b)
    }

    func testBodyChangesSignature() {
        let a = RequestSigner.signature(
            secret: "s", method: "POST", path: "/x",
            timestamp: "t", nonce: "n12345678", body: Data("{\"a\":1}".utf8)
        )
        let b = RequestSigner.signature(
            secret: "s", method: "POST", path: "/x",
            timestamp: "t", nonce: "n12345678", body: Data("{\"a\":2}".utf8)
        )
        XCTAssertNotEqual(a, b)
    }

    func testNonceLength() {
        let n = RequestSigner.nonce()
        XCTAssertGreaterThanOrEqual(n.count, 8)
        XCTAssertLessThanOrEqual(n.count, 128)
        XCTAssertNotEqual(RequestSigner.nonce(), RequestSigner.nonce())
    }
}
