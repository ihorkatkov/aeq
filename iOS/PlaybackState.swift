import Foundation

/// Values are persisted per physical route, never alongside the user's audio file.
struct PhoneTone: Codable, Equatable, Sendable {
    var preset = 0
    var bass = 0.0
    var presence = 0.0
    var air = 0.0
    var width = 1.0
    var crossfeed = 0.0
    // Optional backing values keep pre-Stream saved profiles decodable.
    private(set) var spaceAmount: Double?
    private(set) var boostAmount: Double?
    var space: Double {
        get { spaceAmount ?? 0 }
        set { spaceAmount = newValue == 0 ? nil : newValue }
    }
    var boost: Double {
        get { boostAmount ?? 0 }
        set { boostAmount = newValue == 0 ? nil : newValue }
    }
    var bypass = false

    var reference: Reference { Reference.allCases.first { $0.index == preset } ?? .flat }
    var customized: Bool { processed != Self(preset: preset) }
    var activeEffects: [String] {
        guard !bypass else { return [] }
        var effects: [String] = []
        if width != 1 { effects.append("Width") }
        if crossfeed > 0 { effects.append("Crossfeed") }
        if space > 0 { effects.append("Space") }
        if boost > 0 { effects.append("Boost") }
        return effects
    }
    var valid: Bool {
        reference.index == preset &&
        [bass, presence, air].allSatisfy { (-6.0...6.0).contains($0) } &&
        (0...1).contains(space) && (0...1).contains(boost) &&
        (0.5...1.5).contains(width) && (0.0...1.0).contains(crossfeed)
    }

    // Shared by Stream and Library, independent of the Mac output device.
    static func profile(_ base: Reference, from defaults: UserDefaults = .standard) -> PhoneTone? {
        guard let data = defaults.data(forKey: "AEQ.headphone." + base.rawValue),
              let tone = try? JSONDecoder().decode(Self.self, from: data),
              tone.valid, tone.reference == base else { return nil }
        return tone.processed
    }

    func isAdjusted(output: PhoneTone, from defaults: UserDefaults = .standard) -> Bool {
        let baseline = Self.profile(reference, from: defaults)
            ?? (reference == output.reference ? output.processed : PhoneTone(preset: preset))
        return processed != baseline
    }

    func remember(in defaults: UserDefaults = .standard) {
        guard valid, !bypass, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: "AEQ.headphone." + reference.rawValue)
    }

    var processed: PhoneTone {
        var copy = self
        copy.bypass = false
        return copy
    }
}

struct PhoneRoute: Equatable, Sendable {
    let identity: String
    let label: String
    let wired: Bool

    private var key: String { "AEQ.output." + identity }
    func load(from defaults: UserDefaults = .standard) -> PhoneTone {
        guard let data = defaults.data(forKey: key),
              let tone = try? JSONDecoder().decode(PhoneTone.self, from: data),
              tone.valid
        else { return PhoneTone() }
        // The output pins a profile, whose settings can also be saved from
        // Stream. Never apply a remembered headphone to an unknown output.
        return PhoneTone.profile(tone.reference, from: defaults) ?? tone.processed
    }

    // A Library EQ belongs to a track. Remember only the output’s headphone choice.
    func pin(_ reference: Reference, current: PhoneRoute, to defaults: UserDefaults = .standard) -> Bool {
        guard self == current, identity != "unavailable",
              let data = try? JSONEncoder().encode(PhoneTone(preset: reference.index)) else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    func save(_ tone: PhoneTone, current: PhoneRoute, to defaults: UserDefaults = .standard) -> Bool {
        guard self == current, identity != "unavailable", tone.valid, !tone.bypass,
              let data = try? JSONEncoder().encode(tone) else { return false }
        tone.remember(in: defaults)
        defaults.set(data, forKey: key)
        return true
    }
}

/// A system interruption may resume only once, on the same external output.
/// Manual actions and a disconnected device invalidate the pending resume.
struct PhoneInterruption {
    private var interruptedOutput: String?

    mutating func began(on route: PhoneRoute) { interruptedOutput = route.identity }
    mutating func cancel() { interruptedOutput = nil }

    mutating func resume(on route: PhoneRoute, allowed: Bool, external: Bool) -> Bool {
        defer { cancel() }
        return allowed && external && route.identity != "unavailable" && route.identity == interruptedOutput
    }
}

struct PhonePlayback: Sendable {
    var generation = UUID()
    var seekID: UInt64 = 0
    var auditionProgress: UInt64 = 0
    var peak = 0.0
    var title = ""
    var duration = 0.0
    var position = 0.0
    var rate = 48000.0
    var channels = 2
    var isPlaying = false
    var isLoading = false
    var message = ""
    var status: String {
        if finished { return "Finished" }
        if message == "Ready · tap play" { return "Ready" }
        if !message.isEmpty { return message }
        return isPlaying ? "Playing" : "Paused"
    }

    var loaded: Bool { duration > 0 }
    var finished: Bool { loaded && !isPlaying && position >= duration }

    static func opened(title: String, duration: Double, rate: Double, channels: Int) -> PhonePlayback {
        PhonePlayback(title: title, duration: duration, rate: rate, channels: channels,
                      message: "Ready · tap play")
    }
}

/// A temporary draft belongs to just one output and survives pause and seek.
struct PhoneDraft {
    var route: PhoneRoute {
        didSet { if route != oldValue { tone = nil } }
    }
    private(set) var tone: PhoneTone?

    mutating func update(_ next: PhoneTone, output: String) -> Bool {
        guard output == route.identity else { return false }
        tone = next
        return true
    }
}

struct RemoteState: Codable {
  struct Tuning: Codable, Equatable {
    static let flat = Tuning(
      preset: "flat", bass: 0, presence: 0, air: 0, width: 1, crossfeed: 0, space: 0, boost: 0)
    var reference: Reference { Reference(rawValue: preset) ?? .flat }
    var valid: Bool { Reference(rawValue: preset) != nil && phone.valid }
    var phone: PhoneTone {
      var tone = PhoneTone(preset: reference.index, bass: bass, presence: presence,
                           air: air, width: width, crossfeed: crossfeed)
      tone.space = space
      tone.boost = boost
      return tone
    }
    static func profile(_ base: Reference, fallback: Self?) -> Self {
      guard let saved = PhoneTone.profile(base) else {
        if let fallback, fallback.reference == base { return fallback }
        var fresh = Self.flat
        fresh.preset = base.rawValue
        return fresh
      }
      return Self(preset: base.rawValue, bass: saved.bass, presence: saved.presence,
                  air: saved.air, width: saved.width, crossfeed: saved.crossfeed,
                  space: saved.space, boost: saved.boost)
    }
    var preset: String
    var bass, presence, air, width, crossfeed, space, boost: Double
  }
  let revision: String
  var current: Tuning
  var active, bypass, muted: Bool
  var profiles: [String: Tuning]? = nil
  var saved: Tuning? = nil
  var sampleRate: Double? = nil
  var settingsSource: String? = nil

  static func decode(_ data: Data) throws -> Self {
    let state = try JSONDecoder().decode(Self.self, from: data)
    guard UUID(uuidString: state.revision) != nil,
          state.current.valid, state.saved?.valid != false,
          state.profiles?.allSatisfy({ $0.key == $0.value.preset && $0.value.valid }) != false,
          state.sampleRate.map({ $0 == 0 || (8000...384000).contains($0) }) != false
    else { throw CocoaError(.coderReadCorrupt) }
    return state
  }

  /// A shared library file has its own decoder and can play with capture off.
  /// Its curve and trim must follow the file rate, independent of the Mac output.
  func tuningRate(songRate: Double?) -> Double {
    if let songRate, (8000...192000).contains(songRate) { return songRate }
    if let sampleRate, (8000...384000).contains(sampleRate) { return sampleRate }
    return 48000
  }
}

/// Only the decoder that matches the most recent explicit tap can claim play.
struct LibraryStartIntent {
    private var requested: String?
    mutating func select(_ id: String, play: Bool) { requested = play ? id : nil }
    mutating func cancel() { requested = nil }
    mutating func claim(_ id: String?) -> Bool {
        guard let requested, requested == id else { return false }
        cancel()
        return true
    }
}

/// Track entry returned by GET /v1/playlists/<id> (0-based position, duplicates allowed).
struct LibraryPlaylistTrack: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let ext: String
    let duration: Double
    let artwork: Bool
    let position: Int
    let addedAt: String
}

/// Synced server playlist (GET /v1/playlists and GET/POST/PATCH /v1/playlists/<id>).
struct LibraryPlaylist: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var revision: Int
    var trackCount: Int
    var totalDuration: Double
    var artworkTrackIds: [String]
    var trackIds: [String]
    var createdAt: String
    var updatedAt: String
    var tracks: [LibraryPlaylistTrack]? = nil

    static func normalizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func validName(_ raw: String) -> Bool {
        let clean = normalizedName(raw)
        return (1...120).contains(clean.count) && !raw.contains("\0")
    }

    static func validTrackId(_ value: String) -> Bool {
        value.utf8.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    var valid: Bool {
        !id.isEmpty &&
        Self.validName(name) &&
        revision >= 1 &&
        trackCount == trackIds.count &&
        totalDuration >= 0 && totalDuration.isFinite &&
        artworkTrackIds.count <= 4 &&
        trackIds.allSatisfy(Self.validTrackId) &&
        artworkTrackIds.allSatisfy(Self.validTrackId) &&
        (tracks == nil || tracks?.count == trackIds.count)
    }
}

#if os(iOS) || LIBRARY_TEST
import Combine
#if os(iOS)
import UIKit
#endif

