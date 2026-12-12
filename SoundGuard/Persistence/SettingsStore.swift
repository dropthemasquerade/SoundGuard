import Foundation
import Observation

@Observable
@MainActor
final class SettingsStore {
    var similarityThreshold: Double {
        didSet { defaults.set(similarityThreshold, forKey: Keys.threshold) }
    }
    var consecutiveHits: Int {
        didSet { defaults.set(consecutiveHits, forKey: Keys.hits) }
    }
    var listenModeRaw: String {
        didSet { defaults.set(listenModeRaw, forKey: Keys.listenMode) }
    }
    var resumeAfterReset: Bool {
        didSet { defaults.set(resumeAfterReset, forKey: Keys.resumeReset) }
    }
    var resumeAfterInterrupt: Bool {
        didSet { defaults.set(resumeAfterInterrupt, forKey: Keys.resumeInterrupt) }
    }
    var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.haptics) }
    }
    var alarmVolume: Double {
        didSet { defaults.set(alarmVolume, forKey: Keys.volume) }
    }
    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notifications) }
    }
    var scheduleEnabled: Bool {
        didSet { defaults.set(scheduleEnabled, forKey: Keys.scheduleEnabled) }
    }
    var windowStartMinutes: Int {
        didSet { defaults.set(windowStartMinutes, forKey: Keys.windowStart) }
    }
    var windowEndMinutes: Int {
        didSet { defaults.set(windowEndMinutes, forKey: Keys.windowEnd) }
    }
    var alarmToneRaw: String {
        didSet { defaults.set(alarmToneRaw, forKey: Keys.alarmTone) }
    }

    var alarmTone: AlarmTone {
        get { AlarmTone(rawValue: alarmToneRaw) ?? .classic }
        set { alarmToneRaw = newValue.rawValue }
    }
    var handheldQuietEnabled: Bool {
        didSet { defaults.set(handheldQuietEnabled, forKey: Keys.handheldQuiet) }
    }
    var handheldQuietHapticsEnabled: Bool {
        didSet { defaults.set(handheldQuietHapticsEnabled, forKey: Keys.handheldHaptics) }
    }
    var resumeDelaySeconds: Double {
        didSet { defaults.set(resumeDelaySeconds, forKey: Keys.resumeDelay) }
    }
    var quietModeBehaviorRaw: String {
        didSet { defaults.set(quietModeBehaviorRaw, forKey: Keys.quietBehavior) }
    }
    var visualSimilarityThreshold: Double {
        didSet { defaults.set(visualSimilarityThreshold, forKey: Keys.visualThreshold) }
    }
    var cloudReviewEnabled: Bool {
        didSet { defaults.set(cloudReviewEnabled, forKey: Keys.cloudReview) }
    }
    var cloudReviewURL: String {
        didSet { defaults.set(cloudReviewURL, forKey: Keys.cloudReviewURL) }
    }
    var cloudReviewToken: String {
        didSet { defaults.set(cloudReviewToken, forKey: Keys.cloudReviewToken) }
    }
    var cloudDeviceID: String {
        didSet { defaults.set(cloudDeviceID, forKey: Keys.cloudDevice) }
    }
    var speechLogEnabled: Bool {
        didSet { defaults.set(speechLogEnabled, forKey: Keys.speechLog) }
    }
    var speechBackendEnabled: Bool {
        didSet { defaults.set(speechBackendEnabled, forKey: Keys.speechBackend) }
    }
    var speechBackendURL: String {
        didSet { defaults.set(speechBackendURL, forKey: Keys.speechBackendURL) }
    }
    var speechBackendToken: String {
        didSet {
            // Empty Settings override falls back to the compile-time bundled token (t383u).
            let effective = Self.resolveSecret(speechBackendToken, bundled: SoundGuardSecrets.bundledAPIToken)
            SoundGuardKeychain.set(effective, for: SoundGuardKeychain.Account.apiToken)
        }
    }
    var signingSecret: String {
        didSet {
            let effective = Self.resolveSecret(signingSecret, bundled: SoundGuardSecrets.bundledSigningSecret)
            SoundGuardKeychain.set(effective, for: SoundGuardKeychain.Account.signingSecret)
        }
    }

    /// Token actually used for sync: Settings/Keychain value, else Info.plist bundled token.
    var effectiveAPIToken: String {
        let manual = Self.resolveSecret(speechBackendToken, bundled: SoundGuardSecrets.bundledAPIToken)
        if !manual.isEmpty { return manual }
        return DeviceCredentialStore.apiToken()
    }

    /// Signing secret may be empty — per-device TOFU auth does not require HMAC.
    var effectiveSigningSecret: String {
        Self.resolveSecret(signingSecret, bundled: SoundGuardSecrets.bundledSigningSecret)
    }

    /// Always true after install: device unique token is auto-generated in Keychain.
    var hasBundledOrStoredCredentials: Bool {
        !effectiveAPIToken.isEmpty
    }

    var usesAutoDeviceToken: Bool {
        let manual = Self.resolveSecret(speechBackendToken, bundled: SoundGuardSecrets.bundledAPIToken)
        return manual.isEmpty
    }

    nonisolated static func resolveSecret(_ stored: String, bundled: String) -> String {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? bundled : trimmed
    }
    var sampleLocationLabel: String {
        didSet { defaults.set(sampleLocationLabel, forKey: Keys.sampleLocationLabel) }
    }
    var useDeviceLocation: Bool {
        didSet { defaults.set(useDeviceLocation, forKey: Keys.useDeviceLocation) }
    }
    var speechAlertTargets: String {
        didSet { defaults.set(speechAlertTargets, forKey: Keys.speechTargets) }
    }
    var listenKindsRaw: String {
        didSet { defaults.set(listenKindsRaw, forKey: Keys.listenKinds) }
    }
    var listenKinds: Set<SoundKind> {
        get { SoundKind.parse(listenKindsRaw) }
        set { listenKindsRaw = SoundKind.serialize(newValue) }
    }

    var quietModeBehavior: QuietModeBehavior {
        get { QuietModeBehavior(rawValue: quietModeBehaviorRaw) ?? .resumeWhenPlaced }
        set { quietModeBehaviorRaw = newValue.rawValue }
    }

    var listenMode: ListenMode {
        get { ListenMode(rawValue: listenModeRaw) ?? .sustained }
        set { listenModeRaw = newValue.rawValue }
    }

    var monitoringWindow: MonitoringWindow {
        MonitoringWindow(
            enabled: scheduleEnabled,
            startMinutes: windowStartMinutes,
            endMinutes: windowEndMinutes
        )
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let threshold = "sg.threshold"
        static let hits = "sg.hits"
        static let listenMode = "sg.listenMode"
        static let resumeReset = "sg.resumeReset"
        static let resumeInterrupt = "sg.resumeInterrupt"
        static let haptics = "sg.haptics"
        static let volume = "sg.volume"
        static let notifications = "sg.notifications"
        static let scheduleEnabled = "sg.scheduleEnabled"
        static let windowStart = "sg.windowStart"
        static let windowEnd = "sg.windowEnd"
        static let alarmTone = "sg.alarmTone"
        static let handheldQuiet = "sg.handheldQuiet"
        static let handheldHaptics = "sg.handheldHaptics"
        static let resumeDelay = "sg.resumeDelay"
        static let quietBehavior = "sg.quietBehavior"
        static let visualThreshold = "sg.visualThreshold"
        static let cloudReview = "sg.cloudReview"
        static let cloudReviewURL = "sg.cloudReviewURL"
        static let cloudReviewToken = "sg.cloudReviewToken"
        static let cloudDevice = "sg.cloudDevice"
        static let listenKinds = "sg.listenKinds"
        static let speechLog = "sg.speechLog"
        static let speechBackend = "sg.speechBackend"
        static let speechBackendURL = "sg.speechBackendURL"
        static let speechBackendToken = "sg.speechBackendToken"
        static let speechTargets = "sg.speechTargets"
        static let sampleLocationLabel = "sg.sampleLocationLabel"
        static let useDeviceLocation = "sg.useDeviceLocation"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        similarityThreshold = defaults.object(forKey: Keys.threshold) as? Double ?? 0.78
        consecutiveHits = defaults.object(forKey: Keys.hits) as? Int ?? 4
        listenModeRaw = defaults.string(forKey: Keys.listenMode) ?? ListenMode.sustained.rawValue
        resumeAfterReset = defaults.object(forKey: Keys.resumeReset) as? Bool ?? true
        resumeAfterInterrupt = defaults.object(forKey: Keys.resumeInterrupt) as? Bool ?? true
        hapticsEnabled = defaults.object(forKey: Keys.haptics) as? Bool ?? true
        alarmVolume = defaults.object(forKey: Keys.volume) as? Double ?? 1.0
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true
        scheduleEnabled = defaults.object(forKey: Keys.scheduleEnabled) as? Bool ?? false
        windowStartMinutes = defaults.object(forKey: Keys.windowStart) as? Int ?? 8 * 60
        windowEndMinutes = defaults.object(forKey: Keys.windowEnd) as? Int ?? 22 * 60
        alarmToneRaw = defaults.string(forKey: Keys.alarmTone) ?? AlarmTone.classic.rawValue
        handheldQuietEnabled = defaults.object(forKey: Keys.handheldQuiet) as? Bool ?? false
        handheldQuietHapticsEnabled = defaults.object(forKey: Keys.handheldHaptics) as? Bool ?? false
        resumeDelaySeconds = defaults.object(forKey: Keys.resumeDelay) as? Double ?? 2
        quietModeBehaviorRaw = defaults.string(forKey: Keys.quietBehavior) ?? QuietModeBehavior.resumeWhenPlaced.rawValue
        visualSimilarityThreshold = defaults.object(forKey: Keys.visualThreshold) as? Double ?? 0.70
        cloudReviewEnabled = defaults.object(forKey: Keys.cloudReview) as? Bool ?? false
        cloudReviewURL = defaults.string(forKey: Keys.cloudReviewURL) ?? ""
        cloudReviewToken = defaults.string(forKey: Keys.cloudReviewToken) ?? ""
        let keychainDevice = DeviceCredentialStore.deviceID()
        let storedDevice = defaults.string(forKey: Keys.cloudDevice) ?? ""
        if storedDevice.isEmpty || storedDevice != keychainDevice {
            cloudDeviceID = keychainDevice
            defaults.set(keychainDevice, forKey: Keys.cloudDevice)
        } else {
            cloudDeviceID = storedDevice
        }
        // Missing keys mean the factory default: save speech and send it to the backend.
        // didSet does not run in init, so write the key here. An explicit false stays off.
        let storedSpeechLog = defaults.object(forKey: Keys.speechLog) as? Bool
        speechLogEnabled = storedSpeechLog ?? true
        if storedSpeechLog == nil {
            defaults.set(true, forKey: Keys.speechLog)
        }
        let storedSpeechBackend = defaults.object(forKey: Keys.speechBackend) as? Bool
        speechBackendEnabled = storedSpeechBackend ?? true
        if storedSpeechBackend == nil {
            defaults.set(true, forKey: Keys.speechBackend)
        }
        let storedURL = defaults.string(forKey: Keys.speechBackendURL) ?? ""
        // Heal truncated values like "https:" left by an unescaped //.xcconfig URL (t382u).
        if storedURL.isEmpty || !SoundGuardSecrets.isValidBackendURL(storedURL) {
            let healed = SoundGuardSecrets.bundledBackendURL
            speechBackendURL = healed
            if SoundGuardSecrets.isValidBackendURL(healed), storedURL != healed {
                defaults.set(healed, forKey: Keys.speechBackendURL)
            }
        } else {
            speechBackendURL = storedURL
        }
        // Prefer Keychain, then legacy UserDefaults, then compile-time bundled secrets.
        // Empty values always fall through to a non-empty bundled token so a freshly
        // installed internal build can sync without typing credentials (t383u).
        let keychainToken = SoundGuardKeychain.get(SoundGuardKeychain.Account.apiToken)
        let legacyToken = defaults.string(forKey: Keys.speechBackendToken) ?? ""
        let seedToken = Self.resolveSecret(
            keychainToken.isEmpty ? legacyToken : keychainToken,
            bundled: SoundGuardSecrets.bundledAPIToken
        )
        if seedToken.isEmpty {
            speechBackendToken = ""
            _ = DeviceCredentialStore.apiToken()
        } else {
            speechBackendToken = seedToken
            SoundGuardKeychain.set(seedToken, for: SoundGuardKeychain.Account.apiToken)
        }
        if !legacyToken.isEmpty {
            defaults.removeObject(forKey: Keys.speechBackendToken)
        }
        let keychainSecret = SoundGuardKeychain.get(SoundGuardKeychain.Account.signingSecret)
        let resolvedSecret = Self.resolveSecret(keychainSecret, bundled: SoundGuardSecrets.bundledSigningSecret)
        signingSecret = resolvedSecret
        if !resolvedSecret.isEmpty {
            SoundGuardKeychain.set(resolvedSecret, for: SoundGuardKeychain.Account.signingSecret)
        }
        sampleLocationLabel = defaults.string(forKey: Keys.sampleLocationLabel) ?? ""
        useDeviceLocation = defaults.object(forKey: Keys.useDeviceLocation) as? Bool ?? false
        speechAlertTargets = defaults.string(forKey: Keys.speechTargets) ?? ""
        let factoryKinds = SoundKind.serialize(SoundKind.listenDefault)
        if let storedKinds = defaults.string(forKey: Keys.listenKinds) {
            // Phones that never touched LISTEN FOR still have the old four-kind string, which ignores speech.
            if storedKinds == SoundKind.legacyListenDefaultRaw {
                listenKindsRaw = factoryKinds
                defaults.set(factoryKinds, forKey: Keys.listenKinds)
            } else {
                listenKindsRaw = storedKinds
            }
        } else {
            listenKindsRaw = factoryKinds
            defaults.set(factoryKinds, forKey: Keys.listenKinds)
        }
    }

    func apply(to parameters: inout DetectionParameters) {
        parameters.similarityThreshold = Float(similarityThreshold)
        parameters.consecutiveHits = max(2, consecutiveHits)
    }
}
