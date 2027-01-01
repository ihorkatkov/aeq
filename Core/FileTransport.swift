import AVFoundation
import Combine
import Foundation

/// Lightweight, allocation-free 4-band + RMS post-DSP audio spectrum analyzer.
/// Splits mono-summed stereo audio into Bass (<220 Hz), Low-Mid (220-900 Hz),
/// Presence (900-3400 Hz), and Air (>3400 Hz) via unconditionally stable 1-pole filters,
/// then log/dB-maps each band into [0, 1] for musical visual metering.
struct AudioBandAnalyzer: Sendable {
    private let a1: Float
    private let a2: Float
    private let a3: Float
    private var lp1a: Float = 0
    private var lp1b: Float = 0
    private var m1hp: Float = 0
    private var m1lp: Float = 0
    private var m2hp: Float = 0
    private var m2lp: Float = 0
    private var hp3a: Float = 0
    private var hp3b: Float = 0

    init(sampleRate: Double) {
        let fs = max(8000.0, sampleRate)
        func coeff(_ hz: Double) -> Float {
            let clamped = min(hz, fs * 0.42)
            return Float(1.0 - exp(-2.0 * Double.pi * clamped / fs))
        }
        a1 = coeff(220.0)
        a2 = coeff(900.0)
        a3 = coeff(3400.0)
    }

    mutating func reset() {
        lp1a = 0; lp1b = 0
        m1hp = 0; m1lp = 0
        m2hp = 0; m2lp = 0
        hp3a = 0; hp3b = 0
    }

    static func mapDB(_ rms: Float, tiltDB: Float = 0) -> Float {
        guard rms.isFinite && rms > 1e-6 else { return 0 }
        let db = 20.0 * log10f(rms) + tiltDB
        let norm = (db + 52.0) / 48.0 // -52 dBFS -> 0.0, -4 dBFS -> 1.0
        return max(0, min(1, norm))
    }

    /// Analyze non-interleaved float stereo buffers with zero allocations.
    mutating func analyze(left: UnsafePointer<Float>, right: UnsafePointer<Float>,
                          offset: Int, count: Int) -> (bands: (Float, Float, Float, Float), rms: Float) {
        guard count > 0 else { return ((0, 0, 0, 0), 0) }
        var sum0: Float = 0
        var sum1: Float = 0
        var sum2: Float = 0
        var sum3: Float = 0
        var sumAll: Float = 0
        let a1 = self.a1, a2 = self.a2, a3 = self.a3
        var lp1a = self.lp1a, lp1b = self.lp1b
        var m1hp = self.m1hp, m1lp = self.m1lp
        var m2hp = self.m2hp, m2lp = self.m2lp
        var hp3a = self.hp3a, hp3b = self.hp3b

        for i in offset..<(offset + count) {
            let x = 0.5 * (left[i] + right[i])
            sumAll += x * x

            // Band 0: 2-stage low-pass @ 220 Hz (Bass)
            lp1a += a1 * (x - lp1a)
            lp1b += a1 * (lp1a - lp1b)
            sum0 += lp1b * lp1b

            // Band 1: high-pass @ 220 Hz -> low-pass @ 900 Hz (Low-Mid)
            m1hp += a1 * (x - m1hp)
            let b1In = x - m1hp
            m1lp += a2 * (b1In - m1lp)
            sum1 += m1lp * m1lp

            // Band 2: high-pass @ 900 Hz -> low-pass @ 3400 Hz (Presence)
            m2hp += a2 * (x - m2hp)
            let b2In = x - m2hp
            m2lp += a3 * (b2In - m2lp)
            sum2 += m2lp * m2lp

            // Band 3: 2-stage high-pass @ 3400 Hz (Air/Treble)
            hp3a += a3 * (x - hp3a)
            let h1 = x - hp3a
            hp3b += a3 * (h1 - hp3b)
            let h2 = h1 - hp3b
            sum3 += h2 * h2
        }

        self.lp1a = lp1a; self.lp1b = lp1b
        self.m1hp = m1hp; self.m1lp = m1lp
        self.m2hp = m2hp; self.m2lp = m2lp
        self.hp3a = hp3a; self.hp3b = hp3b

        let invN = 1.0 / Float(count)
        let b0 = Self.mapDB(sqrtf(sum0 * invN), tiltDB: 0)
        let b1 = Self.mapDB(sqrtf(sum1 * invN), tiltDB: 3)
        let b2 = Self.mapDB(sqrtf(sum2 * invN), tiltDB: 6)
        let b3 = Self.mapDB(sqrtf(sum3 * invN), tiltDB: 9)
        let rms = Self.mapDB(sqrtf(sumAll * invN), tiltDB: 0)
        return ((b0, b1, b2, b3), rms)
    }

    /// Analyze interleaved stereo float samples by delegating directly to the production `analyze` DSP loop.
    mutating func analyzeInterleaved(_ samples: [Float]) -> (bands: [Float], rms: Float) {
        let frames = samples.count / 2
        guard frames > 0 else { return ([0, 0, 0, 0], 0) }
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            left[i] = samples[2 * i]
            right[i] = samples[2 * i + 1]
        }
        let result = left.withUnsafeBufferPointer { lPtr in
            right.withUnsafeBufferPointer { rPtr in
                analyze(left: lPtr.baseAddress!, right: rPtr.baseAddress!, offset: 0, count: frames)
            }
        }
        return ([result.bands.0, result.bands.1, result.bands.2, result.bands.3], result.rms)
    }
}

/// Musical attack/release smoother (~35 ms attack, ~140 ms release) decaying cleanly to 0 on silence.
struct AudioBandSmoother: Sendable {
    private(set) var bands: [Float] = [0, 0, 0, 0]
    private(set) var rms: Float = 0
    private let attackTau: Float
    private let releaseTau: Float

    init(attackSeconds: Float = 0.035, releaseSeconds: Float = 0.140) {
        self.attackTau = max(0.005, attackSeconds)
        self.releaseTau = max(0.020, releaseSeconds)
    }

