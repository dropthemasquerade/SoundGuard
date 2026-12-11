import Foundation

/// Measurements the review server and ai-gateway can judge without the waveform.
struct CloudReference: Equatable, Codable {
    var name: String
    var duration: Double
    var pitchHz: Double
    var pitched: Bool
    var partials: [Double]
    var harmonicity: Double
}

struct ReviewWindow: Equatable {
    var similarity: Double
    var energy: Double
    var speech: Bool
    var partialMatch: Double
    var kind: SoundKind
    var samples: [Float]
    var reference: CloudReference
}

struct CloudVerdict: Equatable, Decodable, Sendable {
    var id: String
    var clientID: UUID
    var status: String
    var match: Bool?
    var confidence: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case clientID = "client_id"
        case status
        case match
        case confidence
    }
}

enum CloudReviewDecision: Equatable {
    case wait
    case alarm
    case drop
}

/// Recall-first review. A confident rejection is the only path that stays quiet.
/// Keep the numbers aligned with server/internal/review/policy.go.
enum CloudReviewPolicy {
    static let deadline: TimeInterval = 10 * 60
    static let confidentReject = 0.75
    static let reviewFloor = 0.50
    static let speechFloor = 0.62
    static let minEnergy = 0.0008
    static let coalesce: TimeInterval = 15
    static let sendGap: TimeInterval = 8
    static let soonScore = 0.72
    static let localAlarmWindow: TimeInterval = 8
    static let maxPending = 24

    static func shouldCapture(similarity: Double, energy: Double, speech: Bool) -> Bool {
        guard energy >= minEnergy else { return false }
        if speech { return similarity >= speechFloor }
        return similarity >= reviewFloor
    }

    static func decide(status: String?, match: Bool?, confidence: Double, age: TimeInterval) -> CloudReviewDecision {
        if status == "alarm" || match == true { return .alarm }
        if status == "drop" || (match == false && confidence >= confidentReject) { return .drop }
        if age >= deadline { return .alarm }
        return .wait
    }
}

struct CloudReviewItem: Equatable, Identifiable {
    var id: UUID
    var targetName: String
    var capturedAt: Date
    var deadline: Date
    var similarity: Double
    var confidence: Double
    var energy: Double
    var speech: Bool
    var partialMatch: Double
    var kind: SoundKind
    var reference: CloudReference
    var holdUntil: Date
    var uploaded: Bool
    var sending: Bool
    var serverID: String?
    var consumed: Bool
    var remoteAlarm: Bool
    var samples: [Float]

    var displayConfidence: Double {
        confidence > 0 ? confidence : similarity
    }
}

protocol CloudReviewStoring: AnyObject {
    func load() -> [CloudReviewItem]
    func save(_ items: [CloudReviewItem])
}

final class MemoryReviewStore: CloudReviewStoring {
    private var data = Data()

    func load() -> [CloudReviewItem] {
        CloudReviewCodec.decode(data)
    }

    func save(_ items: [CloudReviewItem]) {
        data = CloudReviewCodec.encode(items) ?? Data()
    }
}

final class FileReviewStore: CloudReviewStoring {
    private let url: URL

    init(url: URL) {
        self.url = url
    }

    static func documents() -> FileReviewStore? {
        guard let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return FileReviewStore(url: root.appendingPathComponent("CloudReview/queue.json"))
    }

    func load() -> [CloudReviewItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return CloudReviewCodec.decode(data)
    }

