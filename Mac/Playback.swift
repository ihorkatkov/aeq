import AVFoundation
import AppKit
import Security
import MediaPlayer

enum PlaybackSource: String, CaseIterable {
    case library = "Library", system = "System"
}

struct QueueEntry: Identifiable {
    let id = UUID()
    var title: String
    var artist: String
    var song: OwnedSong?
    var duration: Double? = nil
}

extension Tone {
    func values(gain: Double) -> LibraryValues {
        LibraryValues(bass: bass, presence: presence, air: air, width: width,
                      crossfeed: crossfeed, space: space, boost: boost, gain: gain)
    }
}

extension LibraryRecord {
    func profile(_ base: Reference) -> Tone? {
        guard let v = presets[base.rawValue]?.values else { return nil }
        return Tone(preset: base, bass: v.bass, presence: v.presence, air: v.air, width: v.width,
                    crossfeed: v.crossfeed, space: v.space, boost: v.boost)
    }
}

// One owner per Studio. UI and commands are serialized by AudioModel on the main queue.
final class Playback: ObservableObject {
    @Published var source = PlaybackSource.system
    var importID = UUID()
    @Published var importing = false
    @Published var importStatus = ""
    @Published var catalog = [QueueEntry]()
    @Published var index: Int?
    @Published var browse = Browse.tracks
    @Published var plan = PlayOrder()
    var preferences: UserDefaults? {
        didSet {
            guard let data = preferences?.data(forKey: "library.position"),
                  let item = try? JSONDecoder().decode(ListeningPosition.self, from: data) else { return }
            bookmark = item
            plan.mode = item.mode
            plan.shuffle = item.shuffle
        }
    }
    var bookmark: ListeningPosition?
    var pendingSeek: Double?
    var nextSeekID: UInt64 = 0
    var activeSeek: (id: UInt64, target: Double, deadline: Date, trackID: UUID?)?
    var media: LibraryMedia?
    @Published var state = PhonePlayback()
    @Published var record: LibraryRecord?
    @Published var art: NSImage?
    @Published var notice = ""
    @Published var client: LibraryClient?
    @Published var playlistClient: MacPlaylistClient?
    @Published var headphoneClient: HeadphoneProfileClient?
    @Published var playlists = [SyncedPlaylist]()
    @Published var playlistDetails = [String: SyncedPlaylist]()
    @Published var playlistsLoading = false
    @Published var playlistsUnsupported = false
    @Published var playlistNotice = ""
    @Published var playlistBusyID: String?
    @Published var saving = false
    @Published var connecting = false
    @Published private var drains = 0
    var draining: Bool { drains > 0 }
    var onDrained: (() -> Void)?

    private func drained() {
        drains -= 1
        if !draining { onDrained?() }
    }

    // A disconnect can retire the worker while its pause is still queued.
    func drainPause() {
        guard let worker else { return }
        drains += 1
        Task { @MainActor [weak self] in
            await worker.drained()
            self?.drained()
        }
    }

    var queue: [QueueEntry] { catalog }
    var selected: QueueEntry? { index.flatMap { queue.indices.contains($0) ? queue[$0] : nil } }
    var worker: FileTransport?
    var operation: Task<Void, Never>?
    var identity = UUID()
    var pendingProfile: Reference?
    var resume = false
    @Published var gain = 0.0
    var gainProfile: Reference?
    struct PriorSystemState {
        let tone: Tone
        let saved: Tone?
        let bypass: Bool
        let headphoneGain: Double
        let routeBaselineGain: Double?
        let tuningSource: TuningSource
        let routeLevelCapped: Bool
        let uncappedRouteTone: Tone?
        let uncappedRouteGain: Double?
    }

    var conflict = false
    var prior: PriorSystemState?

    func close() {
        media?.release()
        pendingSeek = nil
        activeSeek = nil
        identity = UUID()
        operation?.cancel()
        if let worker {
            drains += 1
            worker.finish { [weak self] in self?.drained() }
        }
        worker = nil
        state = PhonePlayback()
        pendingProfile = nil
        resume = false
        index = nil
        art = nil
        record = nil
        gain = 0
        gainProfile = nil
        conflict = false
        connecting = false
        notice = ""
    }

    func renderSettings(_ tone: Tone, bypass: Bool, enabled: Bool) -> (PhoneTone, Double) {
        PhoneTone.libraryRender(values: tone.values(gain: gain), headphone: tone.preset,
                                effectiveGain: gain, bypass: bypass, enabled: enabled)
    }