    mutating func step(targetBands: [Float], targetRMS: Float, dt: Float) -> (bands: [Float], rms: Float) {
        let clampedDT = max(0.001, min(0.25, dt))
        let aAttack = 1.0 - expf(-clampedDT / attackTau)
        let aRelease = 1.0 - expf(-clampedDT / releaseTau)
        for i in 0..<4 {
            let target = i < targetBands.count ? max(0, min(1, targetBands[i])) : 0
            let prev = bands[i]
            let alpha = target > prev ? aAttack : aRelease
            let next = prev + alpha * (target - prev)
            bands[i] = next < 0.004 ? 0 : next
        }
        let clampedRMS = max(0, min(1, targetRMS))
        let rmsAlpha = clampedRMS > rms ? aAttack : aRelease
        let nextRMS = rms + rmsAlpha * (clampedRMS - rms)
        rms = nextRMS < 0.004 ? 0 : nextRMS
        return (bands, rms)
    }

    mutating func reset() {
        bands = [0, 0, 0, 0]
        rms = 0
    }
}

/// Dedicated 30 Hz observable meter so live audio animations never trigger full-screen view re-layouts.
@MainActor
final class AudioLevelMeter: ObservableObject {
    var auditionProgress: UInt64 = 0
    @Published var level: Double = 0
    @Published var bands: [Float] = [0, 0, 0, 0]
    @Published var rms: Float = 0

    func update(bands nextBands: [Float], rms nextRMS: Float, peak: Double) {
        if nextBands.count == 4 {
            bands = nextBands
        }
        rms = nextRMS
        level = peak
    }

    func reset() {
        bands = [0, 0, 0, 0]
        rms = 0
        level = 0
    }
}

#if os(macOS)
extension PhoneRoute {
    static func current() -> PhoneRoute {
        #if LIBRARY_TEST
        return TestOutput.route
        #else
        let route = AudioRoute.current()
        return PhoneRoute(identity: route?.key ?? "unavailable", label: route?.title ?? "No output",
                          wired: route?.headphones ?? false)
        #endif
    }
}
#endif

extension PhoneTone {
    private var gains: Reference.Gains { reference.gains(bass, presence, air) }

    /// True whenever any non-neutral DSP path is active (preset, EQ, Width, Crossfeed, Space, or Boost).
    /// Streams that remain neutral Flat or bypassed throughout stay immediate with zero extra EOF drain frames.
    var needsEOFDrain: Bool {
        !bypass && (preset != Reference.flat.index || bass != 0 || presence != 0 || air != 0 ||
                    width != 1.0 || crossfeed > 0 || space > 0 || boost > 0)
    }

    func apply(to dsp: OpaquePointer) {
        let g = gains
        if bypass {
            pa_reference(dsp, g.number, g.bass, g.presence, g.air)
        } else {
            pa_effects(dsp, g.number, g.bass, g.presence, g.air,
                         Float(width), Float(crossfeed), Float(space), Float(boost))
        }
    }

    /// Unified Library render settings shared by Mac and iOS.
    /// Turning enhancement Off (`enabled == false`) or enabling Compare (`bypass == true`)
    /// routes through the exact same loudness-safe reference path (`pa_reference` + `effectiveGain`),
    /// preventing a +7.7 dB jump when turning Off and guaranteeing bit-identical Mac/iOS Off PCM.
    static func libraryRender(values: LibraryValues, headphone: Reference, effectiveGain: Double,
                              bypass: Bool, enabled: Bool) -> (tone: PhoneTone, gain: Double) {
        var next = values.tone(headphone)
        next.bypass = bypass || !enabled
        return (next, effectiveGain)
    }
}

private enum PlayerFailure: LocalizedError {
    case format, memory, output
    var errorDescription: String? {
        switch self {
        case .format: return "Choose a playable, unprotected mono or stereo audio file."
        case .memory: return "Could not prepare the audio buffers. Please try a different file."
        case .output: return "No playback output is available. Reconnect your headphones or try the speaker."
        }
    }
}

protocol PCMSource: AnyObject {
    var processingFormat: AVAudioFormat { get }
    var length: Int64 { get }
    var framePosition: Int64 { get }
    func seekFrame(_ frame: Int64) throws
    func read(into buffer: AVAudioPCMBuffer, frameCount: UInt32) throws
}

extension AVAudioFile: PCMSource {
    func seekFrame(_ frame: Int64) throws { framePosition = frame }
}

/// Retain the Files access scope for the exact lifetime of the selected track.
/// Library opens clear the previous track before decoding.
private final class Track {
    let url: URL
    let source: PCMSource
    let format: AVAudioFormat
    let length: AVAudioFramePosition
    let ownsScope: Bool
    var rate: Double { format.sampleRate }
    var duration: Double { Double(length) / rate }

    #if os(macOS)
    init(_ client: LibraryClient, _ song: OwnedSong, lifetime: RangeLifetime) throws {
        let input = try RangeDecoder(client, song, lifetime: lifetime)
        source = input
        length = input.length
        format = AVAudioFormat(standardFormatWithSampleRate: input.processingFormat.sampleRate, channels: 2)!
        url = URL(fileURLWithPath: "/")
        ownsScope = false
    }
    #endif

    init(_ url: URL) throws {
        self.url = url
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let input = try AVAudioFile(forReading: url)
            let pcm = input.processingFormat
            guard pcm.channelCount == 1 || pcm.channelCount == 2, pcm.commonFormat == .pcmFormatFloat32,
                  !pcm.isInterleaved, pcm.sampleRate.isFinite, input.length > 0,
                  (8000.0...192000.0).contains(pcm.sampleRate),
                  let stereo = AVAudioFormat(standardFormatWithSampleRate: pcm.sampleRate, channels: 2)
            else { throw PlayerFailure.format }
            source = input
            length = input.length
            format = stereo
            ownsScope = scoped
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit {
        if ownsScope { url.stopAccessingSecurityScopedResource() }
    }
}

/// Linear amplitude transition over a single decoded block.
struct LibraryGain {
    private(set) var level: Float
    var target: Float
    static func amplitude(_ db: Double) -> Float { Float(pow(10, db / 20)) }
    init(_ db: Double) {
        level = Self.amplitude(db)
        target = level
    }
    mutating func render(_ count: Int, write: (Int, Float) -> Void) {
        guard count > 0 else { return }
        let start = level
        let step = (target - start) / Float(count)
        for i in 0..<count { write(i, start + step * Float(i + 1)) }
        level = target
    }
}

/// One playback generation. A fresh generation on seek flushes the old audio and filter history.
private final class Stream {
    private struct MeterSlice {
        var startSample: Int64 = 0
        var endSample: Int64 = 0
        var bands: (Float, Float, Float, Float) = (0, 0, 0, 0)
        var rms: Float = 0
    }

