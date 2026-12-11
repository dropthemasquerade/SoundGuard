import Foundation

/// A linear model fit on one collected clip.
/// Pitch only rejects a different note. It does not by itself make a match.
struct LocalSoundModel: Codable, Equatable {
    var weights: [Float] = []
    var bias: Float = 0
    var center: [Float] = []
    var scale: [Float] = []
    var negAnchor: Float = 0
    var posAnchor: Float = 0
    /// Positive rows from the collected clip, kept so other saved targets can be learned as negatives.
    var examples: [[Float]] = []
    /// Pitch over the clip, in Hz. Zero entries are unpitched. Empty when the clip has no stable pitch.
    var pitchTrack: [Float] = []
    /// Semitone gap between the low and high ends of that track.
    var pitchTravel: Float = 0

    static let mfccCount = 12
    static let partialCount = 8
    /// MFCC 1...12, their frame-to-frame delta, 8 partials, and harmonicity.
    static let dimension = 33

    var isTrained: Bool {
        weights.count == Self.dimension
            && center.count == Self.dimension
            && scale.count == Self.dimension
            && posAnchor > negAnchor + 0.05
    }

    static func train(frames: [AudioFrameFeatures]) -> LocalSoundModel {
        let rows = subsample(features(from: frames), limit: 48)
        guard rows.count >= 8 else { return LocalSoundModel() }
        let negatives = contrasts(for: rows)
        guard negatives.count >= 8 else { return LocalSoundModel() }
        var model = fit(clean: rows, positives: augment(rows), negatives: negatives)
        guard model.isTrained else { return model }
        let track = pitchTrack(from: frames)
        model.pitchTrack = track.samples
        model.pitchTravel = track.travel
        return model
    }

    /// Re-fit so other collected targets sit on the reject side of this clip.
    func refit(contra: [ReferenceTemplate], pitchHz: Float, pitched: Bool) -> LocalSoundModel {
        guard isTrained, examples.count >= 8 else { return self }
        var negatives = LocalSoundModel.contrasts(for: examples)
        let meanMFCC = LocalSoundModel.mean(examples.map { Array($0.prefix(LocalSoundModel.mfccCount)) })
        for template in contra {
            if LocalSoundModel.sameTake(template, pitchHz: pitchHz, pitched: pitched, meanMFCC: meanMFCC) {
                continue
            }
            negatives.append(contentsOf: LocalSoundModel.subsample(LocalSoundModel.features(from: template), limit: 24))
        }
        guard negatives.count >= 8 else { return self }
        var fitted = LocalSoundModel.fit(
            clean: examples,
            positives: LocalSoundModel.augment(examples),
            negatives: negatives
        )
        guard fitted.isTrained else { return self }
        fitted.pitchTrack = pitchTrack
        fitted.pitchTravel = pitchTravel
        return fitted
    }

    /// How much of the collected pitch shape is present in `live` (Hz, zero when unpitched).
    static func pitchAgreement(live: [Float], track: [Float]) -> Float {
        guard track.count >= 8, live.count >= 8 else { return 0 }
        var compared = 0
        var matched = 0
        for step in 0..<track.count {
            let reference = track[step]
            guard reference > 1 else { continue }
            compared += 1
            let position = Double(step) / Double(max(track.count - 1, 1))
            let index = min(live.count - 1, Int((position * Double(live.count - 1)).rounded()))
            let heard = live[index]
            guard heard > 1 else { continue }
            if PitchMatch.semitoneDistance(reference, heard) <= 0.85 {
                matched += 1
            }
        }
        guard compared >= 4 else { return 1 }
        let agreement = Float(matched) / Float(compared)
        return max(0, min(1, (agreement - 0.45) / 0.55))
    }

