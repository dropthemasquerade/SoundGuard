import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SoundsView: View {
    @Environment(AppModel.self) private var model
    @State private var showRecord = false
    @State private var showImporter = false
    @State private var capturePreset: NotificationPreset?
    @State private var shareItem: SharedAudio?

    var body: some View {
        ZStack {
            NeonBackground()
            VStack(alignment: .leading, spacing: 16) {
                Text("TARGETS")
                    .font(SGTheme.title)
                    .foregroundStyle(SGTheme.cyan)
                    .padding(.top, 18)
                Text("Record a beep, import a file, or capture a classic message alert.")
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.dim)

                HStack(spacing: 10) {
                    NeonButton(title: "RECORD", color: SGTheme.cyan) { showRecord = true }
                    NeonButton(title: "IMPORT", color: SGTheme.magenta, filled: false) { showImporter = true }
                }

                presetStrip

                if model.sounds.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            if model.activeSound == nil {
                                specificTargetOff
                            }
                            ForEach(model.sounds) { sound in
                                soundCard(sound)
                            }
                        }
                        .padding(.bottom, 24)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
        }
        .sheet(isPresented: $showRecord, onDismiss: { model.cancelRecording() }) {
            RecordSoundView()
                .environment(model)
        }
        .sheet(item: $capturePreset, onDismiss: { model.cancelRecording() }) { preset in
            RecordSoundView(preset: preset)
                .environment(model)
        }
        .sheet(
            item: Binding(
                get: { model.libraryDraft },
                set: { draft in
                    if draft == nil {
                        model.discardLibraryDraft()
                    } else {
                        model.libraryDraft = draft
                    }
                }
            ),
            onDismiss: { model.discardLibraryDraft() }
        ) { draft in
            CaptureEditorView(
                samples: draft.samples,
                name: draft.name,
                profile: draft.profile,
                truncated: draft.truncated,
                canRetake: false,
                onCancel: { model.discardLibraryDraft() },
                onSave: { name, profile, edit in
                    model.saveLibraryDraft(name: name, profile: profile, edit: edit)
                }
            )
            .environment(model)
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(url: item.url)
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.audio, .wav, .mpeg4Audio, .mp3, .aiff],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.stageImport(from: url)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("NO REFERENCE LOADED")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(SGTheme.cyan)
            Text("Tap a message tone and play the original alert next to this iPhone.")
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .neonPanel(SGTheme.blue)
        .padding(.top, 20)
    }

    private var presetStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "MESSAGE TONES")
            Text("Play the original alert beside this iPhone. The recording is the target.")
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(NotificationPreset.catalog) { preset in
                        presetChip(preset)
                    }
                }
            }
        }
    }

    private func presetChip(_ preset: NotificationPreset) -> some View {
        let saved = model.sounds.contains { $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }
        let active = model.activeSound?.name.caseInsensitiveCompare(preset.name) == .orderedSame
        return Button {
            if let existing = model.sounds.first(where: { $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }) {
                model.activate(existing)
            } else {
                capturePreset = preset
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(preset.name.uppercased())
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(active ? SGTheme.bg : SGTheme.text)
                Text(preset.hint.uppercased())
                    .font(SGTheme.micro)
                    .foregroundStyle(active ? SGTheme.bg.opacity(0.72) : SGTheme.dim)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                active ? SGTheme.cyan : (saved ? SGTheme.cyan.opacity(0.16) : SGTheme.panel),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(saved ? SGTheme.cyan : SGTheme.blue, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func soundCard(_ sound: ReferenceSound) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(sound.name)
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(SGTheme.text)
                    Text("\(sound.profile.title)  ·  \(String(format: "%.1fs", sound.duration))")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                }
                Spacer()
            }
            Toggle(isOn: Binding(
                get: { sound.isActive },
                set: { enabled in model.setTargetMatching(sound, enabled: enabled) }
            )) {
                Text(sound.isActive ? "MATCHING THIS TARGET" : "MATCH THIS TARGET")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(sound.isActive ? SGTheme.cyan : SGTheme.text)
            }
            .tint(sound.isActive ? SGTheme.cyan : SGTheme.magenta)
            .accessibilityLabel(sound.isActive ? "Stop matching \(sound.name)" : "Match \(sound.name)")
            if !sound.isActive, model.activeSound == nil {
                Text("NOT MATCHING A SPECIFIC TARGET")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(SGTheme.magenta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                let playing = model.previewingID == sound.id
                IconActionButton(
                    systemName: playing ? "stop.fill" : "play.fill",
                    label: playing ? "Stop" : "Play",
                    color: SGTheme.cyan,
                    filled: playing
                ) {
                    if playing {
                        model.stopPreview()
                    } else {
                        model.preview(sound)
                    }
                }
                IconActionButton(systemName: "slider.horizontal.3", label: "Edit", color: SGTheme.blue) {
                    model.stageExisting(sound)
                }
                Spacer(minLength: 0)
                IconActionButton(systemName: "square.and.arrow.up", label: "Export", color: SGTheme.magenta) {
                    if let url = model.exportURL(for: sound) {
                        shareItem = SharedAudio(url: url)
                    }
                }
                IconActionButton(systemName: "trash", label: "Delete", color: SGTheme.red) {
                    model.delete(sound)
                }
            }
        }
        .padding(14)
        .neonPanel(sound.isActive ? SGTheme.cyan : (model.activeSound == nil ? SGTheme.magenta : SGTheme.blue))
    }

    private var specificTargetOff: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("NOT MATCHING A SPECIFIC TARGET")
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(SGTheme.magenta)
            Text("Saved sounds stay in the list. Listening still records speech and will not alarm on these targets until you turn one back on.")
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .neonPanel(SGTheme.magenta)
    }
}
