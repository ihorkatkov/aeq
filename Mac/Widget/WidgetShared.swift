import AppKit
import CoreFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AEQWidgetConstants {
    static let kind = "AEQNowPlayingWidget"
    static let hostBundleIdentifier = "local.aeq.audio"
    static let darwinCommandNotification = "local.aeq.audio.widget.command"
    static let openAppURL = URL(string: "aeq://open")!
    static let maxHeroArtworkPixels = 240
    static let maxRowArtworkPixels = 96
    static let maxSnapshotBytes = 131_072
    static let maxCommandBytes = 8_192

    static var appGroupIdentifier: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "AEQAppGroup") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.contains("$(") {
                return trimmed
            }
        }
        return "local.aeq.audio.shared"
    }
}

struct WidgetAuraRGB: Codable, Equatable, Sendable {
    let upperR: Double
    let upperG: Double
    let upperB: Double
    let lowerR: Double
    let lowerG: Double
    let lowerB: Double

    static let neutral = WidgetAuraRGB(
        upperR: 0.36, upperG: 0.48, upperB: 0.76,
        lowerR: 0.914, lowerG: 0.812, lowerB: 0.651
    )
}

struct WidgetUpNextItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var artist: String
    var durationText: String
    var artworkFile: String?
    var isCurrent: Bool
    var isPlaying: Bool
    var isPlaylist: Bool
}

struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var updatedAt: Double
    var appRunning: Bool
    var title: String
    var artist: String
    var trackId: String?
    var isPlaying: Bool
    var isProcessing: Bool
    var inLibrary: Bool
    var canTogglePlay: Bool
    var canSkipBack: Bool
    var canSkipForward: Bool
    var presetRaw: String
    var presetName: String
    var enhanced: Bool
    var hasArtwork: Bool
    var artworkKey: String?
    var aura: WidgetAuraRGB
    var sectionTitle: String
    var totalItemCount: Int
    var upNext: [WidgetUpNextItem]
    var level: Double

    /// Semantic equality ignoring timestamps and live meter jitter so we never spam chronod.
    func semanticallyEquals(_ other: WidgetSnapshot) -> Bool {
        var lhs = self
        var rhs = other
        lhs.updatedAt = 0
        rhs.updatedAt = 0
        lhs.level = 0
        rhs.level = 0
        return lhs == rhs
    }

    /// Returns a copy normalized for when the host app process is no longer running (e.g. crash/force-quit).
    func normalizedForOfflineHost() -> WidgetSnapshot {
        guard appRunning || isPlaying || isProcessing || enhanced || upNext.contains(where: \.isPlaying) else { return self }
        var copy = self
        copy.appRunning = false
        copy.isPlaying = false
        copy.isProcessing = false
        copy.enhanced = false
        copy.level = 0
        copy.upNext = upNext.map { item in
            var row = item
            row.isPlaying = false
            return row
        }
        return copy
    }

    static let placeholder = WidgetSnapshot(
        version: 1,
        updatedAt: 0,
        appRunning: true,
        title: "Midnight Horizon",
        artist: "AEQ Studio",
        trackId: "placeholder-0",
        isPlaying: true,
        isProcessing: true,
        inLibrary: true,
        canTogglePlay: true,
        canSkipBack: true,
        canSkipForward: true,
        presetRaw: "sony",
        presetName: "Sony WH",
        enhanced: true,
        hasArtwork: false,
        artworkKey: nil,
        aura: .neutral,
        sectionTitle: "Queue",
        totalItemCount: 6,
        upNext: [
            WidgetUpNextItem(id: "placeholder-0", title: "Midnight Horizon", artist: "AEQ Studio", durationText: "3:42", artworkFile: nil, isCurrent: true, isPlaying: true, isPlaylist: false),
            WidgetUpNextItem(id: "placeholder-1", title: "Analog Tape", artist: "Julian Vance", durationText: "4:18", artworkFile: nil, isCurrent: false, isPlaying: false, isPlaylist: false),
            WidgetUpNextItem(id: "placeholder-2", title: "Glass Harmonics", artist: "Elena Rostova", durationText: "3:55", artworkFile: nil, isCurrent: false, isPlaying: false, isPlaylist: false),
            WidgetUpNextItem(id: "placeholder-3", title: "Velvet Nocturne", artist: "Klara & Co.", durationText: "5:04", artworkFile: nil, isCurrent: false, isPlaying: false, isPlaylist: false)
        ],
        level: 0.35
    )

    static let disconnected = WidgetSnapshot(
        version: 1,
        updatedAt: 0,
        appRunning: false,
        title: "AEQ Audio",
        artist: "Ready to play",
        trackId: nil,
        isPlaying: false,
        isProcessing: false,
        inLibrary: false,
        canTogglePlay: false,
        canSkipBack: false,
        canSkipForward: false,
        presetRaw: "flat",
        presetName: "Flat",
        enhanced: false,
        hasArtwork: false,
        artworkKey: nil,
        aura: .neutral,
        sectionTitle: "Queue",
        totalItemCount: 0,
        upNext: [],
        level: 0
    )
}

