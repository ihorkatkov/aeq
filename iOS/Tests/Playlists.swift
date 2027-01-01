import Foundation
import SwiftUI

let ice = Color.blue
enum TestOutput {
    static var route = PhoneRoute(identity: "test", label: "Test", wired: true)
    static var starts: [PhoneTone] = []
    static func started(_ tone: PhoneTone, _ gain: Double) { starts.append(tone) }
}

@main
@MainActor
enum PlaylistChecks {
    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        let cacheDir = URL(fileURLWithPath: env["CACHE"]!)
        let folder = cacheDir.deletingLastPathComponent()
        let store = OfflineLibrary(root: folder.appendingPathComponent("persistent"))
        let preload = OfflineLibrary(root: folder.appendingPathComponent("preload"))
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        if CommandLine.arguments.contains("--offline") {
            let player = OwnedPlayer(cache: cacheDir)
            let session = LibrarySession(defaults: defaults)
            session.useStore(store, cache: preload)
            session.observe(player)
            session.start(player)
            try await wait { player.connected && !session.playlists.isEmpty }
            precondition(player.client == nil)
            precondition(!session.canMutatePlaylists(player))
            precondition(session.playlists.count == 1)
            let cached = session.playlists[0]
            precondition(cached.name == "Offline Ready Mix" && cached.trackIds.count == 3)
            let entries = session.playlistEntries(in: cached, player: player)
            precondition(entries.count == 3)
            // First two tracks were downloaded offline; third track was NOT downloaded.
            precondition(entries[0].playable && entries[1].playable && !entries[2].playable)

            // Mutations must fail cleanly while offline without mutating cached playlists.
            let blockedCreate = await session.createPlaylist(name: "Blocked", player: player)
            let blockedAdd = await session.addTracks([entries[0].song.id], to: cached.id, player: player)
            let blockedRemove = await session.removeTrack(at: 0, from: cached.id, player: player)
            let blockedReorder = await session.reorderPlaylist(id: cached.id, trackIds: cached.trackIds.reversed(), player: player)
            let blockedRename = await session.renamePlaylist(id: cached.id, name: "Nope", player: player)
            let blockedDelete = await session.deletePlaylist(id: cached.id, player: player)
            precondition(blockedCreate == nil && blockedAdd == nil && blockedRemove == nil &&
                         blockedReorder == nil && blockedRename == nil && blockedDelete == false)
            precondition(session.playlists == [cached])
            precondition(session.playlistMessage.contains("Offline"))

            // Playing a cached playlist offline queues only the downloaded playable tracks.
            session.playPlaylist(cached, startingAt: 0, player: player, shuffle: false)
            try await wait { player.playback.isPlaying && player.selection?.id == entries[0].song.id }
            precondition(session.queue.context == .playlist(cached.id, cached.name))
            precondition(session.queue.order == [entries[0].song.id, entries[1].song.id])
            session.skip(player, back: false)
            try await wait { player.selection?.id == entries[1].song.id && player.playback.isPlaying }
            session.shutdownLocal()
            print("PASS cold offline playlist cache readback, offline mutation guard and downloaded playlist playback")
            return
        }

        let url = env["URL"]!
        let token = env["TOKEN"]!
        let player = OwnedPlayer(cache: cacheDir)
        let session = LibrarySession(defaults: defaults)
        session.useStore(store, cache: preload)
        session.observe(player)
        player.connect(url, token, remember: false)
        try await wait { player.connected && player.songs.count == 3 }

        let s0 = player.songs[0], s1 = player.songs[1], s2 = player.songs[2]

        // 1. Direct PlaylistClient contract tests (CRUD, duplicates, 409 conflict, 401 unauthorized)
        let badClient = try PlaylistClient(address: url, token: String(repeating: "f", count: 48))
        do {
            _ = try await badClient.list()
            preconditionFailure("Expected unauthorized")
        } catch PlaylistClient.Failure.unauthorized {}

        let client = try PlaylistClient(address: url, token: token)
        let initialList = try await client.list()
        precondition(initialList.isEmpty)

        let created = try await client.create(name: "  Night Drive  ", trackIds: [s0.id, s1.id, s0.id])
        precondition(created.name == "Night Drive" && created.revision == 1)
        precondition(created.trackIds == [s0.id, s1.id, s0.id] && created.trackCount == 3)
        precondition(created.artworkTrackIds == [s0.id, s1.id])
        precondition(created.tracks?.count == 3 && created.tracks?[2].position == 2)