    private static func pitchTrack(from frames: [AudioFrameFeatures]) -> (samples: [Float], travel: Float) {
        let confident = frames.compactMap { frame -> Float? in
            frame.pitchConfidence >= 0.55 && frame.pitchHz > 1 ? frame.pitchHz : nil
        }.sorted()
        guard confident.count >= 8, frames.count >= 8 else { return ([], 0) }
        let travel = PitchMatch.semitoneDistance(percentile(confident, 0.10), percentile(confident, 0.90))
        let steps = 32
        var track = [Float](repeating: 0, count: steps)
        for step in 0..<steps {
            let index = min(frames.count - 1, Int((Double(step) * Double(frames.count - 1) / Double(steps - 1)).rounded()))
            let frame = frames[index]
            if frame.pitchConfidence >= 0.55, frame.pitchHz > 1 {
                track[step] = frame.pitchHz
            }
        }
        return (track, travel)
    }

    func similarity(of row: [Float]) -> Float {
        let span = posAnchor - negAnchor
        guard isTrained, span > 0.05, row.count == Self.dimension else { return 0 }
        let logit = Self.dot(weights, standardize(row)) + bias
        guard logit.isFinite else { return 0 }
        return min(1, max(0, (logit - negAnchor) / span))
    }

    static func feature(mfcc: [Float], previous: [Float]?, partials: [Float], harmonicity: Float) -> [Float] {
        var row = [Float](repeating: 0, count: dimension)
        let limit = min(mfccCount, max(0, mfcc.count - 1))
        for index in 0..<limit {
            let value = mfcc[index + 1]
            row[index] = value
            if let previous, previous.count > index + 1 {
                row[mfccCount + index] = value - previous[index + 1]
            }
        }
        if partials.count >= partialCount {
            for index in 0..<partialCount {
                row[mfccCount * 2 + index] = partials[index]
            }
        }
        row[dimension - 1] = harmonicity
        return row
    }

    static func features(from frames: [AudioFrameFeatures]) -> [[Float]] {
        var previous: [Float]?
        var rows: [[Float]] = []
        rows.reserveCapacity(frames.count)
        for frame in frames {
            let mfcc = MFCC.l2Normalize(frame.mfcc)
            rows.append(feature(mfcc: mfcc, previous: previous, partials: frame.partials, harmonicity: frame.harmonicity))
            previous = mfcc
        }
        return rows
    }

    static func features(from template: ReferenceTemplate) -> [[Float]] {
        var previous: [Float]?
        return template.frames.map { mfcc in
            let row = feature(mfcc: mfcc, previous: previous, partials: template.partials, harmonicity: template.harmonicity)
            previous = mfcc
            return row
        }
    }

