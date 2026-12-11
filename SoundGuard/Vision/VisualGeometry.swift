import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One marked object found in a camera frame.
struct VisualBox: Identifiable, Equatable {
    var id: UUID
    var name: String
    var similarity: Float
    /// Normalized rect. Origin is the top-left, matching the camera preview.
    var rect: CGRect
    /// Outline of the same object, top-left normalized. Empty when only the rect is known.
    var contour: [CGPoint] = []
}

struct WindowScore: Equatable {
    var targetID: UUID
    var name: String
    var similarity: Float
    /// Normalized rect. Origin is the bottom-left, matching Vision's region of interest.
    var rect: CGRect
}

enum FeatureDistance {
    /// iOS 17 feature prints are unit vectors. Euclidean distance `d` is cosine `1 - d²/2`.
    static func similarity(distance: Float) -> Float {
        guard distance.isFinite, distance >= 0 else { return 0 }
        let cosine = 1 - (distance * distance) / 2
        return min(1, max(0, cosine))
    }
}

enum ScanGrid {
    /// Full frame plus overlapping quadrants and a center crop.
    static func coarse() -> [CGRect] {
        [
            CGRect(x: 0, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: 0.72, height: 0.72),
            CGRect(x: 0.28, y: 0, width: 0.72, height: 0.72),
            CGRect(x: 0, y: 0.28, width: 0.72, height: 0.72),
            CGRect(x: 0.28, y: 0.28, width: 0.72, height: 0.72),
            CGRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64)
        ]
    }

    /// Split a promising window so the circle can tighten onto the object.
    static func refine(_ rect: CGRect) -> [CGRect] {
        let width = rect.width / 2
        let height = rect.height / 2
        guard width >= 0.06, height >= 0.06 else { return [] }
        var rects = [
            CGRect(x: rect.minX, y: rect.minY, width: width, height: height),
            CGRect(x: rect.midX, y: rect.minY, width: width, height: height),
            CGRect(x: rect.minX, y: rect.midY, width: width, height: height),
            CGRect(x: rect.midX, y: rect.midY, width: width, height: height)
        ]
        for fraction in [0.18, 0.32] as [CGFloat] {
            let inset = rect.insetBy(dx: rect.width * fraction, dy: rect.height * fraction)
            if inset.width >= 0.06, inset.height >= 0.06 {
                rects.append(inset)
            }
        }
        return rects.map(clamp)
    }

    /// Keep the smaller box when two windows land on the same object.
    static func distinct(_ rects: [CGRect]) -> [CGRect] {
        let candidates = rects.map { clamp($0) }.filter { rect in
            rect.width >= 0.04 && rect.height >= 0.04
        }
        let sorted = candidates.sorted { lhs, rhs in
            lhs.width * lhs.height < rhs.width * rhs.height
        }
        var kept: [CGRect] = []
        for rect in sorted {
            if kept.contains(where: { overlap($0, rect) > 0.55 }) { continue }
            let rectArea = rect.width * rect.height
            let coversSmaller = kept.contains { smaller in
                let smallerArea = smaller.width * smaller.height
                return containsMost(rect, of: smaller) && rectArea > smallerArea * 2
            }
            if coversSmaller { continue }
            kept.append(rect)
        }
        return kept
    }

    private static func containsMost(_ container: CGRect, of inner: CGRect) -> Bool {
        let inter = container.intersection(inner)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
        let innerArea = inner.width * inner.height
        guard innerArea > 0 else { return false }
        return inter.width * inter.height >= innerArea * 0.7
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let union = a.width * a.height + b.width * b.height - interArea
        guard union > 0 else { return 0 }
        return interArea / union
    }

    static func clamp(_ rect: CGRect) -> CGRect {
        let x = min(1, max(0, rect.minX))
        let y = min(1, max(0, rect.minY))
        let maxX = min(1, max(x, rect.maxX))
        let maxY = min(1, max(y, rect.maxY))
        return CGRect(x: x, y: y, width: max(0, maxX - x), height: max(0, maxY - y))
    }

    static func topLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Keep the strongest window per object. A slightly weaker but tighter window wins, so the circle sits on the object.
    static func bestPerTarget(_ scores: [WindowScore]) -> [WindowScore] {
        var best: [UUID: WindowScore] = [:]
        for score in scores {
            guard let current = best[score.targetID] else {
                best[score.targetID] = score
                continue
            }
            if prefers(score, over: current) {
                best[score.targetID] = score
            }
        }
        return best.values.sorted { $0.similarity > $1.similarity }
    }

    /// A clearly better score wins. A much tighter window also wins when the score stays close.
    static func prefers(_ score: WindowScore, over current: WindowScore) -> Bool {
        if score.similarity > current.similarity + 0.03 { return true }
        let currentArea = current.rect.width * current.rect.height
        guard currentArea > 0 else { return true }
        let tighter = score.rect.width * score.rect.height < currentArea * 0.65
        return tighter && score.similarity + 0.05 >= current.similarity
    }
}

