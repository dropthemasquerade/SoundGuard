import CoreVideo
import Foundation
import Vision

struct ScanTarget: Equatable {
    var id: UUID
    var name: String
    var prints: [VNFeaturePrintObservation]

    static func == (lhs: ScanTarget, rhs: ScanTarget) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.prints.count == rhs.prints.count
    }
}

/// Compares one camera frame with every armed object and returns a box plus similarity for each.
final class VisualScanner {
    private let lock = NSLock()
    private var targets: [ScanTarget] = []
    private var busy = false
    var onResult: (([VisualBox], CGSize, [UUID: Data]) -> Void)?

    func setTargets(_ targets: [ScanTarget]) {
        lock.lock()
        self.targets = targets
        lock.unlock()
    }

    func consume(_ buffer: CVPixelBuffer) {
        lock.lock()
        if busy || targets.isEmpty {
            lock.unlock()
            return
        }
        busy = true
        let snapshot = targets
        lock.unlock()
        let boxes = scan(buffer: buffer, targets: snapshot)
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        // The buffer is only valid until this call returns. Encode the proof before hopping to the main actor.
        let proofs = proofJPEGs(buffer: buffer, boxes: boxes)
        lock.lock()
        busy = false
        let callback = onResult
        lock.unlock()
        Task { @MainActor in
            callback?(boxes, size, proofs)
        }
    }

    /// Photos of the boxes that could latch this look. The streak decides which one, if any, is kept.
    private func proofJPEGs(buffer: CVPixelBuffer, boxes: [VisualBox]) -> [UUID: Data] {
        let ranked = boxes
            .sorted { $0.similarity > $1.similarity }
            .filter { $0.similarity >= 0.50 }
            .prefix(6)
        var proofs: [UUID: Data] = [:]
        for box in ranked {
            if let data = FrameProof.jpeg(buffer: buffer, box: box) {
                proofs[box.id] = data
            }
        }
        return proofs
    }

    func scan(buffer: CVPixelBuffer, targets: [ScanTarget]) -> [VisualBox] {
        guard !targets.isEmpty else { return [] }
        let foreground = foregroundRegions(buffer)
        var regions = ScanGrid.distinct(foreground.map(\.roi) + salientRegions(buffer))
        if regions.isEmpty {
            regions = ScanGrid.coarse()
        }
        let coarse = score(buffer: buffer, regions: regions, targets: targets)
        var scores = coarse
        let leaders = ScanGrid.bestPerTarget(coarse).prefix(4)
        for leader in leaders where leader.similarity >= 0.50 {
            let children = ScanGrid.refine(leader.rect)
            guard !children.isEmpty else { continue }
            let only = targets.filter { $0.id == leader.targetID }
            scores.append(contentsOf: score(buffer: buffer, regions: children, targets: only))
        }
        return ScanGrid.bestPerTarget(scores).map { score in
            let rect = ScanGrid.topLeft(score.rect)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let contour = foreground.first { $0.bounds.contains(center) }?.contour ?? []
            return VisualBox(
                id: score.targetID,
                name: score.name,
                similarity: score.similarity,
                rect: rect,
                contour: contour
            )
        }
    }

    /// Tight object boxes from the foreground mask. The feature print uses a slightly inset window.
    private func foregroundRegions(_ buffer: CVPixelBuffer) -> [(roi: CGRect, bounds: CGRect, contour: [CGPoint])] {
        let request = VNGenerateForegroundInstanceMaskRequest()
        request.revision = VNGenerateForegroundInstanceMaskRequestRevision1
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first,
              observation.allInstances.count > 0 else { return [] }
        let grid = InstanceMaskReader.labels(from: observation.instanceMask)
        let objects = InstanceOutline.scan(width: grid.width, height: grid.height, labels: grid.labels).objects
        return objects.prefix(12).map { object in
            let bounds = ScanGrid.clamp(object.bounds)
            let inset = bounds.insetBy(dx: bounds.width * 0.08, dy: bounds.height * 0.08)
            let inner = inset.width >= 0.04 && inset.height >= 0.04 ? ScanGrid.clamp(inset) : bounds
            return (ScanGrid.topLeft(inner), bounds, object.contour)
        }
    }

    private func salientRegions(_ buffer: CVPixelBuffer) -> [CGRect] {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        try? handler.perform([request])
        let objects = (request.results?.first as? VNSaliencyImageObservation)?.salientObjects ?? []
        return objects.map { ScanGrid.clamp($0.boundingBox) }.filter { $0.width >= 0.08 && $0.height >= 0.08 }
    }

    private func score(buffer: CVPixelBuffer, regions: [CGRect], targets: [ScanTarget]) -> [WindowScore] {
        let usable = regions.filter { $0.width > 0.05 && $0.height > 0.05 }
        guard !usable.isEmpty, !targets.isEmpty else { return [] }
        let requests = usable.map { ImagePrintStore.makeRequest(region: $0) }
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
        try? handler.perform(requests)
        var scores: [WindowScore] = []
        for (region, request) in zip(usable, requests) {
            guard let observation = request.results?.first as? VNFeaturePrintObservation else { continue }
            for target in targets {
                guard let distance = nearest(observation, to: target.prints) else { continue }
                scores.append(WindowScore(
                    targetID: target.id,
                    name: target.name,
                    similarity: FeatureDistance.similarity(distance: distance),
                    rect: region
                ))
            }
        }
        return scores
    }

    private func nearest(_ live: VNFeaturePrintObservation, to prints: [VNFeaturePrintObservation]) -> Float? {
        var best: Float?
        for print in prints {
            guard let distance = ImagePrintStore.distance(between: live, and: print) else { continue }
            best = min(best ?? distance, distance)
        }
        return best
    }
}
