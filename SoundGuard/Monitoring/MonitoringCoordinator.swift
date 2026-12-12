import AVFoundation
import Foundation
import Observation
import UIKit

@Observable
@MainActor
final class MonitoringCoordinator {
    private(set) var phase: AppPhase = .idle
    private(set) var liveLevel: Float = 0
    private(set) var liveConfidence: Float = 0
    private(set) var hearingVoice = false
    /// Rough live label for the monitor. It is a hint, not an alarm decision.
    private(set) var heardKind: SoundKind?
    private(set) var activeAlarm: AlarmSnapshot?
    private(set) var lastError: String?
    private(set) var hasActiveTarget = false
    private(set) var quietPosture: QuietPosture = .off
    private(set) var presentsAlarm = false
    private(set) var cloudPending = 0
    private(set) var speechLogs: [SpeechLogEntry] = []

    private var machine = AppStateMachine()
    private let capture = AudioCaptureService()
    private let session = AudioSessionController()
    private let standby = StandbyAudioService()
    private let alarmManager = AlarmManager()
    private let quietMode = HandheldQuietModeManager()
    private let matching = MatchingPipeline()
    private let events: EventStore
    private let settings: SettingsStore
    private let references: ReferenceAudioService
    private let cloud: CloudReviewService
    private let speechStore = SpeechLogStore()
    private var speechChain: Task<Void, Never>?
    private var speechGeneration = 0
    private let speechBackend = SpeechBackendService()
    private var alertPollTask: Task<Void, Never>?
    private let templateQueue = DispatchQueue(label: "soundguard.template", qos: .userInitiated)
    private var targetGeneration = 0
    private var didPrepare = false
    private var captureStartTask: Task<Void, Never>?

    private var observers: [NSObjectProtocol] = []
    private var boundaryTimer: Timer?
    private var suppressDetection = false
    private var suppressGeneration = 0
    private var suppressTask: Task<Void, Never>?

    init(events: EventStore, settings: SettingsStore, references: ReferenceAudioService) {
        self.events = events
        self.settings = settings
        self.references = references
        let review = CloudReviewService()
        cloud = review
        review.config = { [weak self] in
            guard let self else {
                return CloudEndpoint(enabled: false, baseURL: "", token: "", deviceID: "", uploadKinds: SoundKind.listenDefault)
            }
            return CloudEndpoint(
                enabled: self.settings.cloudReviewEnabled,
                baseURL: self.settings.cloudReviewURL,
                token: self.settings.cloudReviewToken,
                deviceID: self.settings.cloudDeviceID,
                uploadKinds: self.settings.listenKinds
            )
        }
        review.onAlarm = { [weak self] item in
            self?.handleCloud(item)
        }
        review.onPending = { [weak self] count in
            self?.cloudPending = count
        }
        quietMode.onOutput = { [weak self] output in
            guard let self else { return }
            self.quietPosture = output.posture
            self.presentsAlarm = output.showFullAlarm
            guard self.phase == .alarming, self.alarmManager.isActive else { return }
            self.alarmManager.applyOutput(output, volume: self.settings.alarmVolume, tone: self.settings.alarmTone)
        }
        let pipeline = matching
        capture.onSamples = { [weak self] samples, time in
            pipeline.process(samples: samples, time: time) { result, level, confidence, clip, voice, heard, review, clips in
                Task { @MainActor in
                    guard let coordinator = self else { return }
                    coordinator.liveLevel = level
                    if coordinator.suppressDetection {
                        coordinator.liveConfidence = 0
                        coordinator.hearingVoice = false
                        coordinator.heardKind = nil
                        return
                    }
                    coordinator.liveConfidence = confidence
                    coordinator.hearingVoice = voice
                    coordinator.heardKind = heard
                    for clip in clips {
                        coordinator.ingestConversation(clip)
                    }
                    if let result {
                        coordinator.handleDetection(result, clip: clip ?? [])
                    } else if var review {
                        let name = coordinator.events.activeSound()?.name ?? "TARGET"
                        review.reference.name = name
                        coordinator.cloud.observe(review)
                    }
                }
            }
        }
        capture.onLevel = { [weak self] level in
            Task { @MainActor in
                guard let coordinator = self else { return }
                if coordinator.phase == .monitoring {
                    coordinator.liveLevel = max(coordinator.liveLevel, level)
                }
            }
        }
        capture.onError = { [weak self] error in
            Task { @MainActor in
                guard let coordinator = self else { return }
                coordinator.dispatch(.captureFailed(AudioSessionController.message(for: error)))
            }
        }
        listenForSessionEvents()
    }

