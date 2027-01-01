import CryptoKit
import Foundation

import LocalAuthentication
import Security
import Network

struct LibraryLogin: Sendable {
    static let loopback = "http://127.0.0.1:47832"
    var account = "library"
    #if os(macOS)
    var localOrigin = Self.loopback
    var file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aeq-library/token")

    func local() -> (String, String)? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode == S_IFREG | 0o600, info.st_size <= 4096 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: 4097), data.count <= 4096,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let token = Self.trim(value)
        guard LibraryClient.validToken(token) else { return nil }
        return (localOrigin, token)
    }
    #endif

    static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func address(_ value: String) -> String {
        var result = trim(value)
        while result.last == "/" { result.removeLast() }
        if var components = URLComponents(string: result), components.scheme == "http",
           components.host?.lowercased() == "localhost" {
            components.host = "127.0.0.1"
            return components.string ?? result
        }
        return result
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.aeq.audio.library", kSecAttrAccount as String: account]
    }

    func store(address: String, token: String) -> Bool {
        guard let data = try? JSONEncoder().encode([Self.address(address), Self.trim(token)]) else { return false }
        var fields: [String: Any] = [kSecValueData as String: data]
        #if os(iOS)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        #endif
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(query.merging(fields) { _, v in v } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }

    func load() -> (String, String)? { read().pair }

    func read(interactive: Bool = false) -> (pair: (String, String)?, inaccessible: Bool) {
        var item: CFTypeRef?
        var q = query
        q[kSecReturnData as String] = true
        #if os(macOS)
        let context = LAContext()
        context.interactionNotAllowed = !interactive
        q[kSecUseAuthenticationContext as String] = context
        #endif
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let pair = try? JSONDecoder().decode([String].self, from: data), pair.count == 2 else { return (nil, status != errSecItemNotFound) }
        return ((Self.address(pair[0]), Self.trim(pair[1])), false)
    }

    func automatic() -> (pair: (String, String)?, inaccessible: Bool) {
        let (saved, inaccessible) = read()
        #if os(macOS)
        if saved == nil || saved?.0 == localOrigin {
            return (local() ?? saved, inaccessible)
        }
        #endif
        return (saved, inaccessible)
    }

    func forget() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

final class LibraryNetwork {
    private let monitor = NWPathMonitor()
    init(recover: @escaping @MainActor @Sendable () -> Void) {
        monitor.pathUpdateHandler = { path in
            if path.status == .satisfied { Task { @MainActor in recover() } }
        }
        monitor.start(queue: DispatchQueue(label: "AEQ.LibraryNetwork"))
    }
    deinit { monitor.cancel() }
}

struct OwnedSong: Codable, Identifiable, Equatable, Sendable {
    let id, title, artist, album, ext: String
    var lufs: Double? = nil, lra: Double? = nil
    var overrides: [String]? = nil
    var albumArtist: String? = nil
    var discNumber: Int? = nil
    var trackNumber: Int? = nil
    var valid: Bool {
        id.utf8.count == 64 && id.allSatisfy { $0.isHexDigit } &&
        ["mp3", "m4a", "wav", "flac", "alac"].contains(ext)
    }
}

/// Shared album & artist deduplication, dominant artist resolution, and disc/track ordering across Mac and iOS.
enum AlbumGrouping {
    /// Canonical Unicode NFC + collapsed single-space trimmed text so accent forms and spacing never split groups.
    static func canonicalText(_ value: String?) -> String {
        let nfc = (value ?? "").precomposedStringWithCanonicalMapping
        return nfc.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func trimmed(_ value: String?) -> String {
        canonicalText(value)
    }

    static func normalizedAlbum(_ album: String) -> String {
        canonicalText(album).lowercased()
    }

    static func normalizedArtist(_ artist: String) -> String {
        canonicalText(artist).lowercased()
    }

    private static let genericAlbumArtists: Set<String> = [
        "various artists", "various", "va", "v.a.", "v/a"
    ]

    /// Strip featured/guest credits (", Guest", "/ Guest", "; Guest", "feat. Guest", "(ft. Guest)") while
    /// preserving real duo/band names containing "&" (e.g. "Klara & Co.").
    static func primaryArtistName(from raw: String) -> String {
        var text = canonicalText(raw)
        guard !text.isEmpty else { return "" }

        // Strip trailing parenthetical / bracketed featuring credits.
        for pattern in [
            #"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\b[^\)\]]*[\)\]]\s*$"#,
            #"\s+(?:feat\.?|ft\.?|featuring|with)\s+.*$"#
        ] {
            if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let prefix = canonicalText(String(text[..<range.lowerBound]))
                if !prefix.isEmpty { text = prefix }
            }
        }

        // Split multi-credit delimiters (", ", " / ", "/", "; ") and keep the primary artist.
        for separator in [", ", " / ", "/", "; ", ";"] {
            if let idx = text.range(of: separator) {
                let head = canonicalText(String(text[..<idx.lowerBound]))
                if !head.isEmpty {
                    text = head
                    break
                }
            }
        }
        return text
    }

    /// Primary artist for the Artists tab: prefers non-generic `albumArtist` metadata (matching Apple Music),
    /// otherwise extracts the primary track artist stripped of featured/guest collaborations.
    static func primaryArtist(for song: OwnedSong) -> String {
        let explicit = canonicalText(song.albumArtist)
        if !explicit.isEmpty && !genericAlbumArtists.contains(explicit.lowercased()) {
            return explicit
        }
        return primaryArtistName(from: song.artist)
    }

    static func artistGroupKey(for song: OwnedSong) -> String {
        "artist:" + normalizedArtist(primaryArtist(for: song))
    }

    static func matchesArtist(song: OwnedSong, artist: String) -> Bool {
        let target = normalizedArtist(primaryArtistName(from: artist))
        let targetRaw = normalizedArtist(artist)
        let songPrimary = normalizedArtist(primaryArtist(for: song))
        return songPrimary == targetRaw || (!target.isEmpty && songPrimary == target)
    }

    /// Named albums collapse by NFC case-insensitive trimmed album title so guest/featured track artists
    /// never split a soundtrack or album into duplicates. Untagged blank albums stay scoped per primary artist.
    static func groupKey(for song: OwnedSong) -> String {
        let norm = normalizedAlbum(song.album)
        if !norm.isEmpty { return "album:" + norm }
        return "unknown:" + normalizedArtist(primaryArtist(for: song))
    }

    static func matchesAlbum(song: OwnedSong, title: String, artist: String) -> Bool {
        let targetAlbum = normalizedAlbum(title)
        let songAlbum = normalizedAlbum(song.album)
        if !targetAlbum.isEmpty {
            return songAlbum == targetAlbum
        }
        return songAlbum.isEmpty && matchesArtist(song: song, artist: artist)
    }

    static func displayTitle(for songs: [OwnedSong], fallback: String = "Unknown Album") -> String {
        for song in songs {
            let name = canonicalText(song.album)
            if !name.isEmpty { return name }
        }
        return fallback
    }

    private static func dominant(in values: [String]) -> (label: String, topCount: Int, distinctCount: Int, total: Int)? {
        var counts: [String: Int] = [:]
        var firstSeen: [String: (order: Int, variants: [String: Int])] = [:]
        var total = 0
        for raw in values {
            let clean = canonicalText(raw)
            guard !clean.isEmpty else { continue }
            let key = clean.lowercased()
            counts[key, default: 0] += 1
            if var entry = firstSeen[key] {
                entry.variants[clean, default: 0] += 1
                firstSeen[key] = entry
            } else {
                firstSeen[key] = (total, [clean: 1])
            }
            total += 1
        }
        guard total > 0 else { return nil }
        let winner = counts.max { a, b in
            if a.value != b.value { return a.value < b.value }
            return (firstSeen[a.key]?.order ?? 0) > (firstSeen[b.key]?.order ?? 0)
        }!
        let label = firstSeen[winner.key]?.variants.max { a, b in
            if a.value != b.value { return a.value < b.value }
            return a.key > b.key
        }?.key ?? winner.key
        return (label, winner.value, counts.count, total)
    }

    /// Canonical display name for a deduplicated artist group.
    static func displayPrimaryArtist(for songs: [OwnedSong], fallback: String = "Unknown Artist") -> String {
        if let result = dominant(in: songs.map(primaryArtist)) {
            return result.label
        }
        return fallback
    }

    /// Prefer explicit `albumArtist` metadata when present; otherwise pick the dominant track artist
    /// (or "Various Artists" when >2 distinct artists exist and none exceeds 40%).
    static func displayArtist(for songs: [OwnedSong], fallback: String = "") -> String {
        if let explicit = dominant(in: songs.compactMap(\.albumArtist)) {
            return explicit.label
        }
        if let tracks = dominant(in: songs.map(\.artist)) {
            if tracks.distinctCount > 2 && Double(tracks.topCount) / Double(tracks.total) <= 0.40 {
                return "Various Artists"
            }
            return tracks.label
        }
        return fallback
    }

    static func trackOrder(_ lhs: OwnedSong, _ rhs: OwnedSong) -> Bool {
        let lHasNum = lhs.trackNumber != nil || lhs.discNumber != nil
        let rHasNum = rhs.trackNumber != nil || rhs.discNumber != nil
        if lHasNum || rHasNum {
            let ld = lhs.discNumber ?? (lHasNum ? 1 : Int.max)
            let rd = rhs.discNumber ?? (rHasNum ? 1 : Int.max)
            if ld != rd { return ld < rd }
            let lt = lhs.trackNumber ?? Int.max
            let rt = rhs.trackNumber ?? Int.max
            if lt != rt { return lt < rt }
        }
        let cmp = lhs.title.localizedStandardCompare(rhs.title)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.id < rhs.id
    }

    static func sortAlbumTracks(_ songs: [OwnedSong]) -> [OwnedSong] {
        songs.sorted(by: trackOrder)
    }
}

struct LibraryValues: Codable, Equatable, Sendable {
    var bass = 0.0, presence = 0.0, air = 0.0, width = 1.0
    var crossfeed = 0.0, space = 0.0, boost = 0.0, gain = 0.0

    func tone(_ reference: Reference) -> PhoneTone {
        var tone = PhoneTone(preset: reference.index, bass: bass, presence: presence,
                             air: air, width: width, crossfeed: crossfeed)
        tone.space = space
        tone.boost = boost
        return tone
    }
}

struct LibraryRecord: Codable, Sendable {
    struct Setting: Codable, Sendable {
        let values, baseline: LibraryValues
        let revision: Int
        var active: Bool? = nil
        var overridden: Bool? = nil

        init(values: LibraryValues, baseline: LibraryValues, revision: Int,
             active: Bool? = nil, overridden: Bool? = nil) {
            self.values = values
            self.baseline = baseline
            self.revision = revision
            self.active = active
            self.overridden = overridden
        }

        /// Explicit override status from server (`active` / `overridden`), falling back to
        /// `recordOverrides` or legacy `revision > 0` only when the server omits explicit flags.
        func isOverrideActive(headphone: Reference, recordOverrides: [String]? = nil) -> Bool {
            if let explicit = active ?? overridden {
                return explicit
            }
            if let recordOverrides {
                return recordOverrides.contains(headphone.rawValue)
            }
            return revision > 0
        }
    }
    struct Analysis: Codable, Sendable {
        let lufs, truePeak: Double
        var lra: Double? = nil
    }
    let id: String
    let analysis: Analysis
    let presets: [String: Setting]
    var overrides: [String]? = nil

    init(id: String, analysis: Analysis, presets: [String: Setting], overrides: [String]? = nil) {
        self.id = id
        self.analysis = analysis
        self.presets = presets
        self.overrides = overrides
    }

    /// Active per-track override keys derived using the exact same predicate as EQ resolution
    /// (`active ?? overridden` takes precedence over the `overrides` array and legacy `revision > 0`).
    var activeOverrideKeys: [String] {
        Reference.allCases.compactMap { ref in
            guard let setting = presets[ref.rawValue],
                  setting.isOverrideActive(headphone: ref, recordOverrides: overrides) else { return nil }
            return ref.rawValue
        }.sorted()
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct LibraryClient: Sendable {
    enum Failure: Error { case configuration, emptyToken, malformedToken, transient, conflict, unavailable, invalid, unauthorized }
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    let covers = CoverCache()
    var localImporter: Bool { matchesImportOrigin(LibraryLogin.loopback) }
    func matchesImportOrigin(_ address: String) -> Bool {
        origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == address
    }
    private let origin: URL
    private let token: String

    static func validToken(_ token: String) -> Bool {
        (32...128).contains(token.utf8.count) &&
            token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
    }

    init(address: String, token: String) throws {
        let address = LibraryLogin.address(address)
        let token = LibraryLogin.trim(token)
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(host))
        else { throw Failure.configuration }
        guard !token.isEmpty else { throw Failure.emptyToken }
        guard Self.validToken(token)
        else { throw Failure.malformedToken }
        self.origin = url
        self.token = token
    }

    static func retryable(_ error: Error) -> Bool {
        if case Failure.transient = error { return true }
        return error is URLError
    }

    static func message(_ error: Error) -> String {
        switch error {
        case Failure.configuration: return "Invalid server URL. Use HTTPS or HTTP on localhost without a path."
        case Failure.emptyToken: return "Enter your library access token."
        case Failure.malformedToken: return "Invalid token format. Paste the 32–128 character token only."
        case Failure.unauthorized: return "Unauthorized (401). Replace the library access token."
        case Failure.conflict: return "Changed elsewhere. Reload before saving."
        case is DecodingError, Failure.invalid: return "Invalid library data. Check the server version."
        case Failure.transient: return "Server temporarily unavailable. Try again shortly."
        case Failure.unavailable: return "Library request failed. Check the server address and status."
        case is URLError: return "Server unreachable. Check the network and that the library server is running."
        default: return "Library unavailable. Check your connection and reload."
        }
    }

    private func request(_ path: String) -> URLRequest {
        let base = origin.appendingPathComponent("tracks")
        var req = URLRequest(url: path.isEmpty ? base : base.appendingPathComponent(path))
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return req
    }

    private func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return
        case 401: throw Failure.unauthorized
        case 409: throw Failure.conflict
        case 408, 429, 500...599: throw Failure.transient
        default: throw Failure.unavailable
        }
    }

    #if os(macOS)
    // An unrelated listener can occupy the port before launchd starts our server.
    // Ask for proof of token possession before sending the local file credential.
    func verifyLocalServer() async throws {
        guard origin.scheme == "http" else { return }
        let nonce = UUID().uuidString
        var probe = URLRequest(url: origin.appendingPathComponent("tracks"), timeoutInterval: 5)
        probe.setValue(nonce, forHTTPHeaderField: "X-AEQ-Challenge")
        let (_, response) = try await Self.session.data(for: probe)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        if http.statusCode != 401 { try check(response); throw Failure.invalid }
        guard let proof = http.value(forHTTPHeaderField: "X-AEQ-Proof"),
              let data = Data(base64Encoded: proof),
              HMAC<SHA256>.isValidAuthenticationCode(data, authenticating: Data(("AEQ-library:" + nonce).utf8),
                                                     using: SymmetricKey(data: Data(token.utf8)))
        else { throw Failure.unauthorized }
    }

    static func verifiedCatalog(_ pair: (String, String), login: LibraryLogin) async throws -> (LibraryClient, [OwnedSong]) {
        var api = try LibraryClient(address: pair.0, token: pair.1)
        do { try await api.verifyLocalServer() }
        catch Failure.unauthorized {
            guard pair.0 == login.localOrigin, let saved = login.load(),
                  saved.0 == pair.0, saved.1 != pair.1 else { throw Failure.unauthorized }
            api = try LibraryClient(address: saved.0, token: saved.1)
            try await api.verifyLocalServer()
        }
        try Task.checkCancellation()
        return (api, try await api.list())
    }

    func rotatedLocalClient(login: LibraryLogin) async throws -> LibraryClient? {
        guard origin.absoluteString == login.localOrigin, let pair = login.local(),
              token != pair.1 else { return nil }
        let client = try LibraryClient(address: pair.0, token: pair.1)
        do { try await client.verifyLocalServer() }
        catch Failure.unauthorized {
            // The file may be stale while the current saved login still works.
            try await verifyLocalServer()
            return nil
        }
        return client
    }
    #endif

    func list() async throws -> [OwnedSong] {
        var catalog = request("")
        catalog.timeoutInterval = 12
        let (data, response) = try await Self.session.data(for: catalog)
        try check(response)
        let songs = try JSONDecoder().decode([OwnedSong].self, from: data)
        guard songs.allSatisfy(\.valid) else { throw Failure.invalid }
        return songs
    }

    func record(_ song: OwnedSong, saving: (Reference, Int, LibraryValues)? = nil) async throws -> LibraryRecord {
        guard song.valid else { throw Failure.invalid }
        var req = request(song.id)
        if let (profile, revision, values) = saving {
            req = request(song.id + "/presets/" + profile.rawValue)
            req.httpMethod = "PATCH"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let encoded = try JSONEncoder().encode(values)
            var object = try JSONDecoder().decode([String: Double].self, from: encoded)
            object["revision"] = Double(revision)
            req.httpBody = try JSONEncoder().encode(object)
        }
        let (data, response) = try await Self.session.data(for: req)
        try check(response)
        let result = try JSONDecoder().decode(LibraryRecord.self, from: data)
        guard result.id == song.id else { throw Failure.invalid }
        for reference in Reference.allCases {
            guard let setting = result.presets[reference.rawValue], setting.revision >= 0,
                  [setting.baseline, setting.values].allSatisfy({
                      $0.tone(reference).valid && (-24...0).contains($0.gain)
                  }) else { throw Failure.invalid }
        }
        return result
    }

    func download(_ song: OwnedSong, into folder: URL) async throws -> URL {
        guard song.valid else { throw Failure.invalid }
        let ext = song.ext == "alac" ? "m4a" : song.ext
        let file = folder.appendingPathComponent(song.id).appendingPathExtension(ext)
        func matches(_ url: URL) throws -> Bool {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            var hash = SHA256()
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined() == song.id
        }
        let fs = FileManager.default
        if fs.fileExists(atPath: file.path), try matches(file) { return file }
        let (tmp, response) = try await Self.session.download(for: request(song.id + "/audio"))
        defer { try? fs.removeItem(at: tmp) }
        try check(response)
        guard try matches(tmp) else { throw Failure.invalid }
        try fs.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fs.fileExists(atPath: file.path) { try fs.removeItem(at: file) }
        try fs.moveItem(at: tmp, to: file)
        return file
    }
}

