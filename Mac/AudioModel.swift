import AVFoundation
import AppKit
import Combine
import Foundation

// Confined to the HAL queue, including the sole writer to the C11 DSP.
protocol AudioStream: AnyObject {
    func start(route: AudioRoute, intent: Progress, tone: Tone, bypass: Bool) throws -> Double
    func stop() throws
    func peak() throws -> Double
    func bands() -> [Float]
    func apply(_ tone: Tone, bypass: Bool)
}

extension AudioStream {
    func bands() -> [Float] { [0, 0, 0, 0, 0] }
}

private final class HardwareStream: AudioStream {
    private let capture = pc_create()
    deinit { pc_destroy(capture) }

    func start(route: AudioRoute, intent: Progress, tone: Tone, bypass: Bool) throws -> Double {
        let started = pc_start(capture, route.id, { tone.apply($0, bypass: bypass) }) {
            !intent.isCancelled && AudioRoute.current() == route
        }
        guard started, pc_dsp(capture) != nil else {
            throw ControlError(String(cString: pc_error(capture)))
        }
        return pc_rate(capture)
    }
    func stop() throws {
        guard pc_stop(capture) else { throw ControlError(String(cString: pc_error(capture))) }
    }
    func peak() throws -> Double {
        guard pc_healthy(capture) else { throw ControlError(String(cString: pc_error(capture))) }
        return Double(pa_peak(pc_dsp(capture)))
    }
    func bands() -> [Float] {
        var raw = [Float](repeating: 0, count: 5)
        pc_bands(capture, &raw)
        return raw
    }
    var auditionProgress: UInt64 { blind_progress(pc_mix(capture)) }
    func audition(_ preview: BlindPreview?) {
        if let mix = pc_mix(capture) { BlindPreview.publish(preview, to: mix) }
    }
    func apply(_ tone: Tone, bypass: Bool) {
        audition(nil)
        if let dsp = pc_dsp(capture) { tone.apply(dsp, bypass: bypass) }
    }
}

enum TuningAction {
    case none, edit, undo, redo, restore, save
}

enum TuningSource: String, Equatable, Sendable {
    case streamActive
    case songOverride
    case outputRoute
    case headphoneDefault
    case factoryBaseline

    init(tier: ActiveEQTier) {
        switch tier {
        case .songOverride: self = .songOverride
        case .headphoneDefault: self = .headphoneDefault
        case .factoryBaseline: self = .factoryBaseline
        }
    }
}

/// All commands, route transitions and UI changes are serialized on the main queue.
final class AudioModel: ObservableObject {
    private struct DeferredHeadphoneDefault {
        let profile: HeadphoneDefaultProfile?
        let accountGeneration: UUID
    }

    @Published private(set) var route: AudioRoute?
    @Published private(set) var tone = Tone()
    @Published private(set) var saved: Tone?
    @Published private(set) var bypass = false
    @Published private(set) var playing = false
    @Published private(set) var desired = false
    @Published private(set) var failure: String?
    @Published private(set) var controlError: String?
    @Published private(set) var rate: Double = 0
    @Published private(set) var origin = "Listening profile"
    @Published private(set) var lastTuningAction: TuningAction = .none
    @Published private(set) var revision = UUID().uuidString
    @Published var eqScope: EQScope = .headphoneDefault
    @Published private(set) var headphoneDefaults: [Reference: HeadphoneDefaultProfile] = [:]
    @Published private(set) var activeEQTier: ActiveEQTier = .factoryBaseline
    @Published private(set) var tuningSource: TuningSource = .factoryBaseline
    @Published private(set) var routeLevelCapped = false
    @Published var headphoneGain: Double = 0.0
    private var uncappedRouteTone: Tone?
    private var uncappedRouteGain: Double?
    private var routeBaselineGain: Double?
    /// Last audible output level across connected outputs (persists across transient `nil` disconnects
    /// so `Output A -> nil -> louder Output B` cannot bypass the no-auto-volume-increase guard).
    private var lastAudibleLevel: (boost: Double, gain: Double)?
    private var pendingHeadphoneDefaults: [Reference: DeferredHeadphoneDefault] = [:]
    private let profileCache: HeadphoneProfileCache
    private var headphoneRefreshTask: Task<Void, Never>?
    private var systemMeterTimer: Timer?
    private var systemSmoother = AudioBandSmoother()
    let meter = LevelMeter()
    let deck = Playback()
    let libraryLogin: LibraryLogin
    private let automaticLibrary: Bool
    private var libraryPaused = false
    private var libraryWarning = ""
    private var lastImportStatus = ""
    private var importOutcome: ImportOutcome?
    private var playbackFailed = false
    private var libraryRestore: Task<Void, Never>?
    private var playlistRefreshTask: Task<Void, Never>?
    private var playlistRefreshID = UUID()
    private var playlistNoticeID = UUID()
    private var libraryNetwork: LibraryNetwork?
    private var observation: AnyCancellable?
    @Published private(set) var enhancementEnabled = false
    private struct ParkedTrack {
        let record: LibraryRecord
        let edit: EditState
        let route: String?
        let dirty: Bool
    }
    private var parked: ParkedTrack?
    private var returnAfterSave = false
    private var shuttingDown = false
    var isRestoringLibrary: Bool { libraryRestore != nil || deck.connecting }
    var isRestoringPlaylists: Bool { playlistRefreshTask != nil || deck.playlistsLoading }
    var inLibrary: Bool { deck.source == .library }
    var active: Bool { inLibrary ? deck.state.isPlaying : playing }
    var effectiveRate: Double { deck.source == .system ? rate : deck.state.rate }
    private var memory: RouteMemory
    private var memoryBeforeSave: RouteMemory?
    private var headphoneDefaultsBeforeSave: [Reference: HeadphoneDefaultProfile]?
    private var monitor: RouteListener?
    private var timer: Timer?
    private let hal = DispatchQueue(label: "aeq.hal", qos: .userInitiated)
    private let stream: AudioStream
    private let current: () -> AudioRoute?
    // Stop can cancel an in-flight HAL setup even while the serial queue is busy.
    private var intent = Progress(totalUnitCount: 1)
    private var quietTicks = 0
    @Published private(set) var stopping = false
    @Published private(set) var silent = false
    typealias EditState = (tone: Tone, bypass: Bool, origin: String, gain: Double, headphoneGain: Double)
    @Published private var history: [EditState] = []
    @Published private var future: [EditState] = []
    private var snapshot: EditState { (tone, bypass, origin, deck.gain, headphoneGain) }
    var undoState: EditState? { history.last }
    var canRedo: Bool { !future.isEmpty }
    private var libraryAccountGeneration = UUID()
    @Published private(set) var previewEnded = false
    private var pending: DispatchWorkItem?
    private var sleeping = false
    private var starting = false
    private var ticks = 0
    private let inbox: LocalInbox
    #if LIBRARY_TEST
    var isolatedImport: (script: URL, root: URL)?
    #endif
    #if !LIBRARY_TEST && !STREAM_TEST
    private(set) var widgetBridge: WidgetBridge?

    func attachWidgetBridge(_ bridge: WidgetBridge) {
        widgetBridge?.shutdown(from: self)
        widgetBridge = bridge
        bridge.start(observing: self)
    }

    private func setupLiveWidgetBridge() {
        let process = ProcessInfo.processInfo
        guard !process.arguments.contains(where: { $0.hasPrefix("--qa") || $0.hasPrefix("--check") }),
              process.environment["XCTestConfigurationFilePath"] == nil,
              process.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        if let store = WidgetStore.shared {
            attachWidgetBridge(WidgetBridge(store: store))
        }
    }

    private func shutdownWidgetBridge() {
        widgetBridge?.shutdown(from: self)
        widgetBridge = nil
    }

    func drainWidgetCommands() {
        widgetBridge?.drainCommands(into: self)
    }

    private func flushWidgetDeferredCommands() {
        widgetBridge?.flushDeferredCommands(into: self)
    }
    #else
    private func setupLiveWidgetBridge() {}
    private func shutdownWidgetBridge() {}
    func drainWidgetCommands() {}
    private func flushWidgetDeferredCommands() {}
    #endif

    private let broadcastPort: UInt16
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    var hasSongOverride: Bool {
        resolvedEQ(for: tone.preset).hasSongOverride
    }
    var hasHeadphoneDefault: Bool {
        headphoneDefaults[tone.preset]?.valid == true
    }

    func resolvedEQ(for preset: Reference) -> ResolvedEQ {
        let songID = deck.selected?.song?.id ?? deck.record?.id
        let rev = deck.record?.presets[preset.rawValue]?.revision ?? 0
        let cleared = songID.map { profileCache.isSongOverrideCleared(songID: $0, headphone: preset, revision: rev) } ?? false
        return TwoTierEQ.resolve(
            headphone: preset,
            record: deck.record,
            headphoneDefault: headphoneDefaults[preset],
            songOverrideCleared: cleared
        )
    }

    private func tone(from values: LibraryValues, preset: Reference) -> Tone {
        Tone(preset: preset, bass: values.bass, presence: values.presence, air: values.air,
             width: values.width, crossfeed: values.crossfeed, space: values.space, boost: values.boost)
    }

    var activeEditableGain: Double {
        if inLibrary && eqScope == .songOverride {
            return deck.gain
        }
        return headphoneGain
    }

    var effectiveLibraryGain: Double {
        if eqScope == .songOverride {
            return deck.gain
        }
        let trackBaseline = deck.record?.presets[tone.preset.rawValue]?.baseline.gain ?? 0
        return deck.record != nil
            ? TwoTierEQ.effectiveGain(trackBaselineGain: trackBaseline, headphoneGain: headphoneGain)
            : headphoneGain
    }

    var tuningSourceLabel: String {
        let base: String
        switch tuningSource {
        case .streamActive:
            base = "Stream · \(tone.preset.name)"
        case .songOverride:
            base = ActiveEQTier.songOverride.label(for: tone.preset)
        case .outputRoute:
            let name = route?.title ?? "this output"
            base = "Saved for \(name)"
        case .headphoneDefault:
            base = ActiveEQTier.headphoneDefault.label(for: tone.preset)
        case .factoryBaseline:
            base = ActiveEQTier.factoryBaseline.label(for: tone.preset)
        }
        return routeLevelCapped ? "\(base) · level matched" : base
    }

    var modified: Bool {
        if inLibrary && eqScope == .songOverride {
            let resolved = resolvedEQ(for: tone.preset)
            let expectedTone = tone(from: resolved.values, preset: tone.preset)
            return tone != expectedTone || abs(deck.gain - resolved.effectiveGain) > 0.001
        }
        let savedBase = saved ?? Tone(preset: tone.preset)
        let savedGain = routeBaselineGain ?? (headphoneDefaults[tone.preset]?.gain ?? 0.0)
        return tone != savedBase || abs(headphoneGain - savedGain) > 0.001
    }
    var unsavedTrack: Bool { deck.record != nil && eqScope == .songOverride && modified }
    func adjustGain(_ db: Double) {
        guard (-24...0).contains(db) else { return }
        if inLibrary && eqScope == .songOverride {
            guard deck.record != nil else { return }
            if abs(db - deck.gain) < 0.0001 { return }
            checkpoint(snapshot)
            deck.gain = db
            lastTuningAction = .edit
            sync()
        } else {
            if abs(db - headphoneGain) < 0.0001 { return }
            checkpoint(snapshot)
            headphoneGain = db
            deck.gain = effectiveLibraryGain
            deck.gainProfile = tone.preset
            lastTuningAction = .edit
            sync()
        }
    }
    var runningTitle: String {
        if deck.source != .system { return deck.state.status }
        if stopping && !desired { return "Stopping…" }
        if playing { return silent ? "No signal yet" : bypass ? "Bypassed" : "Processing" }
        if desired { return route == nil ? "Waiting for output" : "Connecting…" }
        return failure == nil ? "Stopped" : "Stopped · check audio"
    }