enum ImageCrop {
    /// Pixel rect for a top-left normalized mark. Nil when the crop would be under `minimum` pixels.
    static func pixelRect(imageSize: CGSize, normalizedTopLeft rect: CGRect, minimum: CGFloat = 8) -> CGRect? {
        guard imageSize.width >= minimum, imageSize.height >= minimum else { return nil }
        let clamped = ScanGrid.clamp(rect)
        let pixel = CGRect(
            x: clamped.minX * imageSize.width,
            y: clamped.minY * imageSize.height,
            width: clamped.width * imageSize.width,
            height: clamped.height * imageSize.height
        ).integral
        let safe = pixel.intersection(CGRect(origin: .zero, size: imageSize))
        guard !safe.isNull, safe.width >= minimum, safe.height >= minimum else { return nil }
        return safe
    }

    /// Grow a normalized rect by `fraction` of its size, then keep it inside the photo.
    static func padded(_ rect: CGRect, fraction: CGFloat = 0.03) -> CGRect {
        let clamped = ScanGrid.clamp(rect)
        return ScanGrid.clamp(clamped.insetBy(dx: -clamped.width * fraction, dy: -clamped.height * fraction))
    }

    /// Crop used for the photo saved when an object matches. It keeps the object and some of the frame around it.
    static func proofRect(_ rect: CGRect) -> CGRect {
        let object = ScanGrid.clamp(rect)
        var result = padded(object, fraction: 0.28)
        let minSide: CGFloat = 0.34
        if result.width < minSide {
            result = result.insetBy(dx: -(minSide - result.width) / 2, dy: 0)
        }
        if result.height < minSide {
            result = result.insetBy(dx: 0, dy: -(minSide - result.height) / 2)
        }
        if result.minX < 0 { result.origin.x = 0 }
        if result.minY < 0 { result.origin.y = 0 }
        if result.maxX > 1 { result.origin.x -= result.maxX - 1 }
        if result.maxY > 1 { result.origin.y -= result.maxY - 1 }
        return ScanGrid.clamp(result)
    }
}

/// One foreground item found on a sample photo.
struct SampleObject: Identifiable, Equatable, Sendable {
    var instance: Int
    var bounds: CGRect
    var contour: [CGPoint]
    var anchor: CGPoint
    var id: Int { instance }
}

/// Label map from a foreground-instance mask, plus the items worth showing.
struct SampleScan: Equatable, Sendable {
    var width: Int
    var height: Int
    var labels: [UInt8]
    var objects: [SampleObject]

