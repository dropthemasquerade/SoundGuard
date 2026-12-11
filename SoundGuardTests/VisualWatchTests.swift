import ImageIO
import XCTest
@testable import SoundGuard

final class VisualWatchTests: XCTestCase {
    func testFeatureDistanceMatchesUnitVectorCosine() {
        XCTAssertEqual(FeatureDistance.similarity(distance: 0), 1, accuracy: 0.0001)
        XCTAssertEqual(FeatureDistance.similarity(distance: 1), 0.5, accuracy: 0.0001)
        XCTAssertEqual(FeatureDistance.similarity(distance: 2), 0, accuracy: 0.0001)
        XCTAssertEqual(FeatureDistance.similarity(distance: -1), 0, accuracy: 0.0001)
    }

    func testTighterWindowWinsWhenSimilarityIsClose() {
        let id = UUID()
        let wide = WindowScore(targetID: id, name: "KEYS", similarity: 0.80, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let tight = WindowScore(targetID: id, name: "KEYS", similarity: 0.79, rect: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3))
        let best = ScanGrid.bestPerTarget([wide, tight])
        XCTAssertEqual(best.count, 1)
        XCTAssertEqual(best[0].rect, tight.rect)
    }

    func testAMuchWeakerTightWindowDoesNotReplaceAClearMatch() {
        let id = UUID()
        let wide = WindowScore(targetID: id, name: "KEYS", similarity: 0.92, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        let tight = WindowScore(targetID: id, name: "KEYS", similarity: 0.80, rect: CGRect(x: 0.2, y: 0.2, width: 0.25, height: 0.25))
        let best = ScanGrid.bestPerTarget([wide, tight])
        XCTAssertEqual(best[0].rect, wide.rect)
    }

    func testOverlappingWindowsKeepTheSmallerBox() {
        let large = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
        let small = CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2)
        let other = CGRect(x: 0.75, y: 0.7, width: 0.2, height: 0.2)
        let kept = ScanGrid.distinct([large, small, other])
        XCTAssertEqual(kept.count, 2)
        XCTAssertTrue(kept.allSatisfy { $0.width * $0.height < 0.1 })
        XCTAssertTrue(kept.contains { $0.midX < 0.4 })
        XCTAssertTrue(kept.contains { $0.midX > 0.7 })
    }

    func testSeparateObjectsKeepTheirOwnBoxes() {
        let keys = UUID()
        let mug = UUID()
        let scores = [
            WindowScore(targetID: keys, name: "KEYS", similarity: 0.81, rect: CGRect(x: 0, y: 0, width: 0.4, height: 0.4)),
            WindowScore(targetID: mug, name: "MUG", similarity: 0.77, rect: CGRect(x: 0.5, y: 0.5, width: 0.4, height: 0.4))
        ]
        let best = ScanGrid.bestPerTarget(scores)
        XCTAssertEqual(Set(best.map(\.name)), Set(["KEYS", "MUG"]))
    }

    func testAspectFillMapsAFullFrameOntoTheCroppedPreview() {
        let view = CGSize(width: 100, height: 100)
        let video = CGSize(width: 50, height: 100)
        let mapped = FrameMap.aspectFill(normalized: CGRect(x: 0, y: 0, width: 1, height: 1), view: view, video: video)
        XCTAssertEqual(mapped.width, 100, accuracy: 0.001)
        XCTAssertEqual(mapped.height, 200, accuracy: 0.001)
        XCTAssertEqual(mapped.minY, -50, accuracy: 0.001)
    }

