import AppKit
import Combine
import Foundation
import WidgetKit

/// Host-side bridge in AEQ.app that publishes lightweight state + thumbnails to the shared
/// App Group container and executes interactive WidgetKit AppIntent commands while running
/// without activating AEQ.
final class WidgetBridge {
    private let store: WidgetStore
    private let reloadHandler: () -> Void
    private let throttleInterval: TimeInterval
    private var observer: DarwinNotifyObserver?
    private var cancellable: AnyCancellable?
    private var pendingPublish: DispatchWorkItem?
    private var lastPublished: WidgetSnapshot?
    private var lastHeroArtworkKey: String?
    private var cachedHeroAura: WidgetAuraRGB = .neutral
    private var writtenRowArtworkKeys: Set<String> = []
    private var fetchingCoverIDs: Set<String> = []
    private var failedCoverIDs: Set<String> = []
    private var lastCatalogClientID: ObjectIdentifier?
    private var deferredCommands: [WidgetCommand] = []
    private var deferredRouteKey: String?
    private var deferredTrackID: String?
    private var closed = false
    private(set) var lastPublishError: String?

    init(
        store: WidgetStore,
        debounceInterval: TimeInterval = 0.15,
        reloadHandler: @escaping () -> Void = {
            WidgetCenter.shared.reloadTimelines(ofKind: AEQWidgetConstants.kind)
        }
    ) {
        self.store = store
        self.throttleInterval = debounceInterval
        self.reloadHandler = reloadHandler
    }

    func start(observing model: AudioModel) {
        guard !closed else { return }
        observer?.invalidate()
        observer = DarwinNotifyObserver(name: store.notificationName) { [weak self, weak model] in
            DispatchQueue.main.async {
                guard let self, let model, !self.closed else { return }
                self.drainCommands(into: model)
            }
        }
        cancellable = model.objectWillChange.sink { [weak self, weak model] _ in
            DispatchQueue.main.async {
                guard let self, let model, !self.closed else { return }
                self.schedulePublish(from: model)
            }
        }
        drainCommands(into: model)
        publishNow(from: model, forceReload: false)
    }

    /// Leading-window single pending publish: coalesces bursts without ever starving updates
    /// during 150 ms playback progress ticks.
    func schedulePublish(from model: AudioModel) {
        guard !closed else { return }
        if throttleInterval <= 0 {
            publishNow(from: model, forceReload: false)
            return
        }
        guard pendingPublish == nil else { return }
        let work = DispatchWorkItem { [weak self, weak model] in
            guard let self, let model, !self.closed else { return }
            self.pendingPublish = nil
            self.publishNow(from: model, forceReload: false)
        }
        pendingPublish = work
        DispatchQueue.main.asyncAfter(deadline: .now() + throttleInterval, execute: work)
    }

    func publishNow(from model: AudioModel, appRunning: Bool = true, forceReload: Bool = false) {
        guard !closed || !appRunning else { return }
        let snapshot = buildSnapshot(from: model, appRunning: appRunning)
        if !forceReload, let last = lastPublished, last.semanticallyEquals(snapshot) {
            return
        }
        do {
            try store.writeSnapshot(snapshot)
            lastPublished = snapshot
            lastPublishError = nil
            reloadHandler()
        } catch {
            lastPublishError = error.localizedDescription
        }
    }

    func shutdown(from model: AudioModel) {
        guard !closed else { return }
        pendingPublish?.cancel()
        pendingPublish = nil
        observer?.invalidate()
        observer = nil
        cancellable?.cancel()
        cancellable = nil
        deferredCommands.removeAll()
        publishNow(from: model, appRunning: false, forceReload: true)
        closed = true
    }

    func drainCommands(into model: AudioModel) {
        guard !closed else { return }
        let commands = store.drainCommands()
        let hadDeferred = !deferredCommands.isEmpty
        guard !commands.isEmpty || hadDeferred else { return }
        for command in commands {
            // A newer playback intent supersedes any stale deferred playback intent so an older
            // deferred command can never later override a newer tap.
            if command.action.isPlaybackAction {
                deferredCommands.removeAll { $0.action.isPlaybackAction }
            }
            executeOrDefer(command, on: model)
        }
        flushDeferredCommands(into: model, forcePublish: !commands.isEmpty)
    }