enum WidgetAction: String, Codable, Sendable {
    case togglePlay
    case setPlay
    case previousTrack
    case nextTrack
    case toggleEnhance
    case setEnhance
    case cyclePreset
    case playTrack
    case playPlaylist

    var isPlaybackAction: Bool {
        switch self {
        case .togglePlay, .setPlay, .previousTrack, .nextTrack, .playTrack, .playPlaylist:
            return true
        case .toggleEnhance, .setEnhance, .cyclePreset:
            return false
        }
    }
}

struct WidgetCommand: Codable, Equatable, Sendable {
    let id: String
    let action: WidgetAction
    let targetId: String?
    let desiredState: Bool?
    let createdAt: Double

    init(
        action: WidgetAction,
        targetId: String? = nil,
        desiredState: Bool? = nil,
        id: String = UUID().uuidString,
        createdAt: Double = Date().timeIntervalSince1970
    ) {
        self.id = id
        self.action = action
        self.targetId = targetId
        self.desiredState = desiredState
        self.createdAt = createdAt
    }
}

/// Shared file store living inside the macOS App Group container (or an isolated temp folder for tests).
final class WidgetStore: @unchecked Sendable {
    static let shared: WidgetStore? = WidgetStore.makeAppGroupStore()

    let root: URL
    let notificationName: String
    private let fm = FileManager.default
    private let lockQueue = DispatchQueue(label: "local.aeq.audio.widget.hostlock")
    private var hostLockFD: Int32 = -1

    init(root: URL, notificationName: String = AEQWidgetConstants.darwinCommandNotification) {
        self.root = root
        self.notificationName = notificationName
    }

    deinit {
        releaseHostLock()
    }