    func apply(_ tone: Tone, bypass: Bool, enabled: Bool) {
        if gainProfile != tone.preset {
            gain = record?.presets[tone.preset.rawValue]?.values.gain ?? 0
            gainProfile = tone.preset
        }
        let (next, level) = renderSettings(tone, bypass: bypass, enabled: enabled)
        worker?.send(.adjust(next, level))
    }
}

enum RepeatMode: String, Codable {
    case off, all, one
    var next: Self { self == .off ? .all : self == .all ? .one : .off }
}

// Refresh remaps catalog indices by song ID. Manual insertions leave the
// context cursor in place so a detour never replaces the album queue.
struct PlayOrder {
    var retry: (index: Int, position: Double)?
    enum Source: Equatable {
        case library, search, album(String), artist(String), playlist(String)
        var name: String {
            switch self {
            case .library: return "Library"
            case .search: return "Search"
            case .album(let title), .artist(let title), .playlist(let title): return title
            }
        }
    }
    private(set) var source = Source.library
    private var manualTrack = false
    var shuffle = false
    var mode = RepeatMode.off
    private(set) var context = [Int]()
    private var order = [Int]()
    private var anchor: Int?
    private var anchorOffset: Int?
    private(set) var manual = [Int]()
    private var history = [(track: Int, anchor: Int?, anchorOffset: Int?, manual: Bool)]()

    private var resolvedAnchorOffset: Int? {
        if let anchorOffset, order.indices.contains(anchorOffset) { return anchorOffset }
        return anchor.flatMap { order.firstIndex(of: $0) }
    }

    mutating func start(_ tracks: [Int], at track: Int?, atPosition position: Int? = nil, shuffled: Bool, source: Source = .library) {
        retry = nil
        self.source = source
        context = tracks
        anchor = track
        if let position, tracks.indices.contains(position), track == nil || tracks[position] == track {
            anchorOffset = position
        } else {
            anchorOffset = track.flatMap { tracks.firstIndex(of: $0) }
        }
        manualTrack = false
        history.removeAll()
        arrange(shuffled, preferredPosition: anchorOffset)
    }

    private mutating func arrange(_ shuffled: Bool, preferredPosition: Int? = nil) {
        shuffle = shuffled
        order = context
        if shuffled {
            var indexed = Array(context.enumerated())
            indexed.shuffle() // Swift's Fisher-Yates implementation
            if let preferredPosition, let i = indexed.firstIndex(where: { $0.offset == preferredPosition }) {
                indexed.swapAt(0, i)
                order = indexed.map(\.element)
                anchorOffset = 0
                anchor = order[0]
            } else if let anchor, let i = indexed.firstIndex(where: { $0.element == anchor }) {
                indexed.swapAt(0, i)
                order = indexed.map(\.element)
                anchorOffset = 0
            } else {
                order = indexed.map(\.element)
                anchorOffset = nil
            }
        } else {
            if let preferredPosition, order.indices.contains(preferredPosition),
               anchor == nil || order[preferredPosition] == anchor {
                anchorOffset = preferredPosition
            } else {
                anchorOffset = anchor.flatMap { order.firstIndex(of: $0) }
            }
        }
    }

    mutating func setShuffle(_ enabled: Bool, current: Int?) {
        guard shuffle != enabled else { return }
        var preferred: Int?
        if !manualTrack, let current, context.contains(current) {
            if let anchorOffset, order.indices.contains(anchorOffset), order[anchorOffset] == current {
                preferred = enabled ? anchorOffset : context.firstIndex(of: current)
            } else {
                preferred = context.firstIndex(of: current)
            }
            anchor = current
        } else if let anchor {
            preferred = context.firstIndex(of: anchor)
        }
        arrange(enabled, preferredPosition: preferred)
    }

