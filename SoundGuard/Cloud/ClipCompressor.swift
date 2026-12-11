import Compression
import Foundation

enum ClipCompressor {
    struct Payload {
        var body: Data
        var codec: String
    }

    /// 16-bit PCM WAV, then zlib. Apple's COMPRESSION_ZLIB is raw deflate, so the
    /// bytes uploaded to the review server get a standard zlib header and Adler32.
    /// A failed deflate falls back to the WAV bytes; the server compresses that copy.
    static func payload(samples: [Float], sampleRate: Int = 16_000) -> Payload {
        let wav = WaveFile.encode(samples: samples, sampleRate: sampleRate)
        if let zipped = zlib(wav), zipped.count < wav.count {
            return Payload(body: zipped, codec: "zlib")
        }
        return Payload(body: wav, codec: "wav")
    }

    static func zlib(_ source: Data) -> Data? {
        guard let raw = deflate(source) else { return nil }
        var out = Data([0x78, 0x9c])
        out.append(raw)
        let sum = adler32(source)
        out.append(contentsOf: [
            UInt8((sum >> 24) & 0xff),
            UInt8((sum >> 16) & 0xff),
            UInt8((sum >> 8) & 0xff),
            UInt8(sum & 0xff),
        ])
        return out
    }

    static func inflate(_ source: Data) -> Data? {
        guard let raw = rawDeflate(source) else { return nil }
        var bound = max(raw.count * 4, 64 * 1024)
        let cap = 4 << 20
        while bound <= cap {
            if let decoded = decode(raw, bound: bound) {
                return decoded
            }
            bound *= 2
        }
        return nil
    }

    private static func deflate(_ source: Data) -> Data? {
        guard !source.isEmpty else { return nil }
        let bound = source.count + 128 + source.count / 8
        var destination = Data(count: bound)
        let written = destination.withUnsafeMutableBytes { destRaw -> Int in
            source.withUnsafeBytes { srcRaw -> Int in
                guard let dest = destRaw.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dest, bound, src, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return destination.prefix(written)
    }

    private static func rawDeflate(_ source: Data) -> Data? {
        guard source.count > 6, source[0] == 0x78 else { return nil }
        var start = 2
        if source[1] & 0x20 != 0 {
            guard source.count > 10 else { return nil }
            start = 6
        }
        guard start < source.count - 4 else { return nil }
        return source.subdata(in: start..<(source.count - 4))
    }

    private static func decode(_ source: Data, bound: Int) -> Data? {
        var destination = Data(count: bound)
        let written = destination.withUnsafeMutableBytes { destRaw -> Int in
            source.withUnsafeBytes { srcRaw -> Int in
                guard let dest = destRaw.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dest, bound, src, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return destination.prefix(written)
    }

    private static func adler32(_ source: Data) -> UInt32 {
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for byte in source {
            s1 = (s1 + UInt32(byte)) % 65521
            s2 = (s2 + s1) % 65521
        }
        return (s2 << 16) | s1
    }
}