    /// First-paint friendly prepare: permissions and heavy template work are deferred.
    func prepareAsync() async {
        if didPrepare {
            reloadTarget()
            syncPublishedState()
            return
        }
        didPrepare = true
        machine.setResumeFlags(afterReset: settings.resumeAfterReset, afterInterrupt: settings.resumeAfterInterrupt)
        speechLogs = speechStore.load()
        // Restore open alarms before requesting notification permission only when needed.
        restoreOpenEventIfNeeded()
        if phase.isAlarmSurface || settings.notificationsEnabled {
            alarmManager.prepareNotifications()
        }
        applyCloudReview()
        applySpeechLog()
        applySpeechBackend()
        await reloadTargetAsync()
        syncPublishedState()
    }

    /// Voice LISTEN FOR or SPEECH LOG both keep conversation clips (t385u).
    var recordsVoiceSpeech: Bool {
        settings.speechLogEnabled || settings.listenKinds.contains(.voice)
    }

    func applySpeechLog() {
        matching.setSpeechLog(enabled: recordsVoiceSpeech)
        // Do not prompt for speech recognition until voice capture is actually enabled.
        if recordsVoiceSpeech {
            DialogueTranscriber.requestAccess()
        }
        applySpeechBackend()
    }

    /// Supplies the current sample-origin location tag (set by AppModel from SyncCenter).
    var locationProvider: (() -> LocationTag)?
    /// Uploads speech audio clips through SyncCenter chunked queue (set by AppModel).
    var speechAudioUploader: ((Data, SpeechLogEntry) async -> SyncCenter.EnqueueResult)?

    /// SyncCenter finished a queued clip (client_record_id == SpeechLogEntry.id).
    func speechUploadFinished(clientRecordID: String) {
        guard let id = UUID(uuidString: clientRecordID) else { return }
        speechStore.markUploaded(id: id, remoteAlertID: nil, summary: nil)
        speechLogs = speechStore.load()
    }

