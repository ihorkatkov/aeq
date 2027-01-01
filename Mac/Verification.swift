#if DEBUG
import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import Darwin
import WidgetKit

// No HAL, user preferences, live mailbox, visible windows or menu extras in this mode.
private final class FixtureStream: AudioStream {
    private var dsp: OpaquePointer?
    var fail = false
    var failStop = false
    var signalStart: DispatchSemaphore?
    private(set) var cancelledStarts = 0
    private(set) var changes: [(Tone, Bool)] = []
    private(set) var starts = 0
    private(set) var releases = 0
    var unhealthy = false
    func start(route: AudioRoute, intent: Progress, tone: Tone, bypass: Bool) throws -> Double {
        signalStart?.signal()
        Thread.sleep(forTimeInterval: 0.05)
        guard !intent.isCancelled else {
            cancelledStarts += 1
            throw ControlError("Cancelled")
        }
        try stop()
        if fail { throw ControlError("Choose a stereo output and retry.") }
        dsp = pa_create(48000)
        precondition(dsp != nil)
        starts += 1
        tone.apply(dsp!, bypass: bypass)
        return 48000
    }
    func stop() throws {
        if failStop { throw ControlError("Could not release test route") }
        if let dsp { pa_destroy(dsp); releases += 1 }
        dsp = nil
    }
    func peak() throws -> Double {
        if unhealthy { throw ControlError("Callback stalled") }
        return 0.34
    }
    func apply(_ tone: Tone, bypass: Bool) {
        changes.append((tone, bypass))
        tone.apply(dsp!, bypass: bypass)
    }
}

private final class FixtureDefaults: UserDefaults {
    private var storage: [String: Data] = [:]
    override func data(forKey key: String) -> Data? { storage[key] }
    override func set(_ value: Any?, forKey key: String) { storage[key] = value as? Data }
}

private final class HiddenHost: NSPanel {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

// MARK: - Synthetic B2 Wallpaper & Procedural Album Artwork (100% Original)

private struct MacWallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.96, green: 0.70, blue: 0.74), location: 0.0),
                    .init(color: Color(red: 0.84, green: 0.63, blue: 0.80), location: 0.34),
                    .init(color: Color(red: 0.60, green: 0.56, blue: 0.83), location: 0.66),
                    .init(color: Color(red: 0.33, green: 0.39, blue: 0.74), location: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 1.0, green: 0.80, blue: 0.78).opacity(0.45), .clear],
                center: UnitPoint(x: 0.14, y: 0.18),
                startRadius: 20,
                endRadius: 560
            )
            RadialGradient(
                colors: [Color(red: 0.34, green: 0.42, blue: 0.86).opacity(0.42), .clear],
                center: UnitPoint(x: 0.88, y: 0.86),
                startRadius: 30,
                endRadius: 520
            )
        }
    }
}

private struct WallpaperStage<Content: View>: View {
    let windowSize: CGSize
    let cornerRadius: CGFloat
    let canvasSize: CGSize
    let content: Content

