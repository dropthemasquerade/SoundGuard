import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        ZStack {
            NeonBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("SYSTEM")
                        .font(SGTheme.title)
                        .foregroundStyle(SGTheme.blue)
                        .padding(.top, 18)

                    panel("MATCHING") {
                        Text("LISTEN MODE")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                        ForEach(ListenMode.allCases) { mode in
                            Button {
                                settings.listenMode = mode
                                model.applyDetectionSettings()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mode.title)
                                            .font(SGTheme.micro)
                                            .foregroundStyle(settings.listenMode == mode ? SGTheme.cyan : SGTheme.text)
                                        Text(mode.detail)
                                            .font(SGTheme.micro)
                                            .foregroundStyle(SGTheme.dim)
                                    }
                                    Spacer()
                                    if settings.listenMode == mode {
                                        Text("ON")
                                            .font(SGTheme.micro)
                                            .foregroundStyle(SGTheme.bg)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(SGTheme.cyan, in: Capsule())
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        Text("SINGLE is for a sound that happens once. It must match closely, then stop. A repeating similar sound and steady noise stay quiet. HARMONIC collects the target's overtones and uses that same one-sound rule, so the wrong stack does not alarm. Just after you arm, those two modes wait to see that the sound does not repeat. After the room has been quiet, they alarm shortly after it ends. Crop the reference to the one sound you want. HARMONIC needs a tone. SUSTAINED is the earlier streak match. Talking stays quiet unless VOICE is checked under LISTEN FOR, and the saved target still has to match. Each collected target trains a small on-device model. A matching pitch by itself does not alarm.")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                        labeled("SIMILARITY  \(Int(settings.similarityThreshold * 100))%") {
                            Slider(value: $settings.similarityThreshold, in: 0.62...0.94, step: 0.01)
                                .tint(SGTheme.cyan)
                                .onChange(of: settings.similarityThreshold) { _, _ in
                                    model.applyDetectionSettings()
                                }
                        }
                        if settings.listenMode == .sustained {
                            labeled("CONSECUTIVE HITS  \(settings.consecutiveHits)") {
                                Stepper("", value: $settings.consecutiveHits, in: 2...8)
                                    .onChange(of: settings.consecutiveHits) { _, _ in
                                        model.applyDetectionSettings()
                                    }
                            }
                        } else if settings.listenMode == .single {
                            Text("SINGLE STAYS AT OR ABOVE 86%, EVEN IF THE SLIDER IS LOWER.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("HARMONIC MATCHES THE OVERTONE MIX. THE SIMILARITY SLIDER DOES NOT GATE IT.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    panel("LISTEN FOR") {
                        ForEach(SoundKind.allCases) { kind in
                            Toggle(kind.title, isOn: listenKind(kind))
                        }
                        Text("VOICE is on by default. People talking is what this listens for. A saved target still has to match before speech alarms. Electronic, animal, mechanical, and instrument stay on so those sounds can still alarm when they match. Unchecked kinds do not alarm and are not sent for cloud review. Nothing alarms when every box is off.")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(SGTheme.cyan)

                    panel("SPEECH LOG") {
                        Toggle("SAVE CONVERSATIONS", isOn: $settings.speechLogEnabled)
                            .onChange(of: settings.speechLogEnabled) { _, _ in
                                model.applySpeechLog()
                            }
                        Text("On by default. Armed listening keeps recording. Every 5 seconds an audible slice is saved under LOG → SPEECH and uploaded. Voice and other heard sounds both count. You do not stop listening to save it. Up to \(DialogueSegmenter.maxSpeakers) speakers are kept apart by pitch. Silent slices are skipped. Mandarin is recognized first. Another on-device language is used only when the Mandarin model is missing. Alarms still require a target match. Recognition stays on this iPhone. Uncheck VOICE and turn this off to stop.")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle("BACKEND ANALYZE", isOn: $settings.speechBackendEnabled)
                            .onChange(of: settings.speechBackendEnabled) { _, _ in
                                model.applySpeechLog()
                            }
                        if settings.speechBackendEnabled {
                            TextField("https://admin.huangliji.tech/v1/hlj/client", text: $settings.speechBackendURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                                .onChange(of: settings.speechBackendURL) { _, _ in
                                    model.applySpeechLog()
                                }
                            Text("DEVICE ID  \(settings.cloudDeviceID)")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .lineLimit(1)
                                .textSelection(.enabled)
                            Text("TOKEN  \(DeviceCredentialStore.maskedToken())")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .lineLimit(1)
                            if settings.usesAutoDeviceToken {
                                Text("已自动生成设备唯一 Token，免登录直连。安装即可提交，无需填写 Secrets.xcconfig。")
                                    .font(SGTheme.micro)
                                    .foregroundStyle(SGTheme.cyan)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("当前使用手动/打包 Token（优先于设备自动 Token）。")
                                    .font(SGTheme.micro)
                                    .foregroundStyle(SGTheme.dim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            SecureField("OVERRIDE API TOKEN (optional)", text: $settings.speechBackendToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                                .onChange(of: settings.speechBackendToken) { _, _ in
                                    model.applySpeechLog()
                                }
                            SecureField("SIGNING SECRET (optional HMAC)", text: $settings.signingSecret)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                                .onChange(of: settings.signingSecret) { _, _ in
                                    model.applySpeechLog()
                                }
                            TextField("ALERT TARGETS (comma keywords)", text: $settings.speechAlertTargets)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                                .onChange(of: settings.speechAlertTargets) { _, _ in
                                    model.applySpeechLog()
                                }
                            Text("Pending speech logs upload as text or audio. A hit returns in the upload response and can also arrive via alert polling. Signing secret is optional when the server accepts per-device tokens.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(SGTheme.cyan)

                    panel("CONNECTIVITY") {
                        HStack {
                            Text("STATUS")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                            Spacer()
                            Text(model.sync.connectivity.status.display)
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.cyan)
                        }
                        if let rtt = model.sync.connectivity.rttMs {
                            Text("延迟 \(rtt) ms")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                        }
                        Text("待传 \(model.sync.pendingCount) 条")
                            .font(SGTheme.micro)
                            .foregroundStyle(model.sync.pendingCount > 0 ? SGTheme.magenta : SGTheme.dim)
                        if let at = model.sync.lastSyncAt {
                            Text("最近同步 \(at.formatted(.dateTime.hour().minute().second()))")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                        }
                        if let err = model.sync.lastError, !err.isEmpty {
                            Text("最近上传错误：" + err)
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.magenta)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let err = model.sync.connectivity.lastError {
                            Text(err)
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.magenta)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 12) {
                            Button("检测连通性") {
                                Task { await model.sync.checkConnectivity() }
                            }
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.cyan)
                            Button("立即同步") {
                                Task { await model.sync.syncNow() }
                            }
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.cyan)
                        }
                        Text("弱网时音频自动切成 64KB 分片续传，断网恢复后自动补传，只有服务端确认成功才出队。")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(SGTheme.cyan)

                    panel("SAMPLE LOCATION") {
                        Text("每条文字 / 音频样本都会带上这个地点标记，方便后台按位置搜索。")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("当前位置标签（如 客厅 / 前门 / 车间）", text: Binding(
                            get: { model.sync.location.label },
                            set: { newValue in
                                model.sync.location.label = newValue
                                model.sync.persistLocationSettings()
                            }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.text)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(LocationTagProvider.presets, id: \.self) { preset in
                                    Button(preset) {
                                        model.sync.location.label = preset
                                        model.sync.persistLocationSettings()
                                    }
                                    .font(SGTheme.micro)
                                    .foregroundStyle(model.sync.location.label == preset ? SGTheme.bg : SGTheme.cyan)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(model.sync.location.label == preset ? SGTheme.cyan : Color.clear, in: Capsule())
                                    .overlay(Capsule().stroke(SGTheme.cyan.opacity(0.5)))
                                }
                            }
                        }
                        Button("使用当前定位（仅本次请求授权）") {
                            model.sync.location.useCurrentLocation()
                            model.sync.persistLocationSettings()
                        }
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.magenta)
                        if !model.sync.location.statusText.isEmpty {
                            Text(model.sync.location.statusText)
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("启动时不会强制弹定位授权框；仅在点「使用当前定位」时请求一次 WhenInUse，并附带经纬度与反解析地点名。")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(SGTheme.cyan)

                    panel("CLOUD REVIEW") {

                        Toggle("SEND NEAR MISSES FOR REVIEW", isOn: $settings.cloudReviewEnabled)
                            .onChange(of: settings.cloudReviewEnabled) { _, _ in
                                model.applyCloudReview()
                            }
                        if settings.cloudReviewEnabled {
                            TextField("http://192.168.1.10:8780", text: $settings.cloudReviewURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                                .onChange(of: settings.cloudReviewURL) { _, _ in
                                    model.applyCloudReview()
                                }
                            SecureField("REVIEW TOKEN", text: $settings.cloudReviewToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.text)
                            Text("DEVICE  \(settings.cloudDeviceID)")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .lineLimit(1)
                            Text("A strong local match still alarms immediately when LISTEN FOR allows it. A near miss of a checked kind is labeled on the phone and can be compressed and uploaded. Unchecked kinds are dropped before upload. The review server stores the clip, can mirror it to the file server, and asks the AI gateway. A confident rejection is dropped. A match, an unsure answer, or no answer within 10 minutes alarms. Disarm cancels clips that have not alarmed yet. Force-quit pauses this until you open SoundGuard again. Leave the switch off until the review URL is set.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(SGTheme.cyan)

                    panel("ALARM") {
                        Toggle("HAPTICS", isOn: $settings.hapticsEnabled)
                        Toggle("NOTIFICATIONS", isOn: $settings.notificationsEnabled)
                        labeled("VOLUME  \(Int(settings.alarmVolume * 100))%") {
                            Slider(value: $settings.alarmVolume, in: 0.2...1.0)
                                .tint(SGTheme.magenta)
                        }
                        Text("ALARM TONE")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                        ForEach(AlarmTone.allCases) { tone in
                            Button {
                                settings.alarmTone = tone
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tone.title)
                                            .font(SGTheme.micro)
                                            .foregroundStyle(settings.alarmTone == tone ? SGTheme.cyan : SGTheme.text)
                                        Text(tone.detail)
                                            .font(SGTheme.micro)
                                            .foregroundStyle(SGTheme.dim)
                                    }
                                    Spacer()
                                    if settings.alarmTone == tone {
                                        Text("ON")
                                            .font(SGTheme.micro)
                                            .foregroundStyle(SGTheme.bg)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(SGTheme.cyan, in: Capsule())
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        Button(model.previewingTone == settings.alarmTone ? "STOP TONE" : "PREVIEW TONE") {
                            model.previewAlarmTone(settings.alarmTone)
                        }
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.magenta)
                        .disabled(model.coordinator.phase.isAlarmSurface)
                        Text("CLASSIC keeps the original loop. The other tones are generated on this phone.")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(SGTheme.cyan)

                    panel("HANDHELD QUIET") {
                        Toggle("SILENCE ALARM WHILE HELD", isOn: $settings.handheldQuietEnabled)
                            .onChange(of: settings.handheldQuietEnabled) { _, _ in
                                model.applyQuietSettings()
                            }
                        if settings.handheldQuietEnabled {
                            Toggle("KEEP HAPTICS WHILE QUIET", isOn: $settings.handheldQuietHapticsEnabled)
                                .onChange(of: settings.handheldQuietHapticsEnabled) { _, _ in
                                    model.applyQuietSettings()
                                }
                            labeled("RESUME DELAY  \(Int(settings.resumeDelaySeconds))s") {
                                Slider(value: $settings.resumeDelaySeconds, in: 0...15, step: 1)
                                    .tint(SGTheme.magenta)
                                    .onChange(of: settings.resumeDelaySeconds) { _, _ in
                                        model.applyQuietSettings()
                                    }
                            }
                            ForEach(QuietModeBehavior.allCases) { behavior in
                                Button {
                                    settings.quietModeBehavior = behavior
                                    model.applyQuietSettings()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(behavior.title)
                                                .font(SGTheme.micro)
                                                .foregroundStyle(settings.quietModeBehavior == behavior ? SGTheme.cyan : SGTheme.text)
                                            Text(behavior.detail)
                                                .font(SGTheme.micro)
                                                .foregroundStyle(SGTheme.dim)
                                        }
                                        Spacer()
                                        if settings.quietModeBehavior == behavior {
                                            Text("ON")
                                                .font(SGTheme.micro)
                                                .foregroundStyle(SGTheme.bg)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(SGTheme.cyan, in: Capsule())
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            Text("This is an estimate from motion, not a guarantee the phone is in a hand. A brief shake does not count. Unknown or a stopped sensor does not mute. Listening keeps running, and a match is still logged. After the phone seems set down, an open alarm waits RESUME DELAY, then sounds again. Lock-screen audio can continue, but motion updates can stop in the background. When they stop, the alarm is not left silent. Force-quit or reboot stops both.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(SGTheme.cyan)

                    panel("ACTIVE HOURS") {
                        Toggle("LIMIT LISTENING TO A WINDOW", isOn: $settings.scheduleEnabled)
                            .onChange(of: settings.scheduleEnabled) { _, _ in
                                model.applySchedule()
                            }
                        if settings.scheduleEnabled {
                            labeled("START  \(MonitoringWindow.clock(settings.windowStartMinutes))") {
                                DatePicker(
                                    "START",
                                    selection: minutesBinding(\.windowStartMinutes),
                                    displayedComponents: .hourAndMinute
                                )
                                .labelsHidden()
                            }
                            labeled("END  \(MonitoringWindow.clock(settings.windowEndMinutes))") {
                                DatePicker(
                                    "END",
                                    selection: minutesBinding(\.windowEndMinutes),
                                    displayedComponents: .hourAndMinute
                                )
                                .labelsHidden()
                            }
                            Text("Listening runs only from START until END, including a range that passes midnight. The same start and end means all day. An alarm that already fired stays on until you acknowledge or stop it. Stop turns listening off. Reset listens again. While armed outside the window, SoundGuard stays awake so the microphone can start on time. Force-quit or reboot still stops it.")
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(SGTheme.cyan)

                    panel("RESUME") {
                        Toggle("RESUME AFTER RESET", isOn: $settings.resumeAfterReset)
                        Toggle("RESUME AFTER INTERRUPT", isOn: $settings.resumeAfterInterrupt)
                    }
                    .tint(SGTheme.cyan)

                    panel("LIMITS") {
                        Text("Feature matching works for stable beeps, chimes, and repeating alerts. It is not a general speech or open-set classifier. The camera matches objects you tap in a sample photo and only runs while SoundGuard is open. A match keeps a photo of that object on the alarm, the notification, and the event log. Background listening needs an active audio session and stops if you force-quit, reboot, or iOS suspends the process. Notifications are best-effort and are not a guaranteed alarm channel.")
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Text(settings.cloudReviewEnabled ? "SOUNDGUARD  ·  CLOUD REVIEW ON  ·  iOS 17+" : "SOUNDGUARD  ·  LOCAL FIRST  ·  iOS 17+")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func panel(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: title)
            content()
        }
        .padding(16)
        .neonPanel(SGTheme.blue)
    }

    private func listenKind(_ kind: SoundKind) -> Binding<Bool> {
        Binding(
            get: { model.settings.listenKinds.contains(kind) },
            set: { on in
                var next = model.settings.listenKinds
                if on { next.insert(kind) } else { next.remove(kind) }
                model.settings.listenKinds = next
                model.applyListenKinds()
            }
        )
    }

    private func minutesBinding(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minutes = model.settings[keyPath: keyPath]
                return Calendar.current.date(from: DateComponents(hour: minutes / 60, minute: minutes % 60)) ?? Date()
            },
            set: { newValue in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                model.settings[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                model.applySchedule()
            }
        )
    }

    private func labeled(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
            content()
        }
    }
}