extension LibraryClient {
    func artwork(_ song: OwnedSong) async throws -> Data {
        guard song.valid else { throw Failure.invalid }
        let (file, response) = try await Self.session.download(for: request(song.id + "/artwork"))
        defer { try? FileManager.default.removeItem(at: file) }
        try check(response)
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 8 * 1024 * 1024 else { throw Failure.invalid }
        return try Data(contentsOf: file)
    }

}

#if os(macOS)
extension LibraryClient {
    func readRange(_ song: OwnedSong, start: Int64, completion: @escaping @Sendable (Data?, Int64) -> Void) -> URLSessionTask? {
        guard song.valid else { completion(nil, 0); return nil }
        var req = request(song.id + "/audio")
        req.timeoutInterval = 15
        req.setValue("bytes=\(start)-\(start + 524287)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = Self.session.downloadTask(with: req) { url, response, error in
            guard error == nil, let url, let http = response as? HTTPURLResponse, http.statusCode == 206,
                  let header = http.value(forHTTPHeaderField: "Content-Range"),
                  let total = header.split(separator: "/").last.flatMap({ Int64($0) }),
                  total > start, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size == min(524288, total - start),
                  let data = try? Data(contentsOf: url), data.count == size,
                  header == "bytes \(start)-\(start + Int64(data.count) - 1)/\(total)" else {
                completion(nil, 0)
                return
            }
            completion(data, total)
        }
        task.resume()
        return task
    }
}
#endif

import ImageIO

// A client owns its cache so switching accounts also drops private artwork.
final class CoverCache: @unchecked Sendable {
    private let images = NSCache<NSString, CGImage>()

    init() { images.totalCostLimit = 48 << 20 }

    func image(_ id: String) -> CGImage? { images.object(forKey: id as NSString) }

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 800
        ] as CFDictionary)
    }

    func insert(_ image: CGImage, for id: String) {
        images.setObject(image, forKey: id as NSString, cost: image.bytesPerRow * image.height)
    }
}

extension LibraryClient {
    func cover(_ song: OwnedSong) async throws -> CGImage {
        if let cached = covers.image(song.id) { return cached }
        let data = try await artwork(song)
        try Task.checkCancellation()
        guard let image = CoverCache.decode(data) else { throw Failure.invalid }
        covers.insert(image, for: song.id)
        return image
    }
}
