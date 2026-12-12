import Foundation
import Observation

/// Orchestrates everything the SoundGuard app needs to stay in sync with client-api:
/// connectivity detection, a durable audio upload queue with weak-network chunk resume,
/// device registration + heartbeat, and super-admin remote control / target pull.
/// All network work is async and off the first-paint path.
@MainActor
@Observable
final class SyncCenter {
    private let settings: SettingsStore
    let connectivity = ConnectivityMonitor()
    let location: LocationTagProvider
    private let queue: PendingUploadQueue

    private(set) var pendingCount = 0
    private(set) var lastSyncAt: Date?
    private(set) var lastError: String?
    private(set) var deviceRegistered = false

    /// Set by AppModel to apply super-admin control pushes on the main actor.
    var onDesiredConfig: ((DeviceDesiredConfig) -> Void)?
    /// Set by AppModel to import a downloaded reference target into the local engine.
    var onRemoteTarget: ((RemoteTarget, URL) -> Void)?
    /// Called on reconnect to flush the pending speech-text queue (SpeechLogStore).
    var onReconnectFlush: (() -> Void)?
    /// Supplies current runtime state for heartbeat payloads.
    var armedProvider: (() -> Bool)?
    var phaseProvider: (() -> String)?

    /// Called on the main actor when a queued clip finished uploading (client_record_id).
    var onUploaded: ((String) -> Void)?
    /// Called when an upload attempt failed (message is user-facing, includes HTTP status).
    var onUploadFailed: ((String, String) -> Void)?

    private var heartbeat: Timer?
    private var draining = false
    private var drainAgain = false
    private var retryTask: Task<Void, Never>?
    private var started = false
    private var seenTargetKey = "sg.importedTargets"

    private let session: URLSession

    init(settings: SettingsStore, queue: PendingUploadQueue = PendingUploadQueue(), session: URLSession = .shared) {
        self.settings = settings
        self.queue = queue
        self.session = session
        self.location = LocationTagProvider(
            label: settings.sampleLocationLabel,
            useDeviceLocation: settings.useDeviceLocation,
            deviceNameFallback: { settings.cloudDeviceID }
        )
    }

    /// Current backend configuration pulled from settings + Keychain.
    func currentConfig() -> BackendConfig {
        BackendConfig(
            baseURL: settings.speechBackendURL,
            token: settings.effectiveAPIToken,
            signingSecret: settings.effectiveSigningSecret,
            bundleID: SoundGuardSecrets.configuredBundleID,
            deviceID: settings.cloudDeviceID,
            enabled: settings.speechBackendEnabled
        )
    }