    private func standardize(_ row: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: Self.dimension)
        for index in 0..<Self.dimension {
            let scale = self.scale[index]
            out[index] = scale > 1e-6 ? (row[index] - center[index]) / scale : 0
        }
        return out
    }

    private static func fit(clean: [[Float]], positives: [[Float]], negatives: [[Float]]) -> LocalSoundModel {
        var model = LocalSoundModel()
        model.examples = clean
        let cloud = positives.isEmpty ? clean : positives
        model.center = mean(cloud)
        model.scale = deviation(cloud, center: model.center)
        let pos = cloud.map { model.standardize($0) }
        let neg = negatives.map { model.standardize($0) }
        let muPos = mean(pos)
        let muNeg = mean(neg)
        let varPos = variance(pos)
        let varNeg = variance(neg)
        var weights = [Float](repeating: 0, count: dimension)
        for index in 0..<dimension {
            let denom = varPos[index] + varNeg[index] + 0.75
            weights[index] = (muPos[index] - muNeg[index]) / denom
        }
        let norm = sqrt(dot(weights, weights))
        guard norm > 1e-5 else { return LocalSoundModel() }
        for index in 0..<dimension {
            weights[index] /= norm
        }
        var midpoint = muPos
        for index in 0..<dimension {
            midpoint[index] = 0.5 * (muPos[index] + muNeg[index])
        }
        let bias = -dot(weights, midpoint)
        model.weights = weights
        model.bias = bias

        let positiveLogits = clean.map { dot(weights, model.standardize($0)) + bias }
        let negativeLogits = negatives.map { dot(weights, model.standardize($0)) + bias }
        model.posAnchor = percentile(positiveLogits, 0.05)
        model.negAnchor = percentile(negativeLogits, 0.90)
        guard model.isTrained else { return LocalSoundModel() }
        return model
    }

    /// Mild brightness and rolloff changes stay inside the collected sound.
    private static func augment(_ rows: [[Float]]) -> [[Float]] {
        var all = rows
        for row in rows {
            all.append(tilt(row, towardHigh: true))
            all.append(tilt(row, towardHigh: false))
        }
        return all
    }

    private static func tilt(_ row: [Float], towardHigh: Bool) -> [Float] {
        var copy = row
        let partialStart = mfccCount * 2
        for index in 2..<mfccCount {
            copy[index] *= towardHigh ? 0.9 : 1.1
        }
        var partials = Array(copy[partialStart..<(partialStart + partialCount)])
        let sum = partials.reduce(0, +)
        if sum > 1e-6 {
            for index in 0..<partialCount {
                let tilt = Float(index) / Float(partialCount - 1)
                let factor = towardHigh ? (0.72 + 0.56 * tilt) : (1.22 - 0.5 * tilt)
                partials[index] = max(0, partials[index] * factor)
            }
            let tilted = partials.reduce(0, +)
            if tilted > 1e-6 {
                for index in 0..<partialCount {
                    copy[partialStart + index] = partials[index] / tilted
                }
            }
        }
        return copy
    }

    /// Same pitch, wrong spectrum. A pure tone, a saw, noise, and a moved envelope.
    private static func contrasts(for rows: [[Float]]) -> [[Float]] {
        var negatives: [[Float]] = []
        negatives.reserveCapacity(rows.count * 4)
        let saw = sawPartials()
        for (index, row) in rows.enumerated() {
            var sine = [Float](repeating: 0, count: dimension)
            sine[0] = row[0] * 0.35
            sine[mfccCount * 2] = 1
            sine[dimension - 1] = 0.9
            appendContrast(sine, source: row, into: &negatives)

            var sawRow = row
            for bin in 0..<mfccCount {
                sawRow[bin] *= 0.3
                sawRow[mfccCount + bin] = 0
            }
            for bin in 0..<partialCount {
                sawRow[mfccCount * 2 + bin] = saw[bin]
            }
            sawRow[dimension - 1] = 0.45
            appendContrast(sawRow, source: row, into: &negatives)

            appendContrast(noiseRow(index), source: row, into: &negatives)

            var shifted = row
            if shifted.count > 4 {
                shifted[1] += 0.30
                shifted[2] += 0.24
                shifted[3] += 0.16
            }
            for bin in 0..<partialCount {
                let mixed = 0.35 * row[mfccCount * 2 + bin] + 0.65 * saw[partialCount - 1 - bin]
                shifted[mfccCount * 2 + bin] = mixed
            }
            appendContrast(shifted, source: row, into: &negatives)
        }
        return negatives
    }

    private static func appendContrast(_ row: [Float], source: [Float], into rows: inout [[Float]]) {
        var distance: Float = 0
        for index in 0..<min(row.count, source.count) {
            let delta = row[index] - source[index]
            distance += delta * delta
        }
        guard distance > 0.04 else { return }
        rows.append(row)
    }

    private static func sawPartials() -> [Float] {
        var partials = (0..<partialCount).map { 1 / Float($0 + 1) }
        let sum = partials.reduce(0, +)
        guard sum > 0 else { return partials }
        for index in 0..<partials.count {
            partials[index] /= sum
        }
        return partials
    }

    private static func noiseRow(_ index: Int) -> [Float] {
        var state = UInt64(index + 1)
        var row = [Float](repeating: 0, count: dimension)
        for bin in 0..<mfccCount {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            row[bin] = Float(state % 1_000) / 1_000 * 0.5 - 0.25
            state = state &* 6_364_136_223_846_793_005 &+ 1
            row[mfccCount + bin] = Float(state % 1_000) / 1_000 * 0.2 - 0.1
        }
        for bin in 0..<partialCount {
            row[mfccCount * 2 + bin] = 1 / Float(partialCount)
        }
        row[dimension - 1] = 0.05
        return row
    }

    private static func sameTake(
        _ template: ReferenceTemplate,
        pitchHz: Float,
        pitched: Bool,
        meanMFCC: [Float]
    ) -> Bool {
        guard let first = template.frames.first, first.count > 1 else { return false }
        let other = feature(mfcc: first, previous: nil, partials: template.partials, harmonicity: template.harmonicity)
        let cosine = MFCC.cosine(meanMFCC, Array(other.prefix(mfccCount)))
        if cosine > 0.96 { return true }
        if pitched, template.pitched, PitchMatch.semitoneDistance(pitchHz, template.pitchHz) < 0.5, cosine > 0.82 {
            return true
        }
        return false
    }

    private static func subsample(_ rows: [[Float]], limit: Int) -> [[Float]] {
        guard rows.count > limit, limit > 0 else { return rows }
        let step = max(1, rows.count / limit)
        var out: [[Float]] = []
        var index = 0
        while index < rows.count && out.count < limit {
            out.append(rows[index])
            index += step
        }
        return out
    }

    private static func mean(_ rows: [[Float]]) -> [Float] {
        guard let first = rows.first, !rows.isEmpty else { return [] }
        var acc = [Float](repeating: 0, count: first.count)
        for row in rows where row.count == acc.count {
            for index in 0..<acc.count {
                acc[index] += row[index]
            }
        }
        let scale = 1 / Float(rows.count)
        for index in 0..<acc.count {
            acc[index] *= scale
        }
        return acc
    }

    private static func deviation(_ rows: [[Float]], center: [Float]) -> [Float] {
        var acc = [Float](repeating: 0, count: center.count)
        guard !rows.isEmpty else { return acc }
        for row in rows where row.count == center.count {
            for index in 0..<center.count {
                let delta = row[index] - center[index]
                acc[index] += delta * delta
            }
        }
        let scale = 1 / Float(rows.count)
        for index in 0..<acc.count {
            acc[index] = max(0.035, sqrt(acc[index] * scale))
        }
        return acc
    }

    private static func variance(_ rows: [[Float]]) -> [Float] {
        let center = mean(rows)
        var acc = [Float](repeating: 0, count: center.count)
        guard !rows.isEmpty else { return acc }
        for row in rows where row.count == center.count {
            for index in 0..<center.count {
                let delta = row[index] - center[index]
                acc[index] += delta * delta
            }
        }
        let scale = 1 / Float(rows.count)
        for index in 0..<acc.count {
            acc[index] *= scale
        }
        return acc
    }

    private static func percentile(_ values: [Float], _ fraction: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((Float(sorted.count - 1) * fraction).rounded())))
        return sorted[index]
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        let count = min(a.count, b.count)
        var sum: Float = 0
        for index in 0..<count {
            sum += a[index] * b[index]
        }
        return sum
    }
}

