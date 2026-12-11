import Foundation

/// Server-pushed desired control state for this device (mirrors client-api DesiredConfig).
struct DeviceDesiredConfig: Sendable, Equatable {
    var armed: Bool?
    var speechLogEnabled: Bool?
    var cloudAnalyzeEnabled: Bool?
    var sensitivity: Double?
    var silenceAlarm: Bool
    var keywords: String?
    var configRev: Int64

    static func from(_ json: [String: Any]) -> DeviceDesiredConfig {
        DeviceDesiredConfig(
            armed: json["armed"] as? Bool,
            speechLogEnabled: json["speech_log_enabled"] as? Bool,
            cloudAnalyzeEnabled: json["cloud_analyze_enabled"] as? Bool,
            sensitivity: (json["sensitivity"] as? NSNumber)?.doubleValue,
            silenceAlarm: (json["silence_alarm"] as? Bool) ?? false,
            keywords: json["keywords"] as? String,
            configRev: (json["config_rev"] as? NSNumber)?.int64Value ?? 0
        )
    }
}

/// A reference sound / keyword target pushed from the super-admin console.
struct RemoteTarget: Sendable, Equatable {
    var id: String
    var name: String
    var kind: String
    var keywords: String
    var hasAudio: Bool
    var audioFormat: String

    static func from(_ json: [String: Any]) -> RemoteTarget? {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        return RemoteTarget(
            id: id,
            name: (json["name"] as? String) ?? "",
            kind: (json["kind"] as? String) ?? "keyword",
            keywords: (json["keywords"] as? String) ?? "",
            hasAudio: (json["has_audio"] as? Bool) ?? false,
            audioFormat: (json["audio_format"] as? String) ?? "wav"
        )
    }
}

/// Stateless device registration / config / target helpers against client-api.
struct DeviceSyncService {
    struct ConfigResult: Sendable {
        var desired: DeviceDesiredConfig
        var targets: [RemoteTarget]
    }

    /// POST /soundguard/device/register — creates the terminal row the super console lists.
    static func register(config: BackendConfig,
                         device: DeviceSnapshot,
                         armed: Bool,
                         phase: String,
                         networkQuality: String,
                         location: LocationTag) async -> ConfigResult? {
        var body: [String: Any] = [
            "device_id": config.deviceID,
            "device_name": device.name,
            "device_model": device.model,
            "device_source": device.source,
            "os_version": device.osVersion,
            "app_version": device.appVersion,
            "bundle_id": device.bundleID,
            "platform": device.platform,
            "phase": phase,
            "network_quality": networkQuality,
            "armed": armed
        ]
        location.apply(to: &body)
        guard let request = SoundGuardAPI.request(
            config: config, method: "POST", path: "soundguard/device/register",
            body: SoundGuardAPI.jsonBody(body)
        ) else { return nil }
        let result = await SoundGuardAPI.send(request)
        guard case .success(let response) = result, response.ok else { return nil }
        return parse(SoundGuardAPI.unwrap(response.data))
    }

    /// GET /soundguard/device/config — polls desired control state + targets.
    static func fetchConfig(config: BackendConfig) async -> ConfigResult? {
        guard let request = SoundGuardAPI.request(
            config: config, method: "GET", path: "soundguard/device/config",
            query: [URLQueryItem(name: "device_id", value: config.deviceID)]
        ) else { return nil }
        let result = await SoundGuardAPI.send(request)
        guard case .success(let response) = result, response.ok else { return nil }
        return parse(SoundGuardAPI.unwrap(response.data))
    }

    private static func parse(_ json: [String: Any]) -> ConfigResult {
        let desiredJSON = (json["desired_config"] as? [String: Any]) ?? [:]
        let targetsJSON = (json["targets"] as? [[String: Any]]) ?? []
        return ConfigResult(
            desired: DeviceDesiredConfig.from(desiredJSON),
            targets: targetsJSON.compactMap(RemoteTarget.from)
        )
    }

    /// GET /soundguard/targets/:id/audio — downloads a reference sample for local matching.
    static func downloadTargetAudio(config: BackendConfig, targetID: String) async -> Data? {
        guard let request = SoundGuardAPI.request(
            config: config, method: "GET", path: "soundguard/targets/\(targetID)/audio",
            query: [URLQueryItem(name: "device_id", value: config.deviceID)]
        ) else { return nil }
        let result = await SoundGuardAPI.send(request)
        guard case .success(let response) = result, response.ok else { return nil }
        return response.data
    }
}
