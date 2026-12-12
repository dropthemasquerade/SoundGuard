import XCTest
@testable import SoundGuard

final class DialogueSegmenterTests: XCTestCase {
    func testMandarinIsTriedBeforeThePhoneLanguage() {
        let locales = DialogueTranscriber.recognitionLocales(current: Locale(identifier: "en-US"))
        let codes = locales.map { $0.identifier(.bcp47) }
        XCTAssertEqual(codes.first, Locale(identifier: "zh-CN").identifier(.bcp47))
        XCTAssertLessThan(codes.firstIndex(of: codes[0]) ?? 0, codes.firstIndex(of: "en-US") ?? -1)
        XCTAssertEqual(codes.last, "en-US")
    }

    func testTwoPitchesBecomeTwoSpeakers() {
        let frames = speech(from: 0, to: 1.0, pitch: 110) + speech(from: 1.3, to: 2.3, pitch: 220)
        let words = [
            TimedWord(text: "hello", start: 0.1, duration: 0.4),
            TimedWord(text: "there", start: 0.6, duration: 0.3),
            TimedWord(text: "你好", start: 1.5, duration: 0.4)
        ]
        let turns = DialogueSegmenter.turns(frames: frames, words: words)
        XCTAssertEqual(DialogueSegmenter.speakerCount(frames: frames), 2)
        XCTAssertEqual(turns.map(\.speaker), [1, 2])
        XCTAssertEqual(turns.map(\.text), ["hello there", "你好"])
    }