private final class PlaylistNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Bearer-authenticated REST client for /v1/playlists on AEQ Library Server.
struct PlaylistClient: Sendable {
    enum Failure: Error, Equatable {
        case offline
        case configuration
        case unauthorized
        case notFound
        case invalidInput(String)
        case conflict(LibraryPlaylist?)
        case transient
        case unavailable
        case invalid
    }

    struct Patch: Encodable, Sendable {
        var expectedRevision: Int? = nil
        var name: String? = nil
        var trackIds: [String]? = nil
        var removePositions: [Int]? = nil
        var removeTrackIds: [String]? = nil
        var addTrackIds: [String]? = nil
    }

    private struct ListEnvelope: Decodable {
        let playlists: [LibraryPlaylist]
    }

    private struct ConflictEnvelope: Decodable {
        let error: String?
        let current: LibraryPlaylist?
    }

    private struct CreateBody: Encodable {
        let name: String
        let trackIds: [String]?
    }

    private struct DeleteBody: Encodable {
        let expectedRevision: Int
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: PlaylistNoRedirect(), delegateQueue: nil)
    private let origin: URL
    private let token: String

    init(address: String, token: String) throws {
        let address = LibraryLogin.address(address)
        let token = LibraryLogin.trim(token)
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)),
              LibraryClient.validToken(token)
        else { throw Failure.configuration }
        self.origin = url
        self.token = token
    }

    /// Resolves a matching PlaylistClient for the player's currently connected LibraryClient.
    @MainActor
    static func resolve(player: OwnedPlayer) -> PlaylistClient? {
        guard let client = player.client else { return nil }
        let mirror = Mirror(reflecting: client)
        var foundOrigin: URL?
        var foundToken: String?
        for child in mirror.children {
            if child.label == "origin", let url = child.value as? URL { foundOrigin = url }
            if child.label == "token", let tok = child.value as? String { foundToken = tok }
        }
        if let foundOrigin, let foundToken,
           let resolved = try? PlaylistClient(address: foundOrigin.absoluteString, token: foundToken) {
            return resolved
        }
        #if os(iOS)
        if let pair = player.login.read().pair,
           client.matchesImportOrigin(LibraryLogin.address(pair.0)),
           let resolved = try? PlaylistClient(address: pair.0, token: pair.1) {
            return resolved
        }
        #endif
        return nil
    }

    static func message(_ error: Error) -> String {
        switch error {
        case Failure.offline:
            return "Offline · reconnect to edit playlists."
        case Failure.unauthorized:
            return "Unauthorized. Check your library access token."
        case Failure.notFound:
            return "Playlist not found. It may have been deleted."
        case Failure.invalidInput(let detail):
            return detail
        case Failure.conflict:
            return "Playlist changed elsewhere. Refreshed."
        case Failure.transient:
            return "Library server busy. Try again shortly."
        case Failure.invalid, is DecodingError:
            return "Unexpected playlist response from server."
        case is URLError:
            return "Server unreachable. Showing cached playlists."
        default:
            return "Could not sync playlists right now."
        }
    }

    private func validPlaylistId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 &&
        id.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
    }

    private func makeRequest(pathSuffix: String? = nil, method: String = "GET", timeout: TimeInterval = 12) throws -> URLRequest {
        var url = origin.appendingPathComponent("v1").appendingPathComponent("playlists")
        if let pathSuffix {
            guard validPlaylistId(pathSuffix) else { throw Failure.invalidInput("Invalid playlist identifier.") }
            url = url.appendingPathComponent(pathSuffix)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return req
    }

    private func check(_ response: URLResponse, data: Data, expected: Set<Int> = [200]) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if expected.contains(code) { return }
        switch code {
        case 400: throw Failure.invalidInput("Invalid playlist edit.")
        case 401: throw Failure.unauthorized
        case 404: throw Failure.notFound
        case 409:
            let envelope = try? JSONDecoder().decode(ConflictEnvelope.self, from: data)
            let current = envelope?.current?.valid == true ? envelope?.current : nil
            throw Failure.conflict(current)
        case 408, 429, 500...599: throw Failure.transient
        default: throw Failure.unavailable
        }
    }

    func list() async throws -> [LibraryPlaylist] {
        let req = try makeRequest(method: "GET", timeout: 12)
        let (data, response) = try await Self.session.data(for: req)
        try check(response, data: data)
        let envelope = try JSONDecoder().decode(ListEnvelope.self, from: data)
        guard envelope.playlists.allSatisfy(\.valid) else { throw Failure.invalid }
        return envelope.playlists
    }

    func get(id: String) async throws -> LibraryPlaylist {
        let req = try makeRequest(pathSuffix: id, method: "GET", timeout: 12)
        let (data, response) = try await Self.session.data(for: req)
        try check(response, data: data)
        let playlist = try JSONDecoder().decode(LibraryPlaylist.self, from: data)
        guard playlist.valid, playlist.id == id else { throw Failure.invalid }
        return playlist
    }

    func create(name: String, trackIds: [String] = []) async throws -> LibraryPlaylist {
        let clean = LibraryPlaylist.normalizedName(name)
        guard LibraryPlaylist.validName(name) else {
            throw Failure.invalidInput("Enter a playlist name (1–120 characters).")
        }
        guard trackIds.allSatisfy(LibraryPlaylist.validTrackId) else {
            throw Failure.invalidInput("One or more selected tracks are invalid.")
        }
        var req = try makeRequest(method: "POST", timeout: 15)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = CreateBody(name: clean, trackIds: trackIds.isEmpty ? nil : trackIds)
        req.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await Self.session.data(for: req)
        try check(response, data: data, expected: [200, 201])
        let playlist = try JSONDecoder().decode(LibraryPlaylist.self, from: data)
        guard playlist.valid else { throw Failure.invalid }
        return playlist
    }

    func patch(id: String, _ patch: Patch) async throws -> LibraryPlaylist {
        if let name = patch.name, !LibraryPlaylist.validName(name) {
            throw Failure.invalidInput("Enter a playlist name (1–120 characters).")
        }
        var normalized = patch
        if let name = patch.name { normalized.name = LibraryPlaylist.normalizedName(name) }
        var req = try makeRequest(pathSuffix: id, method: "PATCH", timeout: 15)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(normalized)
        let (data, response) = try await Self.session.data(for: req)
        try check(response, data: data, expected: [200])
        let playlist = try JSONDecoder().decode(LibraryPlaylist.self, from: data)
        guard playlist.valid, playlist.id == id else { throw Failure.invalid }
        return playlist
    }

    func delete(id: String, expectedRevision: Int? = nil) async throws {
        var req = try makeRequest(pathSuffix: id, method: "DELETE", timeout: 15)
        if let expectedRevision {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(DeleteBody(expectedRevision: expectedRevision))
        }
        let (data, response) = try await Self.session.data(for: req)
        try check(response, data: data, expected: [200])
    }
}

extension ListeningQueue.Context {
    func contains(_ song: OwnedSong) -> Bool {
        switch self {
        case .all, .offline, .playlist: return true
        case let .album(title, artist): return AlbumGrouping.matchesAlbum(song: song, title: title, artist: artist)
        case let .artist(name): return AlbumGrouping.matchesArtist(song: song, artist: name)
        }
    }
}

// Navigation never owns the audio session. A catalog tap prepares a paused
// transport first so an interruption or a newer Stream request can veto play.
@MainActor
final class LibrarySession: ObservableObject {
    @Published var showingPlayer = false
    @Published private(set) var original = false
    private var intent = LibraryStartIntent()

    // Unsaved corrections are session-only. Never reapply Boost or Gain on
    // returning to a song without an explicit action on the original output.
    private struct DraftKey: Hashable {
        let song: String
        let profile: Reference
        let output: String
        let revision: Int
    }
    private struct Draft {
        let values: LibraryValues
        let scope: EQScope
    }
    @Published private var drafts: [DraftKey: Draft] = [:]
    var hasDrafts: Bool { !drafts.isEmpty }
    func hasDraft(for id: String) -> Bool { drafts.keys.contains { $0.song == id } }
    func clearDrafts() { drafts.removeAll() }

    private func key(_ player: OwnedPlayer) -> DraftKey? {
        guard let song = player.selection, let setting = player.setting else { return nil }
        return DraftKey(song: song.id, profile: player.profile, output: PhoneRoute.current().identity,
                        revision: setting.revision)
    }

    func keepDraft(_ player: OwnedPlayer) {
        if let key = key(player), player.dirty {
            drafts[key] = Draft(values: player.values, scope: player.eqScope)
        }
    }

    func canRestore(_ player: OwnedPlayer) -> Bool {
        guard let key = key(player) else { return false }
        return !player.dirty && drafts[key] != nil
    }

    func restoreDraft(_ player: OwnedPlayer) {
        guard !player.busy, !original, player.pendingProfile == nil, !player.dirty,
              let key = key(player), let draft = drafts.removeValue(forKey: key) else { return }
        player.eqScope = draft.scope
        player.values = draft.values
        tune(player)
    }