    func applySpeechBackend() {
        speechBackend.configure(
            enabled: settings.speechBackendEnabled,
            baseURL: settings.speechBackendURL,
            token: settings.effectiveAPIToken,
            deviceID: settings.cloudDeviceID,
            targets: settings.speechAlertTargets,
            signingSecret: settings.effectiveSigningSecret,
            bundleID: SoundGuardSecrets.configuredBundleID,
            device: DeviceProfile.capture(deviceID: settings.cloudDeviceID),
            location: locationProvider?() ?? .none
        )
        alertPollTask?.cancel()
        if settings.speechBackendEnabled {
            flushPendingSpeechUploads()
            alertPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    await self?.pollRemoteAlerts()
                }
            }
        } else {
            alertPollTask = nil
        }
    }

    func clearSpeechLogs() {
        speechGeneration += 1
        speechChain?.cancel()
        speechStore.clear()
        speechLogs = []
    }

    private func ingestConversation(_ clip: ConversationClip) {
        // Armed listening always keeps voiced segments, including speech that misses the target.
        guard !clip.samples.isEmpty else { return }
        let generation = speechGeneration
        let entryID = UUID()
        let audioSaved = SpeechClipStore.save(samples: clip.samples, id: entryID)
        let duration = max(0.3, Double(clip.samples.count) / ConversationRecorder.sampleRate)
        let placeholder = SpeechLogEntry(
            id: entryID,
            startedAt: clip.startedAt,
            endedAt: clip.endedAt,
            locale: "zh-CN",
            speakerCount: max(1, DialogueSegmenter.speakerCount(frames: clip.frames)),
            turns: [DialogueTurn(speaker: 1, text: "…", start: 0, end: duration)],
            uploadState: "transcribing",
            remoteAlertID: nil,
            analysisSummary: nil,
            audioSaved: audioSaved
        )
        speechStore.append(placeholder)
        speechLogs = speechStore.load()
        let previous = speechChain
        speechChain = Task { [speechStore] in
            await previous?.value
            guard !Task.isCancelled, generation == self.speechGeneration else { return }
            var entry = await DialogueTranscriber.transcribe(clip)
            entry.id = placeholder.id
            entry.startedAt = placeholder.startedAt
            entry.endedAt = placeholder.endedAt
            entry.audioSaved = placeholder.audioSaved || SpeechClipStore.exists(placeholder.id)
            // Empty ASR still stays pending for audio sync — never drop the clip.
            if entry.isAudioOnly {
                entry.turns = [
                    DialogueTurn(
                        speaker: 1,
                        text: SpeechLogEntry.audioOnlyPlaceholder,
                        start: 0,
                        end: duration
                    )
                ]
            }
            entry.uploadState = "pending"
            guard !Task.isCancelled, generation == self.speechGeneration else { return }
            speechStore.update(entry)
            guard generation == self.speechGeneration else { return }
            self.speechLogs = speechStore.load()
            // t388u: SAVE CONVERSATIONS implies upload; device token always satisfies hasCredentials.
            if self.settings.speechBackendEnabled || self.settings.speechLogEnabled {
                self.uploadSpeech(entry)
            }
        }
    }

    /// Public entry so SyncCenter can re-drive pending text uploads on reconnect.
    func flushPendingSpeech() {
        guard settings.speechBackendEnabled else { return }
        flushPendingSpeechUploads()
    }

    private func flushPendingSpeechUploads() {
        for entry in speechStore.pendingUploads() {
            uploadSpeech(entry)
        }
    }

    private func uploadSpeech(_ entry: SpeechLogEntry) {
        Task { [weak self] in
            guard let self else { return }
            // Prefer audio sync (supports empty transcript). Fall back to text-only when no clip.
            if entry.audioSaved || SpeechClipStore.exists(entry.id),
               let wav = SpeechClipStore.loadWAV(entry.id),
               let uploader = self.speechAudioUploader {
                // Upload the exact saved WAV bytes (no re-decode that could silently return nil).
                let outcome = await uploader(wav, entry)
                if outcome == .queued {
                    // Durable in the sync queue; SyncCenter retries and reports back via speechUploadFinished.
                    self.speechStore.markQueued(id: entry.id)
                    self.speechLogs = self.speechStore.load()
                    return
                }
                let ok = outcome == .uploaded
                if ok {
                    self.speechStore.markUploaded(
                        id: entry.id,
                        remoteAlertID: entry.remoteAlertID,
                        summary: entry.isAudioOnly ? SpeechLogEntry.audioOnlyPlaceholder : entry.plainTranscript
                    )
                    // Poll alerts shortly after — CompleteUpload analyzes when transcript is present.
                    if !entry.plainTranscript.isEmpty {
                        await self.pollRemoteAlerts()
                    }
                } else {
                    self.speechStore.markFailed(id: entry.id)
                }
                self.speechLogs = self.speechStore.load()
                return
            }
            // Text-only fallback (no audio clip on disk).
            guard !entry.plainTranscript.isEmpty else {
                self.speechStore.markFailed(id: entry.id)
                self.speechLogs = self.speechStore.load()
                return
            }
            let result = await self.speechBackend.uploadText(entry)
            switch result {
            case .success(let response):
                self.speechStore.markUploaded(
                    id: entry.id,
                    remoteAlertID: response.alertID,
                    summary: response.summary
                )
                self.speechLogs = self.speechStore.load()
                if response.hit {
                    self.handleSpeechAlert(response, fallbackName: "SPEECH HIT")
                }
            case .failure:
                self.speechStore.markFailed(id: entry.id)
                self.speechLogs = self.speechStore.load()
            }
        }
    }

    private func pollRemoteAlerts() async {
        guard settings.speechBackendEnabled else { return }
        let alerts = await speechBackend.fetchAlerts()
        for alert in alerts where alert.hit && !alert.acked {
            handleSpeechAlert(alert, fallbackName: alert.title.isEmpty ? "REMOTE ALERT" : alert.title)
            await speechBackend.ackAlert(id: alert.id)
        }
    }

    private func handleSpeechAlert(_ alert: SpeechAnalyzeResponse, fallbackName: String) {
        guard !phase.isAlarmSurface else { return }
        if settings.notificationsEnabled {
            alarmManager.prepareNotifications()
        }
        let snapshot = AlarmSnapshot(
            id: UUID(),
            soundName: alert.title.isEmpty ? fallbackName : alert.title,
            detectedAt: Date(),
            confidence: alert.confidence
        )
        dispatch(.cloudDetected(snapshot))
    }

    func applyCloudReview() {
        matching.setCloudReview(enabled: settings.cloudReviewEnabled)
        if settings.cloudReviewEnabled {
            cloud.start()
            cloud.refresh()
        } else {
            cloud.cancel()
            cloudPending = 0
        }
    }

    func applyListenKinds() {
        matching.setListenKinds(settings.listenKinds)
        // Selecting 人声 turns on conversation capture even without SPEECH LOG toggle.
        applySpeechLog()
        if settings.cloudReviewEnabled {
            cloud.refresh()
        }
    }

    func reloadTarget() {
        Task { @MainActor in
            await reloadTargetAsync()
        }
    }

    /// Rebuilds / contrasts templates off the main actor, then applies them on the DSP queue.
    func reloadTargetAsync() async {
        matching.resetSession()
        guard let sound = events.activeSound(),
              let data = events.templateData(id: sound.id) else {
            matching.clearTarget()
            hasActiveTarget = false
            return
        }
        let activeID = sound.id
        let fileName = sound.fileName
        let profile = sound.profile
        let threshold = settings.similarityThreshold
        let hits = settings.consecutiveHits
        let mode = settings.listenMode
        let kinds = settings.listenKinds
        let others: [(UUID, Data)] = events.sounds().compactMap { item in
            guard item.id != activeID, let blob = events.templateData(id: item.id) else { return nil }
            return (item.id, blob)
        }
        let fileURL = references.fileURL(for: fileName)
        targetGeneration += 1
        let generation = targetGeneration
        let references = self.references

        let built: (ReferenceTemplate, Data?)? = await withCheckedContinuation { continuation in
            templateQueue.async {
                guard let decoded = try? references.decodeTemplate(data) else {
                    continuation.resume(returning: nil)
                    return
                }
                var template = decoded
                var encodedUpdate: Data?
                if template.featureVersion < ReferenceTemplate.currentFeatureVersion,
                   FileManager.default.fileExists(atPath: fileURL.path),
                   let rebuilt = try? references.buildTemplate(from: fileURL, profile: profile).0,
                   let encoded = try? references.encode(rebuilt) {
                    template = rebuilt
                    encodedUpdate = encoded
                }
                let contra = others.compactMap { _, blob in try? references.decodeTemplate(blob) }
                if !contra.isEmpty {
                    let fitted = template.model.refit(contra: contra, pitchHz: template.pitchHz, pitched: template.pitched)
                    if fitted.isTrained {
                        template.model = fitted
                    }
                }
                continuation.resume(returning: (template, encodedUpdate))
            }
        }

        guard generation == targetGeneration else { return }
        guard let built else {
            matching.clearTarget()
            hasActiveTarget = false
            return
        }
        if let encoded = built.1 {
            try? events.updateTemplate(id: activeID, templateData: encoded)
        }
        matching.load(
            template: built.0,
            threshold: threshold,
            consecutiveHits: hits,
            mode: mode,
            listenKinds: kinds
        )
        hasActiveTarget = true
    }

    func prepareForPreview() throws {
        if capture.isRunning || standby.isRunning {
            // Session is already playAndRecord; just make sure output is the speaker, not the earpiece.
            session.routeToSpeaker()
            return
        }
        try session.keepCurrentSessionForPlayback()
        session.routeToSpeaker()
    }

    func preparePlaybackSession() throws {
        try session.configureForPlayback()
    }

    func startListening() {
        guard hasActiveTarget || recordsVoiceSpeech else {
            lastError = "Save a reference sound before arming."
            return
        }
        dispatch(.startTapped)
    }

    func stopListening() {
        dispatch(.stopTapped)
    }

    func reportVisualDetection(name: String, confidence: Double, proof: Data? = nil) {
        guard !phase.isAlarmSurface else { return }
        let snapshot = AlarmSnapshot(
            id: UUID(),
            soundName: name,
            detectedAt: Date(),
            confidence: confidence
        )
        // Written before the alarm starts so the notification can attach this file.
        if let proof {
            AlarmProofStore.save(proof, id: snapshot.id)
        }
        dispatch(.visualDetected(snapshot))
        guard activeAlarm?.id == snapshot.id else {
            AlarmProofStore.delete(snapshot.id)
            return
        }
    }

    func acknowledge() {
        dispatch(.acknowledgeTapped)
    }

    func reset() {
        dispatch(.resetTapped)
    }

    func consumeError() {
        lastError = nil
        machine.clearError()
    }

    /// Ignore microphone matches while a saved recording is playing out of the speaker.
    func beginPlaybackGuard() {
        suppressGeneration += 1
        suppressDetection = true
        suppressTask?.cancel()
        suppressTask = nil
        matching.flushDetectionState()
    }

    /// Keep ignoring for a short tail after playback, then clear hits gathered from that tail.
    func cancelPlaybackGuard() {
        suppressGeneration += 1
        suppressTask?.cancel()
        suppressTask = nil
        let generation = suppressGeneration
        matching.flushDetectionState()
        matching.whenIdle { [weak self] in
            guard let self, generation == self.suppressGeneration else { return }
            self.suppressDetection = false
        }
    }

    func endPlaybackGuard() {
        let generation = suppressGeneration
        suppressTask?.cancel()
        suppressTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, generation == self.suppressGeneration else { return }
            self.matching.flushDetectionState()
            self.matching.whenIdle { [weak self] in
                guard let self, generation == self.suppressGeneration else { return }
                self.suppressDetection = false
            }
        }
    }

    func handleSceneActive() {
        refreshSchedule()
        quietMode.evaluateNow()
        guard phase == .alarming else { return }
        try? session.configureForPlayback()
        alarmManager.applyOutput(quietMode.output, volume: settings.alarmVolume, tone: settings.alarmTone)
    }

    func refreshQuietMode() {
        quietMode.refresh(settings: settings, phase: phase)
        quietPosture = quietMode.output.posture
        presentsAlarm = quietMode.output.showFullAlarm
    }

    /// Starts or stops the microphone when the armed window opens or closes.
    /// An alarm that already fired is left latched.
    func refreshSchedule() {
        let open = settings.monitoringWindow.contains(Date())
        switch phase {
        case .monitoring where !open:
            dispatch(.windowClosed)
        case .outsideWindow where open:
            dispatch(.windowOpened)
        case .outsideWindow:
            if !standby.isRunning { standby.start() }
            armBoundaryTimer()
        default:
            armBoundaryTimer()
        }
    }

    private func restoreOpenEventIfNeeded() {
        guard let open = events.openEvent() else { return }
        let snapshot = AlarmSnapshot(
            id: open.id,
            soundName: open.soundName,
            detectedAt: open.detectedAt,
            confidence: open.confidence
        )
        if open.acknowledgedAt == nil {
            dispatch(.restoreUnacked(snapshot))
        } else {
            dispatch(.restoreAcked(snapshot))
        }
    }

    private func handleDetection(_ result: DetectionResult, clip: [Float]) {
        let name = events.activeSound()?.name ?? "TARGET"
        let snapshot = AlarmSnapshot(
            id: UUID(),
            soundName: name,
            detectedAt: Date(),
            confidence: result.confidence
        )
        dispatch(.targetDetected(snapshot))
        cloud.noteLocalAlarm(at: snapshot.detectedAt)
        // Ignored detections (already alarming, or outside the window) must not leave a clip.
        guard activeAlarm?.id == snapshot.id else { return }
        TriggerClipStore.save(samples: clip, id: snapshot.id)
        // t388u: target hits must also land in Speech Log + API when local save is on,
        // without waiting for the 5s conversation segment / voice formant gate.
        if settings.speechLogEnabled || settings.listenKinds.contains(.voice), !clip.isEmpty {
            let now = Date()
            let duration = max(0.3, Double(clip.count) / ConversationRecorder.sampleRate)
            ingestConversation(ConversationClip(
                samples: clip,
                frames: [DialogueFrame(time: 0, energy: 0.01, pitchHz: 0, pitchConfidence: 0, speech: true)],
                startedAt: now.addingTimeInterval(-duration),
                endedAt: now
            ))
        }
    }

    private func dispatch(_ event: AppEvent) {
        machine.setResumeFlags(afterReset: settings.resumeAfterReset, afterInterrupt: settings.resumeAfterInterrupt)
        let commands = machine.handle(event)
        for command in commands {
            execute(command)
        }
        if machine.state.phase == .resetting {
            matching.resetLatch()
            matching.resetSession()
            machine.handle(.resetCompleted).forEach(execute)
        }
        if event == .stopTapped, machine.state.phase == .idle, machine.state.activeAlarm != nil {
            matching.flushDetectionState()
            machine.clearActiveAlarm()
        }
        syncPublishedState()
    }

    private func handleCloud(_ item: CloudReviewItem) {
        guard !phase.isAlarmSurface else { return }
        let snapshot = AlarmSnapshot(
            id: UUID(),
            soundName: item.targetName,
            detectedAt: item.capturedAt,
            confidence: item.displayConfidence
        )
        dispatch(.cloudDetected(snapshot))
        guard activeAlarm?.id == snapshot.id else { return }
        cloud.consume(item.id)
        if !item.samples.isEmpty {
            TriggerClipStore.save(samples: item.samples, id: snapshot.id)
        }
    }

    private func execute(_ command: AppCommand) {
        switch command {
        case .requestPermission:
            requestMic()
        case .startCapture:
            startCapture()
        case .stopCapture:
            capture.stop()
            matching.finishConversation { clip in
                Task { @MainActor in
                    guard let clip else { return }
                    self.ingestConversation(clip)
                }
            }
            liveLevel = 0
            liveConfidence = 0
            hearingVoice = false
            heardKind = nil
            if machine.state.phase == .idle || machine.state.phase == .permissionDenied {
                cloud.cancel()
                standby.stop()
                session.deactivate()
            }
        case .enterStandby:
            capture.stop()
            liveLevel = 0
            liveConfidence = 0
            hearingVoice = false
            heardKind = nil
            // Stay on playAndRecord. A later switch back from `.playback` while locked
            // is rejected with OSStatus !int.
            try? session.configureForMonitoring()
            standby.start()
        case .leaveStandby:
            standby.stop()
        case .startAlarm(let snapshot):
            // The mic session is already active. If iOS refuses a mode change, still play.
            if settings.notificationsEnabled {
                alarmManager.prepareNotifications()
            }
            quietMode.refresh(settings: settings, phase: machine.state.phase)
            try? session.configureForPlayback()
            alarmManager.start(
                snapshot: snapshot,
                volume: settings.alarmVolume,
                notificationsEnabled: settings.notificationsEnabled,
                tone: settings.alarmTone,
                output: quietMode.output
            )
        case .stopAlarm:
            quietMode.userEndedAlarm()
            alarmManager.stop()
        case .persistDetection(let snapshot):
            try? events.insertDetection(snapshot)
        case .persistAcknowledgement:
            if let id = machine.state.activeAlarm?.id {
                try? events.markAcknowledged(id: id)
            }
        case .persistReset:
            if let id = machine.state.activeAlarm?.id {
                try? events.markReset(id: id)
            }
        }
    }

    private func requestMic() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            guard let coordinator = self else { return }
            Task { @MainActor in
                coordinator.dispatch(granted ? .permissionGranted : .permissionDenied)
            }
        }
    }

    private func startCapture() {
        guard settings.monitoringWindow.contains(Date()) else {
            dispatch(.windowClosed)
            return
        }
        standby.stop()
        captureStartTask?.cancel()
        captureStartTask = Task { @MainActor in
            await self.beginCaptureWithRetry()
        }
    }

    private func beginCaptureWithRetry() async {
        var lastError: Error?
        for attempt in 1...5 {
            if Task.isCancelled { return }
            do {
                try beginCapture(reload: attempt == 1)
                return
            } catch {
                lastError = error
                capture.stop()
                // Cold start often reports sampleRate 0 until the route settles.
                let delay = UInt64(attempt) * 90_000_000
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        if let lastError {
            dispatch(.captureFailed(AudioSessionController.message(for: lastError)))
        }
    }

    private func beginCapture(reload: Bool) throws {
        try session.configureForMonitoring()
        matching.resetSession()
        matching.discardRecentAudio()
        // Always record while armed (t388u). ensureEnabled survives the resets above.
        matching.setSpeechLog(enabled: true)
        matching.ensureSpeechLogEnabled()
        DialogueTranscriber.requestAccess()
        if reload {
            // Kick async reload; matching already has the last target if any.
            reloadTarget()
        }
        guard capture.hasUsableInput else {
            throw NSError(
                domain: "SoundGuard",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "Audio input is not ready yet"]
            )
        }
        try capture.start()
        dispatch(.captureStarted)
    }

    private func syncPublishedState() {
        phase = machine.state.phase
        activeAlarm = machine.state.activeAlarm
        if let error = machine.state.lastError {
            lastError = error
        }
        quietMode.refresh(settings: settings, phase: phase)
        quietPosture = quietMode.output.posture
        presentsAlarm = quietMode.output.showFullAlarm
        armBoundaryTimer()
    }

    private func armBoundaryTimer() {
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        guard phase == .monitoring || phase == .outsideWindow else { return }
        guard let delay = settings.monitoringWindow.secondsUntilBoundary(from: Date()) else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.refreshSchedule()
            }
        }
        timer.tolerance = min(1, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        boundaryTimer = timer
    }

    private func listenForSessionEvents() {
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let type = typeValue.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                guard let coordinator = self else { return }
                Task { @MainActor in
                    if type == .began {
                        coordinator.dispatch(.interruptionBegan)
                    } else if type == .ended {
                        coordinator.dispatch(.interruptionEnded)
                    }
                }
            }
        )
        observers.append(
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let coordinator = self else { return }
                Task { @MainActor in
                    if coordinator.phase == .monitoring, !coordinator.capture.isRunning {
                        coordinator.startCapture()
                    } else if coordinator.phase == .outsideWindow, !coordinator.standby.isRunning {
                        coordinator.standby.start()
                    }
                }
            }
        )
        observers.append(
            center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let coordinator = self else { return }
                Task { @MainActor in
                    coordinator.refreshSchedule()
                }
            }
        )
    }
}