    lazy var engine = AVAudioEngine()
    lazy var node = AVAudioPlayerNode()
    let mix: UnsafeMutablePointer<BlindMix>
    let dsp: OpaquePointer
    let firstFrame: AVAudioFramePosition
    let readBuffer: AVAudioPCMBuffer
    var scratch: [Float]
    var drained = false
    var gain = LibraryGain(0)
    var wetEffectsActive = false
    private var tailStarted = false
    private var tailRemaining = 0
    private var analyzer: AudioBandAnalyzer
    private var slices = [MeterSlice](repeating: MeterSlice(), count: 64)
    private var sliceWrite = 0
    private var sliceCount = 0
    private var renderedFrames: Int64 = 0

    init(track: Track, firstFrame: AVAudioFramePosition, tone: PhoneTone, gainDB: Double, offline: Bool = false) throws {
        let count = AVAudioFrameCount(track.rate * 0.040)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: track.source.processingFormat, frameCapacity: count)
        else { throw PlayerFailure.memory }
        guard let processor = pa_create(track.rate) else { throw PlayerFailure.format }
        guard let mix = blind_create(track.rate) else { pa_destroy(processor); throw PlayerFailure.memory }
        self.mix = mix
        self.firstFrame = firstFrame
        readBuffer = buffer
        scratch = [Float](repeating: 0, count: Int(count) * 2)
        dsp = processor
        gain = LibraryGain(gainDB)
        wetEffectsActive = tone.needsEOFDrain
        analyzer = AudioBandAnalyzer(sampleRate: track.rate)
        tone.apply(to: processor)
        try track.source.seekFrame(firstFrame)
        #if !LIBRARY_TEST
        if offline { return }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: track.format)
        #endif
    }

    deinit { blind_free(mix); pa_destroy(dsp) }

    /// Return the rendered post-DSP band snapshot aligned to the player node's lastRenderTime sample position.
    func levels(at sampleTime: Int64) -> (bands: [Float], rms: Float) {
        guard sliceCount > 0 else { return ([0, 0, 0, 0], 0) }
        let limit = min(sliceCount, slices.count)
        let target = max(0, sampleTime)
        var best = slices[(sliceWrite - 1 + slices.count) % slices.count]
        for back in 0..<limit {
            let idx = (sliceWrite - 1 - back + slices.count * 2) % slices.count
            let slice = slices[idx]
            if target >= slice.startSample && target < slice.endSample {
                let b = slice.bands
                return ([b.0, b.1, b.2, b.3], slice.rms)
            }
            if slice.startSample <= target {
                best = slice
                break
            }
            best = slice
        }
        let b = best.bands
        return ([b.0, b.1, b.2, b.3], best.rms)
    }

    private func renderOutput(_ track: Track, frameCount: Int, splitSlices: Bool,
                              fill: (UnsafeMutableBufferPointer<Float>) -> Void) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(frameCount)
        guard let out = AVAudioPCMBuffer(pcmFormat: track.format, frameCapacity: frames),
              let dst = out.floatChannelData
        else { throw PlayerFailure.memory }
        out.frameLength = frames
        let processor = dsp
        scratch.withUnsafeMutableBufferPointer { block in
            fill(block)
            blind_render(mix, processor, block.baseAddress, frames)
            for i in 0..<frameCount {
                dst[0][i] = block[2 * i]
                dst[1][i] = block[2 * i + 1]
            }
        }
        let step = splitSlices ? max(1, frameCount / 2) : frameCount
        var offset = 0
        while offset < frameCount {
            let chunk = min(step, frameCount - offset)
            let result = analyzer.analyze(left: dst[0], right: dst[1], offset: offset, count: chunk)
            let start = renderedFrames + Int64(offset)
            let end = start + Int64(chunk)
            slices[sliceWrite] = MeterSlice(startSample: start, endSample: end, bands: result.bands, rms: result.rms)
            sliceWrite = (sliceWrite + 1) % slices.count
            if sliceCount < slices.count { sliceCount += 1 }
            offset += chunk
        }
        renderedFrames += Int64(frameCount)
        return out
    }

    /// The AVAudioEngine mixer handles conversion to the active hardware sample rate.
    /// Decoding, allocating and processing happen only on the feeder queue.
    func next(_ track: Track) throws -> AVAudioPCMBuffer {
        let input = readBuffer
        let remaining = max(0, track.length - track.source.framePosition)
        let request = tailStarted ? 0 : AVAudioFrameCount(min(remaining, AVAudioFramePosition(input.frameCapacity)))
        if request > 0 { try track.source.read(into: input, frameCount: request) }
        let n = request == 0 ? 0 : Int(input.frameLength)
        let sourceEOF = tailStarted || n == 0 || track.source.framePosition >= track.length
        if sourceEOF && !tailStarted {
            tailStarted = true
            tailRemaining = wetEffectsActive ? max(0, Int(pa_effect_delay(track.rate))) : 0
        }

        // When source audio has finished, zero-feed the wet DSP lookahead delay (pa_effect_delay)
        // so the peak guard flushes cleanly at EOF without an abrupt true-peak truncation spike.
        if n == 0 && tailRemaining > 0 {
            let flushCount = min(tailRemaining, Int(input.frameCapacity))
            tailRemaining -= flushCount
            drained = tailRemaining <= 0
            return try renderOutput(track, frameCount: flushCount, splitSlices: false) { block in
                for i in 0..<(flushCount * 2) { block[i] = 0 }
            }
        }

        // Some compressed files advertise a few more frames than the decoder emits.
        // In that case a silent one-frame marker drains the preceding queued audio.
        drained = sourceEOF && tailRemaining <= 0
        if n == 0 {
            guard let out = AVAudioPCMBuffer(pcmFormat: track.format, frameCapacity: 1),
                  let dst = out.floatChannelData
            else { throw PlayerFailure.memory }
            out.frameLength = 1
            dst[0][0] = 0
            dst[1][0] = 0
            return out
        }
        guard let src = input.floatChannelData else { throw PlayerFailure.memory }
        let left = src[0]
        let right = src[track.source.processingFormat.channelCount == 2 ? 1 : 0]
        // Apply Library -16 LUFS normalization / trim BEFORE C11 DSP so mastered hot tracks
        // enter DSP with full headroom and Boost / EQ lifts never prematurely slam the limiter.
        return try renderOutput(track, frameCount: n, splitSlices: true) { block in
            gain.render(n) { i, level in
                block[2*i] = left[i] * level
                block[2*i+1] = right[i] * level
            }
        }
    }
}