    func testStreakAlarmsOnTheSecondLookAndKeepsObjectsApart() {
        var streak = VisualStreak()
        let keys = VisualBox(id: UUID(), name: "KEYS", similarity: 0.8, rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        let mug = VisualBox(id: UUID(), name: "MUG", similarity: 0.9, rect: CGRect(x: 0.6, y: 0.4, width: 0.2, height: 0.3))
        XCTAssertNil(streak.push([keys, mug], time: 1, threshold: 0.7))
        let hit = streak.push([keys, mug], time: 1.4, threshold: 0.7)
        XCTAssertEqual(hit?.name, "MUG")
        XCTAssertNil(streak.push([keys], time: 3, threshold: 0.7))
    }

    func testMarkRectMapsADragOntoTheFittedImage() {
        let view = CGSize(width: 100, height: 200)
        let image = CGSize(width: 100, height: 50)
        let rect = FrameMap.markRect(
            dragStart: CGPoint(x: 0, y: 75),
            dragEnd: CGPoint(x: 50, y: 100),
            view: view,
            image: image
        )
        XCTAssertEqual(rect?.minX ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(rect?.minY ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(rect?.width ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(rect?.height ?? -1, 0.5, accuracy: 0.001)
    }

    func testMarkRectClipsADragThatRunsOffThePhoto() {
        let rect = FrameMap.markRect(
            dragStart: CGPoint(x: 80, y: 60),
            dragEnd: CGPoint(x: 140, y: 100),
            view: CGSize(width: 100, height: 200),
            image: CGSize(width: 100, height: 50)
        )
        XCTAssertEqual(rect?.minX ?? -1, 0.8, accuracy: 0.001)
        XCTAssertEqual(rect?.minY ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(rect?.width ?? -1, 0.2, accuracy: 0.001)
        XCTAssertEqual(rect?.height ?? -1, 0.5, accuracy: 0.001)
    }

    func testMarkRectIgnoresADragOffThePhotoAndATinyCircle() {
        let view = CGSize(width: 100, height: 200)
        let image = CGSize(width: 100, height: 50)
        XCTAssertNil(FrameMap.markRect(
            dragStart: CGPoint(x: 0, y: 0),
            dragEnd: CGPoint(x: 40, y: 40),
            view: view,
            image: image
        ))
        XCTAssertNil(FrameMap.markRect(
            dragStart: CGPoint(x: 10, y: 80),
            dragEnd: CGPoint(x: 12, y: 82),
            view: view,
            image: image
        ))
    }

    func testCircledPixelsStayInsideThePhoto() {
        let pixel = ImageCrop.pixelRect(
            imageSize: CGSize(width: 1000, height: 500),
            normalizedTopLeft: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        )
        XCTAssertEqual(pixel, CGRect(x: 250, y: 125, width: 500, height: 250))
        XCTAssertNil(ImageCrop.pixelRect(
            imageSize: CGSize(width: 100, height: 100),
            normalizedTopLeft: CGRect(x: 0, y: 0, width: 0.02, height: 0.02)
        ))
    }

    func testOutlinedItemsKeepSeparateShapes() {
        let width = 14
        let height = 14
        var labels = [UInt8](repeating: 0, count: width * height)
        fill(&labels, width: width, x: 1..<5, y: 1..<5, value: 1)
        fill(&labels, width: width, x: 7..<11, y: 7..<11, value: 2)
        labels[1 * width + 12] = 3
        let scan = InstanceOutline.scan(width: width, height: height, labels: labels)
        XCTAssertEqual(scan.objects.count, 2)
        let first = scan.objects.first { $0.instance == 1 }
        XCTAssertEqual(first?.bounds.minX ?? -1, CGFloat(1) / 14, accuracy: 0.001)
        XCTAssertEqual(first?.bounds.width ?? -1, CGFloat(4) / 14, accuracy: 0.001)
        let top = scan.instance(at: CGPoint(x: 2.5 / 14.0, y: 2.5 / 14.0))
        let bottom = scan.instance(at: CGPoint(x: 8.5 / 14.0, y: 8.5 / 14.0))
        XCTAssertEqual(top, 1 as Int?)
        XCTAssertNotNil(bottom)
        XCTAssertNotEqual(top, bottom)
        XCTAssertNil(scan.instance(at: CGPoint(x: 12.5 / 14.0, y: 1.5 / 14.0)))
        XCTAssertNil(scan.instance(at: CGPoint(x: 6.2 / 14.0, y: 0.2 / 14.0)))
    }

    func testAnLShapeOutlineDoesNotFillTheMissingCorner() {
        let width = 12
        let height = 12
        var labels = [UInt8](repeating: 0, count: width * height)
        fill(&labels, width: width, x: 2..<4, y: 2..<9, value: 1)
        fill(&labels, width: width, x: 2..<9, y: 7..<9, value: 1)
        let scan = InstanceOutline.scan(width: width, height: height, labels: labels)
        XCTAssertEqual(scan.objects.count, 1)
        let contour = scan.objects[0].contour
        XCTAssertFalse(contour.contains { $0.x > 0.45 && $0.y < 0.5 })
        XCTAssertTrue(contour.contains { $0.x > 0.6 })
        XCTAssertTrue(contour.contains { $0.y < 0.3 })
    }

    func testOneLabelWithSeparateBlobsOutlinesEachBlob() {
        let width = 30
        let height = 30
        var labels = [UInt8](repeating: 0, count: width * height)
        fill(&labels, width: width, x: 2..<8, y: 2..<8, value: 1)
        fill(&labels, width: width, x: 20..<26, y: 20..<26, value: 1)
        let scan = InstanceOutline.scan(width: width, height: height, labels: labels)
        XCTAssertEqual(scan.objects.count, 2)
        let left = scan.objects.min { $0.anchor.x < $1.anchor.x }
        XCTAssertFalse(left?.contour.contains { $0.x > 0.5 } ?? true)
        let rightPoint = CGPoint(x: 22.5 / 30.0, y: 22.5 / 30.0)
        XCTAssertNotEqual(scan.instance(at: CGPoint(x: 4.5 / 30.0, y: 4.5 / 30.0)), scan.instance(at: rightPoint))
        XCTAssertNotNil(scan.instance(at: rightPoint))
    }

    func testASingleBlobSplitsOnProposedItems() {
        let side = 20
        let labels = [UInt8](repeating: 1, count: side * side)
        let left = CGRect(x: 0.05, y: 0.2, width: 0.35, height: 0.6)
        let right = CGRect(x: 0.6, y: 0.2, width: 0.35, height: 0.6)
        let scan = InstanceOutline.scan(width: side, height: side, labels: labels, regions: [left, right])
        XCTAssertEqual(scan.objects.count, 2)
        XCTAssertLessThan(scan.objects[0].bounds.midX, 0.5)
        XCTAssertGreaterThan(scan.objects[1].bounds.midX, 0.5)
        XCTAssertNotEqual(
            scan.instance(at: CGPoint(x: 0.2, y: 0.5)),
            scan.instance(at: CGPoint(x: 0.75, y: 0.5))
        )
    }

    func testSeveralSmallItemsAreAllKept() {
        let side = 50
        var labels = [UInt8](repeating: 0, count: side * side)
        let origins = [2, 18, 34]
        for row in origins {
            for column in origins {
                fill(&labels, width: side, x: column..<(column + 5), y: row..<(row + 5), value: 1)
            }
        }
        let scan = InstanceOutline.scan(width: side, height: side, labels: labels)
        XCTAssertEqual(scan.objects.count, 9)
    }

    func testPaddedCropStaysInsideThePhoto() {
        let padded = ImageCrop.padded(CGRect(x: 0, y: 0, width: 0.2, height: 0.2))
        XCTAssertEqual(padded.minX, 0, accuracy: 0.001)
        XCTAssertEqual(padded.minY, 0, accuracy: 0.001)
        XCTAssertGreaterThan(padded.width, 0.2)
        XCTAssertLessThanOrEqual(padded.maxX, 1)
        XCTAssertLessThanOrEqual(padded.maxY, 1)
    }

    func testProofRectKeepsTheObjectAndAddsContext() {
        let object = CGRect(x: 0.4, y: 0.35, width: 0.2, height: 0.22)
        let proof = ImageCrop.proofRect(object)
        XCTAssertLessThanOrEqual(proof.minX, object.minX)
        XCTAssertLessThanOrEqual(proof.minY, object.minY)
        XCTAssertGreaterThanOrEqual(proof.maxX, object.maxX)
        XCTAssertGreaterThanOrEqual(proof.maxY, object.maxY)
        XCTAssertGreaterThan(proof.width, object.width + 0.05)
        XCTAssertLessThan(proof.width, 0.8)
        XCTAssertGreaterThanOrEqual(proof.minX, 0)
        XCTAssertLessThanOrEqual(proof.maxX, 1)
    }

    func testProofRectExpandsATinyCornerWithoutLeavingTheFrame() {
        let object = CGRect(x: 0, y: 0, width: 0.05, height: 0.04)
        let proof = ImageCrop.proofRect(object)
        XCTAssertEqual(proof.minX, 0, accuracy: 0.001)
        XCTAssertEqual(proof.minY, 0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(proof.width, 0.33)
        XCTAssertGreaterThanOrEqual(proof.height, 0.33)
        XCTAssertLessThanOrEqual(proof.maxX, 1)
        XCTAssertLessThanOrEqual(proof.maxY, 1)
        XCTAssertLessThanOrEqual(proof.minX, object.minX)
        XCTAssertGreaterThanOrEqual(proof.maxX, object.maxX)
    }

    func testProofRectKeepsAnObjectOnTheFarEdge() {
        let object = CGRect(x: 0.94, y: 0.7, width: 0.06, height: 0.08)
        let proof = ImageCrop.proofRect(object)
        XCTAssertLessThanOrEqual(proof.maxX, 1)
        XCTAssertGreaterThanOrEqual(proof.maxX, object.maxX - 0.001)
        XCTAssertLessThanOrEqual(proof.minX, object.minX)
        XCTAssertLessThanOrEqual(proof.minY, object.minY)
        XCTAssertGreaterThanOrEqual(proof.maxY, object.maxY - 0.001)
        XCTAssertGreaterThanOrEqual(proof.width, 0.33)
    }

    func testProofJpegCropsToTheObjectAndStartsWithAJpegHeader() {
        let width = 240
        let height = 180
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Could not build a test image")
            return
        }
        ctx.setFillColor(CGColor(red: 0.15, green: 0.12, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let object = CGRect(x: 0.45, y: 0.35, width: 0.16, height: 0.22)
        if let pixel = ImageCrop.pixelRect(imageSize: CGSize(width: width, height: height), normalizedTopLeft: object) {
            let painted = CGRect(x: pixel.minX, y: CGFloat(height) - pixel.maxY, width: pixel.width, height: pixel.height)
            ctx.setFillColor(CGColor(red: 0.05, green: 0.8, blue: 0.08, alpha: 1))
            ctx.fill(painted)
        }
        guard let image = ctx.makeImage() else {
            XCTFail("Could not build a test image")
            return
        }
        let box = VisualBox(
            id: UUID(),
            name: "MUG",
            similarity: 0.9,
            rect: object,
            contour: [
                CGPoint(x: 0.45, y: 0.35),
                CGPoint(x: 0.61, y: 0.35),
                CGPoint(x: 0.61, y: 0.57),
                CGPoint(x: 0.45, y: 0.57)
            ]
        )
        guard let data = FrameProof.jpeg(cgImage: image, box: box) else {
            XCTFail("Proof JPEG was not written")
            return
        }
        XCTAssertEqual([UInt8](data.prefix(2)), [0xFF, 0xD8])
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            XCTFail("Proof JPEG could not be read back")
            return
        }
        XCTAssertLessThan(decoded.width, width)
        XCTAssertLessThan(decoded.height, height)
        XCTAssertGreaterThan(decoded.width, 40)
        XCTAssertGreaterThan(decoded.height, 40)
        guard let read = CGContext(
            data: nil,
            width: decoded.width,
            height: decoded.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Could not read the proof JPEG")
            return
        }
        read.draw(decoded, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        guard let raw = read.data else {
            XCTFail("Could not read the proof JPEG")
            return
        }
        let pixels = raw.bindMemory(to: UInt8.self, capacity: read.bytesPerRow * decoded.height)
        func sample(_ column: Int, _ row: Int) -> (UInt8, UInt8, UInt8) {
            let offset = row * read.bytesPerRow + column * 4
            return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
        }
        var marked = 0
        var objectPixels = 0
        for row in 0..<decoded.height {
            for column in 0..<decoded.width {
                let (red, green, blue) = sample(column, row)
                if green > 180, blue > 180, red < 90 { marked += 1 }
                if green > 140, blue < 90, red < 80 { objectPixels += 1 }
            }
        }
        XCTAssertGreaterThan(marked, 20)
        XCTAssertGreaterThan(objectPixels, 80)
    }

    func testProofRectOfTheFullFrameStaysTheFullFrame() {
        let proof = ImageCrop.proofRect(CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(proof.minX, 0, accuracy: 0.001)
        XCTAssertEqual(proof.minY, 0, accuracy: 0.001)
        XCTAssertEqual(proof.width, 1, accuracy: 0.001)
        XCTAssertEqual(proof.height, 1, accuracy: 0.001)
    }

    private func fill(_ labels: inout [UInt8], width: Int, x: Range<Int>, y: Range<Int>, value: UInt8) {
        for row in y {
            for column in x {
                labels[row * width + column] = value
            }
        }
    }

    func testTopLeftFlipsVisionCoordinates() {
        let flipped = ScanGrid.topLeft(CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        XCTAssertEqual(flipped.minX, 0.1, accuracy: 0.0001)
        XCTAssertEqual(flipped.minY, 0.4, accuracy: 0.0001)
        XCTAssertEqual(flipped.height, 0.4, accuracy: 0.0001)
    }
}
