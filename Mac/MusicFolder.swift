import AVFoundation
import Foundation

/// Separate file decoder and C11 engine. Never starts an audio output or the capture tap.
actor MusicFolder {
    struct Block: Sendable {
        let audio: StreamAudio
        let rate: Int
        let last: Bool
        let duration: Double
    }

    private let root: URL
    private var files: [UUID: URL] = [:]
    private var reader: Reader?

    init(_ url: URL) {
        root = url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func allowed(_ url: URL) -> Bool {
        guard url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true
    }

    func scan() throws -> [LibrarySong] {
        let formats: Set<String> = ["aac", "aiff", "aif", "caf", "flac", "m4a", "mp3", "wav"]
        guard let items = FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw Failure.unavailable }
        var result: [LibrarySong] = []
        for case let file as URL in items {
            try Task.checkCancellation()
            guard formats.contains(file.pathExtension.lowercased()), allowed(file) else { continue }
            let parent = file.deletingLastPathComponent()
            let song = LibrarySong(id: UUID(), title: file.deletingPathExtension().lastPathComponent,
                                   album: parent.path == root.path ? "" : parent.lastPathComponent)
            files[song.id] = file
            result.append(song)
            if result.count == 5000 { break }
        }
        return result.sorted {
            ($0.album + "/" + $0.title).localizedStandardCompare($1.album + "/" + $1.title) == .orderedAscending
        }
    }

    enum Failure: Error { case unavailable, unsupported }
    func metadata(_ id: UUID) throws -> SongMetadata {
        guard let url = files[id], allowed(url) else { throw Failure.unavailable }
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard (8000...192000).contains(rate), (1...2).contains(file.processingFormat.channelCount),
              file.length > 0 else { throw Failure.unsupported }
        return SongMetadata(rate: rate, frames: file.length)
    }

    func read(_ id: UUID, after: Int, tone: Tone, bypass: Bool) throws -> Block {
        guard let url = files[id], (0...3_456_000).contains(after) else { throw Failure.unavailable }
        if reader?.id != id || reader?.next != after {
            guard allowed(url) else { throw Failure.unavailable }
            reader = try Reader(id, url, after)
        }
        guard let reader else { throw Failure.unavailable }
        return try reader.read(tone, bypass)
    }

    private final class Reader {
        let id: UUID
        let file: AVAudioFile
        let dsp: OpaquePointer
        let frames: UInt32
        var next: Int
        private var current: Tone?
        private var dry = false

        init(_ id: UUID, _ url: URL, _ after: Int) throws {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let rate = file.processingFormat.sampleRate
            guard (8000...192000).contains(rate), (1...2).contains(file.processingFormat.channelCount)
            else { throw Failure.unsupported }
            frames = UInt32(ceil(rate / 4))
            let position = Int64(after) * Int64(frames)
            guard position < file.length else { throw Failure.unavailable }
            if position > 0 { file.framePosition = position }
            guard let dsp = pa_create(rate) else { throw Failure.unsupported }
            self.dsp = dsp
            self.file = file
            self.id = id
            next = after
        }
        deinit { pa_destroy(dsp) }

        func read(_ tone: Tone, _ bypass: Bool) throws -> Block {
            guard Int64(next) * Int64(frames) < file.length else { throw Failure.unavailable }
            let format = file.processingFormat
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channels = buffer.floatChannelData else { throw Failure.unsupported }
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0 else { throw Failure.unavailable }
            let right = format.channelCount == 2 ? 1 : 0
            var floats = [Float](repeating: 0, count: Int(frames) * 2)
            for i in 0..<Int(buffer.frameLength) {
                floats[2*i] = channels[0][i]
                floats[2*i+1] = channels[right][i]
            }
            if tone != current || bypass != dry {
                tone.apply(dsp, bypass: bypass)
                current = tone
                dry = bypass
            }
            pa_process(dsp, &floats, frames)
            next += 1
            let rate = Int(format.sampleRate)
            return Block(audio: StreamAudio(samples: floats, rate: rate), rate: rate,
                         last: file.framePosition >= file.length || buffer.frameLength < frames,
                         duration: Double(file.length) / format.sampleRate)
        }
    }
}