final class FileTransport: @unchecked Sendable {
    enum Command: Sendable {
        #if DEBUG && targetEnvironment(simulator)
        case fixture(PhonePlayback)
        #endif
        case open(URL, owned: PhoneTone? = nil, gain: Double = 0), toggle, setPlaying(Bool?), seek(Double, id: UInt64 = 0), pause(String)
        #if os(macOS)
        case remote(LibraryClient, OwnedSong, PhoneTone, Double)
        #endif
        case audition(BlindPreview?)
        case adjust(PhoneTone, Double), close
        case routeChanged(unplugged: Bool), tune(PhoneTone, String)
    }
    enum Event: Sendable {
        case state(PhonePlayback), output(PhoneRoute), error(String)
        case meter(bands: [Float], rms: Float, peak: Double)
    }

    // Assigned once before the first command. All mutable playback state below is queue-confined.
    var didOpen: (@MainActor @Sendable (URL) -> Void)?
    var notify: (@MainActor @Sendable (Event) -> Void)?
    private let queue = DispatchQueue(label: "audio.aeq.ios.feeder", qos: .userInitiated)
    private var owned: PhoneTone?
    private var gain = 0.0
    #if os(iOS)
    private let session = AVAudioSession.sharedInstance()
    private var activated = false
    #endif
    private var draft = PhoneDraft(route: PhoneRoute.current())
    private var state = PhonePlayback()
    private var track: Track?
    private var stream: Stream?
    private var timer: DispatchSourceTimer?
    private var smoother = AudioBandSmoother()
    private var tickCount = 0
    private var epoch = 0
    // Preserves active playback intent when a rapid second seek interrupts an in-flight remote seek.
    private var resumeAfterSeek = false

    #if os(macOS)
    private let lifetime = RangeLifetime()

    func finish(_ done: @escaping @MainActor @Sendable () -> Void) {
        lifetime.cancel()
        queue.async {
            self.handle(.close)
            DispatchQueue.main.async { done() }
        }
    }

    #endif

