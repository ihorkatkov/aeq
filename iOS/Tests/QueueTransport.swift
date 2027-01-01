import AVFoundation
import Foundation
import SwiftUI

// LIBRARY_TEST renders a real first PCM block through the shared DSP but
// never activates AVAudioEngine. Read back the tone used by that render.
let ice = Color.blue
enum TestOutput {
    static var route = PhoneRoute(identity: "test", label: "Test", wired: true)
    static var starts: [PhoneTone] = []
    static func started(_ tone: PhoneTone, _ gain: Double) { starts.append(tone) }
}

@main
@MainActor
enum QueueTransportChecks {
    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        let player = OwnedPlayer(cache: URL(fileURLWithPath: env["CACHE"]!))
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = LibrarySession(defaults: defaults)
        player.willPlay = { [weak session] in session?.cancelStart() }
        let folder = URL(fileURLWithPath: env["CACHE"]!).deletingLastPathComponent()
        let store = OfflineLibrary(root: folder.appendingPathComponent("persistent"))
        let cache = OfflineLibrary(root: folder.appendingPathComponent("preload"))
        session.observe(player)
        if CommandLine.arguments.contains("--offline") {
            session.useStore(store, cache: cache)
            session.start(player)
            try await wait { player.connected && player.songs.count == 3 }
            let a = player.songs[0], b = player.songs[1]
            session.choose(a, player: player)
            try await wait { player.playback.isPlaying && player.selection == a }
            precondition(player.client == nil && player.cover != nil && player.setting != nil)
            session.seek(0.5, player: player)
            try await wait { player.playback.position == 0.5 }
            var end = player.playback
            end.position = end.duration
            end.message = "Finished"
            end.isPlaying = false
            player.playback = end
            try await wait { player.selection == b && player.playback.isPlaying }
            session.skip(player, back: true)
            try await wait { player.selection == a && player.playback.isPlaying }
            session.pause(player)
            try await wait { !player.playback.isPlaying }
            TestOutput.route = PhoneRoute(identity: "offline-second-output", label: "Other", wired: true)
            session.routeChanged(player)
            await session.local?.drained()
            await Task.yield()
            session.toggle(player)
            try await wait { player.playback.isPlaying }
            session.pause(player)
            try await wait { !player.playback.isPlaying }
            player.values.bass = 1.5
            session.tune(player)
            await session.save(player)?.value
            let localRecord = try await store.catalog().first { $0.song.id == a.id }
            precondition(localRecord?.record.presets[player.profile.rawValue]?.values.bass == 1.5)
            precondition(localRecord?.localEdits?.contains(player.profile.rawValue) == true)
            print("PASS local route refresh, first resume and persisted phone-only tuning")
            let third = session.downloads[player.songs[2].id]!
            let file = store.root.appendingPathComponent(third.filename)
            var bytes = try Data(contentsOf: file)
            bytes[40] ^= 1
            try bytes.write(to: file)
            do {
                _ = try await store.ready(third)
                throw CocoaError(.fileReadCorruptFile)
            } catch LibraryClient.Failure.invalid {}
            session.removeDownload(third.song, player: player)
            try await wait { session.downloads.count == 2 }
            session.removeDownload(nil, player: player)
            try await wait { session.downloads.isEmpty }
            let remaining = try await store.catalog()
            precondition(remaining.isEmpty && !FileManager.default.fileExists(atPath: file.path))
            session.shutdownLocal()
            print("PASS server stopped, cold offline catalog, artwork, DSP, seek, EOF, previous, corruption and removal")
            return
        }
        player.connect(env["URL"]!, env["TOKEN"]!, remember: false)
        try await wait { player.connected }
        let a = player.songs[0], b = player.songs[1]
        session.choose(a, player: player)
        try await wait { player.selection == a && player.playback.isPlaying }
        session.edit(player) { $0.toggleShuffle() }
        precondition(player.playback.isPlaying && TestOutput.starts.count == 1 && session.queue.current == a.id)
        session.edit(player) { $0.toggleShuffle() }
        session.edit(player) { $0.enqueue(b.id, first: true) }
        var end = player.playback
        end.position = end.duration
        end.message = "Finished"
        end.isPlaying = false
        player.playback = end
        try await wait { player.selection == b && player.playback.isPlaying }
        guard session.queue.manual.isEmpty else { throw CocoaError(.fileReadUnknown) }
        session.skip(player, back: true)
        try await wait { player.selection == a && player.playback.isPlaying }
        session.skip(player, back: false)
        try await wait { player.selection == b && player.playback.isPlaying }
        player.pause()
        try await wait { !player.playback.isPlaying }
        var resume = ListeningQueue()
        resume.start([a.id, b.id], at: a.id, context: .all, shuffle: false)
        resume.elapsed = 0.75
        session.open(resume, player: player, play: false)
        try await wait { player.selection == a && player.playback.position == 0.75 && !player.playback.isPlaying }
        session.toggle(player)
        try await wait { player.playback.isPlaying && player.playback.position == 0.75 }
        print("PASS injected EOF to manual track, Previous and Next, restored seek and offline resume")
        session.edit(player) { $0.loop = .one }
        let starts = TestOutput.starts.count
        player.playback = end
        precondition(session.awaitingRestart)
        try await wait { player.selection == a && player.playback.isPlaying && TestOutput.starts.count > starts }
        precondition(!session.awaitingRestart)
        session.edit(player) { $0.loop = .off }
        session.cancelStart()
        player.playback = end
        precondition(!session.transitioning && player.selection == a)
        player.pause()
        if let worker = player.transport { await worker.drained() }
        session.toggle(player)
        try await wait { player.playback.isPlaying }
        player.playback = end
        session.expireHandoff()
        try await wait { player.selection == b && player.playback.loaded && !player.busy }
        precondition(!player.playback.isPlaying && session.queue.current == b.id)
        player.seek(0.625)
        try await wait { player.playback.position == 0.625 }
        session.checkpoint(player)
        let fresh = OwnedPlayer(cache: URL(fileURLWithPath: env["CACHE"]!))
        let restored = LibrarySession(defaults: defaults)
        restored.observe(fresh)
        fresh.connect(env["URL"]!, env["TOKEN"]!, remember: false)
        try await wait { fresh.selection == b && fresh.playback.position == 0.625 }
        precondition(!fresh.playback.isPlaying && restored.queue.current == b.id)
        fresh.close(disconnect: true)
        print("PASS handoff expiry retains selection and reconnect restores paused timestamp")
        print("PASS noninterrupting shuffle, repeat one and pending handoff cancellation")
        session.useStore(store, cache: cache)
        session.choose(a, player: player)
        try await wait { session.warmed?.asset.song.id == b.id }
        session.edit(player) { $0.toggleShuffle() }
        try await wait { session.warmed?.asset.song.id == session.queue.next()?.current }
        session.edit(player) { $0.enqueue(player.songs[2].id, first: true) }
        try await wait { session.warmed?.asset.song.id == player.songs[2].id }
        session.download([a], player: player)
        try await wait { session.downloading.isEmpty }
        let partial = OwnedPlayer(cache: folder.appendingPathComponent("partial"))
        let restart = LibrarySession(defaults: defaults)
        restart.useStore(store, cache: cache)
        restart.observe(partial)
        var full = ListeningQueue()
        full.start(player.songs.map(\.id), at: a.id, context: .all, shuffle: false)
        full.elapsed = 0.375
        full.enqueue(b.id, first: true)
        full.save(to: defaults)
        restart.start(partial)
        try await wait { partial.playback.position == 0.375 && partial.songs.count == 1 }
        precondition(ListeningQueue.restore(from: defaults) == full)
        partial.connect(env["URL"]!, env["TOKEN"]!, remember: false)
        try await wait { partial.songs.count == 3 && restart.queue.manual.first?.song == b.id }
        precondition(restart.queue.order == full.order)
        guard let api = partial.client, let setting = partial.setting else { throw CocoaError(.fileReadUnknown) }
        var remote = setting.values
        remote.bass = -2
        _ = try await api.record(a, saving: (partial.profile, setting.revision, remote))
        restart.reload(partial)
        try await wait { !partial.busy && partial.values.bass == -2 && restart.downloads[a.id]?.record.presets[partial.profile.rawValue]?.values.bass == -2 }
        restart.toggle(partial)
        try await wait { partial.playback.isPlaying }
        precondition(TestOutput.starts.last?.bass == -2)
        restart.shutdownLocal()
        partial.close(disconnect: true)
        print("PASS partial offline restore retains full queue, reconnect and reload update actual DSP")
        session.download(player.songs, player: player)
        try await wait { session.downloading.isEmpty }
        let assets = try await store.catalog()
        precondition(assets.count == 3)
        let flags = try store.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        precondition(flags.isExcludedFromBackup == true)
        print("PASS verified persistent downloads excluded from backup and context, shuffle and manual prefetch order")