    /// Instance under a top-left normalized point. A near miss still counts.
    func instance(at point: CGPoint) -> Int? {
        guard width > 0, height > 0, labels.count == width * height else { return nil }
        guard point.x >= 0, point.y >= 0, point.x < 1, point.y < 1 else { return nil }
        let slop = max(1, min(width, height) / 80)
        let cx = min(width - 1, max(0, Int(point.x * CGFloat(width))))
        let cy = min(height - 1, max(0, Int(point.y * CGFloat(height))))
        if let hit = label(cx, cy), hit != 0, let shown = displayed(Int(hit)) { return shown }
        var best: (id: UInt8, dist: Int)?
        for dy in -slop...slop {
            for dx in -slop...slop {
                let x = cx + dx
                let y = cy + dy
                guard let value = label(x, y), value != 0, displayed(Int(value)) != nil else { continue }
                let dist = dx * dx + dy * dy
                if best == nil || dist < best!.dist {
                    best = (value, dist)
                }
            }
        }
        return best.map { Int($0.id) }
    }

    private func displayed(_ id: Int) -> Int? {
        objects.contains { $0.instance == id } ? id : nil
    }

    private func label(_ x: Int, _ y: Int) -> UInt8? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return labels[y * width + x]
    }
}

enum InstanceOutline {
    /// Split a label image into tappable items. `0` is background. Tiny specks are dropped.
    /// `regions` are extra top-left normalized boxes (saliency, rectangles) used to pull items out of one blob.
    static func scan(
        width: Int,
        height: Int,
        labels: [UInt8],
        regions: [CGRect] = [],
        minFraction: Double = 0.0025,
        maxCount: Int = 24
    ) -> SampleScan {
        guard width > 1, height > 1, labels.count == width * height else {
            return SampleScan(width: max(0, width), height: max(0, height), labels: labels, objects: [])
        }
        let separated = separateComponents(width: width, height: height, labels: labels)
        let hints = refine(regions)
        let carved = carve(width: width, height: height, labels: separated, regions: hints)
        return collect(width: width, height: height, labels: carved, minFraction: minFraction, maxCount: maxCount)
    }