    // Wait for earlier commands (including audio session release) before starting another source.
    func drained() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    func send(_ command: Command) {
        #if os(macOS)
        switch command {
        case .pause, .toggle, .seek, .routeChanged, .close, .setPlaying(false): lifetime.interrupt()
        default: break
        }
        queue.async { if !self.lifetime.isCancelled { self.handle(command) } }
        #else
        queue.async { self.handle(command) }
        #endif
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [notify = self.notify] in notify?(event) }
    }

    private func handle(_ command: Command) {
        #if os(macOS)
        let startGeneration = lifetime.generation
        #endif
        do {
            switch command {
            #if DEBUG && targetEnvironment(simulator)
            case .fixture(let playback):
                state = playback
            #endif
            case .close:
                resumeAfterSeek = false
                stop()
                track = nil
                owned = nil
                state = PhonePlayback()
            case .audition(let preview):
                if let stream { BlindPreview.publish(preview, to: stream.mix) }
                return
            case .adjust(let tone, let db):
                guard owned != nil else { return }
                owned = tone
                gain = db
                if let stream {
                    blind_select(stream.mix, 0)
                    tone.apply(to: stream.dsp)
                    stream.gain.target = LibraryGain.amplitude(db)
                    if tone.needsEOFDrain {
                        stream.wetEffectsActive = true
                    }
                }
                return
            case .open(let url, let preset, let db):
                resumeAfterSeek = false
                stop()
                if preset != nil {
                    track = nil
                    state = PhonePlayback()
                }
                state.isLoading = true
                emit(.state(state))
                let opened = try Track(url)
                DispatchQueue.main.async { [didOpen = self.didOpen] in didOpen?(url) }
                owned = preset
                gain = db
                track = opened
                state = .opened(title: url.deletingPathExtension().lastPathComponent,
                                      duration: opened.duration, rate: opened.rate,
                                      channels: Int(opened.source.processingFormat.channelCount))
            #if os(macOS)
            case .remote(let client, let song, let preset, let db):
                resumeAfterSeek = false
                stop()
                track = nil
                state = PhonePlayback()
                let opened = try Track(client, song, lifetime: lifetime)
                owned = preset
                gain = db
                track = opened
                state = .opened(title: song.title, duration: opened.duration, rate: opened.rate,
                                channels: Int(opened.source.processingFormat.channelCount))
            #endif
            case .toggle:
                if state.isPlaying || resumeAfterSeek {
                    resumeAfterSeek = false
                    stop()
                } else {
                    try play()
                }
            case .setPlaying(let desired):
                if desired == false {
                    resumeAfterSeek = false
                    guard state.isPlaying else { return }
                    stop()
                } else if desired == true {
                    guard !state.isPlaying else { return }
                    resumeAfterSeek = false
                    try play()
                } else {
                    if state.isPlaying || resumeAfterSeek {
                        resumeAfterSeek = false
                        stop()
                    } else {
                        try play()
                    }
                }
            case .pause(let message):
                let wasActive = state.isPlaying || resumeAfterSeek
                resumeAfterSeek = false
                guard wasActive else { return }
                stop()
                state.message = message
            case .seek(let seconds, let id):
                guard track != nil, seconds.isFinite else { return }
                let resume = state.isPlaying || resumeAfterSeek
                resumeAfterSeek = resume && seconds < state.duration
                stop(releaseSession: !resume || seconds >= state.duration)
                state.seekID = max(state.seekID &+ 1, id)
                state.position = max(0, min(seconds, state.duration))
                state.message = state.finished ? "Finished" : ""
                if resume && state.position < state.duration {
                    // Publish the seeked position immediately while keeping isPlaying=true so UI
                    // controls and toggleTrack() never flicker to paused during Range/FLAC seek latency.
                    var seekingState = state
                    seekingState.isPlaying = true
                    emit(.state(seekingState))
                    try play()
                    resumeAfterSeek = false
                }
            case .routeChanged(let unplugged):
                let changed = refreshOutput()
                let wasActive = state.isPlaying || resumeAfterSeek
                resumeAfterSeek = false
                guard wasActive, changed || unplugged else { return }
                // Do not leak music to a newly selected speaker on disconnect.
                #if os(iOS)
                let pause = owned != nil || unplugged || session.currentRoute.outputs.first?.portType == .builtInSpeaker
                stop(releaseSession: pause)
                if pause { state.message = "Output changed · tap play to resume" }
                else { try play() }
                #else
                stop()
                state.message = "Output changed · tap play to resume"
                #endif
            case .tune(let tone, let uid):
                guard owned == nil, draft.update(tone, output: uid) else { return }
                if let stream { blind_select(stream.mix, 0); tone.apply(to: stream.dsp) }
                return
            }
            emit(.state(state))
        } catch {
            #if os(macOS)
            // A newer seek, pause or close interrupted this Range read; let the queued command take over cleanly.
            if lifetime.isCancelled || lifetime.generation != startGeneration { return }
            #endif
            failure(error)
        }
    }

    @discardableResult
    private func refreshOutput() -> Bool {
        let next = PhoneRoute.current()
        guard next != draft.route else { return false }
        draft.route = next
        emit(.output(next))
        return true
    }

    private func play() throws {
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--qa-switch") { state.isPlaying = true; return }
        #endif
        guard let track else { return }
        #if DEBUG && targetEnvironment(simulator)
        // A mistargeted UI test must never activate the host audio session.
        if CommandLine.arguments.contains("--qa-owned") {
            state.message = "Playback disabled in paused fixture"
            return
        }
        #endif
        #if os(iOS)
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        activated = true
        guard !session.currentRoute.outputs.isEmpty else { throw PlayerFailure.output }
        #endif
        if refreshOutput(), owned != nil { throw PlayerFailure.output }
        if state.position >= track.duration { state.position = 0 }
        let frame = min(track.length - 1, AVAudioFramePosition(state.position * track.rate))
        state.generation = UUID()
        let tone = owned ?? draft.tone ?? draft.route.load()
        #if LIBRARY_TEST
        // The isolated transport harness has no audio device or running engine.
        let offline = try Stream(track: track, firstFrame: frame, tone: tone, gainDB: gain)
        let chunk = try offline.next(track)
        precondition(chunk.frameLength > 1)
        let samples = UnsafeBufferPointer(start: chunk.floatChannelData![0], count: Int(chunk.frameLength))
        precondition(samples.allSatisfy(\.isFinite) && samples.contains { abs($0) > 0.00001 })
        TestOutput.started(tone, gain)
        state.isPlaying = true
        #else
        let next = try Stream(track: track, firstFrame: frame, tone: tone, gainDB: gain)
        stream = next
        guard next.engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else {
            throw PlayerFailure.output
        }
        next.engine.prepare()
        try next.engine.start()
        for _ in 0..<4 where !next.drained { try enqueue() }
        #if os(macOS)
        guard !lifetime.isCancelled else { stop(); return }
        #endif
        next.node.play()
        state.isPlaying = true
        state.message = ""
        tickCount = 0
        smoother.reset()
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + .milliseconds(33),
                       repeating: .milliseconds(33), leeway: .milliseconds(8))
        clock.setEventHandler { [weak self] in
            guard let self, let active = self.stream else { return }
            if !active.engine.isRunning {
                self.stop()
                self.state.message = "Output changed · tap play to resume"
                self.refreshOutput()
                self.emit(.state(self.state))
                return
            }
            self.tickCount &+= 1
            let playedSample: Int64 = {
                guard let rendered = active.node.lastRenderTime,
                      let played = active.node.playerTime(forNodeTime: rendered),
                      played.sampleRate > 0 else { return 0 }
                return max(0, played.sampleTime)
            }()
            let raw = active.levels(at: playedSample)
            let smoothed = self.smoother.step(targetBands: raw.bands, targetRMS: raw.rms, dt: 0.033)
            let peak = Double(pa_peak(active.dsp))
            self.emit(.meter(bands: smoothed.bands, rms: smoothed.rms, peak: peak))
            if self.tickCount % 5 == 0 {
                self.updateTime()
                self.state.auditionProgress = blind_progress(active.mix)
                self.state.peak = peak
                self.emit(.state(self.state))
            }
        }
        timer = clock
        clock.resume()
        #endif
    }

    private func enqueue() throws {
        guard let stream, let track, !stream.drained else { return }
        let chunk = try stream.next(track)
        let last = stream.drained
        let token = epoch
        stream.node.scheduleBuffer(chunk, at: nil, options: [],
                                   completionCallbackType: last ? .dataPlayedBack : .dataRendered) {
            [weak self] _ in
            // Never stop the player or perform file IO in Apple's completion callback.
            self?.queue.async { [weak self] in self?.advance(token: token, last: last) }
        }
    }

    private func advance(token: Int, last: Bool) {
        guard token == epoch, stream != nil else { return }
        if last {
            stop()
            state.position = state.duration
            state.message = "Finished"
            emit(.state(state))
        } else {
            #if os(macOS)
            let generation = lifetime.generation
            #endif
            do { try enqueue() } catch {
                #if os(macOS)
                // A queued pause, route change or seek will retire this stream.
                if generation != lifetime.generation || lifetime.isCancelled { return }
                #endif
                failure(error)
            }
        }
    }

    private func updateTime() {
        guard let stream, let track, let rendered = stream.node.lastRenderTime,
              let played = stream.node.playerTime(forNodeTime: rendered), played.sampleRate > 0 else { return }
        let seconds = Double(stream.firstFrame) / track.rate + max(0.0, Double(played.sampleTime)) / played.sampleRate
        state.position = max(0, min(track.duration, seconds))
    }

    private func stop(releaseSession: Bool = true) {
        updateTime()
        epoch &+= 1
        timer?.cancel()
        timer = nil
        stream?.node.stop()
        stream?.engine.stop()
        stream = nil
        state.isPlaying = false
        smoother.reset()
        emit(.meter(bands: [0, 0, 0, 0], rms: 0, peak: 0))
        #if os(iOS)
        if releaseSession && activated {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            activated = false
        }
        #endif
    }

    private func failure(_ error: Error) {
        stop()
        state.isLoading = false
        emit(.state(state))
        emit(.error(error.localizedDescription))
    }
}
#if (DEBUG || LIBRARY_TEST) && os(macOS)
extension FileTransport {
    /// Read the actual post-DSP buffers without attaching a player or starting an engine.
    static func offlineSamples(_ url: URL, tone: PhoneTone, gain: Double, startSeconds: Double = 0) throws -> [Float] {
        let track = try Track(url)
        let first = max(0, min(track.length - 1, AVAudioFramePosition(startSeconds * track.rate)))
        let stream = try Stream(track: track, firstFrame: first, tone: tone, gainDB: gain, offline: true)
        var samples = [Float]()
        repeat {
            let buffer = try stream.next(track)
            let channels = buffer.floatChannelData!
            for i in 0..<Int(buffer.frameLength) {
                samples.append(channels[0][i])
                samples.append(channels[1][i])
            }
        } while !stream.drained
        return samples
    }

