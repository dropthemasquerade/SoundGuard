import Foundation

/// A sample's origin location tag, attached to every upload so super-admin search
/// can find records by where they were captured.
struct LocationTag: Codable, Sendable, Equatable {
    var name: String
    var latitude: Double?
    var longitude: Double?
    var source: String  // manual | gps | manual+gps | device | none

    static let none = LocationTag(name: "", latitude: nil, longitude: nil, source: "none")

    var isEmpty: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && latitude == nil && longitude == nil
    }

    /// JSON object for the client-api `location` field.
    func jsonObject() -> [String: Any]? {
        var dict: [String: Any] = [:]
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { dict["name"] = trimmed }
        if let latitude { dict["latitude"] = latitude }
        if let longitude { dict["longitude"] = longitude }
        return dict.isEmpty ? nil : dict
    }

    /// Adds location / location_name / latitude / longitude / location_source to a
    /// request body. When there is no tag at all the fields are omitted so the server can
    /// fall back to the device default location (location_source = "device_default").
    func apply(to body: inout [String: Any]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && latitude == nil && longitude == nil { return }
        if let obj = jsonObject() { body["location"] = obj }
        if !trimmed.isEmpty { body["location_name"] = trimmed }
        if let latitude { body["latitude"] = latitude }
        if let longitude { body["longitude"] = longitude }
        body["location_source"] = source
    }
}

/// Connectivity classification shown in the UI.
enum ConnectivityStatus: String, Sendable {
    case unknown
    case online
    case weak
    case offline
    case authFailed

    var display: String {
        switch self {
        case .unknown: return "未检测"
        case .online: return "在线"
        case .weak: return "弱网"
        case .offline: return "离线"
        case .authFailed: return "鉴权失败"
        }
    }
}

enum ISO8601 {
    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
