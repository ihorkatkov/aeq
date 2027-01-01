import SwiftUI
import AVFoundation

@MainActor
final class OwnedPlayer: ObservableObject {
    @Published var songs: [OwnedSong] = []
    @Published var selection: OwnedSong?
    @Published var record: LibraryRecord?
    @Published var profile = Reference.flat
    @Published var values = LibraryValues()
    @Published var playback = PhonePlayback()
    @Published var message = ""
    @Published var busy = false
    @Published var connected = false
    @Published var eqScope: EQScope = .headphoneDefault
    @Published private(set) var headphoneDefaults: [Reference: HeadphoneDefaultProfile] = [:]
    @Published private(set) var activeEQTier: ActiveEQTier = .factoryBaseline
    let meter = AudioLevelMeter()
    private(set) var client: LibraryClient?
    var headphoneClientOverride: HeadphoneProfileClient?
    private struct DeferredHeadphoneDefault {
        let profile: HeadphoneDefaultProfile?
        let accountGeneration: UUID
    }

    private let profileCache: HeadphoneProfileCache
    private var profileRefreshTask: Task<Void, Never>?
    private var pendingHeadphoneDefaults: [Reference: DeferredHeadphoneDefault] = [:]
    private var accountGeneration = UUID()
    /// Render-state provider wired by `LibrarySession` so every `.open`/`.adjust` on `OwnedPlayer`
    /// respects the live On/Off (`original`) switch and updates active offline/local transports.
    var isEnhancementOff: (() -> Bool)?
    var onTuneRequested: (() -> Void)?
    private var nextSeekID: UInt64 = 0
    private var activeSeek: (id: UInt64, target: Double, deadline: Date, songID: String?)?
    private var localOfflineEditsLookup: ((String, Reference) -> Bool)?
    @Published var cover: CGImage?
    private var artworkTask: Task<Void, Never>?
    private let cache: URL

    #if os(iOS) && !LIBRARY_TEST
    private nonisolated static var defaultUserDefaults: UserDefaults? { .standard }
    #else
    private nonisolated static var defaultUserDefaults: UserDefaults? { nil }
    #endif

    init(cache: URL = URL.cachesDirectory.appendingPathComponent("AEQ-Owned"),
         defaults: UserDefaults? = defaultUserDefaults) {
        self.cache = cache
        self.profileCache = HeadphoneProfileCache(defaults)
        self.headphoneDefaults = profileCache.loadDefaults()
        if let saved = profileCache.loadLastHeadphone() {
            self.profile = saved
        }
    }

    func setLocalOfflineEditsLookup(_ lookup: ((String, Reference) -> Bool)?) {
        localOfflineEditsLookup = lookup
    }

    private func activeHeadphoneClient() -> HeadphoneProfileClient? {
        if let override = headphoneClientOverride { return override }
        return client.flatMap { HeadphoneProfileClient.resolve(from: $0) }
    }

    var resolvedEQ: ResolvedEQ {
        let cleared: Bool = {
            guard let songID = selection?.id, let rev = setting?.revision else { return false }
            return profileCache.isSongOverrideCleared(songID: songID, headphone: profile, revision: rev)
        }()
        let hasOfflineOverride = selection.map { localOfflineEditsLookup?($0.id, profile) ?? false } ?? false
        return TwoTierEQ.resolve(
            headphone: profile,
            record: record,
            headphoneDefault: headphoneDefaults[profile],
            songOverrideCleared: cleared,
            hasLocalOfflineSongOverride: hasOfflineOverride
        )
    }

    /// Effective pre-DSP attenuation in dB:
    /// - In `.headphoneDefault` scope, `values.gain` is always a relative headphone offset (`0` at factory),
    ///   so effective gain adds the track's `-16 LUFS` analysis baseline gain when a track record is loaded.
    /// - In `.songOverride` scope, `values.gain` is always the absolute track gain (`-24...0` dB).
    var effectiveGain: Double {
        if eqScope == .headphoneDefault, let setting {
            return TwoTierEQ.effectiveGain(trackBaselineGain: setting.baseline.gain, headphoneGain: values.gain)
        }
        return values.gain
    }

    var hasSongOverride: Bool { resolvedEQ.hasSongOverride }
    var hasHeadphoneDefault: Bool { headphoneDefaults[profile]?.valid == true }

    func applyResolvedEQ(syncScope: Bool = true) {
        let resolved = resolvedEQ
        values = resolved.values
        activeEQTier = resolved.tier
        if syncScope {
            eqScope = resolved.hasSongOverride ? .songOverride : .headphoneDefault
        }
    }

    var cleanBaselineForScope: LibraryValues {
        switch eqScope {
        case .headphoneDefault:
            if let hp = headphoneDefaults[profile], hp.valid { return hp.values }
            return LibraryValues()
        case .songOverride:
            if resolvedEQ.hasSongOverride, let setting { return setting.values }
            var base = resolvedEQ.values
            base.gain = resolvedEQ.effectiveGain
            return base
        }
    }

    func switchEQScope(_ nextScope: EQScope) {
        guard eqScope != nextScope else { return }
        let wasDirty = dirty
        let priorEffective = effectiveGain
        eqScope = nextScope
        if wasDirty {
            // Preserve the user's in-progress adjustment and live loudness when switching save scope.
            var next = values
            if nextScope == .songOverride {
                next.gain = priorEffective
            } else {
                let trackBase = setting?.baseline.gain ?? 0
                next.gain = max(-24.0, min(0.0, priorEffective - trackBase))
            }
            values = next
        } else {
            values = cleanBaselineForScope
        }
        tune()
    }

    func applyPendingHeadphoneDefaultsIfIdle() {
        guard !pendingHeadphoneDefaults.isEmpty, !playback.isPlaying else { return }
        let wasDirty = dirty
        let currentGen = accountGeneration
        let pending = pendingHeadphoneDefaults
        pendingHeadphoneDefaults.removeAll()
        var appliedAny = false
        for (ref, entry) in pending {
            guard entry.accountGeneration == currentGen else { continue }
            appliedAny = true
            if let prof = entry.profile {
                headphoneDefaults[ref] = prof
            } else {
                headphoneDefaults.removeValue(forKey: ref)
            }
        }
        guard appliedAny else { return }
        profileCache.saveDefaults(headphoneDefaults)
        if !wasDirty {
            applyResolvedEQ(syncScope: true)
            tune()
        }
    }

