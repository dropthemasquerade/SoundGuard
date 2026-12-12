import Foundation

/// Decides which frames enter the speech log. This is wider than the alarm veto and does not feed alarms.
enum SpeechCollect {
    static func heard(_ frame: AudioFrameFeatures) -> Bool {
        if frame.speech { return true }
        guard frame.energy >= 0.003 else { return false }
        guard frame.pitchConfidence >= 0.4, frame.pitchHz >= 70, frame.pitchHz <= 500 else { return false }
        guard frame.spectralFlatness < 0.42, frame.formantContrast >= 0.42 else { return false }
        return true
    }
}

struct ConversationClip: Sendable {
    var samples: [Float]
    var frames: [DialogueFrame]
    var startedAt: Date
    var endedAt: Date
}

/// While listening stays armed, cuts a slice every 15 seconds. A pause does not save, and ARM STOP is not required.
struct ConversationRecorder {
    private(set) var enabled = false
    private var samples: [Float] = []
    private var frames: [DialogueFrame] = []
    /// Absolute sample index of `samples[0]`. Host timestamps are not used to slice audio.
    private var sampleOrigin = 0
    private var sampleCursor = 0
    private var segmentStart = 0
    private var segmentOpenedAt = Date.distantPast
    private var anchored = false

    static let sampleRate = 16_000.0
    /// One local row and one upload. One speaker and a dialogue share the same slice.
    static let segment = 15.0
    static let minSpeech = 0.4
    private static let retain = 48.0

    mutating func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        reset()
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        frames.removeAll(keepingCapacity: true)
        sampleOrigin = 0
        sampleCursor = 0
        segmentStart = 0
        anchored = false
    }

    mutating func append(chunk: [Float], frames incoming: [AudioFrameFeatures], streamTime: TimeInterval, now: Date) -> [ConversationClip] {
        guard enabled else { return [] }
        _ = streamTime
        let chunkStart = sampleCursor
        sampleCursor += chunk.count
        samples.append(contentsOf: chunk)
        if !anchored {
            segmentStart = chunkStart
            segmentOpenedAt = now
            anchored = true
        }
        let hop = Double(AudioDSP.hopLength) / AudioDSP.sampleRate
        for (offset, frame) in incoming.enumerated() {
            let heard = SpeechCollect.heard(frame)
            frames.append(DialogueFrame(
                time: Double(chunkStart) / Self.sampleRate + Double(offset) * hop,
                energy: Double(frame.energy),
                pitchHz: Double(frame.pitchHz),
                pitchConfidence: Double(frame.pitchConfidence),
                speech: heard
            ))
        }
        var clips: [ConversationClip] = []
        let segmentSamples = Int(Self.segment * Self.sampleRate)
        while sampleCursor - segmentStart >= segmentSamples {
            let end = segmentStart + segmentSamples
            if let clip = slice(from: segmentStart, to: end, startedAt: segmentOpenedAt, endedAt: now) {
                clips.append(clip)
            }
            segmentOpenedAt = segmentOpenedAt.addingTimeInterval(Self.segment)
            segmentStart = end
        }
        trimIfNeeded()
        return clips
    }

    /// Saves the unfinished slice when listening does stop. Normal recording does not need this.
    mutating func finish(now: Date) -> ConversationClip? {
        guard enabled, anchored, sampleCursor > segmentStart else { return nil }
        let clip = slice(from: segmentStart, to: sampleCursor, startedAt: segmentOpenedAt, endedAt: now)
        segmentStart = sampleCursor
        return clip
    }

    private func slice(from start: Int, to end: Int, startedAt: Date, endedAt: Date) -> ConversationClip? {
        let startIndex = min(samples.count, max(0, start - sampleOrigin))
        let endIndex = min(samples.count, max(0, end - sampleOrigin))
        guard endIndex > startIndex else { return nil }
        let audio = Array(samples[startIndex..<endIndex])
        let startTime = Double(start) / Self.sampleRate
        let endTime = Double(end) / Self.sampleRate
        let kept = frames.compactMap { frame -> DialogueFrame? in
            guard frame.time >= startTime - 0.001, frame.time < endTime else { return nil }
            var copy = frame
            copy.time -= startTime
            return copy
        }
        let hop = Double(AudioDSP.hopLength) / Self.sampleRate
        let speechSeconds = Double(kept.filter(\.speech).count) * hop
        guard speechSeconds >= Self.minSpeech, audio.count >= Int(Self.sampleRate * 0.3) else { return nil }
        return ConversationClip(samples: audio, frames: kept, startedAt: startedAt, endedAt: endedAt)
    }

    private mutating func trimIfNeeded() {
        let maxCount = Int(Self.retain * Self.sampleRate)
        guard samples.count > maxCount else { return }
        let drop = samples.count - maxCount
        samples.removeFirst(drop)
        sampleOrigin += drop
        segmentStart = max(segmentStart, sampleOrigin)
        let oldest = Double(sampleOrigin) / Self.sampleRate - 0.05
        frames.removeAll { $0.time < oldest }
    }
}