/// Time-spectrum of a clip. A single MFCC frame of a short chime is not enough:
/// the band shape has to move the way the saved clip moves.
enum SpectralTrace {
    static let bandCount = 8
    static let steps = 24

    static func bands(from logMel: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: bandCount)
        var counts = [Int](repeating: 0, count: bandCount)
        guard !logMel.isEmpty else { return out }
        for index in 0..<logMel.count {
            let bucket = min(bandCount - 1, index * bandCount / logMel.count)
            out[bucket] += logMel[index]
            counts[bucket] += 1
        }
        for index in 0..<bandCount where counts[index] > 0 {
            out[index] /= Float(counts[index])
        }
        return out
    }

    static func fingerprint(_ frames: [[Float]]) -> [[Float]] {
        let rows = frames.map(normalize)
        guard rows.count >= 4 else { return [] }
        return resample(rows, count: steps)
    }

    static func alignment(_ reference: [[Float]], _ live: [[Float]]) -> Float {
        let count = min(reference.count, live.count)
        guard count >= 4 else { return 0 }
        var sum: Float = 0
        for index in 0..<count {
            sum += max(0, MFCC.cosine(reference[index], live[index]))
        }
        return sum / Float(count)
    }

    /// Full credit once the trace agrees. Below the knee, a lucky frame cannot stay high.
    static func mix(_ similarity: Float, trace: Float, available: Bool) -> Float {
        guard available else { return similarity }
        let credit = min(1, max(0, (trace - 0.35) / 0.27))
        return similarity * (0.25 + 0.75 * credit)
    }

    static func normalize(_ row: [Float]) -> [Float] {
        var row = row
        if row.count < bandCount {
            row.append(contentsOf: [Float](repeating: 0, count: bandCount - row.count))
        } else if row.count > bandCount {
            row = Array(row.prefix(bandCount))
        }
        return MFCC.l2Normalize(row)
    }

    static func resample(_ rows: [[Float]], count: Int) -> [[Float]] {
        guard !rows.isEmpty, count > 0 else { return [] }
        if rows.count == count { return rows }
        return (0..<count).map { step in
            let position = Double(step) * Double(rows.count - 1) / Double(max(count - 1, 1))
            let index = min(rows.count - 1, max(0, Int(position.rounded())))
            return rows[index]
        }
    }
}

