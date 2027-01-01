import AVFoundation
import Compression
import zlib

/// One independently decodable, interleaved stereo Float32 block. Apple
/// platforms here are little-endian. The nine-byte prefix holds the method,
/// stereo frame count and CRC-32 of the original post-DSP bytes.
enum LosslessAudio {
    static let contentType = "application/vnd.aeq.float32"

    static var mesh: compression_algorithm? {
        #if compiler(>=6.4)
        if #available(macOS 27, iOS 27, *) { return COMPRESSION_LZMESH }
        #endif
        return nil
    }

    private static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        UInt32(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count)))
    }

    #if os(macOS)
    static func encode(_ samples: [Float]) -> (standard: Data, modern: Data?) {
        let count = samples.count
        let crc = samples.withUnsafeBytes { checksum($0) }
        var planes = [UInt8](repeating: 0, count: count * 4)
        // Group the high and low bytes of each channel's first differences.
        // Wrapping integer arithmetic preserves even signed zero and subnormals.
        for channel in 0...1 {
            var last: UInt32 = 0
            for i in stride(from: channel, to: count, by: 2) {
                let word = samples[i].bitPattern
                let delta = word &- last
                last = word
                for byte in 0..<4 {
                    planes[i + count * byte] = UInt8(truncatingIfNeeded: delta >> (8 * byte))
                }
            }
        }
        func packet(_ method: UInt8, _ algorithm: compression_algorithm?) -> Data? {
            var prefix = Data([method])
            for var word in [UInt32(count / 2).littleEndian, crc.littleEndian] {
                withUnsafeBytes(of: &word) { prefix.append(contentsOf: $0) }
            }
            guard let algorithm else {
                samples.withUnsafeBytes { prefix.append(contentsOf: $0) }
                return prefix
            }
            var output = [UInt8](repeating: 0, count: planes.count)
            let size = compression_encode_buffer(&output, planes.count - 1, planes, planes.count, nil, algorithm)
            guard size > 0 else { return nil }
            prefix.append(contentsOf: output.prefix(size))
            return prefix
        }
        let standard = packet(1, COMPRESSION_LZFSE) ?? packet(0, nil)!
        let modern = mesh.flatMap { packet(2, $0) }
        return (standard, modern.flatMap { $0.count < standard.count ? $0 : nil })
    }
    #endif

    static func decode(_ data: Data, rate: Int) -> AVAudioPCMBuffer? {
        guard (8000...192000).contains(rate), data.count > 9 else { return nil }
        let frames = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 1, as: UInt32.self)) }
        let expected = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 5, as: UInt32.self) }
        guard ((rate + 3) / 4..<((rate + 3) / 4 + 512)).contains(frames),
              data.count <= 9 + frames * 8 else { return nil }
        let count = frames * 2
        let payload = data.dropFirst(9)
        var samples = [Float](repeating: 0, count: count)
        if data.first == 0 {
            guard payload.count == count * 4 else { return nil }
            _ = samples.withUnsafeMutableBytes { payload.copyBytes(to: $0) }
        } else {
            let algorithm: compression_algorithm
            switch data.first {
            case 1: algorithm = COMPRESSION_LZFSE
            case 2:
                guard let mesh else { return nil }
                algorithm = mesh
            default: return nil
            }
            // One extra byte detects oversized output instead of accepting a prefix.
            var planes = [UInt8](repeating: 0, count: count * 4 + 1)
            let size = payload.withUnsafeBytes { bytes in
                compression_decode_buffer(&planes, count * 4 + 1,
                    bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, algorithm)
            }
            guard size == count * 4 else { return nil }
            for channel in 0...1 {
                var last: UInt32 = 0
                for i in stride(from: channel, to: count, by: 2) {
                    var delta: UInt32 = 0
                    for byte in 0..<4 {
                        delta |= UInt32(planes[i + count * byte]) << (8 * byte)
                    }
                    last &+= delta
                    samples[i] = Float(bitPattern: last)
                }
            }
        }
        guard samples.withUnsafeBytes({ checksum($0) }) == expected,
              samples.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)),
              let channels = pcm.floatChannelData else { return nil }
        pcm.frameLength = UInt32(frames)
        for i in 0..<frames {
            channels[0][i] = samples[2 * i]
            channels[1][i] = samples[2 * i + 1]
        }
        return pcm
    }
}

#if os(macOS)
/// Constructed off the audio thread. AAC is only served on an explicit request.
struct StreamAudio: Sendable {
    enum Preference {
        case lossless, mesh, aac

        init(headers: [String: String]) {
            if headers["accept"]?.split(separator: ",").contains(where: {
                $0.trimmingCharacters(in: .whitespaces) == "audio/aac"
            }) == true {
                self = .aac
            } else if headers["x-aeq-compression"] == "lzmesh" {
                self = .mesh
            } else {
                self = .lossless
            }
        }
    }

    let standard: Data
    let modern: Data?
    let aac: AACBlock?

    init(samples: [Float], rate: Int) {
        (standard, modern) = LosslessAudio.encode(samples)
        aac = AACBlock.encode(samples, rate: rate)
    }
}
#endif