    init(stream: AudioStream? = nil, current: @escaping () -> AudioRoute? = AudioRoute.current,
         inbox: LocalInbox = LocalInbox(), login: LibraryLogin? = nil, autoEnhance: Bool? = nil,
         broadcastPort: UInt16 = Broadcast.port, defaults: UserDefaults? = nil) {
        self.broadcastPort = broadcastPort
        let effectiveDefaults = defaults ?? (stream == nil ? .standard : nil)
        self.profileCache = HeadphoneProfileCache(effectiveDefaults)
        self.headphoneDefaults = profileCache.loadDefaults()
        libraryLogin = login ?? LibraryLogin()
        automaticLibrary = stream == nil || login != nil
        self.stream = stream ?? HardwareStream()
        memory = RouteMemory(effectiveDefaults)
        self.current = current
        self.inbox = inbox
        deck.preferences = effectiveDefaults
        if stream == nil { deck.media = LibraryMedia() }
        deck.onDrained = { [weak self] in self?.startStream() }
        observation = deck.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        changeRoute(to: current())
        do { try inbox.open() }
        catch { controlError = "Local commands unavailable. " + error.localizedDescription }
        let clock = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        // Respect persisted On/Off state from effectiveDefaults (standard in production, or explicit suite in tests).
        let initialEnhance: Bool = {
            if let explicit = autoEnhance { return explicit }
            if let persisted = profileCache.loadEnhancementOn() {
                return persisted
            }
            return stream == nil && Self.automaticLaunch
        }()
        if initialEnhance { togglePower() }
        guard stream == nil else { return }
        restoreLibrary()
        libraryNetwork = LibraryNetwork { [weak self] in self?.restoreLibrary() }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { $0.restoreLibrary() }
        monitor = RouteListener { [weak self] in self?.refreshRoute() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { model in
            model.sleep()
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { model in
            model.wake()
        }
        observe(NotificationCenter.default, NSApplication.willTerminateNotification) { model in
            model.shutdown()
        }
        setupLiveWidgetBridge()
    }

    static var automaticLaunch: Bool {
        let process = ProcessInfo.processInfo
        guard !process.arguments.contains(where: { $0.hasPrefix("--qa") || $0.hasPrefix("--check") }),
              process.environment["XCTestConfigurationFilePath"] == nil,
              process.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return false }
        let defaults = UserDefaults.standard
        if let persisted = HeadphoneProfileCache(defaults).loadEnhancementOn() {
            return persisted
        }
        return defaults.object(forKey: "autoEnhance") == nil || defaults.bool(forKey: "autoEnhance")
    }

    func sleep() {
        sleeping = true
        pauseTrack()
        stopStream()
    }

    func wake() {
        guard sleeping else { return }
        sleeping = false
        restoreLibrary()
        refreshRoute()
        if inLibrary { returnToSystem() }
        scheduleStart()
    }

    func shutdown() {
        shutdownWidgetBridge()
        deck.rememberPosition()
        shuttingDown = true
        pauseLibraryRestore()
        playlistRefreshTask?.cancel()
        playlistRefreshTask = nil
        headphoneRefreshTask?.cancel()
        headphoneRefreshTask = nil
        systemMeterTimer?.invalidate()
        systemMeterTimer = nil
        deck.close()
        broadcast.stop()
        desired = false
        timer?.invalidate()
        inbox.close()
        stopStream()
        // Do not block application termination indefinitely on a system permission sheet.
        let drained = DispatchSemaphore(value: 0)
        hal.async { drained.signal() }
        _ = drained.wait(timeout: .now() + 1)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         perform: @escaping (AudioModel) -> Void) {
        let handle = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { perform(self) }
        }
        observers.append((center, handle))
    }

    deinit {
        intent.cancel()
        timer?.invalidate()
        systemMeterTimer?.invalidate()
        pending?.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
        hal.async { [stream] in try? stream.stop() }
        inbox.close()
    }

    private func startSystemMeterTimer() {
        guard systemMeterTimer == nil else { return }
        let clock = Timer(timeInterval: 0.033, repeats: true) { [weak self] _ in
            guard let self, self.playing, !self.sleeping else { return }
            let token = self.intent
            self.hal.async { [weak self, stream = self.stream] in
                let raw = stream.bands()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.intent === token, self.playing else { return }
                    let targetBands = raw.count >= 4 ? Array(raw.prefix(4)) : [0, 0, 0, 0]
                    let targetRMS = raw.count >= 5 ? raw[4] : 0
                    let smoothed = self.systemSmoother.step(targetBands: targetBands, targetRMS: targetRMS, dt: 0.033)
                    self.meter.update(bands: smoothed.bands, rms: smoothed.rms, peak: self.meter.level)
                }
            }
        }
        systemMeterTimer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func stopSystemMeterTimer() {
        systemMeterTimer?.invalidate()
        systemMeterTimer = nil
        systemSmoother.reset()
    }