    static func makeAppGroupStore(groupIdentifier: String = AEQWidgetConstants.appGroupIdentifier) -> WidgetStore? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            return nil
        }
        return WidgetStore(root: container.appendingPathComponent("Widget", isDirectory: true))
    }

    var stateURL: URL { root.appendingPathComponent("state.json", isDirectory: false) }
    var hostLockURL: URL { root.appendingPathComponent(".host.lock", isDirectory: false) }
    var artworkURL: URL { root.appendingPathComponent("artwork.jpg", isDirectory: false) }
    var artDirectoryURL: URL { root.appendingPathComponent("art", isDirectory: true) }
    var commandsDirectoryURL: URL { root.appendingPathComponent("commands", isDirectory: true) }

    /// Acquires an exclusive kernel-managed BSD flock on `.host.lock` inside the App Group container.
    /// Automatically released by the kernel if AEQ quits, crashes, or is force-killed.
    private func acquireHostLock() {
        lockQueue.sync {
            guard hostLockFD < 0 else { return }
            let fd = Darwin.open(hostLockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                hostLockFD = fd
            } else {
                Darwin.close(fd)
            }
        }
    }

    private func releaseHostLock() {
        lockQueue.sync {
            guard hostLockFD >= 0 else { return }
            _ = flock(hostLockFD, LOCK_UN)
            Darwin.close(hostLockFD)
            hostLockFD = -1
        }
    }

    /// Sandbox-safe host liveness check for WidgetKit extensions (NSRunningApplication returns [] under App Sandbox).
    /// Returns true if AEQ.app currently holds the exclusive BSD flock on `.host.lock`.
    func isHostAlive() -> Bool {
        guard (try? validatePrivateDirectory(root)) != nil else { return false }
        let fd = Darwin.open(hostLockURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              st.st_uid == getuid(),
              (st.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            // Lock acquired -> no running host process holds it.
            _ = flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    static func validArtworkFilename(_ name: String) -> Bool {
        guard name.hasSuffix(".jpg"), name.count >= 5, name.count <= 80 else { return false }
        let stem = name.dropLast(4)
        return !stem.isEmpty && stem.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")
        }
    }

    func rowArtworkURL(filename: String) -> URL? {
        guard Self.validArtworkFilename(filename) else { return nil }
        return artDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private func validatePrivateDirectory(_ url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == getuid() else {
            throw NSError(domain: "AEQWidgetStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Widget directory must be a private directory owned by the current user."])
        }
    }

    func ensureDirectories() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try validatePrivateDirectory(root)
        try fm.createDirectory(at: artDirectoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try validatePrivateDirectory(artDirectoryURL)
        try fm.createDirectory(at: commandsDirectoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try validatePrivateDirectory(commandsDirectoryURL)
    }

    private func atomicWrite(_ data: Data, to destination: URL) throws {
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = dir.appendingPathComponent("." + UUID().uuidString + ".tmp", isDirectory: false)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var renamed = false
        defer {
            Darwin.close(fd)
            if !renamed { unlink(temp.path) }
        }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
        guard rename(temp.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        renamed = true
    }

    private func safeRead(url: URL, maxBytes: Int) -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              st.st_uid == getuid(),
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= maxBytes else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: maxBytes), data.count == Int(st.st_size) else {
            return nil
        }
        return data
    }

    func writeSnapshot(_ snapshot: WidgetSnapshot) throws {
        try ensureDirectories()
        if snapshot.appRunning {
            acquireHostLock()
        } else {
            releaseHostLock()
        }
        let encoder = JSONEncoder()
        let data = try encoder.encode(snapshot)
        try atomicWrite(data, to: stateURL)
    }

    func readSnapshot() -> WidgetSnapshot? {
        guard let data = safeRead(url: stateURL, maxBytes: AEQWidgetConstants.maxSnapshotBytes),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              snapshot.version == WidgetSnapshot.currentVersion else {
            return nil
        }
        return snapshot
    }

    func writeHeroArtwork(_ jpegData: Data) throws {
        try ensureDirectories()
        try atomicWrite(jpegData, to: artworkURL)
    }

    func hasValidHeroArtwork() -> Bool {
        let fd = Darwin.open(artworkURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var st = stat()
        return fstat(fd, &st) == 0
            && st.st_uid == getuid()
            && (st.st_mode & S_IFMT) == S_IFREG
            && st.st_size > 0
            && st.st_size <= 512_000
    }

    func removeHeroArtwork() {
        guard (try? validatePrivateDirectory(root)) != nil else { return }
        try? fm.removeItem(at: artworkURL)
    }

    func loadHeroArtwork() -> NSImage? {
        guard let data = safeRead(url: artworkURL, maxBytes: 512_000) else { return nil }
        return NSImage(data: data)
    }

    func writeRowArtwork(_ jpegData: Data, filename: String) throws {
        guard let url = rowArtworkURL(filename: filename) else {
            throw NSError(domain: "AEQWidgetStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid artwork filename"])
        }
        try ensureDirectories()
        try atomicWrite(jpegData, to: url)
    }

    func loadRowArtwork(filename: String) -> NSImage? {
        guard let url = rowArtworkURL(filename: filename),
              let data = safeRead(url: url, maxBytes: 256_000) else {
            return nil
        }
        return NSImage(data: data)
    }

    func pruneRowArtwork(keeping filenames: Set<String>) {
        guard (try? validatePrivateDirectory(root)) != nil,
              (try? validatePrivateDirectory(artDirectoryURL)) != nil,
              let files = try? fm.contentsOfDirectory(
                at: artDirectoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }
        for file in files {
            guard !filenames.contains(file.lastPathComponent),
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false else {
                continue
            }
            try? fm.removeItem(at: file)
        }
    }

    func enqueueCommand(_ command: WidgetCommand) throws {
        guard UUID(uuidString: command.id) != nil else {
            throw NSError(domain: "AEQWidgetStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid command id"])
        }
        try ensureDirectories()
        let data = try JSONEncoder().encode(command)
        let target = commandsDirectoryURL.appendingPathComponent("\(command.id).json", isDirectory: false)
        try atomicWrite(data, to: target)
        postDarwinNotification()
    }

    func postDarwinNotification() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(notificationName as CFString), nil, nil, true)
    }

    func drainCommands(maxAge: TimeInterval = 30, now: TimeInterval = Date().timeIntervalSince1970) -> [WidgetCommand] {
        guard (try? validatePrivateDirectory(root)) != nil,
              (try? validatePrivateDirectory(commandsDirectoryURL)) != nil,
              let files = try? fm.contentsOfDirectory(
                at: commandsDirectoryURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var commands = [WidgetCommand]()
        var inspectedCount = 0
        for file in files where file.pathExtension == "json" && inspectedCount < 16 {
            inspectedCount += 1
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false else {
                continue
            }
            let stem = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: stem) != nil else {
                try? fm.removeItem(at: file)
                continue
            }
            let data = safeRead(url: file, maxBytes: AEQWidgetConstants.maxCommandBytes)
            try? fm.removeItem(at: file)
            guard let data,
                  let command = try? JSONDecoder().decode(WidgetCommand.self, from: data),
                  command.id == stem else {
                continue
            }
            let age = now - command.createdAt
            guard age >= -5 && age <= maxAge else { continue }
            commands.append(command)
        }
        commands.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
        return commands
    }
}

