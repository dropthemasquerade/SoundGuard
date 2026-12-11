import Foundation

struct SpeechLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var startedAt: Date
    var endedAt: Date
    var locale: String
    var speakerCount: Int
    var turns: [DialogueTurn]
    /// `pending` means a later uploader may send this text. `uploaded` / `failed` after backend pass.
    var uploadState: String
    /// Server alert id when the backend returned a hit.
    var remoteAlertID: String?
    var analysisSummary: String?

    var text: String {
        let lines = turns.map { "SPEAKER \($0.speaker)  \($0.text)" }
        return lines.isEmpty ? "NO TRANSCRIPT" : lines.joined(separator: "\n")
    }

    func logBlock(stamp: String) -> String {
        var lines = ["--- \(stamp) \(id.uuidString) speakers=\(speakerCount) upload=\(uploadState)"]
        if turns.isEmpty {
            lines.append("NO TRANSCRIPT")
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
        load().filter { $0.uploadState == "pending" }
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