    private func tick() {
        guard !sleeping else { return }
        ticks += 1
        if ticks % 5 == 0 {
            refreshRoute()
            drainWidgetCommands()
        }
        if playing {
            let token = intent
            hal.async { [weak self, stream] in
                let sample = Result { try stream.peak() }
                let progress = (stream as? HardwareStream)?.auditionProgress ?? 0
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.intent === token else { return }
                    switch sample {
                    case .success(let value):
                        self.meter.auditionProgress = progress
                        self.meter.level = value
                        self.quietTicks = value > 0.000001 ? 0 : self.quietTicks + 1
                        if self.silent != (self.quietTicks >= 25) { self.silent.toggle() }
                    case .failure(let error):
                        self.refreshRoute()
                        guard self.intent === token else { return }
                        self.stopStream()
                        self.desired = false
                        self.failure = error.localizedDescription
                    }
                }
            }
        }
        inbox.service { [weak self] command, reply in
            guard let self else { throw ControlError("App unavailable.") }
            try self.serviceControl(command, reply: reply)
        }
    }

    func serviceControl(_ command: LocalCommand, reply: @escaping (Reply) -> Void) throws {
        let state = try handle(command)
        let sharing = command.op == "stream" && command.enabled == true && state.starting
        let powering = command.op == "enhance" && !inLibrary
        guard sharing || powering else { reply(Reply(state: state)); return }
        // Both Network and HAL complete on main. Never replay a mutation or confirm a replacement session.
        let session = broadcast.token
        let operation = intent
        Task { @MainActor [weak self] in
            for _ in 0..<70 {
                guard let self, command.expires > Date().timeIntervalSince1970 else { break }
                if sharing {
                    guard self.broadcast.token == session else { break }
                    if self.broadcast.running {
                        reply(Reply(state: self.controlState(pairing: true)))
                        return
                    }
                } else {
                    guard self.intent === operation, self.failure == nil, !self.inLibrary,
                          self.enhancementEnabled == command.enabled else { break }
                    if !self.stopping && self.playing == command.enabled {
                        reply(Reply(state: self.controlState(pairing: false)))
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            if sharing, let self, self.broadcast.token == session, !self.broadcast.running {
                self.broadcast.stop(preserveMute: true)
                self.broadcastChanged()
            }
            reply(Reply(error: "Audio change not confirmed. Check status."))
        }
    }

    private func clearRouteLevelCap(preserveOutputBaseline: Bool = false) {
        routeLevelCapped = false
        uncappedRouteTone = nil
        uncappedRouteGain = nil
        if !preserveOutputBaseline {
            routeBaselineGain = nil
        }
    }

    private func recordAudibleLevel() {
        guard route != nil else { return }
        lastAudibleLevel = (boost: tone.boost, gain: headphoneGain)
    }

    private func capturePriorSystemState() -> Playback.PriorSystemState {
        Playback.PriorSystemState(
            tone: tone,
            saved: saved,
            bypass: bypass,
            headphoneGain: headphoneGain,
            routeBaselineGain: routeBaselineGain,
            tuningSource: tuningSource,
            routeLevelCapped: routeLevelCapped,
            uncappedRouteTone: uncappedRouteTone,
            uncappedRouteGain: uncappedRouteGain
        )
    }

    private func restorePriorSystemState(_ prior: Playback.PriorSystemState) {
        tone = prior.tone
        saved = prior.saved
        bypass = prior.bypass
        headphoneGain = prior.headphoneGain
        routeBaselineGain = prior.routeBaselineGain
        tuningSource = prior.tuningSource
        routeLevelCapped = prior.routeLevelCapped
        uncappedRouteTone = prior.uncappedRouteTone
        uncappedRouteGain = prior.uncappedRouteGain
        if tuningSource == .songOverride || (tuningSource == .streamActive && !broadcast.enabled && !broadcast.running) {
            tuningSource = resolveSystemTuningSource()
        }
    }

    private func resolveSystemTuningSource() -> TuningSource {
        if broadcast.enabled || broadcast.running { return .streamActive }
        let hpDefault = headphoneDefaults[tone.preset]
        let matchesHP = hpDefault.map {
            $0.valid && self.tone(from: $0.values, preset: tone.preset) == tone
        } ?? false
        if let route, let routeSaved = memory.saved(route.key),
           (routeSaved == tone || uncappedRouteTone == routeSaved) && !matchesHP {
            return .outputRoute
        }
        if hpDefault?.valid == true { return .headphoneDefault }
        return .factoryBaseline
    }

    /// Pure no-auto-volume-increase guard shared across all route recall branches.
    private static func applyRouteLevelGuard(
        candidateTone: Tone,
        candidateGain: Double,
        previousLevel: (boost: Double, gain: Double)?
    ) -> (tone: Tone, gain: Double, capped: Bool) {
        guard let previousLevel else {
            return (candidateTone, candidateGain, false)
        }
        var appliedTone = candidateTone
        var appliedGain = candidateGain
        var capped = false
        if appliedTone.boost > previousLevel.boost + 0.0001 {
            appliedTone.boost = previousLevel.boost
            capped = true
        }
        if appliedGain > previousLevel.gain + 0.0001 {
            appliedGain = previousLevel.gain
            capped = true
        }
        return (appliedTone, appliedGain, capped)
    }

    private func resolveRouteTuning(for target: AudioRoute?, previousLevel: (boost: Double, gain: Double)?) {
        clearRouteLevelCap()
        if let routeSaved = target.flatMap({ memory.saved($0.key) }) {
            let hpDefault = headphoneDefaults[routeSaved.preset]
            let matchesHeadphoneDefault = hpDefault.map {
                $0.valid && self.tone(from: $0.values, preset: routeSaved.preset) == routeSaved
            } ?? false
            let rawGain = hpDefault?.valid == true ? (hpDefault?.gain ?? 0) : 0
            let guarded = Self.applyRouteLevelGuard(
                candidateTone: routeSaved,
                candidateGain: rawGain,
                previousLevel: previousLevel
            )
            if guarded.capped {
                uncappedRouteTone = routeSaved
                uncappedRouteGain = rawGain
                routeLevelCapped = true
            }
            saved = guarded.tone
            tone = guarded.tone
            headphoneGain = guarded.gain
            tuningSource = matchesHeadphoneDefault ? .headphoneDefault : .outputRoute
            // Keep baseline gain pinned for output-specific tunings (and capped routes) so
            // remote headphone default refreshes never mark a clean output profile as Edited.
            if tuningSource == .outputRoute || abs(guarded.gain - rawGain) > 0.0001 {
                routeBaselineGain = guarded.gain
            }
            activeEQTier = matchesHeadphoneDefault ? .headphoneDefault : (hpDefault?.valid == true ? .headphoneDefault : .factoryBaseline)
            let outputName = target?.title ?? "this output"
            if matchesHeadphoneDefault {
                origin = guarded.capped ? "Using \(routeSaved.preset.name) default · level matched" : "Using \(routeSaved.preset.name) default"
            } else {
                origin = guarded.capped ? "Saved for \(outputName) · level matched" : "Saved for \(outputName)"
            }
        } else if target != nil, let last = profileCache.loadLastHeadphone() {
            if let hp = headphoneDefaults[last], hp.valid {
                let fullTone = tone(from: hp.values, preset: last)
                let guarded = Self.applyRouteLevelGuard(
                    candidateTone: fullTone,
                    candidateGain: hp.gain,
                    previousLevel: previousLevel
                )
                if guarded.capped {
                    uncappedRouteTone = fullTone
                    uncappedRouteGain = hp.gain
                    routeLevelCapped = true
                    if abs(guarded.gain - hp.gain) > 0.0001 {
                        routeBaselineGain = guarded.gain
                    }
                }
                saved = guarded.tone
                tone = guarded.tone
                headphoneGain = guarded.gain
                tuningSource = .headphoneDefault
                activeEQTier = .headphoneDefault
                origin = guarded.capped ? "Using \(last.name) default · level matched" : "Using \(last.name) default"
            } else {
                let factory = Tone(preset: last)
                let guarded = Self.applyRouteLevelGuard(
                    candidateTone: factory,
                    candidateGain: 0,
                    previousLevel: previousLevel
                )
                if guarded.capped {
                    uncappedRouteTone = factory
                    uncappedRouteGain = 0
                    routeLevelCapped = true
                    routeBaselineGain = guarded.gain
                }
                saved = nil
                tone = guarded.tone
                headphoneGain = guarded.gain
                tuningSource = .factoryBaseline
                activeEQTier = .factoryBaseline
                origin = guarded.capped ? "Restored \(last.name) · level matched" : "Restored \(last.name)"
            }
        } else {
            let factory = Tone()
            let guarded = Self.applyRouteLevelGuard(
                candidateTone: factory,
                candidateGain: 0,
                previousLevel: target != nil ? previousLevel : nil
            )
            if guarded.capped {
                uncappedRouteTone = factory
                uncappedRouteGain = 0
                routeLevelCapped = true
                routeBaselineGain = guarded.gain
            }
            saved = nil
            tone = guarded.tone
            headphoneGain = guarded.gain
            tuningSource = .factoryBaseline
            activeEQTier = .factoryBaseline
            origin = "New output · flat"
        }
        bypass = false
        lastTuningAction = .none
        recordAudibleLevel()
    }

    private func changeRoute(to new: AudioRoute?) {
        let previousRoute = route
        let changedOutput = new?.key != route?.key
        let wasDisconnected = route == nil
        let priorLevel: (boost: Double, gain: Double)? = previousRoute != nil
            ? (boost: tone.boost, gain: headphoneGain)
            : lastAudibleLevel
        if previousRoute != nil {
            lastAudibleLevel = (boost: tone.boost, gain: headphoneGain)
        }
        route = new
        if changedOutput {
            // While Live Stream is active, Stream tuning takes explicit priority over Mac's
            // per-output route memory so switching local outputs never hijacks the Stream.
            if broadcast.enabled || broadcast.running {
                clearRouteLevelCap()
                tuningSource = .streamActive
                origin = "Stream · \(tone.preset.name)"
                revision = UUID().uuidString
                return
            }
            previewEnded = modified || (wasDisconnected && previewEnded)
            clearHistory()
            replacedProfile = nil
            memoryBeforeSave = nil
            headphoneDefaultsBeforeSave = nil
            resolveRouteTuning(for: new, previousLevel: priorLevel)
        }
        revision = UUID().uuidString
    }

    /// Consciously apply the full saved tuning for the current output after a level-guarded route switch.
    func applySavedRouteTuning() {
        guard routeLevelCapped, let fullTone = uncappedRouteTone else { return }
        let fullGain = uncappedRouteGain ?? headphoneGain
        let keepOutputBaseline = tuningSource == .outputRoute
        clearRouteLevelCap()
        tone = fullTone
        if saved != nil { saved = fullTone }
        headphoneGain = fullGain
        if keepOutputBaseline { routeBaselineGain = fullGain }
        if tuningSource == .outputRoute, let name = route?.title {
            origin = "Saved for \(name)"
        } else if tuningSource == .headphoneDefault {
            origin = "Using \(fullTone.preset.name) default"
        } else {
            origin = "Restored \(fullTone.preset.name)"
        }
        recordAudibleLevel()
        sync()
    }

    /// Explicitly save tuning for the current Mac output route without modifying synced Headphone Defaults.
    func saveForCurrentOutput() {
        guard let route, route == current(), !bypass else { return }
        clearRouteLevelCap()
        replacedProfile = saved == tone ? nil : saved
        memoryBeforeSave = replacedProfile == nil ? nil : memory
        headphoneDefaultsBeforeSave = nil
        memory.save(tone, on: route.key)
        clearHistory()
        previewEnded = false
        saved = tone
        routeBaselineGain = headphoneGain
        tuningSource = .outputRoute
        origin = "Saved for \(route.title)"
        lastTuningAction = .save
        revision = UUID().uuidString
        recordAudibleLevel()
        sync()
    }

    /// Clear per-output route tuning for the active headphone on the current Mac output and inherit Headphone Default.
    func useHeadphoneDefaultForCurrentOutput() {
        guard let route else { return }
        let preset = tone.preset
        clearRouteLevelCap()
        checkpoint(snapshot)
        memory.clear(preset, on: route.key)
        applyHeadphoneDefaultOrFactory(for: preset, restoreOrigin: true)
        lastTuningAction = .restore
        recordAudibleLevel()
        sync()
    }

    private func applyHeadphoneDefaultOrFactory(for preset: Reference, restoreOrigin: Bool = false) {
        clearRouteLevelCap()
        if let hp = headphoneDefaults[preset], hp.valid {
            let resolved = tone(from: hp.values, preset: preset)
            tone = resolved
            saved = resolved
            headphoneGain = hp.gain
            activeEQTier = .headphoneDefault
            tuningSource = .headphoneDefault
            if restoreOrigin { origin = "Using \(preset.name) default" }
        } else {
            let factory = Tone(preset: preset)
            tone = factory
            saved = nil
            headphoneGain = 0
            activeEQTier = .factoryBaseline
            tuningSource = .factoryBaseline
            if restoreOrigin { origin = "Factory \(preset.name)" }
        }
    }

    func refreshRoute() {
        guard !sleeping, !shuttingDown else { return }
        let current = current()
        guard route != current else { return }
        let changedOutput = current?.key != route?.key
        stopStream()
        pauseTrack()
        deck.worker?.send(.routeChanged(unplugged: true))
        if changedOutput && inLibrary && (unsavedTrack || deck.saving) {
            // Keep the draft tied to its original headphone until a deliberate Save or Restore.
            route = current
            let nextSaved = current.flatMap { memory.saved($0.key) }
            let next = nextSaved ?? Tone()
            let nextSource: TuningSource = nextSaved != nil ? .outputRoute : .factoryBaseline
            deck.prior = Playback.PriorSystemState(
                tone: next,
                saved: nextSaved,
                bypass: false,
                headphoneGain: 0,
                routeBaselineGain: nextSaved != nil ? 0 : nil,
                tuningSource: nextSource,
                routeLevelCapped: false,
                uncappedRouteTone: nil,
                uncappedRouteGain: nil
            )
            deck.pendingProfile = next.preset
            deck.notice = "Output changed · Save or Restore to resume"
            revision = UUID().uuidString
        } else if inLibrary && changedOutput {
            changeRoute(to: current)
            deck.prior = capturePriorSystemState()
            installRecord()
        } else { changeRoute(to: current) }
        if inLibrary { deck.apply(tone, bypass: bypass, enabled: enhancementEnabled) }
        if inLibrary && !unsavedTrack && deck.pendingProfile == nil {
            returnToSystem()
        }
        failure = nil
        if !inLibrary { desired = enhancementEnabled }
        scheduleStart()
    }

    func togglePower() {
        enhancementEnabled.toggle()
        profileCache.saveEnhancementOn(enhancementEnabled)
        revision = UUID().uuidString
        if inLibrary {
            sync()
        } else if enhancementEnabled {
            requestSystem()
        } else {
            desired = false
            failure = nil
            stopStream()
        }
    }

    private func requestSystem() {
        guard enhancementEnabled, !inLibrary, !shuttingDown, !sleeping else { return }
        if !stopping && intent.isCancelled { intent = Progress(totalUnitCount: 1) }
        failure = nil
        refreshRoute()
        desired = true
        startStream()
    }

    private func scheduleStart() {
        pending?.cancel()
        guard desired, !sleeping, route != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.startStream()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func startStream() {
        // The last barrier to clear rechecks the current request. Never replay a toggle.
        guard desired, !shuttingDown, !inLibrary, !deck.draining, !stopping, !starting, !playing,
              pending == nil, !sleeping, let route else { return }
        if current() != route { refreshRoute(); return }
        starting = true
        let token = intent
        hal.async { [weak self, stream, tone, bypass] in
            guard !token.isCancelled else { return }
            let result = Result { try stream.start(route: route, intent: token, tone: tone, bypass: bypass) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.intent === token else { return }
                self.starting = false
                self.refreshRoute()
                guard self.intent === token, self.desired, !self.sleeping else { return }
                switch result {
                case .success(let rate):
                    self.playing = true
                    self.rate = rate
                    self.startSystemMeterTimer()
                    self.sync()
                case .failure(let error):
                    self.stopStream()
                    self.failure = error.localizedDescription
                    self.desired = false
                }
            }
        }
    }

    private func stopStream() {
        broadcast.flush()
        pending?.cancel()
        pending = nil
        intent.cancel()
        intent = Progress(totalUnitCount: 1)
        starting = false
        stopping = true
        let token = intent
        hal.async { [weak self, stream] in
            let result = Result { try stream.stop() }
            if case .failure = result { token.cancel() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.intent === token else { return }
                self.stopping = false
                if case .failure(let error) = result {
                    self.pending?.cancel()
                    self.pending = nil
                    self.desired = false
                    self.intent.cancel()
                    self.deck.resume = false
                    self.failure = error.localizedDescription
                } else {
                    self.resumeTrackIfReady()
                    self.startStream()
                    self.flushWidgetDeferredCommands()
                }
            }
        }
        quietTicks = 0
        silent = false
        playing = false
        rate = 0
        stopSystemMeterTimer()
        meter.reset()
        applyPendingHeadphoneDefaultsIfIdle()
        revision = UUID().uuidString
    }

    // A drag may deliver many values. Keep its initial state for one Undo,
    // but always snapshot the current draft when an agent starts a trial.
    private var manualGesture: UUID?
    @Published private(set) var replacedProfile: Tone?

    private func clearHistory() {
        history.removeAll()
        future.removeAll()
        manualGesture = nil
        lastTuningAction = .none
    }

    private func checkpoint(_ state: EditState) {
        if history.count >= 32 { history.removeFirst() }
        history.append(state)
        future.removeAll()
        manualGesture = nil
    }

    func profile(_ preset: Reference) -> Tone {
        if deck.record != nil {
            let resolved = resolvedEQ(for: preset)
            return tone(from: resolved.values, preset: preset)
        }
        if let hp = headphoneDefaults[preset], hp.valid {
            return tone(from: hp.values, preset: preset)
        }
        guard let route else { return Tone(preset: preset) }
        return memory.profile(preset, output: route.key)
    }

    func edit(_ value: Tone, source: String = "Manual preview", gesture: UUID? = nil) {
        guard value.valid else { return }
        if inLibrary && deck.selected != nil && deck.record == nil { return }
        if inLibrary && value.preset != tone.preset && !canLeaveTrack() { return }
        let presetChanged = value.preset != tone.preset
        previewEnded = false
        let manual = source == "Manual preview"
        if manual && gesture == nil {
            clearHistory()
        } else if manual ? (gesture != manualGesture || history.isEmpty)
                         : (source != "Agent preview" || origin != source || history.isEmpty) {
            checkpoint(snapshot)
        }
        future.removeAll()
        tone = value
        if presetChanged {
            clearRouteLevelCap()
            profileCache.saveLastHeadphone(value.preset)
            let resolved = resolvedEQ(for: value.preset)
            activeEQTier = resolved.tier
            if broadcast.enabled || broadcast.running {
                tuningSource = .streamActive
            } else if inLibrary && deck.record != nil {
                tuningSource = TuningSource(tier: resolved.tier)
            } else {
                tuningSource = headphoneDefaults[value.preset]?.valid == true ? .headphoneDefault : .factoryBaseline
            }
            headphoneGain = headphoneDefaults[value.preset]?.gain ?? 0
            deck.gainProfile = value.preset
            deck.gain = resolved.effectiveGain
            if deck.record != nil {
                eqScope = resolved.hasSongOverride ? .songOverride : .headphoneDefault
            } else {
                eqScope = .headphoneDefault
            }
        } else {
            clearRouteLevelCap(preserveOutputBaseline: tuningSource == .outputRoute)
            if broadcast.enabled || broadcast.running {
                tuningSource = .streamActive
            }
        }
        if !manual { bypass = false }
        origin = source
        lastTuningAction = .edit
        sync()
        manualGesture = gesture
    }

    private func applyHistory(_ state: EditState) {
        deck.gainProfile = state.tone.preset
        deck.gain = state.gain
        headphoneGain = state.headphoneGain
        tone = state.tone
        bypass = state.bypass
        origin = state.origin
        manualGesture = nil
        sync()
    }

    func undoPreview() {
        refreshRoute()
        guard let previous = history.popLast() else { return }
        future.append(snapshot)
        lastTuningAction = .undo
        applyHistory(previous)
    }

    func redoPreview() {
        refreshRoute()
        guard let next = future.popLast() else { return }
        history.append(snapshot)
        lastTuningAction = .redo
        applyHistory(next)
    }

    func compare(_ original: Bool) {
        bypass = original
        sync()
    }

    private func sync() {
        let resolved = resolvedEQ(for: tone.preset)
        activeEQTier = resolved.tier
        if broadcast.enabled || broadcast.running {
            tuningSource = .streamActive
        } else if inLibrary && deck.record != nil {
            tuningSource = TuningSource(tier: resolved.tier)
        } else if tuningSource == .songOverride || tuningSource == .streamActive {
            tuningSource = resolveSystemTuningSource()
        }
        recordAudibleLevel()
        if inLibrary && deck.record != nil {
            if eqScope == .songOverride {
                saved = tone(from: resolved.values, preset: tone.preset)
                if deck.gainProfile != tone.preset {
                    deck.gain = resolved.effectiveGain
                    deck.gainProfile = tone.preset
                }
            } else {
                if let hp = headphoneDefaults[tone.preset], hp.valid {
                    saved = tone(from: hp.values, preset: tone.preset)
                } else {
                    saved = Tone(preset: tone.preset)
                }
                deck.gain = effectiveLibraryGain
                deck.gainProfile = tone.preset
            }
            if !deck.conflict && !deck.saving && deck.state.loaded && deck.pendingProfile == nil { deck.notice = "" }
            if !deck.saving && !modified && deck.pendingProfile != nil { resolvePendingOutput(); return }
        }
        if inLibrary { deck.apply(tone, bypass: bypass, enabled: enhancementEnabled) }
        revision = UUID().uuidString
        if playing {
            hal.async { [stream, tone, bypass] in stream.apply(tone, bypass: bypass) }
        }
    }

    var calibrationRouteValid: Bool { route != nil && route == current() && !(playing && broadcast.muted) }

    func auditionSystem(_ preview: BlindPreview?) {
        hal.async { [stream] in (stream as? HardwareStream)?.audition(preview) }
    }

    func switchEQScope(_ next: EQScope) {
        guard eqScope != next else { return }
        // Capture modified state and effectiveGain BEFORE switching scope so unsaved edits
        // translate smoothly across the representable offset range (-24...0 dB) and clamp safely
        // to valid bounds when an edit sits above the track's normalization baseline.
        let wasModified = modified
        let priorEffective = effectiveLibraryGain
        eqScope = next
        if !wasModified {
            let resolved = resolvedEQ(for: tone.preset)
            if next == .headphoneDefault {
                if let hp = headphoneDefaults[tone.preset], hp.valid {
                    tone = tone(from: hp.values, preset: tone.preset)
                    headphoneGain = hp.gain
                } else {
                    tone = Tone(preset: tone.preset)
                    headphoneGain = 0
                }
            } else {
                tone = tone(from: resolved.values, preset: tone.preset)
                deck.gain = resolved.effectiveGain
                deck.gainProfile = tone.preset
            }
        } else if next == .songOverride {
            deck.gain = max(-24.0, min(0.0, priorEffective))
            deck.gainProfile = tone.preset
        } else {
            let trackBase = deck.record?.presets[tone.preset.rawValue]?.baseline.gain ?? 0
            let translated = deck.record != nil ? (priorEffective - trackBase) : priorEffective
            headphoneGain = max(-24.0, min(0.0, translated))
            routeBaselineGain = nil
        }
        sync()
    }

    func remember(_ expected: String) {
        guard revision == expected, !bypass, let route, route == current() else { refreshRoute(); return }
        if inLibrary && eqScope == .songOverride {
            saveTrack()
            return
        }
        saveHeadphoneDefault(on: route)
    }

    @discardableResult
    func saveHeadphoneDefault(on route: AudioRoute? = nil) -> Task<Void, Never>? {
        let preset = tone.preset
        let currentValues = tone.values(gain: headphoneGain)
        let existing = headphoneDefaults[preset]
        let gen = libraryAccountGeneration
        let localProfile = HeadphoneDefaultProfile(
            headphone: preset,
            values: currentValues,
            revision: (existing?.revision ?? 0) + 1,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
        replacedProfile = saved == tone ? nil : saved
        memoryBeforeSave = replacedProfile == nil ? nil : memory
        headphoneDefaultsBeforeSave = replacedProfile == nil ? nil : headphoneDefaults
        pendingHeadphoneDefaults.removeValue(forKey: preset)
        headphoneDefaults[preset] = localProfile
        profileCache.markUnsynced(preset)
        profileCache.saveDefaults(headphoneDefaults)
        profileCache.saveLastHeadphone(preset)
        if let activeRoute = route ?? self.route {
            memory.save(tone, on: activeRoute.key)
        }
        clearRouteLevelCap()
        clearHistory()
        previewEnded = false
        saved = tone
        activeEQTier = resolvedEQ(for: preset).tier
        tuningSource = (broadcast.enabled || broadcast.running) ? .streamActive : .headphoneDefault
        origin = "Saved default for \(preset.name)"
        lastTuningAction = .save
        revision = UUID().uuidString
        recordAudibleLevel()
        sync()

        guard let api = deck.headphoneClient else {
            if inLibrary { deck.notice = "Saved default for \(preset.name)" }
            return nil
        }
        if inLibrary {
            deck.saving = true
            deck.notice = "Saving default…"
        }
        return Task { @MainActor [weak self] in
            defer { self?.deck.saving = false }
            guard let self else { return }
            do {
                let updated = try await api.put(preset, values: currentValues, expectedRevision: existing?.revision)
                guard self.libraryAccountGeneration == gen else { return }
                self.pendingHeadphoneDefaults.removeValue(forKey: preset)
                self.headphoneDefaults[preset] = updated
                self.profileCache.clearUnsynced(preset)
                self.profileCache.saveDefaults(self.headphoneDefaults)
                self.activeEQTier = self.resolvedEQ(for: self.tone.preset).tier
                if self.inLibrary { self.deck.notice = "Saved default for \(preset.name)" }
            } catch HeadphoneProfileClient.Failure.conflict(let current) {
                guard self.libraryAccountGeneration == gen else { return }
                self.pendingHeadphoneDefaults.removeValue(forKey: preset)
                if let current {
                    self.headphoneDefaults[preset] = current
                    if self.tone.preset == preset {
                        self.saved = self.tone(from: current.values, preset: preset)
                    }
                } else {
                    self.headphoneDefaults.removeValue(forKey: preset)
                    if self.tone.preset == preset {
                        self.saved = Tone(preset: preset)
                    }
                }
                self.profileCache.clearUnsynced(preset)
                self.profileCache.saveDefaults(self.headphoneDefaults)
                self.activeEQTier = self.resolvedEQ(for: self.tone.preset).tier
                self.deck.conflict = true
                if self.inLibrary { self.deck.notice = "Updated on another device — tap Save again to overwrite" }
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard self.libraryAccountGeneration == gen else { return }
                self.profileCache.clearUnsynced(preset)
                if self.inLibrary { self.deck.notice = "Saved default for \(preset.name)" }
            } catch {
                guard self.libraryAccountGeneration == gen else { return }
                if self.inLibrary { self.deck.notice = "Saved locally — sync failed" }
            }
        }
    }

    @discardableResult
    func clearSongOverride() -> Task<Void, Never>? {
        guard let song = deck.selected?.song, !deck.saving else { return nil }
        let preset = tone.preset
        let rev = deck.record?.presets[preset.rawValue]?.revision ?? 0
        let gen = libraryAccountGeneration
        if rev > 0 {
            profileCache.markSongOverrideCleared(songID: song.id, headphone: preset, revision: rev)
        }
        checkpoint(snapshot)
        installRecord(scope: .headphoneDefault)
        lastTuningAction = .restore
        deck.notice = "Using \(preset.name) default"
        guard let api = deck.headphoneClient else { return nil }
        let identity = deck.identity
        return Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await api.clearSongOverride(
                    songID: song.id,
                    headphone: preset,
                    expectedRevision: rev
                )
                guard self.libraryAccountGeneration == gen,
                      self.deck.identity == identity else { return }
                self.profileCache.unmarkSongOverrideCleared(songID: song.id, headphone: preset)
                self.deck.record = updated
                if let index = self.deck.index, self.deck.catalog[index].song?.id == updated.id {
                    self.deck.catalog[index].song?.overrides = updated.activeOverrideKeys
                }
                self.installRecord(scope: .headphoneDefault)
                self.deck.notice = "Using \(preset.name) default"
            } catch HeadphoneProfileClient.Failure.songOverrideConflict(let current) {
                guard self.libraryAccountGeneration == gen,
                      self.deck.identity == identity else { return }
                self.profileCache.unmarkSongOverrideCleared(songID: song.id, headphone: preset)
                let priorEffective = self.effectiveLibraryGain
                let priorBoost = self.tone.boost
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
                guard self.libraryAccountGeneration == gen,
                      self.deck.identity == identity else { return }
                guard let refreshed else {
                    self.deck.notice = "Updated on another device — reload failed, retry before clearing"
                    return
                }
                self.deck.record = refreshed
                if let index = self.deck.index, self.deck.catalog[index].song?.id == refreshed.id {
                    self.deck.catalog[index].song?.overrides = refreshed.activeOverrideKeys
                }
                let resolved = self.resolvedEQ(for: preset)
                let louderWhilePlaying = self.active && (
                    resolved.effectiveGain > priorEffective + 0.001 ||
                    resolved.values.boost > priorBoost + 0.001
                )
                if louderWhilePlaying {
                    self.activeEQTier = resolved.tier
                    self.deck.notice = "Updated on another device (louder) — pause or click Restore to apply"
                } else {
                    self.installRecord(scope: resolved.hasSongOverride ? .songOverride : .headphoneDefault)
                    self.deck.notice = "Updated on another device — reloaded newer track tuning"
                }
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard self.libraryAccountGeneration == gen else { return }
                self.deck.notice = "Reset locally — server does not support synced override reset"
            } catch {
                guard self.libraryAccountGeneration == gen else { return }
                self.deck.notice = "Cleared locally — server unreachable"
            }
        }
    }

    @discardableResult
    func resetHeadphoneDefault() -> Task<Void, Never>? {
        let preset = tone.preset
        let gen = libraryAccountGeneration
        checkpoint(snapshot)
        pendingHeadphoneDefaults.removeValue(forKey: preset)
        headphoneDefaults.removeValue(forKey: preset)
        profileCache.markPendingDelete(preset)
        profileCache.saveDefaults(headphoneDefaults)
        if let activeRoute = route {
            memory.clear(preset, on: activeRoute.key)
        }
        clearRouteLevelCap()
        headphoneGain = 0
        let factory = Tone(preset: preset)
        tone = factory
        saved = factory
        tuningSource = (broadcast.enabled || broadcast.running) ? .streamActive : .factoryBaseline
        lastTuningAction = .restore
        origin = "Factory \(preset.name)"
        if inLibrary { installRecord() } else { sync() }
        guard let api = deck.headphoneClient else { return nil }
        return Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await api.delete(preset)
                guard self.libraryAccountGeneration == gen else { return }
                self.profileCache.unmarkPendingDelete(preset)
                if self.inLibrary { self.deck.notice = "Reset \(preset.name) to factory" }
            } catch HeadphoneProfileClient.Failure.unsupported {
                guard self.libraryAccountGeneration == gen else { return }
                self.profileCache.unmarkPendingDelete(preset)
                if self.inLibrary { self.deck.notice = "Reset \(preset.name) to factory" }
            } catch {
                guard self.libraryAccountGeneration == gen else { return }
                if self.inLibrary { self.deck.notice = "Reset locally — server unreachable" }
            }
        }
    }

    func scheduleHeadphoneProfileRefresh() {
        headphoneRefreshTask?.cancel()
        headphoneRefreshTask = Task { @MainActor [weak self] in
            await self?.refreshHeadphoneProfiles()
        }
    }

    func applyPendingHeadphoneDefaultsIfIdle() {
        guard !pendingHeadphoneDefaults.isEmpty, !active else { return }
        let wasModified = modified
        let currentGen = libraryAccountGeneration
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
        if !wasModified {
            if inLibrary && deck.record != nil {
                installRecord(scope: eqScope)
            } else if tuningSource != .outputRoute && tuningSource != .streamActive {
                applyHeadphoneDefaultOrFactory(for: tone.preset)
                sync()
            }
        }
    }

    @MainActor
    func refreshHeadphoneProfiles() async {
        guard let api = deck.headphoneClient else { return }
        let gen = libraryAccountGeneration
        do {
            let fetched = try await api.list()
            guard !Task.isCancelled, gen == libraryAccountGeneration else { return }
            // Check modified BEFORE mutating headphoneDefaults so clean local state is never
            // mistaken for a local edit when remote baselines arrive.
            let wasModified = modified
            let priorEffective = inLibrary ? effectiveLibraryGain : headphoneGain
            let priorBoost = tone.boost
            let priorTier = activeEQTier
            let merged = profileCache.mergeFetched(fetched, existing: headphoneDefaults)
            profileCache.saveDefaults(merged)

            if active && !wasModified && priorTier != .songOverride && tuningSource != .outputRoute && tuningSource != .streamActive {
                let candidateGain: Double
                let candidateBoost: Double
                if inLibrary && deck.record != nil {
                    let trackBase = deck.record?.presets[tone.preset.rawValue]?.baseline.gain ?? 0
                    let hpGain = merged[tone.preset]?.valid == true ? (merged[tone.preset]?.gain ?? 0) : 0
                    candidateGain = TwoTierEQ.effectiveGain(trackBaselineGain: trackBase, headphoneGain: hpGain)
                    candidateBoost = merged[tone.preset]?.valid == true ? (merged[tone.preset]?.boost ?? 0) : 0
                } else {
                    candidateGain = merged[tone.preset]?.valid == true ? (merged[tone.preset]?.gain ?? 0) : 0
                    candidateBoost = merged[tone.preset]?.valid == true ? (merged[tone.preset]?.boost ?? 0) : 0
                }
                if candidateGain > priorEffective + 0.001 || candidateBoost > priorBoost + 0.001 {
                    var deferred = merged
                    if let current = headphoneDefaults[tone.preset] {
                        deferred[tone.preset] = current
                    } else {
                        deferred.removeValue(forKey: tone.preset)
                    }
                    pendingHeadphoneDefaults[tone.preset] = DeferredHeadphoneDefault(
                        profile: merged[tone.preset],
                        accountGeneration: gen
                    )
                    headphoneDefaults = deferred
                    return
                }
            }

            pendingHeadphoneDefaults.removeValue(forKey: tone.preset)
            headphoneDefaults = merged
            if !wasModified {
                if inLibrary && deck.record != nil {
                    installRecord(scope: eqScope)
                } else if tuningSource != .outputRoute && tuningSource != .streamActive {
                    if merged[tone.preset]?.valid == true || activeEQTier == .headphoneDefault {
                        applyHeadphoneDefaultOrFactory(for: tone.preset)
                        sync()
                    }
                }
            }
        } catch {
            // Older server or offline: keep cached headphone defaults cleanly.
        }
    }

    // A separate user action, never exposed as a control command. Leave the
    // current draft intact so undoing a save cannot throw away the new tuning.
    func undoSave(_ expected: String) {
        guard revision == expected, !modified, let previous = replacedProfile,
              let prior = memoryBeforeSave, let route, route == current() else { refreshRoute(); return }
        memory = prior
        memory.persist()
        if let priorDefaults = headphoneDefaultsBeforeSave {
            pendingHeadphoneDefaults.removeValue(forKey: tone.preset)
            headphoneDefaults = priorDefaults
            profileCache.saveDefaults(headphoneDefaults)
        }
        memoryBeforeSave = nil
        headphoneDefaultsBeforeSave = nil
        saved = previous
        replacedProfile = nil
        clearHistory()
        revision = UUID().uuidString
    }

    func restore() {
        guard modified else { return }
        checkpoint(snapshot)
        lastTuningAction = .restore
        recallProfile()
    }

    private func recallProfile() {
        if inLibrary && eqScope == .songOverride {
            let resolved = resolvedEQ(for: tone.preset)
            tone = tone(from: resolved.values, preset: tone.preset)
            deck.gain = resolved.effectiveGain
            deck.gainProfile = tone.preset
        } else if !inLibrary {
            tone = saved ?? Tone()
            headphoneGain = headphoneDefaults[tone.preset]?.gain ?? 0
            deck.gainProfile = nil
        } else if let hp = headphoneDefaults[tone.preset], hp.valid {
            tone = tone(from: hp.values, preset: tone.preset)
            headphoneGain = hp.gain
            deck.gain = effectiveLibraryGain
            deck.gainProfile = tone.preset
        } else {
            tone = saved ?? Tone(preset: tone.preset)
            headphoneGain = 0
            deck.gainProfile = nil
        }
        previewEnded = false
        origin = saved == nil ? "Restored Flat" : "Recalled for this output"
        sync()
    }

    let broadcast = Broadcast()

    private func reconcileAfterBroadcastStop() {
        guard !inLibrary else { return }
        // Re-resolve the active Mac output (with the level guard) so an output switched while
        // streaming recovers its saved tuning without an automatic loudness jump.
        let priorLevel = (boost: tone.boost, gain: headphoneGain)
        if let route, let routeSaved = memory.saved(route.key), routeSaved != tone {
            resolveRouteTuning(for: route, previousLevel: priorLevel)
            sync()
        } else {
            tuningSource = resolveSystemTuningSource()
            if tuningSource == .outputRoute {
                routeBaselineGain = headphoneGain
            }
            revision = UUID().uuidString
        }
    }

    func broadcastChanged() {
        if !broadcast.enabled && !broadcast.running && tuningSource == .streamActive {
            reconcileAfterBroadcastStop()
        } else {
            revision = UUID().uuidString
        }
    }

    func setBroadcast(_ enabled: Bool, lan: Bool = false, initialMute: Bool? = nil) throws {
        if enabled {
            guard deck.source == .system else { throw ControlError("Pause Library before sharing audio.") }
            try broadcast.start(model: self, lan: lan, port: broadcastPort, initialMute: initialMute)
            tuningSource = .streamActive
            clearRouteLevelCap()
        } else {
            broadcast.stop()
            reconcileAfterBroadcastStop()
        }
        revision = UUID().uuidString
    }

    func handle(_ command: LocalCommand, local: Bool = true) throws -> LocalState {
        refreshRoute()
        guard local || ["status", "preview", "compare", "mute"].contains(command.op) else { throw ControlError("Local only.") }
        if command.op == "pairing" { return controlState(pairing: true) }
        guard route != nil, !sleeping else { throw ControlError("No active output.") }
        if command.op != "status" {
            guard revision == command.revision else { throw ControlError("Settings or output changed. Read status first.") }
            switch command.op {
            case "stream":
                guard let enabled = command.enabled else { throw ControlError("Specify enabled.") }
                if let url = command.tunnelUrl, !Broadcast.validTunnel(url) {
                    throw ControlError("Use an HTTPS tunnel URL without credentials, query or fragment.")
                }
                if enabled && command.mute == true && !playing {
                    throw ControlError("Enable system capture before muting.")
                }
                if enabled && broadcast.enabled {
                    guard broadcast.running else { throw ControlError("Stream starting.") }
                    guard !broadcast.lan else { throw ControlError("Stop LAN sharing first.") }
                } else {
                    try setBroadcast(enabled, initialMute: command.mute)
                }
                if let url = command.tunnelUrl { broadcast.tunnelUrl = url }
                if enabled, broadcast.running, let mute = command.mute { broadcast.mute(mute) }
                broadcastChanged()
            case "enhance":
                guard let enabled = command.enabled else { throw ControlError("Specify enabled.") }
                if enabled != enhancementEnabled { togglePower() }
                else if enabled && !inLibrary && !desired { requestSystem() }
                else if !enabled && !inLibrary && failure != nil { retrySystem() }
                revision = UUID().uuidString
            case "playback":
                try controlPlayback(command)
                revision = UUID().uuidString
            case "library_import":
                guard let paths = command.paths, (1...128).contains(paths.count),
                      paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }),
                      !deck.importing, localImportAvailable else {
                    throw ControlError("Check local Library connection, import progress and file paths.")
                }
                let files = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
                guard files.allSatisfy({ LibraryImport.extensions.contains($0.pathExtension.lowercased()) }) else {
                    throw ControlError("Unsupported audio extension.")
                }
                importTracks(files, filesOnly: true)
                guard deck.importing else { throw ControlError("Importer unavailable.") }
                revision = UUID().uuidString
            case "mute":
                guard let mute = command.original, broadcast.running, playing else { throw ControlError("Stream offline.") }
                broadcast.mute(mute)
                revision = UUID().uuidString
            case "preview":
                guard let patch = command.patch else { throw ControlError("Supply a patch.") }
                let candidate = try patch.applying(to: patch.preset.map(profile) ?? tone)
                guard !inLibrary || deck.selected == nil || deck.record != nil else { throw ControlError("Wait for track settings.") }
                guard candidate.preset == tone.preset || !unsavedTrack else { throw ControlError("Unsaved track edits.") }
                edit(candidate, source: "Agent preview")
            case "compare":
                guard let value = command.original else { throw ControlError("Specify original.") }
                compare(value)
            case "restore":
                // Preserve the draft before a sequence of agent trials.
                if origin != "Agent preview" || history.isEmpty {
                    if modified || bypass { checkpoint(snapshot) }
                }
                future.removeAll()
                bypass = false
                recallProfile()
                if let last = undoState, last.tone == tone && last.bypass == bypass && last.gain == deck.gain && last.headphoneGain == headphoneGain {
                    history.removeLast()
                }
            default: throw ControlError("Unknown operation.")
            }
        }
        return controlState(pairing: command.op == "stream", local: local)
    }

    private func controlState(pairing: Bool, local: Bool = true) -> LocalState {
        var state = LocalState(revision: revision, output: route?.title ?? "Unavailable", active: active,
                          bypass: bypass, sampleRate: effectiveRate, current: tone, saved: saved,
                          source: deck.source.rawValue,
                          settingsSource: local ? nil : tuningSourceLabel,
                          routeLevelCapped: local ? nil : (routeLevelCapped ? true : nil),
                          starting: broadcast.enabled && !broadcast.running, streaming: broadcast.running,
                          muted: playing && broadcast.muted, lan: broadcast.lan)
        guard local else { return state }
        state.enhanced = enhancementEnabled
        state.capturePending = starting || stopping || (desired && !playing)
        state.captureFailed = failure != nil
        state.playbackFailed = playbackFailed
        state.playbackPending = inLibrary && (deck.resume || deck.draining)
        state.importOutcome = importOutcome
        state.streamFailed = broadcast.error != nil
        state.shuffle = deck.plan.shuffle
        state.repeat = deck.plan.mode
        state.queueCount = deck.plan.upcoming.count
        state.trackId = deck.selected?.song?.id
        state.importing = deck.importing
        state.importStatus = deck.importStatus.isEmpty ? lastImportStatus : deck.importStatus
        if pairing {
            state.port = broadcast.boundPort ?? Broadcast.port
            state.libraryUrl = LibraryLogin.loopback
            state.tunnelUrl = broadcast.normalizedTunnel
            if broadcast.running {
                state.token = broadcast.token
                state.pairingLink = broadcast.pairingLink
            }
        }
        return state
    }

    private func controlPlayback(_ command: LocalCommand) throws {
        var plan = deck.plan
        if let shuffle = command.shuffle { plan.setShuffle(shuffle, current: deck.index) }
        if let mode = command.repeat { plan.mode = mode }
        guard let action = command.action else {
            guard command.trackId == nil, command.shuffle != nil || command.repeat != nil else {
                throw ControlError("Specify a playback action or mode.")
            }
            updatePlan(plan)
            return
        }
        guard ["play", "pause", "next", "prev"].contains(action),
              command.trackId == nil || action == "play" else { throw ControlError("Invalid playback action.") }
        if action == "pause" {
            if inLibrary {
                guard deck.pendingProfile == nil, !deck.saving else { throw ControlError("Resolve Library edits first.") }
                returnToSystem()
                plan.retry = deck.plan.retry
            }
            updatePlan(plan)
            return
        }
        guard !broadcast.enabled, !deck.saving, !deck.draining, !stopping,
              deck.pendingProfile == nil, !inLibrary || failure == nil else {
            throw ControlError("Check Stream, output or pending Library edits.")
        }
        if action != "play" {
            guard move(action == "prev" ? -1 : 1, plan: plan) else {
                throw ControlError("No available track or unsaved edits.")
            }
            return
        }
        if command.trackId == nil, deck.index == nil, let retry = plan.retry {
            guard canLeaveTrack() else { throw ControlError("Unsaved track edits.") }
            chooseTrack(retry.index, play: true, order: plan, position: retry.position)
            return
        }
        let index = command.trackId.map { id in deck.queue.firstIndex { $0.song?.id == id } ?? -1 }
            ?? deck.index ?? plan.upcoming.first ?? 0
        guard deck.queue.indices.contains(index) else { throw ControlError("No track at this position.") }
        if index == deck.index && inLibrary && !deck.state.loaded && deck.resume {
            updatePlan(plan)
            return
        }
        if index == deck.index && (deck.state.loaded || !inLibrary) {
            updatePlan(plan)
            if !inLibrary || !deck.state.isPlaying { toggleTrack() }
        } else {
            guard canLeaveTrack() else { throw ControlError("Unsaved track edits.") }
            if command.trackId == nil && deck.index == nil { _ = plan.advance(from: nil) }
            else { plan.start(Array(deck.queue.indices), at: index, shuffled: plan.shuffle) }
            chooseTrack(index, play: true, order: plan)
        }
    }
}

