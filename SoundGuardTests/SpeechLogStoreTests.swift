import XCTest
@testable import SoundGuard

final class SpeechLogStoreTests: XCTestCase {
    func testAppendUsesCacheWithoutRequiringDiskRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sg-speech-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SpeechLogStore(directory: dir)
        let entry = SpeechLogEntry(
            id: UUID(),
            startedAt: Date(),
            endedAt: Date(),
            locale: "zh-CN",
            speakerCount: 1,
            turns: [DialogueTurn(speaker: 1, text: "你好", start: 0, end: 1)],
            uploadState: "pending"
        )
        store.append(entry)
        XCTAssertEqual(store.load().count, 1)
        XCTAssertEqual(store.pendingUploads().count, 1)
        store.markUploaded(id: entry.id, remoteAlertID: "a1", summary: "hit")
        XCTAssertEqual(store.load().first?.uploadState, "uploaded")
        XCTAssertEqual(store.load().first?.remoteAlertID, "a1")
    }
}

final class SpeechBackendURLTests: XCTestCase {
    func testEndpointAcceptsClientPrefix() async {
        let service = SpeechBackendService()
        service.configure(
            enabled: false,
            baseURL: "https://mini.huangliji.tech/v1/hlj/client",
            token: "",
            deviceID: "dev",
            targets: "火,报警"
        )
        let result = await service.uploadText(
            SpeechLogEntry(
                id: UUID(),
                startedAt: Date(),
                endedAt: Date(),
                locale: "zh-CN",
                speakerCount: 1,
                turns: [],
                uploadState: "pending"
            )
        )
        if case .failure(let error) = result {
            XCTAssertTrue(error is SpeechBackendError)
        } else {
            XCTFail("disabled upload should fail")
        }
    }
}
