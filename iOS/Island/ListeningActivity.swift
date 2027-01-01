import ActivityKit
import AppIntents
import Foundation

/// Only the same display metadata used by Now Playing reaches the extension.
/// Never include a path, device identifier, server address or pairing data.
struct ListeningActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Source: String, Codable {
            case local = "Library"
            case system = "Mac audio"
            case library = "Mac Library"
        }
        enum Phase: String, Codable {
            case live = "Live"
            case playing = "Playing"
            case buffering = "Buffering"
            case reconnecting = "Reconnecting"
            case paused = "Paused"
        }

        let source: Source
        let phase: Phase
        let isPlaying: Bool
        let profile: Reference?
        let title: String
        let subtitle: String
        let duration: Double
        let started: Date?
        let position: Double
        let thumbnail: Data?

        init(source: Source, phase: Phase, profile: Reference?, title: String, subtitle: String,
             duration: Double = 0, position: Double = 0, thumbnail: Data? = nil, previous: Self? = nil, now: Date = Date()) {
            self.thumbnail = thumbnail
            self.source = source
            self.phase = phase
            self.isPlaying = phase == .playing || phase == .live
            self.profile = profile
            self.title = String(title.prefix(96).unicodeScalars.prefix(128))
            self.subtitle = String(subtitle.prefix(72).unicodeScalars.prefix(96))
            self.duration = duration
            if phase == .playing && duration > 0 {
                // ActivityKit can animate a time interval itself. Re-anchor only
                // for a seek, a pause/resume or a significant playback drift.
                if previous?.source == source, previous?.title == self.title,
                   let anchor = previous?.started, abs(now.timeIntervalSince(anchor) - position) < 1.25 {
                    started = anchor
                } else {
                    started = now.addingTimeInterval(-position)
                }
                self.position = 0
            } else {
                started = nil
                self.position = position
            }
        }

        var statusIcon: String {
            switch phase {
            case .live, .playing, .paused: return "waveform"
            case .buffering, .reconnecting: return "arrow.triangle.2.circlepath"
            }
        }
        var canSeek: Bool { source != .system && duration > 0 }
    }
}

/// iOS performs an AudioPlaybackIntent in the app process, including when
/// suspended. The extension has no player, shared container or credentials.
struct PlayerIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "AEQ playback"
    static let isDiscoverable = false
    @MainActor static var dispatch: ((String, Action) -> Void)?

    enum Action: String {
        case play, pause, back, forward
    }
    @Parameter(title: "Listening session") var session: String
    @Parameter(title: "Playback action") var action: String

    init() {}
    init(_ action: Action, session: String) {
        self.session = session
        self.action = action.rawValue
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let action = Action(rawValue: action) {
            Self.dispatch?(session, action)
        }
        return .result()
    }
}

/// The Island sends an expected profile and a direction. The app resolves the
/// saved tuning and uses the same revision-checked control path as its picker.
struct ProfileIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Change headphone preset"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let isDiscoverable = false
    @MainActor static var dispatch: ((String, Reference, Bool) async -> Void)?

    @Parameter(title: "Listening session") var session: String
    @Parameter(title: "Current preset") var expected: String
    @Parameter(title: "Previous preset") var backward: Bool

    init() {}
    init(_ profile: Reference, session: String, backward: Bool) {
        self.session = session
        self.expected = profile.rawValue
        self.backward = backward
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let current = Reference(rawValue: expected) {
            await Self.dispatch?(session, current, backward)
        }
        return .result()
    }
}