    /// Render a live mid-stream parameter transition (e.g. On -> Off) through the exact
    /// production `Stream` DSP + pre-DSP gain path without opening an audio device.
    static func offlineTransitionSamples(_ url: URL, initialTone: PhoneTone, initialGain: Double,
                                         nextTone: PhoneTone, nextGain: Double,
                                         switchAfterBlocks: Int) throws -> [Float] {
        let track = try Track(url)
        let stream = try Stream(track: track, firstFrame: 0, tone: initialTone, gainDB: initialGain, offline: true)
        var samples = [Float]()
        var blockIndex = 0
        repeat {
            if blockIndex == switchAfterBlocks {
                nextTone.apply(to: stream.dsp)
                stream.gain.target = LibraryGain.amplitude(nextGain)
                if nextTone.needsEOFDrain { stream.wetEffectsActive = true }
            }
            let buffer = try stream.next(track)
            let channels = buffer.floatChannelData!
            for i in 0..<Int(buffer.frameLength) {
                samples.append(channels[0][i])
                samples.append(channels[1][i])
            }
            blockIndex += 1
        } while !stream.drained
        return samples
    }
}
#endif

// MARK: - Two-Tier Persistent EQ (Headphone Default + Per-Song-Per-Headset Override)

enum EQScope: String, CaseIterable, Sendable {
    case headphoneDefault
    case songOverride
}

enum ActiveEQTier: String, Equatable, Sendable {
    case songOverride
    case headphoneDefault
    case factoryBaseline

    func label(for headphone: Reference) -> String {
        switch self {
        case .songOverride: return "Custom for this song"
        case .headphoneDefault: return "Using \(headphone.name) default"
        case .factoryBaseline: return headphone.caption
        }
    }
}

extension Reference {
    /// Canonical headphone ID used by `/v1/headphone-profiles/<id>` on AEQ Library Server.
    var headphoneProfileID: String {
        switch self {
        case .flat: return "flat"
        case .clarity: return "aventho"
        case .deep: return "aventho-deep"
        case .airpods: return "airpods"
        case .sony: return "sony"
        }
    }

    init?(headphoneProfileID raw: String) {
        switch raw {
        case "flat": self = .flat
        case "aventho", "clarity": self = .clarity
        case "aventho-deep", "deep": self = .deep
        case "airpods": self = .airpods
        case "sony": self = .sony
        default: return nil
        }
    }
}

struct HeadphoneDefaultProfile: Codable, Equatable, Sendable {
    let headphone: String
    var bass: Double
    var presence: Double
    var air: Double
    var width: Double
    var crossfeed: Double
    var space: Double
    var boost: Double
    var gain: Double
    var revision: Int
    var updatedAt: String

    var reference: Reference? { Reference(headphoneProfileID: headphone) }
    var values: LibraryValues {
        LibraryValues(bass: bass, presence: presence, air: air, width: width,
                      crossfeed: crossfeed, space: space, boost: boost, gain: gain)
    }
    var valid: Bool {
        guard let ref = reference else { return false }
        return values.tone(ref).valid && (-24.0...0.0).contains(gain) && revision >= 0
    }

    init(headphone: Reference, values: LibraryValues, revision: Int = 1, updatedAt: String = "") {
        self.headphone = headphone.headphoneProfileID
        self.bass = values.bass
        self.presence = values.presence
        self.air = values.air
        self.width = values.width
        self.crossfeed = values.crossfeed
        self.space = values.space
        self.boost = values.boost
        self.gain = values.gain
        self.revision = revision
        self.updatedAt = updatedAt
    }
}

struct ResolvedEQ: Equatable, Sendable {
    let values: LibraryValues
    let effectiveGain: Double
    let tier: ActiveEQTier
    let hasSongOverride: Bool
    let hasHeadphoneDefault: Bool
}

enum TwoTierEQ {
    static func effectiveGain(trackBaselineGain: Double, headphoneGain: Double) -> Double {
        max(-24.0, min(0.0, trackBaselineGain + headphoneGain))
    }

    /// Resolve active EQ in strict priority order:
    /// 1) Saved per-song-per-headset override
    /// 2) Saved headphone default (general, applies across all songs on that headset)
    /// 3) Factory baseline for this headphone (preserving track -16 LUFS analysis gain when present)
    static func resolve(
        headphone: Reference,
        record: LibraryRecord?,
        headphoneDefault: HeadphoneDefaultProfile?,
        songOverrideCleared: Bool = false,
        hasLocalOfflineSongOverride: Bool = false
    ) -> ResolvedEQ {
        let setting = record?.presets[headphone.rawValue]
        let serverOverrideActive = setting?.isOverrideActive(
            headphone: headphone,
            recordOverrides: record?.overrides
        ) ?? false
        let hasSongOverride = setting != nil && (
            hasLocalOfflineSongOverride ||
            (serverOverrideActive && !songOverrideCleared)
        )
        if hasSongOverride, let setting {
            return ResolvedEQ(
                values: setting.values,
                effectiveGain: setting.values.gain,
                tier: .songOverride,
                hasSongOverride: true,
                hasHeadphoneDefault: headphoneDefault?.valid == true
            )
        }
        if let hp = headphoneDefault, hp.valid {
            let trackGain = setting?.baseline.gain ?? 0
            let effGain = setting != nil
                ? effectiveGain(trackBaselineGain: trackGain, headphoneGain: hp.gain)
                : hp.gain
            return ResolvedEQ(
                values: hp.values,
                effectiveGain: effGain,
                tier: .headphoneDefault,
                hasSongOverride: false,
                hasHeadphoneDefault: true
            )
        }
        let trackGain = setting?.baseline.gain ?? 0
        // In the factory tier (no song override, no headphone default), headphone-scope values keep
        // relative gain offset 0 dB while effectiveGain preserves the track's -16 LUFS analysis baseline.
        return ResolvedEQ(
            values: LibraryValues(),
            effectiveGain: trackGain,
            tier: .factoryBaseline,
            hasSongOverride: false,
            hasHeadphoneDefault: false
        )
    }
}

