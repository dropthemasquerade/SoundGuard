import Foundation
import XCTest
@testable import SoundGuard

final class WaveFileTests: XCTestCase {
    private func tone(count: Int, amplitude: Float) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * 0.1) }
    }

    func testHeaderIsValidPCM16Mono16k() throws {
        let samples = tone(count: 16_000, amplitude: 0.5)
        let data = WaveFile.encode(samples: samples)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: data.subdata(in: 8..<12), as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: data.subdata(in: 12..<16), as: UTF8.self), "fmt ")
        XCTAssertEqual(String(decoding: data.subdata(in: 36..<40), as: UTF8.self), "data")
        let header = try XCTUnwrap(WaveFile.parseHeader(data))
        XCTAssertEqual(header.channels, 1)
        XCTAssertEqual(header.sampleRate, 16_000)
        XCTAssertEqual(header.bitsPerSample, 16)
        XCTAssertEqual(header.dataSize, 32_000)
        XCTAssertEqual(data.count, 44 + 32_000)
        XCTAssertEqual(header.sampleCount, 16_000)
    }

    func testRoundTripKeepsSamples() throws {
        let samples = tone(count: 8_000, amplitude: 0.4)
        let decoded = try XCTUnwrap(WaveFile.decodeSamples(WaveFile.encode(samples: samples)))
        XCTAssertEqual(decoded.count, samples.count)
        XCTAssertEqual(decoded[1234], samples[1234], accuracy: 0.001)
    }

    func testTruncatedOrGarbageIsRejected() {
        XCTAssertNil(WaveFile.parseHeader(Data()))
        XCTAssertNil(WaveFile.parseHeader(Data(repeating: 0, count: 100)))
        var data = WaveFile.encode(samples: tone(count: 4_800, amplitude: 0.5))
        data.removeLast(100)
        XCTAssertNil(WaveFile.parseHeader(data))
    }

    func testQuietCaptureIsNormalizedAndSilenceIsRejected() throws {
        // Room-level speech (~-60 dBFS) used to be saved as an inaudible WAV (t394u).
        let quiet = tone(count: 16_000, amplitude: 0.002)
        let boosted = SpeechClipStore.normalized(quiet)
        XCTAssertGreaterThan(SpeechClipStore.peak(of: boosted), 0.5)
        XCTAssertLessThanOrEqual(SpeechClipStore.peak(of: boosted), 1.0)

        let loud = tone(count: 16_000, amplitude: 0.9)
        XCTAssertEqual(SpeechClipStore.normalized(loud), loud)

        let id = UUID()
        defer { SpeechClipStore.delete(id) }
        XCTAssertTrue(SpeechClipStore.save(samples: quiet, id: id))
        let wav = try XCTUnwrap(SpeechClipStore.loadWAV(id))
        let decoded = try XCTUnwrap(WaveFile.decodeSamples(wav))
        XCTAssertEqual(decoded.count, quiet.count)
        XCTAssertGreaterThan(SpeechClipStore.peak(of: decoded), 0.5)
        XCTAssertTrue(SpeechClipStore.exists(id))

        let silentID = UUID()
        defer { SpeechClipStore.delete(silentID) }
        XCTAssertFalse(SpeechClipStore.save(samples: Array(repeating: 0, count: 16_000), id: silentID))
        XCTAssertFalse(SpeechClipStore.exists(silentID))
        XCTAssertFalse(SpeechClipStore.save(samples: tone(count: 100, amplitude: 0.5), id: UUID()))
    }

    func testEnsureAudibleBoostsLegacyQuietClip() throws {
        let id = UUID()
        defer { SpeechClipStore.delete(id) }
        // Simulate a clip saved by the old build: raw, un-normalized, very quiet.
        try WaveFile.write(samples: tone(count: 16_000, amplitude: 0.003), to: SpeechClipStore.url(for: id))
        XCTAssertTrue(SpeechClipStore.ensureAudible(id))
        let decoded = try XCTUnwrap(WaveFile.decodeSamples(try XCTUnwrap(SpeechClipStore.loadWAV(id))))
        XCTAssertGreaterThan(SpeechClipStore.peak(of: decoded), 0.5)
    }
}
