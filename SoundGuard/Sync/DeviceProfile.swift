import Foundation
import UIKit

/// Immutable snapshot of device identity captured on the main actor and safe to
/// pass into background upload tasks.
struct DeviceSnapshot: Sendable, Equatable {
    var deviceID: String
    var name: String
    var model: String
    var osVersion: String
    var appVersion: String
    var bundleID: String
    var platform: String
    var source: String

    static let empty = DeviceSnapshot(
        deviceID: "", name: "", model: "", osVersion: "",
        appVersion: "", bundleID: "", platform: "ios", source: ""
    )
}

enum DeviceProfile {
    static var hardwareModel: String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafeBytes(of: &sysinfo.machine) { raw -> String in
            let bound = raw.bindMemory(to: CChar.self)
            guard let base = bound.baseAddress else { return "" }
            return String(cString: base)
        }
        return machine.isEmpty ? "iPhone" : machine
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    @MainActor
    static func capture(deviceID: String) -> DeviceSnapshot {
        let device = UIDevice.current
        let model = hardwareModel
        let os = device.systemVersion
        let name = device.name
        let version = appVersion
        let bundle = SoundGuardSecrets.configuredBundleID
        let source = "\(name) / \(model) / iOS \(os) / SoundGuard \(version)"
        return DeviceSnapshot(
            deviceID: deviceID, name: name, model: model, osVersion: os,
            appVersion: version, bundleID: bundle, platform: "ios", source: source
        )
    }
}