        // Regression test: multi-artist album deduplication, dominant artist / Various Artists, disc/track sequence
        let scoreTracks: [OwnedSong] = [
            OwnedSong(id: String(repeating: "1", count: 64), title: "Epilogue", artist: "Guest B", album: "Synthetic Score", ext: "flac", discNumber: 2, trackNumber: 1),
            OwnedSong(id: String(repeating: "2", count: 64), title: "Main Theme", artist: "Lead Composer", album: "Synthetic Score", ext: "flac", discNumber: 1, trackNumber: 2),
            OwnedSong(id: String(repeating: "3", count: 64), title: "Overture", artist: "Lead Composer", album: "synthetic score ", ext: "flac", discNumber: 1, trackNumber: 1),
            OwnedSong(id: String(repeating: "4", count: 64), title: "Interlude", artist: "Guest A", album: "Synthetic Score", ext: "flac", discNumber: 1, trackNumber: 3),
        ]
        let groupedScore = Dictionary(grouping: scoreTracks, by: AlbumGrouping.groupKey)
        precondition(groupedScore.count == 1, "Multi-artist soundtrack must collapse to 1 album")
        precondition(AlbumGrouping.displayArtist(for: scoreTracks) == "Lead Composer")
        let orderedScore = AlbumGrouping.sortAlbumTracks(scoreTracks)
        precondition(orderedScore.map(\.title) == ["Overture", "Main Theme", "Interlude", "Epilogue"])
        let albumContext = ListeningQueue.Context.album("Synthetic Score", "Lead Composer")
        precondition(scoreTracks.allSatisfy(albumContext.contains))

        let compilation: [OwnedSong] = [
            OwnedSong(id: String(repeating: "a", count: 64), title: "One", artist: "Artist 1", album: "Sampler", ext: "flac"),
            OwnedSong(id: String(repeating: "b", count: 64), title: "Two", artist: "Artist 2", album: "Sampler", ext: "flac"),
            OwnedSong(id: String(repeating: "c", count: 64), title: "Three", artist: "Artist 3", album: "Sampler", ext: "flac"),
            OwnedSong(id: String(repeating: "d", count: 64), title: "Four", artist: "Artist 4", album: "Sampler", ext: "flac"),
        ]
        precondition(Dictionary(grouping: compilation, by: AlbumGrouping.groupKey).count == 1)
        precondition(AlbumGrouping.displayArtist(for: compilation) == "Various Artists")

        let explicitAlbumArtist = compilation.map { s -> OwnedSong in
            var copy = s; copy.albumArtist = "Curated Label"; return copy
        }
        precondition(AlbumGrouping.displayArtist(for: explicitAlbumArtist) == "Curated Label")

        let untagged = [
            OwnedSong(id: String(repeating: "e", count: 64), title: "Loose A", artist: "Artist A", album: "", ext: "wav"),
            OwnedSong(id: String(repeating: "f", count: 64), title: "Loose B", artist: "Artist B", album: "", ext: "wav"),
        ]
        precondition(Dictionary(grouping: untagged, by: AlbumGrouping.groupKey).count == 2)