    mutating func remap(_ indices: [Int: Int], newCount: Int) {
        if let attempt = retry { retry = indices[attempt.index].map { ($0, attempt.position) } }
        let oldAnchorOffset = resolvedAnchorOffset
        context = context.compactMap { indices[$0] }
        var newOrder = [Int]()
        var newOffsetMap = [Int: Int]()
        for (oldPos, oldTrack) in order.enumerated() {
            if let mapped = indices[oldTrack] {
                newOffsetMap[oldPos] = newOrder.count
                newOrder.append(mapped)
            }
        }
        order = newOrder
        anchor = anchor.flatMap { indices[$0] }
        anchorOffset = oldAnchorOffset.flatMap { newOffsetMap[$0] }
        if source == .library {
            context = Array(0..<newCount)
            if shuffle {
                let known = Set(order)
                order += context.filter { !known.contains($0) }.shuffled()
            } else {
                order = context
                anchorOffset = anchor.flatMap { order.firstIndex(of: $0) }
            }
        }
        manual = manual.compactMap { indices[$0] }
        history = history.compactMap { entry in
            indices[entry.track].map {
                ($0, entry.anchor.flatMap { indices[$0] }, entry.anchorOffset.flatMap { newOffsetMap[$0] }, entry.manual)
            }
        }
    }

    mutating func enqueue(_ index: Int, first: Bool) {
        manual.insert(index, at: first ? 0 : manual.count)
    }
    mutating func remove(_ offset: Int) {
        guard manual.indices.contains(offset) else { return }
        manual.remove(at: offset)
    }

    mutating func move(_ source: Int, to destination: Int) {
        guard manual.indices.contains(source), manual.indices.contains(destination) else { return }
        let item = manual.remove(at: source)
        manual.insert(item, at: destination)
    }

    mutating func clear() { manual.removeAll() }

    mutating func renamePlaylistSource(from oldName: String, to newName: String) {
        if source == .playlist(oldName) { source = .playlist(newName) }
    }

    var hasNext: Bool {
        if !manual.isEmpty { return true }
        guard !order.isEmpty else { return false }
        if mode == .all { return true }
        guard let i = resolvedAnchorOffset else { return true }
        return i < order.count - 1
    }

    var upcoming: [Int] {
        guard let i = resolvedAnchorOffset else { return manual + order }
        var result = manual + order.dropFirst(i + 1)
        if mode == .all { result += order.prefix(i + 1) }
        return result
    }

    mutating func advance(from current: Int?, offset: Int = 0, automatic: Bool = false) -> Int? {
        if automatic, mode == .one { return current }
        let list = upcoming
        guard list.indices.contains(offset) else { return nil }
        let currentOffset = resolvedAnchorOffset
        if let current {
            history.append((current, anchor, currentOffset, manualTrack))
            if history.count > 500 { history.removeFirst() }
        }
        manualTrack = offset < manual.count
        if !manualTrack {
            anchor = list[offset]
            let step = offset - manual.count
            if let i = currentOffset, !order.isEmpty {
                let nextIdx = i + 1 + step
                anchorOffset = nextIdx < order.count ? nextIdx : (mode == .all ? nextIdx % order.count : nil)
            } else if order.indices.contains(step) {
                anchorOffset = step
            } else {
                anchorOffset = nil
            }
        }
        manual.removeFirst(min(manual.count, offset + 1))
        return list[offset]
    }

    mutating func previous(from current: Int, seconds: Double) -> Int {
        guard seconds <= 3 else { return current }
        if let last = history.popLast() {
            if manualTrack { enqueue(current, first: true) }
            manualTrack = last.manual
            anchor = last.anchor
            anchorOffset = last.anchorOffset
            return last.track
        }
        guard !manualTrack, let i = resolvedAnchorOffset, order.indices.contains(i) else { return current }
        let pos = order[i] == current ? i : (order.firstIndex(of: current) ?? i)
        if pos > 0 {
            anchorOffset = pos - 1
            anchor = order[pos - 1]
        } else if mode == .all, !order.isEmpty {
            anchorOffset = order.count - 1
            anchor = order[order.count - 1]
        } else {
            anchorOffset = pos
            anchor = current
        }
        return anchor ?? current
    }
}

struct ListeningPosition: Codable {
    var id: String?
    var seconds: Double
    var shuffle: Bool
    var mode: RepeatMode
}

extension Playback {
    func rememberPosition() {
        guard let preferences else { return }
        let position = state.finished ? 0 : pendingSeek ?? state.position
        let item = ListeningPosition(id: selected?.song?.id ?? bookmark?.id,
            seconds: index == nil ? bookmark?.seconds ?? 0 : position,
            shuffle: plan.shuffle, mode: plan.mode)
        bookmark = item
        preferences.set(try? JSONEncoder().encode(item), forKey: "library.position")
    }