    func refreshHeadphoneProfiles() async {
        guard let api = activeHeadphoneClient() else { return }
        let gen = accountGeneration
        do {
            let fetched = try await api.list()
            guard !Task.isCancelled, gen == accountGeneration else { return }
            // Check dirty BEFORE mutating headphoneDefaults so clean local baselines are never
            // mistaken for unsaved edits when remote baselines arrive.
            let wasDirty = dirty
            let priorEffective = effectiveGain
            let priorBoost = values.boost
            let priorTier = activeEQTier
            let merged = profileCache.mergeFetched(fetched, existing: headphoneDefaults)
            profileCache.saveDefaults(merged)

            // If a track is actively playing and inherits the active headphone default, never
            // allow a background refresh to raise live volume (effective gain or boost) mid-playback.
            if playback.isPlaying && !wasDirty && priorTier != .songOverride {
                let cleared: Bool = {
                    guard let songID = selection?.id, let rev = setting?.revision else { return false }
                    return profileCache.isSongOverrideCleared(songID: songID, headphone: profile, revision: rev)
                }()
                let hasOfflineOverride = selection.map { localOfflineEditsLookup?($0.id, profile) ?? false } ?? false
                let candidate = TwoTierEQ.resolve(
                    headphone: profile,
                    record: record,
                    headphoneDefault: merged[profile],
                    songOverrideCleared: cleared,
                    hasLocalOfflineSongOverride: hasOfflineOverride
                )
                if candidate.effectiveGain > priorEffective + 0.001 || candidate.values.boost > priorBoost + 0.001 {
                    var deferred = merged
                    if let current = headphoneDefaults[profile] {
                        deferred[profile] = current
                    } else {
                        deferred.removeValue(forKey: profile)
                    }
                    pendingHeadphoneDefaults[profile] = DeferredHeadphoneDefault(
                        profile: merged[profile],
                        accountGeneration: gen
                    )
                    headphoneDefaults = deferred
                    return
                }
            }

            pendingHeadphoneDefaults.removeValue(forKey: profile)
            headphoneDefaults = merged
            if !wasDirty {
                applyResolvedEQ(syncScope: true)
                tune()
            }
        } catch HeadphoneProfileClient.Failure.unsupported {
            // Older server without /v1/headphone-profiles: keep local cache cleanly.
        } catch {
            // Network/offline: keep cached headphone defaults cleanly.
        }
    }

    func triggerHeadphoneProfileRefresh() {
        profileRefreshTask?.cancel()
        profileRefreshTask = Task { [weak self] in
            await self?.refreshHeadphoneProfiles()
        }
    }

    @discardableResult
    func saveHeadphoneDefault() -> Task<Void, Never>? {
        guard !busy else { return nil }
        let targetHeadphone = profile
        let targetValues = values
        let existing = headphoneDefaults[targetHeadphone]
        let gen = accountGeneration
        let localProfile = HeadphoneDefaultProfile(
            headphone: targetHeadphone,
            values: targetValues,
            revision: (existing?.revision ?? 0) + 1,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
        pendingHeadphoneDefaults.removeValue(forKey: targetHeadphone)
        headphoneDefaults[targetHeadphone] = localProfile
        profileCache.markUnsynced(targetHeadphone)
        profileCache.saveDefaults(headphoneDefaults)
        activeEQTier = resolvedEQ.tier

        guard let api = activeHeadphoneClient() else {
            message = "Saved default for \(targetHeadphone.name)"
            return nil
        }
        perform { [self] in
            do {
                let updated = try await api.put(targetHeadphone, values: targetValues, expectedRevision: existing?.revision)
                try Task.checkCancellation()
                guard gen == accountGeneration else { return }
                pendingHeadphoneDefaults.removeValue(forKey: targetHeadphone)
                headphoneDefaults[targetHeadphone] = updated
                profileCache.clearUnsynced(targetHeadphone)
                profileCache.saveDefaults(headphoneDefaults)
                activeEQTier = resolvedEQ.tier
                message = "Saved default for \(targetHeadphone.name)"
            } catch HeadphoneProfileClient.Failure.conflict(let current) {
                guard gen == accountGeneration else { return }
                pendingHeadphoneDefaults.removeValue(forKey: targetHeadphone)
                if let current {
                    headphoneDefaults[targetHeadphone] = current
                } else {
                    headphoneDefaults.removeValue(forKey: targetHeadphone)
                }
                profileCache.clearUnsynced(targetHeadphone)
                profileCache.saveDefaults(headphoneDefaults)
                activeEQTier = resolvedEQ.tier
                message = "Updated on another device — tap Save again to overwrite"
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard gen == accountGeneration else { return }
                profileCache.clearUnsynced(targetHeadphone)
                activeEQTier = resolvedEQ.tier
                message = "Saved default for \(targetHeadphone.name)"
            } catch {
                guard !Task.isCancelled, gen == accountGeneration else { return }
                message = "Saved locally — sync failed"
            }
        }
        return operation
    }

    private func syncSongOverrides(for updated: LibraryRecord) {
        if let idx = songs.firstIndex(where: { $0.id == updated.id }) {
            songs[idx].overrides = updated.activeOverrideKeys
        }
        if selection?.id == updated.id {
            selection?.overrides = updated.activeOverrideKeys
        }
    }

    @discardableResult
    func clearSongOverride() -> Task<Void, Never>? {
        guard !busy, let song = selection else { return nil }
        let targetHeadphone = profile
        let currentRev = setting?.revision ?? 0
        let gen = accountGeneration
        if currentRev > 0 {
            profileCache.markSongOverrideCleared(songID: song.id, headphone: targetHeadphone, revision: currentRev)
        }
        applyResolvedEQ(syncScope: true)
        tune()
        guard let api = activeHeadphoneClient() else {
            message = "Using \(targetHeadphone.name) default"
            return nil
        }
        perform { [self] in
            do {
                let updated = try await api.clearSongOverride(
                    songID: song.id,
                    headphone: targetHeadphone,
                    expectedRevision: currentRev
                )
                try Task.checkCancellation()
                guard gen == accountGeneration else { return }
                profileCache.unmarkSongOverrideCleared(songID: song.id, headphone: targetHeadphone)
                if updated.id == selection?.id {
                    record = updated
                }
                syncSongOverrides(for: updated)
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Using \(targetHeadphone.name) default"
            } catch HeadphoneProfileClient.Failure.songOverrideConflict(let current) {
                guard gen == accountGeneration else { return }
                profileCache.unmarkSongOverrideCleared(songID: song.id, headphone: targetHeadphone)
                let priorEffective = effectiveGain
                let priorBoost = values.boost
                let refreshed: LibraryRecord?
                if let current {
                    refreshed = current
                } else {
                    do {
                        refreshed = try await api.fetchTrackRecord(songID: song.id)
                    } catch {
                        refreshed = nil
                    }
                }
                guard gen == accountGeneration else { return }
                guard let refreshed else {
                    message = "Updated on another device — reload failed, retry before clearing"
                    return
                }
                if refreshed.id == selection?.id {
                    record = refreshed
                    syncSongOverrides(for: refreshed)
                    let candidate = resolvedEQ
                    let louderWhilePlaying = playback.isPlaying && (
                        candidate.effectiveGain > priorEffective + 0.001 ||
                        candidate.values.boost > priorBoost + 0.001
                    )
                    if louderWhilePlaying {
                        activeEQTier = candidate.tier
                        message = "Updated on another device (louder) — pause or tap Restore to apply"
                    } else {
                        applyResolvedEQ(syncScope: true)
                        tune()
                        message = "Updated on another device — reloaded newer track tuning"
                    }
                } else {
                    syncSongOverrides(for: refreshed)
                    message = "Updated on another device — reloaded newer track tuning"
                }
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard gen == accountGeneration else { return }
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Reset locally — server does not support synced override reset"
            } catch {
                guard !Task.isCancelled, gen == accountGeneration else { return }
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Cleared locally — server unreachable"
            }
        }
        return operation
    }

    @discardableResult
    func resetHeadphoneDefault() -> Task<Void, Never>? {
        guard !busy else { return nil }
        let targetHeadphone = profile
        let gen = accountGeneration
        pendingHeadphoneDefaults.removeValue(forKey: targetHeadphone)
        headphoneDefaults.removeValue(forKey: targetHeadphone)
        profileCache.markPendingDelete(targetHeadphone)
        profileCache.saveDefaults(headphoneDefaults)
        applyResolvedEQ(syncScope: true)
        tune()
        guard let api = activeHeadphoneClient() else {
            message = "Reset \(targetHeadphone.name) to factory"
            return nil
        }
        perform { [self] in
            do {
                try await api.delete(targetHeadphone)
                try Task.checkCancellation()
                guard gen == accountGeneration else { return }
                profileCache.unmarkPendingDelete(targetHeadphone)
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Reset \(targetHeadphone.name) to factory"
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard gen == accountGeneration else { return }
                profileCache.unmarkPendingDelete(targetHeadphone)
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Reset \(targetHeadphone.name) to factory"
            } catch {
                guard !Task.isCancelled, gen == accountGeneration else { return }
                applyResolvedEQ(syncScope: true)
                tune()
                message = "Reset locally — server unreachable"
            }
        }
        return operation
    }

    func receivePlayback(_ incoming: PhonePlayback) {
        var next = incoming
        if let lock = activeSeek {
            if lock.songID != selection?.id || Date() >= lock.deadline || incoming.seekID >= lock.id || incoming.finished {
                activeSeek = nil
            } else {
                next.position = lock.target
            }
        }
        let wasPlaying = playback.isPlaying
        playback = next
        if wasPlaying && !next.isPlaying {
            applyPendingHeadphoneDefaultsIfIdle()
        }
    }

    func prepareSeek(_ seconds: Double, optimisticUpdate: Bool = true) -> (target: Double, id: UInt64) {
        let clamped = max(0, min(seconds, max(0, playback.duration)))
        nextSeekID &+= 1
        activeSeek = (id: nextSeekID, target: clamped, deadline: Date().addingTimeInterval(3.0), songID: selection?.id)
        if optimisticUpdate {
            playback.position = clamped
        }
        return (clamped, nextSeekID)
    }

    private var operation: Task<Void, Never>?
    private var generation = UUID()
    @Published private(set) var pendingProfile: Reference?
    private var outputID: String?
    private var playIntent = UUID()
    private(set) var transport: FileTransport?
    private var closing: FileTransport?

    private func retireTransport() {
        guard let previous = transport else { return }
        previous.send(.close)
        closing = previous
        transport = nil
        meter.reset()
        Task { [weak self] in
            await previous.drained()
            if self?.closing === previous { self?.closing = nil }
        }
    }
    var setting: LibraryRecord.Setting? { record?.presets[profile.rawValue] }
    var dirty: Bool { values != cleanBaselineForScope }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        operation = Task {
            defer { if !Task.isCancelled { busy = false } }
            do { try await action() }
            catch {
                guard !Task.isCancelled else { return }
                message = LibraryClient.message(error)
            }
        }
    }