        // Regression test: Artist deduplication (collab credits, albumArtist, "&" duo preservation, Unicode NFC/whitespace)
        let collabTracks: [OwnedSong] = [
            OwnedSong(id: String(repeating: "1", count: 64), title: "T1", artist: "Duo & Co.", album: "Live Set", ext: "flac", albumArtist: "Duo & Co."),
            OwnedSong(id: String(repeating: "2", count: 64), title: "T2", artist: "Duo & Co., Guest One", album: "Live Set", ext: "flac", albumArtist: "Duo & Co."),
            OwnedSong(id: String(repeating: "3", count: 64), title: "T3", artist: "Duo & Co. feat. Guest Two", album: "Live Set", ext: "flac"),
            OwnedSong(id: String(repeating: "4", count: 64), title: "T4", artist: "duo  &  co. (ft. Guest Three)", album: "Single", ext: "flac"),
            OwnedSong(id: String(repeating: "5", count: 64), title: "T5", artist: "Cafe\u{0301} Noir / Guest", album: "EP", ext: "flac"),
            OwnedSong(id: String(repeating: "6", count: 64), title: "T6", artist: "Caf\u{00E9} Noir", album: "EP", ext: "flac"),
            OwnedSong(id: String(repeating: "7", count: 64), title: "T7", artist: "Soloist, Feature", album: "Sampler", ext: "flac", albumArtist: "Various Artists"),
        ]
        let groupedArtists = Dictionary(grouping: collabTracks, by: AlbumGrouping.artistGroupKey)
        precondition(groupedArtists.count == 3, "Expected 3 deduplicated artists (Duo & Co., Café Noir, Soloist), got \(groupedArtists.count)")
        let duoContext = ListeningQueue.Context.artist("Duo & Co.")
        precondition(collabTracks.prefix(4).allSatisfy(duoContext.contains))
        precondition(AlbumGrouping.primaryArtist(for: collabTracks[6]) == "Soloist")
        print("PASS album & artist deduplication, dominant artist / Various Artists, NFC normalization, disc/track order")

        // Regression test: live 4-band audio meter (silence vs 60 Hz bass vs 8000 Hz treble + smooth decay)
        var analyzer = AudioBandAnalyzer(sampleRate: 48000)
        let silenceSamples = [Float](repeating: 0, count: 4800 * 2)
        let silentOut = analyzer.analyzeInterleaved(silenceSamples)
        precondition(silentOut.bands.allSatisfy { $0 <= 0.001 } && silentOut.rms <= 0.001)
        analyzer.reset()
        var bassSamples = [Float](repeating: 0, count: 4800 * 2)
        for i in 0..<4800 {
            let s = Float(0.35 * sin(2.0 * .pi * 60.0 * Double(i) / 48000.0))
            bassSamples[2 * i] = s; bassSamples[2 * i + 1] = s
        }
        let bassOut = analyzer.analyzeInterleaved(bassSamples)
        precondition(bassOut.bands[0] > 0.70 && bassOut.bands[3] < 0.05)
        analyzer.reset()
        var trebleSamples = [Float](repeating: 0, count: 4800 * 2)
        for i in 0..<4800 {
            let s = Float(0.35 * sin(2.0 * .pi * 8000.0 * Double(i) / 48000.0))
            trebleSamples[2 * i] = s; trebleSamples[2 * i + 1] = s
        }
        let trebleOut = analyzer.analyzeInterleaved(trebleSamples)
        precondition(trebleOut.bands[3] > 0.70 && trebleOut.bands[0] < 0.05)
        print("PASS iOS live audio band meter (silence=~0, 60Hz bass, 8kHz treble)")

        // Regression test: Two-Tier Persistent EQ inheritance + reload persistence (Headphone Default vs Per-Song Override)
        let eqSuite = "aeq.ios.eqtiers.\(UUID().uuidString)"
        let eqDefaults = UserDefaults(suiteName: eqSuite)!
        defer { eqDefaults.removePersistentDomain(forName: eqSuite) }
        let eqPlayer = OwnedPlayer(cache: folder.appendingPathComponent("eq-cache"), defaults: eqDefaults)
        let eqSession = LibrarySession(defaults: eqDefaults)
        eqSession.observe(eqPlayer)
        let song1 = OwnedSong(id: String(repeating: "1", count: 64), title: "S1", artist: "A", album: "Al", ext: "flac")
        let song2 = OwnedSong(id: String(repeating: "2", count: 64), title: "S2", artist: "A", album: "Al", ext: "flac")
        let base1 = LibraryValues(bass: 0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -6.0)
        let base2 = LibraryValues(bass: 0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -2.0)
        let rec1 = LibraryRecord(id: song1.id, analysis: .init(lufs: -10, truePeak: -1),
                                 presets: Dictionary(uniqueKeysWithValues: Reference.allCases.map { ($0.rawValue, .init(values: base1, baseline: base1, revision: 0)) }))
        let customSony2 = LibraryValues(bass: -1.5, presence: 1.0, air: 0.5, width: 1.05, crossfeed: 0.12, space: 0.50, boost: 0.35, gain: -4.0)
        var presets2 = Dictionary(uniqueKeysWithValues: Reference.allCases.map { ($0.rawValue, LibraryRecord.Setting(values: base2, baseline: base2, revision: 0)) })
        presets2["sony"] = .init(values: customSony2, baseline: base2, revision: 1)
        let rec2 = LibraryRecord(id: song2.id, analysis: .init(lufs: -14, truePeak: -1), presets: presets2)

        eqPlayer.change(.airpods)
        // Factory tier regression: NO song override and NO headphone default must NOT double -16 LUFS baseline gain!
        eqPlayer.selection = song1
        eqPlayer.record = rec1
        eqPlayer.applyResolvedEQ(syncScope: true)
        precondition(eqPlayer.activeEQTier == .factoryBaseline && eqPlayer.eqScope == .headphoneDefault && !eqPlayer.dirty)
        precondition(eqPlayer.values.gain == 0.0 && eqPlayer.effectiveGain == -6.0,
                     "Factory tier must keep relative gain 0 and effectiveGain -6.0 (not doubled!), got values.gain=\(eqPlayer.values.gain) eff=\(eqPlayer.effectiveGain)")
        // Scope switch while clean: headphoneDefault <-> songOverride preserves exact -6.0 dB loudness and stays clean
        eqPlayer.switchEQScope(.songOverride)
        precondition(eqPlayer.values.gain == -6.0 && eqPlayer.effectiveGain == -6.0 && !eqPlayer.dirty)
        // Scope switch while dirty: preserves effective loudness (-8.0 dB) cleanly in both directions
        eqPlayer.values.gain = -8.0
        precondition(eqPlayer.dirty && eqPlayer.effectiveGain == -8.0)
        eqSession.keepDraft(eqPlayer)
        eqPlayer.switchEQScope(.headphoneDefault)
        precondition(eqPlayer.values.gain == -2.0 && eqPlayer.effectiveGain == -8.0)
        eqPlayer.switchEQScope(.songOverride)
        precondition(eqPlayer.values.gain == -8.0 && eqPlayer.effectiveGain == -8.0)
        // Draft restore preserves both scope and values
        eqPlayer.applyResolvedEQ(syncScope: true)
        precondition(eqPlayer.eqScope == .headphoneDefault && !eqPlayer.dirty && eqSession.canRestore(eqPlayer))
        eqSession.restoreDraft(eqPlayer)
        precondition(eqPlayer.eqScope == .songOverride && eqPlayer.values.gain == -8.0 && eqPlayer.effectiveGain == -8.0)