    func removeDraft(_ player: OwnedPlayer) {
        if let key = key(player) { drafts[key] = nil }
    }
    private var refresh: Task<Void, Never>?
    private weak var transport: FileTransport?
    @Published private(set) var queue = ListeningQueue()
    @Published private(set) var transitioning = false
    private var pending: ListeningQueue?
    @Published private(set) var restoreFailed = false
    private var restoringQueue = false
    private let defaults: UserDefaults?
    #if os(iOS)
    private nonisolated static var defaultUserDefaults: UserDefaults? { .standard }
    #else
    private nonisolated static var defaultUserDefaults: UserDefaults? { nil }
    #endif
    init(defaults: UserDefaults? = defaultUserDefaults) {
        self.defaults = defaults
        if let savedOn = HeadphoneProfileCache(defaults).loadEnhancementOn() {
            self.original = !savedOn
        }
    }
    private var subscriptions = Set<AnyCancellable>()
    private var prefetch: Task<Void, Never>?
    private var lastSave = Date.distantPast
    private var restartPending = false
    private var finishAfterSave = false
    // A queued EOF can arrive after a pause, unplug, interruption or Stream takeover.
    // Only an explicit library start can arm automatic playback again.
    private var mayAdvance = false
    private(set) var offline = OfflineLibrary()
    private var preload = OfflineLibrary(root: URL.cachesDirectory.appendingPathComponent("AEQNext"))
    @Published private(set) var downloads: [String: OfflineLibrary.Asset] = [:]
    @Published private(set) var downloading = Set<String>()
    @Published private(set) var downloadMessage = ""
    private var batch: Task<Void, Never>?
    private var batchID = UUID()
    private(set) var local: FileTransport?
    private var closingLocal: FileTransport?
    @Published private(set) var interruptedDownloads: [OwnedSong] = []
    @Published private(set) var offlineStatus = ""
    @Published private(set) var playlists: [LibraryPlaylist] = []
    @Published private(set) var playlistBusy = false
    @Published private(set) var playlistMessage = ""
    @Published private(set) var playlistsLoadedFromCache = false
    private var playlistsFetchedOnline = false
    private var playlistRefreshTask: Task<Void, Never>?
    var playlistClientOverride: PlaylistClient?
    #if DEBUG && targetEnvironment(simulator)
    private var demoPlaylistsMode = false
    #endif
    private var opening: Task<Void, Never>?
    private var openingID = UUID()
    private(set) var warmed: OfflineLibrary.Ready?
    private var startup: Task<Void, Never>?
    private var initialized = false
    private var completeQueue: ListeningQueue?
    private(set) var awaitingRestart = false
    private var recordWrite: Task<Void, Never>?
    private var reconnecting = false
    private var lastProbe = Date.distantPast
    #if os(iOS)
    private var downloadTime = UIBackgroundTaskIdentifier.invalid
    #endif

    var storage: String {
        let bytes = downloads.values.reduce(Int64(0)) { $0 + $1.bytes }
        return "\(downloads.count) downloaded · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func start(_ player: OwnedPlayer) {
        guard !initialized else { return }
        initialized = true
        startup = Task {
            let assets = (try? await offline.catalog()) ?? []
            let cachedPlaylists = await offline.loadPlaylists()
            guard !Task.isCancelled else { return }
            downloads = Dictionary(uniqueKeysWithValues: assets.map { ($0.song.id, $0) })
            if !cachedPlaylists.isEmpty && playlists.isEmpty {
                playlists = cachedPlaylists
                playlistsLoadedFromCache = true
            }
            if !assets.isEmpty, !player.connected, !player.busy {
                player.songs = assets.map(\.song)
                player.connected = true
                offlineStatus = "Offline · showing downloads"
                probe(player)
            } else {
                player.startLibrary()
            }
        }
    }

    // MARK: - Synced Playlists & Offline Cache

