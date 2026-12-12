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

    /// Saves PCM float samples as WAV. Returns false when the clip is too short to keep.
    @discardableResult
    static func save(samples: [Float], id: UUID) -> Bool {
        // Keep at least ~0.3 s @ 16 kHz so quiet tails do not create empty files.
        guard samples.count >= 4_800 else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try WaveFile.write(samples: samples, to: url(for: id))
            return true
        } catch {
            return false
        }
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