    /// One outline per disconnected blob, even when the mask used a single id.
    private static func separateComponents(width: Int, height: Int, labels: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: labels.count)
        var next = 1
        var stack: [Int] = []
        let directions = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
        for index in labels.indices where labels[index] != 0 && output[index] == 0 {
            guard next < 250 else { break }
            let source = labels[index]
            let id = UInt8(next)
            next += 1
            output[index] = id
            stack.append(index)
            while let current = stack.popLast() {
                let x = current % width
                let y = current / width
                for direction in directions {
                    let nx = x + direction.0
                    let ny = y + direction.1
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    let neighbor = ny * width + nx
                    guard labels[neighbor] == source, output[neighbor] == 0 else { continue }
                    output[neighbor] = id
                    stack.append(neighbor)
                }
            }
        }
        return output
    }

    /// Break a blob that covers several proposed items into one label per item.
    private static func carve(width: Int, height: Int, labels: [UInt8], regions: [CGRect]) -> [UInt8] {
        guard !regions.isEmpty else { return labels }
        var labels = labels
        let parents = collect(width: width, height: height, labels: labels, minFraction: 0.0025, maxCount: 24)
        var next = Int(labels.max() ?? 0) + 1
        for object in parents.objects {
            let hits = regions.filter { hint in
                let inter = object.bounds.intersection(hint)
                guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
                let hintArea = hint.width * hint.height
                let objectArea = object.bounds.width * object.bounds.height
                guard hintArea > 0, objectArea > 0 else { return false }
                return inter.width * inter.height >= hintArea * 0.45 && hintArea < objectArea * 0.9
            }
            .sorted { $0.width * $0.height < $1.width * $1.height }
            guard hits.count >= 2, next + hits.count < 250, let parent = UInt8(exactly: object.instance) else { continue }
            var carved = 0
            for hint in hits {
                let id = UInt8(next)
                next += 1
                var painted = 0
                for y in 0..<height {
                    for x in 0..<width where labels[y * width + x] == parent {
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(height))
                        guard hint.contains(point) else { continue }
                        labels[y * width + x] = id
                        painted += 1
                    }
                }
                if painted >= 4 {
                    carved += 1
                }
            }
            if carved >= 2 {
                for index in labels.indices where labels[index] == parent {
                    labels[index] = 0
                }
            }
        }
        for hint in regions where next < 250 && coverage(labels, hint: hint, width: width, height: height) < 0.12 {
            let id = UInt8(next)
            next += 1
            for y in 0..<height {
                for x in 0..<width where labels[y * width + x] == 0 {
                    let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(height))
                    if hint.contains(point) {
                        labels[y * width + x] = id
                    }
                }
            }
        }
        return labels
    }

    private static func coverage(_ labels: [UInt8], hint: CGRect, width: Int, height: Int) -> CGFloat {
        var inside = 0
        var filled = 0
        for y in 0..<height {
            for x in 0..<width {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width), y: (CGFloat(y) + 0.5) / CGFloat(height))
                guard hint.contains(point) else { continue }
                inside += 1
                if labels[y * width + x] != 0 { filled += 1 }
            }
        }
        guard inside > 0 else { return 1 }
        return CGFloat(filled) / CGFloat(inside)
    }

    private static func refine(_ regions: [CGRect]) -> [CGRect] {
        let valid = regions.map { ScanGrid.clamp($0) }.filter { rect in
            let area = rect.width * rect.height
            return rect.width >= 0.04 && rect.height >= 0.04 && area >= 0.008 && area <= 0.85
        }
        let ungrouped = valid.filter { rect in
            valid.filter { other in other != rect && containsMost(rect, of: other) }.count < 2
        }
        var kept: [CGRect] = []
        for rect in ungrouped.sorted(by: { $0.width * $0.height < $1.width * $1.height }) {
            if kept.contains(where: { iou($0, rect) > 0.5 || containsMost($0, of: rect) || containsMost(rect, of: $0) }) {
                continue
            }
            kept.append(rect)
        }
        return kept
    }

    private static func containsMost(_ container: CGRect, of inner: CGRect) -> Bool {
        let inter = container.intersection(inner)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
        let innerArea = inner.width * inner.height
        guard innerArea > 0 else { return false }
        return inter.width * inter.height >= innerArea * 0.7
    }

    private static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let union = a.width * a.height + b.width * b.height - interArea
        guard union > 0 else { return 0 }
        return interArea / union
    }

    private static func collect(
        width: Int,
        height: Int,
        labels: [UInt8],
        minFraction: Double,
        maxCount: Int
    ) -> SampleScan {
        guard width > 1, height > 1, labels.count == width * height else {
            return SampleScan(width: max(0, width), height: max(0, height), labels: labels, objects: [])
        }
        var area: [Int: Int] = [:]
        var minX: [Int: Int] = [:]
        var minY: [Int: Int] = [:]
        var maxX: [Int: Int] = [:]
        var maxY: [Int: Int] = [:]
        var sumX: [Int: Int] = [:]
        var sumY: [Int: Int] = [:]
        for y in 0..<height {
            for x in 0..<width {
                let value = Int(labels[y * width + x])
                guard value != 0 else { continue }
                area[value, default: 0] += 1
                minX[value] = min(minX[value] ?? x, x)
                minY[value] = min(minY[value] ?? y, y)
                maxX[value] = max(maxX[value] ?? x, x)
                maxY[value] = max(maxY[value] ?? y, y)
                sumX[value, default: 0] += x
                sumY[value, default: 0] += y
            }
        }
        let minimum = max(4, Int((Double(width * height) * minFraction).rounded(.up)))
        let ranked = area
            .filter { id, count in
                guard count >= minimum,
                      let x0 = minX[id], let y0 = minY[id], let x1 = maxX[id], let y1 = maxY[id] else { return false }
                let sideW = Double(x1 - x0 + 1) / Double(width)
                let sideH = Double(y1 - y0 + 1) / Double(height)
                return sideW >= 0.02 && sideH >= 0.02
            }
            .sorted { $0.value > $1.value }
            .prefix(maxCount)
        let objects = ranked.map { id, count -> SampleObject in
            let x0 = minX[id] ?? 0
            let y0 = minY[id] ?? 0
            let x1 = maxX[id] ?? x0
            let y1 = maxY[id] ?? y0
            let bounds = CGRect(
                x: CGFloat(x0) / CGFloat(width),
                y: CGFloat(y0) / CGFloat(height),
                width: CGFloat(x1 - x0 + 1) / CGFloat(width),
                height: CGFloat(y1 - y0 + 1) / CGFloat(height)
            )
            let anchor = CGPoint(
                x: (CGFloat(sumX[id] ?? 0) / CGFloat(count) + 0.5) / CGFloat(width),
                y: (CGFloat(sumY[id] ?? 0) / CGFloat(count) + 0.5) / CGFloat(height)
            )
            let traced = outline(id: UInt8(id), width: width, height: height, labels: labels)
            let contour = traced.count >= 4 ? traced : [
                CGPoint(x: bounds.minX, y: bounds.minY),
                CGPoint(x: bounds.maxX, y: bounds.minY),
                CGPoint(x: bounds.maxX, y: bounds.maxY),
                CGPoint(x: bounds.minX, y: bounds.maxY)
            ]
            return SampleObject(instance: id, bounds: bounds, contour: contour, anchor: anchor)
        }
        .sorted { lhs, rhs in
            if abs(lhs.anchor.y - rhs.anchor.y) > 0.02 { return lhs.anchor.y < rhs.anchor.y }
            return lhs.anchor.x < rhs.anchor.x
        }
        return SampleScan(width: width, height: height, labels: labels, objects: objects)
    }

    /// Moore boundary of one instance, in top-left normalized coordinates.
    private static func outline(id: UInt8, width: Int, height: Int, labels: [UInt8]) -> [CGPoint] {
        func contains(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < width, y < height else { return false }
            return labels[y * width + x] == id
        }
        var startX = 0
        var startY = 0
        var found = false
        for y in 0..<height {
            for x in 0..<width where contains(x, y) {
                startX = x
                startY = y
                found = true
                break
            }
            if found { break }
        }
        guard found else { return [] }
        let directions = [(0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1)]
        var bx = startX
        var by = startY
        var cameFrom = 6
        var pixels = [CGPoint(x: bx, y: by)]
        for _ in 0..<(width * height) {
            var moved = false
            for step in 1...8 {
                let direction = (cameFrom + step) % 8
                let nx = bx + directions[direction].0
                let ny = by + directions[direction].1
                if contains(nx, ny) {
                    bx = nx
                    by = ny
                    cameFrom = (direction + 4) % 8
                    moved = true
                    break
                }
            }
            if !moved || (bx == startX && by == startY) { break }
            pixels.append(CGPoint(x: bx, y: by))
        }
        let simplified = simplify(pixels, epsilon: 1.25)
        let usable = simplified.count >= 4 ? simplified : pixels
        guard usable.count >= 4 else { return [] }
        return usable.map {
            CGPoint(x: ($0.x + 0.5) / CGFloat(width), y: ($0.y + 0.5) / CGFloat(height))
        }
    }

    private static func simplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 4 else { return points }
        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (start, end) = stack.popLast() {
            guard end > start + 1 else { continue }
            let from = points[start]
            let to = points[end]
            var farthest = start
            var maxDistance: CGFloat = 0
            for index in (start + 1)..<end {
                let distance = segmentDistance(points[index], from: from, to: to)
                if distance > maxDistance {
                    maxDistance = distance
                    farthest = index
                }
            }
            if maxDistance > epsilon {
                keep[farthest] = true
                stack.append((start, farthest))
                stack.append((farthest, end))
            }
        }
        return points.enumerated().compactMap { keep[$0.offset] ? $0.element : nil }
    }

    private static func segmentDistance(_ point: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = dx * dx + dy * dy
        if length <= 0.0001 { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / length))
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}