final class LevelMeter: ObservableObject {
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

extension AudioModel {
    private func canLeaveTrack() -> Bool {
        if parkedDraft {
            deck.notice = "Resume this track to save or restore your changes"
            return false
        }
        guard unsavedTrack else { return true }
        deck.notice = "Save or Restore before leaving this track"
        return false
    }

    // Catalog preload is independent of audio operations. Never close the current
    // file, switch inputs or replace a queue while a track is selected.
    func restoreLibrary() {
        guard automaticLibrary else { return }
        guard !libraryPaused, deck.client == nil, !deck.connecting, libraryRestore == nil else { return }
        let login = libraryLogin
        libraryRestore = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.libraryRestore = nil } }
            let credentials = await Task.detached { login.automatic() }.value
            guard !Task.isCancelled else { return }
            guard let pair = credentials.pair else {
                self?.deck.notice = credentials.inaccessible ? "Keychain unavailable. Connect again." : "No saved login or usable local token. Open settings to connect."
                return
            }
            for delay in [0, 1, 3, 10, 30] {
                do {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    try Task.checkCancellation()
                    var activePair = pair
                    var api = try LibraryClient(address: pair.0, token: pair.1)
                    do { try await api.verifyLocalServer() }
                    catch LibraryClient.Failure.unauthorized {
                        guard pair.0 == login.localOrigin, let saved = login.load(),
                              saved.0 == pair.0, saved.1 != pair.1 else { throw LibraryClient.Failure.unauthorized }
                        activePair = saved
                        api = try LibraryClient(address: saved.0, token: saved.1)
                        try await api.verifyLocalServer()
                    }
                    try Task.checkCancellation()
                    let songs = try await api.list()
                    guard let self, !Task.isCancelled, deck.client == nil else { return }
                    let playlistAPI = try? MacPlaylistClient(address: activePair.0, token: activePair.1)
                    installCatalog(songs, api, playlistAPI: playlistAPI)
                    libraryWarning = credentials.inaccessible ? "Keychain unavailable. Connected to the local library." : ""
                    deck.notice = libraryWarning
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.deck.notice = LibraryClient.message(error)
                    if !LibraryClient.retryable(error) { return }
                }
            }
        }
    }

    private func installCatalog(_ songs: [OwnedSong], _ api: LibraryClient, playlistAPI: MacPlaylistClient? = nil) {
        libraryAccountGeneration = UUID()
        pendingHeadphoneDefaults.removeAll()
        revision = UUID().uuidString
        deck.catalog = songs.map { QueueEntry(title: $0.title, artist: $0.artist, song: $0) }
        deck.client = api
        deck.headphoneClient = HeadphoneProfileClient.resolve(from: api)
        if let playlistAPI {
            deck.playlistClient = playlistAPI
            deck.playlistsUnsupported = false
            deck.playlistNotice = ""
        }
        deck.restorePosition()
        if deck.playlistClient != nil {
            schedulePlaylistRefresh()
        }
        if deck.headphoneClient != nil {
            scheduleHeadphoneProfileRefresh()
        }
        flushWidgetDeferredCommands()
    }

    func pauseLibraryRestore() {
        libraryPaused = true
        libraryRestore?.cancel()
        libraryRestore = nil
    }

    func disconnectLibrary() {
        guard canLeaveTrack(), !deck.saving else { return }
        if inLibrary { returnToSystem() }
        guard !inLibrary else { return }
        libraryAccountGeneration = UUID()
        pendingHeadphoneDefaults.removeAll()
        pauseLibraryRestore()
        playlistRefreshTask?.cancel()
        playlistRefreshTask = nil
        headphoneRefreshTask?.cancel()
        headphoneRefreshTask = nil
        headphoneDefaults = [:]
        headphoneGain = 0
        profileCache.clearAccountData()
        deck.close()
        libraryWarning = ""
        deck.client = nil
        deck.playlistClient = nil
        deck.headphoneClient = nil
        deck.playlists = []
        deck.playlistDetails = [:]
        deck.playlistsLoading = false
        deck.playlistsUnsupported = false
        deck.playlistNotice = ""
        deck.playlistBusyID = nil
        parked = nil
        deck.catalog = []
        deck.plan.start([], at: nil, shuffled: deck.plan.shuffle)
        deck.plan.clear()
        clearHistory()
        sync()
    }

    var parkedDraft: Bool { parked?.dirty == true }

    // Return the output to System after the last file command, respecting Power.
    private func returnToSystem() {
        guard inLibrary, !shuttingDown, !sleeping, deck.pendingProfile == nil else { return }
        pauseTrack()
        if deck.saving { returnAfterSave = true; return }
        if let index = deck.index, !deck.state.loaded && !unsavedTrack {
            deck.plan.retry = (index, deck.pendingSeek ?? deck.state.position)
            deck.close()
        }
        else { deck.drainPause() }
        parked = deck.record.map { ParkedTrack(record: $0, edit: snapshot, route: route?.key, dirty: unsavedTrack) }
        deck.record = nil
        if let prior = deck.prior { restorePriorSystemState(prior) }
        else { tuningSource = resolveSystemTuningSource() }
        deck.prior = nil
        deck.source = .system
        meter.reset()
        clearHistory()
        applyPendingHeadphoneDefaultsIfIdle()
        sync()
        requestSystem()
    }

    func retrySystem() {
        guard !desired, !sleeping, !stopping else { return }
        if inLibrary || !enhancementEnabled {
            // A failed detach must succeed before a file can own the output.
            failure = nil
            stopStream()
            if inLibrary { returnToSystem() }
        } else { requestSystem() }
    }

    func activateLibrary() {
        guard !inLibrary else { return }
        failure = nil
        if broadcast.enabled { broadcast.stop() }
        desired = false
        stopStream()
        deck.prior = capturePriorSystemState()
        deck.source = .library
        if let parked {
            deck.record = parked.record
            if parked.route == route?.key || parked.dirty {
                if parked.route != route?.key { deck.pendingProfile = tone.preset }
                saved = parked.record.profile(parked.edit.tone.preset)
                applyHistory(parked.edit)
            } else {
                bypass = false
                installRecord()
            }
            self.parked = nil
        }
        clearHistory()
        replacedProfile = nil
        memoryBeforeSave = nil
        sync()
    }

    func connectLibrary(_ address: String, _ token: String, remember: Bool) {
        guard canLeaveTrack(), !deck.saving, !deck.draining else { return }
        let api: LibraryClient
        do { api = try LibraryClient(address: address, token: token) }
        catch { deck.notice = LibraryClient.message(error); return }
        let playlistAPI = try? MacPlaylistClient(address: address, token: token)
        disconnectLibrary()
        deck.connecting = true
        deck.operation = Task { @MainActor [self] in
            defer { if !Task.isCancelled { deck.connecting = false } }
            do {
                try await api.verifyLocalServer()
                let songs = try await api.list()
                try Task.checkCancellation()
                installCatalog(songs, api, playlistAPI: playlistAPI)
                if remember && !libraryLogin.store(address: address, token: token) { deck.notice = "Keychain unavailable" }
            } catch {
                if !Task.isCancelled { deck.notice = LibraryClient.message(error) }
            }
        }
    }

    func chooseTrack(_ index: Int, play: Bool, order: PlayOrder? = nil, position: Double = 0) {
        guard !deck.saving, !deck.draining, deck.queue.indices.contains(index) else { return }
        if play && parkedDraft && index == deck.index { toggleTrack(); return }
        guard canLeaveTrack() else { return }
        guard inLibrary || play else { return }
        returnAfterSave = false
        activateLibrary()
        playbackFailed = false
        let preserveHeadphoneDraft = inLibrary && eqScope == .headphoneDefault && modified
        let entry = deck.queue[index]
        let shouldPlay = play || deck.resume
        deck.close()
        if !preserveHeadphoneDraft { clearHistory() }
        meter.reset()
        deck.index = index
        if let order { deck.plan = order }
        else { deck.plan.start(Array(deck.catalog.indices), at: index, shuffled: deck.plan.shuffle) }
        deck.plan.retry = nil
        deck.pendingSeek = position > 0 ? position : nil
        deck.resume = shouldPlay && !sleeping && failure == nil
        revision = UUID().uuidString
        let identity = deck.identity
        deck.notice = "Loading…"
        deck.operation = Task { @MainActor [self] in
            do {
                if let song = entry.song, var api = deck.client {
                    if let renewed = try await api.rotatedLocalClient(login: libraryLogin) {
                        try Task.checkCancellation()
                        api = renewed
                        deck.client = renewed
                        deck.headphoneClient = HeadphoneProfileClient.resolve(from: renewed)
                        if let pair = libraryLogin.local() {
                            deck.playlistClient = try? MacPlaylistClient(address: pair.0, token: pair.1)
                        }
                    }
                    let detail = try await api.record(song)
                    try Task.checkCancellation()
                    deck.record = detail
                    if preserveHeadphoneDraft {
                        deck.gainProfile = tone.preset
                        deck.gain = effectiveLibraryGain
                        sync()
                    } else {
                        installRecord()
                    }
                }
                while deck.draining || stopping { try await Task.sleep(for: .milliseconds(20)) }
                try Task.checkCancellation()
                let worker = FileTransport()
                worker.notify = { [weak self] event in
                    guard let self, self.deck.identity == identity else { return }
                    self.receiveTrack(event)
                }
                deck.worker = worker
                let (preset, gain) = deck.renderSettings(tone, bypass: bypass, enabled: enhancementEnabled)
                if let song = entry.song, let api = deck.client {
                    worker.send(.remote(api, song, preset, gain))
                    if let image = try? await api.cover(song), !Task.isCancelled { deck.art = NSImage(cgImage: image, size: .zero) }
                }
            } catch {
                if !Task.isCancelled {
                    playbackFailed = true
                    returnToSystem()
                    deck.notice = LibraryClient.message(error)
                }
            }
        }
    }

    func seekTrack(_ seconds: Double) {
        guard deck.state.loaded, deck.state.duration > 0, seconds.isFinite else { return }
        let clamped = max(0, min(seconds, deck.state.duration))
        deck.nextSeekID &+= 1
        deck.activeSeek = (id: deck.nextSeekID, target: clamped, deadline: Date().addingTimeInterval(3.0), trackID: deck.selected?.id)
        deck.state.position = clamped
        deck.rememberPosition()
        deck.worker?.send(.seek(clamped, id: deck.nextSeekID))
    }

    func receiveTrack(_ event: FileTransport.Event) {
        switch event {
        case .meter(let bands, let rms, let peak):
            guard inLibrary else { return }
            if deck.state.isPlaying {
                meter.update(bands: bands, rms: rms, peak: peak)
            } else {
                meter.reset()
            }
        case .state(let incoming):
            let wasPlaying = deck.state.isPlaying
            var state = incoming
            if let lock = deck.activeSeek {
                if lock.trackID != deck.selected?.id || Date() >= lock.deadline || incoming.seekID >= lock.id || incoming.finished {
                    deck.activeSeek = nil
                } else {
                    state.position = lock.target
                }
            }
            deck.state = state
            if wasPlaying && !state.isPlaying {
                applyPendingHeadphoneDefaultsIfIdle()
            }
            guard inLibrary else { return }
            if state.isPlaying && !sleeping && !returnAfterSave && deck.pendingProfile == nil {
                deck.media?.update(self)
            } else { deck.media?.release() }
            if state.loaded, let seek = deck.pendingSeek {
                deck.pendingSeek = nil
                if seek < state.duration { seekTrack(seek) }
            }
            if state.isPlaying && (!wasPlaying || deck.bookmark?.id != deck.selected?.song?.id ||
                abs((deck.bookmark?.seconds ?? 0) - state.position) >= 2) { deck.rememberPosition() }
            if state.isPlaying { playbackFailed = false }
            if !state.isPlaying {
                meter.reset()
            } else {
                meter.level = state.peak
            }
            if state.loaded && state.duration > 0, let idx = deck.index, deck.catalog.indices.contains(idx),
               deck.catalog[idx].duration != state.duration {
                deck.catalog[idx].duration = state.duration
            }
            if state.loaded && deck.notice == "Loading…" { deck.notice = "" }
            if state.isPlaying && deck.notice.hasPrefix("Cannot play") { deck.notice = "" }
            resumeTrackIfReady()
            if wasPlaying && state.finished && state.message == "Finished" {
                // move checks edits when leaving a track. A same-track repeat
                // only seeks the current worker and preserves its draft.
                if !move(1, plan: deck.plan, automatic: true) {
                    returnToSystem()
                }
            }
        case .error:
            playbackFailed = true
            returnToSystem()
            deck.notice = "Cannot play · check the source and output"
        case .output: pauseTrack()
        }
    }

    func editPlan(_ edit: (inout PlayOrder) -> Void) {
        var plan = deck.plan
        edit(&plan)
        updatePlan(plan)
    }

    private func updatePlan(_ plan: PlayOrder) {
        deck.plan = plan
        deck.rememberPosition()
        revision = UUID().uuidString
    }

    func playSelection(_ tracks: [Int], first: Int? = nil, shuffled: Bool, source: PlayOrder.Source = .library) {
        guard let index = first ?? (shuffled ? tracks.randomElement() : tracks.first) else { return }
        var plan = deck.plan
        plan.start(tracks, at: index, shuffled: shuffled, source: source)
        chooseTrack(index, play: true, order: plan)
    }

    func skipTrack(_ direction: Int, offset: Int = 0) {
        _ = move(direction, plan: deck.plan, offset: offset)
    }

    private func move(_ direction: Int, plan original: PlayOrder,
                      offset: Int = 0, automatic: Bool = false) -> Bool {
        guard !deck.saving, !deck.draining, !sleeping, !shuttingDown, !stopping,
              deck.pendingProfile == nil, !inLibrary || failure == nil else { return false }
        var plan = original
        let target: Int
        if direction < 0 {
            guard let index = deck.index else { return false }
            target = plan.previous(from: index, seconds: deck.state.position)
        } else {
            guard let next = plan.advance(from: deck.index, offset: offset, automatic: automatic) else { return false }
            target = next
        }
        guard deck.catalog.indices.contains(target) else { return false }
        if target == deck.index, deck.state.loaded {
            deck.plan = plan
            seekTrack(0)
            if !inLibrary || !deck.state.isPlaying { toggleTrack() }
            revision = UUID().uuidString
        } else {
            guard canLeaveTrack() else { return false }
            chooseTrack(target, play: true, order: plan)
        }
        return true
    }

    func pauseTrack() {
        deck.media?.release()
        deck.rememberPosition()
        deck.resume = false
        deck.worker?.send(.pause("Paused"))
    }

    private func resumeTrackIfReady() {
        guard inLibrary, deck.resume, deck.state.loaded, !deck.draining, !stopping,
              !sleeping, !shuttingDown, failure == nil, deck.pendingProfile == nil else { return }
        deck.resume = false
        deck.worker?.send(.setPlaying(true))
    }

    func toggleTrack() {
        guard deck.pendingProfile == nil, !sleeping, !stopping, !deck.draining, !inLibrary || failure == nil else { return }
        if !inLibrary {
            if !deck.state.loaded && !parkedDraft {
                if let index = deck.index {
                    chooseTrack(index, play: true, order: deck.plan, position: deck.state.position)
                } else if let retry = deck.plan.retry {
                    chooseTrack(retry.index, play: true, order: deck.plan, position: retry.position)
                } else {
                    skipTrack(1)
                }
                return
            }
            activateLibrary()
            if !deck.state.loaded {
                // A failed open can still have edits made while decoding was pending.
                deck.pendingProfile = tone.preset
                deck.notice = "File unavailable · Save or Restore before retrying"
                return
            }
            if deck.pendingProfile != nil {
                deck.notice = "Output changed · Save or Restore to resume"
                return
            }
            deck.resume = true
            resumeTrackIfReady()
        } else if deck.state.isPlaying {
            returnToSystem()
        } else if deck.state.loaded {
            returnAfterSave = false
            deck.worker?.send(.setPlaying(true))
        } else if deck.operation != nil {
            // Track is already loading; mark resume instead of cancelling and resetting the play order.
            deck.resume = true
        } else {
            chooseTrack(deck.index ?? 0, play: true, order: deck.plan)
        }
    }

    private func resolvePendingOutput() {
        guard let profile = deck.pendingProfile, let next = deck.record?.profile(profile) else { return }
        if deck.saving { returnAfterSave = true }
        deck.pendingProfile = nil
        clearHistory()
        tone = next
        saved = next
        bypass = false
        deck.gainProfile = nil
        deck.gain = deck.record?.presets[profile.rawValue]?.values.gain ?? 0
        deck.notice = "Press Play to resume"
        if !deck.saving { returnToSystem() }
    }

    private func installRecord(scope: EQScope = .songOverride) {
        let preset = tone.preset
        let resolved = resolvedEQ(for: preset)
        let applied = tone(from: resolved.values, preset: preset)
        clearRouteLevelCap()
        clearHistory()
        activeEQTier = resolved.tier
        tuningSource = TuningSource(tier: resolved.tier)
        eqScope = scope
        headphoneGain = headphoneDefaults[preset]?.gain ?? 0
        deck.gainProfile = preset
        deck.gain = resolved.effectiveGain
        tone = applied
        saved = applied
        origin = resolved.tier.label(for: preset)
        lastTuningAction = .none
        sync()
    }

    @discardableResult func saveTrack() -> Task<Void, Never>? {
        guard let api = deck.client, let song = deck.selected?.song, !deck.saving,
              let setting = deck.record?.presets[tone.preset.rawValue] else { return nil }
        let saveGain = eqScope == .songOverride ? deck.gain : effectiveLibraryGain
        let edit = (tone.preset, setting.revision, tone.values(gain: saveGain))
        deck.saving = true
        deck.notice = "Saving…"
        let identity = deck.identity
        return Task { @MainActor in
            defer {
                deck.saving = false
                if returnAfterSave {
                    returnAfterSave = false
                    returnToSystem()
                }
            }
            do {
                let updated = try await api.record(song, saving: edit)
                guard deck.identity == identity else { return }
                profileCache.unmarkSongOverrideCleared(songID: song.id, headphone: tone.preset)
                deck.record = updated
                eqScope = .songOverride
                if let current = updated.profile(tone.preset) { saved = current }
                deck.gain = updated.presets[tone.preset.rawValue]?.values.gain ?? saveGain
                deck.gainProfile = tone.preset
                activeEQTier = .songOverride
                lastTuningAction = .save
                revision = UUID().uuidString
                if let index = deck.index {
                    deck.catalog[index].song?.overrides = updated.activeOverrideKeys
                }
                deck.notice = modified ? "Earlier changes saved" : "Saved for this song"
                if !modified {
                    resolvePendingOutput()
                    if inLibrary { deck.apply(tone, bypass: bypass, enabled: enhancementEnabled) }
                }
            } catch LibraryClient.Failure.conflict {
                deck.conflict = true
                deck.notice = "Changed elsewhere · Restore, then reload"
            } catch { deck.notice = LibraryClient.message(error) }
        }
    }
}

