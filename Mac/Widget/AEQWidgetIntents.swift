import AppIntents
import AppKit
import Foundation
import WidgetKit

enum WidgetCommandError: LocalizedError {
    case storeUnavailable
    case enqueueFailed(Error)
    case openAppFailed

    var errorDescription: String? {
        switch self {
        case .storeUnavailable: return "AEQ shared widget container is unavailable."
        case .enqueueFailed: return "Could not deliver command to AEQ."
        case .openAppFailed: return "Could not launch AEQ."
        }
    }
}

enum AEQWidgetCommandRunner {
    /// Dispatches an interactive widget command. When AEQ is running, commands execute in the
    /// background via Darwin notifications without activating AEQ; when AEQ is closed, opens
    /// `aeq://open` so AEQ launches and drains the queued command.
    static func dispatch(
        action: WidgetAction,
        targetId: String? = nil,
        desiredState: Bool? = nil,
        store: WidgetStore? = WidgetStore.shared
    ) async throws {
        guard let store else { throw WidgetCommandError.storeUnavailable }
        let priorUpdatedAt = store.readSnapshot()?.updatedAt ?? 0
        let command = WidgetCommand(action: action, targetId: targetId, desiredState: desiredState)
        do {
            try store.enqueueCommand(command)
        } catch {
            throw WidgetCommandError.enqueueFailed(error)
        }

        // Use sandbox-safe App Group flock check (NSRunningApplication returns [] inside App Sandbox).
        if !store.isHostAlive() {
            let opened = await MainActor.run {
                NSWorkspace.shared.open(AEQWidgetConstants.openAppURL)
            }
            if !opened { throw WidgetCommandError.openAppFailed }
            return
        }

        // Wait briefly for running AEQ.app to process the Darwin notification and publish updated state.json
        // so WidgetKit's automatic post-intent refresh paints the real updated state immediately.
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(35))
            if let current = store.readSnapshot(), current.updatedAt > priorUpdatedAt {
                break
            }
        }
        WidgetCenter.shared.reloadTimelines(ofKind: AEQWidgetConstants.kind)
    }
}

struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause AEQ"
    static var description = IntentDescription("Play or pause AEQ playback.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Playing")
    var desiredPlaying: Bool?

    init() {
        self.desiredPlaying = nil
    }

    init(desiredPlaying: Bool) {
        self.desiredPlaying = desiredPlaying
    }

    func perform() async throws -> some IntentResult {
        if let desiredPlaying {
            try await AEQWidgetCommandRunner.dispatch(action: .setPlay, desiredState: desiredPlaying)
        } else {
            try await AEQWidgetCommandRunner.dispatch(action: .togglePlay)
        }
        return .result()
    }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var description = IntentDescription("Skip to the previous track in AEQ.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        try await AEQWidgetCommandRunner.dispatch(action: .previousTrack)
        return .result()
    }
}

struct NextTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var description = IntentDescription("Skip to the next track in AEQ.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        try await AEQWidgetCommandRunner.dispatch(action: .nextTrack)
        return .result()
    }
}

struct ToggleEnhancementIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Toggle AEQ Enhancement"
    static var description = IntentDescription("Toggle or set AEQ audio enhancement On or Off.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Enabled")
    var desiredEnabled: Bool?

    init() {
        self.desiredEnabled = nil
    }

    init(desiredEnabled: Bool) {
        self.desiredEnabled = desiredEnabled
    }

    func perform() async throws -> some IntentResult {
        if let desiredEnabled {
            try await AEQWidgetCommandRunner.dispatch(action: .setEnhance, desiredState: desiredEnabled)
        } else {
            try await AEQWidgetCommandRunner.dispatch(action: .toggleEnhance)
        }
        return .result()
    }
}

struct CyclePresetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Cycle Headphone Preset"
    static var description = IntentDescription("Switch to the next AEQ headphone tuning preset.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        try await AEQWidgetCommandRunner.dispatch(action: .cyclePreset)
        return .result()
    }
}

struct PlayTrackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play AEQ Track"
    static var description = IntentDescription("Play a specific track from AEQ Library or Queue.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Track ID")
    var trackId: String

    init() {
        self.trackId = ""
    }

    init(trackId: String) {
        self.trackId = trackId
    }

    func perform() async throws -> some IntentResult {
        guard !trackId.isEmpty else { return .result() }
        try await AEQWidgetCommandRunner.dispatch(action: .playTrack, targetId: trackId)
        return .result()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play AEQ Playlist"
    static var description = IntentDescription("Play a synced AEQ playlist.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Playlist ID")
    var playlistId: String

    init() {
        self.playlistId = ""
    }

    init(playlistId: String) {
        self.playlistId = playlistId
    }

    func perform() async throws -> some IntentResult {
        guard !playlistId.isEmpty else { return .result() }
        try await AEQWidgetCommandRunner.dispatch(action: .playPlaylist, targetId: playlistId)
        return .result()
    }
}