    func restorePosition() {
        if let item = bookmark, let id = item.id {
            index = catalog.firstIndex { $0.song?.id == id }
            if index != nil, (0...Double(Int32.max)).contains(item.seconds) { state.position = item.seconds }
        }
        plan.start(Array(catalog.indices), at: index, shuffled: plan.shuffle)
    }
}

enum LibraryKey: CaseIterable {
    case play, pause, toggle, next, previous
}

protocol LibraryMediaOutput: AnyObject {
    func register(_ handler: @escaping (LibraryKey) -> Void)
    func release()
    func publish(_ song: OwnedSong, state: PhonePlayback, art: NSImage?)
}

// A callback queued before handoff must not control a later playback session.
final class LibraryMedia {
    private let output: LibraryMediaOutput
    private var generation: UUID?
    private var lastSecond = -1

    init(_ output: LibraryMediaOutput = SystemMediaOutput()) { self.output = output }

    func release() {
        guard generation != nil else { return }
        generation = nil
        lastSecond = -1
        output.release()
    }

    func update(_ model: AudioModel) {
        let deck = model.deck
        guard model.inLibrary, deck.state.isPlaying, let song = deck.selected?.song else {
            release()
            return
        }
        if generation == nil {
            let token = UUID()
            generation = token
            output.register { [weak self, weak model] key in
                guard let model, self?.generation == token, model.inLibrary,
                      model.deck.state.isPlaying else { return }
                switch key {
                case .play: break // Already playing while registered.
                case .pause, .toggle: model.toggleTrack()
                case .next: model.skipTrack(1)
                case .previous: model.skipTrack(-1)
                }
            }
        }
        guard lastSecond != Int(deck.state.position) else { return }
        lastSecond = Int(deck.state.position)
        output.publish(song, state: deck.state, art: deck.art)
    }
}

final class SystemMediaOutput: LibraryMediaOutput {
    private var targets = [(MPRemoteCommand, Any)]()

    func release() {
        for (command, target) in targets { command.removeTarget(target) }
        targets.removeAll()
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func register(_ handler: @escaping (LibraryKey) -> Void) {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, LibraryKey)] = [
            (center.playCommand, .play), (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .toggle), (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .previous)
        ]
        for (command, key) in commands {
            let target = command.addTarget { _ in
                DispatchQueue.main.async { handler(key) }
                return .success
            }
            targets.append((command, target))
        }
    }

    func publish(_ song: OwnedSong, state: PhonePlayback, art: NSImage?) {
        let info = MPNowPlayingInfoCenter.default()
        var values: [String: Any] = [MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist, MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: state.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.position,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0]
        if let image = art {
            values[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        info.nowPlayingInfo = values
        info.playbackState = .playing
    }
}

enum Browse: String, CaseIterable {
    case tracks = "Tracks", albums = "Albums", artists = "Artists"
}

// MARK: - Synced Playlists Models & Client (/v1/playlists)

struct SyncedPlaylistTrack: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let ext: String
    var albumArtist: String? = nil
    var discNumber: Int? = nil
    var trackNumber: Int? = nil
    var duration: Double? = nil
    var artwork: Bool? = nil
    var addedAt: String? = nil
    var position: Int
}

struct SyncedPlaylist: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var revision: Int
    var trackCount: Int
    var totalDuration: Double
    var artworkTrackIds: [String]
    var trackIds: [String]
    var createdAt: String
    var updatedAt: String
    var tracks: [SyncedPlaylistTrack]? = nil
}

struct PlaylistPatch: Encodable, Sendable {
    var expectedRevision: Int?
    var name: String?
    var trackIds: [String]?
    var removePositions: [Int]?
    var removeTrackIds: [String]?
    var addTrackIds: [String]?
}

enum PlaylistClientError: Error {
    case configuration
    case emptyToken
    case malformedToken
    case unauthorized
    case notFound
    case conflict(SyncedPlaylist?)
    case transient
    case invalid
    case unavailable
}

private final class MacPlaylistNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct MacPlaylistClient: Sendable {
    private static let defaultSession = URLSession(configuration: .ephemeral, delegate: MacPlaylistNoRedirect(), delegateQueue: nil)
    private let origin: URL
    private let token: String
    private let session: URLSession

