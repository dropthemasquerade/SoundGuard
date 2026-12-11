import Foundation

/// A durable upload item. Text carries its transcript; audio points at a staged WAV
/// file on disk. Each item keeps the location captured at sampling time so weak-network
/// resends still show where the sample came from.
struct PendingUpload: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case text, audio }

    var clientRecordID: String
    var kind: Kind
    var capturedAt: Date
    var createdAt: Date
    var transcript: String
    var targets: String
    var locale: String
    var location: LocationTag
    var deviceName: String
    var deviceModel: String
    var deviceSource: String
    /// Relative file name (under the queue's audio dir) for audio items.
    var audioFileName: String?
    var attempts: Int
}

/// Disk-backed, restart-safe pending queue. Items persist as JSON files and only leave
/// the queue after the server confirms the upload, so nothing is lost on crash or
/// network loss. Idempotency is by `client_record_id` on the server side.
actor PendingUploadQueue {
    private let rootURL: URL
    private let audioURL: URL
    private let fileManager = FileManager.default

    init(directory: URL? = nil) {
        if let directory {
            rootURL = directory
        } else {
            let base = (try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )) ?? FileManager.default.temporaryDirectory
            rootURL = base.appendingPathComponent("SoundGuard/queue", isDirectory: true)
        }
        audioURL = rootURL.appendingPathComponent("audio", isDirectory: true)
        try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: audioURL, withIntermediateDirectories: true)
    }

    var audioDirectory: URL { audioURL }

    private func itemURL(_ id: String) -> URL {
        rootURL.appendingPathComponent(id + ".json")
    }

    /// Writes an audio blob into the queue's audio dir, returning its file name.
    func stageAudio(_ data: Data, clientRecordID: String) -> String {
        let name = clientRecordID + ".wav"
        let url = audioURL.appendingPathComponent(name)
        try? data.write(to: url, options: .atomic)
        return name
    }

    func audioData(for item: PendingUpload) -> Data? {
        guard let name = item.audioFileName else { return nil }
        return try? Data(contentsOf: audioURL.appendingPathComponent(name))
    }

    func enqueue(_ item: PendingUpload) {
        write(item)
    }

    private func write(_ item: PendingUpload) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(item) else { return }
        try? data.write(to: itemURL(item.clientRecordID), options: .atomic)
    }

    /// All queued items, oldest first.
    func all() -> [PendingUpload] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: rootURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var items: [PendingUpload] = []
        for name in names where name.hasSuffix(".json") {
            let url = rootURL.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url), let item = try? decoder.decode(PendingUpload.self, from: data) {
                items.append(item)
            }
        }
        return items.sorted { $0.createdAt < $1.createdAt }
    }

    func count() -> Int {
        (try? fileManager.contentsOfDirectory(atPath: rootURL.path).filter { $0.hasSuffix(".json") }.count) ?? 0
    }

    func markAttempt(_ id: String) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: itemURL(id)),
              var item = try? decoder.decode(PendingUpload.self, from: data) else { return }
        item.attempts += 1
        write(item)
    }

    /// Removes a completed item and any staged audio.
    func remove(_ id: String) {
        try? fileManager.removeItem(at: itemURL(id))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: itemURL(id)),
           let item = try? decoder.decode(PendingUpload.self, from: data),
           let name = item.audioFileName {
            try? fileManager.removeItem(at: audioURL.appendingPathComponent(name))
        } else {
            // best effort by naming convention
            try? fileManager.removeItem(at: audioURL.appendingPathComponent(id + ".wav"))
        }
    }
}
