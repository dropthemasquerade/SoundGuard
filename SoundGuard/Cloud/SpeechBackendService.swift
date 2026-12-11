import Foundation
#if canImport(UIKit)
import UIKit
#endif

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
final class SpeechBackendService: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var baseURL = ""
    private var token = ""
    private var deviceID = ""
    private var targets = ""
    private var locationLabel = ""
    private let session: URLSession
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(session: URLSession = .shared) {
        self.session = session
    }

    func configure(
        enabled: Bool,
        baseURL: String,
        token: String,
        deviceID: String,
        targets: String,
        locationLabel: String = ""
    ) {
        lock.lock()
        self.enabled = enabled
        self.baseURL = baseURL
        self.token = token
        self.deviceID = deviceID
        self.targets = targets
        self.locationLabel = locationLabel
        lock.unlock()
    }

    func uploadText(_ entry: SpeechLogEntry) async -> Result<SpeechAnalyzeResponse, Error> {
        let cfg = snapshot()
        guard cfg.enabled else { return .failure(SpeechBackendError.disabled) }
        guard let url = endpoint(cfg.baseURL, path: "soundguard/text") else {
            return .failure(SpeechBackendError.badURL)
        }
        var body: [String: Any] = [
            "device_id": cfg.deviceID,
            "client_id": entry.id.uuidString,
            "started_at": isoString(entry.startedAt),
            "ended_at": isoString(entry.endedAt),
            "captured_at": isoString(entry.startedAt),
            "locale": entry.locale,
            "speaker_count": entry.speakerCount,
            "transcript": entry.text,
            "targets": cfg.targets,
            "turns": entry.turns.map { turn -> [String: Any] in
                [
                    "speaker": turn.speaker,
                    "text": turn.text,
                    "start": turn.start,
                    "end": turn.end
                ]
            }
        ]
        mergeDeviceMeta(&body, locationLabel: cfg.locationLabel)
        do {
            let data = try await postJSON(url: url, token: cfg.token, body: body)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(SpeechBackendError.badResponse)
            }
            let payload = (json["data"] as? [String: Any]) ?? json
            return .success(SpeechAnalyzeResponse.from(json: payload))
        } catch {
            return .failure(error)
        }
    }

    func uploadAudio(samples: [Float], clientID: UUID, targets: String?, transcript: String? = nil) async -> Result<SpeechAnalyzeResponse, Error> {
        let cfg = snapshot()
        guard cfg.enabled else { return .failure(SpeechBackendError.disabled) }
        guard let url = endpoint(cfg.baseURL, path: "soundguard/audio") else {
            return .failure(SpeechBackendError.badURL)
        }
        let wav = WaveFile.encode(samples: samples)
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        let boundary = "sg-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        authorize(&request, token: cfg.token)
        var meta: [String: Any] = [
            "device_id": cfg.deviceID,
            "client_id": clientID.uuidString,
            "sample_rate": 16_000,
            "targets": targets ?? cfg.targets,
            "captured_at": isoString(Date()),
            "audio_meta": [
                "format": "wav",
                "duration": Double(samples.count) / 16_000.0,
                "size": wav.count,
                "filename": "clip.wav"
            ]
        ]
        if let transcript, !transcript.isEmpty {
            meta["transcript"] = transcript
        }
        mergeDeviceMeta(&meta, locationLabel: cfg.locationLabel)
        guard let metaData = try? JSONSerialization.data(withJSONObject: meta) else {
            return .failure(SpeechBackendError.badResponse)
        }
        request.httpBody = multipart(boundary: boundary, meta: metaData, file: wav, filename: "clip.wav")
        do {
            let (data, response) = try await session.data(for: request)
            try check(response)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(SpeechBackendError.badResponse)
            }
            let payload = (json["data"] as? [String: Any]) ?? json
            return .success(SpeechAnalyzeResponse.from(json: payload))
        } catch {
            return .failure(error)
        }
    }

    func fetchAlerts() async -> [SpeechAnalyzeResponse] {
        let cfg = snapshot()
        guard cfg.enabled, let url = endpoint(cfg.baseURL, path: "soundguard/alerts") else { return [] }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
        parts.queryItems = [URLQueryItem(name: "device_id", value: cfg.deviceID)]
        guard let polled = parts.url else { return [] }
        var request = URLRequest(url: polled, timeoutInterval: 20)
        authorize(&request, token: cfg.token)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let payload = (json["data"] as? [String: Any]) ?? json
        let list = (payload["alerts"] as? [[String: Any]]) ?? []
        return list.map(SpeechAnalyzeResponse.from(json:))
    }

    func ackAlert(id: String) async {
        let cfg = snapshot()
        guard cfg.enabled, let url = endpoint(cfg.baseURL, path: "soundguard/alerts/\(id)/ack") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        authorize(&request, token: cfg.token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        _ = try? await session.data(for: request)
    }

    func registerPushToken(_ pushToken: String) async {
        let cfg = snapshot()
        guard cfg.enabled, let url = endpoint(cfg.baseURL, path: "soundguard/device/push-token") else { return }
        let body: [String: Any] = [
            "device_id": cfg.deviceID,
            "platform": "ios",
            "token": pushToken
        ]
        _ = try? await postJSON(url: url, token: cfg.token, body: body)
    }

    private struct Config {
        var enabled: Bool
        var baseURL: String
        var token: String
        var deviceID: String
        var targets: String
        var locationLabel: String
    }

    private func snapshot() -> Config {
        lock.lock()
        defer { lock.unlock() }
        return Config(
            enabled: enabled,
            baseURL: baseURL,
            token: token,
            deviceID: deviceID,
            targets: targets,
            locationLabel: locationLabel
        )
    }

    private func isoString(_ date: Date) -> String {
        if let s = isoFormatter.string(for: date) {
            return s
        }
        return ISO8601DateFormatter().string(from: date)
    }

    private func mergeDeviceMeta(_ body: inout [String: Any], locationLabel: String) {
        let meta = DeviceSource.current()
        body["device_name"] = meta.name
        body["device_model"] = meta.model
        body["device_source"] = meta.source
        let label = locationLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            body["location_name"] = label
            body["location"] = ["name": label]
        }
    }

    private func endpoint(_ base: String, path: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/v1/hlj/client") {
            return URL(string: text + "/" + path)
        }
        if text.contains("/v1/hlj/client/") {
            return URL(string: text)
        }
        return URL(string: text + "/v1/hlj/client/" + path)
    }

    private func postJSON(url: URL, token: String, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request, token: token)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        try check(response)
        return data
    }

    private func authorize(_ request: inout URLRequest, token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SpeechBackendError.badResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw SpeechBackendError.server("HTTP \(http.statusCode)")
        }
    }

    private func multipart(boundary: String, meta: Data, file: Data, filename: String) -> Data {
        var body = Data()
        func line(_ text: String) { body.append(Data(text.utf8)) }
        line("--\(boundary)\r\n")
        line("Content-Disposition: form-data; name=\"meta\"\r\n")
        line("Content-Type: application/json\r\n\r\n")
        body.append(meta)
        line("\r\n--\(boundary)\r\n")
        line("Content-Disposition: form-data; name=\"audio\"; filename=\"\(filename)\"\r\n")
        line("Content-Type: audio/wav\r\n\r\n")
        body.append(file)
        line("\r\n--\(boundary)--\r\n")
        return body
    }
}

enum DeviceSource {
    struct Meta {
        var name: String
        var model: String
        var source: String
    }

    static func current() -> Meta {
        #if canImport(UIKit)
        let name = UIDevice.current.name
        let model = machineIdentifier()
        let system = UIDevice.current.systemVersion
        let source = "iOS \(system) / SoundGuard / \(model)"
        return Meta(name: name, model: model, source: source)
        #else
        return Meta(name: "Mac", model: "Simulator", source: "macOS / SoundGuard")
        #endif
    }

    private static func machineIdentifier() -> String {
        #if canImport(UIKit)
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce("") { partial, element in
            guard let value = element.value as? Int8, value != 0 else { return partial }
            return partial + String(UnicodeScalar(UInt8(value)))
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
        #else
        return "unknown"
        #endif
    }
}