    func save(_ items: [CloudReviewItem]) {
        guard let data = CloudReviewCodec.encode(items) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

enum CloudReviewCodec {
    static func encode(_ items: [CloudReviewItem]) -> Data? {
        try? JSONEncoder().encode(items.map(StoredReview.init))
    }

    static func decode(_ data: Data) -> [CloudReviewItem] {
        guard !data.isEmpty, let stored = try? JSONDecoder().decode([StoredReview].self, from: data) else {
            return []
        }
        return stored.map(\.item)
    }
}

private struct StoredReview: Codable {
    var id: UUID
    var targetName: String
    var capturedAt: Date
    var deadline: Date
    var similarity: Double
    var confidence: Double
    var holdUntil: Date
    var uploaded: Bool
    var serverID: String?
    var consumed: Bool
    var remoteAlarm: Bool
    var kind: String?

    init(_ item: CloudReviewItem) {
        id = item.id
        targetName = item.targetName
        capturedAt = item.capturedAt
        deadline = item.deadline
        similarity = item.similarity
        confidence = item.confidence
        holdUntil = item.holdUntil
        uploaded = item.uploaded
        serverID = item.serverID
        consumed = item.consumed
        remoteAlarm = item.remoteAlarm
        kind = item.kind.rawValue
    }

    var item: CloudReviewItem {
        CloudReviewItem(
            id: id,
            targetName: targetName,
            capturedAt: capturedAt,
            deadline: deadline,
            similarity: similarity,
            confidence: confidence,
            energy: 0,
            speech: false,
            partialMatch: 0,
            kind: SoundKind(rawValue: kind ?? "") ?? .electronic,
            reference: CloudReference(
                name: targetName,
                duration: 0,
                pitchHz: 0,
                pitched: false,
                partials: [],
                harmonicity: 0
            ),
            holdUntil: holdUntil,
            uploaded: uploaded,
            sending: false,
            serverID: serverID,
            consumed: consumed,
            remoteAlarm: remoteAlarm,
            samples: []
        )
    }
}

struct CloudReviewQueue {
    private let store: CloudReviewStoring
    private(set) var items: [CloudReviewItem] = []
    private var lastSentAt: Date?
    private var lastLocalAlarm: Date?
    private var allowedKinds: Set<SoundKind> = SoundKind.listenDefault

    init(store: CloudReviewStoring) {
        self.store = store
        items = store.load()
    }

    var pendingCount: Int {
        items.filter { !$0.consumed }.count
    }

    mutating func cancel() {
        items.removeAll()
        lastSentAt = nil
        lastLocalAlarm = nil
        store.save([])
    }

    /// Drop queued clips whose kind is no longer checked. Kinds left unchecked never upload.
    mutating func retain(_ kinds: Set<SoundKind>) {
        allowedKinds = kinds
        var changed = false
        for index in items.indices {
            guard !items[index].consumed, !kinds.contains(items[index].kind) else { continue }
            items[index].consumed = true
            items[index].remoteAlarm = false
            items[index].samples = []
            changed = true
        }
        if changed { store.save(items) }
    }

    mutating func observe(_ window: ReviewWindow, enabled: Bool, now: Date) {
        guard enabled else {
            cancel()
            return
        }
        guard allowedKinds.contains(window.kind) else { return }
        guard !window.samples.isEmpty else { return }
        guard CloudReviewPolicy.shouldCapture(
            similarity: window.similarity,
            energy: window.energy,
            speech: window.speech
        ) else { return }
        if let lastLocalAlarm, abs(now.timeIntervalSince(lastLocalAlarm)) < CloudReviewPolicy.localAlarmWindow {
            return
        }
        if let open = items.last(where: { !$0.uploaded && !$0.consumed && !$0.sending }),
           now.timeIntervalSince(open.capturedAt) < CloudReviewPolicy.coalesce {
            if window.similarity > open.similarity {
                replace(open.id, with: window, now: now)
            }
            return
        }
        if items.filter({ !$0.consumed }).count >= CloudReviewPolicy.maxPending,
           let newest = items.last(where: { !$0.consumed }) {
            if window.similarity > newest.similarity {
                replace(newest.id, with: window, now: now)
            }
            return
        }
        items.append(makeItem(window, now: now))
        prune(now: now)
        store.save(items)
    }

    mutating func claimUploads(now: Date) -> [CloudReviewItem] {
        var claimed: [CloudReviewItem] = []
        for index in items.indices {
            guard !items[index].consumed, !items[index].uploaded, !items[index].sending else { continue }
            guard !items[index].samples.isEmpty else { continue }
            guard now >= items[index].holdUntil else { continue }
            items[index].sending = true
            claimed.append(items[index])
        }
        if !claimed.isEmpty { store.save(items) }
        return claimed
    }

    mutating func markUploaded(id: UUID, verdict: CloudVerdict, now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].uploaded = true
        items[index].sending = false
        items[index].serverID = verdict.id
        lastSentAt = now
        apply(verdict, index: index, now: now)
        prune(now: now)
        store.save(items)
    }

    mutating func markUploadFailed(id: UUID, now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].sending = false
        items[index].holdUntil = now.addingTimeInterval(CloudReviewPolicy.coalesce)
        store.save(items)
    }

