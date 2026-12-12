import SwiftUI

@MainActor
struct EventsView: View {
    @Environment(AppModel.self) private var model
    @State private var page = Page.alarms

    private enum Page {
        case alarms
        case speech
    }

    var body: some View {
        ZStack {
            NeonBackground()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(page == .alarms ? "EVENT LOG" : "SPEECH LOG")
                        .font(SGTheme.title)
                        .foregroundStyle(SGTheme.magenta)
                    Spacer()
                    if page == .alarms, !model.eventLog.isEmpty {
                        Button("PURGE") { model.clearHistory() }
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                    }
                    if page == .speech, !model.coordinator.speechLogs.isEmpty {
                        Button("PURGE") { model.clearSpeechLogs() }
                            .font(SGTheme.micro)
                            .foregroundStyle(SGTheme.dim)
                    }
                }
                .padding(.top, 18)

                HStack(spacing: 16) {
                    pageButton("ALARMS", on: page == .alarms) { page = .alarms }
                    pageButton("SPEECH", on: page == .speech) { page = .speech }
                }

                if page == .alarms {
                    alarmList
                } else {
                    speechList
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var alarmList: some View {
        Group {
            if model.eventLog.isEmpty {
                empty("NO ALARMS RECORDED", "Detections stay listed with the triggering sound, confidence, acknowledge time, duration, and a photo when the camera matched an object.")
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.eventLog) { event in
                            eventCard(event)
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private var speechList: some View {
        Group {
            if model.coordinator.speechLogs.isEmpty {
                empty("NO CONVERSATIONS YET", "Arm listening and leave it on. Every 15 seconds a slice is saved here and sent to the backend. You do not tap stop to save. One speaker and a conversation use the same slice. Mandarin is recognized first.")
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(model.coordinator.speechLogs) { entry in
                            speechCard(entry)
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func empty(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(SGTheme.cyan)
            Text(detail)
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .neonPanel(SGTheme.blue)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func pageButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(SGTheme.micro)
                .foregroundStyle(on ? SGTheme.bg : SGTheme.dim)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(on ? SGTheme.cyan : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(SGTheme.cyan.opacity(on ? 0 : 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func speechCard(_ entry: SpeechLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entry.isAudioOnly ? "AUDIO ONLY" : "\(entry.speakerCount) SPEAKERS")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(SGTheme.text)
                Spacer()
                Text(entry.uploadState == "pending" ? "NOT UPLOADED" : entry.uploadState.uppercased())
                    .font(SGTheme.micro)
                    .foregroundStyle(entry.uploadState == "failed" ? SGTheme.magenta : SGTheme.cyan)
            }
            if entry.uploadState != "uploaded", let err = model.sync.lastError, !err.isEmpty {
                Text(err)
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.magenta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            row("HEARD", Self.stamp.string(from: entry.startedAt))
            Text(entry.text)
                .font(SGTheme.micro)
                .foregroundStyle(entry.isAudioOnly ? SGTheme.dim : SGTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            if entry.audioSaved || SpeechClipStore.exists(entry.id) {
                Button(model.previewingID == entry.id ? "STOP CLIP" : "PLAY CLIP") {
                    if model.previewingID == entry.id {
                        model.stopPreview()
                    } else {
                        model.playSpeechClip(id: entry.id)
                    }
                }
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.cyan)
            } else {
                Text("NO CLIP")
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.dim)
            }
        }
        .padding(14)
        .neonPanel(SGTheme.blue)
    }

    private func eventCard(_ event: AlarmEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(event.soundName)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(SGTheme.text)
                Spacer()
                Text(event.status)
                    .font(SGTheme.micro)
                    .foregroundStyle(event.status == "ALARMING" ? SGTheme.red : SGTheme.cyan)
            }
            row("DETECTED", Self.stamp.string(from: event.detectedAt))
            if let ack = event.acknowledgedAt {
                row("ACK", Self.stamp.string(from: ack))
            }
            if let reset = event.resetAt {
                row("RESET", Self.stamp.string(from: reset))
            }
            row("CONFIDENCE", String(format: "%.0f%%", event.confidence * 100))
            row("DURATION", String(format: "%.0fs", event.duration))
            ProofPhoto(id: event.id, maxHeight: 160)
            if TriggerClipStore.exists(event.id) {
                Button(model.previewingID == event.id ? "STOP CLIP" : "PLAY CLIP") {
                    if model.previewingID == event.id {
                        model.stopPreview()
                    } else {
                        model.playTrigger(id: event.id)
                    }
                }
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.cyan)
            } else {
                Text("NO CLIP")
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.dim)
            }
            ConfidenceBar(value: event.confidence)
        }
        .padding(14)
        .neonPanel(event.isOpen ? SGTheme.red : SGTheme.blue)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).font(SGTheme.micro).foregroundStyle(SGTheme.dim)
            Spacer()
            Text(value).font(SGTheme.micro).foregroundStyle(SGTheme.text)
        }
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss  yyyy-MM-dd"
        return formatter
    }()
}