    var originAddress: String {
        origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    init(address: String, token: String, session: URLSession? = nil) throws {
        let address = LibraryLogin.address(address)
        let token = LibraryLogin.trim(token)
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host))
        else { throw PlaylistClientError.configuration }
        guard !token.isEmpty else { throw PlaylistClientError.emptyToken }
        guard LibraryClient.validToken(token) else { throw PlaylistClientError.malformedToken }
        self.origin = url
        self.token = token
        self.session = session ?? Self.defaultSession
    }

    static func validPlaylistID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    static func validName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120, !trimmed.contains("\u{0}") else { return nil }
        return trimmed
    }

    static func message(_ error: Error) -> String {
        switch error {
        case PlaylistClientError.unauthorized:
            return "Unauthorized. Check your library access token."
        case PlaylistClientError.notFound:
            return "Playlists are not supported by this server version."
        case PlaylistClientError.conflict:
            return "Updated elsewhere — refreshed to the latest version."
        case PlaylistClientError.transient:
            return "Server busy. Try again in a moment."
        case PlaylistClientError.invalid, is DecodingError:
            return "Unexpected playlist response from server."
        case is URLError:
            return "Could not reach the Library server."
        default:
            return "Could not sync playlists right now."
        }
    }

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        let base = origin.appendingPathComponent("v1").appendingPathComponent("playlists")
        let url = path.isEmpty ? base : base.appendingPathComponent(path)
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = method
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private struct ListEnvelope: Decodable {
        let playlists: [SyncedPlaylist]
    }

    private struct ConflictEnvelope: Decodable {
        let error: String?
        let current: SyncedPlaylist?
    }

    private struct DeleteEnvelope: Decodable {
        let id: String
        let deleted: Bool
    }

    private struct CreateBody: Encodable {
        let name: String
        let trackIds: [String]?
    }

    private struct DeleteBody: Encodable {
        let expectedRevision: Int
    }

    private func validate(_ response: URLResponse, data: Data, allowed: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse else { throw PlaylistClientError.invalid }
        if allowed.contains(http.statusCode) { return }
        switch http.statusCode {
        case 401: throw PlaylistClientError.unauthorized
        case 404: throw PlaylistClientError.notFound
        case 409:
            let conflict = try? JSONDecoder().decode(ConflictEnvelope.self, from: data)
            throw PlaylistClientError.conflict(conflict?.current)
        case 408, 429, 500...599: throw PlaylistClientError.transient
        default: throw PlaylistClientError.unavailable
        }
    }

    func list() async throws -> [SyncedPlaylist] {
        let req = makeRequest(path: "")
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        return try JSONDecoder().decode(ListEnvelope.self, from: data).playlists
    }

    func get(_ id: String) async throws -> SyncedPlaylist {
        guard Self.validPlaylistID(id) else { throw PlaylistClientError.invalid }
        let req = makeRequest(path: id)
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        return try JSONDecoder().decode(SyncedPlaylist.self, from: data)
    }

    func create(name: String, trackIds: [String]? = nil) async throws -> SyncedPlaylist {
        guard let clean = Self.validName(name) else { throw PlaylistClientError.invalid }
        let payload = CreateBody(name: clean, trackIds: trackIds)
        let body = try JSONEncoder().encode(payload)
        let req = makeRequest(path: "", method: "POST", body: body)
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200, 201])
        return try JSONDecoder().decode(SyncedPlaylist.self, from: data)
    }

    func patch(_ id: String, _ patch: PlaylistPatch) async throws -> SyncedPlaylist {
        guard Self.validPlaylistID(id) else { throw PlaylistClientError.invalid }
        var normalized = patch
        if let name = patch.name {
            guard let clean = Self.validName(name) else { throw PlaylistClientError.invalid }
            normalized.name = clean
        }
        let body = try JSONEncoder().encode(normalized)
        let req = makeRequest(path: id, method: "PATCH", body: body)
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        return try JSONDecoder().decode(SyncedPlaylist.self, from: data)
    }

    func delete(_ id: String, expectedRevision: Int? = nil) async throws {
        guard Self.validPlaylistID(id) else { throw PlaylistClientError.invalid }
        let body: Data? = try expectedRevision.map { try JSONEncoder().encode(DeleteBody(expectedRevision: $0)) }
        let req = makeRequest(path: id, method: "DELETE", body: body)
        let (data, response) = try await session.data(for: req)
        try validate(response, data: data, allowed: [200])
        let result = try JSONDecoder().decode(DeleteEnvelope.self, from: data)
        guard result.deleted else { throw PlaylistClientError.invalid }
    }
}
