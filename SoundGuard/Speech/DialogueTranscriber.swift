import AVFoundation
import Foundation
import Speech

/// On-device transcription. Audio is not sent to Apple. The text stays in the speech log.
enum DialogueTranscriber {
    static func requestAccess() {
        SFSpeechRecognizer.requestAuthorization { _ in }
    }

    /// Mandarin first. The phone language is used only when that on-device model is missing.
    static func recognitionLocales(current: Locale = .current) -> [Locale] {
        var seen = Set<String>()
        return [
            Locale(identifier: "zh-CN"),
            Locale(identifier: "zh-Hans"),
            Locale(identifier: "zh-TW"),
            current,
            Locale(identifier: "en-US")
        ].filter { seen.insert($0.identifier(.bcp47)).inserted }
    }

    static func transcribe(_ clip: ConversationClip) async -> SpeechLogEntry {
        let locale = preferredLocale()
        let words = await recognize(clip.samples, locale: locale)
        let turns = DialogueSegmenter.turns(frames: clip.frames, words: words)
        let heard = DialogueSegmenter.speakerCount(frames: clip.frames)
        let duration = Double(clip.samples.count) / ConversationRecorder.sampleRate
        let stored = turns.isEmpty
            ? [DialogueTurn(speaker: 1, text: SpeechLogEntry.audioOnlyPlaceholder, start: 0, end: duration)]
            : turns
        let speakers = max(heard, stored.map(\.speaker).max() ?? 1)
        return SpeechLogEntry(
            id: UUID(),
            startedAt: clip.startedAt,
            endedAt: clip.endedAt,
            locale: locale.identifier(.bcp47),
            speakerCount: max(1, speakers),
            turns: stored,
            uploadState: "pending"
        )
    }

    private static func preferredLocale() -> Locale {
        let candidates = recognitionLocales()
        for locale in candidates {
            if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition {
                return locale
            }
        }
        return candidates[0]
    }

    private static func recognize(_ samples: [Float], locale: Locale) async -> [TimedWord] {
        let allowed = await authorized()
        guard allowed,
              let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition,
              let buffer = pcmBuffer(samples) else {
            return []
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.append(buffer)
        request.endAudio()
        return await withCheckedContinuation { continuation in
            let gate = ResumeGate()
            let task = recognizer.recognitionTask(with: request) { result, error in
                guard let result else {
                    if error != nil { gate.resume(continuation, words: []) }
                    return
                }
                if result.isFinal || error != nil {
                    gate.resume(continuation, words: words(from: result))
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                task.cancel()
                gate.resume(continuation, words: [])
            }
        }
    }

    private static func authorized() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .authorized { return true }
        guard status == .notDetermined else { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private static func words(from result: SFSpeechRecognitionResult) -> [TimedWord] {
        let segments = result.bestTranscription.segments
        if segments.isEmpty {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            return [TimedWord(text: text, start: 0, duration: 0.4)]
        }
        return segments.map { TimedWord(text: $0.substring, start: $0.timestamp, duration: $0.duration) }
    }

    private static func pcmBuffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let address = source.baseAddress else { return }
            channel.update(from: address, count: samples.count)
        }
        return buffer
    }
}

private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ continuation: CheckedContinuation<[TimedWord], Never>, words: [TimedWord]) {
        lock.lock()
        let already = resumed
        resumed = true
        lock.unlock()
        guard !already else { return }
        continuation.resume(returning: words)
    }
}