    @discardableResult
    mutating func alarms(for verdicts: [CloudVerdict], now: Date) -> [CloudReviewItem] {
        for verdict in verdicts {
            guard let index = items.firstIndex(where: { $0.id == verdict.clientID || $0.serverID == verdict.id }) else {
                continue
            }
            guard !items[index].consumed else { continue }
            apply(verdict, index: index, now: now)
        }
        prune(now: now)
        store.save(items)
        return pendingAlarms(now: now)
    }

    func pendingAlarms(now: Date) -> [CloudReviewItem] {
        items.filter { item in
            guard !item.consumed else { return false }
            if item.remoteAlarm { return true }
            return now.timeIntervalSince(item.capturedAt) >= CloudReviewPolicy.deadline
        }
    }

    mutating func consume(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].consumed = true
        items[index].samples = []
        store.save(items)
    }

    mutating func noteLocalAlarm(at date: Date) {
        lastLocalAlarm = date
        for index in items.indices {
            if abs(items[index].capturedAt.timeIntervalSince(date)) <= CloudReviewPolicy.localAlarmWindow {
                items[index].consumed = true
                items[index].samples = []
            }
        }
        store.save(items)
    }

    private mutating func apply(_ verdict: CloudVerdict, index: Int, now: Date) {
        let age = now.timeIntervalSince(items[index].capturedAt)
        let confidence = verdict.confidence ?? 0
        switch CloudReviewPolicy.decide(
            status: verdict.status,
            match: verdict.match,
            confidence: confidence,
            age: age
        ) {
        case .drop:
            items[index].consumed = true
            items[index].remoteAlarm = false
            items[index].samples = []
        case .alarm:
            items[index].remoteAlarm = true
            if confidence > 0 { items[index].confidence = confidence }
        case .wait:
            break
        }
    }

    private mutating func replace(_ id: UUID, with window: ReviewWindow, now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].similarity = window.similarity
        items[index].energy = window.energy
        items[index].speech = window.speech
        items[index].partialMatch = window.partialMatch
        items[index].kind = window.kind
        items[index].reference = window.reference
        items[index].targetName = window.reference.name.isEmpty ? items[index].targetName : window.reference.name
        items[index].samples = window.samples
        if window.similarity >= CloudReviewPolicy.soonScore {
            items[index].holdUntil = earliestSend(now)
        }
        store.save(items)
    }

    private func makeItem(_ window: ReviewWindow, now: Date) -> CloudReviewItem {
        let soon = window.similarity >= CloudReviewPolicy.soonScore
        let name = window.reference.name.isEmpty ? "TARGET" : window.reference.name
        return CloudReviewItem(
            id: UUID(),
            targetName: name,
            capturedAt: now,
            deadline: now.addingTimeInterval(CloudReviewPolicy.deadline),
            similarity: window.similarity,
            confidence: 0,
            energy: window.energy,
            speech: window.speech,
            partialMatch: window.partialMatch,
            kind: window.kind,
            reference: window.reference,
            holdUntil: soon ? earliestSend(now) : now.addingTimeInterval(CloudReviewPolicy.coalesce),
            uploaded: false,
            sending: false,
            serverID: nil,
            consumed: false,
            remoteAlarm: false,
            samples: window.samples
        )
    }

    private func earliestSend(_ now: Date) -> Date {
        guard let lastSentAt else { return now }
        let earliest = lastSentAt.addingTimeInterval(CloudReviewPolicy.sendGap)
        return max(now, earliest)
    }

    private mutating func prune(now: Date) {
        items.removeAll { $0.consumed && now.timeIntervalSince($0.capturedAt) > 24 * 60 * 60 }
    }
}
