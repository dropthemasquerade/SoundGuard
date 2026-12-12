import XCTest
@testable import SoundGuard

final class CloudReviewTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testNearMissIsHeldThenUploaded() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.observe(window(0.55), enabled: true, now: start)
        queue.observe(window(0.66, samples: [0.2, -0.2]), enabled: true, now: start.addingTimeInterval(5))
        XCTAssertEqual(queue.items.count, 1)
        XCTAssertEqual(queue.items[0].similarity, 0.66, accuracy: 0.0001)
        XCTAssertTrue(queue.claimUploads(now: start).isEmpty)
        let claimed = queue.claimUploads(now: start.addingTimeInterval(15))
        XCTAssertEqual(claimed.count, 1)
        XCTAssertEqual(claimed[0].samples, [0.2, -0.2])
    }

    func testStrongNearMissUploadsImmediatelyButNotTwiceInsideTheGap() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.observe(window(0.80), enabled: true, now: start)
        let first = queue.claimUploads(now: start)
        XCTAssertEqual(first.count, 1)
        queue.markUploaded(id: first[0].id, verdict: verdict(first[0].id, status: "pending"), now: start)
        queue.observe(window(0.90), enabled: true, now: start.addingTimeInterval(3))
        XCTAssertTrue(queue.claimUploads(now: start.addingTimeInterval(3)).isEmpty)
        XCTAssertEqual(queue.claimUploads(now: start.addingTimeInterval(8)).count, 1)
    }

    func testSilenceSpeechAndDisableDoNotQueue() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.observe(window(0.9, energy: 0.0001), enabled: true, now: start)
        queue.observe(window(0.49), enabled: true, now: start)
        queue.observe(window(0.61, speech: true), enabled: true, now: start)
        XCTAssertTrue(queue.items.isEmpty)
        queue.observe(window(0.62, speech: true), enabled: true, now: start)
        XCTAssertEqual(queue.items.count, 1)
        queue.observe(window(0.8), enabled: false, now: start)
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testUncheckedKindsAreDroppedBeforeUpload() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.retain([.electronic, .instrument])
        queue.observe(window(0.70, kind: .voice), enabled: true, now: start)
        queue.observe(window(0.70, kind: .animal), enabled: true, now: start)
        queue.observe(window(0.70, kind: .mechanical), enabled: true, now: start)
        XCTAssertTrue(queue.items.isEmpty)
        queue.observe(window(0.70, kind: .electronic), enabled: true, now: start)
        XCTAssertEqual(queue.items.count, 1)
        queue.observe(window(0.80, kind: .voice), enabled: true, now: start.addingTimeInterval(20))
        XCTAssertEqual(queue.items.count, 1)
        XCTAssertEqual(queue.items[0].kind, .electronic)
        queue.retain([.instrument])
        XCTAssertTrue(queue.items[0].consumed)
        XCTAssertTrue(queue.pendingAlarms(now: start.addingTimeInterval(700)).isEmpty)
    }

    func testKindLabels() {
        XCTAssertEqual(SoundKindClassifier.classify([SoundKindCue(speech: true)]), .voice)
        let tone = SoundKindCue(
            pitchHz: 220,
            pitchConfidence: 0.9,
            harmonicity: 0.7,
            flatness: 0.05,
            formantContrast: 0.8,
            flux: 0.02,
            fundamentalShare: 0.9,
            partialCount: 1
        )
        XCTAssertEqual(SoundKindClassifier.classify([tone]), .voice)
        XCTAssertEqual(SoundKindClassifier.classify([tone], allowVoice: false), .electronic)
        XCTAssertTrue(SoundKind.listenDefault.contains(.voice))
        XCTAssertEqual(SoundKind.listenDefault.count, 5)
        XCTAssertEqual(SoundKind.legacyListenDefaultRaw, "electronic,animal,mechanical,instrument")
        XCTAssertNotEqual(SoundKind.serialize(SoundKind.listenDefault), SoundKind.legacyListenDefaultRaw)
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(pitchHz: 880, pitchConfidence: 0.9, harmonicity: 0.8, flatness: 0.04, flux: 0.02, fundamentalShare: 0.9, partialCount: 1)
            ]),
            .electronic
        )
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(pitchHz: 500, pitchConfidence: 0.8, harmonicity: 0.6, flatness: 0.08, formantContrast: 0.1, flux: 0.1, fundamentalShare: 0.4, partialCount: 4),
                SoundKindCue(pitchHz: 800, pitchConfidence: 0.8, harmonicity: 0.6, flatness: 0.08, formantContrast: 0.1, flux: 0.1, fundamentalShare: 0.4, partialCount: 4)
            ]),
            .electronic
        )
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(pitchHz: 262, pitchConfidence: 0.8, harmonicity: 0.45, flatness: 0.1, formantContrast: 0.2, flux: 0.05, fundamentalShare: 0.3, partialCount: 5)
            ]),
            .instrument
        )
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(pitchHz: 1800, pitchConfidence: 0.7, harmonicity: 0.3, flatness: 0.12, flux: 0.1)
            ]),
            .animal
        )
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(harmonicity: 0.2, flatness: 0.2, flux: 0.3, entropy: 1.1, highShare: 0.2)
            ]),
            .animal
        )
        XCTAssertEqual(
            SoundKindClassifier.classify([
                SoundKindCue(harmonicity: 0.1, flatness: 0.4, entropy: 1.4, lowShare: 0.7)
            ]),
            .mechanical
        )
    }

    func testConfidentRejectionDropsAndUnsureAlarmsAtTenMinutes() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.observe(window(0.60), enabled: true, now: start)
        let id = queue.items[0].id
        queue.alarms(for: [verdict(id, status: "pending", match: false, confidence: 0.2)], now: start.addingTimeInterval(540))
        XCTAssertTrue(queue.pendingAlarms(now: start.addingTimeInterval(540)).isEmpty)
        XCTAssertEqual(queue.pendingAlarms(now: start.addingTimeInterval(600)).count, 1)

        var rejected = CloudReviewQueue(store: MemoryReviewStore())
        rejected.observe(window(0.60), enabled: true, now: start)
        let rejectedID = rejected.items[0].id
        rejected.alarms(for: [verdict(rejectedID, status: "drop", match: false, confidence: 0.9)], now: start)
        XCTAssertTrue(rejected.pendingAlarms(now: start.addingTimeInterval(700)).isEmpty)
        XCTAssertTrue(rejected.items[0].consumed)
    }

    func testMatchAlarmsOnceAndALocalHitSuppressesTheSameWindow() {
        var queue = CloudReviewQueue(store: MemoryReviewStore())
        queue.observe(window(0.58), enabled: true, now: start)
        let id = queue.items[0].id
        queue.alarms(for: [verdict(id, status: "alarm", match: true, confidence: 0.81)], now: start)
        XCTAssertEqual(queue.pendingAlarms(now: start).count, 1)
        queue.consume(id)
        XCTAssertTrue(queue.pendingAlarms(now: start.addingTimeInterval(700)).isEmpty)

        var local = CloudReviewQueue(store: MemoryReviewStore())
        local.observe(window(0.70), enabled: true, now: start)
        local.noteLocalAlarm(at: start.addingTimeInterval(2))
        XCTAssertTrue(local.items[0].consumed)
        local.observe(window(0.80), enabled: true, now: start.addingTimeInterval(3))
        XCTAssertEqual(local.pendingCount, 0)
    }

    func testQueueRestoresWithoutSamplesAndStillFailOpens() {
        let store = MemoryReviewStore()
        var queue = CloudReviewQueue(store: store)
        queue.observe(window(0.80), enabled: true, now: start)
        var restored = CloudReviewQueue(store: store)
        XCTAssertEqual(restored.items.count, 1)
        XCTAssertEqual(restored.items[0].targetName, "BEEP")
        XCTAssertTrue(restored.items[0].samples.isEmpty)
        XCTAssertTrue(restored.claimUploads(now: start.addingTimeInterval(20)).isEmpty)
        XCTAssertEqual(restored.pendingAlarms(now: start.addingTimeInterval(600)).count, 1)
    }

    func testReviewURLs() {
        XCTAssertEqual(
            CloudReviewURL.endpoint("http://192.168.1.10:8780", path: "clips")?.absoluteString,
            "http://192.168.1.10:8780/v1/clips"
        )
        XCTAssertEqual(
            CloudReviewURL.endpoint("http://192.168.1.10:8780/v1/", path: "reviews")?.absoluteString,
            "http://192.168.1.10:8780/v1/reviews"
        )
        XCTAssertNil(CloudReviewURL.endpoint("192.168.1.10:8780", path: "clips"))
    }

    func testCompressedClipRoundTripsToWav() {
        let samples = (0..<2_000).map { index in Float((index % 50) - 25) / 25 }
        let payload = ClipCompressor.payload(samples: samples)
        XCTAssertEqual(payload.codec, "zlib")
        XCTAssertEqual(payload.body.first, 0x78)
        let inflated = ClipCompressor.inflate(payload.body)
        XCTAssertEqual(inflated?.prefix(4), Data("RIFF".utf8))
        XCTAssertGreaterThan(inflated?.count ?? 0, 44)
    }

    func testCloudDetectionAlarmsOutsideTheWindowAndDoesNotStack() {
        var machine = AppStateMachine()
        _ = machine.handle(.permissionGranted)
        _ = machine.handle(.windowClosed)
        XCTAssertEqual(machine.state.phase, .outsideWindow)
        let late = AlarmSnapshot(id: UUID(), soundName: "BEEP", detectedAt: start, confidence: 0.7)
        let commands = machine.handle(.cloudDetected(late))
        XCTAssertEqual(machine.state.phase, .alarming)
        XCTAssertTrue(commands.contains(.startAlarm(late)))
        XCTAssertTrue(commands.contains(.persistDetection(late)))

        let extra = AlarmSnapshot(id: UUID(), soundName: "BEEP", detectedAt: start, confidence: 0.8)
        XCTAssertTrue(machine.handle(.cloudDetected(extra)).isEmpty)
        XCTAssertEqual(machine.state.activeAlarm?.id, late.id)
    }

    func testRestoredCloudReviewCanAlarmFromIdle() {
        var machine = AppStateMachine()
        let late = AlarmSnapshot(id: UUID(), soundName: "BEEP", detectedAt: start, confidence: 0.6)
        XCTAssertEqual(machine.handle(.cloudDetected(late)).contains(.startAlarm(late)), true)
        XCTAssertEqual(machine.state.phase, .alarming)
        XCTAssertTrue(machine.state.listeningBeforeAlarm)
    }

    private func window(
        _ score: Double,
        energy: Double = 0.01,
        speech: Bool = false,
        kind: SoundKind = .electronic,
        samples: [Float] = [0.1, -0.1]
    ) -> ReviewWindow {
        ReviewWindow(
            similarity: score,
            energy: energy,
            speech: speech,
            partialMatch: score,
            kind: kind,
            samples: samples,
            reference: CloudReference(
                name: "BEEP",
                duration: 0.4,
                pitchHz: 880,
                pitched: true,
                partials: [0.5, 0.2],
                harmonicity: 0.8
            )
        )
    }

    private func verdict(
        _ id: UUID,
        status: String,
        match: Bool? = nil,
        confidence: Double? = nil
    ) -> CloudVerdict {
        CloudVerdict(id: "server-\(id.uuidString)", clientID: id, status: status, match: match, confidence: confidence)
    }
}
