import Foundation
import XCTest
@testable import SoundGuard

/// Stubs the network so the full enqueue -> chunked upload chain runs without a real server.
final class StubUploadProtocol: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var failStatus: Int?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let path = request.url?.path ?? ""
        var status = 200
        var body = "{}"
        if let fail = Self.failStatus {
            status = fail
            body = "{\"error\":\"unauthorized\"}"
        } else if path.hasSuffix("/uploads/init") {
            body = "{\"data\":{\"upload_id\":\"up-1\"}}"
        } else if path.contains("/chunks/") {
            body = "{\"data\":{\"received_chunks\":[0]}}"
        } else if path.hasSuffix("/complete") {
            body = "{\"data\":{\"status\":\"complete\"}}"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class SyncUploadChainTests: XCTestCase {
    private func makeCenter() -> (SyncCenter, SettingsStore, URL) {
        let suite = UserDefaults(suiteName: "sg-test-" + UUID().uuidString)!
        let settings = SettingsStore(defaults: suite)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sg-chain-" + UUID().uuidString, isDirectory: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubUploadProtocol.self]
        let center = SyncCenter(settings: settings, queue: PendingUploadQueue(directory: dir), session: URLSession(configuration: config))
        return (center, settings, dir)
    }

    override func setUp() {
        StubUploadProtocol.requests = []
        StubUploadProtocol.failStatus = nil
    }

    func testNoManualTokenStillHasCredentialsAndUploadsWithDeviceHeaders() async throws {
        let (center, settings, dir) = makeCenter()
        defer { try? FileManager.default.removeItem(at: dir) }
        settings.speechBackendToken = ""
        settings.signingSecret = ""
        let config = center.currentConfig()
        XCTAssertTrue(config.hasCredentials)
        XCTAssertTrue(config.token.hasPrefix("sg_dev_"))
        XCTAssertFalse(config.signsRequests)

        var uploaded: [String] = []
        center.onUploaded = { uploaded.append($0) }
        let id = UUID().uuidString
        let samples = (0..<16_000).map { 0.3 * sin(Float($0) * 0.1) }
        let outcome = await center.enqueueAudio(samples: samples, wav: nil, transcript: "", clientRecordID: id)

        XCTAssertEqual(outcome, .uploaded)
        XCTAssertEqual(uploaded, [id])
        XCTAssertEqual(center.pendingCount, 0)
        let paths = StubUploadProtocol.requests.compactMap { $0.url?.path }
        XCTAssertTrue(paths.contains { $0.hasSuffix("/soundguard/uploads/init") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("/uploads/up-1/chunks/0") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("/uploads/up-1/complete") })
        for request in StubUploadProtocol.requests {
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            XCTAssertTrue(auth.hasPrefix("Bearer sg_dev_"), auth)
            XCTAssertGreaterThanOrEqual(auth.count - "Bearer ".count, 16)
            XCTAssertEqual(request.value(forHTTPHeaderField: RequestSigner.headerDeviceID), settings.cloudDeviceID)
            XCTAssertFalse((request.value(forHTTPHeaderField: RequestSigner.headerBundleID) ?? "").isEmpty)
            XCTAssertNil(request.value(forHTTPHeaderField: RequestSigner.headerSignature))
        }
    }

    func testFailedUploadStaysQueuedAndExposesHTTPError() async throws {
        let (center, _, dir) = makeCenter()
        defer { try? FileManager.default.removeItem(at: dir) }
        StubUploadProtocol.failStatus = 401
        let samples = (0..<16_000).map { 0.3 * sin(Float($0) * 0.1) }
        let outcome = await center.enqueueAudio(samples: samples, transcript: "", clientRecordID: UUID().uuidString)
        XCTAssertEqual(outcome, .queued)
        XCTAssertEqual(center.pendingCount, 1)
        let message = try XCTUnwrap(center.lastError)
        XCTAssertTrue(message.contains("401"), message)
        XCTAssertTrue(message.contains("unauthorized"), message)
    }

    func testServerMessageParsesErrorBody() {
        XCTAssertEqual(ChunkedAudioUploader.serverMessage(Data("{\"error\":\"device revoked\"}".utf8)), "device revoked")
        XCTAssertEqual(ChunkedAudioUploader.serverMessage(Data("plain text".utf8)), "plain text")
    }
}