final class MatchingPipeline: @unchecked Sendable {
    private let extractor = AudioFeatureExtractor()
    private let matcher = SoundMatcher()
    private let detection = DetectionEngine()
    private let queue = DispatchQueue(label: "soundguard.dsp", qos: .userInitiated)
    private var lastLevel: Float = 0
    private var listenMode: ListenMode = .sustained
    /// Last few seconds of microphone audio, copied only when a detection latches.
    private var recent: [Float] = []
    private let recentLimit = 16_000 * 5
    private var cloudReview = false
    private var referenceSummary = CloudReference(
        name: "",
        duration: 0,
        pitchHz: 0,
        pitched: false,
        partials: [],
        harmonicity: 0
    )
    private var reviewSimilarity = 0.0
    private var reviewEnergy = 0.0
    private var reviewSpeech = false
    private var reviewPartial = 0.0
    private var reviewHave = false
    private var reviewCues: [SoundKindCue] = []
    private var lastReviewEmit: TimeInterval = -10
    private var listenCues: [SoundKindCue] = []
    private var listenQuiet = 0
    private var conversations = ConversationRecorder()

    private func closeReview() {
        reviewHave = false
        reviewCues.removeAll(keepingCapacity: true)
    }

    private func closeListen() {
        listenCues.removeAll(keepingCapacity: true)
        listenQuiet = 0
    }