        eqPlayer.change(.sony)
        eqPlayer.switchEQScope(.headphoneDefault)
        eqPlayer.values = LibraryValues(bass: 2.5, presence: -0.5, air: 1.25, width: 1.15, crossfeed: 0.20, space: 0.30, boost: 0.25, gain: -1.0)
        eqPlayer.saveHeadphoneDefault()
        // Song 1 (no song override) inherits Sony Headphone Default + combines -6.0 LUFS with -1.0 headphone gain
        eqPlayer.selection = song1
        eqPlayer.record = rec1
        eqPlayer.applyResolvedEQ(syncScope: true)
        precondition(eqPlayer.activeEQTier == .headphoneDefault && eqPlayer.values.space == 0.30 && eqPlayer.values.crossfeed == 0.20 && eqPlayer.values.boost == 0.25 && eqPlayer.effectiveGain == -7.0)
        // Song 2 (has Sony override rev=1) uses Per-Song Override
        eqPlayer.selection = song2
        eqPlayer.record = rec2
        eqPlayer.applyResolvedEQ(syncScope: true)
        precondition(eqPlayer.activeEQTier == .songOverride && eqPlayer.values == customSony2 && eqPlayer.effectiveGain == -4.0)
        // Switching from Song 2 override to headphoneDefault scope cleanly uses Sony default relative gain (-1.0) + baseline (-2.0) = -3.0!
        eqPlayer.switchEQScope(.headphoneDefault)
        precondition(eqPlayer.values.gain == -1.0 && eqPlayer.effectiveGain == -3.0 && !eqPlayer.dirty)
        eqPlayer.switchEQScope(.songOverride)
        precondition(eqPlayer.values == customSony2 && eqPlayer.effectiveGain == -4.0 && !eqPlayer.dirty)
        // Clearing Song 2 override reverts immediately to Sony Headphone Default
        eqSession.clearSongOverride(eqPlayer)
        precondition(eqPlayer.activeEQTier == .headphoneDefault && eqPlayer.values.bass == 2.5 && eqPlayer.values.space == 0.30 && eqPlayer.effectiveGain == -3.0)
        // Toggle On/Off persists across reload!
        eqSession.compare(eqPlayer) // original = true (Off)
        precondition(eqSession.original == true)
        let reloadedPlayer = OwnedPlayer(cache: folder.appendingPathComponent("eq-cache2"), defaults: eqDefaults)
        let reloadedSession = LibrarySession(defaults: eqDefaults)
        precondition(reloadedPlayer.profile == .sony)
        precondition(reloadedPlayer.headphoneDefaults[.sony]?.space == 0.30 && reloadedPlayer.headphoneDefaults[.sony]?.crossfeed == 0.20 && reloadedPlayer.headphoneDefaults[.sony]?.boost == 0.25)
        precondition(reloadedSession.original == true)
        // Disconnect clears account-scoped cached headphone defaults
        reloadedPlayer.close(disconnect: true)
        precondition(reloadedPlayer.headphoneDefaults.isEmpty)
        let afterDisconnect = OwnedPlayer(cache: folder.appendingPathComponent("eq-cache3"), defaults: eqDefaults)
        precondition(afterDisconnect.headphoneDefaults.isEmpty)
        print("PASS iOS two-tier persistent EQ (factory gain, scope switching, draft scope, inheritance, clear override, reload, disconnect)")

        // --- Audit-6d15cda5 iOS Client Regression Suite (§4a Off Parity, §4c Refresh Dirty Check, §3 Two-Client Versioned DELETE/409/404) ---
        try await runAuditClientSuite(folder: folder)

