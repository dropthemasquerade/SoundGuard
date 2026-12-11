import XCTest
@testable import SoundGuard

final class SoundMatcherTests: XCTestCase {
    func testIdenticalVectorsHaveCosineOne() {
        let vector: [Float] = [0.2, 0.4, 0.6, 0.1, -0.3]
        XCTAssertEqual(MFCC.cosine(vector, vector), 1, accuracy: 0.0001)
    }

    func testSameSineMatchesBetterThanDifferentSine() {
        let extractor = AudioFeatureExtractor()
        let a = sine(freq: 1000, seconds: 0.6)
        let b = sine(freq: 1000, seconds: 0.6, phase: 0.4)
        let c = sine(freq: 3200, seconds: 0.6)
        let templateA = extractor.extractTemplate(from: a, profile: .beep)
        let templateB = extractor.extractTemplate(from: b, profile: .beep)
        let templateC = extractor.extractTemplate(from: c, profile: .beep)
        let same = SoundMatcher.similarity(between: templateA, and: templateB)
        let different = SoundMatcher.similarity(between: templateA, and: templateC)
        XCTAssertGreaterThan(same, different)
        XCTAssertGreaterThan(same, 0.55)
    }

    func testLiveScoringTracksMatchingTone() {
        let extractor = AudioFeatureExtractor()
        let reference = sine(freq: 880, seconds: 0.8)
        let template = extractor.extractTemplate(from: reference, profile: .beep)
        let matcher = SoundMatcher()
        matcher.load(template)

        extractor.reset()
        let liveMatch = extractor.append(sine(freq: 880, seconds: 0.8), streamTime: 0)
        var peakMatch: Float = 0
        for frame in liveMatch {
            peakMatch = max(peakMatch, matcher.score(frame: frame).similarity)
        }

        matcher.resetBuffer()
        extractor.reset()
        let liveOther = extractor.append(sine(freq: 2400, seconds: 0.8), streamTime: 0)
        var peakOther: Float = 0
        for frame in liveOther {
            peakOther = max(peakOther, matcher.score(frame: frame).similarity)
        }

        XCTAssertGreaterThan(peakMatch, peakOther)
    }

    func testAdjacentPianoNotesStayApart() {
        let extractor = AudioFeatureExtractor()
        let notes = [60, 61, 62, 64, 67, 72]
        let templates = notes.map { midi in
            extractor.extractTemplate(from: piano(midi: midi, seconds: 1.0), profile: .beep)
        }
        for template in templates {
            XCTAssertTrue(template.pitched, "expected a stable pitch")
            XCTAssertGreaterThan(template.pitchHz, 50)
        }
        for (index, template) in templates.enumerated() {
            let same = SoundMatcher.similarity(
                between: template,
                and: extractor.extractTemplate(from: piano(midi: notes[index], seconds: 1.0, brightness: 0.55), profile: .beep)
            )
            XCTAssertGreaterThan(same, 0.8, "midi \(notes[index]) did not match itself: \(same)")
            if index + 1 < templates.count {
                let other = SoundMatcher.similarity(between: template, and: templates[index + 1])
                XCTAssertLessThan(other, 0.55, "midi \(notes[index]) vs \(notes[index + 1]) = \(other)")
            }
        }
        let c4 = templates[0]
        let c5 = templates[5]
        XCTAssertLessThan(SoundMatcher.similarity(between: c4, and: c5), 0.55)
    }

    func testSineFingerprintIsAFundamental() {
        let profile = HarmonicProfile.fingerprint(samples: sine(freq: 880, seconds: 0.8))
        XCTAssertFalse(profile.partials.isEmpty)
        XCTAssertEqual(profile.hz, 880, accuracy: 40)
        XCTAssertGreaterThan(profile.partials[0], 0.55)
        XCTAssertGreaterThan(profile.harmonicity, 0.35)
    }

    func testRichToneFingerprintDiffersFromASine() {
        let pure = HarmonicProfile.fingerprint(samples: sine(freq: 440, seconds: 0.8))
        let rich = HarmonicProfile.fingerprint(samples: richTone(freq: 440, seconds: 0.8))
        XCTAssertGreaterThan(HarmonicProfile.shapeScore(rich.partials, rich.partials), 0.95)
        XCTAssertLessThan(HarmonicProfile.shapeScore(pure.partials, rich.partials), 0.72)
    }

    func testNoiseHasNoHarmonicFingerprint() {
        var noise = [Float](repeating: 0, count: 16_000)
        var state: UInt64 = 0x123456789
        for index in 0..<noise.count {
            state = state &* 6364136223846793005 &+ 1
            let unit = Float(state % 10_000) / 10_000
            noise[index] = unit * 0.4 - 0.2
        }
        let profile = HarmonicProfile.fingerprint(samples: noise)
        XCTAssertTrue(profile.partials.isEmpty)
    }