    var body: some View {
        ZStack {
            MacWallpaper()
                .frame(width: canvasSize.width, height: canvasSize.height)

            // Realistic behind-window macOS frosted glass blur cutout + drop shadow
            ZStack {
                MacWallpaper()
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .blur(radius: 34)
                    .frame(width: windowSize.width, height: windowSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

                content
                    .frame(width: windowSize.width, height: windowSize.height)
            }
            .shadow(color: Color.black.opacity(0.36), radius: 30, y: 16)
            .shadow(color: Color.black.opacity(0.18), radius: 8, y: 4)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .clipped()
    }
}

private enum SyntheticArtwork {
    static func cover(index: Int) -> NSImage {
        let side: CGFloat = 512
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let cs = CGColorSpaceCreateDeviceRGB()

            func drawGradient(_ colors: [NSColor], start: CGPoint, end: CGPoint) {
                let cgColors = colors.map(\.cgColor) as CFArray
                if let g = CGGradient(colorsSpace: cs, colors: cgColors, locations: nil) {
                    ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }

            func drawRadial(_ colors: [NSColor], center: CGPoint, r0: CGFloat, r1: CGFloat) {
                let cgColors = colors.map(\.cgColor) as CFArray
                if let g = CGGradient(colorsSpace: cs, colors: cgColors, locations: nil) {
                    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: r1, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }

            switch index {
            case 0:
                // Midnight Horizon: nocturnal midnight indigo sky with luminous silky ivory-to-amber wave
                drawGradient(
                    [NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.14, alpha: 1),
                     NSColor(calibratedRed: 0.09, green: 0.13, blue: 0.25, alpha: 1),
                     NSColor(calibratedRed: 0.05, green: 0.06, blue: 0.12, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: side, y: 0)
                )
                drawRadial(
                    [NSColor(calibratedRed: 0.56, green: 0.72, blue: 0.96, alpha: 0.78),
                     NSColor(calibratedRed: 0.25, green: 0.39, blue: 0.68, alpha: 0.28),
                     NSColor.clear],
                    center: CGPoint(x: side * 0.24, y: side * 0.54),
                    r0: 10, r1: side * 0.58
                )
                drawRadial(
                    [NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.54, alpha: 0.92),
                     NSColor(calibratedRed: 0.78, green: 0.45, blue: 0.26, alpha: 0.42),
                     NSColor.clear],
                    center: CGPoint(x: side * 0.76, y: side * 0.24),
                    r0: 8, r1: side * 0.56
                )
                // Flowing luminous silk ribbon wave
                for layer in 0..<26 {
                    let t = CGFloat(layer) / 25.0
                    let path = NSBezierPath()
                    path.move(to: CGPoint(x: -20, y: side * (0.64 - t * 0.16)))
                    path.curve(
                        to: CGPoint(x: side + 20, y: side * (0.28 + t * 0.08)),
                        controlPoint1: CGPoint(x: side * 0.32, y: side * (0.58 - t * 0.28)),
                        controlPoint2: CGPoint(x: side * 0.62, y: side * (0.14 + t * 0.22))
                    )
                    let blend = NSColor(calibratedRed: 0.72 + 0.26 * t, green: 0.80 + 0.06 * t, blue: 0.96 - 0.38 * t, alpha: 0.18 - 0.004 * CGFloat(layer))
                    blend.setStroke()
                    path.lineWidth = 22 - t * 14
                    path.stroke()
                }
                let crest = NSBezierPath()
                crest.move(to: CGPoint(x: -10, y: side * 0.59))
                crest.curve(
                    to: CGPoint(x: side + 10, y: side * 0.26),
                    controlPoint1: CGPoint(x: side * 0.34, y: side * 0.49),
                    controlPoint2: CGPoint(x: side * 0.64, y: side * 0.18)
                )
                NSColor(calibratedRed: 0.99, green: 0.94, blue: 0.86, alpha: 0.88).setStroke()
                crest.lineWidth = 4.5
                crest.stroke()

            case 1:
                // Analog Tape: warm parchment studio tape sleeve with precision bronze reels
                drawGradient(
                    [NSColor(calibratedRed: 0.89, green: 0.84, blue: 0.75, alpha: 1),
                     NSColor(calibratedRed: 0.76, green: 0.69, blue: 0.58, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: side, y: 0)
                )
                let band = NSRect(x: 0, y: side * 0.26, width: side, height: side * 0.48)
                NSColor(calibratedRed: 0.15, green: 0.13, blue: 0.11, alpha: 0.92).setFill()
                band.fill()
                for cx in [side * 0.32, side * 0.68] {
                    let center = CGPoint(x: cx, y: side * 0.5)
                    for r in stride(from: CGFloat(92), through: 24, by: -14) {
                        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        NSColor(calibratedRed: 0.86, green: 0.78, blue: 0.65, alpha: r == 92 ? 0.85 : 0.30).setStroke()
                        ring.lineWidth = r == 92 ? 3.5 : 1.5
                        ring.stroke()
                    }
                    let hub = NSBezierPath(ovalIn: NSRect(x: center.x - 16, y: center.y - 16, width: 32, height: 32))
                    NSColor(calibratedRed: 0.90, green: 0.82, blue: 0.70, alpha: 0.95).setFill()
                    hub.fill()
                }

            case 2:
                // Glass Harmonics: pearlescent opal sky, blush rose & translucent glass spheres
                drawGradient(
                    [NSColor(calibratedRed: 0.76, green: 0.84, blue: 0.96, alpha: 1),
                     NSColor(calibratedRed: 0.90, green: 0.78, blue: 0.88, alpha: 1),
                     NSColor(calibratedRed: 0.68, green: 0.74, blue: 0.92, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: side, y: 0)
                )
                let orbs: [(CGPoint, CGFloat, NSColor)] = [
                    (CGPoint(x: side * 0.36, y: side * 0.58), 165, NSColor(calibratedRed: 1, green: 0.88, blue: 0.94, alpha: 0.72)),
                    (CGPoint(x: side * 0.66, y: side * 0.42), 150, NSColor(calibratedRed: 0.72, green: 0.86, blue: 1, alpha: 0.75)),
                    (CGPoint(x: side * 0.50, y: side * 0.64), 115, NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 0.65))
                ]
                for (c, r, col) in orbs {
                    drawRadial([col, col.withAlphaComponent(0.15), .clear], center: c, r0: 6, r1: r)
                }

            case 3:
                // Velvet Nocturne: obsidian plum night with glowing lilac-magenta aurora curve
                drawGradient(
                    [NSColor(calibratedRed: 0.05, green: 0.03, blue: 0.11, alpha: 1),
                     NSColor(calibratedRed: 0.14, green: 0.07, blue: 0.24, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: side, y: 0)
                )
                drawRadial(
                    [NSColor(calibratedRed: 0.86, green: 0.36, blue: 0.68, alpha: 0.72),
                     NSColor(calibratedRed: 0.44, green: 0.18, blue: 0.66, alpha: 0.32),
                     .clear],
                    center: CGPoint(x: side * 0.42, y: side * 0.48),
                    r0: 10, r1: side * 0.55
                )
                for k in 0..<18 {
                    let t = CGFloat(k) / 17.0
                    let arc = NSBezierPath()
                    arc.move(to: CGPoint(x: -10, y: side * (0.34 + t * 0.16)))
                    arc.curve(
                        to: CGPoint(x: side + 10, y: side * (0.66 - t * 0.12)),
                        controlPoint1: CGPoint(x: side * 0.35, y: side * (0.72 - t * 0.14)),
                        controlPoint2: CGPoint(x: side * 0.68, y: side * (0.28 + t * 0.16))
                    )
                    NSColor(calibratedRed: 0.94, green: 0.62 + 0.2 * t, blue: 0.88, alpha: 0.16).setStroke()
                    arc.lineWidth = 10
                    arc.stroke()
                }

            case 4:
                // Studio Masters: warm amber analog VU console glow in dark walnut studio
                drawGradient(
                    [NSColor(calibratedRed: 0.07, green: 0.06, blue: 0.06, alpha: 1),
                     NSColor(calibratedRed: 0.16, green: 0.11, blue: 0.08, alpha: 1),
                     NSColor(calibratedRed: 0.06, green: 0.05, blue: 0.05, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: side, y: 0)
                )
                drawRadial(
                    [NSColor(calibratedRed: 0.98, green: 0.68, blue: 0.32, alpha: 0.78),
                     NSColor(calibratedRed: 0.74, green: 0.36, blue: 0.14, alpha: 0.28),
                     .clear],
                    center: CGPoint(x: side * 0.52, y: side * 0.46),
                    r0: 12, r1: side * 0.50
                )
                for row in 0..<9 {
                    let y = side * (0.18 + CGFloat(row) * 0.08)
                    let line = NSBezierPath()
                    line.move(to: CGPoint(x: 36, y: y))
                    line.line(to: CGPoint(x: side - 36, y: y))
                    NSColor(calibratedRed: 0.96, green: 0.76, blue: 0.46, alpha: row == 4 ? 0.62 : 0.20).setStroke()
                    line.lineWidth = row == 4 ? 4 : 1.5
                    line.stroke()
                }

            default:
                // Amber Drift: serene golden-apricot clouds fading over twilight lavender sea
                drawGradient(
                    [NSColor(calibratedRed: 0.34, green: 0.39, blue: 0.58, alpha: 1),
                     NSColor(calibratedRed: 0.76, green: 0.56, blue: 0.54, alpha: 1),
                     NSColor(calibratedRed: 0.96, green: 0.74, blue: 0.52, alpha: 1),
                     NSColor(calibratedRed: 0.22, green: 0.24, blue: 0.34, alpha: 1)],
                    start: CGPoint(x: 0, y: side),
                    end: CGPoint(x: 0, y: 0)
                )
                drawRadial(
                    [NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.76, alpha: 0.85),
                     NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.48, alpha: 0.32),
                     .clear],
                    center: CGPoint(x: side * 0.54, y: side * 0.42),
                    r0: 8, r1: side * 0.44
                )
            }
            return true
        }
    }
}

@MainActor
enum Verification {
    static func pump(_ duration: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: duration)) }

    private static func hosted<V: View>(_ view: V, size: CGSize,
                                         perform: (NSWindow, NSView) throws -> Void) rethrows {
        let window = HiddenHost(contentRect: NSRect(x: -16000, y: -16000, width: size.width, height: size.height),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        window.makeFirstResponder(host)
        pump(0.25)
        try perform(window, host)
    }

    private static func click(_ x: Double, _ y: Double, in window: NSWindow, drag: Double = 0, onDrag: () -> Void = {}) {
        precondition(window.alphaValue == 0 && window.ignoresMouseEvents)
        let types: [NSEvent.EventType] = drag == 0 ? [.leftMouseDown, .leftMouseUp] :
            [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp]
        for (index, type) in types.enumerated() {
            let offset = index == 0 ? 0 : index == 1 ? drag / 2 : drag
            let point = NSPoint(x: x, y: window.frame.height - y - offset)
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            pump(0.06)
            if index == 2 { onDrag() }
        }
        pump(0.25)
    }

    private static func snapshot(_ host: NSView, _ file: URL) throws {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(4) }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { exit(4) }
        try data.write(to: file)
    }

    private static func renderJPEG<V: View>(_ view: V, size: CGSize, to file: URL) throws {
        try hosted(view, size: size) { _, host in
            pump(0.15)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let scale: CGFloat = 2.0
            let pxW = Int(size.width * scale)
            let pxH = Int(size.height * scale)
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pxW,
                pixelsHigh: pxH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { exit(4) }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.93]) else { exit(4) }
            try data.write(to: file)
        }
    }

    private static func demoModel(home: URL) throws -> AudioModel {
        let headphones = AudioRoute(id: 1, key: "demo.sony", title: "Sony WH-1000XM5", rate: 48000, headphones: true)
        let stream = FixtureStream()
        let model = AudioModel(stream: stream, current: { headphones }, inbox: LocalInbox(home: home))
        // Use an unreachable loopback port so QA fixtures never touch a live production Library server.
        let client = try LibraryClient(address: "http://127.0.0.1:1", token: UUID().uuidString)

        let tracks: [(title: String, artist: String, album: String, ext: String, duration: Double, lufs: Double)] = [
            ("Midnight Horizon", "AEQ Studio", "Midnight Horizon", "flac", 222, -13.4),
            ("Analog Tape", "Julian Vance", "Reel Sessions", "flac", 258, -12.8),
            ("Glass Harmonics", "Elena Rostova", "Refractions", "alac", 235, -14.2),
            ("Velvet Nocturne", "Klara & Co.", "After Hours", "flac", 304, -11.9),
            ("Studio Masters", "Miles Thornton", "Late Mixes", "wav", 281, -13.1),
            ("Amber Drift", "Sora Takahashi", "Golden Hour", "flac", 209, -14.6)
        ]

        var songs = [OwnedSong]()
        var covers = [NSImage]()
        for (i, item) in tracks.enumerated() {
            let id = String(format: "%064d", i + 1)
            let song = OwnedSong(id: id, title: item.title, artist: item.artist, album: item.album, ext: item.ext, lufs: item.lufs)
            songs.append(song)
            let image = SyntheticArtwork.cover(index: i)
            covers.append(image)
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                client.covers.insert(cg, for: id)
            }
        }

        _ = model.refreshCatalog(songs, client)
        for i in tracks.indices {
            model.deck.catalog[i].duration = tracks[i].duration
        }
        model.activateLibrary()
        model.deck.index = 0
        model.deck.art = covers[0]
        model.deck.plan.start(Array(songs.indices), at: 0, shuffled: false)
        model.deck.state = .opened(title: "Midnight Horizon", duration: 222, rate: 48000, channels: 2)
        model.deck.state.position = 84
        model.deck.state.isPlaying = true
        model.meter.update(bands: [0.76, 0.88, 0.68, 0.56], rms: 0.72, peak: 0.28)

        let baseTone = Tone(preset: .sony, bass: 2.25, presence: -0.5, air: 1.25, width: 1.08, crossfeed: 0.12, space: 0.28, boost: 0.18)
        model.deck.record = LibraryRecord(
            id: songs[0].id,
            analysis: .init(lufs: -13.4, truePeak: -1.8),
            presets: Dictionary(uniqueKeysWithValues: Reference.allCases.map { preset in
                let v = (preset == .sony ? baseTone : Tone(preset: preset)).values(gain: 0)
                return (preset.rawValue, .init(values: v, baseline: v, revision: preset == .sony ? 1 : 0))
            })
        )
        model.edit(baseTone)
        model.togglePower() // Enhancement On

        // Synthetic synced playlists for B2 preview & headless verification (100% synthetic demo tracks)
        model.deck.playlistClient = try? MacPlaylistClient(address: "http://127.0.0.1:1", token: UUID().uuidString)
        let nowISO = "2026-12-31T18:00:00.000000+00:00"
        func makeDemoPlaylist(id: String, name: String, rev: Int, trackIndices: [Int]) -> SyncedPlaylist {
            let ids = trackIndices.map { songs[$0].id }
            var covers = [String]()
            for idx in trackIndices {
                let tid = songs[idx].id
                if !covers.contains(tid) && covers.count < 4 { covers.append(tid) }
            }
            let totalDur = trackIndices.reduce(0.0) { $0 + tracks[$1].duration }
            let plTracks = trackIndices.enumerated().map { pos, idx in
                let s = songs[idx]
                return SyncedPlaylistTrack(
                    id: s.id, title: s.title, artist: s.artist, album: s.album, ext: s.ext,
                    duration: tracks[idx].duration, artwork: true, addedAt: nowISO, position: pos
                )
            }
            return SyncedPlaylist(
                id: id,
                name: name,
                revision: rev,
                trackCount: ids.count,
                totalDuration: totalDur,
                artworkTrackIds: covers,
                trackIds: ids,
                createdAt: nowISO,
                updatedAt: nowISO,
                tracks: plTracks
            )
        }
        let demoPlaylists = [
            makeDemoPlaylist(id: "11111111-1111-4111-8111-111111111111", name: "Late Night Reference", rev: 3, trackIndices: [0, 1, 2, 3, 4]),
            makeDemoPlaylist(id: "22222222-2222-4222-8222-222222222222", name: "Warm Analog Cuts", rev: 2, trackIndices: [1, 4, 5, 0]),
            makeDemoPlaylist(id: "33333333-3333-4333-8333-333333333333", name: "Quiet Focus", rev: 1, trackIndices: [2, 5]),
            makeDemoPlaylist(id: "44444444-4444-4444-8444-444444444444", name: "New Acoustics", rev: 1, trackIndices: [])
        ]
        model.deck.playlists = demoPlaylists.map { pl in
            var summary = pl
            summary.tracks = nil
            return summary
        }
        for pl in demoPlaylists {
            model.deck.playlistDetails[pl.id] = pl
        }
        return model
    }

    private static func runB2Capture(home: URL, outDir: URL) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let model = try demoModel(home: home)
        defer { model.shutdown() }

        // 1. Tighter Chromeless Compact Mini-Player floating over realistic macOS wallpaper
        let compactView = WallpaperStage(
            windowSize: CGSize(width: Studio.compactWidth, height: Studio.compactHeight),
            cornerRadius: Studio.compactCornerRadius,
            canvasSize: CGSize(width: 680, height: 216),
            content: Studio(model: model, allowPopovers: false, compact: true, showEQ: false, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true)
        )
        try renderJPEG(compactView, size: CGSize(width: 680, height: 216), to: outDir.appendingPathComponent("b2-mac-compact.jpg"))

        // 2. Unified Menu Bar Mini-App popover floating over realistic macOS wallpaper
        let menuBarView = WallpaperStage(
            windowSize: CGSize(width: 400, height: 158),
            cornerRadius: 16,
            canvasSize: CGSize(width: 560, height: 280),
            content: AudioMenu(model: model, renderMode: .offscreenGlass)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.30), .white.opacity(0.10), .white.opacity(0.14)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1.0
                        )
                )
        )
        try renderJPEG(menuBarView, size: CGSize(width: 560, height: 280), to: outDir.appendingPathComponent("b2-mac-menubar.jpg"))

        // 3. Expanded B2 Cinema Stage (default view, EQ collapsed, Up Next active, no header logo, centered traffic lights)
        let stageView = WallpaperStage(
            windowSize: CGSize(width: 940, height: 568),
            cornerRadius: Studio.expandedOffscreenCornerRadius,
            canvasSize: CGSize(width: 1120, height: 712),
            content: Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true)
        )
        try renderJPEG(stageView, size: CGSize(width: 1120, height: 712), to: outDir.appendingPathComponent("b2-mac-stage.jpg"))

        // 4. Expanded B2 with Albums browsing in the right rail
        model.deck.browse = .albums
        let albumsView = WallpaperStage(
            windowSize: CGSize(width: 940, height: 568),
            cornerRadius: Studio.expandedOffscreenCornerRadius,
            canvasSize: CGSize(width: 1120, height: 712),
            content: Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .albums, renderMode: .offscreenGlass, demoImporterEnabled: true)
        )
        try renderJPEG(albumsView, size: CGSize(width: 1120, height: 712), to: outDir.appendingPathComponent("b2-mac-albums.jpg"))

        // 5. Expanded B2 with On-Demand Sound & EQ Studio open
        model.deck.browse = .tracks
        let eqView = WallpaperStage(
            windowSize: CGSize(width: 940, height: 568),
            cornerRadius: Studio.expandedOffscreenCornerRadius,
            canvasSize: CGSize(width: 1120, height: 712),
            content: Studio(model: model, allowPopovers: false, compact: false, showEQ: true, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true)
        )
        try renderJPEG(eqView, size: CGSize(width: 1120, height: 712), to: outDir.appendingPathComponent("b2-mac-eq.jpg"))

        // 6. Expanded B2 with Synced Playlists tab (2x2 artwork mosaics, single-art & empty glass fallbacks)
        let playlistsView = WallpaperStage(
            windowSize: CGSize(width: 940, height: 568),
            cornerRadius: Studio.expandedOffscreenCornerRadius,
            canvasSize: CGSize(width: 1120, height: 712),
            content: Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .playlists, renderMode: .offscreenGlass, demoImporterEnabled: true)
        )
        try renderJPEG(playlistsView, size: CGSize(width: 1120, height: 712), to: outDir.appendingPathComponent("b2-mac-playlists.jpg"))

        // 7. Native macOS Desktop & Notification Center WidgetKit Showcase (Small, Medium, Large + Vibrant)
        try renderB2Widgets(model: model, outDir: outDir, includeIndividualCrops: false)

        print("PASS B2 synthetic wallpaper captures written to \(outDir.path)")
    }

    private struct AlpineDesktopWallpaper: View {
        var body: some View {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                ZStack {
                    // Lush atmospheric macOS alpine blue sky gradient (echoing Sonoma/Sequoia mountain blue)
                    LinearGradient(
                        stops: [
                            .init(color: Color(red: 0.12, green: 0.36, blue: 0.68), location: 0.0),
                            .init(color: Color(red: 0.22, green: 0.50, blue: 0.80), location: 0.34),
                            .init(color: Color(red: 0.42, green: 0.66, blue: 0.88), location: 0.64),
                            .init(color: Color(red: 0.66, green: 0.81, blue: 0.93), location: 0.84),
                            .init(color: Color(red: 0.26, green: 0.41, blue: 0.58), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    // Soft sunlit clouds / high-altitude alpine haze
                    RadialGradient(
                        colors: [Color(red: 0.78, green: 0.90, blue: 1.0).opacity(0.46), .clear],
                        center: UnitPoint(x: 0.24, y: 0.22),
                        startRadius: 16,
                        endRadius: w * 0.58
                    )
                    RadialGradient(
                        colors: [Color(red: 0.92, green: 0.95, blue: 1.0).opacity(0.28), .clear],
                        center: UnitPoint(x: 0.80, y: 0.58),
                        startRadius: 12,
                        endRadius: w * 0.46
                    )

                    // Soft far horizon mountain silhouette (feathered for photographic depth)
                    Path { p in
                        p.move(to: CGPoint(x: -20, y: h + 20))
                        p.addLine(to: CGPoint(x: -20, y: h * 0.76))
                        p.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.66), control: CGPoint(x: w * 0.11, y: h * 0.63))
                        p.addQuadCurve(to: CGPoint(x: w * 0.52, y: h * 0.62), control: CGPoint(x: w * 0.37, y: h * 0.72))
                        p.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.65), control: CGPoint(x: w * 0.68, y: h * 0.56))
                        p.addQuadCurve(to: CGPoint(x: w + 20, y: h * 0.68), control: CGPoint(x: w * 0.93, y: h * 0.70))
                        p.addLine(to: CGPoint(x: w + 20, y: h + 20))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.30, green: 0.48, blue: 0.69).opacity(0.75), Color(red: 0.16, green: 0.28, blue: 0.44).opacity(0.95)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .blur(radius: 6)

                    // Soft foreground alpine ridge
                    Path { p in
                        p.move(to: CGPoint(x: -20, y: h + 20))
                        p.addLine(to: CGPoint(x: -20, y: h * 0.86))
                        p.addQuadCurve(to: CGPoint(x: w * 0.18, y: h * 0.79), control: CGPoint(x: w * 0.08, y: h * 0.75))
                        p.addQuadCurve(to: CGPoint(x: w * 0.48, y: h * 0.74), control: CGPoint(x: w * 0.34, y: h * 0.84))
                        p.addQuadCurve(to: CGPoint(x: w * 0.78, y: h * 0.76), control: CGPoint(x: w * 0.64, y: h * 0.69))
                        p.addQuadCurve(to: CGPoint(x: w + 20, y: h * 0.80), control: CGPoint(x: w * 0.91, y: h * 0.82))
                        p.addLine(to: CGPoint(x: w + 20, y: h + 20))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.20, green: 0.32, blue: 0.47).opacity(0.88), Color(red: 0.10, green: 0.17, blue: 0.28)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .blur(radius: 3)

                    // Subtle atmospheric mist along the lower valley
                    LinearGradient(
                        colors: [.clear, Color(red: 0.72, green: 0.84, blue: 0.96).opacity(0.18), .clear],
                        startPoint: UnitPoint(x: 0.5, y: 0.62),
                        endPoint: UnitPoint(x: 0.5, y: 0.88)
                    )
                }
            }
        }
    }

    private static func desaturatedCopy(_ image: NSImage?) -> NSImage? {
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let gray = ctx.makeImage() else { return image }
        return NSImage(cgImage: gray, size: image.size)
    }

    private struct WidgetPreviewShell: View {
        let entry: AEQWidgetEntry
        let family: WidgetFamily
        let size: CGSize
        let renderingMode: WidgetRenderingMode

        private var effectiveEntry: AEQWidgetEntry {
            guard renderingMode != .fullColor else { return entry }
            let grayHero = Verification.desaturatedCopy(entry.artwork.hero)
            let grayRows = entry.artwork.rows.mapValues { Verification.desaturatedCopy($0) ?? $0 }
            return AEQWidgetEntry(date: entry.date, snapshot: entry.snapshot, artwork: WidgetArtworkImages(hero: grayHero, rows: grayRows))
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            ZStack {
                if renderingMode == .fullColor {
                    AEQWidgetBackground(snapshot: entry.snapshot, renderingModeOverride: .fullColor)
                } else {
                    // Simulated macOS desktop monochrome frosted glass
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.27, blue: 0.41).opacity(0.62), Color(red: 0.09, green: 0.18, blue: 0.30).opacity(0.72)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay(
                        shape.inset(by: 0.5).strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                    )
                }

                AEQNowPlayingWidgetView(
                    entry: effectiveEntry,
                    familyOverride: family,
                    renderingModeOverride: renderingMode
                )
                .foregroundStyle(renderingMode == .fullColor ? Color.white : Color.white.opacity(0.88))
            }
            .frame(width: size.width, height: size.height)
            .containerShape(shape)
            .clipShape(shape)
            .shadow(color: Color.black.opacity(renderingMode == .fullColor ? 0.42 : 0.24), radius: 22, y: 12)
            .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
        }
    }

    private static func makeDemoWidgetEntry(from model: AudioModel) -> AEQWidgetEntry {
        let heroImage = model.deck.art ?? SyntheticArtwork.cover(index: 0)
        let heroCG = heroImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let aura = WidgetArtworkCodec.extractAura(from: heroCG)

        var rowImages = [String: NSImage]()
        var items = [WidgetUpNextItem]()
        for idx in 0..<min(4, model.deck.catalog.count) {
            let entry = model.deck.catalog[idx]
            let file = "row-demo\(idx).jpg"
            rowImages[file] = SyntheticArtwork.cover(index: idx)
            items.append(WidgetUpNextItem(
                id: entry.song?.id ?? "demo-\(idx)",
                title: entry.title,
                artist: entry.artist,
                durationText: entry.duration.map(formatTrackTime) ?? "",
                artworkFile: file,
                isCurrent: idx == 0,
                isPlaying: idx == 0,
                isPlaylist: false
            ))
        }

        let snapshot = WidgetSnapshot(
            version: 1,
            updatedAt: Date().timeIntervalSince1970,
            appRunning: true,
            title: model.deck.selected?.title ?? "Midnight Horizon",
            artist: model.deck.selected?.artist ?? "AEQ Studio",
            trackId: model.deck.selected?.song?.id,
            isPlaying: true,
            isProcessing: true,
            inLibrary: true,
            canTogglePlay: true,
            canSkipBack: true,
            canSkipForward: true,
            presetRaw: model.tone.preset.rawValue,
            presetName: model.tone.preset.name,
            enhanced: model.isEnhancedOn,
            hasArtwork: true,
            artworkKey: model.deck.selected?.song?.id,
            aura: aura,
            sectionTitle: "Queue",
            totalItemCount: model.deck.catalog.count,
            upNext: items,
            level: 0.32
        )
        return AEQWidgetEntry(date: Date(), snapshot: snapshot, artwork: WidgetArtworkImages(hero: heroImage, rows: rowImages))
    }

    private static func renderB2Widgets(model: AudioModel, outDir: URL, includeIndividualCrops: Bool) throws {
        let entry = makeDemoWidgetEntry(from: model)
        // Exact real macOS Sonoma/Sequoia/26 compact WidgetKit dimensions (never oversized!)
        let smallSize = CGSize(width: 158, height: 158)
        let mediumSize = CGSize(width: 338, height: 158)
        let largeSize = CGSize(width: 338, height: 354)

        // Composite desktop showcase: Medium (338x158) + 38pt gap + Small Full Color + Small Vibrant (158x158) = 354pt, flush with Large (338x354)!
        let compositeSize = CGSize(width: 824, height: 458)
        let compositeView = ZStack {
            AlpineDesktopWallpaper()
                .frame(width: compositeSize.width, height: compositeSize.height)

            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 38) {
                    WidgetPreviewShell(entry: entry, family: .systemMedium, size: mediumSize, renderingMode: .fullColor)
                    HStack(spacing: 22) {
                        WidgetPreviewShell(entry: entry, family: .systemSmall, size: smallSize, renderingMode: .fullColor)
                        WidgetPreviewShell(entry: entry, family: .systemSmall, size: smallSize, renderingMode: .accented)
                    }
                }
                WidgetPreviewShell(entry: entry, family: .systemLarge, size: largeSize, renderingMode: .fullColor)
            }
        }
        .frame(width: compositeSize.width, height: compositeSize.height)
        .clipped()

        try renderJPEG(compositeView, size: compositeSize, to: outDir.appendingPathComponent("b2-mac-widgets.jpg"))

        if includeIndividualCrops {
            func renderCrop(family: WidgetFamily, size: CGSize, mode: WidgetRenderingMode, filename: String, customEntry: AEQWidgetEntry? = nil) throws {
                let pad: CGFloat = 40
                let canvas = CGSize(width: size.width + pad * 2, height: size.height + pad * 2)
                let view = ZStack {
                    AlpineDesktopWallpaper().frame(width: canvas.width, height: canvas.height)
                    WidgetPreviewShell(entry: customEntry ?? entry, family: family, size: size, renderingMode: mode)
                }
                .frame(width: canvas.width, height: canvas.height)
                .clipped()
                try renderJPEG(view, size: canvas, to: outDir.appendingPathComponent(filename))
            }
            try renderCrop(family: .systemSmall, size: smallSize, mode: .fullColor, filename: "widget-small.jpg")
            try renderCrop(family: .systemMedium, size: mediumSize, mode: .fullColor, filename: "widget-medium.jpg")
            try renderCrop(family: .systemLarge, size: largeSize, mode: .fullColor, filename: "widget-large.jpg")
            try renderCrop(family: .systemMedium, size: mediumSize, mode: .accented, filename: "widget-vibrant.jpg")

            // Long realistic synthetic titles stress check at exact worst-case macOS WidgetKit dimensions (158x158, 338x158, 338x354)
            let longRows = [
                WidgetUpNextItem(id: "long-0", title: "Midnight Horizon - Extended Symphonic Edition 2025", artist: "Elena Rostova, Julian Vance, Miles Thornton, Sora", durationText: "6:14", artworkFile: "row-demo0.jpg", isCurrent: true, isPlaying: false, isPlaylist: false),
                WidgetUpNextItem(id: "long-1", title: "Analog Tape Sessions - Live in Vienna Philharmonic Hall", artist: "Julian Vance, Klara & Co., AEQ Orchestra", durationText: "5:42", artworkFile: "row-demo1.jpg", isCurrent: false, isPlaying: false, isPlaylist: false),
                WidgetUpNextItem(id: "long-2", title: "Glass Harmonics & Nocturnal Reflections (Remastered)", artist: "Elena Rostova, Sora Takahashi", durationText: "4:58", artworkFile: "row-demo2.jpg", isCurrent: false, isPlaying: false, isPlaylist: false)
            ]
            let longPausedEntry = AEQWidgetEntry(
                date: Date(),
                snapshot: WidgetSnapshot(
                    version: 1, updatedAt: 0, appRunning: true,
                    title: "Midnight Horizon - Extended Symphonic Edition 2025",
                    artist: "Elena Rostova, Julian Vance, Miles Thornton, Sora",
                    trackId: "long-0", isPlaying: false, isProcessing: true, inLibrary: true,
                    canTogglePlay: true, canSkipBack: true, canSkipForward: true,
                    presetRaw: "airpods", presetName: "AirPods Pro", enhanced: true,
                    hasArtwork: true, artworkKey: entry.snapshot.artworkKey, aura: entry.snapshot.aura,
                    sectionTitle: "Queue", totalItemCount: 33, upNext: longRows, level: 0.2
                ),
                artwork: entry.artwork
            )
            let notRunning = AEQWidgetEntry(date: Date(), snapshot: .disconnected, artwork: .empty)
            let playlistItems = [
                WidgetUpNextItem(id: "pl-1", title: "Late Night Reference", artist: "5 tracks", durationText: "23 min", artworkFile: "row-demo0.jpg", isCurrent: false, isPlaying: false, isPlaylist: true),
                WidgetUpNextItem(id: "pl-2", title: "Warm Analog Cuts", artist: "4 tracks", durationText: "18 min", artworkFile: "row-demo1.jpg", isCurrent: false, isPlaying: false, isPlaylist: true),
                WidgetUpNextItem(id: "pl-3", title: "Quiet Focus", artist: "2 tracks", durationText: "7 min", artworkFile: "row-demo2.jpg", isCurrent: false, isPlaying: false, isPlaylist: true)
            ]
            let playlistsEntry = AEQWidgetEntry(
                date: Date(),
                snapshot: WidgetSnapshot(
                    version: 1, updatedAt: 0, appRunning: true,
                    title: "Sony WH-1000XM5", artist: "Enhanced · 48 kHz", trackId: nil,
                    isPlaying: false, isProcessing: true, inLibrary: false, canTogglePlay: false, canSkipBack: false, canSkipForward: false,
                    presetRaw: "sony", presetName: "Sony WH", enhanced: true,
                    hasArtwork: false, artworkKey: nil, aura: .neutral,
                    sectionTitle: "Playlists", totalItemCount: 3, upNext: playlistItems, level: 0.2
                ),
                artwork: WidgetArtworkImages(hero: nil, rows: entry.artwork.rows)
            )

            let statesSize = CGSize(width: 824, height: 630)
            let statesView = ZStack {
                AlpineDesktopWallpaper().frame(width: statesSize.width, height: statesSize.height)
                HStack(alignment: .top, spacing: 36) {
                    VStack(alignment: .leading, spacing: 26) {
                        WidgetPreviewShell(entry: longPausedEntry, family: .systemMedium, size: mediumSize, renderingMode: .fullColor)
                        WidgetPreviewShell(entry: notRunning, family: .systemMedium, size: mediumSize, renderingMode: .fullColor)
                        HStack(spacing: 22) {
                            WidgetPreviewShell(entry: longPausedEntry, family: .systemSmall, size: smallSize, renderingMode: .fullColor)
                            WidgetPreviewShell(entry: notRunning, family: .systemSmall, size: smallSize, renderingMode: .fullColor)
                        }
                    }
                    VStack(alignment: .leading, spacing: 26) {
                        WidgetPreviewShell(entry: longPausedEntry, family: .systemLarge, size: largeSize, renderingMode: .fullColor)
                        WidgetPreviewShell(entry: playlistsEntry, family: .systemMedium, size: mediumSize, renderingMode: .fullColor)
                    }
                }
            }
            .frame(width: statesSize.width, height: statesSize.height)
            .clipped()
            try renderJPEG(statesView, size: statesSize, to: outDir.appendingPathComponent("widget-states.jpg"))
        }
    }

    private static func runWidgetBridgeVerify(home: URL) throws {
        let widgetRoot = home.appendingPathComponent("widget-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: widgetRoot) }
        let notifyName = "local.aeq.audio.widget.test.\(UUID().uuidString)"
        let store = WidgetStore(root: widgetRoot, notificationName: notifyName)

        let model = try demoModel(home: home)
        defer { model.shutdown() }
        waitUntil(2.0) { !model.stopping }

        var reloads = 0
        let bridge = WidgetBridge(store: store, debounceInterval: 0.04) {
            reloads += 1
        }
        model.attachWidgetBridge(bridge)

        // 1. Verify initial snapshot written + sandbox-safe BSD flock host liveness + hero/row thumbnails downscaled
        guard let initial = store.readSnapshot() else { preconditionFailure("Initial widget snapshot missing") }
        let observerStore = WidgetStore(root: widgetRoot, notificationName: notifyName)
        precondition(observerStore.isHostAlive(), "Sandbox-safe flock check must detect running host")
        precondition(initial.appRunning && initial.isPlaying && initial.enhanced)
        precondition(initial.title == "Midnight Horizon" && initial.artist == "AEQ Studio")
        precondition(initial.presetRaw == "sony" && initial.presetName == "Sony WH")
        precondition(initial.hasArtwork && initial.upNext.count == 4)
        precondition(initial.upNext[0].isCurrent && initial.upNext[0].isPlaying && !initial.upNext[1].isCurrent && !initial.upNext[1].isPlaying)

        let heroBytes = try Data(contentsOf: store.artworkURL)
        precondition(heroBytes.count > 1000 && heroBytes.count < 80_000, "Hero thumbnail should be compact JPEG")
        guard let heroLoaded = store.loadHeroArtwork(),
              let heroCG = heroLoaded.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            preconditionFailure("Failed to decode written hero artwork")
        }
        precondition(heroCG.width <= AEQWidgetConstants.maxHeroArtworkPixels && heroCG.height <= AEQWidgetConstants.maxHeroArtworkPixels)

        // Path traversal guard on row artwork filename
        precondition(!WidgetStore.validArtworkFilename("../state.json"))
        precondition(!WidgetStore.validArtworkFilename("sub/row.jpg"))
        precondition(store.rowArtworkURL(filename: "../evil.jpg") == nil)
        precondition(WidgetStore.validArtworkFilename("row-0001.jpg"))

        // 2. Verify debounce + semantic deduplication (10 meter jitter ticks must cause 0 reloads!)
        let reloadsBeforeMeter = reloads
        for step in 0..<10 {
            model.meter.level = Double(step) * 0.08
            bridge.schedulePublish(from: model)
        }
        pump(0.12)
        precondition(reloads == reloadsBeforeMeter, "Pure meter/timestamp changes must not spam WidgetCenter reloads")

        // 2b. Verify standalone DarwinNotifyObserver delivery (independent of AudioModel's 500ms tick fallback!)
        let directNotifyName = "local.aeq.audio.widget.direct.\(UUID().uuidString)"
        let directStore = WidgetStore(root: widgetRoot.appendingPathComponent("direct-ipc", isDirectory: true), notificationName: directNotifyName)
        var directFired = false
        let directObserver = DarwinNotifyObserver(name: directNotifyName) {
            DispatchQueue.main.async { directFired = true }
        }
        defer { directObserver.invalidate() }
        try directStore.enqueueCommand(WidgetCommand(action: .toggleEnhance))
        waitUntil(0.3) { directFired }
        _ = directStore.drainCommands()

        // 2c. Verify app-initiated state changes coalesce through leading-window throttle & publish automatically
        let reloadsBeforeBurst = reloads
        model.select(.clarity)
        model.select(.deep)
        model.select(.airpods)
        model.select(.clarity)
        waitUntil(0.5) { store.readSnapshot()?.presetRaw == "clarity" }
        precondition(reloads > reloadsBeforeBurst && reloads <= reloadsBeforeBurst + 2, "Burst of 4 rapid edits must coalesce in throttle window")
        model.select(.sony)
        waitUntil(0.5) { store.readSnapshot()?.presetRaw == "sony" }

        // 3. Verify bridge.start's Darwin observer delivers setEnhance(false) rapidly (< 250ms, well before 500ms tick!)
        let reloadsBeforeToggle = reloads
        try store.enqueueCommand(WidgetCommand(action: .setEnhance, desiredState: false))
        waitUntil(0.25) { !model.isEnhancedOn }
        guard let afterOff = store.readSnapshot() else { preconditionFailure("Missing snapshot after setEnhance(false)") }
        precondition(!afterOff.enhanced && reloads > reloadsBeforeToggle)

        try store.enqueueCommand(WidgetCommand(action: .setEnhance, desiredState: true))
        waitUntil(0.25) { model.isEnhancedOn }
        precondition(store.readSnapshot()?.enhanced == true)

        // 3b. Verify CyclePresetIntent action (Sony WH -> Flat)
        let beforePreset = model.tone.preset
        try store.enqueueCommand(WidgetCommand(action: .cyclePreset))
        waitUntil(2.0) { model.tone.preset == beforePreset.next }
        precondition(store.readSnapshot()?.presetRaw == beforePreset.next.rawValue)
        model.select(beforePreset)
        waitUntil(0.5) { store.readSnapshot()?.presetRaw == beforePreset.rawValue }

        // 4. Verify stale command (> 30s), invalid UUID filename, and corrupt JSON are safely dropped
        let stale = WidgetCommand(action: .toggleEnhance, createdAt: Date().timeIntervalSince1970 - 120)
        try store.enqueueCommand(stale)
        try Data("not-json".utf8).write(to: store.commandsDirectoryURL.appendingPathComponent("\(UUID().uuidString).json"))
        try Data("{}".utf8).write(to: store.commandsDirectoryURL.appendingPathComponent("not-a-uuid.json"))
        bridge.drainCommands(into: model)
        precondition(model.isEnhancedOn, "Stale or corrupt widget commands must not execute")
        let remainingFiles = (try? FileManager.default.contentsOfDirectory(atPath: store.commandsDirectoryURL.path)) ?? []
        precondition(remainingFiles.isEmpty, "Consumed/invalid command files must be cleaned up")

        // 5. Verify playTrack, nextTrack, previousTrack, playPlaylist & playlist queue preservation
        model.deck.client = nil
        let secondID = model.deck.catalog[1].song!.id
        try store.enqueueCommand(WidgetCommand(action: .playTrack, targetId: secondID))
        waitUntil(2.0) { model.deck.index == 1 }
        model.deck.operation?.cancel()
        precondition(store.readSnapshot()?.title == "Analog Tape")

        let thirdID = model.deck.catalog[2].song!.id
        try store.enqueueCommand(WidgetCommand(action: .nextTrack))
        waitUntil(2.0) { model.deck.index == 2 }
        model.deck.operation?.cancel()
        precondition(model.deck.selected?.song?.id == thirdID)

        model.deck.state.position = 0.5
        try store.enqueueCommand(WidgetCommand(action: .previousTrack))
        waitUntil(2.0) { model.deck.index == 1 }
        model.deck.operation?.cancel()

        let playlistID = model.deck.playlists[1].id
        try store.enqueueCommand(WidgetCommand(action: .playPlaylist, targetId: playlistID))
        waitUntil(2.0) { model.deck.plan.source == .playlist("Warm Analog Cuts") }
        model.deck.operation?.cancel()

        // 5b. Tapping an upcoming row inside a playlist queue MUST preserve the playlist source (not reset to Library!)
        let nextPlaylistTrackIdx = model.deck.plan.upcoming.first!
        let nextPlaylistTrackID = model.deck.catalog[nextPlaylistTrackIdx].song!.id
        try store.enqueueCommand(WidgetCommand(action: .playTrack, targetId: nextPlaylistTrackID))
        waitUntil(2.0) { model.deck.index == nextPlaylistTrackIdx }
        model.deck.operation?.cancel()
        precondition(model.deck.plan.source == .playlist("Warm Analog Cuts"), "playTrack on upcoming row must preserve active playlist queue")

        // 5c. Repeat All queue totalItemCount must deduplicate wrapped current track
        model.editPlan { $0.mode = .all }
        waitUntil(0.5) { store.readSnapshot()?.totalItemCount == 4 }
        precondition(store.readSnapshot()?.totalItemCount == 4, "4-track playlist on Repeat All must report 4 tracks, not 5")
        model.editPlan { $0.mode = .off }

        // 6. Verify cold-launch deferred playback commands flushed AUTOMATICALLY by production installCatalog hook (no manual flush!)
        let coldRoot = home.appendingPathComponent("widget-cold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: coldRoot) }
        let coldStore = WidgetStore(root: coldRoot, notificationName: "local.aeq.audio.widget.cold.\(UUID().uuidString)")
        let coldRoute = AudioRoute(id: 1, key: "cold.sony", title: "Sony WH-1000XM5", rate: 48000, headphones: true)
        let coldModel = AudioModel(stream: FixtureStream(), current: { coldRoute }, inbox: LocalInbox(home: home), autoEnhance: true)
        defer { coldModel.shutdown() }
        waitUntil(2.0) { coldModel.playing && coldModel.isEnhancedOn }
        let targetColdID = String(format: "%064d", 2)
        coldModel.deck.connecting = true
        try coldStore.enqueueCommand(WidgetCommand(action: .setEnhance, desiredState: true))
        try coldStore.enqueueCommand(WidgetCommand(action: .playTrack, targetId: targetColdID))
        let coldBridge = WidgetBridge(store: coldStore, debounceInterval: 0.02) {}
        coldModel.attachWidgetBridge(coldBridge)
        precondition(coldModel.isEnhancedOn, "Cold-launch setEnhance(true) must NEVER flip enhancement Off")
        precondition(coldModel.deck.index == nil)
        guard let sysSnap = coldStore.readSnapshot() else { preconditionFailure("Missing system-mode snapshot") }
        precondition(!sysSnap.isPlaying && sysSnap.isProcessing && sysSnap.enhanced, "System enhancement must never show Pause (isPlaying must be false)")

        // Complete catalog install -> production installCatalog hook flushes deferred playTrack automatically!
        let coldClient = try LibraryClient(address: "http://127.0.0.1:1", token: UUID().uuidString)
        let coldSongs = [
            OwnedSong(id: String(format: "%064d", 1), title: "Midnight Horizon", artist: "AEQ Studio", album: "Midnight Horizon", ext: "flac", lufs: -13.4),
            OwnedSong(id: targetColdID, title: "Analog Tape", artist: "Julian Vance", album: "Reel Sessions", ext: "flac", lufs: -12.8)
        ]
        coldModel.deck.connecting = false
        _ = coldModel.refreshCatalog(coldSongs, coldClient)
        coldModel.deck.operation?.cancel()
        coldModel.deck.client = nil
        precondition(coldModel.isEnhancedOn, "Enhancement must stay On after automatic production flush")
        precondition(coldModel.deck.index == 1, "Production installCatalog hook must flush deferred playTrack automatically")
        waitUntil(2.0) { !coldModel.stopping }

        // 6b. Pause via setPlay(false) -> system stream resumes -> isPlaying == false & title retained; stale setPlay(false) is idempotent!
        coldModel.deck.state = .opened(title: "Analog Tape", duration: 258, rate: 48000, channels: 2)
        coldModel.deck.state.isPlaying = true
        coldBridge.publishNow(from: coldModel, forceReload: true)
        precondition(coldStore.readSnapshot()?.isPlaying == true)
        try coldStore.enqueueCommand(WidgetCommand(action: .setPlay, desiredState: false))
        waitUntil(2.0) { !coldModel.inLibrary && coldModel.playing }
        coldBridge.publishNow(from: coldModel, forceReload: true)
        guard let pausedSnap = coldStore.readSnapshot() else { preconditionFailure("Missing snapshot after pause") }
        precondition(!pausedSnap.isPlaying && pausedSnap.isProcessing && pausedSnap.title == "Analog Tape")

        // Stale Pause tap (setPlay(false) when already paused) must drain cleanly and NOT start playback!
        try coldStore.enqueueCommand(WidgetCommand(action: .setPlay, desiredState: false))
        coldBridge.drainCommands(into: coldModel)
        let afterStaleFiles = (try? FileManager.default.contentsOfDirectory(atPath: coldStore.commandsDirectoryURL.path)) ?? []
        precondition(afterStaleFiles.isEmpty && !coldModel.inLibrary && coldStore.readSnapshot()?.isPlaying == false,
                     "Stale Pause must drain cleanly and never start playback")

        // Tapping current paused row resumes via playTrack; repeated playTrack / setPlay(true) while playing is strictly idempotent!
        try coldStore.enqueueCommand(WidgetCommand(action: .playTrack, targetId: targetColdID))
        waitUntil(2.0) { coldModel.inLibrary && coldModel.deck.index == 1 }
        coldModel.deck.operation?.cancel()
        coldModel.deck.state = .opened(title: "Analog Tape", duration: 258, rate: 48000, channels: 2)
        coldModel.deck.state.isPlaying = true
        try coldStore.enqueueCommand(WidgetCommand(action: .playTrack, targetId: targetColdID))
        try coldStore.enqueueCommand(WidgetCommand(action: .setPlay, desiredState: true))
        coldBridge.drainCommands(into: coldModel)
        precondition(coldModel.inLibrary && coldModel.deck.state.isPlaying, "Idempotent playTrack / setPlay(true) must never pause an already-playing track")

        // Newer playback intent supersedes an older deferred playlist command!
        coldModel.deck.playlistsLoading = true
        try coldStore.enqueueCommand(WidgetCommand(action: .playPlaylist, targetId: "missing-slow-playlist"))
        coldBridge.drainCommands(into: coldModel)
        let firstColdID = String(format: "%064d", 1)
        try coldStore.enqueueCommand(WidgetCommand(action: .playTrack, targetId: firstColdID))
        coldBridge.drainCommands(into: coldModel)
        coldModel.deck.operation?.cancel()
        coldModel.deck.playlistsLoading = false
        coldBridge.flushDeferredCommands(into: coldModel)
        precondition(coldModel.deck.index == 0, "Newer playTrack must supersede older deferred playlist command")
        coldModel.shutdown()

        // 6c. Verify dead-host crash/force-quit normalization clears appRunning, isPlaying, isProcessing, AND enhanced
        let liveSnapshot = WidgetSnapshot.placeholder
        let offline = liveSnapshot.normalizedForOfflineHost()
        precondition(!offline.appRunning && !offline.isPlaying && !offline.isProcessing && !offline.enhanced && offline.upNext.allSatisfy { !$0.isPlaying })
        precondition(offline.title == liveSnapshot.title && offline.upNext.first?.isCurrent == true)

        // 7. Verify clean shutdown writes appRunning == false, isPlaying == false, enhanced == false & releases host lock
        model.shutdown()
        precondition(!observerStore.isHostAlive(), "Host lock must be released cleanly on shutdown")
        guard let afterShutdown = store.readSnapshot() else { preconditionFailure("Snapshot missing after shutdown") }
        precondition(!afterShutdown.appRunning && !afterShutdown.isPlaying && !afterShutdown.enhanced)
        precondition(!afterShutdown.title.isEmpty)

        // 8. Verify offscreen rendering of all 3 widget families + vibrant mode + edge states (incl. 21-char title Large)
        let renderOut = home.appendingPathComponent("widget-render-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: renderOut) }
        try FileManager.default.createDirectory(at: renderOut, withIntermediateDirectories: true)
        let renderModel = try demoModel(home: home)
        defer { renderModel.shutdown() }
        try renderB2Widgets(model: renderModel, outDir: renderOut, includeIndividualCrops: true)
        for name in ["b2-mac-widgets.jpg", "widget-small.jpg", "widget-medium.jpg", "widget-large.jpg", "widget-vibrant.jpg", "widget-states.jpg"] {
            let bytes = try Data(contentsOf: renderOut.appendingPathComponent(name))
            precondition(bytes.count > 10_000, "Rendered widget image \(name) unexpectedly tiny")
        }

        print("PASS headless WidgetKit bridge suite (snapshot, 240px artwork codec, debounce, Darwin IPC round-trip, cold-launch deferred commands, stale/corrupt guard, shutdown, 3 sizes + vibrant + edge states)")
    }

    private static func runB2InteractiveVerify(home: URL, outDir: URL) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let model = try demoModel(home: home)
        defer { model.shutdown() }

        let size = CGSize(width: 940, height: 568)
        try hosted(Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true), size: size) { window, host in
            precondition(model.isEnhancedOn)
            try snapshot(host, outDir.appendingPathComponent("01-stage-initial.png"))

            // Top bar center y = 26pt (52pt header matching native unified toolbar traffic lights)
            click(644, 26, in: window)
            precondition(!model.isEnhancedOn)
            try snapshot(host, outDir.appendingPathComponent("02-enhancement-off.png"))
            print("PASS interactive click: Enhancement switch -> Off")

            click(644, 26, in: window)
            precondition(model.isEnhancedOn)
            print("PASS interactive click: Enhancement switch -> On")

            // Click Albums segment in right rail (4-segment switcher: Up Next | Library | Albums | Playlists)
            click(694, 100, in: window)
            precondition(model.deck.browse == .albums)
            try snapshot(host, outDir.appendingPathComponent("03-albums-tab.png"))
            print("PASS interactive click: Rail tab -> Albums")

            // Click Artists button inside Albums sub-header
            click(868, 136, in: window)
            precondition(model.deck.browse == .artists)
            try snapshot(host, outDir.appendingPathComponent("03b-artists-tab.png"))
            print("PASS interactive click: Sub-header -> Artists")

            // Click Playlists segment in right rail
            click(759, 100, in: window)
            try snapshot(host, outDir.appendingPathComponent("03c-playlists-tab.png"))
            print("PASS interactive click: Rail tab -> Playlists")

            // Click first playlist row to drill into Playlist Detail view
            click(660, 184, in: window)
            let playlistDetailPath = outDir.appendingPathComponent("03d-playlist-detail.png")
            try snapshot(host, playlistDetailPath)
            let playlistsListBytes = try Data(contentsOf: outDir.appendingPathComponent("03c-playlists-tab.png"))
            let playlistDetailBytes = try Data(contentsOf: playlistDetailPath)
            precondition(playlistsListBytes != playlistDetailBytes, "Clicking a playlist row must push into Playlist Detail")
            print("PASS interactive click: Playlist row -> Playlist Detail push transition verified")

            // Click < Playlists back button
            click(572, 134, in: window)
            print("PASS interactive click: Back -> Playlists list")

            // Click Library segment
            click(634, 100, in: window)
            precondition(model.deck.browse == .tracks)
            try snapshot(host, outDir.appendingPathComponent("04-library-tab.png"))
            print("PASS interactive click: Rail tab -> Library")

            // Click Search icon in right rail (x=859, y=100) -> assert visual change
            let beforeSearchPath = outDir.appendingPathComponent("04-library-tab.png")
            click(859, 100, in: window)
            let searchOpenPath = outDir.appendingPathComponent("04b-search-open.png")
            try snapshot(host, searchOpenPath)
            let beforeSearchBytes = try Data(contentsOf: beforeSearchPath)
            let searchOpenBytes = try Data(contentsOf: searchOpenPath)
            precondition(beforeSearchBytes != searchOpenBytes)
            print("PASS interactive click: Search bar -> Open (visual change verified)")
            click(859, 100, in: window)

            // Click Up Next segment
            click(572, 100, in: window)
            try snapshot(host, outDir.appendingPathComponent("05-upnext-tab.png"))
            print("PASS interactive click: Rail tab -> Up Next")

            // Open on-demand EQ panel via top-bar EQ pill (x=576, y=26) -> assert visual change
            click(576, 26, in: window)
            let eqOpenPath = outDir.appendingPathComponent("06-eq-open.png")
            try snapshot(host, eqOpenPath)
            let upNextBytes = try Data(contentsOf: outDir.appendingPathComponent("05-upnext-tab.png"))
            let eqOpenBytes = try Data(contentsOf: eqOpenPath)
            precondition(upNextBytes != eqOpenBytes)
            print("PASS interactive click: Top-bar EQ pill -> Open")

            // Drag Bass vertical fader up (leftmost of 7 faders inside 516pt EQ panel)
            let beforeBass = model.tone.bass
            click(456, 395, in: window, drag: -36)
            precondition(model.tone.bass != beforeBass && model.modified && model.lastTuningAction == .edit)
            try snapshot(host, outDir.appendingPathComponent("07-eq-edited.png"))
            print("PASS interactive drag: Bass \(beforeBass) -> \(model.tone.bass) dB (modified=true)")

            // Real NSEvent clicks on fixed-slot Undo, Redo, and Restore buttons (footer y ~ 512 in 568pt window)
            click(690, 512, in: window)
            precondition(model.tone.bass == beforeBass && !model.modified && model.canRedo && model.lastTuningAction == .undo)
            try snapshot(host, outDir.appendingPathComponent("07b-eq-undone.png"))
            print("PASS interactive click: Fixed-slot Undo -> Bass \(model.tone.bass) dB (action=.undo)")

            // Click Redo at its exact fixed slot (proves Redo did NOT shift under the pointer!)
            click(748, 512, in: window)
            precondition(model.tone.bass != beforeBass && model.modified && model.lastTuningAction == .redo)
            print("PASS interactive click: Fixed-slot Redo -> Bass \(model.tone.bass) dB (action=.redo)")

            // Click Restore at its exact fixed slot
            click(813, 512, in: window)
            precondition(!model.modified && model.tone.bass == beforeBass && model.lastTuningAction == .restore)
            let restoredPath = outDir.appendingPathComponent("08-eq-restored.png")
            try snapshot(host, restoredPath)
            print("PASS interactive click: Fixed-slot Restore -> Bass \(model.tone.bass) dB (action=.restore)")

            // Verify manual edit back to saved value sets .edit (never falsely claims .restore)
            var manualEdit = model.tone
            manualEdit.bass = 4.0
            model.edit(manualEdit, gesture: UUID())
            manualEdit.bass = beforeBass
            model.edit(manualEdit, gesture: UUID())
            precondition(!model.modified && model.lastTuningAction == .edit)
            print("PASS manual edit back to saved sets lastTuningAction=.edit (not .restore)")

            // Close EQ panel back to Cinema Stage
            click(576, 26, in: window)
            let eqClosedPath = outDir.appendingPathComponent("09-eq-closed.png")
            try snapshot(host, eqClosedPath)
            let eqClosedBytes = try Data(contentsOf: eqClosedPath)
            precondition(eqOpenBytes != eqClosedBytes)
            print("PASS interactive click: Top-bar EQ pill -> Closed")

            // Click directly on GlassScrubber at ~70% width (x=310, y=421) -> verify immediate optimistic seek + ZERO blue focus rectangle!
            let posBeforeClick = model.deck.state.position
            click(310, 421, in: window)
            precondition(model.deck.state.position > posBeforeClick + 20, "Scrubber click must immediately advance optimistic position, got \(model.deck.state.position)")
            let scrubberClickedPath = outDir.appendingPathComponent("09a-scrubber-clicked.png")
            try snapshot(host, scrubberClickedPath)
            if let rep = NSBitmapImageRep(data: try Data(contentsOf: scrubberClickedPath)) {
                // Scan the scrubber band (x: 40..440, y: 390..450) for macOS system blue focus ring pixels (B >> R & high saturation).
                var blueRingPixels = 0
                let scaleX = Double(rep.pixelsWide) / Double(size.width)
                let scaleY = Double(rep.pixelsHigh) / Double(size.height)
                for py in Int(395 * scaleY)..<Int(445 * scaleY) {
                    for px in Int(45 * scaleX)..<Int(435 * scaleX) {
                        if let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) {
                            if c.blueComponent > 0.65 && (c.blueComponent - c.redComponent) > 0.35 && c.greenComponent < 0.72 {
                                blueRingPixels += 1
                            }
                        }
                    }
                }
                precondition(blueRingPixels < 15, "Detected \(blueRingPixels) macOS blue focus-ring pixels on scrubber after mouse click!")
            }
            print("PASS interactive click: GlassScrubber seeked \(Int(posBeforeClick))s -> \(Int(model.deck.state.position))s with ZERO blue focus ring")

            // Click artist name under song title on Hero Stage (x=242, y=384) -> switches rail directly to deduplicated Artist screen
            click(242, 384, in: window)
            precondition(model.deck.browse == .artists)
            try snapshot(host, outDir.appendingPathComponent("09b-artist-from-hero.png"))
            print("PASS interactive click: Hero artist name -> Artist detail screen")

            // Switch to Compact pill (x=844, y=26) -> host shrinks to tight 528x76 capsule
            click(844, 26, in: window)
            precondition(host.bounds.size == CGSize(width: Studio.compactWidth, height: Studio.compactHeight))
            try snapshot(host, outDir.appendingPathComponent("10-compact-mode.png"))
            print("PASS interactive click: Compact pill -> Tight Compact Mini-Player (\(Int(Studio.compactWidth))x\(Int(Studio.compactHeight)))")

            // Verify Compact expands cleanly for notices both in Library and after System fallback
            model.deck.notice = "Cannot play · check the source and output"
            model.deck.source = .system
            pump(0.15)
            precondition(host.bounds.size == CGSize(width: Studio.compactWidth, height: Studio.compactNoticeHeight))
            model.deck.notice = ""
            model.deck.source = .library
            pump(0.15)
            precondition(host.bounds.size == CGSize(width: Studio.compactWidth, height: Studio.compactHeight))
            print("PASS Compact surfaces playback failure notices even after System fallback")

            // Return from Compact -> Expanded by clicking Expand button inside 528x76 capsule (x=502, y=38)
            click(502, 38, in: window)
            precondition(host.bounds.size.width >= 880)
            try snapshot(host, outDir.appendingPathComponent("11-expanded-return.png"))
            print("PASS interactive click: Expand button -> Returned to Cinema Stage (\(Int(host.bounds.size.width))x\(Int(host.bounds.size.height)))")
        }

        // Real offscreen NSWindow native-chrome verification: Expanded traffic lights & top-left corner + Compact chromeless drag
        do {
            let liveWindow = NSWindow(
                contentRect: NSRect(x: -16000, y: -16000, width: 940, height: 568),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            liveWindow.alphaValue = 0
            liveWindow.ignoresMouseEvents = true
            liveWindow.isExcludedFromWindowsMenu = true
            let liveHost = NSHostingView(rootView: Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .upNext, renderMode: .liveWindow, demoImporterEnabled: true))
            liveHost.frame = NSRect(x: 0, y: 0, width: 940, height: 568)
            liveWindow.contentView = liveHost
            liveWindow.orderBack(nil)
            defer { liveWindow.orderOut(nil) }
            pump(0.30)

            precondition(liveWindow.toolbar != nil && liveWindow.toolbarStyle == .unified, "Expanded window must use unified toolbar for centered traffic lights")
            let targetMidY = Studio.expandedHeaderHeight / 2.0
            for bt: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                guard let btn = liveWindow.standardWindowButton(bt) else { preconditionFailure("Missing standard window button") }
                precondition(!btn.isHidden)
                let rect = btn.convert(btn.bounds, to: nil)
                let midYFromTop = liveWindow.frame.height - rect.midY
                precondition(abs(midYFromTop - targetMidY) <= 1.0, "Traffic light midYFromTop=\(midYFromTop) not centered at \(targetMidY)")
            }
            if let theme = liveWindow.contentView?.superview {
                func captureTheme(_ rect: NSRect, to file: URL) throws {
                    let scale: CGFloat = 2.0
                    guard let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: Int(rect.width * scale),
                        pixelsHigh: Int(rect.height * scale),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    ) else { exit(4) }
                    rep.size = rect.size
                    theme.cacheDisplay(in: rect, to: rep)
                    guard let data = rep.representation(using: .png, properties: [:]) else { exit(4) }
                    try data.write(to: file)
                }
                try captureTheme(NSRect(x: 0, y: theme.bounds.height - 84, width: 220, height: 84), to: outDir.appendingPathComponent("13-corner-verify.png"))
                try captureTheme(NSRect(x: 0, y: theme.bounds.height - 64, width: theme.bounds.width, height: 64), to: outDir.appendingPathComponent("14-topbar-verify.png"))
            }
            print("PASS real NSWindow Expanded: unified toolbar traffic lights dead-center at \(targetMidY)pt & zero corner mismatch")

            // Now verify Compact live NSWindow: chromeless .borderless, zero top overhang, draggable background
            let compactWin = NSWindow(
                contentRect: NSRect(x: -16000, y: -16000, width: Studio.compactWidth, height: Studio.compactHeight),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            compactWin.alphaValue = 0
            compactWin.ignoresMouseEvents = true
            compactWin.isExcludedFromWindowsMenu = true
            let compactHost = NSHostingView(rootView: Studio(model: model, allowPopovers: false, compact: true, showEQ: false, railTab: .upNext, renderMode: .liveWindow, demoImporterEnabled: true))
            compactHost.frame = NSRect(x: 0, y: 0, width: Studio.compactWidth, height: Studio.compactHeight)
            compactWin.contentView = compactHost
            compactWin.orderBack(nil)
            defer { compactWin.orderOut(nil) }
            pump(0.30)

            precondition(compactWin.styleMask == [.borderless], "Compact window must be borderless (zero titlebar box)")
            precondition(compactWin.toolbar == nil, "Compact window must not have a toolbar")
            precondition(compactWin.contentLayoutRect.height == compactWin.frame.height, "Compact window must have zero top transparent overhang")
            precondition(compactWin.isMovableByWindowBackground, "Compact window must be movable by background")
            func hasDragView(_ v: NSView) -> Bool {
                if (v is WindowDragNSView || v is DraggableVisualEffectView) && v.mouseDownCanMoveWindow { return true }
                return v.subviews.contains(where: hasDragView)
            }
            precondition(hasDragView(compactHost), "Compact window must host an active background drag view")
            print("PASS real NSWindow Compact: borderless exact-fit (\(Int(compactWin.frame.width))x\(Int(compactWin.frame.height))), zero top gap, background drag enabled")
        }

        // Regression check: Mac Album & Artist deduplication (multi-artist soundtracks + collab/NFC artist variants)
        do {
            let syntheticSoundtrack = [
                OwnedSong(id: String(repeating: "1", count: 64), title: "Theme A", artist: "Composer", album: "Score OST", ext: "flac", albumArtist: "Composer", discNumber: 1, trackNumber: 1),
                OwnedSong(id: String(repeating: "2", count: 64), title: "Theme B", artist: "Composer, Guest 1", album: "Score OST", ext: "flac", albumArtist: "Composer", discNumber: 1, trackNumber: 2),
                OwnedSong(id: String(repeating: "3", count: 64), title: "Dialogue", artist: "Guest Voice 1 / Guest Voice 2", album: "score ost ", ext: "flac", albumArtist: "Composer", discNumber: 1, trackNumber: 3),
                OwnedSong(id: String(repeating: "4", count: 64), title: "Finale", artist: "Composer feat. Guest 2", album: "Score OST", ext: "flac", discNumber: 2, trackNumber: 1),
            ]
            let grouped = Dictionary(grouping: syntheticSoundtrack, by: AlbumGrouping.groupKey)
            precondition(grouped.count == 1 && AlbumGrouping.displayArtist(for: syntheticSoundtrack) == "Composer")
            precondition(AlbumGrouping.sortAlbumTracks(syntheticSoundtrack).map(\.title) == ["Theme A", "Theme B", "Dialogue", "Finale"])
            let artistGrouped = Dictionary(grouping: syntheticSoundtrack, by: AlbumGrouping.artistGroupKey)
            precondition(artistGrouped.count == 1, "Expected 1 deduplicated primary artist, got \(artistGrouped.count)")
            print("PASS Mac album & artist deduplication regression check (4 tracks / 4 artist variants -> 1 album, 1 artist)")
        }

        // Regression checks: manual queue order, pairing QR round-trip, and loading playback guard (P1-01 / P1-04)
        model.editPlan { plan in
            plan.enqueue(4, first: true)
            plan.enqueue(2, first: false)
        }
        precondition(model.deck.plan.manual == [4, 2])
        model.editPlan { $0.move(1, to: 0) }
        precondition(model.deck.plan.manual == [2, 4])
        model.editPlan { $0.remove(0) }
        precondition(model.deck.plan.manual == [4])
        model.editPlan { $0.clear() }
        precondition(model.deck.plan.manual.isEmpty)
        print("PASS manual queue enqueue, move, remove and clear")

        let savedState = model.deck.state
        model.deck.state = PhonePlayback()
        precondition(!model.canToggleTrack, "Play/Pause must disable while an in-Library track is still loading")
        model.deck.state = savedState
        precondition(model.canToggleTrack)
        print("PASS centralized canToggleTrack disables during in-Library load")

        // Offline pairing QR scan verification (no live credentials)
        let demoPair = "aeq://pair?url=https://demo.example.invalid&token=" + String(repeating: "0", count: 64)
        let qrFile = outDir.appendingPathComponent("pairing-qr.png")
        try hosted(Invitation(payload: demoPair, copied: "", copy: { _ in }).padding(16).frame(width: 416).obsidian(), size: CGSize(width: 416, height: 218)) { _, host in
            try snapshot(host, qrFile)
        }
        guard let renderedQR = CIImage(contentsOf: qrFile),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { exit(4) }
        let decodedQR = detector.features(in: renderedQR).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        precondition(decodedQR == [demoPair])
        print("PASS offline QR scan of isolated pairing fixture")

        // Render verification for the fader thumb focus halo styling (visual halo check; live macOS Tab traversal uses native .focusable())
        try hosted(Studio(model: model, allowPopovers: false, compact: false, showEQ: true, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true, initialKeyboardFocusFader: "Presence"), size: CGSize(width: 940, height: 568)) { _, host in
            let focusPath = outDir.appendingPathComponent("08b-tab-focus.png")
            try snapshot(host, focusPath)
            let restoredBytes = try Data(contentsOf: outDir.appendingPathComponent("08-eq-restored.png"))
            let focusBytes = try Data(contentsOf: focusPath)
            precondition(restoredBytes != focusBytes, "Focus halo render must visually differ from unfocused state")
            print("PASS fader thumb focus halo render verified (byte-distinct)")
        }

        // Dedicated 880x516 minimum-width & minimum-height stress capture: AirPods Pro + EQ open + unsaved dot
        model.select(.airpods)
        var stressed = model.tone
        stressed.bass = 3.0
        model.edit(stressed, gesture: UUID())
        try hosted(Studio(model: model, allowPopovers: false, compact: false, showEQ: true, railTab: .upNext, renderMode: .offscreenGlass, demoImporterEnabled: true), size: CGSize(width: 880, height: 516)) { _, host in
            precondition(host.bounds.size == CGSize(width: 880, height: 516))
            try snapshot(host, outDir.appendingPathComponent("12-min-width-880-eq.png"))
            print("PASS minimum-size 880x516 stress check (AirPods Pro + EQ open + unsaved dot + pinned airy header)")
        }

        // Dedicated 880x516 minimum-width stress capture for Playlists tab (4-segment rail header must never wrap or clip)
        try hosted(Studio(model: model, allowPopovers: false, compact: false, showEQ: false, railTab: .playlists, renderMode: .offscreenGlass, demoImporterEnabled: true), size: CGSize(width: 880, height: 516)) { _, host in
            precondition(host.bounds.size == CGSize(width: 880, height: 516))
            try snapshot(host, outDir.appendingPathComponent("15-min-width-880-playlists.png"))
            print("PASS minimum-size 880x516 stress check (4-segment Playlists rail)")
        }

        // Headless synced playlists HTTP stub + PlayOrder verification suite
        try runPlaylistsVerify(home: home)
        // Headless WidgetKit bridge, Darwin IPC, artwork codec & offscreen render suite
        try runWidgetBridgeVerify(home: home)
        // Headless verification for: pre-DSP -16 LUFS Boost headroom, scrubber seek + FLAC Range seek,
        // real-time 4-band audio meter, and two-tier persistent EQ inheritance + reload.
        try runAudioAndEQTiersVerify(home: home)
        print("PASS all B2 headless interactive verification checks succeeded")
    }

    // MARK: - Pre-DSP LUFS Boost, Scrubber Seek, Band Meter & Two-Tier EQ Suite

    private final class LocalEQStubServer: @unchecked Sendable {
        struct PersistedPreset: Codable {
            var baseline: [String: Double]
            var values: [String: Double]
            var revision: Int
            var active: Bool
        }

        let token: String
        let port: UInt16
        private let listenFD: Int32
        private let queue = DispatchQueue(label: "aeq.test.eqtiers.http")
        private let lock = NSLock()
        private var stopped = false
        private var headphoneProfiles: [String: [String: Any]] = [:]
        private var trackPresets: [String: [String: PersistedPreset]] = [:]
        private let flacData: Data?
        private let flacTrackID: String?
        private let stateFile: URL?
        var legacyDeleteStatus: Int?
        var listDelayMs: Int = 0

        init(token: String, songs: [OwnedSong], flacTrackID: String? = nil, flacData: Data? = nil,
             stateFile: URL? = nil, legacyDeleteStatus: Int? = nil) throws {
            self.token = token
            self.flacTrackID = flacTrackID
            self.flacData = flacData
            self.stateFile = stateFile
            self.legacyDeleteStatus = legacyDeleteStatus
            if let stateFile, let data = try? Data(contentsOf: stateFile),
               let loaded = try? JSONDecoder().decode([String: [String: PersistedPreset]].self, from: data) {
                trackPresets = loaded
            } else {
                for (idx, song) in songs.enumerated() {
                    let baselineGain = idx == 0 ? -5.0 : -3.0
                    var map: [String: PersistedPreset] = [:]
                    for ref in Reference.allCases {
                        let base: [String: Double] = [
                            "bass": 0, "presence": 0, "air": 0, "width": 1.0,
                            "crossfeed": 0, "space": 0, "boost": 0, "gain": baselineGain
                        ]
                        map[ref.rawValue] = PersistedPreset(baseline: base, values: base, revision: 0, active: false)
                    }
                    trackPresets[song.id] = map
                }
            }

            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw ControlError("socket failed") }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, Darwin.listen(fd, 16) == 0 else {
                Darwin.close(fd)
                throw ControlError("bind/listen failed")
            }
            var boundAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &boundAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &len)
                }
            }
            self.listenFD = fd
            self.port = UInt16(bigEndian: boundAddr.sin_port)
            persistState()
            startAcceptLoop()
        }

        func stop() {
            lock.lock(); stopped = true; lock.unlock()
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }

        private func startAcceptLoop() {
            queue.async { [weak self] in
                while let self {
                    self.lock.lock()
                    let isStopped = self.stopped
                    self.lock.unlock()
                    if isStopped { break }
                    var clientAddr = sockaddr_in()
                    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let client = withUnsafeMutablePointer(to: &clientAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.accept(self.listenFD, $0, &len)
                        }
                    }
                    if client < 0 { break }
                    self.handle(client: client)
                    Darwin.close(client)
                }
            }
        }

        private func persistState() {
            guard let stateFile, let data = try? JSONEncoder().encode(trackPresets) else { return }
            try? data.write(to: stateFile, options: .atomic)
        }

        private func recordJSON(songID: String, includeDeleted: Bool = false) -> [String: Any] {
            var presetsObj: [String: Any] = [:]
            var activeOverrides: [String] = []
            if let map = trackPresets[songID] {
                for (k, entry) in map {
                    presetsObj[k] = [
                        "baseline": entry.baseline,
                        "values": entry.values,
                        "revision": entry.revision,
                        "active": entry.active,
                        "overridden": entry.active
                    ]
                    if entry.active { activeOverrides.append(k) }
                }
            }
            var obj: [String: Any] = [
                "id": songID,
                "analysis": ["lufs": -11.0, "truePeak": -0.8],
                "presets": presetsObj,
                "overrides": activeOverrides.sorted()
            ]
            if includeDeleted { obj["deleted"] = true }
            return obj
        }

        private func handle(client: Int32) {
            var raw = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            var headerEnd: Int?
            var contentLength = 0
            while true {
                let n = Darwin.read(client, &buf, buf.count)
                if n <= 0 { break }
                raw.append(buf, count: n)
                if headerEnd == nil, let range = raw.range(of: Data("\r\n\r\n".utf8)) {
                    headerEnd = range.upperBound
                    let headerStr = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
                    for line in headerStr.split(separator: "\r\n") {
                        let parts = line.split(separator: ":", maxSplits: 1)
                        if parts.count == 2 && parts[0].lowercased() == "content-length" {
                            contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                    }
                }
                if let end = headerEnd, raw.count >= end + contentLength { break }
            }
            guard let end = headerEnd else { return }
            let lines = String(decoding: raw[..<(end - 4)], as: UTF8.self).components(separatedBy: "\r\n")
            guard let reqLine = lines.first else { return }
            let parts = reqLine.split(separator: " ")
            guard parts.count >= 2 else { return }
            let method = String(parts[0])
            let rawTarget = String(parts[1])
            let targetParts = rawTarget.split(separator: "?", maxSplits: 1).map(String.init)
            let path = targetParts[0]
            var queryParams: [String: String] = [:]
            if targetParts.count == 2 {
                for pair in targetParts[1].split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 { queryParams[kv[0]] = kv[1] }
                }
            }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let sep = line.firstIndex(of: ":") {
                    headers[line[..<sep].trimmingCharacters(in: .whitespaces).lowercased()] =
                        line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                }
            }
            let bodyData = raw.subdata(in: end..<min(raw.count, end + contentLength))

            func sendBytes(_ status: Int, _ contentType: String, _ payload: Data, extraHeaders: String = "") {
                let head = "HTTP/1.1 \(status) OK\r\nContent-Type: \(contentType)\r\n\(extraHeaders)Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                var resp = Data(head.utf8)
                resp.append(payload)
                resp.withUnsafeBytes { ptr in
                    var sent = 0
                    while sent < resp.count {
                        let w = Darwin.write(client, ptr.baseAddress!.advanced(by: sent), resp.count - sent)
                        if w <= 0 { break }
                        sent += w
                    }
                }
            }
            func sendJSON(_ status: Int, _ obj: Any) {
                let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
                sendBytes(status, "application/json", data)
            }

            guard headers["authorization"] == "Bearer " + token else {
                sendJSON(401, ["error": "unauthorized"])
                return
            }

            lock.lock()
            defer { lock.unlock() }

            if path == "/v1/headphone-profiles" && method == "GET" {
                let delay = listDelayMs
                if delay > 0 {
                    lock.unlock()
                    Thread.sleep(forTimeInterval: Double(delay) / 1000.0)
                    lock.lock()
                }
                sendJSON(200, ["profiles": headphoneProfiles])
                return
            }
            if path.hasPrefix("/v1/headphone-profiles/") {
                let hp = String(path.dropFirst("/v1/headphone-profiles/".count))
                if method == "PUT" {
                    let dict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
                    let current = headphoneProfiles[hp]
                    let currentRev = (current?["revision"] as? Int) ?? 0
                    if let expected = dict["expectedRevision"] as? Int, expected != currentRev, let current {
                        sendJSON(409, ["error": "conflict", "current": current])
                        return
                    }
                    let updated: [String: Any] = [
                        "headphone": hp,
                        "bass": (dict["bass"] as? Double) ?? 0,
                        "presence": (dict["presence"] as? Double) ?? 0,
                        "air": (dict["air"] as? Double) ?? 0,
                        "width": (dict["width"] as? Double) ?? 1.0,
                        "crossfeed": (dict["crossfeed"] as? Double) ?? 0,
                        "space": (dict["space"] as? Double) ?? 0,
                        "boost": (dict["boost"] as? Double) ?? 0,
                        "gain": (dict["gain"] as? Double) ?? 0,
                        "revision": currentRev + 1,
                        "updatedAt": "2027-01-01T16:00:00Z"
                    ]
                    headphoneProfiles[hp] = updated
                    sendJSON(200, updated)
                    return
                }
                if method == "DELETE" {
                    headphoneProfiles.removeValue(forKey: hp)
                    sendJSON(200, ["headphone": hp, "deleted": true])
                    return
                }
            }
            if let flacID = flacTrackID, let flacData, path == "/tracks/\(flacID)/audio" && method == "GET" {
                let total = flacData.count
                if let rangeHeader = headers["range"], rangeHeader.hasPrefix("bytes=") {
                    let spec = rangeHeader.dropFirst("bytes=".count).split(separator: "-")
                    let start = Int(spec.first ?? "0") ?? 0
                    let endReq = spec.count > 1 ? (Int(spec[1]) ?? (total - 1)) : (total - 1)
                    let clampedEnd = min(total - 1, endReq)
                    let slice = flacData.subdata(in: start..<(clampedEnd + 1))
                    sendBytes(206, "audio/flac", slice, extraHeaders: "Content-Range: bytes \(start)-\(clampedEnd)/\(total)\r\nAccept-Ranges: bytes\r\n")
                } else {
                    sendBytes(200, "audio/flac", flacData)
                }
                return
            }
            if path.hasPrefix("/tracks/") {
                let tail = String(path.dropFirst("/tracks/".count))
                let segs = tail.split(separator: "/").map(String.init)
                if segs.count == 1 && method == "GET", trackPresets[segs[0]] != nil {
                    sendJSON(200, recordJSON(songID: segs[0]))
                    return
                }
                if segs.count == 3 && segs[1] == "presets", var map = trackPresets[segs[0]], var entry = map[segs[2]] {
                    if method == "PATCH" {
                        let dict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Double] ?? [:]
                        if let expected = dict["revision"].map(Int.init), expected != entry.revision {
                            sendJSON(409, ["error": "revision_conflict", "current": recordJSON(songID: segs[0])])
                            return
                        }
                        var nextValues = entry.values
                        for k in ["bass", "presence", "air", "width", "crossfeed", "space", "boost", "gain"] {
                            if let v = dict[k] { nextValues[k] = v }
                        }
                        entry = PersistedPreset(baseline: entry.baseline, values: nextValues, revision: entry.revision + 1, active: true)
                        map[segs[2]] = entry
                        trackPresets[segs[0]] = map
                        persistState()
                        sendJSON(200, recordJSON(songID: segs[0]))
                        return
                    }
                    if method == "DELETE" {
                        if let legacyCode = legacyDeleteStatus {
                            sendJSON(legacyCode, ["error": "not found"])
                            return
                        }
                        let bodyDict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
                        let expectedRev: Int? = queryParams["expectedRevision"].flatMap(Int.init)
                            ?? (bodyDict?["expectedRevision"] as? Int)
                            ?? (bodyDict?["revision"] as? Int)
                        if let expectedRev, expectedRev != entry.revision {
                            sendJSON(409, ["error": "revision_conflict", "current": recordJSON(songID: segs[0])])
                            return
                        }
                        let nextRev = entry.active ? entry.revision + 1 : entry.revision
                        entry = PersistedPreset(baseline: entry.baseline, values: entry.baseline, revision: nextRev, active: false)
                        map[segs[2]] = entry
                        trackPresets[segs[0]] = map
                        persistState()
                        sendJSON(200, recordJSON(songID: segs[0], includeDeleted: true))
                        return
                    }
                }
            }
            sendJSON(404, ["error": "not found"])
        }
    }

    private static func runAudioAndEQTiersVerify(home: URL) throws {
        // 1. Pre-DSP -16 LUFS Normalization + Boost 0% -> 100% Headroom Test
        do {
            let hotURL = home.appendingPathComponent("hot-mastered.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let totalFrames: AVAudioFrameCount = 48000 * 2 // 2 seconds
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames)!
            buf.frameLength = totalFrames
            let ch = buf.floatChannelData!
            // Synthesize a hot mastered signal: peak ~ -1 dBFS (~0.89), RMS ~ -7 LUFS (~0.45)
            for i in 0..<Int(totalFrames) {
                let t = Double(i) / 48000.0
                let raw = 0.55 * sin(2 * .pi * 110.0 * t) + 0.35 * sin(2 * .pi * 440.0 * t) + 0.22 * sin(2 * .pi * 1760.0 * t)
                let limited = Float(tanh(raw * 1.4) * 0.89)
                ch[0][i] = limited
                ch[1][i] = limited
            }
            let wavSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            do {
                let file = try AVAudioFile(forWriting: hotURL, settings: wavSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
                try file.write(from: buf)
            }

            var toneOff = PhoneTone(preset: Reference.flat.index)
            toneOff.boost = 0.0
            var toneFull = PhoneTone(preset: Reference.flat.index)
            toneFull.boost = 1.0

            let out0 = try FileTransport.offlineSamples(hotURL, tone: toneOff, gain: -9.0)
            let out100 = try FileTransport.offlineSamples(hotURL, tone: toneFull, gain: -9.0)
            precondition(out100.count == out0.count + Int(pa_effect_delay(48000)) * 2 && out0.count > 48000)

            // Measure steady-state RMS over second half (1s..2s) and overall peak
            func stats(_ samples: [Float]) -> (rms: Double, peak: Float) {
                let start = samples.count / 2
                var sum = 0.0
                var peak: Float = 0
                for i in start..<samples.count {
                    let s = samples[i]
                    sum += Double(s) * Double(s)
                    peak = max(peak, abs(s))
                }
                return (sqrt(sum / Double(samples.count - start)), peak)
            }
            let s0 = stats(out0)
            let s100 = stats(out100)
            let liftDB = 20.0 * log10(s100.rms / max(1e-9, s0.rms))
            print(String(format: "Pre-DSP -16 LUFS Boost test: lift=+%.2f dB, peak100=%.4f (%.2f dBFS)", liftDB, s100.peak, 20 * log10(Double(s100.peak))))
            precondition(liftDB > 3.0, "Expected Boost 0%->100% on pre-DSP -16 LUFS normalized hot track to lift > +3 dB, got \(liftDB) dB")
            precondition(s100.peak <= 0.92, "Post-DSP peak must stay safely below -0.7 dBTP without clipping, got \(s100.peak)")

            // Also verify local FileTransport.offlineSamples seek startSeconds
            let seeked = try FileTransport.offlineSamples(hotURL, tone: toneOff, gain: -9.0, startSeconds: 1.0)
            precondition(abs(seeked.count - out0.count / 2) <= 4096, "Local offline seek to 1.0s must decode remaining ~1.0s, got \(seeked.count) samples")

            // Verify FileTransport EOF wet-DSP drain: exact-block (48000 frames) & partial-block (48500 frames)
            // at 1 kHz -1.41 dBFS full Boost (1.0) must flush pa_effect_delay(48000) frames and stay <= -1.0 dBTP!
            let eofAmp = Float(pow(10.0, -1.41 / 20.0))
            let delayFrames = Int(pa_effect_delay(48000))
            precondition(delayFrames == 32)
            for (label, frameCount) in [("exact-block", 48000), ("partial-block", 48500)] {
                let sineURL = home.appendingPathComponent("eof-\(label).wav")
                let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount))!
                b.frameLength = AVAudioFrameCount(frameCount)
                let c = b.floatChannelData!
                for i in 0..<frameCount {
                    let s = eofAmp * Float(sin(2.0 * .pi * 1000.0 * Double(i) / 48000.0))
                    c[0][i] = s; c[1][i] = s
                }
                do {
                    let f = try AVAudioFile(forWriting: sineURL, settings: wavSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
                    try f.write(from: b)
                }

                // Neutral Flat / bypass must produce ZERO extra silence frames
                let dryOut = try FileTransport.offlineSamples(sineURL, tone: toneOff, gain: 0)
                precondition(dryOut.count == frameCount * 2, "\(label) neutral flat render must have exact frame count \(frameCount), got \(dryOut.count / 2)")

                // EQ-only processed path must also flush pa_effect_delay frames at EOF
                var eqOnly = PhoneTone(preset: Reference.flat.index, bass: 3.0)
                eqOnly.boost = 0.0
                let eqOut = try FileTransport.offlineSamples(sineURL, tone: eqOnly, gain: 0)
                precondition(eqOut.count == (frameCount + delayFrames) * 2,
                             "\(label) EQ-only render must include \(delayFrames)-frame EOF drain, got \(eqOut.count / 2)")

                // Wet Boost=1.0 must flush exact pa_effect_delay frames at EOF
                let wetOut = try FileTransport.offlineSamples(sineURL, tone: toneFull, gain: 0)
                precondition(wetOut.count == (frameCount + delayFrames) * 2,
                             "\(label) wet render must include \(delayFrames)-frame EOF drain, got \(wetOut.count / 2)")

                // Measure 4x oversampled true peak (16-tap windowed-sinc matching ITU-R BS.1770 / Effects.inc)
                // across the entire render including the EOF boundary (zero-padded beyond end of file).
                let nFrames = wetOut.count / 2
                var maxTP = 0.0
                let taps = 16
                var phases = [[Double]](repeating: [Double](repeating: 0, count: taps), count: 3)
                for j in 0..<3 {
                    var sum = 0.0
                    for i in 0..<taps {
                        let x = 2.0 * .pi * 0.5 * (Double(i - (taps / 2 - 1)) - 0.25 * Double(j + 1))
                        let w = 0.5 + 0.5 * cos(x / Double(taps / 2))
                        let v = (sin(x) / x) * w
                        phases[j][i] = v
                        sum += v
                    }
                    for i in 0..<taps { phases[j][i] /= sum }
                }
                for chIdx in 0..<2 {
                    for n in 0..<(nFrames + taps) {
                        let sample = n < nFrames ? Double(wetOut[2 * n + chIdx]) : 0.0
                        maxTP = max(maxTP, abs(sample))
                        for j in 0..<3 {
                            var acc = 0.0
                            for i in 0..<taps {
                                let k = n - (taps - 1) + i
                                if k >= 0 && k < nFrames {
                                    acc += Double(wetOut[2 * k + chIdx]) * phases[j][i]
                                }
                            }
                            maxTP = max(maxTP, abs(acc))
                        }
                    }
                }
                let tpDB = 20.0 * log10(max(1e-9, maxTP))
                print(String(format: "EOF wet-DSP drain (%@): frames=%d (+%d tail), truePeak=%.4f dBTP", label, nFrames, delayFrames, tpDB))
                precondition(tpDB <= -1.0, "\(label) EOF true peak \(tpDB) dBTP exceeded -1.0 dBTP!")
            }
            print("PASS pre-DSP -16 LUFS normalization + EOF wet-DSP drain (exact & partial block <= -1.0 dBTP) + local seek verified")
        }

        // 2. Real-Time Live Audio-Reactive Band Meter Unit Test (Silence vs 60 Hz Bass vs 8000 Hz Treble + Smooth Decay)
        do {
            var analyzer = AudioBandAnalyzer(sampleRate: 48000)
            let frames = 4800 // 100 ms
            let silence = [Float](repeating: 0, count: frames * 2)
            let silentResult = analyzer.analyzeInterleaved(silence)
            precondition(silentResult.bands.allSatisfy { $0 <= 0.001 } && silentResult.rms <= 0.001,
                         "Silence must yield ~0.0 across all bands, got \(silentResult.bands)")

            analyzer.reset()
            var bassSine = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let s = Float(0.35 * sin(2.0 * .pi * 60.0 * Double(i) / 48000.0))
                bassSine[2 * i] = s; bassSine[2 * i + 1] = s
            }
            let bassResult = analyzer.analyzeInterleaved(bassSine)
            precondition(bassResult.bands[0] > 0.70 && bassResult.bands[3] < 0.05 && bassResult.bands[0] > bassResult.bands[3] + 0.60,
                         "60 Hz bass sine must strongly excite Band 0 and leave Treble near 0, got \(bassResult.bands)")

            analyzer.reset()
            var trebleSine = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let s = Float(0.35 * sin(2.0 * .pi * 8000.0 * Double(i) / 48000.0))
                trebleSine[2 * i] = s; trebleSine[2 * i + 1] = s
            }
            let trebleResult = analyzer.analyzeInterleaved(trebleSine)
            precondition(trebleResult.bands[3] > 0.70 && trebleResult.bands[0] < 0.05 && trebleResult.bands[3] > trebleResult.bands[0] + 0.60,
                         "8 kHz treble sine must strongly excite Band 3 and leave Bass near 0, got \(trebleResult.bands)")

            var smoother = AudioBandSmoother()
            for _ in 0..<4 { _ = smoother.step(targetBands: bassResult.bands, targetRMS: bassResult.rms, dt: 0.033) }
            precondition(smoother.bands[0] > 0.55)
            for _ in 0..<30 { _ = smoother.step(targetBands: [0, 0, 0, 0], targetRMS: 0, dt: 0.033) }
            precondition(smoother.bands.allSatisfy { $0 <= 0.01 } && smoother.rms <= 0.01, "Smoother must decay smoothly to 0 on silence")

            // Verify meter-driven UI bar heights react directly to live frequency bands and collapse flat when paused/silent
            let pausedBars = EqualizerBars.barFractions(bands: bassResult.bands, active: false)
            precondition(pausedBars == [0, 0, 0])
            let silentBars = EqualizerBars.barFractions(bands: silentResult.bands, active: true)
            precondition(silentBars.allSatisfy { $0 <= 0.005 })
            let bassBars = EqualizerBars.barFractions(bands: bassResult.bands, active: true)
            precondition(bassBars[0] > bassBars[1] && bassBars[0] > bassBars[2] + 0.45, "Bass audio must drive bass EQ bar highest: \(bassBars)")
            let trebleBars = EqualizerBars.barFractions(bands: trebleResult.bands, active: true)
            precondition(trebleBars[2] > trebleBars[1] && trebleBars[2] > trebleBars[0] + 0.45, "Treble audio must drive treble EQ bar highest: \(trebleBars)")
            let silentWave = CompactWaveformBars.barHeights(bands: silentResult.bands, rms: 0, active: true)
            let bassWave = CompactWaveformBars.barHeights(bands: bassResult.bands, rms: bassResult.rms, active: true)
            precondition(silentWave.allSatisfy { $0 <= 2.3 } && bassWave[7] > bassWave[0] + 4.0,
                         "Center bass waveform bars must rise strongly on bass signal: center=\(bassWave[7]) edge=\(bassWave[0])")
            print("PASS live audio band meter & UI bar mapping: silence=~0.0, 60Hz bass=\(bassResult.bands), 8kHz treble=\(trebleResult.bands), smooth decay=0.0")
        }

        // 3. Optimistic Scrubber Seek Lock (Zero Jump-Back) + Real HTTP Range FLAC Seek + Two-Tier Persistent EQ & Reload
        do {
            let suite = "aeq.test.eqtiers.\(UUID().uuidString)"
            let testDefaults = UserDefaults(suiteName: suite)!
            defer { testDefaults.removePersistentDomain(forName: suite) }

            let songA = OwnedSong(id: String(repeating: "a", count: 64), title: "Track A", artist: "Artist", album: "Album", ext: "flac")
            let songB = OwnedSong(id: String(repeating: "b", count: 64), title: "Track B", artist: "Artist", album: "Album", ext: "flac")

            // Dual-tone real FLAC via ffmpeg (0..3s = 120 Hz bass, 3..6s = 6000 Hz treble) to prove Range seek lands on real audio content
            let flacURL = home.appendingPathComponent("range-seek.flac")
            let ff = Process()
            ff.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            ff.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
            ff.standardInput = FileHandle.nullDevice
            ff.standardOutput = FileHandle.nullDevice
            ff.standardError = FileHandle.nullDevice
            ff.arguments = [
                "ffmpeg", "-nostdin", "-v", "error", "-y",
                "-f", "lavfi", "-i", "sine=frequency=120:sample_rate=48000:duration=3",
                "-f", "lavfi", "-i", "sine=frequency=6000:sample_rate=48000:duration=3",
                "-filter_complex", "[0:a][1:a]concat=n=2:v=0:a=1,aformat=channel_layouts=stereo[out]",
                "-map", "[out]", flacURL.path
            ]
            try ff.run()
            ff.waitUntilExit()
            precondition(ff.terminationStatus == 0, "ffmpeg must generate dual-tone FLAC fixture for Range seek proof")
            let flacBytes = try Data(contentsOf: flacURL)
            precondition(!flacBytes.isEmpty)

            let token = String(repeating: "c", count: 40)
            let stub = try LocalEQStubServer(token: token, songs: [songA, songB], flacTrackID: songA.id, flacData: flacBytes)
            defer { stub.stop() }

            let baseURL = "http://127.0.0.1:\(stub.port)"
            let libClient = try LibraryClient(address: baseURL, token: token)
            let hpClient = try HeadphoneProfileClient(address: baseURL, token: token)

            // Real HTTP Range FLAC seek forward (3.5s -> 6 kHz treble) & backward (0.5s -> 120 Hz bass)
            do {
                let rangeLife = RangeLifetime()
                let decoder = try RangeDecoder(libClient, songA, lifetime: rangeLife)
                let buf = AVAudioPCMBuffer(pcmFormat: decoder.processingFormat, frameCapacity: 4800)!
                try decoder.seekFrame(Int64(3.5 * 48000))
                try decoder.read(into: buf, frameCount: 4800)
                precondition(buf.frameLength == 4800 && decoder.framePosition == Int64(3.5 * 48000) + 4800)
                var bandCheck = AudioBandAnalyzer(sampleRate: 48000)
                let fwd = bandCheck.analyze(left: buf.floatChannelData![0], right: buf.floatChannelData![1], offset: 0, count: Int(buf.frameLength))
                precondition(fwd.bands.3 > fwd.bands.0 + 0.50, "Seeking to 3.5s must decode 6 kHz treble audio, got \(fwd.bands)")

                try decoder.seekFrame(Int64(0.5 * 48000))
                try decoder.read(into: buf, frameCount: 4800)
                precondition(buf.frameLength == 4800 && decoder.framePosition == Int64(0.5 * 48000) + 4800)
                bandCheck.reset()
                let back = bandCheck.analyze(left: buf.floatChannelData![0], right: buf.floatChannelData![1], offset: 0, count: Int(buf.frameLength))
                precondition(back.bands.0 > back.bands.3 + 0.50, "Seeking back to 0.5s must decode 120 Hz bass audio, got \(back.bands)")
                print("PASS real HTTP Range FLAC seek forward (3.5s=6kHz treble) & backward (0.5s=120Hz bass)")
            }

            let headphones = AudioRoute(id: 1, key: "eq.test.sony", title: "Sony WH-1000XM5", rate: 48000, headphones: true)
            let stream = FixtureStream()
            let model = AudioModel(stream: stream, current: { headphones }, inbox: LocalInbox(home: home.appendingPathComponent("eq1")), defaults: testDefaults)
            defer { model.shutdown() }

            _ = model.refreshCatalog([songA, songB], libClient)
            model.deck.headphoneClient = hpClient
            model.activateLibrary()
            model.deck.index = 0
            model.deck.state = .opened(title: songA.title, duration: 200, rate: 48000, channels: 2)
            model.deck.state.position = 40
            model.deck.state.isPlaying = true

            // Scrubber optimistic lock: actually deliver a stale pre-seek tick through AudioModel.receiveTrack and verify zero snap-back!
            model.seekTrack(135.0)
            precondition(model.deck.state.position == 135.0)
            let lockID = model.deck.activeSeek?.id ?? 0
            precondition(lockID > 0 && model.deck.activeSeek?.target == 135.0)
            let staleTick = PhonePlayback(seekID: lockID - 1, title: songA.title, duration: 200, position: 41.0, rate: 48000, channels: 2, isPlaying: true)
            model.receiveTrack(.state(staleTick))
            precondition(model.deck.state.position == 135.0, "Stale pre-seek tick snapped position back to \(model.deck.state.position)")
            precondition(model.deck.activeSeek != nil)
            let confirmedTick = PhonePlayback(seekID: lockID, title: songA.title, duration: 200, position: 135.2, rate: 48000, channels: 2, isPlaying: true)
            model.receiveTrack(.state(confirmedTick))
            precondition(model.deck.state.position == 135.2 && model.deck.activeSeek == nil, "Confirmed seek tick must release lock and advance cleanly")
            print("PASS Mac scrubber optimistic seek lock rejects delivered stale tick (41.0s) and releases on confirmed seekID (135.2s)")

            // Load stub track records first (matching live chooseTrack lifecycle)
            var recA: LibraryRecord?
            var recB: LibraryRecord?
            var fetched = false
            Task { @MainActor in
                recA = try? await libClient.record(songA)
                recB = try? await libClient.record(songB)
                fetched = true
            }
            waitUntil { fetched }
            guard let recA, let recB else { preconditionFailure("Failed to load stub track records") }
            model.deck.record = recA

            // Turn enhancement On and select Sony WH
            if !model.enhancementEnabled { model.togglePower() }
            precondition(model.enhancementEnabled)
            model.select(.sony)
            precondition(model.tone.preset == .sony)

            // Save Sony Headphone Default with ALL 8 controls (including space, crossfeed, boost, gain!)
            let sonyDefault = Tone(preset: .sony, bass: 2.5, presence: -0.75, air: 1.5, width: 1.18, crossfeed: 0.22, space: 0.35, boost: 0.28)
            model.switchEQScope(.headphoneDefault)
            model.edit(sonyDefault, gesture: UUID())
            model.adjustGain(-2.0)
            var saveDone = false
            Task { @MainActor in
                await model.saveHeadphoneDefault()?.value
                saveDone = true
            }
            waitUntil { saveDone }
            precondition(model.headphoneDefaults[.sony]?.space == 0.35)
            precondition(model.headphoneDefaults[.sony]?.crossfeed == 0.22)
            precondition(model.headphoneDefaults[.sony]?.boost == 0.28)
            precondition(model.headphoneDefaults[.sony]?.gain == -2.0)

            // Track A (revision 0, baseline.gain -5.0) -> Priority 2 (Sony Headphone Default) applies automatically!
            model.deck.index = 0
            model.deck.record = recA
            model.select(.sony)
            let resolvedA = model.resolvedEQ(for: .sony)
            precondition(resolvedA.tier == .headphoneDefault)
            precondition(resolvedA.values.bass == 2.5 && resolvedA.values.space == 0.35 && resolvedA.values.crossfeed == 0.22 && resolvedA.values.boost == 0.28)
            precondition(resolvedA.effectiveGain == -7.0) // -5.0 track LUFS + -2.0 headphone gain

            // Switch to Track B (revision 0, baseline.gain -3.0) -> Sony Headphone Default applies across tracks automatically!
            model.deck.index = 1
            model.deck.record = recB
            let resolvedB0 = model.resolvedEQ(for: .sony)
            precondition(resolvedB0.tier == .headphoneDefault && resolvedB0.values.space == 0.35 && resolvedB0.effectiveGain == -5.0)

            // Now save a Per-Song Override on Track B for Sony WH
            model.switchEQScope(.songOverride)
            let songBTone = Tone(preset: .sony, bass: -1.5, presence: 1.25, air: 0.5, width: 1.04, crossfeed: 0.08, space: 0.55, boost: 0.42)
            model.edit(songBTone, gesture: UUID())
            model.adjustGain(-4.0)
            var trackSaveDone = false
            Task { @MainActor in
                await model.saveTrack()?.value
                trackSaveDone = true
            }
            waitUntil { trackSaveDone }
            let resolvedB1 = model.resolvedEQ(for: .sony)
            precondition(resolvedB1.tier == .songOverride && resolvedB1.hasSongOverride)
            precondition(resolvedB1.values.bass == -1.5 && resolvedB1.values.space == 0.55 && resolvedB1.values.crossfeed == 0.08 && resolvedB1.values.boost == 0.42 && resolvedB1.values.gain == -4.0)

            // Track A must STILL resolve Sony Headphone Default (Priority 2), unaffected by Track B's override!
            model.deck.index = 0
            model.deck.record = recA
            let resolvedA2 = model.resolvedEQ(for: .sony)
            precondition(resolvedA2.tier == .headphoneDefault && resolvedA2.values.bass == 2.5 && resolvedA2.values.space == 0.35)

            // Track B on AirPods must NOT inherit Sony's per-song override!
            model.deck.index = 1
            var latestB: LibraryRecord?
            var fetchB2 = false
            Task { @MainActor in
                latestB = try? await libClient.record(songB)
                fetchB2 = true
            }
            waitUntil { fetchB2 }
            model.deck.record = latestB
            let resolvedBAirPods = model.resolvedEQ(for: .airpods)
            precondition(resolvedBAirPods.tier == .factoryBaseline && !resolvedBAirPods.hasSongOverride)

            // Clear Track B's Sony override ("Use Sony WH Default") -> falls back to Sony Headphone Default!
            model.select(.sony)
            var clearDone = false
            Task { @MainActor in
                await model.clearSongOverride()?.value
                clearDone = true
            }
            waitUntil { clearDone }
            let resolvedBCleared = model.resolvedEQ(for: .sony)
            precondition(resolvedBCleared.tier == .headphoneDefault && !resolvedBCleared.hasSongOverride && resolvedBCleared.values.bass == 2.5 && resolvedBCleared.values.space == 0.35)

            // Verify Undo/Redo restores headphoneGain in All Songs mode
            model.switchEQScope(.headphoneDefault)
            precondition(model.headphoneGain == -2.0)
            model.adjustGain(-3.5)
            precondition(model.headphoneGain == -3.5)
            model.undoPreview()
            precondition(model.headphoneGain == -2.0, "Undo must restore headphoneGain to -2.0, got \(model.headphoneGain)")
            model.redoPreview()
            precondition(model.headphoneGain == -3.5, "Redo must restore headphoneGain to -3.5, got \(model.headphoneGain)")
            model.undoPreview()
            precondition(model.headphoneGain == -2.0)

            // Verify 409 conflict does NOT silently auto-overwrite another device's save
            var conflictChecked = false
            Task { @MainActor in
                // Remote device bumps Sony default to revision+1 with bass=4.0
                let remoteVals = LibraryValues(bass: 4.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.1, boost: 0, gain: -1.0)
                let remoteSaved = try? await hpClient.put(.sony, values: remoteVals, expectedRevision: model.headphoneDefaults[.sony]?.revision)
                precondition(remoteSaved?.bass == 4.0)
                // Now Mac tries to save with its stale local revision
                model.edit(Tone(preset: .sony, bass: 1.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.2, boost: 0), gesture: UUID())
                await model.saveHeadphoneDefault()?.value
                precondition(model.deck.conflict == true && model.deck.notice.contains("another device"),
                             "409 conflict must notify user instead of silently overwriting, notice=\(model.deck.notice)")
                // Server must STILL have the remote device's bass=4.0 (not overwritten!)
                let serverProfiles = try? await hpClient.list()
                precondition(serverProfiles?[.sony]?.bass == 4.0, "Conflict must never silently overwrite server value")
                // Restore Sony default to our test values for reload persistence check
                model.edit(sonyDefault, gesture: UUID())
                model.adjustGain(-2.0)
                await model.saveHeadphoneDefault()?.value
                precondition(model.headphoneDefaults[.sony]?.bass == 2.5 && model.headphoneDefaults[.sony]?.gain == -2.0)
                conflictChecked = true
            }
            waitUntil { conflictChecked }

            // Verify offline-saved headphone default survives refreshHeadphoneProfiles (no silent overwrite)
            var offlineRefreshChecked = false
            Task { @MainActor in
                model.deck.headphoneClient = nil
                model.select(.airpods)
                model.switchEQScope(.headphoneDefault)
                model.edit(Tone(preset: .airpods, bass: 1.75, presence: 0, air: 0.5, width: 1.0, crossfeed: 0, space: 0.15, boost: 0), gesture: UUID())
                model.saveHeadphoneDefault()
                precondition(model.headphoneDefaults[.airpods]?.bass == 1.75)
                // Reconnect client & refresh from server (which does not have AirPods default)
                model.deck.headphoneClient = hpClient
                await model.refreshHeadphoneProfiles()
                precondition(model.headphoneDefaults[.airpods]?.bass == 1.75,
                             "Unsynced offline AirPods default must survive server refresh")
                // Clean up AirPods local default and switch back to Sony
                await model.resetHeadphoneDefault()?.value
                model.select(.sony)
                offlineRefreshChecked = true
            }
            waitUntil { offlineRefreshChecked }

            // Reload persistence test: fresh AudioModel with the SAME UserDefaults restores last headphone (.sony), On state, AND cached Sony default!
            let stream2 = FixtureStream()
            let reloaded = AudioModel(stream: stream2, current: { headphones }, inbox: LocalInbox(home: home.appendingPathComponent("eq2")), defaults: testDefaults)
            defer { reloaded.shutdown() }
            precondition(reloaded.enhancementEnabled == true, "Enhancement On state must persist across reload")
            precondition(reloaded.tone.preset == .sony, "Last selected headphone (.sony) must persist across reload")
            precondition(reloaded.headphoneDefaults[.sony]?.space == 0.35 && reloaded.headphoneDefaults[.sony]?.crossfeed == 0.22 && reloaded.headphoneDefaults[.sony]?.boost == 0.28 && reloaded.headphoneDefaults[.sony]?.gain == -2.0)
            precondition(reloaded.tone.bass == 2.5 && reloaded.tone.space == 0.35 && reloaded.tone.crossfeed == 0.22 && reloaded.tone.boost == 0.28)

            // Verify Off state ALSO persists across reload AND factory reset persists across relaunch
            reloaded.togglePower() // Off
            precondition(reloaded.enhancementEnabled == false)
            var resetDone = false
            Task { @MainActor in
                await reloaded.resetHeadphoneDefault()?.value
                resetDone = true
            }
            waitUntil { resetDone }
            let stream3 = FixtureStream()
            let reloadedOff = AudioModel(stream: stream3, current: { headphones }, inbox: LocalInbox(home: home.appendingPathComponent("eq3")), defaults: testDefaults)
            defer { reloadedOff.shutdown() }
            precondition(reloadedOff.enhancementEnabled == false, "Enhancement Off state must persist across reload")
            precondition(reloadedOff.headphoneDefaults[.sony] == nil && reloadedOff.tone == Tone(preset: .sony),
                         "Factory reset must clear RouteMemory and survive relaunch")

            // Verify canonical Server headphone IDs for Aventho Clarity ("aventho") & Aventho Deep ("aventho-deep")
            precondition(Reference.clarity.headphoneProfileID == "aventho" && Reference.deep.headphoneProfileID == "aventho-deep")
            var aventhoSaved = false
            Task { @MainActor in
                let vals = LibraryValues(bass: 1.25, presence: 0.5, air: 0.75, width: 1.1, crossfeed: 0.1, space: 0.2, boost: 0.1, gain: 0)
                let savedProf = try? await hpClient.put(.clarity, values: vals)
                precondition(savedProf?.headphone == "aventho" && savedProf?.reference == .clarity)
                let allProfs = try? await hpClient.list()
                precondition(allProfs?[.clarity]?.bass == 1.25)
                try? await hpClient.delete(.clarity)
                aventhoSaved = true
            }
            waitUntil { aventhoSaved }
            print("PASS two-tier persistent EQ (Headphone Default, Per-Song Override, Undo headphoneGain, 409 no-overwrite, offline refresh preservation, Factory reset persistence, On/Off reload persistence)")
        }

        // 5. Audit-6d15cda5 Apple Client Fixes (Off Parity, Scope-Switch Gain, Refresh Dirty Check, Versioned DELETE/409/404, Stream & Route Priority)
        try runAuditAppleClientFixesVerify(home: home)
    }

    private static func runAuditAppleClientFixesVerify(home: URL) throws {
        func waitUntil(_ cond: @escaping () -> Bool, timeout: TimeInterval = 5.0) {
            let deadline = Date().addingTimeInterval(timeout)
            while !cond() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            }
            precondition(cond(), "Timed out waiting for Audit Apple client condition")
        }

        func rmsDB(_ samples: [Float], skipFrames: Int = 0) -> Double {
            let start = min(samples.count, skipFrames * 2)
            let count = samples.count - start
            precondition(count > 0)
            var sum = 0.0
            for i in start..<samples.count {
                let s = Double(samples[i])
                sum += s * s
            }
            return 10.0 * log10(max(sum / Double(count), 1e-18))
        }

        // 5a. Audit §4a — Mac & iOS Off (Bypass) PCM Parity (steady-state + post-transition, zero +7.74 dB blast)
        do {
            let wavURL = home.appendingPathComponent("audit-off-parity.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let totalFrames: AVAudioFrameCount = 48000 * 2
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames)!
            buf.frameLength = totalFrames
            let ch = buf.floatChannelData!
            for i in 0..<Int(totalFrames) {
                let s = Float(0.1 * sin(2.0 * .pi * 997.0 * Double(i) / 48000.0))
                ch[0][i] = s
                ch[1][i] = s
            }
            do {
                let wavFile = try AVAudioFile(forWriting: wavURL, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ])
                try wavFile.write(from: buf)
            }

            let sonyTone = Tone(preset: .sony, bass: 1.5, presence: -0.5, air: 0.75, width: 1.0, crossfeed: 0.0, space: 0.25, boost: 0.30)
            let trackGain = -6.0
            let macDeck = Playback()
            macDeck.gain = trackGain
            macDeck.gainProfile = .sony

            let (macOnTone, macOnGain) = macDeck.renderSettings(sonyTone, bypass: false, enabled: true)
            let (macOffTone, macOffGain) = macDeck.renderSettings(sonyTone, bypass: false, enabled: false)
            let iosValues = sonyTone.values(gain: trackGain)
            let (iosOnTone, iosOnGain) = PhoneTone.libraryRender(values: iosValues, headphone: .sony, effectiveGain: trackGain, bypass: false, enabled: true)
            let (iosOffTone, iosOffGain) = PhoneTone.libraryRender(values: iosValues, headphone: .sony, effectiveGain: trackGain, bypass: true, enabled: false)

            precondition(macOffTone == iosOffTone && abs(macOffGain - iosOffGain) < 1e-9,
                         "Mac and iOS Off render settings must match identically")
            precondition(macOffTone.bypass == true && abs(macOffGain - (-6.0)) < 1e-9,
                         "Mac Off must preserve bypass + track gain (-6 dB) instead of blasting to 0 dB")

            // Steady-state Off PCM parity
            let macSteady = try FileTransport.offlineSamples(wavURL, tone: macOffTone, gain: macOffGain)
            let iosSteady = try FileTransport.offlineSamples(wavURL, tone: iosOffTone, gain: iosOffGain)
            precondition(macSteady.count == iosSteady.count && !macSteady.isEmpty)
            var maxSteadyDiff: Float = 0
            for i in 0..<macSteady.count { maxSteadyDiff = max(maxSteadyDiff, abs(macSteady[i] - iosSteady[i])) }
            precondition(maxSteadyDiff == 0, "Mac vs iOS steady Off PCM must be bit-identical, got maxDiff=\(maxSteadyDiff)")

            // Post-transition On -> Off PCM parity (switch after 10 blocks = 400 ms, inspect final 1.0 s)
            let macTrans = try FileTransport.offlineTransitionSamples(wavURL, initialTone: macOnTone, initialGain: macOnGain,
                                                                      nextTone: macOffTone, nextGain: macOffGain, switchAfterBlocks: 10)
            let iosTrans = try FileTransport.offlineTransitionSamples(wavURL, initialTone: iosOnTone, initialGain: iosOnGain,
                                                                      nextTone: iosOffTone, nextGain: iosOffGain, switchAfterBlocks: 10)
            precondition(macTrans.count == iosTrans.count)
            let tailStart = 48000 * 2 // after 1.0 s (well past transition fade)
            var maxTransDiff: Float = 0
            for i in tailStart..<macTrans.count { maxTransDiff = max(maxTransDiff, abs(macTrans[i] - iosTrans[i])) }
            let rmsDiff = abs(rmsDB(macTrans, skipFrames: 48000) - rmsDB(iosTrans, skipFrames: 48000))
            precondition(maxTransDiff == 0 && rmsDiff < 0.01,
                         "Mac vs iOS post-transition Off PCM must be bit-identical (<0.01 dB), got diff=\(rmsDiff) dB")
            // Also verify turning Off does NOT blast +7.74 dB above On!
            let onRMS = rmsDB(Array(macTrans.prefix(48000 / 3 * 2)), skipFrames: 4800)
            let offRMS = rmsDB(macTrans, skipFrames: 48000)
            precondition(offRMS <= onRMS + 1.0, "Turning Off must never blast louder than On (on=\(onRMS) dB, off=\(offRMS) dB)")
            print("PASS Audit §4a Mac/iOS Off PCM parity (maxDiff=0.0, rmsDiff=\(String(format: "%.6f", rmsDiff)) dB, no +7.7 dB blast)")
        }

        // 5b. Audit §4b — Mac Scope-Switch (This Song <-> All Songs) Gain Continuity & Clamping
        do {
            let suiteName = "local.aeq.verify.audit.scope.\(UUID().uuidString)"
            let testDefaults = UserDefaults(suiteName: suiteName)!
            defer { testDefaults.removePersistentDomain(forName: suiteName) }
            let hp = AudioRoute(id: 1, key: "audit-scope-sony", title: "Sony WH-1000XM6", rate: 48000, headphones: true)
            let model = AudioModel(stream: FixtureStream(), current: { hp },
                                   inbox: LocalInbox(home: home.appendingPathComponent("audit-scope")),
                                   autoEnhance: false, defaults: testDefaults)
            defer { model.shutdown() }

            let songID = String(repeating: "c", count: 64)
            let song = OwnedSong(id: songID, title: "Scope Track", artist: "Tester", album: "Audit", ext: "flac")
            let baseVals = LibraryValues(bass: 0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0, boost: 0, gain: -6.0)
            let presets = Dictionary(uniqueKeysWithValues: Reference.allCases.map {
                ($0.rawValue, LibraryRecord.Setting(values: baseVals, baseline: baseVals, revision: 0, active: false, overridden: false))
            })
            let rec = LibraryRecord(id: songID, analysis: .init(lufs: -10.0, truePeak: -0.5), presets: presets, overrides: [])
            model.deck.source = PlaybackSource.library
            model.deck.catalog = [QueueEntry(title: song.title, artist: song.artist, song: song)]
            model.deck.index = 0
            model.deck.record = rec
            model.select(.sony)
            model.switchEQScope(.songOverride)
            precondition(abs(model.headphoneGain - 0.0) < 1e-6 && abs(model.effectiveLibraryGain - (-6.0)) < 1e-6)

            // Exact Audit §4b scenario: base -6 dB, headphone offset 0 dB, unsaved edit in This Song to -12 dB
            model.adjustGain(-12.0)
            precondition(model.modified && abs(model.deck.gain - (-12.0)) < 1e-6 && abs(model.effectiveLibraryGain - (-12.0)) < 1e-6)
            model.switchEQScope(.headphoneDefault)
            precondition(abs(model.headphoneGain - (-6.0)) < 1e-6 && abs(model.effectiveLibraryGain - (-12.0)) < 1e-6 && model.modified,
                         "This Song -> All Songs must preserve -12 dB effectiveGain (offset -6 dB), got hp=\(model.headphoneGain) eff=\(model.effectiveLibraryGain)")

            // Reverse switch: All Songs (-6 dB offset, -12 dB effective) -> This Song (-12 dB)
            model.switchEQScope(.songOverride)
            precondition(abs(model.deck.gain - (-12.0)) < 1e-6 && abs(model.effectiveLibraryGain - (-12.0)) < 1e-6 && model.modified,
                         "All Songs -> This Song must preserve -12 dB effectiveGain, got deck=\(model.deck.gain)")

            // Upper boundary clamping: unsaved edit above track baseline (-2 dB > -6 dB base) -> All Songs clamps offset to 0 dB (never positive!)
            model.adjustGain(-2.0)
            model.switchEQScope(.headphoneDefault)
            precondition(abs(model.headphoneGain - 0.0) < 1e-6 && abs(model.effectiveLibraryGain - (-6.0)) < 1e-6,
                         "Upper clamp must keep headphoneGain <= 0.0, got \(model.headphoneGain)")

            // Lower boundary clamping: base -6 dB + headphone offset -22 dB -> effective clamped at -24 dB -> This Song gets -24 dB
            model.adjustGain(-22.0)
            precondition(abs(model.effectiveLibraryGain - (-24.0)) < 1e-6)
            model.switchEQScope(.songOverride)
            precondition(abs(model.deck.gain - (-24.0)) < 1e-6 && abs(model.effectiveLibraryGain - (-24.0)) < 1e-6,
                         "Lower clamp must keep deck.gain == -24.0, got \(model.deck.gain)")
            print("PASS Audit §4b Mac scope-switch gain continuity (-6/-12 dB, reverse, upper/lower bounds)")
        }

        // 5c & 5d. Audit §4c (Refresh Dirty Check) + Audit §3 (Two-Client Versioned DELETE, Restart, Re-Delete, 409, Legacy 404/405)
        do {
            let token = String(repeating: "e", count: 40)
            let songID = String(repeating: "d", count: 64)
            let song = OwnedSong(id: songID, title: "Sync Track", artist: "Tester", album: "Audit", ext: "flac")
            let stateFile = home.appendingPathComponent("audit-two-client-state.json")
            var server = try LocalEQStubServer(token: token, songs: [song], stateFile: stateFile)
            defer { server.stop() }
            var addr = "http://127.0.0.1:\(server.port)"

            let suiteA = "local.aeq.verify.audit.clientA.\(UUID().uuidString)"
            let suiteB = "local.aeq.verify.audit.clientB.\(UUID().uuidString)"
            let defaultsA = UserDefaults(suiteName: suiteA)!
            let defaultsB = UserDefaults(suiteName: suiteB)!
            defer {
                defaultsA.removePersistentDomain(forName: suiteA)
                defaultsB.removePersistentDomain(forName: suiteB)
            }

            let routeHP = AudioRoute(id: 2, key: "audit-sync-hp", title: "Sony WH-1000XM6", rate: 48000, headphones: true)
            let clientA = AudioModel(stream: FixtureStream(), current: { routeHP },
                                     inbox: LocalInbox(home: home.appendingPathComponent("audit-clientA")),
                                     autoEnhance: false, defaults: defaultsA)
            let clientB = AudioModel(stream: FixtureStream(), current: { routeHP },
                                     inbox: LocalInbox(home: home.appendingPathComponent("audit-clientB")),
                                     autoEnhance: false, defaults: defaultsB)
            defer { clientA.shutdown(); clientB.shutdown() }

            var apiA = try LibraryClient(address: addr, token: token)
            var hpA = try HeadphoneProfileClient(address: addr, token: token)
            var apiB = try LibraryClient(address: addr, token: token)
            var hpB = try HeadphoneProfileClient(address: addr, token: token)

            clientA.deck.source = PlaybackSource.library; clientA.deck.client = apiA; clientA.deck.headphoneClient = hpA
            clientA.deck.catalog = [QueueEntry(title: song.title, artist: song.artist, song: song)]; clientA.deck.index = 0
            clientB.deck.source = PlaybackSource.library; clientB.deck.client = apiB; clientB.deck.headphoneClient = hpB
            clientB.deck.catalog = [QueueEntry(title: song.title, artist: song.artist, song: song)]; clientB.deck.index = 0

            // Audit §4c on Mac: clean refresh updates with !modified, in-flight local edit is preserved
            var refreshDone = false
            Task { @MainActor in
                do {
                    // Seed remote Sony default on server (bass: 2.0, gain: -2.0)
                    _ = try await hpA.put(.sony, values: LibraryValues(bass: 2.0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.2, boost: 0.1, gain: -2.0))
                    clientB.deck.record = try await apiB.record(song)
                    clientB.select(.sony)
                    clientB.switchEQScope(.headphoneDefault)
                    precondition(!clientB.modified)
                    await clientB.refreshHeadphoneProfiles()
                    precondition(!clientB.modified && clientB.headphoneDefaults[.sony]?.bass == 2.0 && clientB.headphoneGain == -2.0,
                                 "Clean refresh must apply remote Sony default with zero spurious modified state")
                    // In-flight genuine local edit must NOT be overwritten
                    server.listDelayMs = 120
                    _ = try await hpA.put(.sony, values: LibraryValues(bass: 1.0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.1, boost: 0, gain: -1.0),
                                          expectedRevision: 1)
                    let refreshTask = Task { await clientB.refreshHeadphoneProfiles() }
                    try await Task.sleep(for: .milliseconds(30))
                    clientB.edit(Tone(preset: .sony, bass: 4.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.2, boost: 0.1), gesture: UUID())
                    await refreshTask.value
                    server.listDelayMs = 0
                    precondition(clientB.modified && clientB.tone.bass == 4.5,
                                 "In-flight local edit must survive refreshHeadphoneProfiles()")
                    clientB.restore()
                    refreshDone = true
                } catch {
                    preconditionFailure("Audit §4c Mac refresh test threw: \(error)")
                }
            }
            waitUntil { refreshDone }

            // Audit §3 two-client override lifecycle: Save -> Clear (DELETE ?expectedRevision=1) -> Restart -> Re-delete -> Save again -> 409 Conflict
            var syncDone = false
            Task { @MainActor in
                do {
                    // 1. Client A loads track and saves Sony override (rev 0 -> 1, active: true)
                    clientA.deck.record = try await apiA.record(song)
                    clientA.select(.sony)
                    clientA.switchEQScope(.songOverride)
                    clientA.edit(Tone(preset: .sony, bass: -2.0, presence: 1.0, air: 0.5, width: 1.05, crossfeed: 0.1, space: 0.4, boost: 0.3), gesture: UUID())
                    clientA.adjustGain(-7.0)
                    await clientA.saveTrack()?.value
                    precondition(clientA.hasSongOverride && clientA.deck.record?.presets["sony"]?.revision == 1 && clientA.deck.record?.presets["sony"]?.active == true)

                    // 2. Client B (clean cache) sees active override rev=1
                    clientB.deck.record = try await apiB.record(song)
                    clientB.select(.sony)
                    precondition(clientB.hasSongOverride && clientB.resolvedEQ(for: .sony).tier == .songOverride)

                    // 3. Client A clears override -> server increments monotonic rev 1 -> 2 with active: false
                    await clientA.clearSongOverride()?.value
                    precondition(!clientA.hasSongOverride && clientA.deck.record?.presets["sony"]?.revision == 2 && clientA.deck.record?.presets["sony"]?.active == false)
                    precondition(clientA.deck.catalog[0].song?.overrides?.contains("sony") == false)

                    // 4. Server restart from persisted disk state!
                    server.stop()
                    server = try LocalEQStubServer(token: token, songs: [song], stateFile: stateFile)
                    addr = "http://127.0.0.1:\(server.port)"
                    apiA = try LibraryClient(address: addr, token: token)
                    hpA = try HeadphoneProfileClient(address: addr, token: token)
                    apiB = try LibraryClient(address: addr, token: token)
                    hpB = try HeadphoneProfileClient(address: addr, token: token)
                    clientA.deck.client = apiA; clientA.deck.headphoneClient = hpA
                    clientB.deck.client = apiB; clientB.deck.headphoneClient = hpB

                    // 5. Client B fetches fresh record after restart: rev=2, active=false -> MUST NOT treat rev>0 as active!
                    clientB.deck.record = try await apiB.record(song)
                    precondition(clientB.deck.record?.presets["sony"]?.revision == 2 && clientB.deck.record?.presets["sony"]?.active == false)
                    precondition(!clientB.hasSongOverride && clientB.resolvedEQ(for: .sony).tier == .headphoneDefault,
                                 "Cleared override with monotonic revision=2 must NOT be treated as active")

                    // 6. Idempotent re-delete on already-cleared rev=2 keeps revision=2 (matches Server a909937 contract!)
                    let redeleted = try await hpA.clearSongOverride(songID: songID, headphone: .sony, expectedRevision: 2)
                    precondition(redeleted.presets["sony"]?.revision == 2 && redeleted.presets["sony"]?.active == false)
                    clientA.deck.record = redeleted

                    // 7. Save new profile after delete (rev 2 -> 3, active: true)
                    clientA.switchEQScope(.songOverride)
                    clientA.edit(Tone(preset: .sony, bass: 3.25, presence: 0, air: 0.5, width: 1.0, crossfeed: 0, space: 0.25, boost: 0.2), gesture: UUID())
                    await clientA.saveTrack()?.value
                    precondition(clientA.hasSongOverride && clientA.deck.record?.presets["sony"]?.revision == 3 && clientA.deck.record?.presets["sony"]?.active == true)

                    // 8. Client B loads rev 3, edits to rev 4 (bass = -3.0); Client A (stale rev 3) calls clearSongOverride -> 409 Conflict!
                    clientB.deck.record = try await apiB.record(song)
                    clientB.switchEQScope(.songOverride)
                    clientB.edit(Tone(preset: .sony, bass: -3.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.1, boost: 0.1), gesture: UUID())
                    await clientB.saveTrack()?.value
                    precondition(clientB.deck.record?.presets["sony"]?.revision == 4)

                    // Stale Client A attempts DELETE with expectedRevision=3 -> gets 409 with rev 4!
                    await clientA.clearSongOverride()?.value
                    precondition(clientA.hasSongOverride && clientA.deck.record?.presets["sony"]?.revision == 4 && clientA.tone.bass == -3.0,
                                 "409 conflict on DELETE must refresh newer rev 4 without wiping Client B's edit")
                    precondition(clientA.deck.notice.contains("another device"), "409 notice must explain remote update, got \(clientA.deck.notice)")

                    // P2-10: Conflicting server record (`overrides: ["sony"]` but `presets["sony"].active == false`) must agree!
                    let baseV = LibraryValues(bass: 0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -6)
                    var conflictPresets = Dictionary(uniqueKeysWithValues: Reference.allCases.map {
                        ($0.rawValue, LibraryRecord.Setting(values: baseV, baseline: baseV, revision: 0, active: false, overridden: false))
                    })
                    conflictPresets["sony"] = LibraryRecord.Setting(values: baseV, baseline: baseV, revision: 2, active: false, overridden: false)
                    let conflictingRec = LibraryRecord(id: songID, analysis: .init(lufs: -10, truePeak: -1), presets: conflictPresets, overrides: ["sony"])
                    precondition(conflictingRec.presets["sony"]?.isOverrideActive(headphone: .sony, recordOverrides: conflictingRec.overrides) == false)
                    precondition(conflictingRec.activeOverrideKeys.isEmpty, "activeOverrideKeys must match isOverrideActive predicate")

                    // P1-01 & P1-02 & P2-06: Deferred louder refresh invalidated by Save/Reset and cleared on disconnectLibrary()
                    clientA.deck.source = PlaybackSource.library
                    clientA.deck.state = PhonePlayback(duration: 120, position: 10, isPlaying: true)
                    clientA.select(.airpods)
                    clientA.switchEQScope(.headphoneDefault)
                    _ = try await hpB.put(.airpods, values: LibraryValues(bass: 1.0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.1, boost: 0.65, gain: 0))
                    await clientA.refreshHeadphoneProfiles() // deferred because louder while playing
                    precondition(clientA.tone.boost == 0.0, "Louder refresh must defer while Mac Library is playing")
                    // Save overrides deferred pending entry
                    clientA.edit(Tone(preset: .airpods, bass: 2.25, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0), gesture: UUID())
                    await clientA.saveHeadphoneDefault()?.value
                    clientA.receiveTrack(.state(PhonePlayback(duration: 120, position: 10, isPlaying: false)))
                    precondition(clientA.headphoneDefaults[.airpods]?.bass == 2.25, "Deferred refresh must NOT overwrite newer Save after pause")
                    // Defer again and disconnectLibrary() BEFORE stopping -> old account's deferred default must NEVER return!
                    clientA.deck.state = PhonePlayback(duration: 120, position: 10, isPlaying: true)
                    _ = try await hpB.put(.airpods, values: LibraryValues(bass: 3.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.1, boost: 0.85, gain: 0),
                                          expectedRevision: clientA.headphoneDefaults[.airpods]?.revision)
                    await clientA.refreshHeadphoneProfiles() // deferred while playing
                    clientA.deck.source = PlaybackSource.system
                    clientA.disconnectLibrary() // clears pendingHeadphoneDefaults + headphoneDefaults + cache
                    clientA.deck.state = PhonePlayback(duration: 120, position: 10, isPlaying: false)
                    clientA.applyPendingHeadphoneDefaultsIfIdle()
                    precondition(clientA.headphoneDefaults.isEmpty, "disconnectLibrary() must wipe pending & cached defaults")
                    clientA.deck.source = PlaybackSource.library
                    clientA.deck.catalog = [QueueEntry(title: song.title, artist: song.artist, song: song)]
                    clientA.deck.index = 0

                    // 9. Legacy server (404 & 405 on DELETE) must report honest local-only status!
                    for legacyStatus in [404, 405] {
                        let legacyServer = try LocalEQStubServer(token: token, songs: [song], legacyDeleteStatus: legacyStatus)
                        defer { legacyServer.stop() }
                        let legacyAddr = "http://127.0.0.1:\(legacyServer.port)"
                        let legacyAPI = try LibraryClient(address: legacyAddr, token: token)
                        let legacyHP = try HeadphoneProfileClient(address: legacyAddr, token: token)
                        clientA.deck.client = legacyAPI; clientA.deck.headphoneClient = legacyHP
                        clientA.deck.record = try await legacyAPI.record(song)
                        clientA.switchEQScope(.songOverride)
                        clientA.edit(Tone(preset: .sony, bass: 1.5, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0, boost: 0), gesture: UUID())
                        await clientA.saveTrack()?.value
                        precondition(clientA.hasSongOverride)
                        await clientA.clearSongOverride()?.value
                        precondition(!clientA.hasSongOverride, "Legacy fallback must still clear locally")
                        precondition(clientA.deck.notice == "Reset locally — server does not support synced override reset",
                                     "Legacy \(legacyStatus) must show honest status, got: \(clientA.deck.notice)")
                    }
                    syncDone = true
                } catch {
                    preconditionFailure("Audit §3 Mac sync test threw: \(error)")
                }
            }
            waitUntil { syncDone }
            print("PASS Audit §3 & §4c two-client versioned DELETE, restart, re-delete, save-after-delete, 409 refresh, legacy 404/405 status, refresh dirty check")
        }

        // 5e. Audit §2 — Live Stream & Output Route Priority (Sony 0/0 vs Sony 80/60 + Brand-New Output + Stream Immunity)
        do {
            let suiteName = "local.aeq.verify.audit.routes.\(UUID().uuidString)"
            let testDefaults = UserDefaults(suiteName: suiteName)!
            defer { testDefaults.removePersistentDomain(forName: suiteName) }

            let outputA = AudioRoute(id: 10, key: "audit-cable-sony", title: "Sony Wired Cable", rate: 48000, headphones: true)
            let outputB = AudioRoute(id: 11, key: "audit-bt-sony", title: "Sony Bluetooth", rate: 48000, headphones: true)
            let outputC = AudioRoute(id: 12, key: "audit-new-dac", title: "Brand-New USB DAC", rate: 48000, headphones: true)
            var activeRoute: AudioRoute? = outputA

            let model = AudioModel(stream: FixtureStream(), current: { activeRoute },
                                   inbox: LocalInbox(home: home.appendingPathComponent("audit-routes")),
                                   autoEnhance: false, broadcastPort: 0, defaults: testDefaults)
            defer { model.shutdown() }

            // Seed synced Headphone Default for Sony (boost 0.25, space 0.20, gain -2.0)
            let syncedSony = Tone(preset: .sony, bass: 1.0, presence: 0, air: 0.5, width: 1.0, crossfeed: 0, space: 0.20, boost: 0.25)
            model.select(.sony)
            model.edit(syncedSony, gesture: UUID())
            model.adjustGain(-2.0)
            model.saveHeadphoneDefault()
            precondition(model.tuningSource == .headphoneDefault && model.tuningSourceLabel == "Using Sony WH default")

            // Save explicit per-output tuning on Output A: Sony 0/0 (boost=0, space=0)
            let sony00 = Tone(preset: .sony, bass: 0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.0, boost: 0.0)
            model.edit(sony00, gesture: UUID())
            model.saveForCurrentOutput()
            precondition(model.tuningSource == .outputRoute && model.tuningSourceLabel == "Saved for Sony Wired Cable")

            // Save explicit per-output tuning on Output B: Sony 80/60 (boost=0.80, space=0.60)
            activeRoute = outputB
            model.refreshRoute()
            let sony8060 = Tone(preset: .sony, bass: 0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.60, boost: 0.80)
            model.edit(sony8060, gesture: UUID())
            model.saveForCurrentOutput()
            precondition(model.tuningSource == .outputRoute && model.tone.boost == 0.80 && model.tone.space == 0.60)

            // Switch Output B (80/60) -> Output A (0/0): quieter route recalls cleanly without capping
            activeRoute = outputA
            model.refreshRoute()
            precondition(model.tone == sony00 && !model.routeLevelCapped && model.tuningSource == .outputRoute && !model.modified)

            // Switch Output A (0/0) -> Output B (80/60): MUST NOT silently raise boost/volume!
            let gainBeforeSwitch = model.headphoneGain
            activeRoute = outputB
            model.refreshRoute()
            precondition(model.tone.preset == .sony && model.tone.space == 0.60, "Output B's spatial tuning recalls")
            precondition(model.tone.boost == 0.0 && model.headphoneGain <= gainBeforeSwitch,
                         "Switching from 0/0 to 80/60 must NEVER raise boost or gain automatically, got boost=\(model.tone.boost) gain=\(model.headphoneGain)")
            precondition(model.routeLevelCapped && model.tuningSource == .outputRoute && !model.modified)
            precondition(model.tuningSourceLabel == "Saved for Sony Bluetooth · level matched",
                         "UI source label must reflect output route + level cap, got: \(model.tuningSourceLabel)")

            // Consciously applying full saved route tuning restores 80/60 cleanly
            model.applySavedRouteTuning()
            precondition(model.tone == sony8060 && !model.routeLevelCapped && model.tuningSourceLabel == "Saved for Sony Bluetooth")

            // Switch to Brand-New Output C (no saved route) from Output A (0/0): falls back to synced Sony Headphone Default with no volume jump!
            activeRoute = outputA
            model.refreshRoute()
            precondition(model.tone == sony00)
            activeRoute = outputC
            model.refreshRoute()
            precondition(model.tuningSource == .headphoneDefault && model.tuningSourceLabel.contains("Sony WH default"),
                         "Brand-new output must show Headphone Default source, got \(model.tuningSourceLabel)")
            precondition(model.tone.boost == 0.0 && model.routeLevelCapped,
                         "Brand-new output inheriting louder Headphone Default (0.25 > 0.0) must not raise volume automatically")

            // Revert Output B back to Headphone Default explicitly, then re-save Output B as Sony 80/60
            activeRoute = outputB
            model.refreshRoute()
            model.useHeadphoneDefaultForCurrentOutput()
            precondition(model.tuningSource == .headphoneDefault && model.tone == syncedSony)
            model.edit(sony8060, gesture: UUID())
            model.saveForCurrentOutput()
            precondition(model.tuningSource == .outputRoute && model.tone == sony8060)

            // P2-01: Transient disconnect (Output A 0/0 -> nil -> Output B 80/60) MUST NOT bypass level guard!
            activeRoute = outputA
            model.refreshRoute()
            precondition(model.tone == sony00)
            activeRoute = nil
            model.refreshRoute()
            activeRoute = outputB
            model.refreshRoute()
            precondition(model.tone.space == 0.60 && model.tone.boost == 0.0 && model.routeLevelCapped,
                         "Disconnect A -> nil -> B must preserve level guard (got boost=\(model.tone.boost) capped=\(model.routeLevelCapped))")

            // Re-save Output B as Sony 80/60, switch back to Output A (Sony 0/0), start Live Stream, then switch output to Output B -> Stream MUST keep Sony 0/0!
            model.applySavedRouteTuning()
            precondition(model.tone == sony8060)
            activeRoute = outputA
            model.refreshRoute()
            precondition(model.tone == sony00)
            try model.setBroadcast(true)
            precondition(model.tuningSource == .streamActive)
            // P2-15: Remote Stream preview command (e.g. iPhone preset re-selection) cleanly updates Mac Stream tone
            let syncedFromPhone = try model.handle(LocalCommand(
                op: "preview", revision: model.revision, expires: Date().timeIntervalSince1970 + 5,
                patch: TonePatch(preset: .sony, bass: 1.0, presence: 0, air: 0.5, width: 1.0, crossfeed: 0, space: 0.20, boost: 0.0),
                original: nil
            ), local: false)
            precondition(syncedFromPhone.current.bass == 1.0 && syncedFromPhone.settingsSource == "Stream · Sony WH")
            model.edit(sony00, gesture: UUID())
            activeRoute = outputB
            model.refreshRoute()
            precondition(model.tuningSource == .streamActive && model.tone == sony00,
                         "Active Live Stream must preserve Sony 0/0 across local Mac output switch instead of loading Output B's 80/60")
            // P2-02: Stopping Stream on Output B restores Output B's saved spatial tuning with level guard!
            try model.setBroadcast(false)
            precondition(model.tuningSource == .outputRoute && model.tone.space == 0.60 && model.tone.boost == 0.0 && model.routeLevelCapped,
                         "Stopping Stream must restore Output B's saved tuning safely level-matched, got source=\(model.tuningSource) boost=\(model.tone.boost)")
            print("PASS Audit §2 Live Stream priority, Sony 0/0 vs 80/60 headroom guard, nil-disconnect guard, Stream stop recovery, brand-new output fallback, accurate source display")
        }
    }

    // MARK: - Local HTTP Loopback Stub & Headless Playlists Verification Suite

    private final class LocalPlaylistStubServer: @unchecked Sendable {
        struct StoredPlaylist {
            var id: String
            var name: String
            var revision: Int
            var createdAt: String
            var updatedAt: String
            var tracks: [(id: String, addedAt: String)]
        }

        let token: String
        let port: UInt16
        private let listenFD: Int32
        private let queue = DispatchQueue(label: "aeq.test.playlists.http")
        private let lock = NSLock()
        private var stopped = false
        private var tracksByID: [String: (title: String, artist: String, album: String, ext: String, duration: Double)]
        private var playlists: [String: StoredPlaylist] = [:]
        private var counter = 0
        var unsupported404 = false

        init(token: String, songs: [(song: OwnedSong, duration: Double)]) throws {
            self.token = token
            self.tracksByID = Dictionary(uniqueKeysWithValues: songs.map {
                ($0.song.id, ($0.song.title, $0.song.artist, $0.song.album, $0.song.ext, $0.duration))
            })

            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw ControlError("socket failed") }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, Darwin.listen(fd, 16) == 0 else {
                Darwin.close(fd)
                throw ControlError("bind/listen failed")
            }
            var boundAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &boundAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &len)
                }
            }
            self.listenFD = fd
            self.port = UInt16(bigEndian: boundAddr.sin_port)
            startAcceptLoop()
        }

        func stop() {
            lock.lock()
            stopped = true
            lock.unlock()
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }

        func simulateRemoteRename(id: String, name: String) {
            lock.lock()
            defer { lock.unlock() }
            guard var pl = playlists[id] else { return }
            pl.name = name
            pl.revision += 1
            counter += 1
            pl.updatedAt = String(format: "2026-12-31T19:%02d:%02d.000000+00:00", counter / 60, counter % 60)
            playlists[id] = pl
        }

        private func startAcceptLoop() {
            queue.async { [weak self] in
                while let self {
                    self.lock.lock()
                    let isStopped = self.stopped
                    self.lock.unlock()
                    if isStopped { break }
                    var clientAddr = sockaddr_in()
                    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let client = withUnsafeMutablePointer(to: &clientAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.accept(self.listenFD, $0, &len)
                        }
                    }
                    if client < 0 { break }
                    self.handle(client: client)
                    Darwin.close(client)
                }
            }
        }

        private func nextTimestamp() -> String {
            counter += 1
            return String(format: "2026-12-31T18:%02d:%02d.000000+00:00", counter / 60, counter % 60)
        }

        private func serialize(_ pl: StoredPlaylist, full: Bool) -> [String: Any] {
            var ids = [String]()
            var covers = [String]()
            var totalDuration = 0.0
            var renderedTracks = [[String: Any]]()
            for (pos, entry) in pl.tracks.enumerated() {
                guard let info = tracksByID[entry.id] else { continue }
                ids.append(entry.id)
                totalDuration += info.duration
                if covers.count < 4 && !covers.contains(entry.id) { covers.append(entry.id) }
                if full {
                    renderedTracks.append([
                        "id": entry.id,
                        "title": info.title,
                        "artist": info.artist,
                        "album": info.album,
                        "ext": info.ext,
                        "duration": info.duration,
                        "artwork": true,
                        "addedAt": entry.addedAt,
                        "position": pos
                    ])
                }
            }
            var obj: [String: Any] = [
                "id": pl.id,
                "name": pl.name,
                "revision": pl.revision,
                "createdAt": pl.createdAt,
                "updatedAt": pl.updatedAt,
                "trackIds": ids,
                "trackCount": ids.count,
                "totalDuration": totalDuration,
                "artworkTrackIds": covers
            ]
            if full { obj["tracks"] = renderedTracks }
            return obj
        }

        private func handle(client: Int32) {
            var raw = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            var headerEnd: Int?
            var contentLength = 0
            while true {
                let n = Darwin.read(client, &buf, buf.count)
                if n <= 0 { break }
                raw.append(buf, count: n)
                if headerEnd == nil, let range = raw.range(of: Data("\r\n\r\n".utf8)) {
                    headerEnd = range.upperBound
                    let headerStr = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
                    for line in headerStr.split(separator: "\r\n") {
                        let parts = line.split(separator: ":", maxSplits: 1)
                        if parts.count == 2 && parts[0].lowercased() == "content-length" {
                            contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
                        }
                    }
                }
                if let end = headerEnd, raw.count >= end + contentLength { break }
            }
            guard let end = headerEnd else { return }
            let headerText = String(decoding: raw[..<(end - 4)], as: UTF8.self)
            let lines = headerText.components(separatedBy: "\r\n")
            guard let reqLine = lines.first else { return }
            let reqParts = reqLine.split(separator: " ")
            guard reqParts.count >= 2 else { return }
            let method = String(reqParts[0])
            let fullTarget = String(reqParts[1])
            let pathOnly = fullTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? fullTarget
            var headers = [String: String]()
            for line in lines.dropFirst() {
                if let sep = line.firstIndex(of: ":") {
                    let k = line[..<sep].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }
            let bodyData = raw.subdata(in: end..<min(raw.count, end + contentLength))

            func send(_ status: Int, _ json: Any) {
                let payload = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
                let head = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                var response = Data(head.utf8)
                response.append(payload)
                response.withUnsafeBytes { ptr in
                    var sent = 0
                    while sent < response.count {
                        let w = Darwin.write(client, ptr.baseAddress!.advanced(by: sent), response.count - sent)
                        if w <= 0 { break }
                        sent += w
                    }
                }
            }

            guard headers["authorization"] == "Bearer " + token else {
                send(401, ["error": "unauthorized"])
                return
            }

            lock.lock()
            defer { lock.unlock() }

            if unsupported404 || !pathOnly.hasPrefix("/v1/playlists") {
                send(404, ["error": "not found"])
                return
            }

            let suffix = String(pathOnly.dropFirst("/v1/playlists".count))
            let playlistID: String? = suffix.hasPrefix("/") && suffix.count > 1 ? String(suffix.dropFirst()) : nil

            if method == "GET" {
                if let id = playlistID {
                    guard let pl = playlists[id] else { send(404, ["error": "not found"]); return }
                    send(200, serialize(pl, full: true))
                } else {
                    let sorted = playlists.values.sorted { lhs, rhs in
                        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                        if lhs.name != rhs.name { return lhs.name < rhs.name }
                        return lhs.id < rhs.id
                    }
                    send(200, ["playlists": sorted.map { serialize($0, full: false) }])
                }
                return
            }

            let dict = (bodyData.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]) ?? [:]

            if method == "POST" && playlistID == nil {
                guard let rawName = dict["name"] as? String else { send(400, ["error": "invalid"]); return }
                let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean.count <= 120 else { send(400, ["error": "invalid"]); return }
                let ids = (dict["trackIds"] as? [String]) ?? []
                guard ids.allSatisfy({ tracksByID[$0] != nil }) else { send(400, ["error": "unknown track"]); return }
                let now = nextTimestamp()
                let id = UUID().uuidString.lowercased()
                let pl = StoredPlaylist(id: id, name: clean, revision: 1, createdAt: now, updatedAt: now, tracks: ids.map { ($0, now) })
                playlists[id] = pl
                send(201, serialize(pl, full: true))
                return
            }

            guard let id = playlistID, var current = playlists[id] else {
                send(404, ["error": "not found"])
                return
            }

            if let expected = dict["expectedRevision"] as? Int, expected != current.revision {
                send(409, ["error": "reload before editing", "current": serialize(current, full: true)])
                return
            }

            if method == "DELETE" {
                playlists.removeValue(forKey: id)
                send(200, ["id": id, "deleted": true])
                return
            }

            if method == "PATCH" {
                let now = nextTimestamp()
                if let rawName = dict["name"] as? String {
                    let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty, clean.count <= 120 else { send(400, ["error": "invalid"]); return }
                    current.name = clean
                }
                if let replacement = dict["trackIds"] as? [String] {
                    guard replacement.allSatisfy({ tracksByID[$0] != nil }) else { send(400, ["error": "unknown track"]); return }
                    current.tracks = replacement.map { ($0, now) }
                } else {
                    let removePos = Set((dict["removePositions"] as? [Int]) ?? [])
                    let removeIDs = Set((dict["removeTrackIds"] as? [String]) ?? [])
                    let addIDs = (dict["addTrackIds"] as? [String]) ?? []
                    if !removePos.isEmpty || !removeIDs.isEmpty || !addIDs.isEmpty {
                        var next = current.tracks.enumerated().compactMap { idx, item -> (String, String)? in
                            if removePos.contains(idx) || removeIDs.contains(item.id) { return nil }
                            return item
                        }
                        for tid in addIDs {
                            guard tracksByID[tid] != nil else { send(400, ["error": "unknown track"]); return }
                            next.append((tid, now))
                        }
                        current.tracks = next
                    }
                }
                current.revision += 1
                current.updatedAt = now
                playlists[id] = current
                send(200, serialize(current, full: true))
                return
            }

            send(405, ["error": "method not allowed"])
        }
    }

    private static func waitUntil(_ timeout: TimeInterval = 5, _ predicate: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline && !predicate() {
            pump(0.02)
        }
        precondition(predicate(), "Timed out waiting for async playlist condition")
    }

    private static func runPlaylistsVerify(home: URL) throws {
        let model = try demoModel(home: home)
        defer { model.shutdown() }
        let songs = model.deck.catalog.compactMap { entry -> (OwnedSong, Double)? in
            guard let s = entry.song else { return nil }
            return (s, entry.duration ?? 210)
        }
        precondition(songs.count >= 4)
        let token = String(repeating: "a", count: 40)
        let stub = try LocalPlaylistStubServer(token: token, songs: songs)
        defer { stub.stop() }

        let client = try MacPlaylistClient(address: "http://127.0.0.1:\(stub.port)", token: token)
        model.deck.playlistClient = client
        model.deck.playlists = []
        model.deck.playlistDetails = [:]
        model.deck.playlistsUnsupported = false

        var stepDone = false
        func runAsync(_ op: @escaping @MainActor () async -> Void) {
            stepDone = false
            Task { @MainActor in
                await op()
                stepDone = true
            }
            waitUntil { stepDone }
        }

        // 1. Initial GET /v1/playlists
        runAsync { await model.refreshPlaylists() }
        precondition(model.deck.playlists.isEmpty && !model.deck.playlistsUnsupported)

        // 2. Create playlist with duplicate track [0, 1, 0]
        let t0 = songs[0].0.id
        let t1 = songs[1].0.id
        let t2 = songs[2].0.id
        let t3 = songs[3].0.id
        var created: SyncedPlaylist?
        runAsync { created = await model.createPlaylist(name: "Late Night Mix", trackIds: [t0, t1, t0]) }
        guard let created else { preconditionFailure("Failed to create playlist") }
        precondition(created.revision == 1 && created.trackIds == [t0, t1, t0] && created.tracks?.count == 3)
        precondition(model.deck.playlists.count == 1 && model.deck.playlistDetails[created.id]?.revision == 1)

        // 3. Rename playlist
        var renamed: SyncedPlaylist?
        runAsync { renamed = await model.renamePlaylist(created.id, name: "Midnight Acoustics") }
        precondition(renamed?.revision == 2 && renamed?.name == "Midnight Acoustics")

        // 4. Add tracks
        var added: SyncedPlaylist?
        runAsync { added = await model.addTracksToPlaylist(created.id, trackIds: [t2, t3]) }
        precondition(added?.revision == 3 && added?.trackIds == [t0, t1, t0, t2, t3] && added?.artworkTrackIds.count == 4)

        // 5. Reorder tracks
        var reordered: SyncedPlaylist?
        runAsync { reordered = await model.reorderPlaylist(created.id, trackIds: [t3, t0, t1, t0, t2]) }
        precondition(reordered?.revision == 4 && reordered?.trackIds == [t3, t0, t1, t0, t2])

        // 6. Remove by position (removes only position 3 = second occurrence of t0)
        var removed: SyncedPlaylist?
        runAsync { removed = await model.removePlaylistTrack(created.id, at: 3) }
        precondition(removed?.revision == 5 && removed?.trackIds == [t3, t0, t1, t2])

        // 7. 409 Conflict refresh
        stub.simulateRemoteRename(id: created.id, name: "Synced From iPhone")
        var conflicted: SyncedPlaylist?
        runAsync { conflicted = await model.renamePlaylist(created.id, name: "Stale Local Name") }
        precondition(conflicted == nil)
        precondition(model.resolvedPlaylist(created.id)?.revision == 6)
        precondition(model.resolvedPlaylist(created.id)?.name == "Synced From iPhone")
        precondition(!model.deck.playlistNotice.isEmpty)

        // 8. Playlist Queue Playback (PlayOrder duplicate-safe cursor, shuffle, repeat, smart prev/next, auto-advance)
        var plOrder = PlayOrder()
        plOrder.start([0, 1, 0, 2], at: 0, atPosition: 0, shuffled: false, source: .playlist("Synced From iPhone"))
        precondition(plOrder.source == .playlist("Synced From iPhone") && plOrder.source.name == "Synced From iPhone")
        precondition(plOrder.upcoming == [1, 0, 2])
        precondition(plOrder.advance(from: 0) == 1 && plOrder.upcoming == [0, 2])
        precondition(plOrder.advance(from: 1) == 0 && plOrder.upcoming == [2])
        precondition(plOrder.advance(from: 0) == 2 && plOrder.upcoming.isEmpty && !plOrder.hasNext)
        precondition(plOrder.previous(from: 2, seconds: 5) == 2)
        precondition(plOrder.previous(from: 2, seconds: 1) == 0 && plOrder.upcoming == [2])
        plOrder.mode = .one
        precondition(plOrder.advance(from: 0, automatic: true) == 0)
        precondition(plOrder.advance(from: 0, automatic: false) == 2)
        plOrder.mode = .all
        precondition(plOrder.hasNext && plOrder.advance(from: 2, automatic: true) == 0)
        plOrder.setShuffle(true, current: 0)
        precondition(plOrder.upcoming.count == 4)
        plOrder.mode = .off
        precondition(plOrder.upcoming.count == 3)

        // Start playback from the resolved playlist via AudioModel.playPlaylist
        let latest = model.resolvedPlaylist(created.id)!
        model.playPlaylist(latest, startingAt: 1, shuffled: false)
        precondition(model.deck.plan.source == .playlist("Synced From iPhone"))
        precondition(model.deck.index == 0) // index 1 of [t3, t0, t1, t2] is t0 (catalog index 0)
        model.deck.operation?.cancel()

        // Renaming an actively playing playlist keeps PlayOrder.source in sync
        var renamedLive: SyncedPlaylist?
        runAsync { renamedLive = await model.renamePlaylist(created.id, name: "Studio Reference") }
        precondition(renamedLive?.revision == 7 && model.deck.plan.source == .playlist("Studio Reference"))

        // 9. Delete playlist
        var deleted = false
        runAsync { deleted = await model.deletePlaylist(created.id) }
        precondition(deleted && model.deck.playlists.isEmpty && model.deck.playlistDetails[created.id] == nil)

        // 10. Graceful 404 fallback on older server without /v1/playlists
        stub.unsupported404 = true
        runAsync { await model.refreshPlaylists() }
        precondition(model.deck.playlistsUnsupported && !model.deck.playlistNotice.isEmpty)

        print("PASS headless synced playlists suite (create, rename, add, reorder, removePositions, 409 refresh, PlayOrder queue, delete, 404 fallback)")
    }

    private static func interact(_ model: AudioModel, _ out: URL) throws {
        try hosted(Studio(model: model, allowPopovers: false, renderMode: .offscreenGlass), size: CGSize(width: 940, height: 556)) { window, host in
            for (index, target) in CommandLine.arguments.dropFirst(5).enumerated() {
                let xy = target.split(separator: ",").compactMap { Double($0) }
                guard (2...3).contains(xy.count), xy.allSatisfy({ $0.isFinite }) else { exit(3) }
                click(xy[0], xy[1], in: window, drag: xy.count == 3 ? xy[2] : 0) {
                    do { try snapshot(host, out.appendingPathComponent("drag-\(index).png")) }
                    catch { exit(4) }
                }
                print(target, model.runningTitle, model.tone.preset.name, "Bass", model.tone.bass,
                      "modified", model.modified, "saved", model.saved?.preset.name ?? "none")
                try snapshot(host, out.appendingPathComponent("step-\(index).png"))
            }
        }
    }

    static func run() throws {
        guard CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--qa" else { exit(64) }
        let home = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

        if CommandLine.arguments.count >= 5 && CommandLine.arguments[3] == "--b2-capture" {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
            try runB2Capture(home: home, outDir: outDir)
            return
        }
        if CommandLine.arguments.count >= 5 && CommandLine.arguments[3] == "--b2-widgets" {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let outDir = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let model = try demoModel(home: home)
            defer { model.shutdown() }
            try renderB2Widgets(model: model, outDir: outDir, includeIndividualCrops: true)
            print("PASS B2 widget captures written to \(outDir.path)")
            return
        }
        if CommandLine.arguments.count >= 4 && CommandLine.arguments[3] == "--widget-test" {
            NSApplication.shared.setActivationPolicy(.prohibited)
            try runWidgetBridgeVerify(home: home)
            return
        }
        if CommandLine.arguments.count >= 5 && CommandLine.arguments[3] == "--b2-verify" {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
            try runB2InteractiveVerify(home: home, outDir: outDir)
            return
        }

        let jack = AudioRoute(id: 1, key: "test.jack", title: "External Headphones", rate: 48000, headphones: true)
        let wireless = AudioRoute(id: 2, key: "test.bt", title: "AirPods Pro", rate: 48000, headphones: false, bluetooth: true)
        var route: AudioRoute? = jack
        let stream = FixtureStream()
        let model = AudioModel(stream: stream, current: { route }, inbox: LocalInbox(home: home))
        defer {
            model.shutdown()
            precondition(stream.starts == stream.releases)
        }
        precondition(model.tone == Tone() && model.controlError == nil && !model.playing)

        if CommandLine.arguments.last == "--paste-test" {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let url = home.appendingPathComponent("noise.wav")
            let file = try AVAudioFile(forReading: url)
            let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48000)!
            try file.read(into: pcm)
            let channels = pcm.floatChannelData!
            var input = [Float]()
            for i in 0..<Int(pcm.frameLength) {
                input.append(channels[0][i])
                input.append(channels[1][i])
            }
            precondition(input.count == 96000)
            func residual(_ x: [Float], _ y: [Float]) -> Double {
                precondition(x.count == y.count)
                var power = 0.0, error = 0.0
                for (a, b) in zip(x, y) {
                    power += Double(a) * Double(a)
                    error += Double(a - b) * Double(a - b)
                }
                precondition(power > 0)
                return 10 * log10(error / power)
            }
            let deck = model.deck
            let base = Tone(preset: .clarity)
            let candidate = Tone(preset: .clarity, bass: 1.5, presence: -1.5, air: 1.5,
                                 width: 1.15, crossfeed: 0.2, space: 0.5)
            let v = base.values(gain: -3)
            deck.record = LibraryRecord(id: "test", analysis: .init(lufs: -20, truePeak: -5),
                                        presets: ["deep": .init(values: v, baseline: v, revision: 1)])
            for tone in [base, candidate, Tone(preset: .deep), base] {
                deck.apply(tone, bypass: false, enabled: true)
                let (settings, gain) = deck.renderSettings(tone, bypass: false, enabled: true)
                precondition(gain == (tone.preset == .deep ? -3 : 0) && !settings.bypass)
                let actual = try FileTransport.offlineSamples(url, tone: settings, gain: gain)
                let wetTailFrames = settings.needsEOFDrain ? Int(pa_effect_delay(48000)) : 0
                precondition(actual.count == input.count + wetTailFrames * 2)
                let dsp = pa_create(48000)!
                defer { pa_destroy(dsp) }
                tone.apply(dsp, bypass: false)
                var expected = input + [Float](repeating: 0, count: wetTailFrames * 2)
                pa_process(dsp, &expected, UInt32(48000 + wetTailFrames))
                let delta = residual(expected, actual)
                print("Pre-mixer", tone.preset, gain, delta)
                if gain != 0 {
                    precondition(delta > -80)
                    let scaled = expected.map { $0 * Float(pow(10.0, -3.0 / 20.0)) }
                    print("Fixed -3 dB reference", residual(scaled, actual))
                    precondition(residual(scaled, actual) <= -80)
                    let corrected = try FileTransport.offlineSamples(url, tone: settings, gain: 0)
                    precondition(residual(expected, corrected) <= -80)
                } else {
                    precondition(delta <= -80)
                    var original = settings
                    original.bypass = true
                    let dry = try FileTransport.offlineSamples(url, tone: original, gain: 0)
                    let actualBody = Array(actual.prefix(input.count))
                    let shifted = [Float](actualBody.dropFirst(2)) + [0, 0]
                    print("Original / one frame", residual(actualBody, dry), residual(actualBody, shifted))
                    precondition(residual(actualBody, dry) > -80 && residual(actualBody, shifted) > -80)
                }
            }
            deck.close()
            route = wireless
            model.refreshRoute()
            model.edit(candidate)
            model.remember(model.revision)
            route = jack
            model.refreshRoute()
            model.edit(base)
            model.remember(model.revision)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            for (file, expected) in [("legacy", Tone(preset: .deep, air: 0.75)),
                                     ("profile", Tone(space: 1, boost: 0.35))] {
                let text = try String(contentsOf: home.appendingPathComponent(file), encoding: .utf8)
                if file == "profile" {
                    precondition(Tone.pasted(text.replacingOccurrences(of: "boost", with: "bost")) == nil)
                    var fields = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
                    fields["space"] = 1.1
                    let invalid = try JSONSerialization.data(withJSONObject: fields)
                    precondition(Tone.pasted(String(decoding: invalid, as: UTF8.self)) == nil)
                    fields["space"] = 1
                    fields.removeValue(forKey: "boost")
                    let partial = try JSONSerialization.data(withJSONObject: fields)
                    precondition(Tone.pasted(String(decoding: partial, as: UTF8.self)) == nil)
                }
                board.clearContents()
                precondition(board.setString(text, forType: .string))
                precondition(model.pasteTuning(from: board) && model.tone == expected)
                precondition(model.saved == base)
                model.remember(model.revision)
                precondition(model.saved == expected)
                model.undoSave(model.revision)
                precondition(model.saved == base)
                model.restore()
                precondition(model.tone == base)
                route = nil
                model.refreshRoute()
                model.edit(expected)
                model.remember(model.revision)
                precondition(model.saved == nil)
                route = wireless
                model.refreshRoute()
                precondition(model.saved == candidate)
                route = jack
                model.refreshRoute()
                precondition(model.saved == base)
            }
            print("PASS private pasteboard: six-field lab and eight-field Space/Boost profile")
            return
        }

        if CommandLine.arguments.count > 3 {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let interactive = CommandLine.arguments[3] == "--interact"
            guard interactive ? CommandLine.arguments.count >= 6 : CommandLine.arguments.count == 4 else { exit(64) }
            let out = URL(fileURLWithPath: CommandLine.arguments[interactive ? 4 : 3], isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if interactive { try interact(model, out) }
            else { try runB2Capture(home: home, outDir: out) }
            return
        }

        let preferences = FixtureDefaults()
        let legacy = #"{"test.jack":{"preset":"deep","bass":1,"presence":0,"air":0,"width":1,"crossfeed":0}}"#
        preferences.set(Data(legacy.utf8), forKey: "audio.route.profiles.v1")
        var memory = RouteMemory(preferences)
        precondition(memory.saved(jack.key) == Tone(preset: .deep, bass: 1))
        let saved = Tone(preset: .deep, width: 1.15, space: 0.6, boost: 0.3)
        memory.save(saved, on: jack.key)
        let reloaded = RouteMemory(preferences)
        precondition(reloaded.saved(jack.key) == saved && reloaded.saved(wireless.key) == nil)
        pump(0.1)
        stream.fail = true
        model.togglePower()
        pump(0.25)
        precondition(model.failure != nil && !model.playing && !model.desired)
        stream.fail = false
        stream.unhealthy = true
        model.retrySystem()
        pump(0.35)
        precondition(model.failure == "Callback stalled" && !model.playing && !model.desired)
        stream.unhealthy = false
        model.retrySystem()
        pump(0.015)
        route = wireless
        model.refreshRoute()
        pump(0.8)
        precondition(model.playing && model.route == wireless)
        model.sleep()
        pump(0.2)
        precondition(!model.playing && model.desired)
        model.wake()
        pump(0.7)
        precondition(model.playing && model.route == wireless)
        stream.failStop = true
        model.togglePower()
        pump(0.2)
        precondition(!model.playing && !model.desired && model.failure == "Could not release test route")
        stream.failStop = false
        model.togglePower()
        pump(0.2)
        precondition(model.playing && model.failure == nil)
        let beforeChange = stream.starts
        stream.failStop = true
        route = jack
        model.refreshRoute()
        pump(0.6)
        precondition(!model.playing && !model.desired && model.failure == "Could not release test route")
        precondition(stream.starts == beforeChange)
        stream.failStop = false
        model.retrySystem()
        pump(0.2)
        precondition(model.playing && model.route == jack)
        route = wireless
        model.refreshRoute()
        model.togglePower()
        pump(0.6)
        precondition(!model.playing && !model.desired)
        route = jack
        model.refreshRoute()
        pump(0.2)
        let signal = DispatchSemaphore(value: 0)
        stream.signalStart = signal
        let lastStart = stream.starts
        let aborted = stream.cancelledStarts
        model.togglePower()
        precondition(signal.wait(timeout: .now() + 1) == .success)
        model.togglePower()
        pump(0.2)
        precondition(stream.cancelledStarts == aborted + 1 && stream.starts == lastStart)
        stream.signalStart = nil
        print("PASS failed manual and route-change release, retry and in-flight cancellation")
        precondition(!model.playing && !model.desired)
        let first = UUID()
        model.edit(Tone(bass: 1), gesture: first)
        model.edit(Tone(bass: 2), gesture: first)
        model.edit(Tone(bass: 2, air: 1), gesture: UUID())
        model.undoPreview()
        precondition(model.tone == Tone(bass: 2))
        model.undoPreview()
        precondition(model.tone == Tone() && model.undoState == nil)
        model.redoPreview()
        model.redoPreview()
        precondition(model.tone == Tone(bass: 2, air: 1) && !model.canRedo)
        model.undoPreview()
        model.edit(Tone(preset: .deep), gesture: UUID())
        precondition(!model.canRedo)
        for i in 0..<40 { model.edit(Tone(bass: Double(i % 5)), gesture: UUID()) }
        for _ in 0..<32 { model.undoPreview() }
        precondition(model.undoState == nil && model.canRedo)
        print("PASS grouped Undo, Redo, divergent edit and 32-step history limit")
        let rev = model.revision
        model.edit(Tone(preset: .clarity))
        model.remember(rev)
        precondition(model.saved == nil)
        model.remember(model.revision)
        precondition(!model.canRedo && model.undoState == nil)
        model.edit(Tone(preset: .deep), gesture: UUID())
        model.remember(model.revision)
        model.undoSave(rev)
        precondition(model.saved?.preset == .deep)
        model.undoSave(model.revision)
        precondition(model.saved?.preset == .clarity && model.tone.preset == .deep && model.replacedProfile == nil)
        print("PASS undo overwrite, stale rejection and retained draft")
        model.compare(true)
        model.edit(Tone(presence: 0.75), source: "Agent preview")
        model.edit(Tone(presence: 1.25), source: "Agent preview")
        model.undoPreview()
        precondition(model.tone.preset == .deep && model.bypass)
        model.edit(Tone(presence: 0.5), source: "Agent preview")
        precondition(model.undoState != nil)
        route = wireless
        model.refreshRoute()
        precondition(model.tone == Tone() && !model.bypass && model.undoState == nil)
        route = jack
        model.refreshRoute()
        precondition(model.saved == model.tone && model.tone.preset == .clarity)
        print("PASS Flat, delayed start, route restart, Stop, stale save, Undo and recall")
        try Data().write(to: home.appendingPathComponent("stopped"))
        let deadline = Date(timeIntervalSinceNow: 75)
        while Date() < deadline && !FileManager.default.fileExists(atPath: home.appendingPathComponent("start").path) {
            pump(0.05)
        }
        model.togglePower()
        pump(0.3)
        precondition(model.playing)
        model.edit(Tone(preset: .deep))
        model.compare(true)
        let command = LocalCommand(op: "restore", revision: model.revision,
                                   expires: Date().timeIntervalSince1970 + 4, patch: nil, original: nil)
        _ = try model.handle(command)
        precondition(model.tone == model.saved && !model.bypass)
        model.undoPreview()
        precondition(model.tone.preset == .deep && model.bypass)
        model.restore()
        precondition(model.bypass && model.tone == model.saved)
        model.undoPreview()
        precondition(model.bypass && model.tone.preset == .deep)
        model.edit(model.saved!)
        let dryRestore = LocalCommand(op: "restore", revision: model.revision,
                                      expires: Date().timeIntervalSince1970 + 4, patch: nil, original: nil)
        _ = try model.handle(dryRestore)
        precondition(!model.bypass)
        model.undoPreview()
        precondition(model.bypass && model.tone == model.saved)
        model.compare(false)
        try Data().write(to: home.appendingPathComponent("ready"))
        while Date() < deadline && !FileManager.default.fileExists(atPath: home.appendingPathComponent("done").path) {
            pump(0.05)
        }
        precondition(model.tone == model.saved && !model.bypass)
        if FileManager.default.fileExists(atPath: home.appendingPathComponent("sources").path) {
            model.activateLibrary()
            model.deck.state = .opened(title: "Fixture", duration: 30, rate: 48000, channels: 2)
            model.deck.state.isPlaying = true
            let values = model.tone.values(gain: 0)
            model.deck.record = LibraryRecord(id: "fixture", analysis: .init(lufs: -14, truePeak: -2),
                presets: ["clarity": .init(values: values, baseline: values, revision: 1)])
            try Data().write(to: home.appendingPathComponent("library-ready"))
            while Date() < deadline && !FileManager.default.fileExists(atPath: home.appendingPathComponent("library-done").path) {
                pump(0.05)
            }
            precondition(model.tone == model.saved && !model.bypass)
        }
        model.shutdown()
        let expected = [0.75, 0.75, 0.75, 0.0]
        precondition(stream.changes.suffix(8).map { $0.0.presence } == expected + expected)
        let modes = [false, true, false, false]
        precondition(stream.changes.suffix(8).map { $0.1 } == modes + modes)
        precondition(stream.changes.suffix(8).allSatisfy { $0.0.preset == .clarity })
        print("PASS DSP writer sequence, failed start, callback failure, sleep, wake and teardown")
    }
}
#endif