enum SoundPattern {
    /// Mean timbre alignment. A sound that changes shape also has to change in the live window.
    static func score(reference: [[Float]], live: [[Float]]) -> Float {
        let aligned = alignment(reference, live)
        let referenceContour = contour(reference)
        guard referenceContour > 0.22 else { return aligned }
        let liveContour = contour(live)
        return aligned * min(1, liveContour / referenceContour)
    }

    static func alignment(_ a: [[Float]], _ b: [[Float]]) -> Float {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let needle = a.count <= b.count ? a : b
        let haystack = a.count <= b.count ? b : a
        var best: Float = 0
        if needle.count < haystack.count && needle.count < 8 {
            return stretch(needle, onto: haystack)
        }
        let limit = max(1, haystack.count - needle.count + 1)
        for offset in 0..<limit {
            best = max(best, meanCosine(needle, haystack, offset: offset))
        }
        return best
    }

    static func stretch(_ live: [[Float]], onto reference: [[Float]]) -> Float {
        guard !live.isEmpty, reference.count > 1 else { return 0 }
        var sum: Float = 0
        for index in 0..<live.count {
            let templateIndex = Int((Double(index) * Double(reference.count - 1) / Double(max(live.count - 1, 1))).rounded())
            sum += MFCC.cosine(live[index], reference[min(templateIndex, reference.count - 1)])
        }
        return sum / Float(live.count)
    }

    static func contour(_ frames: [[Float]]) -> Float {
        guard frames.count >= 4 else { return 0 }
        var worst: Float = 1
        for index in 1..<frames.count {
            worst = min(worst, MFCC.cosine(frames[index - 1], frames[index]))
        }
        return max(0, 1 - worst)
    }

    private static func meanCosine(_ needle: [[Float]], _ haystack: [[Float]], offset: Int) -> Float {
        var sum: Float = 0
        for index in 0..<needle.count {
            sum += MFCC.cosine(needle[index], haystack[offset + index])
        }
        return sum / Float(needle.count)
    }
}

final class SoundMatcher {
    private(set) var template: ReferenceTemplate?
    private var buffer: [[Float]] = []
    private var bands: [[Float]] = []
    private var pitches: [Float] = []
    private var previousMFCC: [Float]?
    private let maxBufferFrames = 120
    /// Pitch shape and the spectral trace can span the whole collected clip, up to the 12s editor limit.
    private let maxPitchFrames = 1_400

    func load(_ template: ReferenceTemplate) {
        self.template = template
        buffer.removeAll(keepingCapacity: true)
        bands.removeAll(keepingCapacity: true)
        pitches.removeAll(keepingCapacity: true)
        previousMFCC = nil
    }

    func clear() {
        template = nil
        buffer.removeAll(keepingCapacity: true)
        bands.removeAll(keepingCapacity: true)
        pitches.removeAll(keepingCapacity: true)
        previousMFCC = nil
    }