    func testLivePianoNoteRejectsItsNeighbor() {
        let extractor = AudioFeatureExtractor()
        let template = extractor.extractTemplate(from: piano(midi: 60, seconds: 1.0), profile: .beep)
        let matcher = SoundMatcher()
        matcher.load(template)

        func peak(midi: Int) -> Float {
            matcher.resetBuffer()
            extractor.reset()
            var best: Float = 0
            for frame in extractor.append(piano(midi: midi, seconds: 1.0), streamTime: 0) {
                best = max(best, matcher.score(frame: frame).similarity)
            }
            return best
        }

        let same = peak(midi: 60)
        let neighbor = peak(midi: 61)
        let octave = peak(midi: 72)
        XCTAssertGreaterThan(same, 0.8)
        XCTAssertLessThan(neighbor, 0.55)
        XCTAssertLessThan(octave, 0.55)
        XCTAssertGreaterThan(same, neighbor)
    }

    func testCollectedClipTrainsALocalModel() {
        let template = AudioFeatureExtractor().extractTemplate(from: piano(midi: 60, seconds: 1.0), profile: .beep)
        XCTAssertTrue(template.model.isTrained)
        XCTAssertEqual(template.model.weights.count, LocalSoundModel.dimension)
        XCTAssertEqual(template.featureVersion, ReferenceTemplate.currentFeatureVersion)
    }

    func testSamePitchSineDoesNotMatchTheCollectedPiano() {
        let extractor = AudioFeatureExtractor()
        let note = piano(midi: 60, seconds: 1.0)
        let template = extractor.extractTemplate(from: note, profile: .beep)
        let matcher = SoundMatcher()
        matcher.load(template)
        let same = peak(matcher, extractor, note)
        let tone = peak(matcher, extractor, sine(freq: 261.63, seconds: 1.0))
        XCTAssertGreaterThan(same, 0.8, "collected piano scored \(same)")
        XCTAssertLessThan(tone, 0.55, "same-pitch sine scored \(tone)")
    }

    func testAReversedMelodyDoesNotKeepTheForwardScore() {
        let rising = (0..<SpectralTrace.steps).map { step -> [Float] in
            let t = Float(step) / Float(SpectralTrace.steps - 1)
            return SpectralTrace.normalize([1 - t, t, 0.05, 0, 0, 0, 0, 0])
        }
        let falling = (0..<SpectralTrace.steps).map { step -> [Float] in
            let t = Float(step) / Float(SpectralTrace.steps - 1)
            return SpectralTrace.normalize([t, 1 - t, 0.05, 0, 0, 0, 0, 0])
        }
        XCTAssertGreaterThan(SpectralTrace.alignment(rising, rising), 0.95)
        let other = SpectralTrace.alignment(rising, falling)
        XCTAssertLessThan(other, 0.75)
        XCTAssertLessThan(SpectralTrace.mix(0.95, trace: other, available: true), 0.85)
    }

    func testDifferentContoursStayApart() {
        let up = sine(freq: 880, seconds: 0.35) + sine(freq: 1_320, seconds: 0.35)
        let down = sine(freq: 880, seconds: 0.35) + sine(freq: 660, seconds: 0.35)
        let extractor = AudioFeatureExtractor()
        let template = extractor.extractTemplate(from: up, profile: .beep)
        XCTAssertFalse(template.trace.isEmpty)
        let same = SoundMatcher.similarity(
            between: template,
            and: extractor.extractTemplate(from: up, profile: .beep)
        )
        let other = SoundMatcher.similarity(
            between: template,
            and: extractor.extractTemplate(from: down, profile: .beep)
        )
        XCTAssertGreaterThan(same, 0.75, "rising replay scored \(same)")
        XCTAssertLessThan(other, same - 0.15, "falling contour scored \(other) against \(same)")
    }

    func testOneSteadyPitchDoesNotMatchATwoToneClip() {
        let alert = sine(freq: 880, seconds: 0.4) + sine(freq: 1_320, seconds: 0.4)
        let extractor = AudioFeatureExtractor()
        let template = extractor.extractTemplate(from: alert, profile: .beep)
        let matcher = SoundMatcher()
        matcher.load(template)
        let same = peak(matcher, extractor, alert)
        let hum = peak(matcher, extractor, sine(freq: 880, seconds: 0.8))
        XCTAssertGreaterThan(same, 0.75, "two-tone replay scored \(same)")
        XCTAssertLessThan(hum, 0.55, "steady first pitch scored \(hum)")
    }

