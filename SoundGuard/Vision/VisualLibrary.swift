import Foundation
import UIKit

struct VisualTarget: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var createdAt: Date
    var armed: Bool
    /// JPEG file names, one per marked angle. The first is the thumbnail.
    var imageFiles: [String]
    /// Archived Vision feature prints, aligned with `imageFiles`.
    var prints: [Data]

    static let maxAngles = 4
}

/// Marked objects live as files, not in the sound SwiftData store, so a new model cannot reset saved sounds.
final class VisualLibrary {
    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.directory = documents.appendingPathComponent("VisualTargets", isDirectory: true)
        }
    }

    func load() -> [VisualTarget] {
        guard let data = try? Data(contentsOf: manifestURL),
              let targets = try? decoder.decode([VisualTarget].self, from: data) else {
            return []
        }
        return targets.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ targets: [VisualTarget]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(targets)
        try data.write(to: manifestURL, options: .atomic)
    }

    func writeJPEG(_ image: UIImage, id: UUID) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "\(id.uuidString)-\(UUID().uuidString.prefix(8)).jpg"
        guard let data = ImagePrep.fit(image).jpegData(compressionQuality: 0.85) else {
            throw VisualError.unreadable
        }
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        return name
    }

    func thumbnail(for target: VisualTarget) -> UIImage? {
        guard let name = target.imageFiles.first else { return nil }
        return UIImage(contentsOfFile: directory.appendingPathComponent(name).path)
    }

    func deleteFiles(for target: VisualTarget) {
        for name in target.imageFiles {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private var manifestURL: URL {
        directory.appendingPathComponent("manifest.json")
    }
}
