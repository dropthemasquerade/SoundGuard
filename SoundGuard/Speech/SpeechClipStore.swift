import Foundation

/// Microphone audio for a speech-log entry, keyed by entry id. Survives until the log is purged.
enum SpeechClipStore {
    private static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("SpeechClips", isDirectory: true)
    }

    static func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).wav")
    }

    static func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path)
    }

    /// Peak-normalizes quiet mic captures so playback is audible (t394u: room-level speech sits around
    /// -60 dBFS and played back as silence). Never amplifies pure silence; gain is capped.
    static let targetPeak: Float = 0.85
    static let maxGain: Float = 60
    static let silencePeak: Float = 1e-4

    static func peak(of samples: [Float]) -> Float {
        samples.reduce(Float(0)) { max($0, abs($1)) }
    }

    static func normalized(_ samples: [Float]) -> [Float] {
        let p = peak(of: samples)
        guard p > silencePeak, p < targetPeak else { return samples }
        let gain = min(maxGain, targetPeak / p)
        return samples.map { max(-1, min(1, $0 * gain)) }
    }

    /// Saves PCM float samples as a playable 16-bit mono 16 kHz WAV. Returns false when the clip is too
    /// short to keep or effectively silent.
    @discardableResult
    static func save(samples: [Float], id: UUID) -> Bool {
        // Keep at least ~0.3 s @ 16 kHz so quiet tails do not create empty files.
        guard samples.count >= 4_800 else { return false }
        guard peak(of: samples) > silencePeak else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try WaveFile.write(samples: normalized(samples), to: url(for: id))
            return true
        } catch {
            return false
        }
    }

    /// Exact bytes of the saved clip — what PLAY CLIP plays and what is uploaded.
    static func loadWAV(_ id: UUID) -> Data? {
        let path = url(for: id)
        guard let data = try? Data(contentsOf: path), WaveFile.parseHeader(data) != nil else { return nil }
        return data
    }

    /// Boosts clips saved before normalization existed so PLAY CLIP is audible. Returns true when the
    /// file is (now) playable.
    @discardableResult
    static func ensureAudible(_ id: UUID) -> Bool {
        guard let data = loadWAV(id), let samples = WaveFile.decodeSamples(data) else { return false }
        let p = peak(of: samples)
        guard p > silencePeak else { return false }
        if p < 0.3 {
            try? WaveFile.write(samples: normalized(samples), to: url(for: id))
        }
        return true
    }

    static func loadSamples(_ id: UUID) -> [Float]? {
        let path = url(for: id)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try? AudioFeatureExtractor.loadEditorAudio(url: path).samples
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