    func canMutatePlaylists(_ player: OwnedPlayer) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode { return true }
        #endif
        return playlistClientOverride != nil || player.client != nil
    }

    private func activePlaylistClient(_ player: OwnedPlayer) -> PlaylistClient? {
        playlistClientOverride ?? PlaylistClient.resolve(player: player)
    }

    func playlist(id: String) -> LibraryPlaylist? {
        playlists.first { $0.id == id }
    }

    func clearPlaylistMessage() {
        playlistMessage = ""
    }

    private func persistPlaylistsCache(_ items: [LibraryPlaylist]) {
        let store = offline
        Task(priority: .utility) {
            try? await store.savePlaylists(items)
        }
    }

    private func upsertPlaylist(_ updated: LibraryPlaylist, moveToTop: Bool = true) {
        var next = playlists
        if let idx = next.firstIndex(where: { $0.id == updated.id }) {
            var merged = updated
            if merged.tracks == nil && next[idx].revision == merged.revision {
                merged.tracks = next[idx].tracks
            }
            if moveToTop {
                next.remove(at: idx)
                next.insert(merged, at: 0)
            } else {
                next[idx] = merged
            }
        } else {
            next.insert(updated, at: 0)
        }
        playlists = next
        playlistsLoadedFromCache = false
        persistPlaylistsCache(next)
    }

    func refreshPlaylists(_ player: OwnedPlayer) async {
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode { return }
        #endif
        if playlists.isEmpty {
            let cached = await offline.loadPlaylists()
            if !cached.isEmpty {
                playlists = cached
                playlistsLoadedFromCache = true
            }
        }
        guard let api = activePlaylistClient(player) else {
            playlistsLoadedFromCache = !playlists.isEmpty
            return
        }
        do {
            let fetched = try await api.list()
            guard !Task.isCancelled else { return }
            let existingById = Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let merged = fetched.map { item -> LibraryPlaylist in
                var copy = item
                if copy.tracks == nil, let prev = existingById[item.id], prev.revision == item.revision {
                    copy.tracks = prev.tracks
                }
                return copy
            }
            playlists = merged
            playlistsLoadedFromCache = false
            playlistsFetchedOnline = true
            playlistMessage = ""
            try? await offline.savePlaylists(merged)
        } catch PlaylistClient.Failure.notFound {
            // Older server without /v1/playlists: retain any cached data quietly.
            playlistsFetchedOnline = true
        } catch {
            if !Task.isCancelled {
                playlistMessage = PlaylistClient.message(error)
            }
        }
    }

    func triggerPlaylistRefresh(_ player: OwnedPlayer) {
        playlistRefreshTask?.cancel()
        playlistRefreshTask = Task { [weak self, weak player] in
            guard let self, let player else { return }
            await self.refreshPlaylists(player)
        }
    }

    @discardableResult
    func loadPlaylistDetail(id: String, player: OwnedPlayer) async -> LibraryPlaylist? {
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode { return playlist(id: id) }
        #endif
        guard let api = activePlaylistClient(player) else { return playlist(id: id) }
        do {
            let full = try await api.get(id: id)
            upsertPlaylist(full, moveToTop: false)
            return full
        } catch PlaylistClient.Failure.notFound {
            playlists.removeAll { $0.id == id }
            persistPlaylistsCache(playlists)
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.notFound)
            return nil
        } catch {
            if !Task.isCancelled { playlistMessage = PlaylistClient.message(error) }
            return playlist(id: id)
        }
    }

    @discardableResult
    func createPlaylist(name: String, trackIds: [String] = [], player: OwnedPlayer) async -> LibraryPlaylist? {
        let clean = LibraryPlaylist.normalizedName(name)
        guard LibraryPlaylist.validName(clean) else {
            playlistMessage = "Enter a playlist name (1–120 characters)."
            return nil
        }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode {
            let created = makeDemoPlaylist(id: UUID().uuidString.lowercased(), name: clean, trackIds: trackIds, revision: 1, player: player)
            upsertPlaylist(created, moveToTop: true)
            playlistMessage = ""
            return created
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return nil
        }
        playlistBusy = true
        defer { playlistBusy = false }
        do {
            let created = try await api.create(name: clean, trackIds: trackIds)
            upsertPlaylist(created, moveToTop: true)
            playlistMessage = ""
            return created
        } catch {
            playlistMessage = PlaylistClient.message(error)
            return nil
        }
    }

    @discardableResult
    func addTracks(_ trackIds: [String], to playlistId: String, player: OwnedPlayer) async -> LibraryPlaylist? {
        guard !trackIds.isEmpty else { return playlist(id: playlistId) }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode, let current = playlist(id: playlistId) {
            let updated = makeDemoPlaylist(id: current.id, name: current.name, trackIds: current.trackIds + trackIds, revision: current.revision + 1, player: player)
            upsertPlaylist(updated, moveToTop: true)
            playlistMessage = ""
            return updated
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return nil
        }
        playlistBusy = true
        defer { playlistBusy = false }
        let expected = playlist(id: playlistId)?.revision
        do {
            let updated = try await api.patch(id: playlistId, .init(expectedRevision: expected, addTrackIds: trackIds))
            upsertPlaylist(updated, moveToTop: true)
            playlistMessage = ""
            return updated
        } catch PlaylistClient.Failure.conflict(let current) {
            if let current {
                upsertPlaylist(current, moveToTop: false)
                // Additive append is safe to retry once against the refreshed revision.
                if let retried = try? await api.patch(id: playlistId, .init(expectedRevision: current.revision, addTrackIds: trackIds)) {
                    upsertPlaylist(retried, moveToTop: true)
                    playlistMessage = ""
                    return retried
                }
            }
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.conflict(current))
            return current
        } catch {
            playlistMessage = PlaylistClient.message(error)
            return nil
        }
    }

    @discardableResult
    func removeTrack(at position: Int, from playlistId: String, player: OwnedPlayer) async -> LibraryPlaylist? {
        guard let current = playlist(id: playlistId), current.trackIds.indices.contains(position) else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode {
            var ids = current.trackIds
            ids.remove(at: position)
            let updated = makeDemoPlaylist(id: current.id, name: current.name, trackIds: ids, revision: current.revision + 1, player: player)
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return nil
        }
        playlistBusy = true
        defer { playlistBusy = false }
        do {
            let updated = try await api.patch(id: playlistId, .init(expectedRevision: current.revision, removePositions: [position]))
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        } catch PlaylistClient.Failure.conflict(let serverCurrent) {
            if let serverCurrent { upsertPlaylist(serverCurrent, moveToTop: false) }
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.conflict(serverCurrent))
            return nil
        } catch {
            playlistMessage = PlaylistClient.message(error)
            return nil
        }
    }

    @discardableResult
    func reorderPlaylist(id: String, trackIds: [String], player: OwnedPlayer) async -> LibraryPlaylist? {
        guard let prior = playlist(id: id) else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode {
            let updated = makeDemoPlaylist(id: prior.id, name: prior.name, trackIds: trackIds, revision: prior.revision + 1, player: player)
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return nil
        }
        // Optimistically update local order for immediate drag-and-drop responsiveness.
        var optimistic = prior
        optimistic.trackIds = trackIds
        optimistic.trackCount = trackIds.count
        if let tracks = prior.tracks {
            var buckets: [String: [LibraryPlaylistTrack]] = [:]
            for t in tracks { buckets[t.id, default: []].append(t) }
            optimistic.tracks = trackIds.enumerated().compactMap { pos, tid in
                guard var list = buckets[tid], !list.isEmpty else { return nil }
                let item = list.removeFirst()
                buckets[tid] = list
                return LibraryPlaylistTrack(id: item.id, title: item.title, artist: item.artist, album: item.album,
                                            ext: item.ext, duration: item.duration, artwork: item.artwork,
                                            position: pos, addedAt: item.addedAt)
            }
        }
        if let idx = playlists.firstIndex(where: { $0.id == id }) { playlists[idx] = optimistic }

        playlistBusy = true
        defer { playlistBusy = false }
        do {
            let updated = try await api.patch(id: id, .init(expectedRevision: prior.revision, trackIds: trackIds))
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        } catch PlaylistClient.Failure.conflict(let serverCurrent) {
            if let serverCurrent { upsertPlaylist(serverCurrent, moveToTop: false) }
            else if let idx = playlists.firstIndex(where: { $0.id == id }) { playlists[idx] = prior }
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.conflict(serverCurrent))
            return nil
        } catch {
            if let idx = playlists.firstIndex(where: { $0.id == id }) { playlists[idx] = prior }
            playlistMessage = PlaylistClient.message(error)
            return nil
        }
    }

    @discardableResult
    func renamePlaylist(id: String, name: String, player: OwnedPlayer) async -> LibraryPlaylist? {
        let clean = LibraryPlaylist.normalizedName(name)
        guard LibraryPlaylist.validName(clean) else {
            playlistMessage = "Enter a playlist name (1–120 characters)."
            return nil
        }
        guard let prior = playlist(id: id) else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode {
            let updated = makeDemoPlaylist(id: prior.id, name: clean, trackIds: prior.trackIds, revision: prior.revision + 1, player: player)
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return nil
        }
        playlistBusy = true
        defer { playlistBusy = false }
        do {
            let updated = try await api.patch(id: id, .init(expectedRevision: prior.revision, name: clean))
            upsertPlaylist(updated, moveToTop: false)
            playlistMessage = ""
            return updated
        } catch PlaylistClient.Failure.conflict(let serverCurrent) {
            if let serverCurrent { upsertPlaylist(serverCurrent, moveToTop: false) }
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.conflict(serverCurrent))
            return nil
        } catch {
            playlistMessage = PlaylistClient.message(error)
            return nil
        }
    }

    @discardableResult
    func deletePlaylist(id: String, player: OwnedPlayer) async -> Bool {
        guard let prior = playlist(id: id) else { return false }
        #if DEBUG && targetEnvironment(simulator)
        if demoPlaylistsMode {
            playlists.removeAll { $0.id == id }
            playlistMessage = ""
            return true
        }
        #endif
        guard let api = activePlaylistClient(player) else {
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.offline)
            return false
        }
        playlistBusy = true
        defer { playlistBusy = false }
        do {
            try await api.delete(id: id, expectedRevision: prior.revision)
            playlists.removeAll { $0.id == id }
            persistPlaylistsCache(playlists)
            playlistMessage = ""
            return true
        } catch PlaylistClient.Failure.conflict(let serverCurrent) {
            if let serverCurrent { upsertPlaylist(serverCurrent, moveToTop: false) }
            playlistMessage = PlaylistClient.message(PlaylistClient.Failure.conflict(serverCurrent))
            return false
        } catch PlaylistClient.Failure.notFound {
            playlists.removeAll { $0.id == id }
            persistPlaylistsCache(playlists)
            playlistMessage = ""
            return true
        } catch {
            playlistMessage = PlaylistClient.message(error)
            return false
        }
    }

    struct PlaylistRowEntry: Identifiable {
        let position: Int
        let song: OwnedSong
        let duration: Double?
        let playable: Bool
        var id: String { "\(position)-\(song.id)" }
    }

    /// Resolves ordered tracks for a playlist from the live catalog, offline downloads, or cached playlist detail.
    func playlistEntries(in playlist: LibraryPlaylist, player: OwnedPlayer) -> [PlaylistRowEntry] {
        let byId = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let trackMetaByPosition: [Int: LibraryPlaylistTrack] = Dictionary(
            (playlist.tracks ?? []).map { ($0.position, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let isOnline = canMutatePlaylists(player)
        return playlist.trackIds.enumerated().compactMap { pos, tid in
            if let song = byId[tid] ?? downloads[tid]?.song {
                let playable = isOnline || downloads[tid] != nil
                return PlaylistRowEntry(position: pos, song: song, duration: trackMetaByPosition[pos]?.duration, playable: playable)
            }
            if let meta = trackMetaByPosition[pos] {
                let synthetic = OwnedSong(id: meta.id, title: meta.title, artist: meta.artist, album: meta.album, ext: meta.ext)
                return PlaylistRowEntry(position: pos, song: synthetic, duration: meta.duration, playable: false)
            }
            return nil
        }
    }

    func songs(in playlist: LibraryPlaylist, player: OwnedPlayer) -> [OwnedSong] {
        playlistEntries(in: playlist, player: player).map(\.song)
    }

    func playPlaylist(_ playlist: LibraryPlaylist, startingAt position: Int = 0, player: OwnedPlayer, shuffle: Bool = false) {
        completeQueue = nil
        let entries = playlistEntries(in: playlist, player: player).filter(\.playable)
        guard !entries.isEmpty else {
            player.message = "No downloaded tracks in this playlist."
            return
        }
        let ids = entries.map(\.song.id)
        let targetOffset: Int
        if shuffle {
            targetOffset = Int.random(in: 0..<ids.count)
        } else if let exact = entries.firstIndex(where: { $0.position == position }) {
            targetOffset = exact
        } else {
            targetOffset = 0
        }
        let context = ListeningQueue.Context.playlist(playlist.id, playlist.name)
        var next = queue
        next.start(ids, atIndex: targetOffset, context: context, shuffle: shuffle)
        let targetSong = entries[targetOffset].song
        if !shuffle, player.selection == targetSong, player.playback.loaded, !transitioning {
            queue = next
            checkpoint(player)
            warmNext(player)
            if !player.playback.isPlaying { toggle(player) }
        } else {
            open(next, player: player, play: true)
        }
    }

    func download(_ songs: [OwnedSong], player: OwnedPlayer) {
        guard let client = player.client, batch == nil else { return }
        let missing = songs.filter { downloads[$0.id] == nil }
        guard !missing.isEmpty else { return }
        let id = UUID()
        interruptedDownloads = []
        batchID = id
        downloading = Set(missing.map(\.id))
        downloadMessage = ""
        let order = Dictionary(player.songs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        #if os(iOS)
        downloadTime = UIApplication.shared.beginBackgroundTask(withName: "Download Library") { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.batchID == id else { return }
                self.interruptedDownloads = missing.filter { self.downloading.contains($0.id) }
                self.cancelDownloads()
                self.downloadMessage = "Download paused · \(self.interruptedDownloads.count) remaining"
            }
        }
        #endif
        batch = Task(priority: .utility) {
            defer { if batchID == id { finishDownloads() } }
            for song in missing {
                guard !Task.isCancelled else { return }
                do {
                    let asset = try await offline.fetch(song, client: client, ordinal: order[song.id] ?? 0)
                    guard batchID == id else { return }
                    downloads[song.id] = asset
                } catch {
                    if !Task.isCancelled { downloadMessage = "Download failed · " + LibraryClient.message(error) }
                }
                if batchID == id { downloading.remove(song.id) }
            }
        }
    }

    private func finishDownloads() {
        batch = nil
        downloading.removeAll()
        #if os(iOS)
        if downloadTime != .invalid {
            UIApplication.shared.endBackgroundTask(downloadTime)
            downloadTime = .invalid
        }
        #endif
    }

    func cancelDownloads() {
        batchID = UUID()
        batch?.cancel()
        finishDownloads()
    }

    func removeDownload(_ song: OwnedSong?, player: OwnedPlayer) {
        cancelDownloads()
        interruptedDownloads = []
        let store = offline
        if song == nil || warmed?.asset.song.id == song?.id {
            prefetch?.cancel()
            warmed = nil
        }
        Task {
            do {
                if let song, let asset = downloads[song.id] { try await store.remove(asset) }
                else if song == nil {
                    try await store.clear()
                    if player.client != nil && !playlists.isEmpty {
                        try? await store.savePlaylists(playlists)
                    }
                }
                let assets = try await store.catalog()
                downloads = Dictionary(uniqueKeysWithValues: assets.map { ($0.song.id, $0) })
                if player.client == nil {
                    player.songs = assets.map(\.song)
                    if let id = queue.current {
                        queue.restrict(to: Set(player.songs.map(\.id)).union([id]))
                        checkpoint(player)
                    }
                }
                downloadMessage = ""
            } catch { downloadMessage = "Could not remove downloads." }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func makeDemoPlaylist(id: String, name: String, trackIds: [String], revision: Int, player: OwnedPlayer) -> LibraryPlaylist {
        let byId = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = "2026-12-31T18:00:00.000000+00:00"
        var covers: [String] = []
        var total = 0.0
        var tracks: [LibraryPlaylistTrack] = []
        for (pos, tid) in trackIds.enumerated() {
            guard let song = byId[tid] else { continue }
            let dur = B2DemoCatalog.duration(forTitle: song.title) ?? 240
            total += dur
            if covers.count < 4 && !covers.contains(tid) { covers.append(tid) }
            tracks.append(LibraryPlaylistTrack(
                id: song.id, title: song.title, artist: song.artist, album: song.album,
                ext: song.ext, duration: dur, artwork: true, position: pos, addedAt: now
            ))
        }
        return LibraryPlaylist(
            id: id, name: name, revision: revision, trackCount: tracks.count,
            totalDuration: total, artworkTrackIds: covers, trackIds: tracks.map(\.id),
            createdAt: now, updatedAt: now, tracks: tracks
        )
    }

    func seedB2Demo(_ player: OwnedPlayer, downloadedCount: Int = 4) {
        if let worker = player.transport {
            transport = worker
            local = worker
        }
        var map: [String: OfflineLibrary.Asset] = [:]
        for (index, song) in player.songs.prefix(downloadedCount).enumerated() {
            let base = LibraryValues()
            let setting = LibraryRecord.Setting(values: index == 0 ? player.values : base, baseline: base, revision: 99)
            let presets = Dictionary(uniqueKeysWithValues: Reference.allCases.map { ($0.rawValue, setting) })
            let record = LibraryRecord(id: song.id,
                                       analysis: .init(lufs: song.lufs ?? -13.4, truePeak: -0.9, lra: song.lra ?? 7.2),
                                       presets: presets)
            map[song.id] = OfflineLibrary.Asset(song: song, record: record, bytes: Int64(28_400_000 + index * 6_200_000), ordinal: index)
        }
        downloads = map
        downloadMessage = ""
        demoPlaylistsMode = true
        if player.songs.count >= 6 {
            let s = player.songs.map(\.id)
            playlists = [
                makeDemoPlaylist(id: "11111111-1111-4111-8111-111111111101", name: "Late Night Listening", trackIds: [s[0], s[3], s[2], s[1]], revision: 4, player: player),
                makeDemoPlaylist(id: "11111111-1111-4111-8111-111111111102", name: "Analog Sessions", trackIds: [s[1], s[4], s[0], s[5]], revision: 2, player: player),
                makeDemoPlaylist(id: "11111111-1111-4111-8111-111111111103", name: "Focus & Glass", trackIds: [s[2], s[0], s[3]], revision: 3, player: player),
                makeDemoPlaylist(id: "11111111-1111-4111-8111-111111111104", name: "Studio Reference", trackIds: [s[4], s[5]], revision: 1, player: player),
            ]
        } else {
            playlists = []
        }
    }
    #endif

    #if LIBRARY_TEST
    func useStore(_ store: OfflineLibrary, cache: OfflineLibrary) {
        allowPreload = true
        offline = store
        preload = cache
    }
    #endif

    private func probe(_ player: OwnedPlayer) {
        #if os(iOS)
        guard !reconnecting, player.client == nil, !downloads.isEmpty, player.connected,
              Date().timeIntervalSince(lastProbe) > 25 else { return }
        reconnecting = true
        lastProbe = Date()
        let login = player.login
        startup = Task {
            defer { reconnecting = false }
            let credentials = await Task.detached { login.read().pair }.value
            guard !Task.isCancelled else { return }
            guard let credentials else { offlineStatus = "Offline · reconnect to sign in"; return }
            do {
                _ = try await LibraryClient(address: credentials.0, token: credentials.1).list()
            } catch {
                if !Task.isCancelled { offlineStatus = "Offline · " + LibraryClient.message(error) }
                return
            }
            guard !Task.isCancelled, player.connected,
                  player.client == nil, !transitioning, !player.busy else { return }
            player.connect(credentials.0, credentials.1, remember: false)
        }
        #endif
    }

    func forget(_ player: OwnedPlayer) {
        defaults?.removeObject(forKey: ListeningQueue.key)
        completeQueue = nil
        queue = ListeningQueue()
        playlistRefreshTask?.cancel()
        playlists = []
        playlistMessage = ""
        playlistsLoadedFromCache = false
        playlistsFetchedOnline = false
        shutdownLocal()
        Task {
            do { try await preload.clear() }
            catch { downloadMessage = "Could not clear the preload cache." }
        }
        removeDownload(nil, player: player)
        player.forget()
    }

    func routeChanged(_ player: OwnedPlayer) {
        cancelStart()
        pause(player)
        local?.send(.routeChanged(unplugged: true))
    }

    func reconnect(_ player: OwnedPlayer) {
        guard !player.busy, !transitioning, player.client == nil else { return }
        let login = player.login
        startup?.cancel()
        startup = Task {
            let pair = await Task.detached { login.read().pair }.value
            guard !Task.isCancelled, player.connected, !transitioning else { return }
            if let pair { player.connect(pair.0, pair.1, remember: false) }
            else { player.message = "Disconnect to sign in again." }
        }
    }

    func shutdownLocal() {
        startup?.cancel()
        cancelStart()
        finishTransition()
        cancelDownloads()
        openingID = UUID()
        opening?.cancel()
        opening = nil
        prefetch?.cancel()
        warmed = nil
        local?.send(.close)
        local = nil
    }

    func pause(_ player: OwnedPlayer) {
        if let local { local.send(.pause("Paused")) }
        else { player.pause() }
    }

    func yield(_ player: OwnedPlayer) -> FileTransport? {
        if let local { pause(player); return local }
        if let closingLocal { return closingLocal }
        return player.yieldToStream()
    }

    func seek(_ seconds: Double, player: OwnedPlayer, optimisticUpdate: Bool = true) {
        if seconds >= player.playback.duration { cancelStart() }
        let (target, id) = player.prepareSeek(seconds, optimisticUpdate: optimisticUpdate)
        if let local {
            local.send(.seek(target, id: id))
        } else {
            player.transport?.send(.seek(target, id: id))
        }
    }

    func renderSettings(for player: OwnedPlayer) -> (tone: PhoneTone, gain: Double) {
        PhoneTone.libraryRender(
            values: player.values,
            headphone: player.profile,
            effectiveGain: player.effectiveGain,
            bypass: original,
            enabled: !original
        )
    }

    func tune(_ player: OwnedPlayer) {
        let (tone, gain) = renderSettings(for: player)
        if let local { local.send(.adjust(tone, gain)) }
        else if let transport { transport.send(.adjust(tone, gain)) }
        else { player.transport?.send(.adjust(tone, gain)) }
    }

    private func openAsset(_ song: OwnedSong, player: OwnedPlayer, ready: OfflineLibrary.Ready?,
                           saved: OfflineLibrary.Asset?) {
        let id = UUID()
        openingID = id
        opening = Task { [self, player] in
            do {
                let item: OfflineLibrary.Ready
                if let ready { item = ready }
                else if let saved { item = try await offline.ready(saved) }
                else { throw LibraryClient.Failure.invalid }
                guard !Task.isCancelled, openingID == id else { return }
                let prior = local ?? player.transport
                closingLocal = prior
                local?.send(.close)
                local = nil
                player.close()
                player.selection = song
                player.record = item.asset.record
                player.applyResolvedEQ(syncScope: true)
                player.cover = item.cover
                player.playback = PhonePlayback(isLoading: true)
                await prior?.drained()
                if closingLocal === prior { closingLocal = nil }
                guard !Task.isCancelled, openingID == id else { return }
                let worker = FileTransport()
                opening = nil
                local = worker
                worker.notify = { [weak self, weak player, weak worker] event in
                    guard let self, let player, let worker, self.local === worker else { return }
                    switch event {
                    case .state(let state): player.receivePlayback(state)
                    case .meter(let bands, let rms, let peak): player.meter.update(bands: bands, rms: rms, peak: peak)
                    case .output: self.cancelStart(); self.pause(player)
                    case .error: player.message = "Playback unavailable. Check your output or download again."
                    }
                }
                let (tone, gain) = renderSettings(for: player)
                worker.send(.open(item.audio, owned: tone, gain: gain))
            } catch {
                guard openingID == id else { return }
                opening = nil
                abandonTransition()
                player.message = "Download unavailable. Remove it and download again."
            }
        }
    }

    #if os(iOS)
    private var background = UIBackgroundTaskIdentifier.invalid
    #endif

    func observe(_ player: OwnedPlayer) {
        guard subscriptions.isEmpty else { return }
        player.setLocalOfflineEditsLookup { [weak self] songID, headphone in
            self?.downloads[songID]?.localEdits?.contains(headphone.rawValue) == true
        }
        player.isEnhancementOff = { [weak self] in self?.original ?? false }
        player.onTuneRequested = { [weak self, weak player] in
            guard let self, let player else { return }
            self.tune(player)
        }
        if let song = player.selection {
            mayAdvance = player.playback.isPlaying
            queue.start(player.songs.map(\.id), at: song.id, context: .all, shuffle: false)
        }
        // OwnedPlayer publishes remote reloads, polling and conflict resolution.
        // Its own transport is idle during local playback, so mirror the final
        // values to the active worker after the entire MainActor mutation.
        player.$record.receive(on: DispatchQueue.main).sink { [weak self, weak player] record in
            guard let self, let player, let record, player.selection?.id == record.id,
                  let current = player.record, current.id == record.id else { return }
            if self.local != nil && !self.original { self.tune(player) }
            self.cacheRecord(current)
        }.store(in: &subscriptions)
        player.$connected.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] connected in
                guard let self, let player, connected == player.connected else { return }
                if !connected {
                    if self.queue.current != nil || self.local != nil { self.shutdownLocal() }
                    self.cancelStart()
                    self.finishTransition()
                    self.completeQueue = nil
                    self.offlineStatus = ""
                    self.playlistRefreshTask?.cancel()
                    self.playlists = []
                    self.playlistMessage = ""
                    self.playlistsLoadedFromCache = false
                    self.playlistsFetchedOnline = false
                    self.queue = ListeningQueue()
                    self.restoreFailed = false
                    self.restoringQueue = false
                    return
                }
                self.restoreCatalog(player)
                self.triggerPlaylistRefresh(player)
            }.store(in: &subscriptions)
        player.$busy.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] busy in
                guard let self, let player, !busy, !player.busy else { return }
                if player.client != nil {
                    self.offlineStatus = ""
                    if !self.playlistsFetchedOnline || self.playlistsLoadedFromCache {
                        self.triggerPlaylistRefresh(player)
                    }
                }
                if player.client != nil && self.completeQueue != nil && !self.transitioning {
                    self.restoreCatalog(player)
                }
                if self.finishAfterSave {
                    self.finishAfterSave = false
                    if player.playback.finished, let next = self.queue.next(automatic: true) {
                        self.open(next, player: player)
                    }
                    return
                }
                guard self.opening == nil, self.transitioning,
                      self.pending?.current != player.selection?.id || player.playback.loaded else { return }
                self.abandonTransition()
            }.store(in: &subscriptions)
        // Published emits before assignment. Handle the incoming value directly.
        player.$playback.sink { [weak self, weak player] state in
            guard let self, let player else { return }
            if state.isPlaying && !self.transitioning {
                self.awaitingRestart = false
                // Hold a short assertion before FileTransport releases its audio
                // session at EOF, through the first confirmed playing state.
                if state.duration - state.position <= 2 && self.mayAdvance && self.queue.next(automatic: true) != nil {
                    self.protectHandoff()
                } else { self.endProtection() }
            }
            if !state.loaded { self.transport = nil; return }
            if !player.playback.loaded { self.prepared(player, state: state); return }
            guard !self.transitioning, self.queue.current == player.selection?.id else { return }
            if state.position <= 3 { self.restartPending = false }
            if !state.isPlaying && !state.finished && !self.awaitingRestart { self.endProtection() }
            if state.finished && player.playback.isPlaying && self.mayAdvance {
                self.checkpoint(0)
                if player.busy { self.protectHandoff(); self.finishAfterSave = true }
                else if let next = self.queue.next(automatic: true) {
                    self.protectHandoff()
                    self.open(next, player: player, play: true)
                } else { self.endProtection() }
            } else if !state.isPlaying || Date().timeIntervalSince(self.lastSave) >= 5 ||
                        abs(state.position - player.playback.position) > 1 {
                self.checkpoint(state.finished ? 0 : state.position)
            }
        }.store(in: &subscriptions)
        player.$message.receive(on: DispatchQueue.main).sink { [weak self, weak player] message in
            guard let self, let player, !message.isEmpty, message == player.message, !player.busy else { return }
            if !player.connected, message == "Login removed" {
                // The shared sign-in screen only requests credential removal.
                self.defaults?.removeObject(forKey: ListeningQueue.key)
            }
            if !player.playback.isPlaying && !player.playback.isLoading {
                if self.transitioning && !player.playback.loaded { self.abandonTransition() }
                else if !self.transitioning { self.endProtection() }
            }
        }.store(in: &subscriptions)
    }

    private func restoreCatalog(_ player: OwnedPlayer) {
        guard let defaults, !transitioning, !player.busy else { return }
        let available = Set(player.songs.map(\.id))
        if player.client == nil {
            completeQueue = ListeningQueue.restore(from: defaults)
        } else { completeQueue = nil }
        guard let restored = ListeningQueue.restore(from: defaults, available: available) else { return }
        if player.selection == nil {
            queue = restored
            retryRestore(player)
        } else if player.selection?.id == restored.current {
            queue = restored
            warmNext(player)
        }
    }

    func reload(_ player: OwnedPlayer) {
        guard let id = player.selection?.id, !player.busy else { return }
        // Reload is the user's explicit discard choice after a revision conflict.
        if downloads[id]?.localEdits != nil { downloads[id]?.localEdits?.remove(player.profile.rawValue) }
        player.reload()
    }

    private func cacheRecord(_ record: LibraryRecord) {
        guard var asset = downloads[record.id], asset.record.id == record.id,
              !Reference.allCases.contains(where: {
                  (asset.record.presets[$0.rawValue]?.revision ?? 0) > (record.presets[$0.rawValue]?.revision ?? 0)
              }) else { return }
        var presets = record.presets
        for key in asset.localEdits ?? [] {
            if let local = asset.record.presets[key] { presets[key] = local }
        }
        asset.record = LibraryRecord(id: record.id, analysis: record.analysis, presets: presets, overrides: record.overrides)
        downloads[record.id] = asset
        let previous = recordWrite
        recordWrite = Task {
            await previous?.value
            guard downloads[record.id] != nil else { return }
            do { try await offline.write(asset) }
            catch { downloadMessage = "Could not update downloaded tuning." }
        }
    }

    func retryRestore(_ player: OwnedPlayer) {
        guard !transitioning, !player.busy, queue.current != nil else { return }
        restoringQueue = true
        restoreFailed = false
        open(queue, player: player, play: false)
    }

    private func abandonTransition() {
        restoreFailed = restoringQueue
        restoringQueue = false
        cancelStart()
        finishTransition()
    }

    func checkpoint(_ player: OwnedPlayer) {
        guard player.playback.loaded, player.selection?.id == queue.current else { return }
        checkpoint(player.playback.finished ? 0 : player.playback.position)
    }

    private func checkpoint(_ seconds: Double) {
        guard !transitioning, queue.current != nil else { return }
        lastSave = Date()
        var snapshot = queue
        if var full = completeQueue, full.current == queue.current {
            full.loop = queue.loop
            snapshot = full
        } else { completeQueue = nil }
        snapshot.elapsed = seconds
        if let defaults { snapshot.save(to: defaults) }
    }

    func edit(_ player: OwnedPlayer, _ change: (inout ListeningQueue) -> Void) {
        guard !transitioning else { return }
        let before = queue
        change(&queue)
        if let full = completeQueue {
            var updated = full
            if before.shuffled != queue.shuffled { updated.toggleShuffle() }
            if before.manual != queue.manual { updated.manual = queue.manual }
            completeQueue = updated
        }
        checkpoint(player)
        warmNext(player)
    }

    #if os(iOS)
    private var allowPreload = true
    #else
    private var allowPreload = false
    #endif

    func needsUpload(_ player: OwnedPlayer) -> Bool {
        guard let id = player.selection?.id else { return false }
        return player.client != nil && downloads[id]?.localEdits?.contains(player.profile.rawValue) == true
    }

    @discardableResult func saveActiveScope(_ player: OwnedPlayer) -> Task<Void, Never>? {
        if player.eqScope == .headphoneDefault {
            return player.saveHeadphoneDefault()
        }
        return save(player)
    }

    @discardableResult func save(_ player: OwnedPlayer) -> Task<Void, Never>? {
        guard let song = player.selection, var asset = downloads[song.id] else { return player.save() }
        let profile = player.profile
        guard let setting = player.setting, !player.busy else { return nil }
        if player.client != nil {
            guard let save = player.save() else { return nil }
            return Task {
                await save.value
                guard let record = player.record, record.id == song.id, !player.dirty,
                      record.presets[profile.rawValue]?.revision != setting.revision,
                      downloads[song.id] != nil else { return }
                downloads[song.id]?.localEdits?.remove(profile.rawValue)
                cacheRecord(record)
                await recordWrite?.value
                tune(player)
            }
        } else {
            asset.localEdits = (asset.localEdits ?? []).union([profile.rawValue])
            var presets = asset.record.presets
            var savedValues = player.values
            savedValues.gain = player.effectiveGain
            presets[profile.rawValue] = .init(values: savedValues, baseline: setting.baseline, revision: setting.revision, active: true, overridden: true)
            let updatedOverrides = Set(asset.record.activeOverrideKeys).union([profile.rawValue]).sorted()
            asset.record = LibraryRecord(id: song.id, analysis: asset.record.analysis, presets: presets, overrides: updatedOverrides)
            player.busy = true
            let previous = recordWrite
            let writeTask = Task {
                defer { player.busy = false }
                await previous?.value
                do {
                    try await offline.write(asset)
                    downloads[song.id] = asset
                    player.record = asset.record
                    player.applyResolvedEQ(syncScope: true)
                    player.message = "Saved on this iPhone"
                    if let pending = player.pendingProfile {
                        player.syncOutput(PhoneRoute.current().identity, active: pending, force: true)
                    }
                    tune(player)
                } catch { player.message = "Could not save on this iPhone." }
            }
            recordWrite = writeTask
            return writeTask
        }
    }

    @discardableResult func clearSongOverride(_ player: OwnedPlayer) -> Task<Void, Never>? {
        guard !player.busy else { return nil }
        let songID = player.selection?.id
        let profileKey = player.profile.rawValue
        var updatedAsset: OfflineLibrary.Asset?
        if let songID, var asset = downloads[songID] {
            asset.localEdits?.remove(profileKey)
            if let setting = asset.record.presets[profileKey] {
                var presets = asset.record.presets
                presets[profileKey] = .init(
                    values: setting.baseline,
                    baseline: setting.baseline,
                    revision: setting.revision,
                    active: false,
                    overridden: false
                )
                let updatedOverrides = asset.record.activeOverrideKeys.filter { $0 != profileKey }
                asset.record = LibraryRecord(
                    id: songID,
                    analysis: asset.record.analysis,
                    presets: presets,
                    overrides: updatedOverrides
                )
                if player.record?.id == songID {
                    player.record = asset.record
                }
            }
            downloads[songID] = asset
            updatedAsset = asset
        }
        let previousWrite = recordWrite
        let op = player.clearSongOverride()
        tune(player)
        guard op != nil || updatedAsset != nil else { return nil }
        let task = Task {
            await previousWrite?.value
            if let asset = updatedAsset {
                do {
                    try await offline.write(asset)
                } catch {
                    player.message = "Cleared locally — offline cache update failed"
                }
            }
            if let op { await op.value }
            tune(player)
        }
        if updatedAsset != nil { recordWrite = task }
        return task
    }

    @discardableResult func resetHeadphoneDefault(_ player: OwnedPlayer) -> Task<Void, Never>? {
        guard !player.busy else { return nil }
        let op = player.resetHeadphoneDefault()
        tune(player)
        guard let op else { return nil }
        return Task {
            await op.value
            tune(player)
        }
    }

    private func warmNext(_ player: OwnedPlayer) {
        guard allowPreload else { return }
        prefetch?.cancel()
        warmed = nil
        guard let id = queue.next(automatic: true)?.current, id != queue.current,
              let song = player.songs.first(where: { $0.id == id }) else { return }
        let saved = downloads[id]
        let client = player.client
        prefetch = Task(priority: .utility) {
            do {
                let ready: OfflineLibrary.Ready
                if let saved { ready = try await offline.ready(saved) }
                else if let client {
                    // The single speculative slot is separate from durable downloads.
                    try await preload.clear()
                    try Task.checkCancellation()
                    let asset = try await preload.fetch(song, client: client, ordinal: 0)
                    ready = try await preload.ready(asset)
                } else { return }
                if !Task.isCancelled { warmed = ready }
            } catch {
                // A miss falls back to the normal verified foreground open.
            }
        }
    }

    func skip(_ player: OwnedPlayer, back: Bool) {
        let seconds = restartPending ? 0 : player.playback.position
        guard let target = back ? queue.previous(seconds: seconds) : queue.next() else { return }
        open(target, player: player, play: player.playback.isPlaying)
    }

    func choose(_ song: OwnedSong, player: OwnedPlayer, play: Bool = true,
                context: ListeningQueue.Context = .all, shuffle: Bool? = nil, onlyDownloaded: Bool = false) {
        completeQueue = nil
        let filterOffline = context == .offline || onlyDownloaded
        let effectiveContext: ListeningQueue.Context = filterOffline ? .offline : context
        var next = queue
        var candidates = player.songs.filter { item in
            effectiveContext.contains(item) && (!filterOffline || downloads[item.id] != nil)
        }
        if case .album = effectiveContext {
            candidates = AlbumGrouping.sortAlbumTracks(candidates)
        }
        next.start(candidates.map(\.id), at: song.id,
                   context: effectiveContext, shuffle: shuffle ?? queue.shuffled)
        if shuffle == nil, player.selection == song, player.playback.loaded, !transitioning {
            queue = next
            checkpoint(player)
            warmNext(player)
            if play && !player.playback.isPlaying { toggle(player) }
        } else { open(next, player: player, play: play) }
    }

    func open(_ target: ListeningQueue, player: OwnedPlayer, play: Bool = true) {
        guard !transitioning, !player.busy, player.pendingProfile == nil,
              let song = player.songs.first(where: { $0.id == target.current }) else {
            if !transitioning { endProtection() }
            return
        }
        if player.selection == song && player.playback.loaded {
            queue = target
            restartPending = true
            awaitingRestart = play
            seek(target.elapsed, player: player, optimisticUpdate: false)
            if play {
                if !player.playback.isPlaying { player.willPlay?() }
                mayAdvance = true
                transport?.send(.setPlaying(true))
            }
            checkpoint(target.elapsed)
            warmNext(player)
            return
        }
        let ready = warmed?.asset.song.id == song.id ? warmed : nil
        let saved = downloads[song.id]
        guard ready != nil || saved != nil || player.client != nil else {
            endProtection()
            player.message = "Track not downloaded. Reconnect to Library."
            return
        }
        restartPending = false
        refresh?.cancel()
        prefetch?.cancel()
        keepDraft(player)
        pause(player)
        if play { protectHandoff() } else { endProtection() }
        pending = target
        transitioning = true
        intent.select(song.id, play: play)
        if ready != nil || saved != nil {
            openAsset(song, player: player, ready: ready, saved: saved)
        } else {
            // Keep the old paused decoder usable if a foreground request fails.
            player.choose(song)
        }
    }

    private func finishTransition() {
        pending = nil
        transitioning = false
    }

    // The underlying download may still commit. Keep its target until decoder
    // readiness, but revoke autoplay immediately on expiration.
    func expireHandoff() {
        if transitioning || finishAfterSave { cancelStart() }
        else { endProtection() }
    }

    private func protectHandoff() {
        #if os(iOS)
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Library handoff") { [weak self] in
            MainActor.assumeIsolated { self?.expireHandoff() }
        }
        #endif
    }

    private func endProtection() {
        #if os(iOS)
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        #endif
    }
    func cancelStart() {
        awaitingRestart = false
        endProtection()
        intent.cancel()
        mayAdvance = false
        finishAfterSave = false
    }

    func poll(_ player: OwnedPlayer) {
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--qa-b2") { return }
        #endif
        probe(player)
        guard !transitioning, !original, player.selection != nil, refresh == nil else { return }
        if let id = player.selection?.id, downloads[id]?.localEdits?.isEmpty == false { return }
        refresh = Task { [weak self] in
            await player.poll()
            self?.refresh = nil
        }
    }

    func toggle(_ player: OwnedPlayer) {
        if player.playback.isPlaying { cancelStart(); pause(player); return }
        guard !transitioning, !player.busy, player.pendingProfile == nil, player.playback.loaded else { return }
        // Reloading a paused track at zero would replace the user's dry comparison.
        if original || local != nil, let transport {
            player.willPlay?()
            transport.send(.setPlaying(true))
        } else { player.toggle() }
        mayAdvance = true
    }

    func endComparison(_ player: OwnedPlayer) {
        guard original else { return }
        original = false
        HeadphoneProfileCache(defaults).saveEnhancementOn(true)
        tune(player)
    }

    private func prepared(_ player: OwnedPlayer, state: PhonePlayback) {
        if let pending, pending.current == player.selection?.id {
            queue = pending
            restoringQueue = false
            restoreFailed = false
            finishTransition()
            let seconds = pending.elapsed < state.duration ? pending.elapsed : 0
            if seconds > 0 { (player.transport ?? local)?.send(.seek(seconds)) }
            checkpoint(seconds)
            warmNext(player)
        }
        // Acquire the newly opened, still idle queue once, preserving the user's persisted On/Off state.
        if player.transport != nil, let local {
            local.send(.close)
            self.local = nil
        }
        transport = local ?? player.yieldToStream()
        tune(player)
        if let pending = player.pendingProfile, !player.dirty {
            cancelStart()
            player.syncOutput(PhoneRoute.current().identity, active: pending, force: true)
            player.message = "Output changed. Tap Play to resume."
            return
        }
        guard intent.claim(player.selection?.id), player.pendingProfile == nil else { endProtection(); return }
        player.willPlay?()
        mayAdvance = true
        transport?.send(.setPlaying(true))
    }

    func compare(_ player: OwnedPlayer) {
        guard !player.busy else { return }
        refresh?.cancel()
        original.toggle()
        HeadphoneProfileCache(defaults).saveEnhancementOn(!original)
        tune(player)
    }
}
#endif