    func flushDeferredCommands(into model: AudioModel, forcePublish: Bool = false) {
        guard !closed else { return }
        let now = Date().timeIntervalSince1970
        let hadBefore = deferredCommands.count
        // Cancel stale deferred playback commands if output route or user-selected track changed in-app.
        let routeChanged = deferredRouteKey != nil && model.route?.key != deferredRouteKey
        let trackChanged = deferredTrackID != nil && model.deck.selected?.song?.id != deferredTrackID
        let pending = deferredCommands.filter { cmd in
            guard now - cmd.createdAt <= 45 else { return false }
            if cmd.action.isPlaybackAction && (routeChanged || trackChanged) { return false }
            return true
        }
        let droppedAny = pending.count < hadBefore
        deferredCommands.removeAll()
        if pending.isEmpty {
            deferredRouteKey = nil
            deferredTrackID = nil
        }
        var executedAny = false
        for command in pending {
            if shouldDefer(command, on: model) {
                deferredCommands.append(command)
            } else {
                execute(command, on: model)
                executedAny = true
            }
        }
        if executedAny || droppedAny || forcePublish {
            pendingPublish?.cancel()
            pendingPublish = nil
            publishNow(from: model, appRunning: true, forceReload: true)
        }
    }

    private func shouldDefer(_ command: WidgetCommand, on model: AudioModel) -> Bool {
        let busyAudio = model.stopping || model.deck.draining
        switch command.action {
        case .togglePlay, .setPlay, .nextTrack, .previousTrack:
            return busyAudio || (model.deck.catalog.isEmpty && model.isRestoringLibrary)
        case .playTrack:
            if busyAudio { return true }
            guard let targetId = command.targetId else { return false }
            let found = model.deck.catalog.contains(where: { $0.song?.id == targetId })
            return !found && model.isRestoringLibrary
        case .playPlaylist:
            if busyAudio { return true }
            guard let targetId = command.targetId else { return false }
            let found = model.resolvedPlaylist(targetId) != nil
            return !found && (model.isRestoringLibrary || model.isRestoringPlaylists)
        case .toggleEnhance, .setEnhance, .cyclePreset:
            return false
        }
    }

    private func executeOrDefer(_ command: WidgetCommand, on model: AudioModel) {
        if shouldDefer(command, on: model) {
            if deferredCommands.isEmpty {
                deferredRouteKey = model.route?.key
                deferredTrackID = model.deck.selected?.song?.id
            }
            if deferredCommands.count >= 4 { deferredCommands.removeFirst() }
            deferredCommands.append(command)
            return
        }
        execute(command, on: model)
    }

    func execute(_ command: WidgetCommand, on model: AudioModel) {
        switch command.action {
        case .togglePlay:
            guard !model.deck.catalog.isEmpty else { return }
            model.toggleTrack()
        case .setPlay:
            guard let desired = command.desiredState, !model.deck.catalog.isEmpty else { return }
            let currentlyPlaying = model.inLibrary && model.deck.state.isPlaying
            if currentlyPlaying != desired {
                model.toggleTrack()
            }
        case .previousTrack:
            model.skipTrack(-1)
        case .nextTrack:
            model.skipTrack(1)
        case .toggleEnhance:
            model.toggleEnhancementSwitch()
        case .setEnhance:
            guard let desired = command.desiredState else { return }
            if model.isEnhancedOn != desired {
                model.toggleEnhancementSwitch()
            }
        case .cyclePreset:
            model.select(model.tone.preset.next)
        case .playTrack:
            guard let targetId = command.targetId,
                  let idx = model.deck.catalog.firstIndex(where: { $0.song?.id == targetId }) else {
                return
            }
            // PlayTrackIntent is strictly idempotent "play this track": never pauses if already playing!
            if model.deck.index == idx {
                if !(model.inLibrary && model.deck.state.isPlaying) {
                    model.toggleTrack()
                }
            } else if let upcomingOffset = model.deck.plan.upcoming.firstIndex(of: idx) {
                // Preserve active playlist/album PlayOrder when selecting an upcoming row.
                model.skipTrack(1, offset: upcomingOffset)
            } else {
                model.chooseTrack(idx, play: true)
            }
        case .playPlaylist:
            guard let targetId = command.targetId,
                  let playlist = model.resolvedPlaylist(targetId) else {
                return
            }
            model.playPlaylist(playlist)
        }
    }