        let fetched = try await client.get(id: created.id)
        precondition(fetched == created)

        let renamed = try await client.patch(id: created.id, .init(expectedRevision: 1, name: "Late Night"))
        precondition(renamed.name == "Late Night" && renamed.revision == 2)

        // Stale revision returns 409 with current playlist payload
        do {
            _ = try await client.patch(id: created.id, .init(expectedRevision: 1, name: "Stale"))
            preconditionFailure("Expected 409 conflict")
        } catch PlaylistClient.Failure.conflict(let current) {
            precondition(current?.revision == 2 && current?.name == "Late Night")
        }

        // Remove 2nd occurrence of s0 specifically via removePositions: [2]
        let trimmed = try await client.patch(id: created.id, .init(expectedRevision: 2, removePositions: [2]))
        precondition(trimmed.revision == 3 && trimmed.trackIds == [s0.id, s1.id])

        // Reorder via trackIds replacement
        let reordered = try await client.patch(id: created.id, .init(expectedRevision: 3, trackIds: [s1.id, s0.id]))
        precondition(reordered.revision == 4 && reordered.trackIds == [s1.id, s0.id])

        // Delete with stale revision fails with 409; current revision succeeds
        do {
            try await client.delete(id: created.id, expectedRevision: 3)
            preconditionFailure("Expected delete 409 conflict")
        } catch PlaylistClient.Failure.conflict(let current) {
            precondition(current?.revision == 4)
        }
        try await client.delete(id: created.id, expectedRevision: 4)
        let afterDelete = try await client.list()
        precondition(afterDelete.isEmpty)
        print("PASS PlaylistClient CRUD, duplicate positions, 401 auth and 409 conflict contracts")

        // 2. LibrarySession sync, conflict handling, reorder, playback & offline cache persistence
        let pl = await session.createPlaylist(name: "Studio Flow", trackIds: [s0.id, s1.id], player: player)
        precondition(pl != nil && session.playlists.count == 1)
        let pid = pl!.id

        // Simulate external concurrent edit on server so local revision is stale
        _ = try await client.patch(id: pid, .init(expectedRevision: 1, name: "Offline Ready Mix"))
        // Additive addTracks auto-retries once against refreshed revision!
        let added = await session.addTracks([s2.id], to: pid, player: player)
        precondition(added?.name == "Offline Ready Mix" && added?.trackIds == [s0.id, s1.id, s2.id] && added?.revision == 3)

        // Reorder and verify
        let moved = await session.reorderPlaylist(id: pid, trackIds: [s0.id, s1.id, s2.id], player: player)
        precondition(moved?.revision == 4 && moved?.trackIds == [s0.id, s1.id, s2.id])

        // Full detail load populates tracks metadata (including duration & titles for offline un-downloaded rows)
        let detail = await session.loadPlaylistDetail(id: pid, player: player)
        precondition(detail?.tracks?.count == 3)

        // Play playlist and verify queue order, shuffle & repeat
        session.playPlaylist(detail!, startingAt: 1, player: player, shuffle: false)
        try await wait { player.playback.isPlaying && player.selection == s1 }
        precondition(session.queue.context == .playlist(pid, "Offline Ready Mix"))
        precondition(session.queue.order == [s0.id, s1.id, s2.id])
        session.edit(player) { $0.toggleShuffle() }
        precondition(session.queue.shuffled && session.queue.current == s1.id)
        session.edit(player) { $0.toggleShuffle() }
        precondition(!session.queue.shuffled && session.queue.order == [s0.id, s1.id, s2.id])

        // Download only first 2 tracks so offline phase can verify partial-download playlist playback
        session.download([s0, s1], player: player)
        try await wait { session.downloading.isEmpty && session.downloads.count == 2 }
        // Ensure playlists cache persisted on disk
        try await store.savePlaylists(session.playlists)
        let onDisk = await store.loadPlaylists()
        precondition(onDisk.count == 1 && onDisk[0].tracks?.count == 3)

        session.shutdownLocal()
        player.close(disconnect: true)
        print("PASS LibrarySession playlist sync, conflict retry, reorder, playback and offline cache write")
    }
}