    private var network: LibraryNetwork?
    private var restoreTask: Task<Void, Never>?
    private var paused = false
    var login = LibraryLogin()
    @Published private(set) var restoring = false

    func startLibrary() {
        guard network == nil else { return }
        network = LibraryNetwork { [weak self] in self?.restore() }
        restore()
    }

    func pauseRestore() {
        paused = true
        restoreTask?.cancel()
        restoreTask = nil
        restoring = false
    }

    func restore(onEntry: Bool = false, explicit: Bool = false) {
        if onEntry || explicit { paused = false }
        guard !connected, !busy, !paused, !restoring else { return }
        restoreTask?.cancel()
        restoring = true
        let login = login
        restoreTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.restoring = false } }
            let credentials = await Task.detached { login.read() }.value
            guard !Task.isCancelled else { return }
            guard let pair = credentials.pair else {
                if credentials.inaccessible { self?.message = "Keychain unavailable. Unlock the phone or connect again." }
                else if explicit { self?.message = "No saved login available" }
                return
            }
            do {
                try await self?.load(pair.0, pair.1)
            } catch {
                guard !Task.isCancelled else { return }
                self?.message = LibraryClient.message(error)
                if LibraryClient.retryable(error) {
                    self?.restoreTask = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(15))
                        if !Task.isCancelled { self?.restore() }
                    }
                }
            }
        }
    }

    func forget() {
        close(disconnect: true)
        message = login.forget() ? "Login removed" : "Keychain unavailable"
    }

    func connect(_ address: String, _ token: String, remember: Bool) {
        guard !busy else { return }
        pauseRestore()
        perform { [self] in
            try await load(address, token)
            if remember && !login.store(address: address, token: token) {
                message = "Connected, but Keychain could not save the login."
            }
        }
    }

    private func load(_ address: String, _ token: String) async throws {
        let api = try LibraryClient(address: address, token: token)
        let result = try await api.list()
        try Task.checkCancellation()
        accountGeneration = UUID()
        pendingHeadphoneDefaults.removeAll()
        message = ""
        client = api
        songs = result
        connected = true
        triggerHeadphoneProfileRefresh()
    }

    func close(disconnect: Bool = false) {
        artworkTask?.cancel()
        cover = nil
        operation?.cancel()
        operation = nil
        generation = UUID()
        retireTransport()
        selection = nil
        if let pendingProfile { profile = pendingProfile }
        pendingProfile = nil
        record = nil
        playback = PhonePlayback()
        busy = false
        message = ""
        if disconnect {
            accountGeneration = UUID()
            profileRefreshTask?.cancel()
            profileRefreshTask = nil
            pendingHeadphoneDefaults.removeAll()
            headphoneDefaults = [:]
            profileCache.clearAccountData()
            pauseRestore()
            client = nil
            connected = false
            songs = []
        }
    }

    func adjacent(_ delta: Int) -> OwnedSong? {
        guard !busy, !dirty, pendingProfile == nil, let selection,
              let index = songs.firstIndex(of: selection), songs.indices.contains(index + delta) else { return nil }
        return songs[index + delta]
    }

    func step(_ delta: Int) {
        guard let next = adjacent(delta) else { return }
        let resume = playback.isPlaying
        pause()
        choose(next, resume: resume)
    }

    func choose(_ song: OwnedSong, resume: Bool = false) {
        let intent = playIntent
        guard let client else { return }
        perform { [self] in
            let detail = try await client.record(song)
            let url = try await client.download(song, into: cache)
            try Task.checkCancellation()
            // Keep the previous paused track usable until the next download verifies.
            generation = UUID()
            retireTransport()
            await closing?.drained()
            try Task.checkCancellation()
            artworkTask?.cancel()
            playback = PhonePlayback()
            let worker = FileTransport()
            let epoch = generation
            worker.notify = { [weak self] event in
                guard let self, self.generation == epoch else { return }
                switch event {
                case .state(let state): self.receivePlayback(state)
                case .meter(let bands, let rms, let peak): self.meter.update(bands: bands, rms: rms, peak: peak)
                case .error: self.message = "Playback unavailable. Check your output or choose another track."
                case .output: self.pause()
                }
            }
            transport = worker
            selection = song
            cover = client.covers.image(song.id)
            artworkTask = Task { [weak self] in
                guard let image = try? await client.cover(song), !Task.isCancelled,
                      self?.generation == epoch else { return }
                self?.cover = image
            }
            record = detail
            applyResolvedEQ(syncScope: true)
            let render = currentRenderSettings()
            worker.send(.open(url, owned: render.tone, gain: render.gain))
            if resume && playIntent == intent && pendingProfile == nil { worker.send(.setPlaying(true)) }
        }
    }

    func currentRenderSettings() -> (tone: PhoneTone, gain: Double) {
        let bypass = isEnhancementOff?() ?? false
        return PhoneTone.libraryRender(
            values: values,
            headphone: profile,
            effectiveGain: effectiveGain,
            bypass: bypass,
            enabled: !bypass
        )
    }

    func change(_ next: Reference) {
        profile = next
        profileCache.saveLastHeadphone(next)
        if !playback.isPlaying {
            applyPendingHeadphoneDefaultsIfIdle()
        }
        applyResolvedEQ(syncScope: true)
        tune()
    }

    func tune() {
        if let onTuneRequested {
            onTuneRequested()
        } else {
            let render = currentRenderSettings()
            transport?.send(.adjust(render.tone, render.gain))
        }
    }
    var willPlay: (() -> Void)?

    func yieldToStream() -> FileTransport? {
        pause()
        return transport ?? closing
    }

    #if DEBUG && targetEnvironment(simulator)
    func installSilentTransport() {
        let worker = FileTransport()
        worker.notify = { [weak self] event in
            if case .state(let state) = event { self?.playback = state }
        }
        transport = worker
        worker.send(.fixture(playback))
    }
    private(set) var pauseCount = 0
    #endif

    func pause() {
        #if DEBUG && targetEnvironment(simulator)
        pauseCount += 1
        #endif
        playIntent = UUID()
        transport?.send(.pause("Paused"))
        if !playback.isPlaying {
            applyPendingHeadphoneDefaultsIfIdle()
        }
    }

    func syncOutput(_ id: String, active: Reference, force: Bool = false) {
        guard force || outputID != id else { return }
        outputID = id
        routeChanged()
        if dirty {
            pendingProfile = active
            message = "Output changed. Save or discard before playing."
        } else {
            pendingProfile = nil
            change(active)
        }
    }

    func routeChanged() {
        pause()
        transport?.send(.routeChanged(unplugged: true))
    }
    func seek(_ seconds: Double) {
        let (target, id) = prepareSeek(seconds)
        transport?.send(.seek(target, id: id))
    }

    @discardableResult func save() -> Task<Void, Never>? {
        guard !busy, let client, let selection, let setting else { return nil }
        let saveValues: LibraryValues = {
            var copy = values
            copy.gain = effectiveGain
            return copy
        }()
        let edit = (profile, setting.revision, saveValues)
        perform { [self] in
            let updated = try await client.record(selection, saving: edit)
            try Task.checkCancellation()
            profileCache.unmarkSongOverrideCleared(songID: selection.id, headphone: profile)
            record = updated
            syncSongOverrides(for: updated)
            applyResolvedEQ(syncScope: true)
            if let pendingProfile {
                change(pendingProfile)
                self.pendingProfile = nil
            }
            message = "Saved for this song"
        }
        return operation
    }

    func reload(play: Bool = false) {
        guard let client, let selection else { return }
        let intent = playIntent
        perform { [self] in
            let latest = try await client.record(selection)
            try Task.checkCancellation()
            record = latest
            change(pendingProfile ?? profile)
            pendingProfile = nil
            if play && intent == playIntent { transport?.send(.setPlaying(true)) }
        }
    }

    func toggle() {
        guard pendingProfile == nil else { return }
        if playback.isPlaying { pause() }
        else {
            guard playback.loaded, !busy else { return }
            willPlay?()
            if dirty || playback.position > 0 { transport?.send(.setPlaying(true)) }
            else { reload(play: true) }
        }
    }

    // Only refresh a clean editor. A remote Boost change must never raise live output silently.
    func poll() async {
        guard let client, let selection, !dirty, !busy, !playback.isPlaying else { return }
        let epoch = generation
        guard let latest = try? await client.record(selection), epoch == generation, !Task.isCancelled,
              !dirty, !busy, !playback.isPlaying, self.selection == selection,
              let revision = latest.presets[profile.rawValue]?.revision,
              revision > (setting?.revision ?? -1) else { return }
        record = latest
        syncSongOverrides(for: latest)
        change(profile)
        message = "Updated from library"
    }
}