    func testOtherCollectedSoundsAreLearnedAsNegatives() {
        let kept = AudioFeatureExtractor().extractTemplate(from: piano(midi: 60, seconds: 1.0), profile: .beep)
        let other = AudioFeatureExtractor().extractTemplate(from: piano(midi: 67, seconds: 1.0), profile: .beep)
        let fitted = kept.model.refit(contra: [other], pitchHz: kept.pitchHz, pitched: kept.pitched)
        XCTAssertTrue(fitted.isTrained)
        let before = medianScore(kept.model, LocalSoundModel.features(from: other))
        let after = medianScore(fitted, LocalSoundModel.features(from: other))
        let itself = medianScore(fitted, LocalSoundModel.features(from: kept))
        XCTAssertLessThan(after, before)
        XCTAssertGreaterThan(itself, 0.8)
    }

    private func peak(_ matcher: SoundMatcher, _ extractor: AudioFeatureExtractor, _ samples: [Float]) -> Float {
        matcher.resetBuffer()
        extractor.reset()
        var best: Float = 0
        for frame in extractor.append(samples, streamTime: 0) {
            best = max(best, matcher.score(frame: frame).similarity)
        }
        return best
    }

    private func medianScore(_ model: LocalSoundModel, _ rows: [[Float]]) -> Float {
        let scores = rows.map { model.similarity(of: $0) }.sorted()
        guard !scores.isEmpty else { return 0 }
        return scores[scores.count / 2]
    }

    func testVoiceIsSpeechAndTonesAreNot() {
        func share(_ samples: [Float]) -> (speech: Int, loud: Int) {
            let frames = AudioFeatureExtractor().append(samples, streamTime: 0).filter { $0.energy >= 0.006 }
            return (frames.filter(\.speech).count, frames.count)
        }

        let vowelShare = share(vowel(glide: false))
        XCTAssertGreaterThan(vowelShare.loud, 40)
        XCTAssertGreaterThan(Double(vowelShare.speech) / Double(vowelShare.loud), 0.75)

        let glide = share(vowel(glide: true))
        XCTAssertGreaterThan(glide.loud, 40)
        XCTAssertGreaterThan(Double(glide.speech) / Double(glide.loud), 0.5)

        let whisperShare = share(whisper())
        XCTAssertGreaterThan(whisperShare.loud, 40)
        XCTAssertGreaterThan(Double(whisperShare.speech) / Double(whisperShare.loud), 0.5)

        XCTAssertEqual(share(sine(freq: 880, seconds: 1)).speech, 0)
        XCTAssertEqual(share(sine(freq: 200, seconds: 1)).speech, 0)
        XCTAssertEqual(share(saw(freq: 180, seconds: 1)).speech, 0)
        XCTAssertEqual(share(piano(midi: 60, seconds: 1.2)).speech, 0)
        XCTAssertEqual(share(piano(midi: 48, seconds: 1.2)).speech, 0)
        XCTAssertEqual(share(coloredNoise(cutoff: 800)).speech, 0)
        XCTAssertEqual(share(coloredNoise(cutoff: 1_500)).speech, 0)
        XCTAssertEqual(share(coloredNoise(cutoff: 2_500)).speech, 0)
    }

    private func piano(midi: Int, seconds: Double, brightness: Double = 0.35) -> [Float] {
        let frequency = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
        let sampleRate = AudioDSP.sampleRate
        let count = Int(seconds * sampleRate)
        let inharmonicity = 0.0002
        return (0..<count).map { index in
            let time = Double(index) / sampleRate
            let envelope = exp(-time * 1.6) * (1 - exp(-time * 120))
            var sample = 0.0
            for harmonic in 1...10 {
                let partial = Double(harmonic) * frequency * sqrt(1 + inharmonicity * Double(harmonic * harmonic))
                if partial >= sampleRate / 2 { break }
                sample += exp(-Double(harmonic) * brightness) * sin(2 * Double.pi * partial * time)
            }
            return Float(sample * envelope * 0.2)
        }
    }

    private func richTone(freq: Double, seconds: Double) -> [Float] {
        let sampleRate = AudioDSP.sampleRate
        let count = Int(seconds * sampleRate)
        let weights = [1.0, 0.72, 0.5, 0.34, 0.22, 0.14]
        return (0..<count).map { index in
            let time = Double(index) / sampleRate
            var sample = 0.0
            for (harmonic, weight) in weights.enumerated() {
                sample += weight * sin(2 * Double.pi * freq * Double(harmonic + 1) * time)
            }
            return Float(sample * 0.12)
        }
    }

