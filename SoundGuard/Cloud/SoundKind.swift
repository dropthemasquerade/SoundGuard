import Foundation

/// Coarse label for LISTEN FOR. It gates local alarms and which near misses may leave the phone.
enum SoundKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case voice
    case electronic
    case animal
    case mechanical
    case instrument

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voice: return "VOICE"
        case .electronic: return "ELECTRONIC"
        case .animal: return "ANIMAL"
        case .mechanical: return "MECHANICAL"
        case .instrument: return "INSTRUMENT"
        }
    }

    /// Every kind, including voice. Kept for callers that have not applied LISTEN FOR yet.
    static let uploadDefault = Set(allCases)

    /// Monitor default. People talking is the point: voice is on, and the other kinds stay on so a beep can still alarm.
    static let listenDefault: Set<SoundKind> = [.voice, .electronic, .animal, .mechanical, .instrument]

    /// Factory string from before voice was included. An untouched phone still has this in sg.listenKinds.
    static let legacyListenDefaultRaw = "electronic,animal,mechanical,instrument"

    static func parse(_ raw: String) -> Set<SoundKind> {
        Set(raw.split(separator: ",").compactMap { SoundKind(rawValue: String($0)) })
    }

    static func serialize(_ kinds: Set<SoundKind>) -> String {
        allCases.filter { kinds.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}

/// One loud frame, measured on the live pitch rather than the armed target.
struct SoundKindCue: Equatable {
    var energy: Double
    var pitchHz: Double
    var pitchConfidence: Double
    var harmonicity: Double
    var flatness: Double
    var formantContrast: Double
    var flux: Double
    var entropy: Double
    var speech: Bool
    var lowShare: Double
    var highShare: Double
    var fundamentalShare: Double
    var partialCount: Int

    init(_ frame: AudioFrameFeatures) {
        let tilt = Self.bandTilt(frame.bands)
        let partials = frame.livePartials
        energy = Double(frame.energy)
        pitchHz = Double(frame.pitchHz)
        pitchConfidence = Double(frame.pitchConfidence)
        harmonicity = Double(frame.liveHarmonicity)
        flatness = Double(frame.spectralFlatness)
        formantContrast = Double(frame.formantContrast)
        flux = Double(frame.spectralFlux)
        entropy = Double(frame.bandEntropy)
        speech = frame.speech
        lowShare = tilt.low
        highShare = tilt.high
        fundamentalShare = Double(partials.first ?? 0)
        partialCount = partials.filter { $0 > 0.06 }.count
    }

    init(
        energy: Double = 0.02,
        pitchHz: Double = 0,
        pitchConfidence: Double = 0,
        harmonicity: Double = 0,
        flatness: Double = 0,
        formantContrast: Double = 0,
        flux: Double = 0,
        entropy: Double = 0,
        speech: Bool = false,
        lowShare: Double = 0,
        highShare: Double = 0,
        fundamentalShare: Double = 0,
        partialCount: Int = 0
    ) {
        self.energy = energy
        self.pitchHz = pitchHz
        self.pitchConfidence = pitchConfidence
        self.harmonicity = harmonicity
        self.flatness = flatness
        self.formantContrast = formantContrast
        self.flux = flux
        self.entropy = entropy
        self.speech = speech
        self.lowShare = lowShare
        self.highShare = highShare
        self.fundamentalShare = fundamentalShare
        self.partialCount = partialCount
    }

    /// Log-mel bands are low to high. The first and last pairs are the tilt.
    private static func bandTilt(_ bands: [Float]) -> (low: Double, high: Double) {
        guard bands.count >= 4 else { return (0, 0) }
        let weights = bands.map { exp(Double($0)) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return (0, 0) }
        let low = weights.prefix(2).reduce(0, +) / total
        let high = weights.suffix(2).reduce(0, +) / total
        return (low, high)
    }
}

/// On-device gate. It is a measurement rule, not a trained recognizer.
enum SoundKindClassifier {
    /// `allowVoice` false skips the formant-only voice rule. A frame already flagged as speech still returns voice.
    static func classify(_ cues: [SoundKindCue], allowVoice: Bool = true) -> SoundKind {
        let loud = cues.filter { $0.energy >= 0.0008 }
        let rows = loud.isEmpty ? cues : loud
        guard !rows.isEmpty else { return .mechanical }

        let speechFraction = Double(rows.filter(\.speech).count) / Double(rows.count)
        let pitched = rows.filter { $0.pitchConfidence >= 0.45 && $0.pitchHz > 1 }
        let pitchedFraction = Double(pitched.count) / Double(rows.count)
        let medianPitch = median(pitched.map(\.pitchHz))
        let span = semitoneSpan(pitched.map(\.pitchHz))
        let harmonicity = median(rows.map(\.harmonicity))
        let flatness = median(rows.map(\.flatness))
        let formant = median(rows.map(\.formantContrast))
        let flux = median(rows.map(\.flux))
        let entropy = median(rows.map(\.entropy))
        let lowShare = median(rows.map(\.lowShare))
        let highShare = median(rows.map(\.highShare))
        let fundamentalShare = median(rows.map(\.fundamentalShare))
        let partialCount = Int(median(rows.map { Double($0.partialCount) }).rounded())

        if speechFraction >= 0.34 { return .voice }
        if allowVoice, medianPitch >= 75, medianPitch <= 450, formant >= 0.62, flatness < 0.32, pitchedFraction >= 0.45 {
            return .voice
        }
        if medianPitch >= 750, pitchedFraction >= 0.35, harmonicity >= 0.16, flatness < 0.30, formant < 0.45,
           span >= 0.9 || flux >= 0.07 {
            return .animal
        }

        let simple = fundamentalShare >= 0.62 || partialCount <= 2 || flatness < 0.08
        let stable = pitchedFraction >= 0.5 && span < 1.1 && flux < 0.12 && formant < 0.50
        if stable && (simple || harmonicity >= 0.5) {
            return .electronic
        }
        if pitchedFraction >= 0.45, harmonicity >= 0.40, formant < 0.40, flatness < 0.18, span >= 1.1, flux < 0.22 {
            return .electronic
        }

        let tonal = pitchedFraction >= 0.4 && harmonicity >= 0.25 && flatness < 0.22 && formant < 0.55
        if tonal && (partialCount >= 3 || fundamentalShare < 0.75) {
            return .instrument
        }
        if flux >= 0.16, flatness >= 0.08, flatness <= 0.45, harmonicity < 0.48,
           entropy >= 0.65, entropy <= 1.75, pitchedFraction < 0.75, highShare < 0.55 {
            return .animal
        }
        if lowShare >= 0.45, harmonicity < 0.4 { return .mechanical }
        if flatness >= 0.22, harmonicity < 0.35 { return .mechanical }
        if medianPitch > 1, medianPitch < 95, pitchedFraction >= 0.35, flatness >= 0.10 { return .mechanical }
        if harmonicity >= 0.3, pitchedFraction >= 0.35 { return .electronic }
        return .mechanical
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return 0.5 * (sorted[middle - 1] + sorted[middle])
        }
        return sorted[middle]
    }

    private static func semitoneSpan(_ pitches: [Double]) -> Double {
        let usable = pitches.filter { $0 > 1 }
        guard usable.count >= 2, let low = usable.min(), let high = usable.max(), low > 0 else { return 0 }
        return (log2(high) - log2(low)) * 12
    }
}