/// The context cursor stays put while manual inserts play. Occurrences have
/// separate identities so two copies of the same song can be moved independently.
struct ListeningQueue: Codable, Equatable {
    enum Context: Codable, Equatable {
        case all, offline, album(String, String), artist(String), playlist(String, String)
    }
    enum Loop: String, Codable {
        case off, all, one
        var next: Self { self == .off ? .all : self == .all ? .one : .off }
    }
    struct Entry: Identifiable, Codable, Equatable {
        let id: UUID
        let song: String
        init(_ song: String) { id = UUID(); self.song = song }
    }
    private(set) var context = Context.all
    private(set) var original: [String] = []
    private(set) var order: [String] = []
    private(set) var shuffled = false
    private var cursor = 0
    private var inserts: [Entry] = []
    private struct History: Codable, Equatable {
        let anchor: String
        var entries: [Entry]
    }
    private var history: History?
    var manual: [Entry] = []
    var loop = Loop.off
    var elapsed = 0.0
    var current: String? { inserts.last?.song ?? (order.indices.contains(cursor) ? order[cursor] : nil) }
    var upcoming: [String] {
        let rest = Array(order.dropFirst(cursor + 1))
        return loop == .all ? rest + order.prefix(cursor + 1) : rest
    }

    mutating func start(_ ids: [String], at song: String, context: Context, shuffle: Bool) {
        guard let index = ids.firstIndex(of: song) else { return }
        start(ids, atIndex: index, context: context, shuffle: shuffle)
    }