    private func buildSnapshot(from model: AudioModel, appRunning: Bool) -> WidgetSnapshot {
        let deck = model.deck
        let clientID = deck.client.map { ObjectIdentifier($0.covers) }
        if clientID != lastCatalogClientID {
            lastCatalogClientID = clientID
            failedCoverIDs.removeAll()
        }

        let selected = deck.selected
        let title = selected?.title ?? model.route?.title ?? "AEQ Audio"
        let artist: String
        if model.failure != nil {
            artist = "Audio check needed"
        } else if !deferredCommands.isEmpty && selected == nil {
            artist = "Connecting…"
        } else if let a = selected?.artist, !a.isEmpty {
            artist = a
        } else if !appRunning {
            artist = "Ready to play"
        } else {
            artist = model.menuSubtitle
        }

        // Play/Pause strictly mirrors Studio & Menu Bar transport (`inLibrary && deck.state.isPlaying`);
        // system-audio enhancement is tracked separately in `isProcessing` for the waveform indicator.
        let isPlaying = appRunning && model.inLibrary && deck.state.isPlaying
        let isProcessing = appRunning && model.active
        let canTogglePlay = model.canToggleTrack

        // Hero artwork sync (only mark written when disk write actually succeeds).
        let currentHeroCG = currentHeroCGImage(for: model)
        let heroKey: String?
        if currentHeroCG != nil {
            heroKey = selected?.song?.id ?? (selected.map { "local-\($0.title)-\($0.artist)" })
        } else {
            heroKey = nil
        }

        var hasArtwork = false
        if let heroKey, let cg = currentHeroCG {
            if heroKey != lastHeroArtworkKey || !store.hasValidHeroArtwork() {
                if let jpeg = WidgetArtworkCodec.encodeJPEG(cg, maxPixelSize: AEQWidgetConstants.maxHeroArtworkPixels) {
                    do {
                        try store.writeHeroArtwork(jpeg)
                        cachedHeroAura = WidgetArtworkCodec.extractAura(from: cg)
                        lastHeroArtworkKey = heroKey
                        hasArtwork = true
                    } catch {
                        lastPublishError = error.localizedDescription
                        hasArtwork = false
                    }
                }
            } else {
                hasArtwork = true
            }
        } else {
            if lastHeroArtworkKey != nil {
                store.removeHeroArtwork()
                lastHeroArtworkKey = nil
                cachedHeroAura = .neutral
            }
        }

        // Queue / Library / Playlists rows (up to 4) + deduplicated queue total count.
        let (sectionTitle, totalItemCount, rows, keptArtworkFiles) = buildRows(from: model, appRunning: appRunning, isPlaying: isPlaying)
        store.pruneRowArtwork(keeping: keptArtworkFiles)
        writtenRowArtworkKeys = writtenRowArtworkKeys.intersection(keptArtworkFiles)

        return WidgetSnapshot(
            version: WidgetSnapshot.currentVersion,
            updatedAt: Date().timeIntervalSince1970,
            appRunning: appRunning,
            title: title,
            artist: artist,
            trackId: selected?.song?.id,
            isPlaying: isPlaying,
            isProcessing: isProcessing,
            inLibrary: model.inLibrary,
            canTogglePlay: canTogglePlay,
            canSkipBack: model.canSkipBack,
            canSkipForward: model.canSkipForward,
            presetRaw: model.tone.preset.rawValue,
            presetName: model.tone.preset.name,
            enhanced: appRunning && model.isEnhancedOn,
            hasArtwork: hasArtwork,
            artworkKey: hasArtwork ? heroKey : nil,
            aura: hasArtwork ? cachedHeroAura : .neutral,
            sectionTitle: sectionTitle,
            totalItemCount: totalItemCount,
            upNext: rows,
            level: isProcessing ? model.meter.level : 0
        )
    }

    private func currentHeroCGImage(for model: AudioModel) -> CGImage? {
        if let art = model.deck.art, let cg = art.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        if let song = model.deck.selected?.song, let cached = model.deck.client?.covers.image(song.id) {
            return cached
        }
        return nil
    }