    func resetBuffer() {
        buffer.removeAll(keepingCapacity: true)
        bands.removeAll(keepingCapacity: true)
        pitches.removeAll(keepingCapacity: true)
        previousMFCC = nil
    }

    func score(frame: AudioFrameFeatures) -> MatchScore {
        let normalized = MFCC.l2Normalize(frame.mfcc)
        buffer.append(normalized)
        bands.append(frame.bands)
        let heardPitch = frame.pitchConfidence >= 0.55 ? frame.pitchHz : 0
        pitches.append(heardPitch)
        if buffer.count > maxBufferFrames {
            buffer.removeFirst(buffer.count - maxBufferFrames)
        }
        if bands.count > maxPitchFrames {
            bands.removeFirst(bands.count - maxPitchFrames)
        }
        if pitches.count > maxPitchFrames {
            pitches.removeFirst(pitches.count - maxPitchFrames)
        }

        guard let template, !template.frames.isEmpty else {
            previousMFCC = normalized
            return MatchScore(
                similarity: 0,
                energy: frame.energy,
                timestamp: frame.timestamp,
                harmonicity: frame.harmonicity,
                partials: frame.partials,
                speech: frame.speech
            )
        }

        let partialMatch = HarmonicProfile.shapeScore(frame.partials, template.partials)
        let raw = template.model.isTrained
            ? learnedSimilarity(normalized, frame: frame, template: template)
            : legacySimilarity(normalized, frame: frame, template: template)
        let dropout = isPitchDropout(template: template, frame: frame)
        let similarity = dropout
            ? 0
            : SpectralTrace.mix(raw, trace: traceScore(template), available: !template.trace.isEmpty)
        previousMFCC = normalized
        return scored(similarity, frame: frame, partialMatch: partialMatch, pitchDropout: dropout)
    }

    /// The saved clip's band shape, heard over about the same length of audio.
    private func traceScore(_ template: ReferenceTemplate) -> Float {
        guard !template.trace.isEmpty else { return 1 }
        let needed = max(8, template.frames.count)
        guard bands.count >= max(8, needed * 3 / 4) else { return 0 }
        let window = bands.count <= needed + needed / 5 ? bands : Array(bands.suffix(needed))
        let live = SpectralTrace.fingerprint(window)
        guard !live.isEmpty else { return 0 }
        return SpectralTrace.alignment(template.trace, live)
    }

    private func isPitchDropout(template: ReferenceTemplate, frame: AudioFrameFeatures) -> Bool {
        guard template.pitched, template.model.pitchTravel < 1.5 else { return false }
        return frame.pitchConfidence < 0.55 || frame.pitchHz <= 1
    }

    private func learnedSimilarity(_ mfcc: [Float], frame: AudioFrameFeatures, template: ReferenceTemplate) -> Float {
        let row = LocalSoundModel.feature(
            mfcc: mfcc,
            previous: previousMFCC,
            partials: frame.partials,
            harmonicity: frame.harmonicity
        )
        let modelScore = template.model.similarity(of: row)
        let pattern = patternScore(template.frames)
        let referenceChanges = SoundPattern.contour(template.frames) > 0.22
        var similarity = referenceChanges ? min(modelScore, pattern) : modelScore
        if template.model.pitchTravel >= 1.5 {
            similarity *= pitchShapeScore(template)
        } else {
            similarity = Self.rejectOtherPitch(
                similarity,
                templateHz: template.pitchHz,
                templatePitched: template.pitched,
                liveHz: frame.pitchHz,
                confidence: frame.pitchConfidence
            )
        }
        return similarity
    }

    private func pitchShapeScore(_ template: ReferenceTemplate) -> Float {
        let needed = template.frames.count
        guard needed >= 8 else { return 1 }
        let recent = Array(pitches.suffix(min(needed, pitches.count)))
        guard recent.count >= max(8, needed / 2) else { return 0 }
        return LocalSoundModel.pitchAgreement(live: recent, track: template.model.pitchTrack)
    }