    /// Loud frames get a kind from the last ~400 ms. Quiet frames stay unlabeled.
    /// A tone with no speech flag is not forced into voice.
    private func labeled(_ score: MatchScore, frame: AudioFrameFeatures) -> MatchScore {
        var gated = score
        if frame.energy >= 0.0006 {
            listenQuiet = 0
            listenCues.append(SoundKindCue(frame))
            if listenCues.count > 40 {
                listenCues.removeFirst(listenCues.count - 40)
            }
            gated.kind = SoundKindClassifier.classify(listenCues, allowVoice: listenCues.contains(where: \.speech))
        } else {
            listenQuiet += 1
            if listenQuiet >= 20 {
                listenCues.removeAll(keepingCapacity: true)
            }
        }
        return gated
    }

    func setCloudReview(enabled: Bool) {
        queue.async { [self] in
            cloudReview = enabled
            if !enabled { closeReview() }
        }
    }

    func setListenKinds(_ kinds: Set<SoundKind>) {
        queue.async { [self] in
            detection.allowedKinds = kinds
            closeListen()
        }
    }

    func setSpeechLog(enabled: Bool) {
        queue.async { [self] in
            conversations.setEnabled(enabled)
        }
    }

    func ensureSpeechLogEnabled() {
        queue.async { [self] in
            conversations.ensureEnabled()
        }
    }