struct OwnedLibrary: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ObservedObject private var player: OwnedPlayer
    @State private var address = "http://127.0.0.1:47832"
    @State private var token = ""
    @State private var remember = true
    @State private var query = ""
    @State private var expanded = false
    @State private var panel = "EQ"
    @State private var discard = false
    @State private var reloadAfterDiscard = false
    @State private var scrub: Double?
    @State private var dragging = false
    @FocusState private var focus: String?
    let active: Reference
    let blocked: Bool
    let output: String

    init(active: Reference, blocked: Bool = false, output: String = "", player: OwnedPlayer, showControls: Bool = false) {
        #if DEBUG
        _expanded = State(initialValue: showControls || CommandLine.arguments.contains("--expanded"))
        #endif
        self.active = active
        self.blocked = blocked
        self.output = output
        self.player = player
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                if player.selection != nil {
                    Button {
                        reloadAfterDiscard = false
                        if player.dirty { discard = true } else { player.close() }
                    } label: {
                        Label("Library", systemImage: "chevron.left").font(.headline)
                            .foregroundStyle(ice).frame(minHeight: 36)
                    }.accessibilityLabel("Back to tracks").disabled(player.busy)
                } else {
                    Text("Library").font(.largeTitle.bold())
                }
                Spacer()
                if player.busy || player.restoring { ProgressView().controlSize(.small) }
                if player.connected && player.selection == nil {
                    Menu {
                        Button("Forget login", role: .destructive) { player.forget() }
                        Button("Disconnect", role: .destructive) { player.close(disconnect: true) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title2).frame(width: 38, height: 38)
                    }.fixedSize().accessibilityLabel("Library options")
                } else if player.selection != nil {
                    Label(player.dirty ? "Unsaved" : !player.hasSongOverride ? "Analyzed" : "Tuning saved",
                          systemImage: player.dirty ? "pencil" : "checkmark.circle")
                        .foregroundStyle(ice).font(.subheadline)
                }
            }.buttonStyle(.plain)
            if blocked {
                Label("Stop Mac capture before playing library audio.", systemImage: "pause.circle")
                    .foregroundStyle(.orange)
            }
            if !player.message.isEmpty {
                Text(player.message).font(.callout).foregroundStyle(ice)
            }
            if let song = player.selection, let record = player.record {
                editor(song, record)
                    .onDisappear { expanded = false; scrub = nil }
            } else if player.connected {
                catalog
            } else {
                connection
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RadialGradient(colors: [Color(red: 0.11, green: 0.155, blue: 0.21), .black],
                                   center: .topTrailing, startRadius: 0, endRadius: 560).ignoresSafeArea())
        .preferredColorScheme(.dark).tint(ice)
        .onAppear { player.syncOutput(output, active: active) }
        .onChange(of: blocked) { _, value in if value { player.pause() } }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
                await player.poll()
            }
        }
        .disabled(discard)
        .allowsHitTesting(!discard)
        .accessibilityHidden(discard)
        .overlay {
            if discard {
                ZStack {
                    Color.black.opacity(0.68).ignoresSafeArea()
                    VStack(spacing: 16) {
                        Text("Discard tuning changes?").font(.title3.bold())
                        Text("You’ll lose the unsaved adjustments for " + player.profile.fullName + ".")
                            .multilineTextAlignment(.center).foregroundStyle(Color(white: 0.9))
                        Button("Keep editing") { discard = false }.buttonStyle(LibraryAction())
                            .keyboardShortcut(.cancelAction)
                        Button("Discard changes", role: .destructive) {
                            discard = false
                            if reloadAfterDiscard { player.reload() } else { player.close() }
                        }.buttonStyle(.plain).foregroundStyle(Color(red: 1, green: 0.65, blue: 0.62))
                            .frame(minHeight: 42)
                    }.padding(24).frame(maxWidth: 315).libraryGlass()
                        .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 22))
                        .accessibilityAddTraits(.isModal)
                }.preferredColorScheme(.dark)
            }
        }
    }

    private var connection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 44)).foregroundStyle(ice)
                    .padding(.top, 24)
                Text("Connect your music").font(.title.bold())
                Text("Use the address and private token from your AEQ Library Server.")
                    .foregroundStyle(Color(white: 0.78)).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 14) {
                    TextField("Server URL", text: $address).autocorrectionDisabled()
                        .onChange(of: address) { _, value in
                            player.pauseRestore()
                            address = LibraryLogin.trim(value)
                            token = ""
                        }
                    Divider()
                    SecureField("Library token", text: $token)
                        .onChange(of: token) { _, value in
                            if !value.isEmpty { player.pauseRestore() }
                            token = LibraryLogin.trim(value)
                         }
                    Toggle("Remember in Keychain", isOn: $remember)
                }.textFieldStyle(.plain).padding(18).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                Button {
                    player.connect(address, token, remember: remember)
                    token = ""
                } label: {
                    Label("Connect", systemImage: "lock.fill").frame(maxWidth: .infinity)
                }.buttonStyle(LibraryAction()).disabled(player.busy)
                HStack {
                    Button("Use saved") { player.restore(explicit: true) }
                    Spacer()
                    Button("Forget", role: .destructive) { player.forget() }
                }.disabled(player.busy)
            }
        }
    }

    private var catalog: some View {
        let matches = player.songs.filter {
            query.isEmpty || [$0.title, $0.artist, $0.album].joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
        return VStack(spacing: 16) {
            if !player.songs.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(ice)
                    TextField("Search tracks, artists and albums", text: $query,
                              prompt: Text("Search tracks, artists and albums").foregroundColor(Color(white: 0.79)))
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }.padding(13).libraryGlass(15)
                HStack {
                    Text(matches.count == 1 ? "1 track" : "\(matches.count) tracks").font(.headline)
                    Spacer()
                    Label(player.profile.fullName, systemImage: "headphones")
                        .font(.subheadline).foregroundStyle(ice)
                }
            }
            if matches.isEmpty {
                Spacer()
                VStack(spacing: 16) {
                    if player.songs.isEmpty {
                        Sleeve(seed: "0").frame(width: 108, height: 108)
                        Text("Your music starts here").font(.title2.bold())
                        Text("Import tracks on your AEQ server, then reconnect to see them here.")
                            .foregroundStyle(Color(white: 0.8))
                        Button("Reconnect…") { player.close(disconnect: true) }.buttonStyle(LibraryAction())
                    } else {
                        Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(ice)
                        Text("No matching tracks").font(.title2.bold())
                        Button("Clear search") { query = "" }.buttonStyle(LibraryAction())
                    }
                }.multilineTextAlignment(.center).frame(maxWidth: 300)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { song in
                            Button { player.choose(song) } label: {
                                HStack(spacing: 13) {
                                    CatalogCover(song: song, client: player.client)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(song.title).font(.headline)
                                        Text([song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(Color(white: 0.78))
                                    }.lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color(white: 0.78))
                                }.padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(player.busy)
                            if song.id != matches.last?.id { Divider().padding(.leading, 77) }
                        }
                    }.libraryGlass().padding(.bottom, 20)
                }.mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
                    }
                }
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func editor(_ song: OwnedSong, _ record: LibraryRecord) -> some View {
        VStack(spacing: expanded ? 6 : 10) {
            if !expanded {
                GeometryReader { proxy in
                    let side = max(0, min(proxy.size.width * 0.91, proxy.size.height, 400))
                    Group {
                        if let cover = player.cover {
                            CoverImage(image: cover)
                        } else { Sleeve(seed: song.id) }
                    }.frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .background {
                            if let cover = player.cover {
                                CoverImage(image: cover).frame(width: side, height: side).clipped().blur(radius: 54).opacity(0.47)
                            }
                        }
                        .shadow(color: .black.opacity(0.45), radius: 16, y: 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }.padding(.vertical, 12)
            }
            HStack(spacing: 12) {
                if expanded {
                    CatalogCover(song: song, client: player.client, side: 56)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.82)
                    if !song.artist.isEmpty { Text(song.artist).foregroundStyle(Color(white: 0.78)).lineLimit(1) }
                    HStack(spacing: 5) {
                        if !song.album.isEmpty { Text(song.album); Text("·") }
                        Text(song.ext.uppercased()).fixedSize()
                    }.font(.caption).foregroundStyle(ice).lineLimit(1)
                }
                Spacer(minLength: 0)
                if expanded { playButton }
            }
            HStack {
                Text(clock(scrub ?? player.playback.position))
                #if os(iOS)
                GeometryReader { geo in
                    let seconds: (CGFloat) -> Double = { x in
                        min(1, max(0, (x - 10) / max(1, geo.size.width - 20))) * player.playback.duration
                    }
                    LibraryRail(value: scrub ?? player.playback.position, neutral: 0,
                                range: 0...max(1, player.playback.duration), timeline: true)
                        .overlay {
                            HorizontalAdjustment(preview: { scrub = $0.map(seconds) },
                                                 commit: { player.seek(seconds($0)) }, tapToSeek: true)
                        }
                }.frame(height: 44).padding(.vertical, -6).disabled(!player.playback.loaded)
                    .accessibilityRepresentation {
                        Slider(value: Binding(get: { player.playback.position }, set: player.seek),
                               in: 0...max(1, player.playback.duration)).accessibilityLabel("Position")
                    }
                #else
                Slider(value: Binding(get: { scrub ?? player.playback.position }, set: { seconds in
                    if dragging { scrub = seconds } else { player.seek(seconds) }
                }), in: 0...max(1, player.playback.duration), onEditingChanged: { active in
                    dragging = active
                    if !active, let seconds = scrub {
                        player.seek(seconds)
                        scrub = nil
                    }
                }).accessibilityLabel("Position").disabled(!player.playback.loaded)
                    .focused($focus, equals: "Position").mask(Color.clear)
                    .overlay {
                        LibraryRail(value: scrub ?? player.playback.position, neutral: 0,
                                    range: 0...max(1, player.playback.duration), timeline: true)
                            .allowsHitTesting(false)
                    }.libraryFocus(focus == "Position")
                #endif
                Text(clock(player.playback.duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(Color(white: 0.78))
            if !expanded {
                HStack(spacing: 46) {
                    skip(-1)
                    playButton
                    skip(1)
                }.padding(.vertical, 4)
            }
            HStack {
                if player.dirty {
                    HStack(spacing: 7) {
                        Image(systemName: "headphones")
                        Text(player.profile.fullName).lineLimit(1)
                        Image(systemName: "lock.fill").font(.caption2).frame(width: 14)
                    }.font(.callout.weight(.medium)).foregroundStyle(Color(white: 0.74))
                } else {
                    Menu {
                        Picker("Headphones", selection: Binding(get: { player.profile }, set: { profile in
                            #if os(iOS)
                            let route = PhoneRoute.current()
                            guard route.identity == output, route.pin(profile, current: .current()) else {
                                player.message = "Check your audio output and try again."
                                return
                            }
                            #endif
                            player.change(profile)
                        })) {
                            ForEach(Reference.allCases, id: \.self) { Text($0.fullName).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "headphones")
                            Text(player.profile.fullName).lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2).frame(width: 14)
                        }.font(.callout.weight(.medium)).foregroundStyle(ice)
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                    #endif
                    .disabled(player.busy)
                }
                Spacer()
                if expanded {
                    Button("Reset to analysis") {
                        if let setting = player.setting {
                            player.values = setting.baseline
                            player.tune()
                        }
                    }.buttonStyle(.plain).foregroundStyle(ice).font(.callout).disabled(player.busy || player.values == player.setting?.baseline)
                } else {
                    Text(String(format: "%.1f → −16.0 LUFS", record.analysis.lufs)
                        .replacingOccurrences(of: "-", with: "−"))
                        .font(.caption.monospacedDigit()).foregroundStyle(ice)
                }
            }.lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 12).frame(minHeight: 44).libraryGlass(18)
            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { expanded.toggle() }
            } label: {
                HStack {
                    Label("Sound & EQ", systemImage: "slider.horizontal.3").font(.headline)
                    Spacer()
                    if !expanded && textSize < .xxLarge {
                        Text(String(format: "Space %.0f%% · Boost %.0f%%", player.values.space * 100, player.values.boost * 100))
                            .font(.caption.monospacedDigit()).foregroundStyle(ice)
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.up")
                }.lineLimit(1).padding(.horizontal, 16).frame(minHeight: expanded ? 44 : 50).libraryGlass(18)
            }.buttonStyle(.plain)
            if expanded { controls(record) }
        }
    }

    private func skip(_ delta: Int) -> some View {
        Button { player.step(delta) } label: {
            Image(systemName: delta < 0 ? "backward.fill" : "forward.fill")
                .font(.title2).frame(width: 48, height: 48)
        }.buttonStyle(.plain).disabled(blocked || player.adjacent(delta) == nil)
            .accessibilityLabel(delta < 0 ? "Previous" : "Next")
    }

    private var playButton: some View {
        Button { player.toggle() } label: {
            Image(systemName: player.playback.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3).foregroundStyle(.black).frame(width: 48, height: 48).background(ice, in: Circle())
        }.buttonStyle(.plain).disabled(!player.playback.isPlaying && (blocked || player.pendingProfile != nil || !player.playback.loaded || player.busy))
            .accessibilityLabel(player.playback.isPlaying ? "Pause" : "Play")
    }

    @ViewBuilder private func controls(_ record: LibraryRecord) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text("EQ  ·  dB").font(.caption2.bold()).tracking(1)
                    Spacer()
                    LineKey(dashed: true, name: "Profile")
                    LineKey(dashed: false, name: "Tuned")
                }.foregroundStyle(ice)
                LibraryCurve(values: player.values, profile: player.profile, rate: player.playback.rate)
                Picker("Tuning controls", selection: $panel) {
                    ForEach(["EQ", "Spatial", "Output"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden()
                VStack(spacing: 4) {
                    switch panel {
                    case "Spatial":
                        adjustment("Width", \.width, 0.5...1.5)
                        adjustment("Crossfeed", \.crossfeed, 0...1)
                        adjustment("Space", \.space, 0...1)
                    case "Output":
                        metric("True peak", record.analysis.truePeak, "dBTP")
                        adjustment("Boost", \.boost, 0...1)
                        adjustment("Gain", \.gain, -24...0, db: true)
                        Label("Boost can significantly increase volume.", systemImage: "speaker.wave.2")
                            .font(.footnote).foregroundStyle(Color(white: 0.8)).padding(.top, 8)
                    default:
                        adjustment("Bass", \.bass, -6...6, db: true)
                        adjustment("Presence", \.presence, -6...6, db: true)
                        adjustment("Air", \.air, -6...6, db: true)
                    }
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }.disabled(player.busy).libraryGlass()
        HStack {
            Button(player.dirty ? "Discard…" : "Reload") {
                reloadAfterDiscard = true
                if player.dirty { discard = true } else { player.reload() }
            }
            Spacer()
            if player.dirty {
                Text("Save or discard to switch headphones").font(.caption).foregroundStyle(Color(white: 0.78))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Save tuning") { player.save() }.buttonStyle(LibraryAction()).fixedSize()
            } else {
                Text("Use + or − for fine adjustments").font(.footnote).foregroundStyle(Color(white: 0.78))
            }
        }.buttonStyle(.plain).foregroundStyle(ice).frame(minHeight: 42).disabled(player.busy)
    }

    private func metric(_ name: String, _ amount: Double, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(Color(white: 0.8))
            Text(String(format: "%.1f ", roundedDB(amount, threshold: 0.05)).replacingOccurrences(of: "-", with: "−") + unit)
                .monospacedDigit().font(.footnote.weight(.medium)).foregroundStyle(ice)
        }
    }

    private func adjustment(_ name: String, _ key: WritableKeyPath<LibraryValues, Double>,
                            _ range: ClosedRange<Double>, db: Bool = false) -> some View {
        let value = player.values[keyPath: key]
        let label = db ? displayDB(value).replacingOccurrences(of: "-", with: "−")
                       : String(format: "%.0f%%", value * 100)
        let step = db ? 0.25 : 0.01
        func update(_ next: Double) {
            let neutral = key == \.width ? 1.0 : 0.0
            let snapped = abs(next - neutral) < step * 0.8 ? neutral : (next / step).rounded() * step
            player.values[keyPath: key] = min(range.upperBound, max(range.lowerBound, snapped))
            player.tune()
        }
        let rail = LibraryRail(value: value, neutral: key == \.width ? 1 : 0, range: range)
        func fine(_ sign: Double) -> some View {
            Button {
                update(value + sign * step)
            } label: {
                Image(systemName: sign < 0 ? "minus" : "plus")
                    .font(.callout.weight(.semibold)).foregroundStyle(ice)
                    .frame(width: 29, height: 29).background(.white.opacity(0.09), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(sign < 0 ? value <= range.lowerBound : value >= range.upperBound)
                .accessibilityLabel((sign < 0 ? "Decrease " : "Increase ") + name)
        }
        return VStack(spacing: 0) {
            HStack {
                Text(name).font(.callout.weight(.semibold))
                Spacer()
                Text(label).font(.callout.monospacedDigit()).foregroundStyle(ice)
            }.padding(.horizontal, 8)
            HStack(spacing: 0) {
                fine(-1)
                #if os(macOS)
                GeometryReader { geo in
                    rail.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged {
                            focus = name
                            let fraction = ($0.location.x - 10) / max(1, geo.size.width - 20)
                            update(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
                        })
                }.frame(height: 24).focusable().focused($focus, equals: name)
                    .focusEffectDisabled().libraryFocus(focus == name)
                    .onMoveCommand {
                        if $0 == .left || $0 == .down { update(value - step) }
                        if $0 == .right || $0 == .up { update(value + step) }
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(label)
                    .accessibilityAdjustableAction { update(value + ($0 == .increment ? step : -step)) }
                #else
                GeometryReader { geo in
                    let move: (CGFloat) -> Void = { x in
                        let fraction = (x - 10) / max(1, geo.size.width - 20)
                        update(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
                    }
                    rail.overlay {
                        HorizontalAdjustment(preview: { x in if let x { move(x) } }, commit: move, tapToSeek: true)
                    }
                }.frame(height: 44)
                    .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(label)
                    .accessibilityAdjustableAction { update(value + ($0 == .increment ? step : -step)) }
                #endif
                fine(1)
            }
        }
    }
}

private struct LineKey: View {
    let dashed: Bool
    let name: String
    var body: some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                var path = Path()
                path.move(to: CGPoint(x: 0, y: 3))
                path.addLine(to: CGPoint(x: size.width, y: 3))
                context.stroke(path, with: .color(dashed ? .white.opacity(0.72) : ice),
                               style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [3, 3] : []))
            }.frame(width: 19, height: 6)
            Text(name).font(.caption)
        }
    }
}

private struct LibraryRail: View {
    let value, neutral: Double
    let range: ClosedRange<Double>
    var timeline = false

    var body: some View {
        Canvas { context, size in
            func x(_ v: Double) -> Double {
                10 + (size.width - 20) * (v - range.lowerBound) / (range.upperBound - range.lowerBound)
            }
            let y = size.height / 2
            let a = x(neutral), b = x(value)
            let rail = CGRect(x: 10, y: y - 2, width: size.width - 20, height: 4)
            context.fill(Path(roundedRect: rail, cornerRadius: 2), with: .color(.white.opacity(0.17)))
            if !timeline && range.contains(neutral) {
                context.fill(Path(CGRect(x: a - 0.5, y: y - 9, width: 1, height: 18)), with: .color(.white.opacity(0.6)))
            }
            context.fill(Path(CGRect(x: min(a,b), y: y - 2, width: abs(a-b), height: 4)), with: .color(ice))
            let r = timeline ? 6.0 : 8.0
            let knob = Path(ellipseIn: CGRect(x: b-r, y: y-r, width: 2*r, height: 2*r))
            context.fill(knob, with: .linearGradient(Gradient(colors: [.white, ice]),
                startPoint: CGPoint(x: b, y: y-r), endPoint: CGPoint(x: b, y: y+r)))
            if value != neutral && !timeline {
                context.fill(Path(ellipseIn: CGRect(x: b-2, y: y-2, width: 4, height: 4)), with: .color(.black.opacity(0.7)))
            }
        }.accessibilityHidden(true)
    }
}

private struct LibraryCurve: View {
    let values: LibraryValues
    let profile: Reference
    let rate: Double

    var body: some View {
        let g = profile.gains(values.bass, values.presence, values.air)
        let trim = pa_trim_db(rate, g.number, g.bass, g.presence, g.air)
        let top = min(20000, rate * 0.49)
        Canvas { context, size in
            let mid = (size.height - 20) / 2
            let width = size.width - 52
            let response = (0...128).map { i in
                pa_response(rate, g.number, g.bass, g.presence, g.air, 20 * pow(top/20, Double(i)/128)) - trim
            }
            let base = profile.gains(0, 0, 0)
            let baseTrim = pa_trim_db(rate, base.number, base.bass, base.presence, base.air)
            let reference = (0...128).map { i in
                pa_response(rate, base.number, base.bass, base.presence, base.air, 20 * pow(top/20, Double(i)/128)) - baseTrim
            }
            let scale = max(6, ceil((response + reference).map(abs).max() ?? 0))
            let grid = mid - 7
            for sign in [-1.0, -0.5, 0, 0.5, 1] {
                let y = mid - sign * grid
                let label = sign == 0 ? "0" : (sign > 0 ? "+" : "−") + String(format: "%g", abs(sign * scale))
                context.draw(Text(label).font(.caption2.monospacedDigit()).foregroundColor(Color(white: 0.77)),
                             at: CGPoint(x: 10, y: y))
                context.fill(Path(CGRect(x: 30, y: y, width: width, height: 1)),
                             with: .color(.white.opacity(sign == 0 ? 0.23 : 0.10)))
            }
            for hz in [20.0, 100, 1000, 5000, 20000] where hz <= top {
                let x = 30 + width * log(hz/20) / log(top/20)
                context.fill(Path(CGRect(x: x, y: 7, width: 1, height: grid*2)), with: .color(.white.opacity(0.07)))
                let label = hz >= 1000 ? "\(Int(hz/1000))k" : hz == 20 ? "20 Hz" : "\(Int(hz))"
                context.draw(Text(label).font(.caption2.monospacedDigit()).foregroundColor(Color(white: 0.77)),
                             at: CGPoint(x: x, y: size.height - 7))
            }
            var baseline = Path()
            for (index, db) in reference.enumerated() {
                let point = CGPoint(x: 30 + Double(index)/128 * width, y: mid - db * grid / scale)
                if index == 0 { baseline.move(to: point) } else { baseline.addLine(to: point) }
            }
            context.stroke(baseline, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            var line = Path()
            for (index, db) in response.enumerated() {
                let point = CGPoint(x: 30 + Double(index)/128 * width, y: mid - db * grid / scale)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: 30+width, y: mid))
            area.addLine(to: CGPoint(x: 30, y: mid))
            area.closeSubpath()
            context.fill(area, with: .color(ice.opacity(0.19)))
            context.stroke(line, with: .color(ice), lineWidth: 2)
            for (hz, band) in [(120.0, "Bass"), (2600.0, "Presence"), (10000.0, "Air")] where hz < top {
                let t = log(hz/20) / log(top/20)
                let db = pa_response(rate, g.number, g.bass, g.presence, g.air, hz) - trim
                let dot = Path(ellipseIn: CGRect(x: 27+t*width, y: mid-db*grid/scale-3, width: 6, height: 6))
                context.fill(dot, with: .color(.white))
                let y = mid - db * grid / scale
                let labelY = (db > 0 && y > 20) || y > mid+grid-18 ? y-16 : y+16
                context.draw(Text(band).font(.caption2.weight(.semibold)).foregroundColor(.white),
                             at: CGPoint(x: 30 + t*width, y: labelY))
            }
        }.frame(height: 100).accessibilityLabel("Profile and EQ response relative to dry level in decibels")
    }
}

#if DEBUG
extension OwnedPlayer {
    static func fixture(editor: Bool) -> OwnedPlayer {
        let player = OwnedPlayer(defaults: nil)
        player.connected = true
        let titles = ["Northern Tide", "Evening Light", "Glass Harbour", "First Snow", "Silver Current", "Folded Maps", "Headlands", "Ascent"]
        let artists = ["Studio Sessions", "Nora West", "Ellis Field", "Eira", "Jon Linden", "Mika Vale", "Studio Sessions", "Eira"]
        let albums = ["Nightfall", "Sunroom", "Signal", "Still Air", "Between Islands", "Margins", "Nightfall", "Still Air"]
        player.songs = titles.indices.map { i in
            OwnedSong(id: String(i), title: titles[i], artist: artists[i], album: albums[i],
                      ext: ["flac", "m4a", "wav"][i % 3])
        }
        // Offscreen QA can supply an authenticated catalog export without credentials.
        if let folder = ProcessInfo.processInfo.environment["AEQ_QA_COVERS"] {
            let root = URL(fileURLWithPath: folder)
            let data = try! Data(contentsOf: root.appendingPathComponent("songs.json"))
            player.songs = try! JSONDecoder().decode([OwnedSong].self, from: data)
            let client = try! LibraryClient(address: "http://127.0.0.1:1", token: UUID().uuidString)
            player.client = client
            for song in player.songs.prefix(14) {
                let bytes = try! Data(contentsOf: root.appendingPathComponent(song.id + ".jpg"))
                let image = CoverCache.decode(bytes)!
                #if os(iOS)
                precondition(UIImage(cgImage: image).size.width > 0)
                #else
                precondition(NSImage(cgImage: image, size: .zero).size.width > 0)
                #endif
                client.covers.insert(image, for: song.id)
            }
            player.cover = client.covers.image(player.songs[0].id)
        }
        if editor {
            let item = player.songs[0]
            player.selection = item
            let values = LibraryValues(bass: -1.5, presence: 1.25, air: 0.75, space: 0.24, gain: -3)
            player.record = LibraryRecord(id: item.id, analysis: .init(lufs: item.lufs ?? -13, truePeak: -0.8, lra: item.lra ?? 7.4),
                presets: ["clarity": .init(values: values, baseline: LibraryValues(), revision: 2)])
            player.profile = .clarity
            player.applyResolvedEQ(syncScope: true)
            player.playback = .opened(title: item.title, duration: 220, rate: 48000, channels: 2)
            player.playback.position = 58
        }
        return player
    }
}
#endif

private extension View {
    func libraryGlass(_ radius: CGFloat = 22) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(LinearGradient(colors: [ice.opacity(0.10), .white.opacity(0.035), ice.opacity(0.055)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.07), ice.opacity(0.15)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
    }

    func libraryFocus(_ focused: Bool) -> some View {
        overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? ice : .clear, lineWidth: 1.5).padding(-2).allowsHitTesting(false))
    }
}