    private func legacySimilarity(_ mfcc: [Float], frame: AudioFrameFeatures, template: ReferenceTemplate) -> Float {
        let timbre = MFCC.cosine(mfcc, template.mean)
        if template.pitched {
            return PitchMatch.score(
                pitchHz: frame.pitchHz,
                confidence: frame.pitchConfidence,
                referenceHz: template.pitchHz,
                timbre: timbre
            )
        }
        let windowScore = patternScore(template.frames)
        return max(0, 0.75 * windowScore + 0.25 * max(0, timbre))
    }

    private func patternScore(_ templateFrames: [[Float]]) -> Float {
        let width = templateFrames.count
        guard buffer.count >= min(8, width) else { return 0 }
        let window = Array(buffer.suffix(min(width, buffer.count)))
        if window.count == width {
            return SoundPattern.score(reference: templateFrames, live: window)
        }
        let stretched = SoundPattern.stretch(window, onto: templateFrames)
        let referenceContour = SoundPattern.contour(templateFrames)
        guard referenceContour > 0.22 else { return stretched }
        return stretched * min(1, SoundPattern.contour(window) / referenceContour)
    }

    private func scored(
        _ similarity: Float,
        frame: AudioFrameFeatures,
        partialMatch: Float,
        pitchDropout: Bool
    ) -> MatchScore {
        MatchScore(
            similarity: similarity,
            energy: frame.energy,
            timestamp: frame.timestamp,
            harmonicity: frame.harmonicity,
            partials: frame.partials,
            partialMatch: partialMatch,
            speech: frame.speech,
            pitchDropout: pitchDropout
        )
    }

    static func similarity(between a: ReferenceTemplate, and b: ReferenceTemplate) -> Float {
        let base = untracedSimilarity(between: a, and: b)
        guard !a.trace.isEmpty, !b.trace.isEmpty else { return base }
        return SpectralTrace.mix(base, trace: SpectralTrace.alignment(a.trace, b.trace), available: true)
    }

    private static func untracedSimilarity(between a: ReferenceTemplate, and b: ReferenceTemplate) -> Float {
        if a.frames.isEmpty || b.frames.isEmpty { return 0 }
        if a.model.isTrained {
            let rows = LocalSoundModel.features(from: b)
            guard !rows.isEmpty else { return 0 }
            let modelScore = median(rows.map { a.model.similarity(of: $0) })
            let referenceChanges = SoundPattern.contour(a.frames) > 0.22
            var score = modelScore
            if referenceChanges {
                score = min(modelScore, SoundPattern.score(reference: a.frames, live: b.frames))
            }
            if a.model.pitchTravel >= 1.5 {
                return score * LocalSoundModel.pitchAgreement(live: b.model.pitchTrack, track: a.model.pitchTrack)
            }
            let confidence: Float = b.pitched ? 1 : 0
            return rejectOtherPitch(
                score,
                templateHz: a.pitchHz,
                templatePitched: a.pitched,
                liveHz: b.pitchHz,
                confidence: confidence
            )
        }
        let mean = max(0, MFCC.cosine(a.mean, b.mean))
        if a.pitched || b.pitched {
            guard a.pitched, b.pitched else { return mean * 0.4 }
            return PitchMatch.score(pitchHz: a.pitchHz, confidence: 1, referenceHz: b.pitchHz, timbre: mean)
        }
        return 0.7 * SoundPattern.alignment(a.frames, b.frames) + 0.3 * mean
    }

    /// A confident different note cannot alarm. The same note still has to fit the model.
    static func rejectOtherPitch(
        _ score: Float,
        templateHz: Float,
        templatePitched: Bool,
        liveHz: Float,
        confidence: Float
    ) -> Float {
        guard templatePitched, templateHz > 1 else { return score }
        guard confidence >= 0.55, liveHz > 1 else { return 0 }
        let semitones = PitchMatch.semitoneDistance(liveHz, templateHz)
        guard semitones > 0.45 else { return score }
        return score * PitchMatch.similarity(semitones: semitones)
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return 0.5 * (sorted[middle - 1] + sorted[middle])
        }
        return sorted[middle]
    }
}