    mutating func start(_ ids: [String], atIndex index: Int, context: Context, shuffle: Bool) {
        guard ids.indices.contains(index) else { return }
        self.context = context
        original = ids
        order = ids
        cursor = index
        elapsed = 0
        inserts.removeAll()
        history = nil
        shuffled = false
        if shuffle { toggleShuffle() }
    }

    mutating func toggleShuffle() {
        guard order.indices.contains(cursor) else { return }
        let anchor = order[cursor]
        history = nil
        shuffled.toggle()
        if shuffled {
            // Swift's shuffle uses Fisher-Yates. Pin one occurrence of the context anchor outside the draw.
            var remaining = original
            if let anchorIdx = remaining.firstIndex(of: anchor) {
                remaining.remove(at: anchorIdx)
            }
            order = [anchor] + remaining.shuffled()
            cursor = 0
        } else {
            order = original
            cursor = original.firstIndex(of: anchor) ?? 0
        }
    }

    mutating func enqueue(_ song: String, first: Bool) {
        manual.insert(Entry(song), at: first ? 0 : manual.count)
    }

    mutating func jump(_ entry: Entry) {
        guard order.indices.contains(cursor), let index = manual.firstIndex(of: entry) else { return }
        manual.removeFirst(index + 1)
        inserts.append(entry)
        elapsed = 0
    }