        player.close(disconnect: true)
    }

    private final class AuditLoopbackServer: @unchecked Sendable {
        struct PresetState: Codable {
            var baseline: [String: Double]
            var values: [String: Double]
            var revision: Int
            var active: Bool
        }
        let token: String
        let port: UInt16
        private let listenFD: Int32
        private let queue = DispatchQueue(label: "aeq.ios.test.audit.http")
        private let lock = NSLock()
        private var stopped = false
        private var headphoneProfiles: [String: [String: Any]] = [:]
        private var trackPresets: [String: [String: PresetState]] = [:]
        private let stateFile: URL?
        var legacyDeleteStatus: Int?
        var listDelayMs: Int = 0
        var conflictOmitsCurrent = false
        var failTrackGet = false

        init(token: String, songs: [OwnedSong], stateFile: URL? = nil, legacyDeleteStatus: Int? = nil) throws {
            self.token = token
            self.stateFile = stateFile
            self.legacyDeleteStatus = legacyDeleteStatus
            if let stateFile, let data = try? Data(contentsOf: stateFile),
               let loaded = try? JSONDecoder().decode([String: [String: PresetState]].self, from: data) {
                trackPresets = loaded
            } else {
                for song in songs {
                    var map: [String: PresetState] = [:]
                    for ref in Reference.allCases {
                        let base: [String: Double] = [
                            "bass": 0, "presence": 0, "air": 0, "width": 1.0,
                            "crossfeed": 0, "space": 0, "boost": 0, "gain": -6.0
                        ]
                        map[ref.rawValue] = PresetState(baseline: base, values: base, revision: 0, active: false)
                    }
                    trackPresets[song.id] = map
                }
            }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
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
            guard bound == 0, Darwin.listen(fd, 16) == 0 else { Darwin.close(fd); throw CocoaError(.fileReadUnknown) }
            var boundAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &boundAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &len) }
            }
            self.listenFD = fd
            self.port = UInt16(bigEndian: boundAddr.sin_port)
            persist()
            queue.async { [weak self] in
                while let self {
                    self.lock.lock(); let done = self.stopped; self.lock.unlock()
                    if done { break }
                    var caddr = sockaddr_in(); var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let c = withUnsafeMutablePointer(to: &caddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(self.listenFD, $0, &clen) }
                    }
                    if c < 0 { break }
                    self.handle(client: c)
                    Darwin.close(c)
                }
            }
        }

        func stop() {
            lock.lock(); stopped = true; lock.unlock()
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }

        private func persist() {
            guard let stateFile, let data = try? JSONEncoder().encode(trackPresets) else { return }
            try? data.write(to: stateFile, options: .atomic)
        }

        private func recordJSON(songID: String, deleted: Bool = false) -> [String: Any] {
            var presetsObj: [String: Any] = [:]
            var overrides: [String] = []
            if let map = trackPresets[songID] {
                for (k, entry) in map {
                    presetsObj[k] = [
                        "baseline": entry.baseline, "values": entry.values,
                        "revision": entry.revision, "active": entry.active, "overridden": entry.active
                    ]
                    if entry.active { overrides.append(k) }
                }
            }
            var out: [String: Any] = [
                "id": songID, "analysis": ["lufs": -10.0, "truePeak": -0.5],
                "presets": presetsObj, "overrides": overrides.sorted()
            ]
            if deleted { out["deleted"] = true }
            return out
        }

        private func handle(client: Int32) {
            var raw = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            var headerEnd: Int?; var contentLength = 0
            while true {
                let n = Darwin.read(client, &buf, buf.count)
                if n <= 0 { break }
                raw.append(buf, count: n)
                if headerEnd == nil, let range = raw.range(of: Data("\r\n\r\n".utf8)) {
                    headerEnd = range.upperBound
                    let head = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
                    for line in head.split(separator: "\r\n") {
                        let p = line.split(separator: ":", maxSplits: 1)
                        if p.count == 2 && p[0].lowercased() == "content-length" {
                            contentLength = Int(p[1].trimmingCharacters(in: .whitespaces)) ?? 0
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
            let target = String(parts[1]).split(separator: "?", maxSplits: 1).map(String.init)
            let path = target[0]
            var query: [String: String] = [:]
            if target.count == 2 {
                for pair in target[1].split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if kv.count == 2 { query[kv[0]] = kv[1] }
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

            func sendJSON(_ status: Int, _ obj: Any) {
                let payload = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
                let head = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                var resp = Data(head.utf8); resp.append(payload)
                resp.withUnsafeBytes { ptr in
                    var sent = 0
                    while sent < resp.count {
                        let w = Darwin.write(client, ptr.baseAddress!.advanced(by: sent), resp.count - sent)
                        if w <= 0 { break }
                        sent += w
                    }
                }
            }

            guard headers["authorization"] == "Bearer " + token else { sendJSON(401, ["error": "unauthorized"]); return }
            lock.lock(); defer { lock.unlock() }

            if path == "/v1/headphone-profiles" && method == "GET" {
                let delay = listDelayMs
                if delay > 0 { lock.unlock(); Thread.sleep(forTimeInterval: Double(delay) / 1000.0); lock.lock() }
                sendJSON(200, ["profiles": headphoneProfiles]); return
            }
            if path.hasPrefix("/v1/headphone-profiles/") {
                let hp = String(path.dropFirst("/v1/headphone-profiles/".count))
                if method == "PUT" {
                    let dict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
                    let curRev = (headphoneProfiles[hp]?["revision"] as? Int) ?? 0
                    if let exp = dict["expectedRevision"] as? Int, exp != curRev, let cur = headphoneProfiles[hp] {
                        sendJSON(409, ["error": "conflict", "current": cur]); return
                    }
                    let updated: [String: Any] = [
                        "headphone": hp, "bass": (dict["bass"] as? Double) ?? 0,
                        "presence": (dict["presence"] as? Double) ?? 0, "air": (dict["air"] as? Double) ?? 0,
                        "width": (dict["width"] as? Double) ?? 1.0, "crossfeed": (dict["crossfeed"] as? Double) ?? 0,
                        "space": (dict["space"] as? Double) ?? 0, "boost": (dict["boost"] as? Double) ?? 0,
                        "gain": (dict["gain"] as? Double) ?? 0, "revision": curRev + 1, "updatedAt": "2027-01-01T17:00:00Z"
                    ]
                    headphoneProfiles[hp] = updated
                    sendJSON(200, updated); return
                }
            }
            if path.hasPrefix("/tracks/") {
                let segs = path.dropFirst("/tracks/".count).split(separator: "/").map(String.init)
                if segs.count == 1 && method == "GET", trackPresets[segs[0]] != nil {
                    if failTrackGet { sendJSON(500, ["error": "db_unavailable"]); return }
                    sendJSON(200, recordJSON(songID: segs[0])); return
                }
                if segs.count == 3 && segs[1] == "presets", var map = trackPresets[segs[0]], var entry = map[segs[2]] {
                    if method == "PATCH" {
                        let dict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Double] ?? [:]
                        if let exp = dict["revision"].map(Int.init), exp != entry.revision {
                            sendJSON(409, ["error": "revision_conflict", "current": recordJSON(songID: segs[0])]); return
                        }
                        var next = entry.values
                        for k in ["bass", "presence", "air", "width", "crossfeed", "space", "boost", "gain"] {
                            if let v = dict[k] { next[k] = v }
                        }
                        entry = PresetState(baseline: entry.baseline, values: next, revision: entry.revision + 1, active: true)
                        map[segs[2]] = entry; trackPresets[segs[0]] = map; persist()
                        sendJSON(200, recordJSON(songID: segs[0])); return
                    }
                    if method == "DELETE" {
                        if let code = legacyDeleteStatus { sendJSON(code, ["error": "not found"]); return }
                        let bodyDict = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
                        let exp: Int? = query["expectedRevision"].flatMap(Int.init) ?? (bodyDict?["expectedRevision"] as? Int)
                        if let exp, exp != entry.revision {
                            if conflictOmitsCurrent {
                                sendJSON(409, ["error": "revision_conflict"])
                            } else {
                                sendJSON(409, ["error": "revision_conflict", "current": recordJSON(songID: segs[0])])
                            }
                            return
                        }
                        let nextRev = entry.active ? entry.revision + 1 : entry.revision
                        entry = PresetState(baseline: entry.baseline, values: entry.baseline, revision: nextRev, active: false)
                        map[segs[2]] = entry; trackPresets[segs[0]] = map; persist()
                        sendJSON(200, recordJSON(songID: segs[0], deleted: true)); return
                    }
                }
            }
            sendJSON(404, ["error": "not found"])
        }
    }

    private static func runAuditClientSuite(folder: URL) async throws {
        // 1. Audit §4a & P2-11 — Synthetic PCM Off Parity using REAL LibrarySession production adapter
        let wavURL = folder.appendingPathComponent("ios-audit-off.wav")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 48000 * 2)!
        buf.frameLength = 48000 * 2
        let ch = buf.floatChannelData!
        for i in 0..<Int(buf.frameLength) {
            let s = Float(0.1 * sin(2.0 * .pi * 997.0 * Double(i) / 48000.0))
            ch[0][i] = s; ch[1][i] = s
        }
        do {
            let wav = try AVAudioFile(forWriting: wavURL, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            try wav.write(from: buf)
        }
        let parityDefaultsName = "aeq.ios.audit.parity.\(UUID().uuidString)"
        let parityDefaults = UserDefaults(suiteName: parityDefaultsName)!
        defer { parityDefaults.removePersistentDomain(forName: parityDefaultsName) }
        let parityPlayer = OwnedPlayer(cache: folder.appendingPathComponent("parity"), defaults: parityDefaults)
        let paritySession = LibrarySession(defaults: parityDefaults)
        paritySession.observe(parityPlayer)
        let vals = LibraryValues(bass: 1.5, presence: -0.5, air: 0.75, width: 1.0, crossfeed: 0, space: 0.25, boost: 0.30, gain: -6.0)
        parityPlayer.profile = .sony
        parityPlayer.eqScope = .songOverride
        parityPlayer.values = vals
        let iosOn = paritySession.renderSettings(for: parityPlayer)
        paritySession.compare(parityPlayer) // Off (original = true)
        let iosOff = paritySession.renderSettings(for: parityPlayer)
        // P1-04: OwnedPlayer.currentRenderSettings() MUST respect LibrarySession.original == true!
        precondition(parityPlayer.currentRenderSettings().tone.bypass == true && parityPlayer.currentRenderSettings().gain == -6.0,
                     "OwnedPlayer must stay bypassed while LibrarySession.original is true")
        let macOn = PhoneTone.libraryRender(values: vals, headphone: .sony, effectiveGain: -6.0, bypass: false, enabled: true)
        let macOff = PhoneTone.libraryRender(values: vals, headphone: .sony, effectiveGain: -6.0, bypass: false, enabled: false)
        let macPCM = try FileTransport.offlineTransitionSamples(wavURL, initialTone: macOn.tone, initialGain: macOn.gain,
                                                                nextTone: macOff.tone, nextGain: macOff.gain, switchAfterBlocks: 10)
        let iosPCM = try FileTransport.offlineTransitionSamples(wavURL, initialTone: iosOn.tone, initialGain: iosOn.gain,
                                                                nextTone: iosOff.tone, nextGain: iosOff.gain, switchAfterBlocks: 10)
        precondition(macPCM.count == iosPCM.count && !macPCM.isEmpty)
        for i in (48000 * 2)..<macPCM.count { precondition(macPCM[i] == iosPCM[i]) }
        print("PASS iOS Audit §4a Mac/iOS Off post-transition PCM parity + OwnedPlayer bypass guard")

        // 2. Audit §4c — refreshHeadphoneProfiles() dirty check timing + in-flight local edit + no live playback jump
        let token = String(repeating: "f", count: 40)
        let songID = String(repeating: "a", count: 64)
        let song = OwnedSong(id: songID, title: "Audit iOS Track", artist: "Artist", album: "Album", ext: "flac")
        let stateFile = folder.appendingPathComponent("ios-audit-state.json")
        var server = try AuditLoopbackServer(token: token, songs: [song], stateFile: stateFile)
        defer { server.stop() }
        var addr = "http://127.0.0.1:\(server.port)"

        let d1Name = "aeq.ios.audit.c1.\(UUID().uuidString)"
        let d2Name = "aeq.ios.audit.c2.\(UUID().uuidString)"
        let d1 = UserDefaults(suiteName: d1Name)!
        let d2 = UserDefaults(suiteName: d2Name)!
        defer {
            d1.removePersistentDomain(forName: d1Name)
            d2.removePersistentDomain(forName: d2Name)
        }

        let client1 = OwnedPlayer(cache: folder.appendingPathComponent("c1"), defaults: d1)
        let client2 = OwnedPlayer(cache: folder.appendingPathComponent("c2"), defaults: d2)
        var api1 = try LibraryClient(address: addr, token: token)
        var hp1 = try HeadphoneProfileClient(address: addr, token: token)
        var api2 = try LibraryClient(address: addr, token: token)
        var hp2 = try HeadphoneProfileClient(address: addr, token: token)
        client1.headphoneClientOverride = hp1
        client2.headphoneClientOverride = hp2

        // (a) Clean profile refreshed cleanly with zero spurious dirty state
        _ = try await hp1.put(.sony, values: LibraryValues(bass: 2.5, presence: 0, air: 0.75, width: 1.0, crossfeed: 0, space: 0.35, boost: 0.0, gain: -6.0))
        client1.selection = song
        client1.record = try await api1.record(song)
        client1.change(.sony)
        precondition(!client1.dirty && client1.activeEQTier == .factoryBaseline)
        await client1.refreshHeadphoneProfiles()
        precondition(!client1.dirty && client1.activeEQTier == .headphoneDefault && client1.values.bass == 2.5 && client1.effectiveGain == -12.0,
                     "Clean refresh must update values with dirty==false, got dirty=\(client1.dirty) bass=\(client1.values.bass)")

        // (b) Genuine local edit made while refresh is in-flight is preserved!
        server.listDelayMs = 120
        _ = try await hp2.put(.sony, values: LibraryValues(bass: 1.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.1, boost: 0.0, gain: -6.0), expectedRevision: 1)
        let inFlight = Task { await client1.refreshHeadphoneProfiles() }
        try await Task.sleep(for: .milliseconds(30))
        client1.values.bass = 4.25
        await inFlight.value
        server.listDelayMs = 0
        precondition(client1.dirty && client1.values.bass == 4.25,
                     "Local edit made during in-flight refresh must NOT be overwritten, got bass=\(client1.values.bass)")
        client1.applyResolvedEQ(syncScope: true)
        precondition(!client1.dirty && client1.values.bass == 1.0 && client1.effectiveGain == -12.0)

        // (c) Active track playing NEVER experiences a sudden volume jump from a louder remote profile!
        client1.playback = PhonePlayback(duration: 180, position: 10, isPlaying: true)
        _ = try await hp2.put(.sony, values: LibraryValues(bass: 1.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.1, boost: 0.75, gain: 0.0), expectedRevision: 2)
        await client1.refreshHeadphoneProfiles()
        precondition(!client1.dirty && client1.values.boost == 0.0 && client1.effectiveGain == -12.0,
                     "Active playing track must NOT jump louder mid-playback (got boost=\(client1.values.boost) eff=\(client1.effectiveGain))")
        // Pausing promotes the deferred remote profile cleanly and notifies LibrarySession.tune()
        var tuneCallbackFired = false
        client1.onTuneRequested = { tuneCallbackFired = true }
        client1.receivePlayback(PhonePlayback(duration: 180, position: 10, isPlaying: false))
        precondition(!client1.dirty && client1.values.boost == 0.75 && client1.effectiveGain == -6.0 && tuneCallbackFired,
                     "Deferred profile must promote cleanly once playback pauses and trigger onTuneRequested")
        // P1-01: Defer -> offline Save -> pause MUST NOT overwrite newer Save with stale deferred profile!
        client1.playback = PhonePlayback(duration: 180, position: 10, isPlaying: true)
        _ = try await hp2.put(.sony, values: LibraryValues(bass: 0.5, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0, boost: 0.90, gain: 0.0), expectedRevision: 3)
        await client1.refreshHeadphoneProfiles() // deferred
        client1.headphoneClientOverride = nil // offline Save
        client1.values.bass = 3.25
        client1.values.boost = 0.25
        client1.values.gain = -2.0
        _ = client1.saveHeadphoneDefault()
        client1.receivePlayback(PhonePlayback(duration: 180, position: 10, isPlaying: false))
        precondition(client1.headphoneDefaults[.sony]?.bass == 3.25, "Deferred refresh must NOT overwrite newer offline Save on iOS")
        // Reconnect and verify Defer -> Reset -> pause MUST NOT resurrect deleted profile!
        client1.headphoneClientOverride = hp1
        client1.playback = PhonePlayback(duration: 180, position: 10, isPlaying: true)
        _ = try await hp2.put(.sony, values: LibraryValues(bass: 1.5, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0, boost: 0.95, gain: 0.0), expectedRevision: 4)
        await client1.refreshHeadphoneProfiles() // deferred
        await client1.resetHeadphoneDefault()?.value
        client1.receivePlayback(PhonePlayback(duration: 180, position: 10, isPlaying: false))
        precondition(client1.headphoneDefaults[.sony] == nil, "Deferred refresh must NOT resurrect Reset profile on iOS")
        // Restore Sony default for subsequent tests
        _ = try await hp1.put(.sony, values: LibraryValues(bass: 1.0, presence: 0, air: 0, width: 1.0, crossfeed: 0, space: 0.1, boost: 0.0, gain: -2.0))
        await client1.refreshHeadphoneProfiles()
        client1.onTuneRequested = nil
        print("PASS iOS Audit §4c refreshHeadphoneProfiles (clean zero-dirty, in-flight edit preserved, no live jump, P1-01 Save/Reset invalidation, P2-07 local tune callback)")

        // 3. Audit §3 — Two-client versioned DELETE, server restart, re-delete, save-after-delete, 409 conflict, legacy 404/405
        // Client 1 saves Sony override rev 0 -> 1 (active: true)
        client1.record = try await api1.record(song, saving: (.sony, 0, LibraryValues(bass: -2.0, presence: 1.0, air: 0, width: 1, crossfeed: 0, space: 0.4, boost: 0.2, gain: -8.0)))
        client1.applyResolvedEQ(syncScope: true)
        precondition(client1.hasSongOverride && client1.record?.presets["sony"]?.revision == 1)

        // Client 2 (clean cache) fetches and sees active override rev=1
        client2.selection = song
        client2.record = try await api2.record(song)
        client2.change(.sony)
        precondition(client2.hasSongOverride && client2.activeEQTier == .songOverride)

        // Client 1 clears override (DELETE ?expectedRevision=1 -> rev 2, active: false)
        await client1.clearSongOverride()?.value
        precondition(!client1.hasSongOverride && client1.record?.presets["sony"]?.revision == 2 && client1.record?.presets["sony"]?.active == false)
        precondition(client1.message == "Using Sony WH default")

        // Server restart from persisted disk state!
        server.stop()
        server = try AuditLoopbackServer(token: token, songs: [song], stateFile: stateFile)
        addr = "http://127.0.0.1:\(server.port)"
        api1 = try LibraryClient(address: addr, token: token); hp1 = try HeadphoneProfileClient(address: addr, token: token)
        api2 = try LibraryClient(address: addr, token: token); hp2 = try HeadphoneProfileClient(address: addr, token: token)
        client1.headphoneClientOverride = hp1; client2.headphoneClientOverride = hp2

        // Client 2 fresh readback after restart: rev=2, active=false -> NOT active!
        client2.record = try await api2.record(song)
        client2.applyResolvedEQ(syncScope: true)
        precondition(!client2.hasSongOverride && client2.record?.presets["sony"]?.revision == 2 && client2.record?.presets["sony"]?.active == false)

        // Idempotent re-delete at rev=2 keeps rev=2 (matches Server a909937 contract!)
        let redeleted = try await hp1.clearSongOverride(songID: songID, headphone: .sony, expectedRevision: 2)
        precondition(redeleted.presets["sony"]?.revision == 2 && redeleted.presets["sony"]?.active == false)

        // Save new override after delete (rev 2 -> 3, active: true)
        client1.record = try await api1.record(song, saving: (.sony, 2, LibraryValues(bass: 3.0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.2, boost: 0.1, gain: -7.0)))
        client1.applyResolvedEQ(syncScope: true)
        precondition(client1.hasSongOverride && client1.record?.presets["sony"]?.revision == 3)

        // Client 2 edits to rev 4 (bass=-2.5); stale Client 1 (rev 3) calls clearSongOverride -> 409 Conflict!
        client2.record = try await api2.record(song, saving: (.sony, 3, LibraryValues(bass: -2.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.1, boost: 0.1, gain: -9.0)))
        await client1.clearSongOverride()?.value
        precondition(client1.hasSongOverride && client1.record?.presets["sony"]?.revision == 4 && client1.values.bass == -2.5,
                     "409 conflict on iOS DELETE must reload newer rev 4 without wiping Client 2's edit")
        precondition(client1.message.contains("another device"))

        // P2-08: 409 Conflict with LOUDER remote edit while playing must NOT raise live output mid-playback!
        client1.playback = PhonePlayback(duration: 180, position: 15, isPlaying: true)
        client2.record = try await api2.record(song, saving: (.sony, 4, LibraryValues(bass: -2.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0.1, boost: 0.85, gain: -1.0)))
        await client1.clearSongOverride()?.value
        precondition(client1.record?.presets["sony"]?.revision == 5 && client1.values.boost <= 0.1 && client1.effectiveGain <= -8.0,
                     "Louder 409 conflict while playing must NOT raise live boost/gain mid-playback")
        precondition(client1.message.contains("louder"))
        client1.playback = PhonePlayback(duration: 180, position: 15, isPlaying: false)

        // P2-09: 409 Conflict omitting `current` when fallback GET fails must report honest reload failure!
        server.conflictOmitsCurrent = true
        server.failTrackGet = true
        client2.record = try await api2.record(song, saving: (.sony, 5, LibraryValues(bass: 0.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -6.0)))
        await client1.clearSongOverride()?.value
        precondition(client1.message.contains("reload failed"), "Failed 409 GET fallback must report reload failed, got: \(client1.message)")
        server.conflictOmitsCurrent = false
        server.failTrackGet = false

        // P1-03: Offline Save on revision 0 -> Clear -> reopen must clear active override cleanly!
        let offFolder = folder.appendingPathComponent("p1-03-offline")
        let offStore = OfflineLibrary(root: offFolder)
        let offPreload = OfflineLibrary(root: folder.appendingPathComponent("p1-03-preload"))
        let offSession = LibrarySession(defaults: nil)
        offSession.useStore(offStore, cache: offPreload)
        let offPlayer = OwnedPlayer(cache: folder.appendingPathComponent("p1-03-owned"), defaults: nil)
        offSession.observe(offPlayer)
        let offSong = OwnedSong(id: String(repeating: "9", count: 64), title: "OffRev0", artist: "A", album: "Al", ext: "wav")
        let base0 = LibraryValues(bass: 0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -6.0)
        let rec0 = LibraryRecord(id: offSong.id, analysis: .init(lufs: -10, truePeak: -1),
                                 presets: Dictionary(uniqueKeysWithValues: Reference.allCases.map {
                                     ($0.rawValue, LibraryRecord.Setting(values: base0, baseline: base0, revision: 0, active: false, overridden: false))
                                 }), overrides: [])
        let audioDest = offFolder.appendingPathComponent("\(offSong.id).wav")
        try FileManager.default.createDirectory(at: offFolder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: wavURL, to: audioDest)
        let audioBytes = (try? FileManager.default.attributesOfItem(atPath: audioDest.path)[.size] as? Int64) ?? 1024
        let seededAsset = OfflineLibrary.Asset(song: offSong, record: rec0, localEdits: nil, bytes: audioBytes, ordinal: 0)
        try await offStore.write(seededAsset)
        offSession.start(offPlayer)
        try await wait { offSession.downloads[offSong.id] != nil }
        offPlayer.selection = offSong
        offPlayer.record = rec0
        offPlayer.change(.sony)
        offPlayer.switchEQScope(.songOverride)
        offPlayer.values.bass = 3.0
        await offSession.save(offPlayer)?.value
        precondition(offPlayer.hasSongOverride && offPlayer.record?.presets["sony"]?.revision == 0 && offPlayer.record?.presets["sony"]?.active == true)
        await offSession.clearSongOverride(offPlayer)?.value
        precondition(!offPlayer.hasSongOverride && offPlayer.record?.presets["sony"]?.active == false,
                     "Offline rev-0 override clear must deactivate active flag cleanly")
        let reloadedAssets = try await offStore.catalog()
        let reloadedOff = reloadedAssets.first(where: { $0.song.id == offSong.id })
        precondition(reloadedOff?.record.presets["sony"]?.active == false && reloadedOff?.localEdits?.contains("sony") != true,
                     "Cleared offline rev-0 override must stay inactive after reload")

        // Legacy 404 & 405 servers show honest local-only status
        for (idx, legacyCode) in [404, 405].enumerated() {
            let legacySong = OwnedSong(id: String(repeating: idx == 0 ? "b" : "c", count: 64),
                                       title: "Legacy \(legacyCode)", artist: "Artist", album: "Album", ext: "flac")
            let legacyServer = try AuditLoopbackServer(token: token, songs: [legacySong], legacyDeleteStatus: legacyCode)
            defer { legacyServer.stop() }
            let legacyAddr = "http://127.0.0.1:\(legacyServer.port)"
            let legacyAPI = try LibraryClient(address: legacyAddr, token: token)
            let legacyHP = try HeadphoneProfileClient(address: legacyAddr, token: token)
            client1.headphoneClientOverride = legacyHP
            client1.selection = legacySong
            client1.record = try await legacyAPI.record(legacySong, saving: (.sony, 0, LibraryValues(bass: 1.5, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0, gain: -6.0)))
            client1.applyResolvedEQ(syncScope: true)
            precondition(client1.hasSongOverride)
            await client1.clearSongOverride()?.value
            precondition(!client1.hasSongOverride)
            precondition(client1.message == "Reset locally — server does not support synced override reset",
                         "Legacy \(legacyCode) must report honest status, got: \(client1.message)")
        }
        print("PASS iOS Audit §3 two-client versioned DELETE, restart, re-delete, save-after-delete, 409 refresh, legacy 404/405 status")
    }
}