    func finishConversation(completion: @escaping (ConversationClip?) -> Void) {
        queue.async { [self] in
            completion(conversations.finish(now: Date()))
        }
    }

    func load(template: ReferenceTemplate, threshold: Double, consecutiveHits: Int, mode: ListenMode, listenKinds: Set<SoundKind>) {
        queue.sync {
            listenMode = mode
            matcher.load(template)
            extractor.harmonicHz = template.harmonicHz
            var parameters = DetectionParameters.default(for: template.profile)
            parameters.similarityThreshold = Float(threshold)
            parameters.consecutiveHits = max(2, consecutiveHits)
            detection.parameters = parameters
            detection.mode = mode
            detection.allowedKinds = listenKinds
            detection.referenceDuration = template.duration
            detection.templatePartials = template.partials
            detection.templateHarmonicity = template.harmonicity
            closeListen()
            referenceSummary = CloudReference(
                name: "",
                duration: template.duration,
                pitchHz: Double(template.pitchHz),
                pitched: template.pitched,
                partials: template.partials.map(Double.init),
                harmonicity: Double(template.harmonicity)
            )
            detection.resetLatch()
            detection.resetSession()
            extractor.reset()
        }
    }

    func clearTarget() {
        queue.sync {
            matcher.clear()
            extractor.harmonicHz = 0
            extractor.reset()
            detection.resetLatch()
            closeReview()
            closeListen()
            conversations.reset()
        }
    }

