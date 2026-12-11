import Foundation
import XCTest
@testable import SoundGuard

final class ChunkPlannerTests: XCTestCase {
    func testChunkCount() {
        XCTAssertEqual(ChunkPlanner.chunkCount(totalSize: 0, chunkSize: 128), 0)
        XCTAssertEqual(ChunkPlanner.chunkCount(totalSize: 100, chunkSize: 128), 1)
        XCTAssertEqual(ChunkPlanner.chunkCount(totalSize: 128, chunkSize: 128), 1)
        XCTAssertEqual(ChunkPlanner.chunkCount(totalSize: 129, chunkSize: 128), 2)
        XCTAssertEqual(ChunkPlanner.chunkCount(totalSize: 1024 * 1024, chunkSize: 128 * 1024), 8)
    }

    func testRange() {
        XCTAssertEqual(ChunkPlanner.range(index: 0, chunkSize: 100, totalSize: 250), 0..<100)
        XCTAssertEqual(ChunkPlanner.range(index: 1, chunkSize: 100, totalSize: 250), 100..<200)
        XCTAssertEqual(ChunkPlanner.range(index: 2, chunkSize: 100, totalSize: 250), 200..<250)
        XCTAssertEqual(ChunkPlanner.range(index: 5, chunkSize: 100, totalSize: 250), 250..<250)
    }

    func testMissing() {
        XCTAssertEqual(ChunkPlanner.missing(received: [], total: 4), [0, 1, 2, 3])
        XCTAssertEqual(ChunkPlanner.missing(received: [0, 2], total: 4), [1, 3])
        XCTAssertEqual(ChunkPlanner.missing(received: [0, 1, 2, 3], total: 4), [])
        XCTAssertEqual(ChunkPlanner.missing(received: [3, 1, 0, 2], total: 4), [])
    }

    func testWeakVsNormal() {
        XCTAssertEqual(ChunkPlanner.chunkSize(constrained: true), 64 * 1024)
        XCTAssertEqual(ChunkPlanner.chunkSize(constrained: false), 128 * 1024)
    }

    func testBackoffCap() {
        XCTAssertEqual(ChunkPlanner.backoff(attempt: 0), 0.5)
        XCTAssertEqual(ChunkPlanner.backoff(attempt: 1), 1.0)
        XCTAssertEqual(ChunkPlanner.backoff(attempt: 2), 2.0)
        XCTAssertLessThanOrEqual(ChunkPlanner.backoff(attempt: 20), 20)
    }
}