    private func sine(freq: Double, seconds: Double, phase: Double = 0) -> [Float] {
        let sr = AudioDSP.sampleRate
        let n = Int(seconds * sr)
        return (0..<n).map { i in
            Float(sin(2 * Double.pi * freq * Double(i) / sr + phase))
        }
    }

    private func saw(freq: Double, seconds: Double) -> [Float] {
        let sr = AudioDSP.sampleRate
        let n = Int(seconds * sr)
        return (0..<n).map { index in
            let phase = (freq * Double(index) / sr).truncatingRemainder(dividingBy: 1)
            return Float(0.15 * (2 * phase - 1))
        }
    }

    /// Pulse train through parallel formant resonators. Steady and gliding vowels.
    private func vowel(glide: Bool, seconds: Double = 1.2) -> [Float] {
        let sr = AudioDSP.sampleRate
        let count = Int(seconds * sr)
        var phase = 0.0
        var pulses = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / sr
            let f0 = glide ? 110 + 90 * (0.5 + 0.5 * sin(2 * Double.pi * 1.5 * time)) : 140
            phase += f0 / sr
            if phase >= 1 {
                phase -= floor(phase)
                pulses[index] = 1
            }
        }
        let tracks: [(Double, Double)] = glide
            ? [(500, 90), (900, 110), (1400, 140), (2500, 180)]
            : [(730, 80), (1090, 90), (2440, 120)]
        let gains = [1.0, 0.7, 0.45, 0.25]
        var mixed = [Float](repeating: 0, count: count)
        for (index, track) in tracks.enumerated() {
            let filtered = resonator(pulses, center: track.0, bandwidth: track.1)
            let gain = Float(gains[min(index, gains.count - 1)])
            for sampleIndex in 0..<count {
                mixed[sampleIndex] += filtered[sampleIndex] * gain
            }
        }
        return scale(mixed, rms: 0.12)
    }

    /// Formant-shaped noise with a slow amplitude wobble. Unvoiced speech.
    private func whisper(seconds: Double = 1.2) -> [Float] {
        var state: UInt64 = 0x123456789
        let count = Int(seconds * AudioDSP.sampleRate)
        let raw = (0..<count).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1
            return Float(state % 10_000) / 10_000 * 0.3 - 0.15
        }
        var mixed = [Float](repeating: 0, count: count)
        for (center, bandwidth, gain) in [(700.0, 90.0, 1.0), (1_500.0, 140.0, 0.6), (2_600.0, 180.0, 0.35)] {
            let filtered = resonator(raw, center: center, bandwidth: bandwidth)
            for index in 0..<count {
                mixed[index] += filtered[index] * Float(gain)
            }
        }
        for index in 0..<count {
            let time = Double(index) / AudioDSP.sampleRate
            let gate = 0.35 + 0.65 * (0.5 + 0.5 * sin(2 * Double.pi * 4 * time))
            mixed[index] *= Float(gate)
        }
        return scale(mixed, rms: 0.1)
    }

    private func coloredNoise(cutoff: Double) -> [Float] {
        var state: UInt64 = 0x123456789
        let count = Int(AudioDSP.sampleRate)
        let raw = (0..<count).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1
            return Float(state % 10_000) / 10_000 * 0.3 - 0.15
        }
        let coefficient = exp(-2 * Double.pi * cutoff / AudioDSP.sampleRate)
        var filtered = 0.0
        let lowpassed = raw.map { sample -> Float in
            filtered = (1 - coefficient) * Double(sample) + coefficient * filtered
            return Float(filtered)
        }
        return scale(lowpassed, rms: 0.1)
    }

    private func resonator(_ input: [Float], center: Double, bandwidth: Double) -> [Float] {
        let sr = AudioDSP.sampleRate
        let radius = exp(-Double.pi * bandwidth / sr)
        let theta = 2 * Double.pi * center / sr
        let a1 = 2 * radius * cos(theta)
        let a2 = -(radius * radius)
        var y1 = 0.0
        var y2 = 0.0
        var output = [Float](repeating: 0, count: input.count)
        for index in 0..<input.count {
            let y = Double(input[index]) + a1 * y1 + a2 * y2
            y2 = y1
            y1 = y
            output[index] = Float(y)
        }
        return output
    }

    private func scale(_ samples: [Float], rms target: Float) -> [Float] {
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 }
        let rms = sqrt(energy / Float(max(samples.count, 1)))
        guard rms > 1e-8 else { return samples }
        let gain = target / rms
        return samples.map { $0 * gain }
    }
}
