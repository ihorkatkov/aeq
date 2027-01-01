import ActivityKit
import Combine
import MediaPlayer
import SwiftUI

/// The app owns playback and remote controls. The extension sees only this
/// small, non-identifying status model, and never opens a network connection.
@MainActor
final class ActivityController: ObservableObject {
    typealias Snapshot = ListeningActivity.ContentState
    private typealias Session = Activity<ListeningActivity>
    private var active: Session?
    private var last: Snapshot?
    private var artSource: CGImage?
    private var thumbnail: Data?

    // Keep ActivityKit state under its 4 KB budget, including escaped metadata.
    private func activityArt(_ cover: CGImage?) -> Data? {
        guard let cover else { artSource = nil; thumbnail = nil; return nil }
        if artSource === cover { return thumbnail }
        artSource = cover
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        let data = UIGraphicsImageRenderer(bounds: bounds, format: format).jpegData(withCompressionQuality: 0.55) { _ in
            UIImage(cgImage: cover).draw(in: bounds)
        }
        thumbnail = data.count <= 1280 ? data : nil
        return thumbnail
    }
    private var pauseTimeout: Task<Void, Never>?
    private var endedByUser = false
    private var didCleanUp = false
    @Published private(set) var unavailable = false

    func sync(_ snapshot: Snapshot?, foreground: Bool) {
        if !didCleanUp {
            didCleanUp = true
            for orphan in Session.activities {
                Task { await orphan.end(nil, dismissalPolicy: .immediate) }
            }
        }
        if snapshot?.phase != .paused {
            pauseTimeout?.cancel()
            pauseTimeout = nil
        }
        guard let snapshot else {
            if let session = active {
                Task { await session.end(nil, dismissalPolicy: .immediate) }
            }
            active = nil
            last = nil
            endedByUser = false
            unavailable = false
            return
        }

        let paused = snapshot.phase == .paused
        let content = ActivityContent(state: snapshot, staleDate: paused ? Date().addingTimeInterval(300) : nil)
        if paused && pauseTimeout == nil {
            pauseTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                if !Task.isCancelled { self?.sync(nil, foreground: false) }
            }
        }
        if let session = active {
            if session.activityState == .dismissed || session.activityState == .ended {
                endedByUser = true
                active = nil
                return
            }
            if last != snapshot {
                last = snapshot
                Task { await session.update(content) }
            }
        } else if foreground && !endedByUser {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                unavailable = true
                return
            }
            do {
                active = try Session.request(attributes: ListeningActivity(), content: content, pushType: nil)
                last = snapshot
                unavailable = false
            } catch {
                unavailable = true
            }
        }
    }

    /// The OS owns the transport buttons. Route each command to the playback
    /// source even while the app is in the background.
    private var subscriptions = Set<AnyCancellable>()
    private weak var receiver: Receiver?
    weak var librarySession: LibrarySession?
    private weak var owned: OwnedPlayer?
    func installCommands(_ stream: Receiver, _ library: OwnedPlayer) {
        guard receiver == nil else { return }
        receiver = stream
        stream.libraryPlayer = library
        library.willPlay = { [weak stream] in stream?.yieldToLibrary() }
        owned = library
        // Observe the playback objects independently of SwiftUI rendering so
        // changes such as a disconnected headset also end the activity offscreen.
        stream.objectWillChange.merge(with: library.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
        // An obsolete Island button must never affect a different listening session.
        PlayerIntent.dispatch = { [weak self] id, action in
            guard let self, self.active?.id == id, let receiver = self.receiver,
                  let last = self.last, (last.source == .local) == !receiver.ownsPlayback else { return }
            switch action {
            case .play: self.setPlaying(true)
            case .pause: self.setPlaying(false)
            case .back: self.seek(by: -15)
            case .forward: self.seek(by: 15)
            }
            self.refresh()
            #if DEBUG && targetEnvironment(simulator)
            // SpringBoard may expose a cached accessibility label even after
            // the visible time changes. Assert the app's actual received action.
            if CommandLine.arguments.contains("--qa-island"), let source = self.receiver {
                let proof = FileManager.default.temporaryDirectory.appendingPathComponent("aeq-qa-activity")
                let state = "\(action.rawValue) \(source.wanted) \(Int(source.position))"
                try? Data(state.utf8).write(to: proof, options: .atomic)
            }
            #endif
        }
        ProfileIntent.dispatch = { [weak self] id, expected, backward in
            guard let self, self.active?.id == id, self.last?.profile == expected,
                  let receiver = self.receiver else { return }
            let target = backward ? expected.previous : expected.next
            if receiver.ownsPlayback {
                guard receiver.controlError.isEmpty,
                      receiver.state?.current.reference == expected else { return }
                await receiver.selectProfile(target)?.value
            }
            self.refresh()
        }
        let commands = MPRemoteCommandCenter.shared()
        for (command, back) in [(commands.previousTrackCommand, true), (commands.nextTrackCommand, false)] {
            command.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.receiver?.ownsPlayback == false, let owned = self.owned else { return }
                    self.librarySession?.skip(owned, back: back)
                }
                return .success
            }
        }
        librarySession?.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPlaying(true) }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPlaying(false) }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.setPlaying(nil) }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor in
                self?.seek(to: seconds)
            }
            return .success
        }
        for (command, offset) in [(commands.skipForwardCommand, 15.0), (commands.skipBackwardCommand, -15.0)] {
            command.preferredIntervals = [15]
            command.addTarget { [weak self] _ in
                Task { @MainActor in self?.seek(by: offset) }
                return .success
            }
        }
    }

    private func seek(by offset: Double) {
        guard let receiver else { return }
        seek(to: (receiver.ownsPlayback ? receiver.position : owned?.playback.position ?? 0) + offset)
    }

    private func seek(to seconds: Double) {
        guard let receiver else { return }
        if receiver.ownsPlayback { receiver.seek(seconds) }
        else if let owned { librarySession?.seek(seconds, player: owned) }
    }

    private var publishedOwned: String?
    func refresh() {
        guard let receiver else { return }
        let seekable = receiver.ownsPlayback ? receiver.canSeek : owned?.playback.loaded == true
        let commands = MPRemoteCommandCenter.shared()
        let localReady = !receiver.ownsPlayback && seekable && owned?.busy == false &&
            owned?.pendingProfile == nil && librarySession?.transitioning == false
        commands.previousTrackCommand.isEnabled = localReady
        commands.nextTrackCommand.isEnabled = localReady && librarySession?.queue.next() != nil
        commands.skipForwardCommand.isEnabled = receiver.ownsPlayback && seekable
        commands.skipBackwardCommand.isEnabled = receiver.ownsPlayback && seekable
        commands.changePlaybackPositionCommand.isEnabled = seekable
        // Preserve the activity across the decoder gap. ActivityKit cannot
        // create a replacement from the background.
        if !receiver.ownsPlayback, librarySession?.transitioning == true, publishedOwned != nil {
            if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
                info[MPNowPlayingInfoPropertyPlaybackRate] = 0.0
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
            if let last, last.source == .local && last.phase != .buffering {
                sync(Snapshot(source: .local, phase: .buffering, profile: nil, title: last.title,
                              subtitle: last.subtitle, duration: last.duration,
                              position: owned?.playback.position ?? 0, thumbnail: last.thumbnail), foreground: false)
            }
            return
        }
        if !receiver.ownsPlayback, let owned, let song = owned.selection,
           owned.playback.loaded, owned.playback.isPlaying || publishedOwned != nil {
            publishedOwned = song.id
            var info: [String: Any] = [
                MPMediaItemPropertyAlbumTitle: song.album, MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artist,
                MPMediaItemPropertyPlaybackDuration: owned.playback.duration,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: owned.playback.position,
                MPNowPlayingInfoPropertyPlaybackRate: owned.playback.isPlaying ? 1.0 : 0.0
            ]
            info[MPMediaItemPropertyArtwork] = PlaybackArtwork.sleeve(song.id, cover: owned.cover)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        } else if publishedOwned != nil {
            if !receiver.ownsPlayback { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
            publishedOwned = nil
            artSource = nil
            thumbnail = nil
        }
        let visible = UIApplication.shared.applicationState == .active
        let enabled = UserDefaults.standard.object(forKey: "AEQ.showActivity") as? Bool ?? true
        #if DEBUG && targetEnvironment(simulator)
        let args = CommandLine.arguments
        if args.contains("--qa-safety") || (args.contains("--qa-live") && !args.contains("--qa-island")) { return }
        #endif
        let local = !receiver.ownsPlayback
        if let last, (last.source == .local) != local { sync(nil, foreground: visible) }
        if enabled && local, let owned, let song = owned.selection, publishedOwned == song.id,
           owned.playback.loaded, owned.playback.isPlaying || active != nil {
            sync(Snapshot(source: .local, phase: owned.playback.isPlaying ? .playing : .paused,
                          profile: nil, title: song.title, subtitle: song.artist.isEmpty ? song.album : song.artist,
                          duration: owned.playback.duration, position: owned.playback.position,
                          thumbnail: activityArt(owned.cover), previous: last), foreground: visible)
        } else if enabled && receiver.ownsPlayback &&
            (receiver.wanted || (active != nil && receiver.message == "Paused")) {
            let song = receiver.song
            let phase: Snapshot.Phase = !receiver.wanted ? .paused :
                receiver.message == "Live" ? (song == nil ? .live : .playing) :
                receiver.message == "Reconnecting" ? .reconnecting : .buffering
            sync(Snapshot(source: song == nil ? .system : .library, phase: phase,
                          profile: receiver.controlError.isEmpty ? receiver.state?.current.reference : nil,
                          title: song?.title ?? "Mac audio",
                          subtitle: song.map { $0.album.isEmpty ? "Mac Library" : $0.album } ?? "AEQ Stream",
                          duration: receiver.songDuration, position: receiver.position, previous: last),
                 foreground: visible)
        } else {
            sync(nil, foreground: visible)
        }
    }

    func setPlaying(_ requested: Bool?) {
        guard let receiver else { return }
        if requested != true { librarySession?.cancelStart() }
        if receiver.ownsPlayback {
            let play = requested ?? !receiver.wanted
            if play { receiver.play() } else { receiver.pause() }
        } else if let owned, owned.playback.loaded {
            let play = requested ?? !owned.playback.isPlaying
            if !play { librarySession?.pause(owned) }
            else if !owned.playback.isPlaying && !owned.busy { librarySession?.toggle(owned) }
        }
    }
}

struct IslandSetting: View {
    @AppStorage("AEQ.showActivity") private var enabled = true
    @EnvironmentObject private var activity: ActivityController
    var body: some View {
        Toggle(isOn: $enabled) {
            Label(enabled && activity.unavailable ? "Live Activity unavailable" : "Show Live Activity",
                  systemImage: "capsule")
        }
    }
}

@MainActor
enum PlaybackArtwork {
    private static var latest: (seed: String, artwork: MPMediaItemArtwork)?

    static func sleeve(_ seed: String, cover: CGImage? = nil) -> MPMediaItemArtwork? {
        if let cover {
            let image = UIImage(cgImage: cover)
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            return artwork
        }
        if let latest, latest.seed == seed { return latest.artwork }
        let cover = RecordArt(seed: seed, size: 256).background(Color.black)
        let renderer = ImageRenderer(content: cover)
        renderer.isOpaque = true
        guard let image = renderer.uiImage else { return nil }
        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        latest = (seed, artwork)
        return artwork
    }
}
