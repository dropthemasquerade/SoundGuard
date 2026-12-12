import Foundation

struct SpeechLogEntry: Codable, Equatable, Identifiable, Sendable {
    /// Shown in the SPEECH LOG UI when on-device ASR produced no usable text.
    static let audioOnlyPlaceholder = "（仅音频 / 未转译出文字）"

    var id: UUID
    var startedAt: Date
    var endedAt: Date
    var locale: String
    var speakerCount: Int
    var turns: [DialogueTurn]
    /// pending / uploaded / failed / transcribing
    var uploadState: String
    /// Server alert id when the backend returned a hit.
    var remoteAlertID: String?
    var analysisSummary: String?
    /// True when a WAV clip was saved beside this entry (playback + audio sync).
    var audioSaved: Bool

    enum CodingKeys: String, CodingKey {
        case id, startedAt, endedAt, locale, speakerCount, turns
        case uploadState, remoteAlertID, analysisSummary, audioSaved
    }

    init(
        id: UUID,
        startedAt: Date,
        endedAt: Date,
        locale: String,
        speakerCount: Int,
        turns: [DialogueTurn],
        uploadState: String,
        remoteAlertID: String? = nil,
        analysisSummary: String? = nil,
        audioSaved: Bool = false
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.locale = locale
        self.speakerCount = speakerCount
        self.turns = turns
        self.uploadState = uploadState
        self.remoteAlertID = remoteAlertID
        self.analysisSummary = analysisSummary
        self.audioSaved = audioSaved
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decode(Date.self, forKey: .endedAt)
        locale = try c.decode(String.self, forKey: .locale)
        speakerCount = try c.decode(Int.self, forKey: .speakerCount)
        turns = try c.decode([DialogueTurn].self, forKey: .turns)
        uploadState = try c.decode(String.self, forKey: .uploadState)
        remoteAlertID = try c.decodeIfPresent(String.self, forKey: .remoteAlertID)
        analysisSummary = try c.decodeIfPresent(String.self, forKey: .analysisSummary)
        audioSaved = try c.decodeIfPresent(Bool.self, forKey: .audioSaved) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(endedAt, forKey: .endedAt)
        try c.encode(locale, forKey: .locale)
        try c.encode(speakerCount, forKey: .speakerCount)
        try c.encode(turns, forKey: .turns)
        try c.encode(uploadState, forKey: .uploadState)
        try c.encodeIfPresent(remoteAlertID, forKey: .remoteAlertID)
        try c.encodeIfPresent(analysisSummary, forKey: .analysisSummary)
        try c.encode(audioSaved, forKey: .audioSaved)
    }

    var isAudioOnly: Bool {
        let parts = turns.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.isEmpty { return true }
        return parts.allSatisfy {
            $0 == Self.audioOnlyPlaceholder || $0 == "NO TRANSCRIPT" || $0 == "…"
        }
    }