private final class HeadphoneProfileNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Bearer-authenticated REST client for /v1/headphone-profiles on AEQ Library Server.
struct HeadphoneProfileClient: Sendable {
    enum Failure: Error {
        case configuration
        case unauthorized
        case unsupported
        case conflict(HeadphoneDefaultProfile?)
        case songOverrideConflict(LibraryRecord?)
        case transient
        case unavailable
        case invalid
    }

    private struct ListEnvelope: Decodable {
        let profiles: [String: HeadphoneDefaultProfile]
    }

    private struct ConflictEnvelope: Decodable {
        let error: String?
        let current: HeadphoneDefaultProfile?
    }

    private struct SongOverrideConflictEnvelope: Decodable {
        let error: String?
        let current: LibraryRecord?
    }

    private struct PutBody: Encodable {
        let bass: Double
        let presence: Double
        let air: Double
        let width: Double
        let crossfeed: Double
        let space: Double
        let boost: Double
        let gain: Double
        let expectedRevision: Int?
    }

    private static let defaultSession = URLSession(configuration: .ephemeral, delegate: HeadphoneProfileNoRedirect(), delegateQueue: nil)
    private let origin: URL
    private let token: String
    private let session: URLSession

    init(address: String, token: String, session: URLSession? = nil) throws {
        let cleanAddress = LibraryLogin.address(address)
        let cleanToken = LibraryLogin.trim(token)
        guard let url = URL(string: cleanAddress), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)),
              LibraryClient.validToken(cleanToken)
        else { throw Failure.configuration }
        self.origin = url
        self.token = cleanToken
        self.session = session ?? Self.defaultSession
    }

    static func resolve(from client: LibraryClient, session: URLSession? = nil) -> HeadphoneProfileClient? {
        let mirror = Mirror(reflecting: client)
        var foundOrigin: URL?
        var foundToken: String?
        for child in mirror.children {
            if child.label == "origin", let url = child.value as? URL { foundOrigin = url }
            if child.label == "token", let tok = child.value as? String { foundToken = tok }
        }
        guard let foundOrigin, let foundToken else { return nil }
        return try? HeadphoneProfileClient(address: foundOrigin.absoluteString, token: foundToken, session: session)
    }

    private func makeRequest(path: [String], method: String = "GET", body: Data? = nil, timeout: TimeInterval = 12) -> URLRequest {
        var url = origin
        for component in path { url = url.appendingPathComponent(component) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func validate(_ response: URLResponse, data: Data, allowed: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        if allowed.contains(http.statusCode) { return }
        switch http.statusCode {
        case 401: throw Failure.unauthorized
        case 404, 405: throw Failure.unsupported
        case 409:
            let conflict = try? JSONDecoder().decode(ConflictEnvelope.self, from: data)
            let current = conflict?.current?.valid == true ? conflict?.current : nil
            throw Failure.conflict(current)
        case 408, 429, 500...599: throw Failure.transient
        default: throw Failure.unavailable
        }
    }

    func list() async throws -> [Reference: HeadphoneDefaultProfile] {
        let req = makeRequest(path: ["v1", "headphone-profiles"], method: "GET")
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        let envelope = try JSONDecoder().decode(ListEnvelope.self, from: data)
        var result: [Reference: HeadphoneDefaultProfile] = [:]
        for (key, profile) in envelope.profiles {
            if let ref = Reference(headphoneProfileID: key),
               profile.reference == ref, profile.valid {
                result[ref] = profile
            }
        }
        return result
    }

    func put(_ headphone: Reference, values: LibraryValues, expectedRevision: Int? = nil) async throws -> HeadphoneDefaultProfile {
        guard values.tone(headphone).valid && (-24.0...0.0).contains(values.gain) else { throw Failure.invalid }
        let payload = PutBody(
            bass: values.bass, presence: values.presence, air: values.air,
            width: values.width, crossfeed: values.crossfeed, space: values.space,
            boost: values.boost, gain: values.gain, expectedRevision: expectedRevision
        )
        let body = try JSONEncoder().encode(payload)
        let req = makeRequest(path: ["v1", "headphone-profiles", headphone.headphoneProfileID], method: "PUT", body: body)
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200, 201])
        let updated = try JSONDecoder().decode(HeadphoneDefaultProfile.self, from: data)
        guard updated.reference == headphone, updated.valid else { throw Failure.invalid }
        return updated
    }

    func delete(_ headphone: Reference) async throws {
        let req = makeRequest(path: ["v1", "headphone-profiles", headphone.headphoneProfileID], method: "DELETE")
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200, 204])
    }

    private func validateRecord(_ record: LibraryRecord, expectedSongID: String) -> Bool {
        guard record.id == expectedSongID else { return false }
        for ref in Reference.allCases {
            guard let setting = record.presets[ref.rawValue], setting.revision >= 0,
                  [setting.baseline, setting.values].allSatisfy({
                      $0.tone(ref).valid && (-24...0).contains($0.gain)
                  }) else { return false }
        }
        return true
    }

    /// Fetch the full track record from `GET /tracks/{songID}` (used as conflict/204 fallback).
    func fetchTrackRecord(songID: String) async throws -> LibraryRecord {
        guard songID.utf8.count == 64, songID.allSatisfy(\.isHexDigit) else { throw Failure.invalid }
        let req = makeRequest(path: ["tracks", songID], method: "GET")
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        let record = try JSONDecoder().decode(LibraryRecord.self, from: data)
        guard validateRecord(record, expectedSongID: songID) else { throw Failure.invalid }
        return record
    }

    /// Version-checked server-side clear of a per-song-per-headset override.
    /// Sends `?expectedRevision=<n>` on `DELETE /tracks/{id}/presets/{headphone}`.
    /// - Throws `Failure.unsupported` on legacy servers returning `404` or `405`.
    /// - Throws `Failure.songOverrideConflict(current)` on `409 Conflict` with the server's newer revision.
    func clearSongOverride(songID: String, headphone: Reference, expectedRevision: Int) async throws -> LibraryRecord {
        guard songID.utf8.count == 64, songID.allSatisfy(\.isHexDigit), expectedRevision >= 0 else { throw Failure.invalid }
        var req = makeRequest(path: ["tracks", songID, "presets", headphone.rawValue], method: "DELETE")
        if let url = req.url,
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = [URLQueryItem(name: "expectedRevision", value: String(expectedRevision))]
            if let withQuery = components.url { req.url = withQuery }
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        switch http.statusCode {
        case 200:
            let record = try JSONDecoder().decode(LibraryRecord.self, from: data)
            guard validateRecord(record, expectedSongID: songID) else { throw Failure.invalid }
            return record
        case 204:
            return try await fetchTrackRecord(songID: songID)
        case 401:
            throw Failure.unauthorized
        case 404, 405:
            throw Failure.unsupported
        case 409:
            let conflict = try? JSONDecoder().decode(SongOverrideConflictEnvelope.self, from: data)
            let validCurrent = conflict?.current.flatMap { validateRecord($0, expectedSongID: songID) ? $0 : nil }
            throw Failure.songOverrideConflict(validCurrent)
        case 408, 429, 500...599:
            throw Failure.transient
        default:
            throw Failure.unavailable
        }
    }
}

