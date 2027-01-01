import Foundation

struct ControlError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct TonePatch: Decodable {
    let preset: Reference?
    let bass, presence, air, width, crossfeed, space, boost: Double?

    func applying(to base: Tone) throws -> Tone {
        guard preset != nil || bass != nil || presence != nil || air != nil || width != nil || crossfeed != nil || space != nil || boost != nil
        else { throw ControlError("Supply at least one tuning value.") }
        var changed = base
        if let preset { changed.preset = preset }
        if let bass { changed.bass = bass }
        if let presence { changed.presence = presence }
        if let air { changed.air = air }
        if let width { changed.width = width }
        if let crossfeed { changed.crossfeed = crossfeed }
        if let space { changed.space = space }
        if let boost { changed.boost = boost }
        guard changed.valid else { throw ControlError("Value outside the tuning range.") }
        return changed
    }
}

struct LocalCommand: Decodable {
    let op: String
    let revision: String?
    let expires: Double
    let patch: TonePatch?
    let original: Bool?
    var enabled: Bool? = nil
    var mute: Bool?
    var tunnelUrl: String?
    var action: String?
    var shuffle: Bool?
    var `repeat`: RepeatMode?
    var trackId: String?
    var paths: [String]?
}

enum ImportOutcome: String, Encodable {
    case pending, succeeded, failed, unverified
}

struct LocalState: Encodable {
    let revision: String
    let output: String
    let active: Bool
    let bypass: Bool
    let sampleRate: Double
    let current: Tone
    let saved: Tone?
    var source: String? = nil
    var settingsSource: String? = nil
    var routeLevelCapped: Bool? = nil
    var profiles: [String: Tone]? = nil
    var starting = false
    var streaming = false
    var muted = false
    var lan = false
    var enhanced: Bool?
    var capturePending: Bool?
    var captureFailed: Bool?
    var playbackFailed: Bool?
    var playbackPending: Bool?
    var importOutcome: ImportOutcome?
    var streamFailed: Bool?
    var shuffle: Bool?
    var `repeat`: RepeatMode?
    var trackId: String?
    var queueCount: Int?
    var importing: Bool?
    var importStatus: String?
    var port: UInt16?
    var tunnelUrl: String?
    var token: String?
    var pairingLink: String?
    var libraryUrl: String?
}

struct Reply: Encodable {
    var state: LocalState? = nil
    var error: String? = nil
}

/// Session-scoped mailbox. Publish only complete, owner-only files.
final class LocalInbox {
    private let fm = FileManager.default
    private let root: URL
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        root = home
        .appendingPathComponent("Library/Application Support/AEQ/Control", isDirectory: true)
    }
    private var session: URL?
    private var marker: URL { root.appendingPathComponent("active") }

    private func publish(_ data: Data, to destination: URL) throws {
        let temp = destination.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ControlError("Cannot create control file.") }
        defer { Darwin.close(fd); unlink(temp.path) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
        guard rename(temp.path, destination.path) == 0 else { throw ControlError("Cannot publish control file.") }
    }

    func open() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: root.path)
        guard (attrs[.type] as? FileAttributeType) == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw ControlError("Control folder must be a private directory owned by you.")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let id = UUID().uuidString
        let box = root.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: box, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        session = box
        do { try publish(Data(id.utf8), to: marker) }
        catch { close(); throw error }
    }

    func close() {
        guard let box = session else { return }
        if (try? String(contentsOf: marker, encoding: .utf8)) == box.lastPathComponent {
            try? fm.removeItem(at: marker)
        }
        try? fm.removeItem(at: box)
        session = nil
    }

    private func send(_ response: Reply, to file: URL) {
        if let data = try? JSONEncoder().encode(response) { try? publish(data, to: file) }
    }

    func service(handler: (LocalCommand, @escaping (Reply) -> Void) throws -> Void) {
        guard let box = session, let files = try? fm.contentsOfDirectory(at: box,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }
        var count = 0
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil,
                let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                info.isRegularFile == true, info.isSymbolicLink == false else { continue }
            if file.pathExtension == "reply", (info.contentModificationDate?.timeIntervalSinceNow ?? 0) < -15 {
                try? fm.removeItem(at: file)
            }
            guard file.pathExtension == "request", count < 8 else { continue }
            count += 1
            defer { try? fm.removeItem(at: file) }
            let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            var meta = stat()
            guard fstat(fd, &meta) == 0, meta.st_uid == getuid(), meta.st_nlink == 1,
                  meta.st_mode & S_IFMT == S_IFREG, meta.st_mode & 0o7777 == 0o600,
                  meta.st_size > 0, meta.st_size < 65536 else { continue }
            let target = box.appendingPathComponent(id + ".reply")
            do {
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                guard let data = try handle.read(upToCount: 65536), data.count == meta.st_size else { continue }
                let command = try JSONDecoder().decode(LocalCommand.self, from: data)
                let ttl = command.expires - Date().timeIntervalSince1970
                guard ttl > 0 && ttl < 10 else { throw ControlError("Request expired.") }
                try handler(command) { [weak self] reply in
                    guard let self, self.session == box else { return }
                    self.send(reply, to: target)
                }
            } catch {
                send(Reply(error: (error as? ControlError)?.message ?? "Invalid or unavailable command."), to: target)
            }
        }
    }
}