extension AudioModel {
    func refreshCatalog(_ songs: [OwnedSong], _ api: LibraryClient) -> Bool {
        let selected = deck.selected?.song?.id
        if let selected, !songs.contains(where: { $0.id == selected }) { return false }
        if deck.catalog.isEmpty {
            installCatalog(songs, api)
        } else {
            let lookup = Dictionary(songs.indices.map { (songs[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
            var mapping = [Int: Int]()
            for i in deck.catalog.indices {
                if let id = deck.catalog[i].song?.id { mapping[i] = lookup[id] }
            }
            deck.plan.remap(mapping, newCount: songs.count)
            deck.index = selected.flatMap { lookup[$0] }
            deck.catalog = songs.map { QueueEntry(title: $0.title, artist: $0.artist, song: $0) }
            deck.client = api
            revision = UUID().uuidString
        }
        return true
    }

    private var localImportAvailable: Bool {
        deck.client?.matchesImportOrigin(libraryLogin.localOrigin) == true
    }

    func importTracks(_ urls: [URL], filesOnly: Bool = false) {
        guard !deck.importing, let api = deck.client, localImportAvailable else { return }
        #if LIBRARY_TEST
        guard let (script, root) = isolatedImport else { return }
        #else
        let root: URL? = nil
        guard let script = Bundle.main.url(forResource: "library", withExtension: "py") else {
            deck.notice = "Library importer missing · reinstall AEQ"
            return
        }
        #endif
        let generation = UUID()
        importOutcome = .pending
        deck.importID = generation
        deck.importing = true
        deck.importStatus = "Finding tracks…"
        Task { @MainActor [self] in
            defer {
                if importOutcome == .pending { importOutcome = .unverified }
                lastImportStatus = deck.importStatus.isEmpty ? "Library changed during import" : deck.importStatus
                deck.importing = false
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(8))
                    if deck.importID == generation { deck.importStatus = "" }
                }
            }
            let (tracks, skipped, unreadable) = await Task.detached { LibraryImport.scan(urls, filesOnly: filesOnly) }.value
            let detail = (skipped > 0 ? " · \(skipped) skipped" : "") + (unreadable > 0 ? " · \(unreadable) unreadable" : "")
            guard !tracks.isEmpty else { importOutcome = .failed; deck.importStatus = "No tracks found" + detail; return }
            var failed = 0
            var imported = Set<String>()
            for (index, file) in tracks.enumerated() {
                deck.importStatus = "Importing \(index + 1) of \(tracks.count)…"
                let key = await Task.detached(priority: .utility) { LibraryImport.run(script, file, root: root) }.value
                if let key { imported.insert(key) } else { failed += 1 }
            }
            guard deck.client?.covers === api.covers else { deck.importStatus = ""; return }
            do {
                let current = try await api.rotatedLocalClient(login: libraryLogin) ?? api
                try await current.verifyLocalServer()
                let songs = try await current.list()
                guard deck.client?.covers === api.covers else { deck.importStatus = ""; return }
                guard refreshCatalog(songs, current), imported.isSubset(of: Set(songs.map(\.id))) else {
                    deck.importStatus = "Tracks missing · check server storage" + detail
                    return
                }
                if let pair = libraryLogin.local(), current.matchesImportOrigin(libraryLogin.localOrigin) {
                    deck.playlistClient = try? MacPlaylistClient(address: pair.0, token: pair.1)
                }
                schedulePlaylistRefresh()
                importOutcome = failed + skipped + unreadable == 0 ? .succeeded : .failed
                deck.importStatus = (failed == 0 ? "Processed \(tracks.count) · \(songs.count) in Library" :
                    "\(failed) failed · check files, Python and FFmpeg") + detail
            } catch { deck.importStatus = "\(failed) failed · reconnect to refresh Library" + detail }
        }
    }
}

enum LibraryImport {
    static let extensions = ["flac", "alac", "m4a", "wav", "mp3"]

    static func scan(_ urls: [URL], filesOnly: Bool = false) -> ([URL], Int, Int) {
        var skipped = 0
        var unreadable = 0
        var result = Set<URL>()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        func visit(_ url: URL, recursive: Bool) {
            guard url.isFileURL, let info = try? url.resourceValues(forKeys: keys) else { unreadable += 1; return }
            if info.isSymbolicLink == true { skipped += 1; return }
            if info.isDirectory == true {
                guard recursive else { return }
                guard !filesOnly else { skipped += 1; return }
                guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                        unreadable += 1
                        return true
                    }) else { unreadable += 1; return }
                for case let file as URL in files { visit(file, recursive: false) }
            } else if info.isRegularFile == true && extensions.contains(url.pathExtension.lowercased()) {
                result.insert(url.standardizedFileURL)
            } else if !["cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg"].contains(url.lastPathComponent.lowercased()) {
                skipped += 1
            }
        }
        for url in urls { visit(url, recursive: true) }
        return (result.sorted { $0.path < $1.path }, skipped, unreadable)
    }

