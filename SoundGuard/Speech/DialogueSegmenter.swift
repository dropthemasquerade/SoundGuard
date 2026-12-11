import Foundation

struct DialogueFrame: Equatable, Sendable {
    var time: Double
    var energy: Double
    var pitchHz: Double
    var pitchConfidence: Double
    var speech: Bool
}

struct TimedWord: Equatable, Sendable {
    var text: String
    var start: Double
    var duration: Double
}

struct DialogueTurn: Codable, Equatable, Sendable {
    var speaker: Int
    var text: String
    var start: Double
    var end: Double
}

/// Splits one conversation into speakers by pitch. This is not a trained diarizer.
enum DialogueSegmenter {
    /// Two or more voices can be kept apart. A further voice joins the nearest of these.
    static let maxSpeakers = 4

    static func speakerCount(frames: [DialogueFrame]) -> Int {
        Set(clusterIDs(runs(from: frames))).count
    }

    static func turns(frames: [DialogueFrame], words: [TimedWord]) -> [DialogueTurn] {
        let spoken = words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !spoken.isEmpty else { return [] }
        let voiceRuns = runs(from: frames)
        let ids = clusterIDs(voiceRuns)
        var labeled: [(speaker: Int, word: TimedWord)] = []
        var previous = 1
        for word in spoken {
            let speaker = speaker(for: word, runs: voiceRuns, ids: ids, previous: previous)
            labeled.append((speaker, word))
            previous = speaker
        }
        return merge(labeled)
    }

    private static let newSpeakerSemitones = 4.0
    private static let runGap = 0.28
    private static let mergeGap = 0.70

    private struct Run {
        var start: Double
        var end: Double
        var pitch: Double?
    }

    private struct Cluster {
        var id: Int
        var pitch: Double?
        var count: Int
    }

    private static func runs(from frames: [DialogueFrame]) -> [Run] {
        let voiced = frames.filter(\.speech).sorted { $0.time < $1.time }
        guard var last = voiced.first else { return [] }
        var bucket = [last]
        var result: [Run] = []
        func flush() {
            let start = bucket[0].time
            let end = bucket[bucket.count - 1].time + 0.01
            let pitches = bucket.compactMap { frame -> Double? in
                guard frame.pitchConfidence >= 0.45, frame.pitchHz >= 75, frame.pitchHz <= 450 else { return nil }
                return frame.pitchHz
            }
            result.append(Run(start: start, end: end, pitch: median(pitches)))
        }
        for frame in voiced.dropFirst() {
            if frame.time - last.time > runGap {
                flush()
                bucket = [frame]
            } else {
                bucket.append(frame)
            }
            last = frame
        }
        flush()
        return result
    }

    private static func clusterIDs(_ runs: [Run]) -> [Int] {
        var clusters: [Cluster] = []
        return runs.map { assign($0.pitch, clusters: &clusters) }
    }

    private static func assign(_ pitch: Double?, clusters: inout [Cluster]) -> Int {
        if clusters.isEmpty {
            clusters.append(Cluster(id: 1, pitch: pitch, count: 1))
            return 1
        }
        guard let pitch else { return clusters[clusters.count - 1].id }
        if let index = clusters.firstIndex(where: { $0.pitch == nil }) {
            clusters[index].pitch = pitch
            clusters[index].count += 1
            return clusters[index].id
        }
        let nearest = clusters.enumerated().min { lhs, rhs in
            semitones(lhs.element.pitch ?? pitch, pitch) < semitones(rhs.element.pitch ?? pitch, pitch)
        }!
        if semitones(nearest.element.pitch ?? pitch, pitch) <= newSpeakerSemitones || clusters.count >= maxSpeakers {
            let index = nearest.offset
            let count = max(1, clusters[index].count)
            let base = clusters[index].pitch ?? pitch
            clusters[index].pitch = (base * Double(count) + pitch) / Double(count + 1)
            clusters[index].count = count + 1
            return clusters[index].id
        }
        let id = clusters.count + 1
        clusters.append(Cluster(id: id, pitch: pitch, count: 1))
        return id
    }

    private static func speaker(for word: TimedWord, runs: [Run], ids: [Int], previous: Int) -> Int {
        guard !runs.isEmpty, runs.count == ids.count else { return 1 }
        let mid = word.start + max(0, word.duration) / 2
        if let index = runs.firstIndex(where: { mid >= $0.start - 0.05 && mid <= $0.end + 0.05 }) {
            return ids[index]
        }
        let nearest = runs.enumerated().min { lhs, rhs in
            abs(mid - center(lhs.element)) < abs(mid - center(rhs.element))
        }
        if let nearest, abs(mid - center(nearest.element)) <= 0.45 {
            return ids[nearest.offset]
        }
        return previous
    }

    private static func center(_ run: Run) -> Double {
        (run.start + run.end) / 2
    }

    private static func merge(_ labeled: [(speaker: Int, word: TimedWord)]) -> [DialogueTurn] {
        var turns: [DialogueTurn] = []
        for item in labeled {
            let text = item.word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let end = item.word.start + max(0, item.word.duration)
            if let last = turns.last, last.speaker == item.speaker, item.word.start - last.end <= mergeGap {
                turns[turns.count - 1].text = join(last.text, text)
                turns[turns.count - 1].end = max(last.end, end)
            } else {
                turns.append(DialogueTurn(speaker: item.speaker, text: text, start: item.word.start, end: end))
            }
        }
        return turns
    }

    private static func join(_ left: String, _ right: String) -> String {
        if usesIdeographs(left) || usesIdeographs(right) { return left + right }
        return left + " " + right
    }

    private static func usesIdeographs(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
        }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return 0.5 * (sorted[middle - 1] + sorted[middle])
        }
        return sorted[middle]
    }

    private static func semitones(_ a: Double, _ b: Double) -> Double {
        guard a > 1, b > 1 else { return 0 }
        return abs(12 * log2(a / b))
    }
}
