import Foundation
import AVFoundation

enum AudioFidelity {
    static func check() {
        var checked = 0
        var methods = Set<UInt8>()
        for rate in [8000, 11025, 22050, 32000, 44100, 48000, 88200, 96000, 192000] {
            for extra in [0, 511] {
                let frames = (rate + 3) / 4 + extra
                var source = [Float](repeating: 0, count: frames * 2)
                for i in 0..<frames {
                    let t = Double(i) * 2 * .pi / Double(rate)
                    // Independent channels, a quiet tail and a near-Nyquist tone.
                    let amplitude = i < frames / 2 ? 0.7 : 0.000_000_01
                    source[2 * i] = Float(amplitude * sin(997 * t))
                    source[2 * i + 1] = Float(amplitude * cos(Double(rate) * 0.47 * t))
                }
                source[0] = 0.891
                source[1] = -0.891
                source[22] = -0.0
                source[23] = Float.leastNonzeroMagnitude
                source[frames * 2 - 2] = -0.891
                source[frames * 2 - 1] = 0.891
                let encoded = LosslessAudio.encode(source)
                // Force the raw wire format as well. A predictable test tone
                // normally compresses, but a client must accept either method.
                var raw = Data(encoded.standard.prefix(9))
                raw[0] = 0
                source.withUnsafeBytes { raw.append(contentsOf: $0) }
                precondition(LosslessAudio.decode(raw.dropLast(), rate: rate) == nil)
                precondition(LosslessAudio.decode(raw + Data([0]), rate: rate) == nil)
                for packet in [encoded.standard, encoded.modern, raw].compactMap({ $0 }) {
                    methods.insert(packet[0])
                    let pcm = LosslessAudio.decode(packet, rate: rate)!
                    precondition(pcm.frameLength == frames && pcm.format.channelCount == 2)
                    let stereo = pcm.floatChannelData!
                    for i in source.indices {
                        precondition(source[i].bitPattern == stereo[i % 2][i / 2].bitPattern)
                    }
                    checked += source.count
                    var corrupt = packet
                    corrupt[5] ^= 1
                    precondition(LosslessAudio.decode(corrupt, rate: rate) == nil)
                    corrupt[0] = 255
                    precondition(LosslessAudio.decode(corrupt, rate: rate) == nil)
                    precondition(LosslessAudio.decode(packet.prefix(8), rate: rate) == nil)
                }
            }
        }
        let nonfinite = LosslessAudio.encode(Array(repeating: Float.nan, count: 24000))
        precondition(LosslessAudio.decode(nonfinite.standard, rate: 48000) == nil)
        print("PASS lossless Float32, nine rates, \(checked) bit-identical samples, methods \(methods.sorted())")
    }

    /// Continuous synthetic stereo across independently encoded packets.
    /// Inspect every reconstructed sample, including both sides of each join.
    static func checkDataSaver() {
        for rate in [44100, 48000] {
            var next = 0, bytes = 0
            var noise = 0.0, power = 0.0, worst = 0.0
            for n in 0..<20 {
                let frames = rate / 4 + n * 19
                var source = [Float]()
                for k in next..<(next + frames) {
                    let t = Double(k) * 2 * Double.pi / Double(rate)
                    source.append(Float(0.244140625 * sin(t * 433.02)))
                    source.append(Float(0.213623046875 * cos(t * 797.1)))
                }
                next += frames
                let block = AACBlock.encode(source, rate: rate)!
                let output = block.decode(rate: rate)!
                precondition(output.frameLength == frames && output.format.channelCount == 2)
                bytes += block.data.count
                for i in source.indices {
                    let value = Double(source[i])
                    let error = Double(output.floatChannelData![i % 2][i / 2]) - value
                    noise += error * error
                    power += value * value
                    worst = max(worst, abs(error))
                }
            }
            let snr = 10 * log10(power / noise)
            let cost = Double(bytes) * 3600 * Double(rate) / 1e6 / Double(next)
            precondition(snr > 40 && worst < 0.03)
            print("PASS 20 AAC blocks at \(rate) Hz, \(snr) dB SNR, max error \(worst), \(cost) MB/h")
        }
    }
}
