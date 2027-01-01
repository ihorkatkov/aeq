import Foundation

/// A session-scoped public identifier. URLs and local paths never cross the wire.
struct LibrarySong: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let album: String
}

struct SongMetadata: Codable, Sendable {
    let rate: Double
    let frames: Int64
    var duration: Double { Double(frames) / rate }
    var blockDuration: Double { ceil(rate / 4) / rate }
    var valid: Bool { (8000...192000).contains(rate) && frames > 0 && duration <= 864000 }
}