    func resetSession() {
        queue.async { [self] in
            extractor.reset()
            matcher.resetBuffer()
            detection.resetSession()
            closeReview()
            closeListen()
            // Do not reset conversations here; arm path uses discardRecentAudio for a clean slate.
        }
    }

    func resetLatch() {
        queue.async { [self] in
            detection.resetLatch()
            matcher.resetBuffer()
        }
    }

    /// Drop buffered features and any consecutive hits. Queued ahead of `whenIdle`.
    /// The recent-audio ring is left intact so a preview flush does not erase the trigger clip.
    func flushDetectionState() {
        queue.async { [self] in
            extractor.reset()
            matcher.resetBuffer()
            detection.resetLatch()
            detection.resetSession()
            closeReview()
            closeListen()
            // Keep conversations buffer — wiping here dropped Frank's SAVE CONVERSATIONS clips (t388u).
        }
    }

    /// Forget audio from before this capture session so a clip starts at arm time.
    func discardRecentAudio() {
        queue.async { [self] in
            recent.removeAll(keepingCapacity: true)
            closeReview()
            closeListen()
            conversations.reset()
        }
    }

    func whenIdle(_ body: @escaping @MainActor () -> Void) {
        queue.async {
            Task { @MainActor in
                body()
            }
        }
    }