    private func buildRows(
        from model: AudioModel,
        appRunning: Bool,
        isPlaying: Bool
    ) -> (sectionTitle: String, totalItemCount: Int, rows: [WidgetUpNextItem], keptFiles: Set<String>) {
        let deck = model.deck
        var kept = Set<String>()

        func rowArtworkFile(for song: OwnedSong?) -> String? {
            guard let song else { return nil }
            let cleanID = song.id.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard !cleanID.isEmpty else { return nil }
            let key = cleanID.count <= 16
                ? cleanID
                : String(cleanID.prefix(8)) + String(cleanID.suffix(8))
            let filename = "row-\(key).jpg"
            if let cg = deck.client?.covers.image(song.id) {
                if writtenRowArtworkKeys.contains(filename) {
                    kept.insert(filename)
                    return filename
                }
                if let jpeg = WidgetArtworkCodec.encodeJPEG(cg, maxPixelSize: AEQWidgetConstants.maxRowArtworkPixels) {
                    do {
                        try store.writeRowArtwork(jpeg, filename: filename)
                        writtenRowArtworkKeys.insert(filename)
                        kept.insert(filename)
                        return filename
                    } catch {
                        lastPublishError = error.localizedDescription
                        return nil
                    }
                }
                return nil
            }
            if let client = deck.client, !fetchingCoverIDs.contains(song.id), !failedCoverIDs.contains(song.id) {
                fetchingCoverIDs.insert(song.id)
                let songCopy = song
                Task { @MainActor [weak self, weak model] in
                    defer { self?.fetchingCoverIDs.remove(songCopy.id) }
                    if (try? await client.cover(songCopy)) != nil {
                        if let self, let model { self.schedulePublish(from: model) }
                    } else if let self {
                        if self.failedCoverIDs.count > 256 { self.failedCoverIDs.removeAll() }
                        self.failedCoverIDs.insert(songCopy.id)
                    }
                }
            }
            return nil
        }

        // Active queue: current track + PlayOrder upcoming tracks (deduplicated for Repeat All wrap).
        if !deck.catalog.isEmpty {
            let hasCurrent = deck.index.map { deck.catalog.indices.contains($0) } ?? false
            // When no track is selected yet, prefer synced Playlists if available so users can launch a playlist right from the widget.
            if !hasCurrent && !deck.playlists.isEmpty {
                let rows: [WidgetUpNextItem] = deck.playlists.prefix(4).map { pl in
                    let firstSong = pl.artworkTrackIds.first.flatMap { tid in
                        deck.catalog.first(where: { $0.song?.id == tid })?.song
                    }
                    let subtitle = "\(pl.trackCount) \(pl.trackCount == 1 ? "track" : "tracks")"
                    return WidgetUpNextItem(
                        id: pl.id,
                        title: pl.name,
                        artist: subtitle,
                        durationText: formatPlaylistDuration(pl.totalDuration),
                        artworkFile: rowArtworkFile(for: firstSong),
                        isCurrent: false,
                        isPlaying: false,
                        isPlaylist: true
                    )
                }
                return ("Playlists", deck.playlists.count, rows, kept)
            }

            var indices = [Int]()
            if let currentIdx = deck.index, deck.catalog.indices.contains(currentIdx) {
                indices.append(currentIdx)
            }
            for upcomingIdx in deck.plan.upcoming where deck.catalog.indices.contains(upcomingIdx) {
                if indices.count >= 4 { break }
                if !indices.contains(upcomingIdx) {
                    indices.append(upcomingIdx)
                }
            }
            if !hasCurrent && indices.isEmpty {
                indices = Array(deck.catalog.indices.prefix(4))
            }

            let rows: [WidgetUpNextItem] = indices.compactMap { idx in
                let entry = deck.catalog[idx]
                guard let id = entry.song?.id else { return nil }
                let durationText: String
                if let d = entry.duration, d > 0 {
                    durationText = formatTrackTime(d)
                } else {
                    durationText = ""
                }
                let isCurrent = deck.index == idx
                return WidgetUpNextItem(
                    id: id,
                    title: entry.title,
                    artist: entry.artist,
                    durationText: durationText,
                    artworkFile: rowArtworkFile(for: entry.song),
                    isCurrent: isCurrent,
                    isPlaying: appRunning && model.inLibrary && isCurrent && isPlaying,
                    isPlaylist: false
                )
            }
            if !rows.isEmpty {
                let title: String
                let totalCount: Int
                if !hasCurrent {
                    title = "Library"
                    totalCount = deck.catalog.count
                } else {
                    title = deck.plan.source == .library ? "Queue" : "Queue · \(deck.plan.source.name)"
                    // Repeat All wraps the current track into `plan.upcoming`, so deduplicate the current index.
                    let uniqueQueue = Set(deck.plan.upcoming + (deck.index.map { [$0] } ?? []))
                    totalCount = uniqueQueue.count
                }
                return (title, totalCount, rows, kept)
            }
        }

        return ("Queue", 0, [], kept)
    }
}