    mutating func jump(_ id: String) {
        guard let index = order.firstIndex(of: id) else { return }
        cursor = index
        history = nil
        inserts.removeAll()
        elapsed = 0
    }

    /// Jumps to a specific 0-based offset inside `upcoming`, safe even when playlists repeat tracks.
    mutating func jump(upcomingOffset: Int) {
        guard order.indices.contains(cursor), upcomingOffset >= 0 else { return }
        let restCount = order.count - (cursor + 1)
        let target: Int
        if upcomingOffset < restCount {
            target = cursor + 1 + upcomingOffset
        } else if loop == .all {
            let wrap = upcomingOffset - restCount
            guard wrap <= cursor else { return }
            target = wrap
        } else { return }
        cursor = target
        history = nil
        inserts.removeAll()
        elapsed = 0
    }

    /// Repeat One applies at natural completion. Explicit Next escapes the loop.
    func next(automatic: Bool = false) -> Self? {
        guard order.indices.contains(cursor), current != nil else { return nil }
        var result = self
        result.elapsed = 0
        if automatic && loop == .one { return result }
        if let entry = manual.first { result.jump(entry) }
        else if cursor + 1 < order.count || loop == .all {
            result.history = inserts.isEmpty ? nil : History(anchor: order[cursor], entries: inserts)
            result.inserts.removeAll()
            result.cursor = (cursor + 1) % order.count
        } else { return nil }
        return result
    }

