import Foundation

struct SpeechAnalyzeResponse: Sendable {
    var id: String
    var hit: Bool
    var confidence: Double
    var title: String
    var summary: String
    var alertID: String?
    var acked: Bool
    var transcript: String

    static func from(json: [String: Any]) -> SpeechAnalyzeResponse {
        SpeechAnalyzeResponse(
            id: (json["id"] as? String)
                ?? (json["alert_id"] as? String)
                ?? UUID().uuidString,
            hit: (json["hit"] as? Bool) ?? (json["match"] as? Bool) ?? false,
            confidence: (json["confidence"] as? Double) ?? 0,
            title: (json["title"] as? String) ?? (json["label"] as? String) ?? "",
            summary: (json["summary"] as? String) ?? (json["reason"] as? String) ?? "",
            alertID: (json["alert_id"] as? String) ?? (json["id"] as? String),
            acked: (json["acked"] as? Bool) ?? false,
            transcript: (json["transcript"] as? String) ?? ""
        )
    }
}

enum SpeechBackendError: Error {
    case disabled
    case badURL
    case badResponse
    case server(String)
}

/// Uploads on-device transcripts / clips to client-api and polls remote alerts.
/// Every request is HMAC-signed (when a signing secret is set) and carries the sample's
/// capture time, device source and origin location so super-admin search works.
final class SpeechBackendService: @unchecked Sendable {
    private let lock = NSLock()
    private var config = BackendConfig.empty
    private var targets = ""
    private var device = DeviceSnapshot.empty
    private var location = LocationTag.none
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func configure(enabled: Bool,
                   baseURL: String,
                   token: String,
                   deviceID: String,
                   targets: String,
                   signingSecret: String = "",
                   bundleID: String = SoundGuardSecrets.configuredBundleID,
                   device: DeviceSnapshot = .empty,
                   location: LocationTag = .none) {
        lock.lock()
        self.config = BackendConfig(
            baseURL: baseURL, token: token, signingSecret: signingSecret,
            bundleID: bundleID, deviceID: deviceID, enabled: enabled
        )
        self.targets = targets
        self.device = device
        self.location = location
        lock.unlock()
    }

    private struct Snapshot {
        var config: BackendConfig
        var targets: String
        var device: DeviceSnapshot
        var location: LocationTag
    }

    private func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(config: config, targets: targets, device: device, location: location)
    }

    func uploadText(_ entry: SpeechLogEntry) async -> Result<SpeechAnalyzeResponse, Error> {
        let snap = snapshot()
        guard snap.config.enabled else { return .failure(SpeechBackendError.disabled) }
        var body: [String: Any] = [
            "device_id": snap.config.deviceID,
            "client_id": entry.id.uuidString,
            "client_record_id": entry.id.uuidString,
            "captured_at": ISO8601.string(entry.endedAt),
            "started_at": ISO8601.string(entry.startedAt),
            "ended_at": ISO8601.string(entry.endedAt),
            "locale": entry.locale,
            "speaker_count": entry.speakerCount,
            "transcript": entry.plainTranscript,
            "targets": snap.targets,
            "device_name": snap.device.name,
            "device_model": snap.device.model,
            "device_source": snap.device.source,
            "turns": entry.turns.map { turn -> [String: Any] in
                ["speaker": turn.speaker, "text": turn.text, "start": turn.start, "end": turn.end]
            }
        ]
        snap.location.apply(to: &body)
        guard let request = SoundGuardAPI.request(
            config: snap.config, method: "POST", path: "soundguard/text",
            body: SoundGuardAPI.jsonBody(body)
        ) else { return .failure(SpeechBackendError.badURL) }
        let result = await SoundGuardAPI.send(request, session: session)
        switch result {
        case .failure(let error):
            return .failure(error)
        case .success(let response):
            guard response.ok else { return .failure(SpeechBackendError.server("HTTP \(response.status)")) }
            return .success(SpeechAnalyzeResponse.from(json: SoundGuardAPI.unwrap(response.data)))
        }
    }

    /// Uploads a short clip through the resumable chunked pipeline so weak networks do
    /// not drop the sample.
    func uploadAudio(samples: [Float], clientID: UUID, targets: String?) async -> Result<SpeechAnalyzeResponse, Error> {
        let snap = snapshot()
        guard snap.config.enabled else { return .failure(SpeechBackendError.disabled) }
        let wav = WaveFile.encode(samples: samples)
        let uploader = ChunkedAudioUploader(config: snap.config, session: session)
        let meta = ChunkedAudioUploader.Meta(
            clientRecordID: clientID.uuidString,
            capturedAt: Date(),
            filename: "clip.wav",
            mime: "audio/wav",
            transcript: "",
            targets: targets ?? snap.targets,
            locale: "zh-CN",
            device: snap.device,
            location: snap.location
        )
        do {
            let json = try await uploader.upload(data: wav, chunkSize: ChunkPlanner.normalChunk, meta: meta)
            let payload = (json["record"] as? [String: Any]) ?? json
            return .success(SpeechAnalyzeResponse.from(json: payload))
        } catch {
            return .failure(error)
        }
    }

    func fetchAlerts() async -> [SpeechAnalyzeResponse] {
        let snap = snapshot()
        guard snap.config.enabled else { return [] }
        guard let request = SoundGuardAPI.request(
            config: snap.config, method: "GET", path: "soundguard/alerts",
            query: [URLQueryItem(name: "device_id", value: snap.config.deviceID),
                    URLQueryItem(name: "open", value: "1")]
        ) else { return [] }
        let result = await SoundGuardAPI.send(request, session: session)
        guard case .success(let response) = result, response.ok else { return [] }
        let payload = SoundGuardAPI.unwrap(response.data)
        let list = (payload["alerts"] as? [[String: Any]]) ?? []
        return list.map(SpeechAnalyzeResponse.from(json:))
    }

    func ackAlert(id: String) async {
        let snap = snapshot()
        guard snap.config.enabled else { return }
        guard let request = SoundGuardAPI.request(
            config: snap.config, method: "POST", path: "soundguard/alerts/\(id)/ack",
            query: [URLQueryItem(name: "device_id", value: snap.config.deviceID)],
            body: Data("{}".utf8)
        ) else { return }
        _ = await SoundGuardAPI.send(request, session: session)
    }

    func registerPushToken(_ pushToken: String) async {
        let snap = snapshot()
        guard snap.config.enabled else { return }
        let body: [String: Any] = [
            "device_id": snap.config.deviceID,
            "platform": "ios",
            "token": pushToken
        ]
        guard let request = SoundGuardAPI.request(
            config: snap.config, method: "POST", path: "soundguard/device/push-token",
            body: SoundGuardAPI.jsonBody(body)
        ) else { return }
        _ = await SoundGuardAPI.send(request, session: session)
    }
}
