import Foundation

enum WaveFile {
    static func encode(samples: [Float], sampleRate: Int = 16_000) -> Data {
        let frames = samples.count
        var pcm = Data(count: frames * MemoryLayout<Int16>.size)
        pcm.withUnsafeMutableBytes { raw in
            let dest = raw.bindMemory(to: Int16.self)
            for index in 0..<frames {
                let clamped = max(-1, min(1, samples[index]))
                dest[index] = Int16(clamped * 32_767)
            }
        }
        var data = Data()
        func append(_ string: String) { data.append(contentsOf: string.utf8) }
        func appendU32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendU16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let dataSize = UInt32(pcm.count)
        append("RIFF")
        appendU32(36 + dataSize)
        append("WAVE")
        append("fmt ")
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate) * 2)
        appendU16(2)
        appendU16(16)
        append("data")
        appendU32(dataSize)
        data.append(pcm)
        return data
    }

    struct Header: Equatable {
        var channels: Int
        var sampleRate: Int
        var bitsPerSample: Int
        var dataSize: Int
        var sampleCount: Int { bitsPerSample > 0 ? dataSize / (bitsPerSample / 8) / max(1, channels) : 0 }
    }

    /// Parses a canonical 44-byte PCM header. Returns nil when RIFF/WAVE/fmt /data or the sizes are inconsistent.
    static func parseHeader(_ data: Data) -> Header? {
        guard data.count >= 44 else { return nil }
        func tag(_ at: Int) -> String { String(decoding: data.subdata(in: at..<at + 4), as: UTF8.self) }
        func u32(_ at: Int) -> Int {
            Int(data[at]) | Int(data[at + 1]) << 8 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 24
        }
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        guard tag(0) == "RIFF", tag(8) == "WAVE", tag(12) == "fmt ", tag(36) == "data" else { return nil }
        guard u16(20) == 1 else { return nil }
        let dataSize = u32(40)
        guard dataSize > 0, 44 + dataSize <= data.count, u32(4) == 36 + dataSize else { return nil }
        return Header(channels: u16(22), sampleRate: u32(24), bitsPerSample: u16(34), dataSize: dataSize)
    }

    /// Decodes 16-bit mono PCM written by `encode`.
    static func decodeSamples(_ data: Data) -> [Float]? {
        guard let header = parseHeader(data), header.bitsPerSample == 16, header.channels == 1 else { return nil }
        let count = header.dataSize / 2
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for index in 0..<count {
                let lo = Int16(raw[44 + index * 2])
                let hi = Int16(raw[44 + index * 2 + 1])
                let value = Int16(bitPattern: UInt16(bitPattern: lo) | UInt16(bitPattern: hi) << 8)
                out[index] = Float(value) / 32_768
            }
        }
        return out
    }

    static func write(samples: [Float], to url: URL, sampleRate: Int = 16_000) throws {
        let data = encode(samples: samples, sampleRate: sampleRate)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