    func testClosePitchesStayOneSpeakerAndALongGapSplitsTurns() {
        let frames = speech(from: 0, to: 0.4, pitch: 140) + speech(from: 1.2, to: 1.6, pitch: 152)
        let words = [
            TimedWord(text: "one", start: 0.05, duration: 0.2),
            TimedWord(text: "two", start: 1.3, duration: 0.2)
        ]
        let turns = DialogueSegmenter.turns(frames: frames, words: words)
        XCTAssertEqual(DialogueSegmenter.speakerCount(frames: frames), 1)
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns.map(\.speaker), [1, 1])
    }

    func testChineseWordsJoinWithoutASpace() {
        let frames = speech(from: 0, to: 1.0, pitch: 180)
        let words = [
            TimedWord(text: "你", start: 0.1, duration: 0.2),
            TimedWord(text: "好", start: 0.4, duration: 0.2)
        ]
        let turns = DialogueSegmenter.turns(frames: frames, words: words)
        XCTAssertEqual(turns.map(\.text), ["你好"])
    }

    func testAFifthVoiceJoinsTheNearestOfFour() {
        let frames = speech(from: 0.0, to: 0.4, pitch: 80)
            + speech(from: 0.9, to: 1.3, pitch: 120)
            + speech(from: 1.8, to: 2.2, pitch: 180)
            + speech(from: 2.7, to: 3.1, pitch: 270)
            + speech(from: 3.6, to: 4.0, pitch: 400)
        let words = [80.0, 120, 180, 270, 400].enumerated().map { index, _ in
            TimedWord(text: "w\(index)", start: Double(index) * 0.9 + 0.1, duration: 0.15)
        }
        let turns = DialogueSegmenter.turns(frames: frames, words: words)
        XCTAssertEqual(DialogueSegmenter.speakerCount(frames: frames), 4)
        XCTAssertEqual(turns.map(\.speaker), [1, 2, 3, 4, 4])
    }

    func testAPauseDoesNotSaveAndFiveSecondsDoes() {
        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        let hopsPerSegment = 500 // 5.0s * 16kHz / hop 160
        let speech = chunk(start: 0, hops: 80, speech: true, pitch: 120)
        XCTAssertTrue(recorder.append(chunk: speech.samples, frames: speech.frames, streamTime: 0, now: Date(timeIntervalSince1970: 20)).isEmpty)
        let pause = chunk(start: 0.8, hops: 130, speech: false, pitch: 0)
        XCTAssertTrue(recorder.append(chunk: pause.samples, frames: pause.frames, streamTime: 0.8, now: Date(timeIntervalSince1970: 22)).isEmpty)
        let rest = chunk(start: 2.1, hops: hopsPerSegment - 80 - 130, speech: false, pitch: 0)
        let clips = recorder.append(chunk: rest.samples, frames: rest.frames, streamTime: 2.1, now: Date(timeIntervalSince1970: 25))
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(clips[0].samples.count, hopsPerSegment * 160)
        XCTAssertEqual(clips[0].frames.filter(\.speech).count, 80)
        XCTAssertEqual(clips[0].frames.first?.time ?? -1, 0, accuracy: 0.02)
    }

    func testHostTimeJumpStillStoresTheClip() {
        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        let hopsPerSegment = 500
        let spoken = chunk(start: 0, hops: 80, speech: true, pitch: 160)
        XCTAssertTrue(recorder.append(chunk: spoken.samples, frames: spoken.frames, streamTime: 10_000, now: Date(timeIntervalSince1970: 1)).isEmpty)
        let quiet = chunk(start: 0.8, hops: hopsPerSegment - 80, speech: false, pitch: 0)
        let clips = recorder.append(chunk: quiet.samples, frames: quiet.frames, streamTime: 80_000, now: Date(timeIntervalSince1970: 6))
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(clips[0].samples.count, hopsPerSegment * 160)
        XCTAssertEqual(clips[0].frames.filter(\.speech).count, 80)
    }

    func testOneVoicedFrameDoesNotBlockTheSlice() {
        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        let hopsPerSegment = 500
        let spoken = chunk(start: 0, hops: 50, speech: true, pitch: 160)
        XCTAssertTrue(recorder.append(chunk: spoken.samples, frames: spoken.frames, streamTime: 0, now: Date(timeIntervalSince1970: 1)).isEmpty)
        var quiet = chunk(start: 0.5, hops: hopsPerSegment - 50, speech: false, pitch: 0)
        quiet.frames[20].speech = true
        quiet.frames[20].energy = 0.02
        quiet.frames[20].pitchHz = 160
        quiet.frames[20].pitchConfidence = 0.9
        let clips = recorder.append(chunk: quiet.samples, frames: quiet.frames, streamTime: 0.5, now: Date(timeIntervalSince1970: 6))
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(clips[0].frames.filter(\.speech).count, 51)
    }

    func testEnergySoundIsHeardEvenWithoutFormantSpeech() {
        let voice = AudioFrameFeatures(
            mfcc: [], energy: 0.02, timestamp: 0, pitchHz: 180, pitchConfidence: 0.8,
            harmonicity: 0.4, partials: [], spectralFlux: 0.08, spectralFlatness: 0.2,
            formantContrast: 0.45, bandEntropy: 1.2, speech: false
        )
        let tone = AudioFrameFeatures(
            mfcc: [], energy: 0.02, timestamp: 0, pitchHz: 440, pitchConfidence: 0.95,
            harmonicity: 0.9, partials: [], spectralFlux: 0.01, spectralFlatness: 0.05,
            formantContrast: 0.1, bandEntropy: 0.4, speech: false
        )
        let silent = AudioFrameFeatures(
            mfcc: [], energy: 0.0001, timestamp: 0, pitchHz: 0, pitchConfidence: 0,
            harmonicity: 0, partials: [], spectralFlux: 0, spectralFlatness: 0.1,
            formantContrast: 0, bandEntropy: 0, speech: false
        )
        XCTAssertTrue(SpeechCollect.heard(voice))
        XCTAssertTrue(SpeechCollect.heard(tone))
        XCTAssertFalse(SpeechCollect.heard(silent))

        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        let hopsPerSegment = 500
        var frames: [AudioFrameFeatures] = []
        for index in 0..<80 {
            var frame = tone
            frame.timestamp = Double(index) * 0.01
            frames.append(frame)
        }
        XCTAssertTrue(recorder.append(chunk: Array(repeating: Float(0.01), count: 80 * 160), frames: frames, streamTime: 0, now: Date(timeIntervalSince1970: 1)).isEmpty)
        let quiet = chunk(start: 0.8, hops: hopsPerSegment - 80, speech: false, pitch: 0)
        let clips = recorder.append(chunk: quiet.samples, frames: quiet.frames, streamTime: 0.8, now: Date(timeIntervalSince1970: 6))
        XCTAssertEqual(clips.first?.frames.filter(\.speech).count, 80)
    }

    func testStoppingListeningStoresAnOpenConversation() {
        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        let spoken = chunk(start: 0, hops: 80, speech: true, pitch: 140)
        XCTAssertTrue(recorder.append(chunk: spoken.samples, frames: spoken.frames, streamTime: 0, now: Date(timeIntervalSince1970: 1)).isEmpty)
        let clip = recorder.finish(now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(clip?.frames.filter(\.speech).count, 80)
        XCTAssertNil(recorder.finish(now: Date(timeIntervalSince1970: 3)))
    }

    func testEnsureEnabledSurvivesBufferWipe() {
        var recorder = ConversationRecorder()
        recorder.setEnabled(true)
        recorder.reset()
        recorder.ensureEnabled()
        XCTAssertTrue(recorder.enabled)
        let hopsPerSegment = 500
        let spoken = chunk(start: 0, hops: 80, speech: true, pitch: 140)
        XCTAssertTrue(recorder.append(chunk: spoken.samples, frames: spoken.frames, streamTime: 0, now: Date(timeIntervalSince1970: 1)).isEmpty)
        let quiet = chunk(start: 0.8, hops: hopsPerSegment - 80, speech: false, pitch: 0)
        let clips = recorder.append(chunk: quiet.samples, frames: quiet.frames, streamTime: 0.8, now: Date(timeIntervalSince1970: 6))
        XCTAssertEqual(clips.count, 1)
    }

    func testSpeechLogKeepsTheNewestAndThePendingQueue() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpeechLogStore(directory: directory)
        let oldest = entry("first")
        store.append(oldest)
        store.append(entry("second"))
        XCTAssertEqual(store.load().map(\.locale), ["second", "first"])
        XCTAssertEqual(store.pendingUploads().count, 2)
        store.flush()
        let log = try String(contentsOf: directory.appendingPathComponent("dialogue.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("SPEAKER 1  0.0-0.4s  first"))
        for index in 0..<SpeechLogStore.maxEntries {
            store.append(entry("n\(index)"))
        }
        let loaded = store.load()
        XCTAssertEqual(loaded.count, SpeechLogStore.maxEntries)
        XCTAssertFalse(loaded.contains { $0.locale == "first" })
        store.clear()
        XCTAssertTrue(store.load().isEmpty)
    }

    private func entry(_ text: String) -> SpeechLogEntry {
        SpeechLogEntry(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_001),
            locale: text,
            speakerCount: 1,
            turns: [DialogueTurn(speaker: 1, text: text, start: 0, end: 0.4)],
            uploadState: "pending"
        )
    }

    private func speech(from start: Double, to end: Double, pitch: Double) -> [DialogueFrame] {
        var frames: [DialogueFrame] = []
        var time = start
        while time < end {
            frames.append(DialogueFrame(time: time, energy: 0.02, pitchHz: pitch, pitchConfidence: 0.9, speech: true))
            time += 0.05
        }
        return frames
    }

    private func chunk(start: Double, hops: Int, speech: Bool, pitch: Double) -> (samples: [Float], frames: [AudioFrameFeatures]) {
        var frames: [AudioFrameFeatures] = []
        for index in 0..<hops {
            frames.append(AudioFrameFeatures(
                mfcc: [],
                energy: speech ? 0.02 : 0.0001,
                timestamp: start + Double(index) * 0.01,
                pitchHz: Float(pitch),
                pitchConfidence: speech ? 0.9 : 0,
                harmonicity: 0,
                partials: [],
                spectralFlux: 0,
                spectralFlatness: 0.1,
                formantContrast: 0.2,
                bandEntropy: 0,
                speech: speech
            ))
        }
        return (Array(repeating: 0, count: hops * 160), frames)
    }
}
