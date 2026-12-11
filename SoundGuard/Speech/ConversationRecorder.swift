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

/// Keeps the armed microphone buffer and closes it after a pause in speech.
struct ConversationRecorder {
    private(set) var enabled = false
    private var samples: [Float] = []
    private var frames: [DialogueFrame] = []
    private var bufferStart: TimeInterval = 0
    private var haveBuffer = false
    private var open = false
    private var clipStart: TimeInterval = 0
    private var openedAt = Date.distantPast
    private var speechAccum = 0.0
    private var silenceAccum = 0.0

    static let sampleRate = 16_000.0
    static let maxSpan = 8.0
    static let minSpeech = 0.4
    static let endSilence = 0.5
    static let preroll = 0.35
    private static let retain = 48.0

    mutating func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        reset()
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        frames.removeAll(keepingCapacity: true)
        haveBuffer = false
        open = false
        speechAccum = 0
        silenceAccum = 0
    }

    mutating func append(chunk: [Float], frames incoming: [AudioFrameFeatures], streamTime: TimeInterval, now: Date) -> ConversationClip? {
        guard enabled else { return nil }
        if !haveBuffer {
            bufferStart = streamTime
            haveBuffer = true
        }
        samples.append(contentsOf: chunk)
        trimIfNeeded()
        var voiced = 0
        var quiet = 0
        for frame in incoming {
            let heard = SpeechCollect.heard(frame)
            frames.append(DialogueFrame(
                time: frame.timestamp,
                energy: Double(frame.energy),
                pitchHz: Double(frame.pitchHz),
                pitchConfidence: Double(frame.pitchConfidence),
                speech: heard
            ))
            if heard { voiced += 1 } else { quiet += 1 }
        }
        let hop = Double(AudioDSP.hopLength) / AudioDSP.sampleRate
        if !open, voiced > 0 {
            open = true
            let back = min(Self.preroll, max(0, streamTime - bufferStart))
            clipStart = max(bufferStart, streamTime - back)
            openedAt = now.addingTimeInterval(-back)
            speechAccum = 0
            silenceAccum = 0
        }
        if open {
            let voicedSpan = Double(voiced) * hop
            speechAccum += voicedSpan
            // One stray voiced frame must not postpone the save. A real syllable is longer.
            if voicedSpan >= 0.02 {
                silenceAccum = 0
            } else {
                let quietSpan = incoming.isEmpty ? Double(chunk.count) / Self.sampleRate : Double(max(quiet, 1)) * hop
                silenceAccum += quietSpan
            }
        }
        let end = streamTime + Double(chunk.count) / Self.sampleRate
        let span = end - clipStart
        let ready = open && speechAccum >= Self.minSpeech && (silenceAccum >= Self.endSilence || span >= Self.maxSpan)
        guard ready else { return nil }
        return close(end: end, now: now)
    }

    /// Closes an open conversation when listening stops, without waiting for a pause.
    mutating func finish(now: Date) -> ConversationClip? {
        guard enabled, open else { return nil }
        let ready = speechAccum >= Self.minSpeech
        let end = bufferStart + Double(samples.count) / Self.sampleRate
        guard ready else {
            open = false
            speechAccum = 0
            silenceAccum = 0
            return nil
        }
        return close(end: end, now: now)
    }

    private mutating func close(end: TimeInterval, now: Date) -> ConversationClip? {
        let start = clipStart
        let startIndex = index(for: start)
        let endIndex = index(for: end)
        let slice = endIndex > startIndex ? Array(samples[startIndex..<endIndex]) : []
        let kept = frames.compactMap { frame -> DialogueFrame? in
            guard frame.time >= start - 0.02, frame.time <= end + 0.02 else { return nil }
            var copy = frame
            copy.time -= start
            return copy
        }
        open = false
        speechAccum = 0
        silenceAccum = 0
        guard slice.count >= Int(Self.sampleRate * 0.3) else { return nil }
        return ConversationClip(samples: slice, frames: kept, startedAt: openedAt, endedAt: now)
    }

    private func index(for time: TimeInterval) -> Int {
        let raw = Int(((time - bufferStart) * Self.sampleRate).rounded(.down))
        return min(samples.count, max(0, raw))
    }

    private mutating func trimIfNeeded() {
        let maxCount = Int(Self.retain * Self.sampleRate)
        guard samples.count > maxCount else { return }
        let drop = samples.count - maxCount
        samples.removeFirst(drop)
        bufferStart += Double(drop) / Self.sampleRate
        if open { clipStart = max(clipStart, bufferStart) }
        frames.removeAll { $0.time < bufferStart - 0.05 }
    }
}
