import Foundation
import XCTest
@testable import SoundGuard

final class SpeechLogEntryTests: XCTestCase {
    func testAudioOnlyPlaceholderAndPlainTranscript() {
        let entry = SpeechLogEntry(
            id: UUID(),
            startedAt: Date(),
            endedAt: Date(),
            locale: "zh-CN",
            speakerCount: 1,
            turns: [DialogueTurn(speaker: 1, text: SpeechLogEntry.audioOnlyPlaceholder, start: 0, end: 1)],
            uploadState: "pending",
            audioSaved: true
        )
        XCTAssertTrue(entry.isAudioOnly)
        XCTAssertEqual(entry.plainTranscript, "")
        XCTAssertEqual(entry.text, SpeechLogEntry.audioOnlyPlaceholder)
    }

    func testPlainTranscriptKeepsRealWords() {
        let entry = SpeechLogEntry(
            id: UUID(),
            startedAt: Date(),
            endedAt: Date(),
            locale: "zh-CN",
            speakerCount: 1,
            turns: [DialogueTurn(speaker: 1, text: "你好", start: 0, end: 0.5)],
            uploadState: "pending"
        )
        XCTAssertFalse(entry.isAudioOnly)
        XCTAssertEqual(entry.plainTranscript, "你好")
    }

    func testResolveSecretFallsBackToBundled() {
        XCTAssertEqual(SettingsStore.resolveSecret("", bundled: "bundled-token"), "bundled-token")
        XCTAssertEqual(SettingsStore.resolveSecret("   ", bundled: "bundled-token"), "bundled-token")
        XCTAssertEqual(SettingsStore.resolveSecret("user-token", bundled: "bundled-token"), "user-token")
    }

    func testEffectiveTokenFallsBackToDeviceWhenManualEmpty() {
        // Mirror SettingsStore.effectiveAPIToken: empty manual → device token.
        let manual = SettingsStore.resolveSecret("", bundled: "")
        XCTAssertTrue(manual.isEmpty)
        let device = DeviceCredentialStore.apiToken()
        XCTAssertFalse(device.isEmpty)
        XCTAssertTrue(device.hasPrefix("sg_dev_"))
    }
}