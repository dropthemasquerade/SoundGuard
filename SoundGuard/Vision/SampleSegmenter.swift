import CoreGraphics
import CoreVideo
import Vision

/// Finds separate foreground items on a sample photo. The caller draws their contours and the user taps one.
enum SampleSegmenter {
    nonisolated static func scan(cgImage: CGImage) -> SampleScan {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        request.revision = VNGenerateForegroundInstanceMaskRequestRevision1
        var grid = (width: 0, height: 0, labels: [UInt8]())
        if (try? handler.perform([request])) != nil,
           let observation = request.results?.first,
           observation.allInstances.count > 0 {
            if let scaled = InstanceMaskReader.scaledLabels(from: observation, handler: handler) {
                grid = scaled
            } else {
                grid = InstanceMaskReader.labels(from: observation.instanceMask)
            }
        }
        let regions = proposeRegions(handler)
        if grid.width < 2 || grid.height < 2 || grid.labels.count != grid.width * grid.height {
            let side = 160
            return InstanceOutline.scan(
                width: side,
                height: side,
                labels: [UInt8](repeating: 0, count: side * side),
                regions: regions
            )
        }
        return InstanceOutline.scan(width: grid.width, height: grid.height, labels: grid.labels, regions: regions)
    }

    /// Extra boxes so a single foreground blob can still outline each item.
    private static func proposeRegions(_ handler: VNImageRequestHandler) -> [CGRect] {
        var boxes: [CGRect] = []
        let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
        objectness.revision = VNGenerateObjectnessBasedSaliencyImageRequestRevision2
        if (try? handler.perform([objectness])) != nil {
            boxes.append(contentsOf: flipped(objectness.results?.first?.salientObjects))
        }
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        attention.revision = VNGenerateAttentionBasedSaliencyImageRequestRevision2
        if (try? handler.perform([attention])) != nil {
            boxes.append(contentsOf: flipped(attention.results?.first?.salientObjects))
        }
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 12
        rectangles.minimumSize = 0.08
        rectangles.minimumConfidence = 0.55
        rectangles.minimumAspectRatio = 0.2
        rectangles.quadratureTolerance = 35
        if (try? handler.perform([rectangles])) != nil {
            boxes.append(contentsOf: flipped(rectangles.results))
        }
        return boxes
    }

    private static func flipped(_ observations: [VNRectangleObservation]?) -> [CGRect] {
        (observations ?? []).map { ScanGrid.topLeft(ScanGrid.clamp($0.boundingBox)) }
    }
}

