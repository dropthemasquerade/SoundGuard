import Foundation

struct CloudEndpoint: Equatable, Sendable {
    var enabled: Bool
    var baseURL: String
    var token: String
    var deviceID: String
    /// Kinds checked under LISTEN FOR. Unchecked kinds are not uploaded.
    var uploadKinds: Set<SoundKind>

    var url: URL? {
        CloudReviewURL.endpoint(baseURL, path: "clips")
    }
}

enum CloudReviewURL {
    static func endpoint(_ base: String, path: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/v1") { text.removeLast(3) }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text + "/v1/" + path),
              let scheme = url.scheme, scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }
}

struct CloudClipMeta: Encodable, Sendable {
    var clientID: UUID
    var deviceID: String
    var targetName: String
    var capturedAt: Date
    var similarity: Double
    var energy: Double
    var speech: Bool
    var partialMatch: Double
    var duration: Double
    var pitchHz: Double
    var pitched: Bool
    var partials: [Double]
    var harmonicity: Double
    var sampleRate: Int
    var codec: String
    var pcmBytes: Int
    var soundKind: String

    enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case deviceID = "device_id"
        case targetName = "target_name"
        case capturedAt = "captured_at"
        case similarity
        case energy
        case speech
        case partialMatch = "partial_match"
        case duration
        case pitchHz = "pitch_hz"
        case pitched
        case partials
        case harmonicity
        case sampleRate = "sample_rate"
        case codec
        case pcmBytes = "pcm_bytes"
        case soundKind = "sound_kind"
    }
}

protocol CloudReviewTransport: Sendable {
    func upload(endpoint: CloudEndpoint, meta: CloudClipMeta, body: Data) async throws -> CloudVerdict
    func poll(endpoint: CloudEndpoint) async throws -> [CloudVerdict]
}

struct URLCloudTransport: CloudReviewTransport {
    func upload(endpoint: CloudEndpoint, meta: CloudClipMeta, body: Data) async throws -> CloudVerdict {
        guard let url = CloudReviewURL.endpoint(endpoint.baseURL, path: "clips") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        let boundary = "sg-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        Self.authorize(&request, token: endpoint.token)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let metaData = try encoder.encode(meta)
        request.httpBody = Self.multipart(boundary: boundary, meta: metaData, file: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response)
        return try Self.decoder.decode(CloudVerdict.self, from: data)
    }

    func poll(endpoint: CloudEndpoint) async throws -> [CloudVerdict] {
        guard let url = CloudReviewURL.endpoint(endpoint.baseURL, path: "reviews"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        parts.queryItems = [URLQueryItem(name: "device_id", value: endpoint.deviceID)]
        guard let polled = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: polled, timeoutInterval: 15)
        Self.authorize(&request, token: endpoint.token)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response)
        return try Self.decoder.decode(ReviewList.self, from: data).reviews
    }

    private struct ReviewList: Decodable {
        var reviews: [CloudVerdict]
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func authorize(_ request: inout URLRequest, token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    private static func multipart(boundary: String, meta: Data, file: Data) -> Data {
        var body = Data()
        func line(_ text: String) { body.append(Data(text.utf8)) }
        line("--\(boundary)\r\n")
        line("Content-Disposition: form-data; name=\"meta\"\r\n")
        line("Content-Type: application/json\r\n\r\n")
        body.append(meta)
        line("\r\n--\(boundary)\r\n")
        line("Content-Disposition: form-data; name=\"file\"; filename=\"clip.zz\"\r\n")
        line("Content-Type: application/octet-stream\r\n\r\n")
        body.append(file)
        line("\r\n--\(boundary)--\r\n")
        return body
    }
}

extension CloudReviewItem {
    func meta(deviceID: String, codec: String) -> CloudClipMeta {
        CloudClipMeta(
            clientID: id,
            deviceID: deviceID,
            targetName: targetName,
            capturedAt: capturedAt,
            similarity: similarity,
            energy: energy,
            speech: speech,
            partialMatch: partialMatch,
            duration: reference.duration,
            pitchHz: reference.pitchHz,
            pitched: reference.pitched,
            partials: reference.partials,
            harmonicity: reference.harmonicity,
            sampleRate: 16_000,
            codec: codec,
            pcmBytes: samples.count * MemoryLayout<Int16>.size,
            soundKind: kind.rawValue
        )
    }
}

@MainActor
final class CloudReviewService {
    var config: () -> CloudEndpoint = {
        CloudEndpoint(enabled: false, baseURL: "", token: "", deviceID: "", uploadKinds: SoundKind.listenDefault)
    }
    var onAlarm: ((CloudReviewItem) -> Void)?
    var onPending: ((Int) -> Void)?

    private var queue: CloudReviewQueue
    private let transport: any CloudReviewTransport
    private var timer: Timer?

    init(store: CloudReviewStoring? = nil, transport: any CloudReviewTransport = URLCloudTransport()) {
        let backing = store ?? FileReviewStore.documents() ?? MemoryReviewStore()
        queue = CloudReviewQueue(store: backing)
        self.transport = transport
    }

    func start() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func refresh() {
        tick()
    }

    func cancel() {
        queue.cancel()
        onPending?(0)
    }

    func observe(_ window: ReviewWindow) {
        let endpoint = config()
        queue.retain(endpoint.uploadKinds)
        queue.observe(window, enabled: endpoint.enabled, now: Date())
        sendClaimed()
        onPending?(queue.pendingCount)
    }

    func noteLocalAlarm(at date: Date) {
        queue.noteLocalAlarm(at: date)
        onPending?(queue.pendingCount)
    }

    func consume(_ id: UUID) {
        queue.consume(id)
        onPending?(queue.pendingCount)
    }

    private func tick() {
        let endpoint = config()
        guard endpoint.enabled else {
            queue.cancel()
            onPending?(0)
            return
        }
        queue.retain(endpoint.uploadKinds)
        onPending?(queue.pendingCount)
        guard queue.pendingCount > 0 else { return }
        sendClaimed()
        Task {
            await self.poll(endpoint)
            self.deliver(Date())
        }
    }

    private func sendClaimed() {
        let endpoint = config()
        guard endpoint.enabled, endpoint.url != nil else { return }
        let claimed = queue.claimUploads(now: Date())
        for item in claimed {
            let payload = ClipCompressor.payload(samples: item.samples)
            let meta = item.meta(deviceID: endpoint.deviceID, codec: payload.codec)
            Task {
                do {
                    let verdict = try await self.transport.upload(endpoint: endpoint, meta: meta, body: payload.body)
                    self.queue.markUploaded(id: item.id, verdict: verdict, now: Date())
                    self.deliver(Date())
                } catch {
                    self.queue.markUploadFailed(id: item.id, now: Date())
                }
            }
        }
    }

    private func poll(_ endpoint: CloudEndpoint) async {
        guard endpoint.url != nil else { return }
        guard let verdicts = try? await transport.poll(endpoint: endpoint) else { return }
        _ = queue.alarms(for: verdicts, now: Date())
    }

    private func deliver(_ now: Date) {
        guard config().enabled else { return }
        var seen = Set<UUID>()
        for item in queue.pendingAlarms(now: now) where seen.insert(item.id).inserted {
            onAlarm?(item)
        }
        onPending?(queue.pendingCount)
    }
}