    func previous(seconds: Double) -> Self {
        var result = self
        result.elapsed = 0
        guard seconds <= 3, current != nil else { return result }
        if let entry = result.inserts.popLast() { result.manual.insert(entry, at: 0) }
        else if let history, let index = order.firstIndex(of: history.anchor), !history.entries.isEmpty {
            result.cursor = index
            result.inserts = history.entries
            result.history = nil
        }
        else if cursor > 0 { result.cursor -= 1 }
        else if loop == .all { result.cursor = order.count - 1 }
        return result
    }

    mutating func restrict(to available: Set<String>) {
        guard order.indices.contains(cursor) else { return }
        // Keep the insert anchor until its manual items finish, even if its
        // file was removed. It must not turn into a different album's track.
        let anchor = order[cursor]
        let retained = available.union([anchor])
        manual.removeAll { !available.contains($0.song) }
        inserts.removeAll { !available.contains($0.song) }
        history?.entries.removeAll { !available.contains($0.song) }
        if let history, !retained.contains(history.anchor) { self.history = nil }
        original.removeAll { !retained.contains($0) }
        order.removeAll { !retained.contains($0) }
        cursor = order.firstIndex(of: anchor) ?? 0
    }

    static let key = "AEQ.library.queue.v1"
    func save(to defaults: UserDefaults) {
        guard current != nil, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    static func restore(from defaults: UserDefaults, available: Set<String>? = nil) -> Self? {
        guard let data = defaults.data(forKey: key),
              var saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.order.indices.contains(saved.cursor),
              let song = saved.current, available?.contains(song) != false,
              saved.elapsed >= 0, saved.elapsed.isFinite,
              saved.original.count == saved.order.count,
              saved.original.sorted() == saved.order.sorted() else { return nil }
        guard let available else { return saved }
        let anchor = saved.order[saved.cursor]
        saved.history?.entries.removeAll { !available.contains($0.song) }
        saved.original.removeAll { !available.contains($0) }
        saved.order.removeAll { !available.contains($0) }
        saved.manual.removeAll { !available.contains($0.song) }
        saved.inserts.removeAll { !available.contains($0.song) }
        guard let index = saved.order.firstIndex(of: anchor) else { return nil }
        saved.cursor = index
        return saved
    }
}
#if os(iOS) || LIBRARY_TEST
import CryptoKit
import CoreGraphics

/// A manifest is the commit point. Partial downloads never appear in the catalog.
actor OfflineLibrary {
    struct Asset: Codable, Sendable {
        let song: OwnedSong
        var record: LibraryRecord
        var localEdits: Set<String>? = nil
        let bytes: Int64
        let ordinal: Int
        var filename: String { song.id + "." + (song.ext == "alac" ? "m4a" : song.ext) }
        var valid: Bool {
            song.valid && record.id == song.id && bytes > 0 && Reference.allCases.allSatisfy { profile in
                guard let setting = record.presets[profile.rawValue], setting.revision >= 0 else { return false }
                return [setting.values, setting.baseline].allSatisfy {
                    $0.tone(profile).valid && (-24...0).contains($0.gain)
                }
            }
        }
    }

    struct Ready: Sendable {
        let asset: Asset
        let audio: URL
        let cover: CGImage?
    }
    nonisolated let root: URL
    private let files = FileManager.default
    private var verified: [URL: Date] = [:]
    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("AEQOffline", isDirectory: true)) {
        self.root = root
    }

    private func prepare() throws {
        var folder = root
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        #if os(iOS)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                ofItemAtPath: folder.path)
        #endif
    }

    func catalog() throws -> [Asset] {
        guard files.fileExists(atPath: root.path) else { return [] }
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> Asset? in
                guard let data = try? Data(contentsOf: url),
                      let asset = try? JSONDecoder().decode(Asset.self, from: data), asset.valid,
                      url.lastPathComponent == asset.song.id + ".json",
                      files.fileExists(atPath: root.appendingPathComponent(asset.filename).path) else { return nil }
                return asset
            }.sorted { $0.ordinal < $1.ordinal }
    }

    func cover(_ id: String) -> CGImage? {
        guard id.count == 64, id.allSatisfy(\.isHexDigit),
              let data = try? Data(contentsOf: root.appendingPathComponent(id + ".jpg")) else { return nil }
        return CoverCache.decode(data)
    }

    func ready(_ asset: Asset) throws -> Ready {
        guard asset.valid else { throw LibraryClient.Failure.invalid }
        let url = root.appendingPathComponent(asset.filename)
        let info = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let date = info.contentModificationDate, info.fileSize == Int(asset.bytes) else {
            throw LibraryClient.Failure.invalid
        }
        if verified[url] != date {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            var hash = SHA256()
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == asset.song.id else {
                throw LibraryClient.Failure.invalid
            }
            verified[url] = date
        }
        return Ready(asset: asset, audio: url, cover: cover(asset.song.id))
    }

    func fetch(_ song: OwnedSong, client: LibraryClient, ordinal: Int) async throws -> Asset {
        guard song.valid else { throw LibraryClient.Failure.invalid }
        try prepare()
        let stage = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: stage) }
        // LibraryClient streams SHA-256 verification before returning the URL.
        let audio = try await client.download(song, into: stage)
        let art = try? await client.artwork(song)
        let record = try await client.record(song)
        try Task.checkCancellation()
        let size = try audio.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let asset = Asset(song: song, record: record, bytes: Int64(size.fileSize ?? 0), ordinal: ordinal)
        guard asset.valid else { throw LibraryClient.Failure.invalid }
        let destination = root.appendingPathComponent(asset.filename)
        if files.fileExists(atPath: destination.path) { _ = try files.replaceItemAt(destination, withItemAt: audio) }
        else { try files.moveItem(at: audio, to: destination) }
        verified[destination] = size.contentModificationDate
        do {
            if let art, CoverCache.decode(art) != nil {
                try art.write(to: root.appendingPathComponent(song.id + ".jpg"), options: .atomic)
            }
            try write(asset)
            return asset
        } catch {
            try? remove(asset)
            throw error
        }
    }

    func write(_ asset: Asset) throws {
        guard asset.valid, files.fileExists(atPath: root.appendingPathComponent(asset.filename).path) else { throw LibraryClient.Failure.invalid }
        try JSONEncoder().encode(asset).write(to: root.appendingPathComponent(asset.song.id + ".json"), options: .atomic)
    }

    func remove(_ asset: Asset) throws {
        guard asset.song.valid else { throw LibraryClient.Failure.invalid }
        for name in [asset.song.id + ".json", asset.filename, asset.song.id + ".jpg"] {
            let url = root.appendingPathComponent(name)
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            verified[url] = nil
        }
    }

    func clear() throws {
        if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
        verified.removeAll()
    }

    // MARK: - Offline Playlist Cache

    private var playlistsURL: URL { root.appendingPathComponent("playlists.json") }

    func loadPlaylists() -> [LibraryPlaylist] {
        guard let data = try? Data(contentsOf: playlistsURL),
              let decoded = try? JSONDecoder().decode([LibraryPlaylist].self, from: data) else { return [] }
        return decoded.filter(\.valid)
    }

    func savePlaylists(_ playlists: [LibraryPlaylist]) throws {
        try prepare()
        let clean = playlists.filter(\.valid)
        try JSONEncoder().encode(clean).write(to: playlistsURL, options: .atomic)
    }

    func clearPlaylists() throws {
        if files.fileExists(atPath: playlistsURL.path) {
            try files.removeItem(at: playlistsURL)
        }
    }
}
#endif