    /// Plain text for client-api upload. Empty when ASR failed / audio-only.
    var plainTranscript: String {
        if isAudioOnly { return "" }
        return turns
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "…" }
            .joined(separator: " ")
    }

    var text: String {
        if isAudioOnly { return Self.audioOnlyPlaceholder }
        let lines = turns.map { "SPEAKER \($0.speaker)  \($0.text)" }
        return lines.isEmpty ? Self.audioOnlyPlaceholder : lines.joined(separator: "\n")
    }

    func logBlock(stamp: String) -> String {
        var lines = ["--- \(stamp) \(id.uuidString) speakers=\(speakerCount) upload=\(uploadState) audio=\(audioSaved)"]
        if isAudioOnly {
            lines.append(Self.audioOnlyPlaceholder)
        } else {
            for turn in turns {
                lines.append(String(format: "SPEAKER %d  %.1f-%.1fs  %@", turn.speaker, turn.start, turn.end, turn.text))
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Dialogue text on this iPhone. Keeps an in-memory cache so the UI is not blocked by JSON rewrites.
final class SpeechLogStore: @unchecked Sendable {
    static let maxEntries = 80

    private let directory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let stamp: ISO8601DateFormatter
    private let ioQueue = DispatchQueue(label: "soundguard.speechlog.io", qos: .utility)
    private var cache: [SpeechLogEntry]?
    private var writeGeneration = 0

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            self.directory = (documents ?? URL(fileURLWithPath: NSTemporaryDirectory()))
                .appendingPathComponent("SpeechLogs", isDirectory: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime]
        self.stamp = stamp
    }

    func load() -> [SpeechLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        if let cache { return cache }
        let items = readFromDisk()
        cache = items
        return items
    }

    func pendingUploads() -> [SpeechLogEntry] {
        load().filter { $0.uploadState == "pending" || $0.uploadState == "failed" }
    }

    func append(_ entry: SpeechLogEntry) {
        lock.lock()
        var items = cache ?? readFromDisk()
        items.insert(entry, at: 0)
        if items.count > Self.maxEntries {
            items = Array(items.prefix(Self.maxEntries))
        }
        cache = items
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = items
        lock.unlock()
        persistAsync(snapshot, generation: generation)
    }

    func update(_ entry: SpeechLogEntry) {
        lock.lock()
        var items = cache ?? readFromDisk()
        if let index = items.firstIndex(where: { $0.id == entry.id }) {
            items[index] = entry
        }
        cache = items
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = items
        lock.unlock()
        persistAsync(snapshot, generation: generation)
    }

    func markUploaded(id: UUID, remoteAlertID: String?, summary: String?) {
        lock.lock()
        var items = cache ?? readFromDisk()
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        items[index].uploadState = "uploaded"
        items[index].remoteAlertID = remoteAlertID
        items[index].analysisSummary = summary
        cache = items
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = items
        lock.unlock()
        persistAsync(snapshot, generation: generation)
    }

    func markQueued(id: UUID) {
        setState(id: id, state: "queued")
    }

    private func setState(id: UUID, state: String) {
        lock.lock()
        var items = cache ?? readFromDisk()
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        items[index].uploadState = state
        cache = items
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = items
        lock.unlock()
        persistAsync(snapshot, generation: generation)
    }

    func markFailed(id: UUID) {
        lock.lock()
        var items = cache ?? readFromDisk()
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        items[index].uploadState = "failed"
        cache = items
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = items
        lock.unlock()
        persistAsync(snapshot, generation: generation)
    }

    func clear() {
        lock.lock()
        cache = []
        writeGeneration += 1
        let generation = writeGeneration
        lock.unlock()
        ioQueue.async { [directory] in
            _ = generation
            try? FileManager.default.removeItem(at: directory)
            SpeechClipStore.deleteAll()
        }
    }

    /// Wait for pending disk writes (tests that read dialogue.log).
    func flush() {
        ioQueue.sync {}
    }

    private func persistAsync(_ items: [SpeechLogEntry], generation: Int) {
        let directory = self.directory
        let encoder = self.encoder
        let stamp = self.stamp
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = self.writeGeneration
            self.lock.unlock()
            guard current == generation else { return }
            self.writeToDisk(items, directory: directory, encoder: encoder, stamp: stamp)
        }
    }

    private func readFromDisk() -> [SpeechLogEntry] {
        let url = directory.appendingPathComponent("entries.json")
        guard let data = try? Data(contentsOf: url),
              let items = try? decoder.decode([SpeechLogEntry].self, from: data) else {
            return []
        }
        return items
    }

    private func writeToDisk(
        _ items: [SpeechLogEntry],
        directory: URL,
        encoder: JSONEncoder,
        stamp: ISO8601DateFormatter
    ) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? encoder.encode(items) {
            try? data.write(to: directory.appendingPathComponent("entries.json"), options: .atomic)
        }
        let body = items.reversed().map { $0.logBlock(stamp: stamp.string(from: $0.startedAt)) }.joined(separator: "\n\n")
        let text = body.isEmpty ? "" : body + "\n"
        try? text.write(to: directory.appendingPathComponent("dialogue.log"), atomically: true, encoding: .utf8)
    }
}
