import Foundation
import XCTest
@testable import SoundGuard

final class PendingUploadQueueTests: XCTestCase {
    func testEnqueuePersistAndRemove() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-queue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = PendingUploadQueue(directory: dir)

        let id = UUID().uuidString
        let tag = LocationTag(name: "客厅", latitude: 35.66, longitude: 139.70, source: "manual")
        let item = PendingUpload(
            clientRecordID: id, kind: .audio, capturedAt: Date(), createdAt: Date(),
            transcript: "你好", targets: "火警", locale: "zh-CN", location: tag,
            deviceName: "iPhone", deviceModel: "iPhone16,2", deviceSource: "iPhone / iPhone16,2",
            audioFileName: nil, attempts: 0
        )
        await queue.enqueue(item)
        let all = await queue.all()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all[0].clientRecordID, id)
        XCTAssertEqual(all[0].location.name, "客厅")
        XCTAssertEqual(all[0].location.source, "manual")
        let countAfterEnqueue = await queue.count()
        XCTAssertEqual(countAfterEnqueue, 1)

        await queue.markAttempt(id)
        let after = await queue.all()
        XCTAssertEqual(after[0].attempts, 1)

        await queue.remove(id)
        let countAfterRemove = await queue.count()
        XCTAssertEqual(countAfterRemove, 0)
    }

    func testStageAudioSurvives() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-queue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = PendingUploadQueue(directory: dir)
        let id = UUID().uuidString
        let name = await queue.stageAudio(Data("RIFF".utf8), clientRecordID: id)
        XCTAssertEqual(name, id + ".wav")
        let item = PendingUpload(
            clientRecordID: id, kind: .audio, capturedAt: Date(), createdAt: Date(),
            transcript: "", targets: "", locale: "zh-CN", location: .none,
            deviceName: "", deviceModel: "", deviceSource: "",
            audioFileName: name, attempts: 0
        )
        await queue.enqueue(item)
        let data = await queue.audioData(for: item)
        XCTAssertEqual(data, Data("RIFF".utf8))
    }

    func testLocationApplyContractFields() {
        var body: [String: Any] = [:]
        let tag = LocationTag(name: "前门", latitude: 35.6, longitude: 139.7, source: "gps")
        tag.apply(to: &body)
        XCTAssertEqual(body["location_name"] as? String, "前门")
        XCTAssertEqual(body["location_source"] as? String, "gps")
        XCTAssertEqual(body["latitude"] as? Double, 35.6)
        XCTAssertEqual(body["longitude"] as? Double, 139.7)
        XCTAssertNotNil(body["location"] as? [String: Any])

        var empty: [String: Any] = [:]
        LocationTag.none.apply(to: &empty)
        XCTAssertTrue(empty.isEmpty, "empty location must omit fields so the server can fall back to device_default")
    }
}
