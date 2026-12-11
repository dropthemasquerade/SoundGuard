import AVFoundation
import Foundation
import Observation
import QuartzCore
import UIKit

@Observable
@MainActor
final class VisualWatch {
    private(set) var targets: [VisualTarget] = []
    private(set) var running = false
    private(set) var boxes: [VisualBox] = []
    private(set) var videoSize = CGSize(width: 720, height: 1280)
    var wantsRun = false
    var matchThreshold: Float = 0.70
    var banner: String?

    let camera = CameraSession()

    private let library = VisualLibrary()
    private let scanner = VisualScanner()
    private var streak = VisualStreak()
    private var fired = false
    var onAlarm: ((String, Double, Data?) -> Void)?

    init() {
        let scanner = self.scanner
        scanner.onResult = { [weak self] boxes, size, proofs in
            self?.accept(boxes, videoSize: size, proofs: proofs)
        }
        camera.onFrame = { buffer in
            scanner.consume(buffer)
        }
    }

    /// Release the camera, then run `done` so a still shot can use it.
    func pauseForStillCapture(_ done: @escaping () -> Void) {
        running = false
        camera.stopForStillCapture(done)
    }

    func load() {
        targets = library.load()
        publishPrints()
    }

    func thumbnail(for target: VisualTarget) -> UIImage? {
        library.thumbnail(for: target)
    }

    func add(image: UIImage, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "OBJECT \(targets.count + 1)" : trimmed
        do {
            let printData = try ImagePrintStore.archive(image: image)
            let file = try library.writeJPEG(image, id: UUID())
            let target = VisualTarget(
                id: UUID(),
                name: title,
                createdAt: Date(),
                armed: true,
                imageFiles: [file],
                prints: [printData]
            )
            targets.insert(target, at: 0)
            try library.save(targets)
            publishPrints()
        } catch {
            banner = error.localizedDescription
        }
    }

    func addAngle(image: UIImage, to id: UUID) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        guard targets[index].prints.count < VisualTarget.maxAngles else {
            banner = "Each object can keep \(VisualTarget.maxAngles) angles."
            return
        }
        do {
            let printData = try ImagePrintStore.archive(image: image)
            let file = try library.writeJPEG(image, id: id)
            targets[index].prints.append(printData)
            targets[index].imageFiles.append(file)
            try library.save(targets)
            publishPrints()
        } catch {
            banner = error.localizedDescription
        }
    }

    func rename(id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[index].name = trimmed
        try? library.save(targets)
        publishPrints()
    }

    func setArmed(id: UUID, armed: Bool) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        targets[index].armed = armed
        try? library.save(targets)
        publishPrints()
        if running, !targets.contains(where: \.armed) {
            disarm()
            banner = "Arm at least one marked object."
        }
    }

    func delete(id: UUID) {
        guard let index = targets.firstIndex(where: { $0.id == id }) else { return }
        let removed = targets.remove(at: index)
        library.deleteFiles(for: removed)
        try? library.save(targets)
        publishPrints()
    }

    func arm() {
        guard targets.contains(where: \.armed) else {
            banner = "Mark an object, then arm it, before opening the camera."
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.banner = "Camera access is required to watch for marked objects."
                    return
                }
                self.wantsRun = true
                self.fired = false
                self.startSession()
            }
        }
    }

    func disarm() {
        wantsRun = false
        fired = false
        camera.stop()
        running = false
        boxes = []
        streak.reset()
    }

    /// Camera watch is foreground only. An alarm covers the preview and closes the session.
    func follow(phase: AppPhase, active: Bool) {
        let blocked = phase.isAlarmSurface || !active
        if blocked {
            camera.stop()
            running = false
            boxes = []
            streak.reset()
            if phase.isAlarmSurface {
                fired = true
            }
            return
        }
        fired = false
        guard wantsRun else { return }
        startSession()
    }

    private func startSession() {
        publishPrints()
        do {
            try camera.start()
            running = true
        } catch {
            running = false
            wantsRun = false
            banner = error.localizedDescription
        }
    }

    private func publishPrints() {
        let armed = targets.filter(\.armed).compactMap { target -> ScanTarget? in
            let prints = target.prints.compactMap(ImagePrintStore.unarchive)
            guard !prints.isEmpty else { return nil }
            return ScanTarget(id: target.id, name: target.name, prints: prints)
        }
        scanner.setTargets(armed)
    }

    private func accept(_ found: [VisualBox], videoSize: CGSize, proofs: [UUID: Data]) {
        guard running else { return }
        self.videoSize = videoSize
        let floor = max(0.58, matchThreshold - 0.05)
        boxes = found
            .filter { $0.similarity >= floor }
            .sorted { $0.similarity > $1.similarity }
        guard !fired else { return }
        guard let hit = streak.push(found, time: CACurrentMediaTime(), threshold: matchThreshold) else { return }
        fired = true
        onAlarm?(hit.name, Double(hit.similarity), proofs[hit.id])
    }
}