/// Offline-first UserDefaults persistence for headphone defaults, cleared song overrides,
/// pending sync/delete state, last selected headphone preset, and enhancement On/Off state.
struct HeadphoneProfileCache {
    static let defaultsEntry = "AEQ.headphoneDefaults.v1"
    static let unsyncedEntry = "AEQ.unsyncedHeadphoneDefaults.v1"
    static let pendingDeletesEntry = "AEQ.pendingDeleteHeadphoneDefaults.v1"
    static let clearedEntry = "AEQ.clearedSongOverrides.v1"
    static let lastHeadphoneEntry = "AEQ.lastHeadphone.v1"
    static let enhancementOnEntry = "AEQ.enhancementOn.v1"

    let defaults: UserDefaults?

    init(_ defaults: UserDefaults?) {
        self.defaults = defaults
    }

    func loadDefaults() -> [Reference: HeadphoneDefaultProfile] {
        guard let data = defaults?.data(forKey: Self.defaultsEntry),
              let raw = try? JSONDecoder().decode([String: HeadphoneDefaultProfile].self, from: data) else {
            return [:]
        }
        var result: [Reference: HeadphoneDefaultProfile] = [:]
        for (key, profile) in raw {
            if let ref = Reference(headphoneProfileID: key), profile.reference == ref, profile.valid {
                result[ref] = profile
            }
        }
        return result
    }

    func saveDefaults(_ map: [Reference: HeadphoneDefaultProfile]) {
        guard let defaults else { return }
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.headphoneProfileID, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Self.defaultsEntry)
        }
    }

    private func loadRefSet(forKey key: String) -> Set<Reference> {
        guard let raw = defaults?.stringArray(forKey: key) else { return [] }
        return Set(raw.compactMap { Reference(headphoneProfileID: $0) })
    }

    private func saveRefSet(_ set: Set<Reference>, forKey key: String) {
        guard let defaults else { return }
        defaults.set(set.map(\.headphoneProfileID).sorted(), forKey: key)
    }

    func loadUnsynced() -> Set<Reference> { loadRefSet(forKey: Self.unsyncedEntry) }
    func markUnsynced(_ ref: Reference) {
        var set = loadUnsynced()
        set.insert(ref)
        saveRefSet(set, forKey: Self.unsyncedEntry)
        unmarkPendingDelete(ref)
    }
    func clearUnsynced(_ ref: Reference) {
        var set = loadUnsynced()
        if set.remove(ref) != nil { saveRefSet(set, forKey: Self.unsyncedEntry) }
    }

    func loadPendingDeletes() -> Set<Reference> { loadRefSet(forKey: Self.pendingDeletesEntry) }
    func markPendingDelete(_ ref: Reference) {
        var set = loadPendingDeletes()
        set.insert(ref)
        saveRefSet(set, forKey: Self.pendingDeletesEntry)
        clearUnsynced(ref)
    }
    func unmarkPendingDelete(_ ref: Reference) {
        var set = loadPendingDeletes()
        if set.remove(ref) != nil { saveRefSet(set, forKey: Self.pendingDeletesEntry) }
    }

    /// Merge server-fetched defaults while preserving locally saved unsynced edits and pending resets.
    func mergeFetched(_ fetched: [Reference: HeadphoneDefaultProfile],
                      existing: [Reference: HeadphoneDefaultProfile]) -> [Reference: HeadphoneDefaultProfile] {
        var merged = fetched
        for ref in loadPendingDeletes() {
            merged.removeValue(forKey: ref)
        }
        for ref in loadUnsynced() {
            if let local = existing[ref], local.valid {
                merged[ref] = local
            }
        }
        return merged
    }

    /// Clear account-scoped synced data on disconnect or Forget login (keeps device-local last headphone & On/Off).
    func clearAccountData() {
        defaults?.removeObject(forKey: Self.defaultsEntry)
        defaults?.removeObject(forKey: Self.unsyncedEntry)
        defaults?.removeObject(forKey: Self.pendingDeletesEntry)
        defaults?.removeObject(forKey: Self.clearedEntry)
    }

    private func clearedMap() -> [String: Int] {
        guard let data = defaults?.data(forKey: Self.clearedEntry),
              let raw = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return [:]
        }
        return raw
    }

    private func saveClearedMap(_ map: [String: Int]) {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.clearedEntry)
        }
    }

    private func songKey(_ songID: String, _ headphone: Reference) -> String {
        songID + "::" + headphone.rawValue
    }

    func isSongOverrideCleared(songID: String, headphone: Reference, revision: Int) -> Bool {
        guard revision > 0 else { return false }
        return clearedMap()[songKey(songID, headphone)] == revision
    }

    func markSongOverrideCleared(songID: String, headphone: Reference, revision: Int) {
        var map = clearedMap()
        map[songKey(songID, headphone)] = revision
        saveClearedMap(map)
    }

    func unmarkSongOverrideCleared(songID: String, headphone: Reference) {
        var map = clearedMap()
        if map.removeValue(forKey: songKey(songID, headphone)) != nil {
            saveClearedMap(map)
        }
    }

    func loadLastHeadphone() -> Reference? {
        guard let raw = defaults?.string(forKey: Self.lastHeadphoneEntry) else { return nil }
        return Reference(rawValue: raw)
    }

    func saveLastHeadphone(_ headphone: Reference) {
        defaults?.set(headphone.rawValue, forKey: Self.lastHeadphoneEntry)
    }

    func loadEnhancementOn() -> Bool? {
        guard let defaults, defaults.object(forKey: Self.enhancementOnEntry) != nil else { return nil }
        return defaults.bool(forKey: Self.enhancementOnEntry)
    }

    func saveEnhancementOn(_ enabled: Bool) {
        defaults?.set(enabled, forKey: Self.enhancementOnEntry)
    }
}
