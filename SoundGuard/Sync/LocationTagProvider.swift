import Foundation
import CoreLocation

/// Manages the "sample origin location" tag attached to every upload. It never forces a
/// location prompt at launch: it only requests WhenInUse when the user taps
/// "use current location", and otherwise refreshes silently if already authorized.
@MainActor
@Observable
final class LocationTagProvider: NSObject, CLLocationManagerDelegate {
    static let presets = ["家", "公司", "车间", "仓库", "门店", "教室", "户外"]

    var label: String
    var useDeviceLocation: Bool
    private(set) var resolvedPlace = ""
    private(set) var latitude: Double?
    private(set) var longitude: Double?
    private(set) var statusText = ""

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var finished = false
    private let deviceNameFallback: () -> String

    init(label: String, useDeviceLocation: Bool, deviceNameFallback: @escaping () -> String = { "" }) {
        self.label = label
        self.useDeviceLocation = useDeviceLocation
        self.deviceNameFallback = deviceNameFallback
        super.init()
        manager.delegate = self
    }

    var authorized: Bool {
        let status = manager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    /// The tag to attach to an upload. Pure read; never prompts.
    func snapshot() -> LocationTag {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // A user-entered label is "manual"; a label is attached even when GPS also resolved.
        if !trimmed.isEmpty {
            return LocationTag(name: trimmed, latitude: latitude, longitude: longitude, source: "manual")
        }
        // No manual label: use the resolved GPS place when available.
        if !resolvedPlace.isEmpty || latitude != nil || longitude != nil {
            return LocationTag(name: resolvedPlace, latitude: latitude, longitude: longitude, source: "gps")
        }
        // Nothing to tag: omit location so the server falls back to the device default.
        return LocationTag.none
    }

    /// User-initiated. Requests WhenInUse if needed, then resolves a readable place.
    func useCurrentLocation() {
        useDeviceLocation = true
        switch manager.authorizationStatus {
        case .notDetermined:
            statusText = "请求定位授权…"
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            statusText = "定位权限被拒绝，请在系统设置中开启"
        default:
            requestOnce()
        }
    }

    /// Safe to call at launch: refreshes only when the user already granted access.
    func refreshIfAuthorized() {
        guard useDeviceLocation, authorized else { return }
        requestOnce()
    }

    private func requestOnce() {
        finished = false
        statusText = "定位中…"
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in self.handle(.success(loc)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.handle(.failure(error)) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.authorized, self.useDeviceLocation { self.requestOnce() }
        }
    }

    private func handle(_ result: Result<CLLocation, Error>) {
        guard !finished else { return }
        switch result {
        case .failure(let error):
            finished = true
            statusText = "定位失败：\(error.localizedDescription)"
        case .success(let loc):
            finished = true
            latitude = loc.coordinate.latitude
            longitude = loc.coordinate.longitude
            statusText = "已获取坐标，解析地点…"
            geocoder.reverseGeocodeLocation(loc) { [weak self] placemarks, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let mark = placemarks?.first {
                        let parts = [mark.locality, mark.subLocality, mark.thoroughfare].compactMap { $0 }
                        self.resolvedPlace = parts.joined(separator: " ")
                    }
                    self.statusText = self.resolvedPlace.isEmpty ? "已获取坐标" : "已解析：\(self.resolvedPlace)"
                }
            }
        }
    }
}