    func process(samples: [Float], time: TimeInterval, completion: @escaping (DetectionResult?, Float, Float, [Float]?, Bool, SoundKind?, ReviewWindow?, [ConversationClip]) -> Void) {
        queue.async { [self] in
            recent.append(contentsOf: samples)
            if recent.count > recentLimit {
                recent.removeFirst(recent.count - recentLimit)
            }
            let frames = extractor.append(samples, streamTime: time)
            let clips = conversations.append(chunk: samples, frames: frames, streamTime: time, now: Date())
            var result: DetectionResult?
            var confidence: Float = 0
            var energy: Float = PCMConvert.rms(samples)
            var voice = false
            var heard: SoundKind?
            for frame in frames {
                let score = matcher.score(frame: frame)
                let shown = listenMode == .harmonic ? max(score.similarity, score.partialMatch) : score.similarity
                confidence = max(confidence, shown)
                energy = max(energy, score.energy)
                if score.speech { voice = true }
                let gated = labeled(score, frame: frame)
                if frame.energy >= 0.0006, let kind = gated.kind {
                    heard = kind
                }
                if result == nil {
                    result = detection.process(gated)
                }
                if cloudReview, result == nil, !score.pitchDropout {
                    let candidate = Double(shown)
                    if CloudReviewPolicy.shouldCapture(
                        similarity: candidate,
                        energy: Double(score.energy),
                        speech: score.speech
                    ) {
                        if !reviewHave || candidate > reviewSimilarity {
                            if !reviewHave { reviewCues.removeAll(keepingCapacity: true) }
                            reviewHave = true
                            reviewSimilarity = candidate
                            reviewEnergy = Double(score.energy)
                            reviewSpeech = score.speech
                            reviewPartial = Double(score.partialMatch)
                        }
                        if reviewHave {
                            reviewCues.append(SoundKindCue(frame))
                            if reviewCues.count > 48 {
                                reviewCues.removeFirst(reviewCues.count - 48)
                            }
                        }
                    }
                }
            }
            lastLevel = energy
            if voice { heard = .voice }
            if energy < 0.0006, !voice { heard = nil }
            let clip: [Float]? = result == nil ? nil : recent
            var review: ReviewWindow?
            if result != nil {
                closeReview()
            } else if cloudReview, reviewHave, time - lastReviewEmit >= 1, recent.count >= 1_600 {
                review = ReviewWindow(
                    similarity: reviewSimilarity,
                    energy: reviewEnergy,
                    speech: reviewSpeech,
                    partialMatch: reviewPartial,
                    kind: SoundKindClassifier.classify(reviewCues, allowVoice: reviewCues.contains(where: \.speech)),
                    samples: recent,
                    reference: referenceSummary
                )
                lastReviewEmit = time
                closeReview()
            }
            completion(result, min(1, energy * 8), confidence, clip, voice, heard, review, clips)
        }
    }
}
