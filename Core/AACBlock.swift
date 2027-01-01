import AVFoundation

/// Each HTTP response is a self-contained AAC-LC stream with ADTS headers.
/// A fresh connection, a seek and the next block all use the same decoder.
struct AACBlock {
    let data: Data
    let frames: Int
    let trim: Int

    private static let edge = 1024
    private static let packetLimit = 20
    private static let byteLimit = 1536  // 6144 bits per channel for AAC-LC

    private static func frequencyIndex(_ rate: Int) -> UInt8? {
        switch rate {
        case 44100: return 4
        case 48000: return 3
        default: return nil
        }
    }

    private static func format(_ rate: Int) -> AVAudioFormat? {
        AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                 AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                 AVEncoderBitRateKey: 256_000])
    }

    #if os(macOS)
    /// Called only on the packetizer queue or the music folder actor. Mirror a
    /// short section at both edges so the codec never sees an abrupt cut
    /// adjacent to audible samples. Discard these guards and Apple's priming.
    /// Keep the post-DSP Float32 samples intact all the way to Apple's encoder.
    static func encode(_ pcm: [Float], rate: Int) -> Self? {
        let frames = pcm.count / 2
        guard let index = frequencyIndex(rate), pcm.count.isMultiple(of: 2),
              (rate / 4..<(rate / 4 + 512)).contains(frames),
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                        channels: 2, interleaved: true),
              let output = format(rate),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.bitRateStrategy = AVAudioBitRateStrategy_Constant
        converter.bitRate = 256_000
        let size = frames + 2 * edge
        let compressed = AVAudioCompressedBuffer(format: output, packetCapacity: UInt32(packetLimit),
                                                maximumPacketSize: byteLimit)
        var next = 0
        var error: NSError?
        let status = converter.convert(to: compressed, error: &error) { request, result in
            guard next < size else { result.pointee = .endOfStream; return nil }
            let count = min(Int(request), size - next)
            guard count > 0, let chunk = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: UInt32(count)),
                  let target = chunk.floatChannelData?[0] else { result.pointee = .noDataNow; return nil }
            chunk.frameLength = UInt32(count)
            for i in 0..<count {
                let j = next + i - edge
                let source = j < 0 ? -j - 1 : (j >= frames ? 2 * frames - j - 1 : j)
                target[2 * i] = pcm[2 * source]
                target[2 * i + 1] = pcm[2 * source + 1]
            }
            next += count
            result.pointee = .haveData
            return chunk
        }
        let trim = Int(converter.primeInfo.leadingFrames) + edge
        guard status == .haveData, next == size, error == nil,
              Int(compressed.packetCount) * 1024 >= trim + frames + edge,
              let descriptions = compressed.packetDescriptions else { return nil }
        var result = Data(capacity: Int(compressed.byteLength) + Int(compressed.packetCount) * 7)
        for i in 0..<Int(compressed.packetCount) {
            let item = descriptions[i]
            let length = Int(item.mDataByteSize) + 7
            guard (8...byteLimit + 7).contains(length) else { return nil }
            result.append(contentsOf: [0xff, 0xf1, 0x40 | (index << 2), 0x80 | UInt8(length >> 11),
                                       UInt8(truncatingIfNeeded: length >> 3),
                                       UInt8((length & 7) << 5) | 0x1f, 0xfc])
            let start = compressed.data.advanced(by: Int(item.mStartOffset)).assumingMemoryBound(to: UInt8.self)
            result.append(start, count: length - 7)
        }
        return AACBlock(data: result, frames: frames, trim: trim)
    }
    #endif

    func decode(rate: Int) -> AVAudioPCMBuffer? {
        guard let index = Self.frequencyIndex(rate),
              (rate / 4..<(rate / 4 + 512)).contains(frames),
              (Self.edge...6144).contains(trim),
              data.count <= Self.packetLimit * (Self.byteLimit + 7) else { return nil }
        // Validate packet lengths, LC profile, rate and channel configuration
        // before any network-provided lengths reach AudioToolbox.
        var packets: [Range<Int>] = []
        var i = data.startIndex
        while i < data.endIndex {
            guard packets.count < Self.packetLimit, data.endIndex - i >= 7,
                  data[i] == 0xff, data[i + 1] == 0xf1, data[i + 2] == 0x40 | (index << 2),
                  data[i + 3] & 0xfc == 0x80, data[i + 6] == 0xfc else { return nil }
            let length = (Int(data[i + 3] & 3) << 11) | (Int(data[i + 4]) << 3) | Int(data[i + 5] >> 5)
            guard (8...Self.byteLimit + 7).contains(length), length <= data.endIndex - i else { return nil }
            packets.append((i + 7)..<(i + length))
            i += length
        }
        let capacity = packets.count * 1024
        guard (Self.edge..<Self.edge + 1024).contains(capacity - trim - frames),
              let input = Self.format(rate),
              let output = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
              let converter = AVAudioConverter(from: input, to: output),
              let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: UInt32(capacity)),
              let channels = pcm.floatChannelData else { return nil }
        var next = 0
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, result in
            guard next < packets.count else { result.pointee = .endOfStream; return nil }
            let packet = packets[next]
            let frame = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: Self.byteLimit)
            data.copyBytes(to: frame.data.assumingMemoryBound(to: UInt8.self), from: packet)
            frame.byteLength = UInt32(packet.count)
            frame.packetCount = 1
            frame.packetDescriptions?[0] = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
            next += 1
            result.pointee = .haveData
            return frame
        }
        guard status == .haveData, error == nil, Int(pcm.frameLength) == capacity else { return nil }
        for channel in 0..<2 {
            memmove(channels[channel], channels[channel] + trim, frames * MemoryLayout<Float>.size)
        }
        pcm.frameLength = UInt32(frames)
        return pcm
    }
}