    func start() {
        guard !started else { return }
        started = true
        connectivity.onReconnect = { [weak self] in
            guard let self else { return }
            self.onReconnectFlush?()
            Task { await self.syncNow() }
        }
        connectivity.start()
        location.refreshIfAuthorized()
        Task { await self.syncNow() }
        heartbeat = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.heartbeatTick() }
        }
    }

    func stop() {
        heartbeat?.invalidate()
        heartbeat = nil
        connectivity.stop()
        started = false
    }

    func persistLocationSettings() {
        settings.sampleLocationLabel = location.label
        settings.useDeviceLocation = location.useDeviceLocation
    }

    /// Captured location tag for the current moment; never prompts.
    func locationTag() -> LocationTag { location.snapshot() }

    func checkConnectivity() async {
        await connectivity.check(config: currentConfig())
    }

    private func heartbeatTick() async {
        let config = currentConfig()
        guard config.hasCredentials else { return }
        await registerAndPoll(config: config)
        // Periodic drain so a transient failure never leaves clips stranded until the next reconnect.
        await processQueue(config: config)
    }

    /// Full sync pass: connectivity probe, device register + poll, then drain the queue.
    func syncNow() async {
        let config = currentConfig()
        guard config.hasCredentials else {
            await refreshPendingCount()
            return
        }
        await connectivity.check(config: config)
        await registerAndPoll(config: config)
        await processQueue(config: config)
        lastSyncAt = Date()
    }

    private func registerAndPoll(config: BackendConfig) async {
        let device = DeviceProfile.capture(deviceID: config.deviceID)
        let tag = location.snapshot()
        let armed = armedProvider?() ?? false
        let phase = phaseProvider?() ?? "standby"
        let quality = connectivity.status.rawValue
        var result = await DeviceSyncService.register(
            config: config, device: device, armed: armed,
            phase: phase, networkQuality: quality, location: tag
        )
        if result == nil {
            result = await DeviceSyncService.fetchConfig(config: config)
        }
        guard let result else { return }
        deviceRegistered = true
        onDesiredConfig?(result.desired)
        await importTargets(result.targets, config: config)
    }

    private func importTargets(_ targets: [RemoteTarget], config: BackendConfig) async {
        guard let handler = onRemoteTarget else { return }
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenTargetKey) ?? [])
        for target in targets where target.hasAudio && !seen.contains(target.id) {
            guard let data = await DeviceSyncService.downloadTargetAudio(config: config, targetID: target.id) else { continue }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("sg-target-\(target.id).\(target.audioFormat.isEmpty ? "wav" : target.audioFormat)")
            do {
                try data.write(to: url, options: .atomic)
                handler(target, url)
                seen.insert(target.id)
            } catch {
                continue
            }
        }
        UserDefaults.standard.set(Array(seen), forKey: seenTargetKey)
    }

    // MARK: - Audio upload queue

    enum EnqueueResult: Sendable { case uploaded, queued }

    /// Stages an audio sample durably and attempts upload immediately. Survives restart / weak net.
    /// `wav` is the already-encoded clip (preferred, byte-identical to the saved file).
    @discardableResult
    func enqueueAudio(samples: [Float],
                      wav: Data? = nil,
                      capturedAt: Date = Date(),
                      transcript: String = "",
                      targets: String? = nil,
                      locale: String = "zh-CN",
                      clientRecordID: String? = nil) async -> EnqueueResult {
        let clientRecordID = (clientRecordID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let payload = wav ?? WaveFile.encode(samples: samples)
        let fileName = await queue.stageAudio(payload, clientRecordID: clientRecordID)
        let device = DeviceProfile.capture(deviceID: settings.cloudDeviceID)
        let tag = location.snapshot()
        let item = PendingUpload(
            clientRecordID: clientRecordID,
            kind: .audio,
            capturedAt: capturedAt,
            createdAt: Date(),
            transcript: transcript,
            targets: targets ?? settings.speechAlertTargets,
            locale: locale,
            location: tag,
            deviceName: device.name,
            deviceModel: device.model,
            deviceSource: device.source,
            audioFileName: fileName,
            attempts: 0
        )
        await queue.enqueue(item)
        await refreshPendingCount()
        await processQueue(config: currentConfig())
        let remaining = await queue.all().contains { $0.clientRecordID == clientRecordID }
        await refreshPendingCount()
        return remaining ? .queued : .uploaded
    }

    /// Drains the durable queue, uploading each item with resumable chunks.
    /// Re-entrant safe: a call during a drain just asks the running drain to loop once more.
    func processQueue(config: BackendConfig) async {
        guard config.hasCredentials else {
            lastError = "缺少凭证，无法上传"
            await refreshPendingCount()
            return
        }
        // Only skip when the OS has positively reported no network; unknown means try.
        if connectivity.pathKnown && !connectivity.pathAvailable {
            lastError = "无网络连接，已排队等待恢复"
            await refreshPendingCount()
            return
        }
        if draining {
            drainAgain = true
            return
        }
        draining = true
        defer { draining = false }
        repeat {
            drainAgain = false
            await drainOnce(config: config)
        } while drainAgain
        await refreshPendingCount()
    }

    private func drainOnce(config: BackendConfig) async {
        let items = await queue.all()
        let device = DeviceProfile.capture(deviceID: config.deviceID)
        let chunkSize = connectivity.preferredChunkSize
        var failed = false
        for item in items where item.kind == .audio {
            guard let data = await queue.audioData(for: item) else {
                await queue.remove(item.clientRecordID)
                continue
            }
            await queue.markAttempt(item.clientRecordID)
            let uploader = ChunkedAudioUploader(config: config, session: session)
            let meta = ChunkedAudioUploader.Meta(
                clientRecordID: item.clientRecordID,
                capturedAt: item.capturedAt,
                filename: "clip.wav",
                mime: "audio/wav",
                transcript: item.transcript,
                targets: item.targets,
                locale: item.locale,
                device: device,
                location: item.location
            )
            do {
                _ = try await uploader.upload(data: data, chunkSize: chunkSize, meta: meta)
                await queue.remove(item.clientRecordID)
                lastError = nil
                lastSyncAt = Date()
                onUploaded?(item.clientRecordID)
            } catch {
                failed = true
                let message = error.localizedDescription
                lastError = message
                onUploadFailed?(item.clientRecordID, message)
                // Leave it queued; the retry timer / heartbeat / reconnect will try again.
            }
        }
        if failed { scheduleRetry() }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self else { return }
            self.retryTask = nil
            await self.processQueue(config: self.currentConfig())
        }
    }

    private func refreshPendingCount() async {
        pendingCount = await queue.count()
    }
}