enum InstanceMaskReader {
    /// Instance ids from Vision's mask. `0` is background. Supports 8-bit, 16-bit, and float buffers.
    static func labels(from buffer: CVPixelBuffer) -> (width: Int, height: Int, labels: [UInt8]) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), width > 0, height > 0, rowBytes > 0 else {
            return (0, 0, [])
        }
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let labels = readFormatted(pointer, width: width, height: height, rowBytes: rowBytes, format: format)
        return (width, height, labels)
    }

    /// One high-resolution mask per instance, sampled down so the outline follows the object.
    static func scaledLabels(
        from observation: VNInstanceMaskObservation,
        handler: VNImageRequestHandler,
        maxSide: Int = 420
    ) -> (width: Int, height: Int, labels: [UInt8])? {
        let indices = Array(observation.allInstances.prefix(12))
        guard !indices.isEmpty else { return nil }
        var width = 0
        var height = 0
        var labels: [UInt8] = []
        var next: UInt8 = 1
        for index in indices {
            guard next < 250 else { break }
            guard let mask = try? observation.generateScaledMaskForImage(forInstances: IndexSet(integer: index), from: handler) else {
                continue
            }
            if labels.isEmpty {
                let sourceWidth = CVPixelBufferGetWidth(mask)
                let sourceHeight = CVPixelBufferGetHeight(mask)
                guard sourceWidth > 1, sourceHeight > 1 else { continue }
                let scale = min(1, Double(maxSide) / Double(max(sourceWidth, sourceHeight)))
                width = max(2, Int((Double(sourceWidth) * scale).rounded()))
                height = max(2, Int((Double(sourceHeight) * scale).rounded()))
                labels = [UInt8](repeating: 0, count: width * height)
            }
            let painted = paint(mask, label: next, into: &labels, width: width, height: height)
            if painted > 8 { next += 1 }
        }
        guard next > 1 else { return nil }
        return (width, height, labels)
    }

    private static func paint(_ buffer: CVPixelBuffer, label: UInt8, into labels: inout [UInt8], width: Int, height: Int) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let sourceWidth = CVPixelBufferGetWidth(buffer)
        let sourceHeight = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              sourceWidth > 1, sourceHeight > 1, rowBytes > 0, labels.count == width * height else { return 0 }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let bytesPerPixel = max(1, rowBytes / sourceWidth)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        var painted = 0
        for y in 0..<height {
            let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
            let row = pointer.advanced(by: sourceY * rowBytes)
            for x in 0..<width {
                let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                guard covered(row, x: sourceX, bytesPerPixel: bytesPerPixel, format: format) else { continue }
                let index = y * width + x
                guard labels[index] == 0 else { continue }
                labels[index] = label
                painted += 1
            }
        }
        return painted
    }

    private static func covered(_ row: UnsafePointer<UInt8>, x: Int, bytesPerPixel: Int, format: OSType) -> Bool {
        switch format {
        case kCVPixelFormatType_OneComponent8:
            return row[x] > 16
        case kCVPixelFormatType_OneComponent32Float:
            let value = row.advanced(by: x * 4).withMemoryRebound(to: Float.self, capacity: 1) { $0.pointee }
            return value.isFinite && value > 0.2
        case kCVPixelFormatType_32BGRA:
            return row[x * 4 + 3] > 16
        case kCVPixelFormatType_32ARGB:
            return row[x * 4] > 16
        default:
            if bytesPerPixel >= 4 {
                let value = row.advanced(by: x * bytesPerPixel).withMemoryRebound(to: Float.self, capacity: 1) { $0.pointee }
                if value.isFinite, value > 0.2, value < 8 { return true }
                return row[x * bytesPerPixel + 3] > 16
            }
            if bytesPerPixel == 2 {
                let value = row.advanced(by: x * 2).withMemoryRebound(to: UInt16.self, capacity: 1) { $0.pointee }
                return value > 16
            }
            return row[x] > 16
        }
    }

    private static func readFormatted(
        _ pointer: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        rowBytes: Int,
        format: OSType
    ) -> [UInt8] {
        switch format {
        case kCVPixelFormatType_OneComponent8:
            return read(pointer, width: width, height: height, rowBytes: rowBytes, bytesPerPixel: 1, asFloat: false)
        case kCVPixelFormatType_OneComponent16:
            return read(pointer, width: width, height: height, rowBytes: rowBytes, bytesPerPixel: 2, asFloat: false)
        case kCVPixelFormatType_OneComponent32Float:
            return read(pointer, width: width, height: height, rowBytes: rowBytes, bytesPerPixel: 4, asFloat: true)
        default:
            let packed = max(1, rowBytes / width)
            let primary = read(pointer, width: width, height: height, rowBytes: rowBytes, bytesPerPixel: packed, asFloat: packed >= 4)
            if primary.contains(where: { $0 != 0 }) { return primary }
            return read(pointer, width: width, height: height, rowBytes: rowBytes, bytesPerPixel: min(packed, 4), asFloat: false)
        }
    }

    private static func read(
        _ pointer: UnsafePointer<UInt8>,
        width: Int,
        height: Int,
        rowBytes: Int,
        bytesPerPixel: Int,
        asFloat: Bool
    ) -> [UInt8] {
        var labels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = pointer.advanced(by: y * rowBytes)
            for x in 0..<width {
                let raw = value(row, x: x, bytesPerPixel: bytesPerPixel, asFloat: asFloat)
                if raw > 0, raw <= 255 {
                    labels[y * width + x] = UInt8(raw)
                }
            }
        }
        return labels
    }

    private static func value(_ row: UnsafePointer<UInt8>, x: Int, bytesPerPixel: Int, asFloat: Bool) -> Int {
        if asFloat {
            let bits = row.advanced(by: x * bytesPerPixel).withMemoryRebound(to: Float.self, capacity: 1) { $0.pointee }
            guard bits.isFinite else { return 0 }
            return Int(bits.rounded())
        }
        if bytesPerPixel >= 4 {
            return Int(row.advanced(by: x * bytesPerPixel).withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee })
        }
        if bytesPerPixel == 2 {
            return Int(row.advanced(by: x * 2).withMemoryRebound(to: UInt16.self, capacity: 1) { $0.pointee })
        }
        return Int(row[x])
    }
}
