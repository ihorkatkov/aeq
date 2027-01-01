import AVFoundation
import os

// Cancellation is signalled by the control writer, independently of the feeder.
// The lock is used only around a pending network wait, never by Core Audio.
final class RangeLifetime: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (closed: false, generation: 0))
    var isCancelled: Bool { state.withLock { $0.closed } }
    var generation: Int { state.withLock { $0.generation } }
    func interrupt() { state.withLock { $0.generation &+= 1 } }
    func cancel() { state.withLock { $0.closed = true } }
}

// AudioFile callbacks run synchronously on the transport feeder, never on a render thread.
// Bound the cache to two windows so metadata probes at EOF don't evict the intro.
final class RangeDecoder: PCMSource {
    private let lifetime: RangeLifetime
    private let client: LibraryClient
    private let song: OwnedSong
    private var windows: [(Int64, Data)] = []
    // Fetch the following window while the decoder consumes this one.
    private var ahead: (offset: Int64, reply: Reply)?
    private var size: Int64 = 0
    private var file: AudioFileID?
    private var decoder: ExtAudioFileRef?
    private var format: AVAudioFormat!
    private(set) var length: Int64 = 0
    private(set) var framePosition: Int64 = 0
    var processingFormat: AVAudioFormat { format }

    private func window(_ offset: Int64) throws -> (Int64, Data) {
        guard !lifetime.isCancelled else { throw CancellationError() }
        if let hit = windows.first(where: { offset >= $0.0 && offset - $0.0 < $0.1.count }) { return hit }
        let block = offset / 524288 * 524288
        let result: Reply
        if let next = ahead, next.offset == block {
            result = next.reply
        } else {
            ahead?.reply.task?.cancel()
            result = fetch(block)
        }
        ahead = nil
        let generation = lifetime.generation
        let deadline = DispatchTime.now() + 16
        while result.done.wait(timeout: .now() + .milliseconds(20)) == .timedOut {
            if lifetime.isCancelled || lifetime.generation != generation || DispatchTime.now() >= deadline {
                result.task?.cancel()
                throw LibraryClient.Failure.unavailable
            }
        }
        guard !lifetime.isCancelled,
              let data = result.data, size == 0 || size == result.total else { throw LibraryClient.Failure.invalid }
        size = result.total
        windows = [(block, data)] + windows.prefix(1)
        let next = block + Int64(data.count)
        if next < size, !windows.contains(where: { $0.0 == next }) {
            ahead = (next, fetch(next))
        }
        return (block, data)
    }

    private func fetch(_ offset: Int64) -> Reply {
        let reply = Reply()
        reply.task = client.readRange(song, start: offset) { [weak reply] data, total in
            guard let reply else { return }
            reply.data = data
            reply.total = total
            reply.done.signal()
        }
        return reply
    }

    private final class Reply: @unchecked Sendable {
        let done = DispatchSemaphore(value: 0)
        var task: URLSessionTask?
        var data: Data?
        var total: Int64 = 0
    }

    private static func fileTypeHint(for ext: String) -> AudioFileTypeID {
        switch ext.lowercased() {
        case "flac": return kAudioFileFLACType
        case "mp3": return kAudioFileMP3Type
        case "wav": return kAudioFileWAVEType
        case "m4a", "alac": return kAudioFileM4AType
        default: return 0
        }
    }

    private func wrapDecoder(_ file: AudioFileID) throws -> (ExtAudioFileRef, AVAudioFormat, Int64) {
        var wrapped: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file, false, &wrapped) == noErr, let wrapped else {
            throw LibraryClient.Failure.invalid
        }
        var asbd = AudioStreamBasicDescription()
        var bytes = UInt32(MemoryLayout.size(ofValue: asbd))
        guard ExtAudioFileGetProperty(wrapped, kExtAudioFileProperty_FileDataFormat, &bytes, &asbd) == noErr,
              (1...2).contains(asbd.mChannelsPerFrame), (8000...192000).contains(asbd.mSampleRate),
              let pcm = AVAudioFormat(standardFormatWithSampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame),
              ExtAudioFileSetProperty(wrapped, kExtAudioFileProperty_ClientDataFormat, bytes, pcm.streamDescription) == noErr
        else {
            ExtAudioFileDispose(wrapped)
            throw LibraryClient.Failure.invalid
        }
        bytes = 8
        var frames: Int64 = 0
        guard ExtAudioFileGetProperty(wrapped, kExtAudioFileProperty_FileLengthFrames, &bytes, &frames) == noErr,
              frames > 0, frames < Int64.max / 2 else {
            ExtAudioFileDispose(wrapped)
            throw LibraryClient.Failure.invalid
        }
        return (wrapped, pcm, frames)
    }

    init(_ client: LibraryClient, _ song: OwnedSong, lifetime: RangeLifetime) throws {
        self.lifetime = lifetime
        self.client = client
        self.song = song
        _ = try window(0)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let hint = Self.fileTypeHint(for: song.ext)
        func openFile(hint: AudioFileTypeID) -> OSStatus {
            AudioFileOpenWithCallbacks(context, { ptr, pos, count, buffer, actual in
                let source = Unmanaged<RangeDecoder>.fromOpaque(ptr).takeUnretainedValue()
                actual.pointee = 0
                guard pos >= 0 else { return -50 }
                var cursor = pos
                do {
                    while cursor < source.size && actual.pointee < count {
                        let (base, data) = try source.window(cursor)
                        let start = Int(cursor - base)
                        let n = min(Int(count - actual.pointee), data.count - start)
                        guard n > 0 else { return -36 }
                        data.copyBytes(to: buffer.advanced(by: Int(actual.pointee)).assumingMemoryBound(to: UInt8.self),
                                       from: start..<(start+n))
                        actual.pointee += UInt32(n)
                        cursor += Int64(n)
                    }
                    return noErr
                } catch { return -36 }
            }, nil, { Unmanaged<RangeDecoder>.fromOpaque($0).takeUnretainedValue().size }, nil, hint, &file)
        }
        var status = openFile(hint: hint)
        if status != noErr && hint != 0 {
            status = openFile(hint: 0)
        }
        guard status == noErr, let file else { throw LibraryClient.Failure.invalid }
        let (wrapped, pcm, frames) = try wrapDecoder(file)
        decoder = wrapped
        format = pcm
        length = frames
    }

    func seekFrame(_ frame: Int64) throws {
        let clamped = max(0, min(frame, length))
        guard let current = decoder else { throw LibraryClient.Failure.invalid }
        if ExtAudioFileSeek(current, clamped) == noErr {
            framePosition = clamped
            return
        }
        // Recover cleanly if a prior interrupted read left CoreAudio's codec state dirty.
        guard !lifetime.isCancelled, let file else { throw LibraryClient.Failure.invalid }
        ExtAudioFileDispose(current)
        decoder = nil
        let (fresh, pcm, _) = try wrapDecoder(file)
        decoder = fresh
        format = pcm
        guard ExtAudioFileSeek(fresh, clamped) == noErr else { throw LibraryClient.Failure.invalid }
        framePosition = clamped
    }

    func read(into buffer: AVAudioPCMBuffer, frameCount: UInt32) throws {
        var count = frameCount
        buffer.frameLength = count
        guard let decoder, ExtAudioFileRead(decoder, &count, buffer.mutableAudioBufferList) == noErr else {
            throw LibraryClient.Failure.unavailable
        }
        buffer.frameLength = count
        framePosition += Int64(count)
    }

    deinit {
        ahead?.reply.task?.cancel()
        if let decoder { ExtAudioFileDispose(decoder) }
        if let file { AudioFileClose(file) }
    }
}
