import UIKit
import Vision

enum VisualError: LocalizedError {
    case unreadable
    case noPrint
    case cameraUnavailable

    var errorDescription: String? {
        switch self {
        case .unreadable: return "That photo could not be read."
        case .noPrint: return "Could not build a visual print from that photo."
        case .cameraUnavailable: return "This iPhone has no camera SoundGuard can open."
        }
    }
}

enum ImagePrep {
    /// Bake orientation and cap the long side so matching stays local and quick.
    static func fit(_ image: UIImage, maxSide: CGFloat = 1024) -> UIImage {
        let size = image.size
        guard size.width > 1, size.height > 1 else { return image }
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Keep the circled region. The rect is top-left normalized on the oriented photo.
    static func crop(_ image: UIImage, normalizedTopLeft rect: CGRect) -> UIImage {
        let prepared = fit(image)
        guard let cgImage = prepared.cgImage else { return prepared }
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        guard let pixel = ImageCrop.pixelRect(imageSize: size, normalizedTopLeft: rect) else { return prepared }
        if pixel.width >= size.width - 2, pixel.height >= size.height - 2 { return prepared }
        guard let cropped = cgImage.cropping(to: pixel) else { return prepared }
        return UIImage(cgImage: cropped, scale: 1, orientation: .up)
    }
}

enum ImagePrintStore {
    static func archive(image: UIImage) throws -> Data {
        let prepared = ImagePrep.fit(image)
        guard let cgImage = prepared.cgImage else { throw VisualError.unreadable }
        let observation = try featurePrint(cgImage: cgImage, orientation: .up)
        return try NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
    }

    static func unarchive(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    static func featurePrint(cgImage: CGImage, orientation: CGImagePropertyOrientation) throws -> VNFeaturePrintObservation {
        let request = makeRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first as? VNFeaturePrintObservation else {
            throw VisualError.noPrint
        }
        return observation
    }

    static func distance(between a: VNFeaturePrintObservation, and b: VNFeaturePrintObservation) -> Float? {
        var distance: Float = 0
        do {
            try a.computeDistance(&distance, to: b)
            return distance
        } catch {
            return nil
        }
    }

    static func makeRequest(region: CGRect? = nil) -> VNGenerateImageFeaturePrintRequest {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        if let region {
            request.regionOfInterest = ScanGrid.clamp(region)
        }
        return request
    }
}