private struct LibraryAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(Color.black)
            .padding(.horizontal, 18).frame(minHeight: 42)
            .background(ice.opacity(enabled ? 1 : 0.53), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// A deterministic record sleeve for files whose catalog entry has no image.
private struct Sleeve: View {
    let seed: String

    var body: some View {
        let code = seed.utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        let hues = [0.57, 0.08, 0.73, 0.52, 0.63, 0.96, 0.12, 0.68]
        let tint = Color(hue: hues[code % hues.count], saturation: 0.46, brightness: 1)
        Canvas { context, size in
            let w = size.width
            let phase = Double(code % 17)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [.black, tint.opacity(0.78)]), startPoint: .zero, endPoint: CGPoint(x: w, y: w)))
            let x = w * (0.25 + Double(code % 6) * 0.09)
            context.fill(Path(ellipseIn: CGRect(x: x - w*0.14, y: w*0.16, width: w*0.28, height: w*0.28)),
                         with: .color(.white.opacity(0.9)))
            for n in 0..<18 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: w))
                for i in 0...48 {
                    let t = Double(i)/48
                    let a = sin(t*5 + phase + Double(n)*0.15) * 0.12
                    let b = cos(t*10 + phase - Double(n)*0.08) * 0.045
                    ridge.addLine(to: CGPoint(x: t*w, y: w*(0.46 + a + b + Double(n)*0.032)))
                }
                ridge.addLine(to: CGPoint(x: w, y: w))
                context.fill(ridge, with: .color(.black.opacity(0.63)))
                context.stroke(ridge, with: .color(tint.opacity(0.85)), lineWidth: w*0.009)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.2), lineWidth: 0.7))
            .accessibilityHidden(true)
    }
}

func roundedDB(_ value: Double, threshold: Double = 0.005) -> Double {
    abs(value) < threshold ? 0 : value
}

func displayDB(_ value: Double) -> String {
    abs(value) < 0.005 ? "0.00 dB" : String(format: "%+.2f dB", value)
}

struct CoverImage: View {
    let image: CGImage
    var body: some View {
        #if os(iOS)
        Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFill()
        #else
        Image(nsImage: NSImage(cgImage: image, size: .zero)).resizable().scaledToFill()
        #endif
    }
}

struct CatalogCover: View {
    let song: OwnedSong
    let client: LibraryClient?
    var side: CGFloat = 50
    @State private var loaded: CGImage?

    var body: some View {
        Group {
            if let image = loaded ?? client?.covers.image(song.id) { CoverImage(image: image) }
            else { Sleeve(seed: song.id) }
        }.frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task(id: song.id) {
                loaded = nil
                if let image = try? await client?.cover(song), !Task.isCancelled { loaded = image }
            }
    }
}