enum FrameMap {
    /// Letterboxed image frame inside a view. Origin is the top-left of the view.
    static func aspectFitFrame(view: CGSize, image: CGSize) -> CGRect {
        guard view.width > 0, view.height > 0, image.width > 0, image.height > 0 else { return .zero }
        let scale = min(view.width / image.width, view.height / image.height)
        let displayed = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(
            x: (view.width - displayed.width) / 2,
            y: (view.height - displayed.height) / 2,
            width: displayed.width,
            height: displayed.height
        )
    }

    static func viewPoint(_ point: CGPoint, view: CGSize, image: CGSize) -> CGPoint {
        let frame = aspectFitFrame(view: view, image: image)
        return CGPoint(x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
    }

    /// A tap on the letterboxed photo, as a top-left normalized image point.
    static func normalizedPoint(viewPoint: CGPoint, view: CGSize, image: CGSize) -> CGPoint? {
        let frame = aspectFitFrame(view: view, image: image)
        guard frame.width > 1, frame.height > 1, frame.contains(viewPoint) else { return nil }
        return CGPoint(
            x: (viewPoint.x - frame.minX) / frame.width,
            y: (viewPoint.y - frame.minY) / frame.height
        )
    }

    /// Map a top-left normalized image rect back onto the aspect-fit view.
    static func viewRect(normalized: CGRect, view: CGSize, image: CGSize) -> CGRect {
        let frame = aspectFitFrame(view: view, image: image)
        return CGRect(
            x: frame.minX + normalized.minX * frame.width,
            y: frame.minY + normalized.minY * frame.height,
            width: normalized.width * frame.width,
            height: normalized.height * frame.height
        )
    }

    /// Drag on the aspect-fit photo, returned as a top-left normalized image rect.
    /// A drag that misses the photo, or a circle smaller than `minimum`, returns nil.
    static func markRect(
        dragStart: CGPoint,
        dragEnd: CGPoint,
        view: CGSize,
        image: CGSize,
        minimum: CGFloat = 0.08
    ) -> CGRect? {
        let frame = aspectFitFrame(view: view, image: image)
        guard frame.width > 1, frame.height > 1 else { return nil }
        let raw = CGRect(
            x: min(dragStart.x, dragEnd.x),
            y: min(dragStart.y, dragEnd.y),
            width: abs(dragEnd.x - dragStart.x),
            height: abs(dragEnd.y - dragStart.y)
        )
        let clipped = raw.intersection(frame)
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { return nil }
        let normalized = ScanGrid.clamp(CGRect(
            x: (clipped.minX - frame.minX) / frame.width,
            y: (clipped.minY - frame.minY) / frame.height,
            width: clipped.width / frame.width,
            height: clipped.height / frame.height
        ))
        guard normalized.width >= minimum, normalized.height >= minimum else { return nil }
        return normalized
    }

    /// Map a top-left normalized rect through an aspect-fill preview.
    static func aspectFill(normalized: CGRect, view: CGSize, video: CGSize) -> CGRect {
        guard view.width > 0, view.height > 0, video.width > 0, video.height > 0 else {
            return .zero
        }
        let scale = max(view.width / video.width, view.height / video.height)
        let displayed = CGSize(width: video.width * scale, height: video.height * scale)
        let origin = CGPoint(x: (view.width - displayed.width) / 2, y: (view.height - displayed.height) / 2)
        return CGRect(
            x: origin.x + normalized.minX * displayed.width,
            y: origin.y + normalized.minY * displayed.height,
            width: normalized.width * displayed.width,
            height: normalized.height * displayed.height
        )
    }

    static func aspectFillPoint(_ point: CGPoint, view: CGSize, video: CGSize) -> CGPoint {
        guard view.width > 0, view.height > 0, video.width > 0, video.height > 0 else { return .zero }
        let scale = max(view.width / video.width, view.height / video.height)
        let displayed = CGSize(width: video.width * scale, height: video.height * scale)
        let origin = CGPoint(x: (view.width - displayed.width) / 2, y: (view.height - displayed.height) / 2)
        return CGPoint(x: origin.x + point.x * displayed.width, y: origin.y + point.y * displayed.height)
    }
}

/// The same object has to stay above the line for more than one look.
struct VisualStreak {
    var needed: Int = 2
    private var counts: [UUID: Int] = [:]
    private var lastTime: [UUID: TimeInterval] = [:]

