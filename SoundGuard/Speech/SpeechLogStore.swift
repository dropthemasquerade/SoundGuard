import Foundation

struct SpeechLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var startedAt: Date
    var endedAt: Date
    var locale: String
    var speakerCount: Int
    var turns: [DialogueTurn]
    /// `pending` means a later uploader may send this text. This version does not send it.
    var uploadState: String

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

/// Dialogue text on this iPhone. `pendingUploads()` is the queue for a later backend upload.
final class SpeechLogStore: @unchecked Sendable {
    static let maxEntries = 80

    private let directory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let stamp: ISO8601DateFormatter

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
        return read()
    }

    func pendingUploads() -> [SpeechLogEntry] {
        load().filter { $0.uploadState == "pending" }
    }

    func append(_ entry: SpeechLogEntry) {
        lock.lock()
        defer { lock.unlock() }
        var items = read()
        items.insert(entry, at: 0)
        if items.count > Self.maxEntries {
            items = Array(items.prefix(Self.maxEntries))
        }
        write(items)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }

    private func read() -> [SpeechLogEntry] {
        let url = directory.appendingPathComponent("entries.json")
        guard let data = try? Data(contentsOf: url),
              let items = try? decoder.decode([SpeechLogEntry].self, from: data) else {
            return []
        }
        return items
    }

    private func write(_ items: [SpeechLogEntry]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? encoder.encode(items) {
            try? data.write(to: directory.appendingPathComponent("entries.json"), options: .atomic)
        }
        let body = items.reversed().map { $0.logBlock(stamp: stamp.string(from: $0.startedAt)) }.joined(separator: "\n\n")
        let text = body.isEmpty ? "" : body + "\n"
        try? text.write(to: directory.appendingPathComponent("dialogue.log"), atomically: true, encoding: .utf8)
    }
}