    static func run(_ script: URL, _ file: URL, root: URL? = nil) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": NSHomeDirectory()]
        process.arguments = ["python3", "-I", script.path] + (root.map { ["--root", $0.path] } ?? []) + ["import", file.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let key = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, key.count == 64, key.allSatisfy(\.isHexDigit) else { return nil }
        return key
    }
}

// MARK: - Synced Playlists (/v1/playlists)

extension AudioModel {
    func setPlaylistNotice(_ text: String, autoClearSeconds: Double? = 6) {
        let token = UUID()
        playlistNoticeID = token
        deck.playlistNotice = text
        guard !text.isEmpty, let autoClearSeconds else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(autoClearSeconds))
            if self?.playlistNoticeID == token {
                self?.deck.playlistNotice = ""
            }
        }
    }

    func clearPlaylistNotice() {
        playlistNoticeID = UUID()
        deck.playlistNotice = ""
    }

    func schedulePlaylistRefresh() {
        playlistRefreshTask?.cancel()
        let token = UUID()
        playlistRefreshID = token
        playlistRefreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.playlistRefreshID == token {
                    self.playlistRefreshTask = nil
                    self.flushWidgetDeferredCommands()
                }
            }
            await self?.refreshPlaylists(silent: true)
        }
    }

    private func withPlaylistClient<T>(_ body: (MacPlaylistClient) async throws -> T) async throws -> T {
        guard let client = deck.playlistClient else { throw PlaylistClientError.unavailable }
        do {
            return try await body(client)
        } catch PlaylistClientError.unauthorized {
            guard client.originAddress == libraryLogin.localOrigin,
                  let pair = libraryLogin.local(),
                  let rotated = try? MacPlaylistClient(address: pair.0, token: pair.1) else {
                throw PlaylistClientError.unauthorized
            }
            deck.playlistClient = rotated
            return try await body(rotated)
        }
    }

    private func upsertPlaylist(_ updated: SyncedPlaylist) {
        if updated.tracks != nil {
            deck.playlistDetails[updated.id] = updated
            syncPlaylistDurations(updated)
        } else if let existing = deck.playlistDetails[updated.id], existing.revision != updated.revision {
            deck.playlistDetails.removeValue(forKey: updated.id)
        }
        var summary = updated
        summary.tracks = nil
        if let idx = deck.playlists.firstIndex(where: { $0.id == updated.id }) {
            deck.playlists[idx] = summary
        } else {
            deck.playlists.insert(summary, at: 0)
        }
        deck.playlists.sort { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            let cmp = lhs.name.localizedStandardCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private func syncPlaylistDurations(_ playlist: SyncedPlaylist) {
        guard let tracks = playlist.tracks else { return }
        let lookup = Dictionary(deck.catalog.indices.compactMap { i in
            deck.catalog[i].song.map { ($0.id, i) }
        }, uniquingKeysWith: { first, _ in first })
        for track in tracks {
            if let duration = track.duration, duration > 0, let idx = lookup[track.id], deck.catalog[idx].duration == nil {
                deck.catalog[idx].duration = duration
            }
        }
    }

    func resolvedPlaylist(_ id: String) -> SyncedPlaylist? {
        deck.playlistDetails[id] ?? deck.playlists.first(where: { $0.id == id })
    }

    func playlistEntries(for playlist: SyncedPlaylist) -> [(position: Int, catalogIndex: Int?, entry: QueueEntry)] {
        let lookup = Dictionary(deck.catalog.indices.compactMap { i in
            deck.catalog[i].song.map { ($0.id, i) }
        }, uniquingKeysWith: { first, _ in first })

        if let tracks = playlist.tracks {
            return tracks.enumerated().map { idx, track in
                let pos = track.position
                if let catIdx = lookup[track.id] {
                    var entry = deck.catalog[catIdx]
                    if entry.duration == nil, let d = track.duration, d > 0 { entry.duration = d }
                    return (pos >= 0 ? pos : idx, catIdx, entry)
                }
                let song = OwnedSong(
                    id: track.id,
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    ext: track.ext,
                    albumArtist: track.albumArtist,
                    discNumber: track.discNumber,
                    trackNumber: track.trackNumber
                )
                return (pos >= 0 ? pos : idx, nil, QueueEntry(title: track.title, artist: track.artist, song: song, duration: track.duration))
            }
        }

        return playlist.trackIds.enumerated().compactMap { pos, trackID in
            guard let catIdx = lookup[trackID] else { return nil }
            return (pos, catIdx, deck.catalog[catIdx])
        }
    }

    @MainActor
    func refreshPlaylists(silent: Bool = false) async {
        guard deck.playlistClient != nil else { return }
        if !silent { deck.playlistsLoading = true }
        defer { if !silent { deck.playlistsLoading = false } }
        do {
            let list = try await withPlaylistClient { try await $0.list() }
            guard !Task.isCancelled else { return }
            deck.playlistsUnsupported = false
            deck.playlists = list
            let validIDs = Set(list.map(\.id))
            let revisionByID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.revision) })
            for (id, cached) in deck.playlistDetails {
                if !validIDs.contains(id) || revisionByID[id] != cached.revision {
                    deck.playlistDetails.removeValue(forKey: id)
                }
            }
            if !silent && deck.playlistNotice == MacPlaylistClient.message(PlaylistClientError.notFound) {
                clearPlaylistNotice()
            }
            flushWidgetDeferredCommands()
        } catch PlaylistClientError.notFound {
            guard !Task.isCancelled else { return }
            deck.playlistsUnsupported = true
            deck.playlists = []
            deck.playlistDetails = [:]
            if !silent {
                setPlaylistNotice("Update AEQ Library Server to sync playlists.", autoClearSeconds: nil)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if !silent {
                setPlaylistNotice(MacPlaylistClient.message(error))
            }
        }
    }

    @MainActor
    @discardableResult
    func loadPlaylist(_ id: String, silent: Bool = false) async -> SyncedPlaylist? {
        guard deck.playlistClient != nil else { return nil }
        do {
            let full = try await withPlaylistClient { try await $0.get(id) }
            guard !Task.isCancelled else { return nil }
            deck.playlistsUnsupported = false
            upsertPlaylist(full)
            return full
        } catch PlaylistClientError.notFound {
            deck.playlists.removeAll { $0.id == id }
            deck.playlistDetails.removeValue(forKey: id)
            setPlaylistNotice("Playlist was removed elsewhere.")
            return nil
        } catch {
            if !silent {
                setPlaylistNotice(MacPlaylistClient.message(error))
            }
            return nil
        }
    }

    @MainActor
    @discardableResult
    func createPlaylist(name: String, trackIds: [String] = []) async -> SyncedPlaylist? {
        guard deck.playlistClient != nil else { return nil }
        deck.playlistBusyID = "new"
        defer { if deck.playlistBusyID == "new" { deck.playlistBusyID = nil } }
        do {
            let created = try await withPlaylistClient {
                try await $0.create(name: name, trackIds: trackIds.isEmpty ? nil : trackIds)
            }
            deck.playlistsUnsupported = false
            upsertPlaylist(created)
            if !trackIds.isEmpty {
                let count = trackIds.count
                setPlaylistNotice("Created \"\(created.name)\" with \(count) \(count == 1 ? "track" : "tracks").")
            } else {
                clearPlaylistNotice()
            }
            return created
        } catch PlaylistClientError.notFound {
            deck.playlistsUnsupported = true
            setPlaylistNotice("Update AEQ Library Server to sync playlists.", autoClearSeconds: nil)
            return nil
        } catch {
            setPlaylistNotice(MacPlaylistClient.message(error))
            return nil
        }
    }

    @MainActor
    private func mutatePlaylist(_ id: String, _ patch: PlaylistPatch, successNotice: String? = nil) async -> SyncedPlaylist? {
        guard deck.playlistClient != nil, deck.playlistBusyID != id else { return nil }
        deck.playlistBusyID = id
        defer { if deck.playlistBusyID == id { deck.playlistBusyID = nil } }
        do {
            let updated = try await withPlaylistClient { try await $0.patch(id, patch) }
            upsertPlaylist(updated)
            if let successNotice { setPlaylistNotice(successNotice) }
            return updated
        } catch PlaylistClientError.conflict(let current) {
            if let current {
                upsertPlaylist(current)
            } else {
                await refreshPlaylists(silent: true)
                _ = await loadPlaylist(id)
            }
            setPlaylistNotice("Playlist changed elsewhere — refreshed to latest.")
            return nil
        } catch PlaylistClientError.notFound {
            deck.playlists.removeAll { $0.id == id }
            deck.playlistDetails.removeValue(forKey: id)
            setPlaylistNotice("Playlist was removed elsewhere.")
            return nil
        } catch {
            setPlaylistNotice(MacPlaylistClient.message(error))
            return nil
        }
    }

    @MainActor
    @discardableResult
    func renamePlaylist(_ id: String, name: String) async -> SyncedPlaylist? {
        let existing = resolvedPlaylist(id)
        let oldName = existing?.name
        let updated = await mutatePlaylist(id, PlaylistPatch(expectedRevision: existing?.revision, name: name))
        if let updated, let oldName, oldName != updated.name {
            editPlan { $0.renamePlaylistSource(from: oldName, to: updated.name) }
        }
        return updated
    }

    @MainActor
    @discardableResult
    func addTracksToPlaylist(_ id: String, trackIds: [String]) async -> SyncedPlaylist? {
        guard !trackIds.isEmpty else { return nil }
        let existing = resolvedPlaylist(id)
        let title = existing?.name ?? "playlist"
        let count = trackIds.count
        let notice = "Added \(count) \(count == 1 ? "track" : "tracks") to \"\(title)\"."
        return await mutatePlaylist(
            id,
            PlaylistPatch(expectedRevision: existing?.revision, addTrackIds: trackIds),
            successNotice: notice
        )
    }

    @MainActor
    @discardableResult
    func reorderPlaylist(_ id: String, trackIds: [String]) async -> SyncedPlaylist? {
        let rev = resolvedPlaylist(id)?.revision
        return await mutatePlaylist(id, PlaylistPatch(expectedRevision: rev, trackIds: trackIds))
    }

    @MainActor
    @discardableResult
    func removePlaylistTrack(_ id: String, at position: Int) async -> SyncedPlaylist? {
        let rev = resolvedPlaylist(id)?.revision
        return await mutatePlaylist(id, PlaylistPatch(expectedRevision: rev, removePositions: [position]))
    }

    @MainActor
    @discardableResult
    func deletePlaylist(_ id: String) async -> Bool {
        guard deck.playlistClient != nil, deck.playlistBusyID != id else { return false }
        let rev = resolvedPlaylist(id)?.revision
        deck.playlistBusyID = id
        defer { if deck.playlistBusyID == id { deck.playlistBusyID = nil } }
        do {
            try await withPlaylistClient { try await $0.delete(id, expectedRevision: rev) }
            deck.playlists.removeAll { $0.id == id }
            deck.playlistDetails.removeValue(forKey: id)
            return true
        } catch PlaylistClientError.conflict(let current) {
            if let current {
                upsertPlaylist(current)
            } else {
                await refreshPlaylists(silent: true)
            }
            setPlaylistNotice("Playlist changed elsewhere — refreshed before deleting.")
            return false
        } catch PlaylistClientError.notFound {
            deck.playlists.removeAll { $0.id == id }
            deck.playlistDetails.removeValue(forKey: id)
            return true
        } catch {
            setPlaylistNotice(MacPlaylistClient.message(error))
            return false
        }
    }

    func playPlaylist(_ playlist: SyncedPlaylist, startingAt position: Int? = nil, shuffled: Bool = false) {
        let lookup = Dictionary(deck.catalog.indices.compactMap { i in
            deck.catalog[i].song.map { ($0.id, i) }
        }, uniquingKeysWith: { first, _ in first })

        var indices = [Int]()
        var mappedPosition: Int?
        let ids = playlist.tracks?.map(\.id) ?? playlist.trackIds
        for (rawPos, trackID) in ids.enumerated() {
            if let catIdx = lookup[trackID] {
                if let position, rawPos == position { mappedPosition = indices.count }
                indices.append(catIdx)
            }
        }
        guard !indices.isEmpty else {
            setPlaylistNotice("No playable tracks from this playlist in Library.")
            return
        }
        let targetPos: Int
        if let mappedPosition {
            targetPos = mappedPosition
        } else if shuffled {
            targetPos = Int.random(in: indices.indices)
        } else {
            targetPos = 0
        }
        let targetCatalogIndex = indices[targetPos]
        var plan = deck.plan
        plan.start(indices, at: targetCatalogIndex, atPosition: targetPos, shuffled: shuffled, source: .playlist(playlist.name))
        chooseTrack(targetCatalogIndex, play: true, order: plan)
    }
}