    mutating func reset() {
        counts.removeAll()
        lastTime.removeAll()
    }

    mutating func push(_ boxes: [VisualBox], time: TimeInterval, threshold: Float) -> VisualBox? {
        var seen = Set<UUID>()
        var winner: VisualBox?
        for box in boxes where box.similarity >= threshold {
            seen.insert(box.id)
            let previous = lastTime[box.id] ?? time
            if time - previous > 1.2 {
                counts[box.id] = 0
            }
            counts[box.id, default: 0] += 1
            lastTime[box.id] = time
            if counts[box.id, default: 0] >= max(1, needed) {
                if winner == nil || box.similarity > winner!.similarity {
                    winner = box
                }
            }
        }
        for key in counts.keys where !seen.contains(key) {
            counts[key] = 0
        }
        return winner
    }
}

/// JPEG of the object in the camera frame that latched the alarm.
enum FrameProof {
    private static let context = CIContext(options: nil)
    private static let maxSide = 960

    static func jpeg(buffer: CVPixelBuffer, box: VisualBox) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer)
        let extent = image.extent
        guard extent.width > 1, extent.height > 1, extent.isInfinite == false else { return nil }
        guard let cgImage = context.createCGImage(image, from: extent) else { return nil }
        return jpeg(cgImage: cgImage, box: box)
    }

    static func jpeg(cgImage: CGImage, box: VisualBox) -> Data? {
        let crop = ImageCrop.proofRect(box.rect)
        let full = CGSize(width: cgImage.width, height: cgImage.height)
        guard let pixel = ImageCrop.pixelRect(imageSize: full, normalizedTopLeft: crop, minimum: 16),
              let cropped = cgImage.cropping(to: pixel) else { return nil }
        let sized = scaled(cropped, maxSide: maxSide)
        let marked = drawMarks(on: sized, box: box, crop: crop)
        return jpegData(marked, quality: 0.82)
    }

    private static func scaled(_ image: CGImage, maxSide: Int) -> CGImage {
        let long = max(image.width, image.height)
        guard long > maxSide else { return image }
        let scale = Double(maxSide) / Double(long)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = bitmap(width: width, height: height) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }

    private static func drawMarks(on image: CGImage, box: VisualBox, crop: CGRect) -> CGImage {
        let width = image.width
        let height = image.height
        guard let ctx = bitmap(width: width, height: height) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let path = markPath(box: box, crop: crop, size: CGSize(width: width, height: height))
        let weight = max(3, CGFloat(max(width, height)) * 0.012)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setLineWidth(weight + 4)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.85))
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineWidth(weight)
        ctx.setStrokeColor(CGColor(red: 0, green: 0.9, blue: 1, alpha: 1))
        ctx.addPath(path)
        ctx.strokePath()
        return ctx.makeImage() ?? image
    }

    private static func markPath(box: VisualBox, crop: CGRect, size: CGSize) -> CGPath {
        let path = CGMutablePath()
        let source = box.contour.count >= 4
            ? box.contour
            : [
                CGPoint(x: box.rect.minX, y: box.rect.minY),
                CGPoint(x: box.rect.maxX, y: box.rect.minY),
                CGPoint(x: box.rect.maxX, y: box.rect.maxY),
                CGPoint(x: box.rect.minX, y: box.rect.maxY)
            ]
        let points = source.map { canvas($0, crop: crop, size: size) }
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }

    /// Top-left normalized frame point, drawn in a bottom-left bitmap of the crop.
    private static func canvas(_ point: CGPoint, crop: CGRect, size: CGSize) -> CGPoint {
        let x = (point.x - crop.minX) / max(crop.width, 0.0001) * size.width
        let yDown = (point.y - crop.minY) / max(crop.height, 0.0001) * size.height
        return CGPoint(x: x, y: size.height - yDown)
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func jpegData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
