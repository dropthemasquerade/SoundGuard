import SwiftUI

@MainActor
struct AlarmView: View {
    @Environment(AppModel.self) private var model
    @State private var hold: Double = 0

    var body: some View {
        let snapshot = model.coordinator.activeAlarm
        let acknowledged = model.coordinator.phase == .acknowledged
        TimelineView(.periodic(from: .now, by: 0.2)) { context in
            let elapsed = context.date.timeIntervalSince(snapshot?.detectedAt ?? context.date)
            ZStack {
                NeonBackground(pulse: !acknowledged)
                VStack(spacing: 18) {
                    ScrollView {
                        VStack(spacing: 18) {
                            Text(acknowledged ? "ACKNOWLEDGED" : "TARGET DETECTED")
                                .font(.system(size: 18, weight: .heavy, design: .monospaced))
                                .tracking(4)
                                .foregroundStyle(acknowledged ? SGTheme.cyan : SGTheme.red)
                                .shadow(color: SGTheme.red.opacity(acknowledged ? 0 : 0.9), radius: 12)
                                .padding(.top, 28)

                            Text(snapshot?.soundName ?? "UNKNOWN")
                                .font(.system(size: 34, weight: .heavy, design: .monospaced))
                                .foregroundStyle(SGTheme.text)
                                .multilineTextAlignment(.center)

                            if let id = snapshot?.id {
                                ProofPhoto(id: id, maxHeight: 280)
                            }

                            VStack(spacing: 10) {
                                metric("FIRST LOCK", Self.stamp.string(from: snapshot?.detectedAt ?? Date()))
                                metric("ELAPSED", format(elapsed))
                                metric("CONFIDENCE", String(format: "%.0f%%", (snapshot?.confidence ?? 0) * 100))
                                metric("STATE", model.coordinator.phase.codeName)
                            }
                            .padding(16)
                            .neonPanel(acknowledged ? SGTheme.cyan : SGTheme.red)

                            Text(alarmCopy)
                                .font(SGTheme.micro)
                                .foregroundStyle(SGTheme.dim)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }
                    }

                    if acknowledged {
                        NeonButton(title: "RESET LISTENING", color: SGTheme.cyan) {
                            model.resetAlarm()
                        }
                        stopButton
                    } else {
                        holdToAck
                        NeonButton(title: "ACKNOWLEDGE NOW", color: SGTheme.red) {
                            model.acknowledge()
                        }
                        stopButton
                    }
                }
                .padding(20)
            }
        }
    }

    private var alarmCopy: String {
        if model.coordinator.quietPosture == .handheldQuiet && model.coordinator.phase == .alarming {
            return "AUDIO IS HELD WHILE THE PHONE SEEMS HANDHELD.\nSETTING IT DOWN RESTORES THE ALARM IF YOU HAVE NOT ACKNOWLEDGED."
        }
        return "ALARM STAYS ON UNTIL YOU ACKNOWLEDGE OR STOP.\nSTOP TURNS LISTENING OFF SO YOU CAN ADJUST THE TARGET.\nRESET LISTENS AGAIN, AND A SOUND STILL PLAYING CAN ALARM IMMEDIATELY."
    }

    private var stopButton: some View {
        NeonButton(title: "STOP", color: SGTheme.magenta, filled: false) {
            model.stopAlarm()
        }
    }

    private var holdToAck: some View {
        VStack(spacing: 8) {
            Text("HOLD TO ACKNOWLEDGE")
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
            ZStack(alignment: .leading) {
                Capsule().fill(SGTheme.red.opacity(0.15)).frame(height: 16)
                Capsule().fill(SGTheme.red).frame(width: 280 * hold, height: 16)
            }
            .frame(width: 280)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        Task { @MainActor in
                            hold = min(1, hold + 0.04)
                            if hold >= 1 {
                                model.acknowledge()
                                hold = 0
                            }
                        }
                    }
                    .onEnded { _ in
                        Task { @MainActor in
                            if hold < 1 { hold = 0 }
                        }
                    }
            )
        }
    }

    private func metric(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).font(SGTheme.micro).foregroundStyle(SGTheme.dim)
            Spacer()
            Text(value).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(SGTheme.text)
        }
    }

    private func format(_ time: TimeInterval) -> String {
        let total = max(0, Int(time))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

/// Photo saved when a camera match latched. Sound alarms have no file, so the view stays empty.
struct ProofPhoto: View {
    var id: UUID
    var maxHeight: CGFloat = 180
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                VStack(alignment: .leading, spacing: 6) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: maxHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(SGTheme.cyan.opacity(0.85), lineWidth: 1)
                        )
                        .accessibilityLabel("Object seen at detection")
                    Text("OBJECT AT DETECTION")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                }
            }
        }
        .task(id: id) {
            image = UIImage(contentsOfFile: AlarmProofStore.url(for: id).path)
        }
    }
}