/// Safe RAII listener for Darwin cross-process / cross-sandbox notifications.
final class DarwinNotifyObserver {
    private let name: String
    private let onNotify: @Sendable () -> Void
    private var active = true

    init(name: String, onNotify: @escaping @Sendable () -> Void) {
        self.name = name
        self.onNotify = onNotify
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let instance = Unmanaged<DarwinNotifyObserver>.fromOpaque(observer).takeUnretainedValue()
                instance.fire()
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    private func fire() {
        guard active else { return }
        onNotify()
    }

    func invalidate() {
        guard active else { return }
        active = false
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(center, observer, CFNotificationName(name as CFString), nil)
    }

    deinit {
        invalidate()
    }
}

enum WidgetArtworkCodec {
    /// Downscales a CGImage to a square-bounded JPEG suitable for WidgetKit's tight memory budget.
    static func encodeJPEG(_ cgImage: CGImage, maxPixelSize: Int, quality: Double = 0.82) -> Data? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0, maxPixelSize > 0 else { return nil }
        let longest = max(srcW, srcH)
        let scale = min(1.0, Double(maxPixelSize) / Double(longest))
        let dstW = max(1, Int((Double(srcW) * scale).rounded()))
        let dstH = max(1, Int((Double(srcH) * scale).rounded()))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        guard let resized = ctx.makeImage() else { return nil }

        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, resized, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return buffer as Data
    }

    /// Extracts a two-tone upper-left / lower-right ambient aura matching AEQ's B2 Cinema Stage.
    static func extractAura(from cgImage: CGImage?) -> WidgetAuraRGB {
        guard let cg = cgImage else { return .neutral }
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .neutral
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        func sample(xRange: Range<Int>, yRange: Range<Int>, fallback: (Double, Double, Double)) -> (Double, Double, Double) {
            var bestScore = -1.0
            var bestR = 0.0, bestG = 0.0, bestB = 0.0
            for y in yRange {
                for x in xRange {
                    let idx = (y * side + x) * 4
                    let r = Double(pixels[idx]) / 255.0
                    let g = Double(pixels[idx + 1]) / 255.0
                    let b = Double(pixels[idx + 2]) / 255.0
                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let sat = maxC > 0.01 ? (maxC - minC) / maxC : 0
                    let luma = 0.299 * r + 0.587 * g + 0.114 * b
                    let score = sat * (1.0 - abs(luma - 0.52) * 1.2) + luma * 0.15
                    if score > bestScore && luma > 0.14 && luma < 0.92 {
                        bestScore = score
                        bestR = r
                        bestG = g
                        bestB = b
                    }
                }
            }
            guard bestScore >= 0 else { return fallback }
            let ns = NSColor(calibratedRed: bestR, green: bestG, blue: bestB, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            ns.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            let tuned = NSColor(
                calibratedHue: h,
                saturation: min(0.84, max(0.44, s * 1.22)),
                brightness: min(0.88, max(0.56, br * 1.06)),
                alpha: 1
            )
            var outR: CGFloat = 0, outG: CGFloat = 0, outB: CGFloat = 0
            tuned.getRed(&outR, green: &outG, blue: &outB, alpha: &a)
            return (Double(outR), Double(outG), Double(outB))
        }

        let ul = sample(xRange: 0..<(side / 2 + 2), yRange: 0..<(side / 2 + 1), fallback: (0.36, 0.48, 0.76))
        let lr = sample(xRange: (side / 2 - 1)..<side, yRange: (side / 2 - 1)..<side, fallback: (0.914, 0.812, 0.651))
        return WidgetAuraRGB(
            upperR: ul.0, upperG: ul.1, upperB: ul.2,
            lowerR: lr.0, lowerG: lr.1, lowerB: lr.2
        )
    }
}
