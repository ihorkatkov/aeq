import SwiftUI

let unsavedTint = Color(red: 0.96, green: 0.80, blue: 0.56)

// MARK: - PocketLibrary (B2 Cinema Stage Liquid Glass)

struct PocketLibrary: View {
    @ObservedObject var player: OwnedPlayer
    @ObservedObject var session: LibrarySession
    let route: PhoneRoute
    var streamActive = false
    var openStream: (() -> Void)? = nil
    var miniPlayer: AnyView = AnyView(EmptyView())

    @State private var query = ""
    @State private var showEQ = false
    @State private var showMoreEQ = false
    @State private var showSettings = false
    @State private var fineBand: String?
    @State private var activeBand: String?
    @State private var confirmDisconnect = false
    @State private var clearDownloads = false
    @State private var confirmReload = false
    @State private var forget = false
    @State private var queueEditing = false
    @State private var playerDragOffset: CGFloat = 0
    @State private var playlistPickerTarget: PlaylistAddTarget?
    @State private var pickerCreatingNew = false
    @State private var pickerNewName = ""
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var playlistEditing = false
    @State private var playlistRenameText = ""
    @State private var confirmDeletePlaylist: LibraryPlaylist?
    @State private var playlistToast: String?
    @AppStorage("AEQ.showActivity") private var showLiveActivity = true
    @EnvironmentObject private var activity: ActivityController
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PlaylistAddTarget: Identifiable {
        let id = UUID()
        let title: String
        let trackIds: [String]
    }

    private enum Filter: String, CaseIterable {
        case tracks = "Tracks"
        case albums = "Albums"
        case artists = "Artists"
        case playlists = "Playlists"

        var icon: String {
            switch self {
            case .tracks: return "music.note"
            case .albums: return "square.stack"
            case .artists: return "music.mic"
            case .playlists: return "music.note.list"
            }
        }
    }
    @State private var filter = Filter.tracks
    @State private var detail: ListeningQueue.Context?
    @State private var preserveDetailOnNextFilterChange = false
    @State private var showQueue = false
    @State private var cleared: [ListeningQueue.Entry] = []
    @State private var blindSession: BlindSource?
    @State private var pendingBlind = false

    private var enhanced: Bool { !session.original }

    private func ambientBackdrop(cornerRadius: CGFloat = 0) -> some View {
        let v = player.values
        let eqEnergy = abs(v.bass) + abs(v.presence) + abs(v.air) + v.space * 3.0 + v.boost * 3.0
        return B2AmbientBackdrop(
            cover: player.cover,
            seed: player.selection?.title ?? "Midnight Horizon",
            intensity: session.showingPlayer ? 1.0 : 0.90,
            enhanced: enhanced,
            eqEnergy: eqEnergy,
            cornerRadius: cornerRadius
        )
    }

    private var ambientBackdrop: some View {
        ambientBackdrop(cornerRadius: 0)
    }

    private var pageSpring: Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.34, dampingFraction: 0.88)
    }

    private var playerSpring: Animation {
        reduceMotion ? .easeInOut(duration: 0.20) : .spring(response: 0.42, dampingFraction: 0.88)
    }

    private var tabAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .snappy(duration: 0.28)
    }

    private func setShowingPlayer(_ show: Bool) {
        withAnimation(playerSpring) {
            session.showingPlayer = show
            if !show { playerDragOffset = 0 }
        }
    }

    private func presentAddToPlaylist(title: String, trackIds: [String]) {
        guard !trackIds.isEmpty else { return }
        pickerCreatingNew = false
        pickerNewName = ""
        session.clearPlaylistMessage()
        playlistPickerTarget = PlaylistAddTarget(title: title, trackIds: trackIds)
    }

    private func showToast(_ text: String) {
        withAnimation(pageSpring) { playlistToast = text }
    }

    private func formattedPlaylistDuration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        guard total > 0 else { return "" }
        if total < 60 { return "\(total) sec" }
        let mins = total / 60
        if mins < 60 { return "\(mins) min" }
        let hrs = mins / 60
        let rem = mins % 60
        return rem == 0 ? "\(hrs) hr" : "\(hrs) hr \(rem) min"
    }

    private func openArtist(for song: OwnedSong) {
        let primary = AlbumGrouping.primaryArtist(for: song)
        let matching = player.songs.filter { AlbumGrouping.matchesArtist(song: $0, artist: primary) }
        let canonical = AlbumGrouping.displayPrimaryArtist(for: matching, fallback: primary)
        guard !canonical.isEmpty else { return }
        if filter != .artists { preserveDetailOnNextFilterChange = true }
        withAnimation(playerSpring) {
            showSettings = false
            filter = .artists
            detail = .artist(canonical)
            session.showingPlayer = false
            playerDragOffset = 0
        }
    }

    var body: some View {
        Group {
            if !player.connected {
                ZStack {
                    ambientBackdrop
                    OwnedLibrary(active: route.load().reference, output: route.identity, player: player)
                        .opacity(player.restoring ? 0 : 1)
                        .disabled(player.restoring)
                        .overlay {
                            if player.restoring {
                                VStack(spacing: 16) {
                                    ProgressView("Opening Library…")
                                    Button("Cancel") { player.pauseRestore() }.buttonStyle(.bordered)
                                }
                            }
                        }
                }
                .transition(.opacity)
            } else {
                let playerExpanded = session.showingPlayer && player.selection != nil
                let overlayActive = playerExpanded || showSettings
                let hasMiniPlayer = streamActive || player.selection != nil
                ZStack {
                    ambientBackdrop

                    TabView(selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { tabFilter in
                            ZStack {
                                ambientBackdrop

                                catalog(for: tabFilter)
                                    .opacity(detail == nil ? 1 : 0.25)
                                    .scaleEffect(detail == nil || reduceMotion ? 1.0 : 0.97)
                                    .allowsHitTesting(detail == nil)

                                if let detail {
                                    if case .playlist(let playlistId, _) = detail {
                                        ZStack {
                                            ambientBackdrop
                                            playlistDetail(id: playlistId)
                                        }
                                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                                        .zIndex(1)
                                    } else if let first = orderedSongs(for: detail).first {
                                        ZStack {
                                            ambientBackdrop
                                            collection(detail, first: first)
                                        }
                                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                                        .zIndex(1)
                                    }
                                }

                                B2BottomDockScrim(height: hasMiniPlayer ? 204 : 124)
                                    .zIndex(2)
                            }
                            .animation(pageSpring, value: detail)
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                miniPlayer
                                    .opacity(overlayActive ? 0 : 1)
                                    .allowsHitTesting(!overlayActive)
                            }
                            .tabItem { Label(tabFilter.rawValue, systemImage: tabFilter.icon) }
                            .tag(tabFilter)
                        }
                    }
                    .tint(B2.champagne)
                    .animation(tabAnimation, value: filter)
                    .allowsHitTesting(!overlayActive)
                    .accessibilityHidden(overlayActive)

                    if overlayActive {
                        let dragProgress = playerExpanded ? min(1, max(0, playerDragOffset / 260)) : 0
                        Color.black
                            .opacity((1 - dragProgress) * 0.42)
                            .ignoresSafeArea(.all)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                            .zIndex(1.2)
                    }

                    if showSettings {
                        ZStack {
                            ambientBackdrop
                            settingsPage
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                        .zIndex(1.5)
                    }

                    if session.showingPlayer, let song = player.selection {
                        let dragCorner: CGFloat = playerDragOffset > 0.5 ? min(38, playerDragOffset * 0.25) : 0
                        ZStack {
                            ambientBackdrop(cornerRadius: dragCorner)
                            hero(song)
                        }
                        .scaleEffect(reduceMotion ? 1.0 : (1.0 - min(0.05, max(0, playerDragOffset) / 2400)))
                        .offset(y: max(0, playerDragOffset))
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .move(edge: .bottom).combined(with: .opacity)
                                )
                        )
                        .zIndex(2)
                    }

                    if let toast = playlistToast {
                        VStack {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(B2.champagne)
                                Text(toast)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .b2GlassCapsule(active: true, interactive: false)
                            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                            .padding(.top, 12)
                            Spacer()
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                        .zIndex(3)
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(2.2))
                            if playlistToast == toast {
                                withAnimation(pageSpring) { playlistToast = nil }
                            }
                        }
                    }
                }
                .animation(pageSpring, value: showSettings)
                .animation(playerSpring, value: session.showingPlayer)
                .animation(pageSpring, value: playlistToast)
            }
        }
        .animation(pageSpring, value: player.connected)
        .environmentObject(session)
        .onChange(of: filter) { _, next in
            if next == .playlists {
                session.triggerPlaylistRefresh(player)
            }
            if preserveDetailOnNextFilterChange {
                preserveDetailOnNextFilterChange = false
                return
            }
            playlistEditing = false
            withAnimation(pageSpring) { detail = nil }
        }
        .onChange(of: detail) { _, _ in
            playlistEditing = false
        }
        .confirmationDialog("Remove all downloaded music from this iPhone?", isPresented: $clearDownloads, titleVisibility: .visible) {
            Button("Clear downloads", role: .destructive) { session.removeDownload(nil, player: player) }
        }
        .confirmationDialog(
            "Delete \"\(confirmDeletePlaylist?.name ?? "Playlist")\"?",
            isPresented: Binding(get: { confirmDeletePlaylist != nil }, set: { if !$0 { confirmDeletePlaylist = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) {
                guard let target = confirmDeletePlaylist else { return }
                confirmDeletePlaylist = nil
                Task {
                    if await session.deletePlaylist(id: target.id, player: player) {
                        playlistEditing = false
                        if case .playlist(let openId, _) = detail, openId == target.id {
                            withAnimation(pageSpring) { detail = nil }
                        }
                        showToast("Deleted \"\(target.name)\"")
                    }
                }
            }
        } message: {
            Text("The tracks remain in your Library.")
        }
        .sheet(item: $playlistPickerTarget) { target in
            addToPlaylistSheet(target).environmentObject(session)
        }
        .sheet(isPresented: $showNewPlaylist) {
            newPlaylistSheet.environmentObject(session)
        }
        .sheet(isPresented: $showQueue, onDismiss: { cleared = []; queueEditing = false }) {
            queueSheet.environmentObject(session)
        }
        .sheet(isPresented: $showEQ, onDismiss: {
            activeBand = nil
            fineBand = nil
            if pendingBlind {
                pendingBlind = false
                blindSession = session.calibration(player)
            }
        }) {
            if let song = player.selection {
                eqSheet(song)
            }
        }
        .sheet(item: $blindSession) { BlindABView(source: $0) }
        .confirmationDialog("Reload the latest tuning and discard local edits?", isPresented: $confirmReload, titleVisibility: .visible) {
            Button("Reload", role: .destructive) {
                guard !player.busy else { return }
                session.pause(player)
                session.endComparison(player)
                session.removeDraft(player)
                session.reload(player)
            }
        }
        .onChange(of: player.selection?.id) { _, _ in
            showEQ = false
            fineBand = nil
            activeBand = nil
        }
        .onChange(of: session.showingPlayer) { _, showing in
            if !showing {
                showEQ = false
                if player.message == "Saved to library" { player.message = "" }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            let args = CommandLine.arguments
            if args.contains("--qa-b2") {
                if args.contains("library") { filter = .albums }
                if args.contains("tracks") { filter = .tracks }
                if args.contains("artists") { filter = .artists }
                if args.contains("playlists") { filter = .playlists }
                if args.contains("playlist-detail"), let first = session.playlists.first {
                    filter = .playlists
                    preserveDetailOnNextFilterChange = true
                    detail = .playlist(first.id, first.name)
                }
                if args.contains("add-playlist"), let first = player.songs.first {
                    filter = .playlists
                    playlistPickerTarget = PlaylistAddTarget(title: first.title, trackIds: [first.id])
                }
                if args.contains("settings") { showSettings = true }
                if args.contains("eq") { showEQ = true }
                if args.contains("queue") { showQueue = true }
                if args.contains("collapse-test") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        setShowingPlayer(true)
                        try? await Task.sleep(for: .milliseconds(420))
                        playerDragOffset = 140
                        try? await Task.sleep(for: .milliseconds(100))
                        setShowingPlayer(false)
                    }
                }
                return
            }
            if args.contains("--parity-eq") { showEQ = true }
            if args.contains("--queue-demo") {
                filter = .albums
                if args.contains("detail"), let song = player.selection {
                    detail = .album(AlbumGrouping.trimmed(song.album), AlbumGrouping.trimmed(song.albumArtist ?? song.artist))
                }
                if args.contains("queue") { showQueue = true }
            }
        }
        #endif
    }

    // MARK: - Status Banner

    @ViewBuilder private var status: some View {
        if !session.downloading.isEmpty {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(B2.champagne)
                Text("Downloading · \(session.downloading.count) remaining").font(.footnote)
                Spacer()
                Button("Cancel") { session.cancelDownloads() }
                    .font(.footnote.weight(.semibold)).foregroundStyle(B2.champagne)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .b2GlassCard(cornerRadius: 16, tintOpacity: 0.40)
        }
        if !session.offlineStatus.isEmpty {
            Text(session.offlineStatus)
                .font(.footnote.weight(.medium))
                .foregroundStyle(B2.champagne)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        if !session.downloadMessage.isEmpty {
            HStack {
                Text(session.downloadMessage).font(.footnote).foregroundStyle(B2.caution)
                if !session.interruptedDownloads.isEmpty {
                    Button("Resume") { session.download(session.interruptedDownloads, player: player) }
                        .font(.footnote.weight(.semibold)).foregroundStyle(B2.champagne)
                        .disabled(player.client == nil)
                }
            }
        }
        if session.restoreFailed {
            Button("Retry last queue") { session.retryRestore(player) }
                .font(.footnote.weight(.semibold)).foregroundStyle(B2.champagne)
                .disabled(player.busy)
        }
        if !session.playlistMessage.isEmpty {
            HStack(spacing: 8) {
                Text(session.playlistMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(B2.champagne)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button { session.clearPlaylistMessage() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(B2.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss playlist notice")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .b2GlassCard(cornerRadius: 14, tintOpacity: 0.36)
        }
        if player.busy || player.playback.isLoading || session.playlistBusy {
            ProgressView().controlSize(.small).tint(B2.champagne)
        }
        if !player.message.isEmpty {
            HStack(spacing: 8) {
                Text(player.message)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(B2.champagne)
                    .fixedSize(horizontal: false, vertical: true)
                if player.message == LibraryClient.message(LibraryClient.Failure.conflict) {
                    Button { confirmReload = true } label: {
                        Text("Reload").font(.footnote.weight(.semibold)).frame(minHeight: 36).contentShape(Rectangle())
                    }.disabled(player.busy)
                }
            }
        }
    }

    // MARK: - Library / Albums / Artists / Offline Browse

    private struct BrowseGroup: Identifiable {
        let id: String
        let lead: OwnedSong
        let songs: [OwnedSong]
        let title: String
        let subtitle: String
        let context: ListeningQueue.Context
    }

    private func orderedSongs(for context: ListeningQueue.Context) -> [OwnedSong] {
        let matched = player.songs.filter(context.contains)
        if case .album = context { return AlbumGrouping.sortAlbumTracks(matched) }
        return matched
    }

    private func title(_ song: OwnedSong, artist: Bool) -> String {
        if artist {
            let clean = AlbumGrouping.trimmed(song.artist)
            return clean.isEmpty ? "Unknown artist" : clean
        }
        let clean = AlbumGrouping.trimmed(song.album)
        return clean.isEmpty ? "Unknown album" : clean
    }

    private func browse(_ matches: [OwnedSong], for activeFilter: Filter) -> some View {
        let artists = activeFilter == .artists
        let grouped = Dictionary(grouping: player.songs) { song in
            artists ? AlbumGrouping.artistGroupKey(for: song) : AlbumGrouping.groupKey(for: song)
        }
        let visible = Set(matches.map(\.id))
        let items: [BrowseGroup] = grouped.compactMap { key, rawSongs in
            guard rawSongs.contains(where: { visible.contains($0.id) }) else { return nil }
            let songs = artists ? rawSongs : AlbumGrouping.sortAlbumTracks(rawSongs)
            guard let lead = songs.first else { return nil }
            if artists {
                let artistTitle = AlbumGrouping.displayPrimaryArtist(for: songs, fallback: "Unknown artist")
                let albumCount = Set(songs.map(AlbumGrouping.groupKey)).count
                return BrowseGroup(
                    id: key,
                    lead: lead,
                    songs: songs,
                    title: artistTitle,
                    subtitle: "\(songs.count) tracks · \(albumCount) " + (albumCount == 1 ? "album" : "albums"),
                    context: .artist(artistTitle == "Unknown artist" ? "" : artistTitle)
                )
            } else {
                let albumTitle = AlbumGrouping.displayTitle(for: songs, fallback: "Unknown album")
                let albumArtist = AlbumGrouping.displayArtist(for: songs, fallback: "Unknown artist")
                let rawAlbum = AlbumGrouping.trimmed(songs.first { !AlbumGrouping.trimmed($0.album).isEmpty }?.album)
                return BrowseGroup(
                    id: key,
                    lead: lead,
                    songs: songs,
                    title: albumTitle,
                    subtitle: albumArtist,
                    context: .album(rawAlbum, rawAlbum.isEmpty ? AlbumGrouping.primaryArtist(for: lead) : albumArtist)
                )
            }
        }.sorted { lhs, rhs in
            let cmp = lhs.title.localizedStandardCompare(rhs.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id < rhs.id
        }

        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: (artists || size.isAccessibilitySize) ? 1 : 2),
            spacing: (artists || size.isAccessibilitySize) ? 16 : 24
        ) {
            ForEach(items) { group in
                let song = group.lead
                Button {
                    withAnimation(pageSpring) { detail = group.context }
                } label: {
                    if artists {
                        HStack(spacing: 14) {
                            LibraryThumbnail(song: song, client: player.client, side: 54)
                                .clipShape(Circle())
                                .overlay(Circle().strokeBorder(B2.specularRim(), lineWidth: 0.9))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text(group.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(B2.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(B2.subdued)
                        }
                        .padding(12)
                        .b2GlassCard(cornerRadius: 20, tintOpacity: 0.32)
                    } else {
                        let albumSongs = group.songs
                        let downloadedCount = albumSongs.filter { session.downloads[$0.id] != nil }.count
                        let isDownloaded = !albumSongs.isEmpty && downloadedCount == albumSongs.count
                        let isDownloading = albumSongs.contains { session.downloading.contains($0.id) }
                        let isActiveAlbum = player.selection.map { active in albumSongs.contains { $0.id == active.id } } ?? false
                        VStack(alignment: .leading, spacing: 8) {
                            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                                GeometryReader { area in
                                    LibraryThumbnail(song: song, client: player.client, side: area.size.width, cornerRadius: 18)
                                        .shadow(color: .black.opacity(0.40), radius: 14, y: 8)
                                        .overlay(alignment: .topLeading) {
                                            if isActiveAlbum && player.playback.isPlaying {
                                                B2PlayingBars(meter: player.meter, active: true, height: 11)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 6)
                                                    .b2GlassCapsule(active: true, interactive: false)
                                                    .padding(8)
                                            }
                                        }
                                }
                            }
                            .overlay(alignment: .bottomTrailing) {
                                if isDownloaded {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(B2.ink, B2.champagne)
                                        .padding(6)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .padding(8)
                                        .accessibilityLabel("Downloaded")
                                } else if isDownloading {
                                    ZStack {
                                        Circle()
                                            .trim(from: 0, to: max(0.12, CGFloat(downloadedCount) / CGFloat(max(1, albumSongs.count))))
                                            .stroke(B2.champagne, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                            .rotationEffect(.degrees(-90))
                                            .frame(width: 22, height: 22)
                                        Image(systemName: "arrow.down")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(B2.champagne)
                                    }
                                    .padding(5)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .padding(8)
                                    .accessibilityLabel("Downloading album")
                                }
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isActiveAlbum ? B2.champagne : .white)
                                Text(group.subtitle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(B2.muted)
                            }
                            .padding(.horizontal, 2)
                        }
                        .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomTrailing) {
                    if !artists {
                        let albumSongs = group.songs
                        let isDownloaded = !albumSongs.isEmpty && albumSongs.allSatisfy { session.downloads[$0.id] != nil }
                        let isDownloading = albumSongs.contains { session.downloading.contains($0.id) }
                        if !isDownloaded && !isDownloading && player.client != nil && session.downloading.isEmpty {
                            Button {
                                session.download(albumSongs, player: player)
                            } label: {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.black.opacity(0.48))
                                    .padding(6)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 2)
                            .padding(.bottom, 44)
                            .accessibilityLabel("Download \(group.title)")
                        }
                    }
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private func collection(_ context: ListeningQueue.Context, first: OwnedSong) -> some View {
        let songs = orderedSongs(for: context)
        let artist: Bool = {
            if case .artist = context { return true }
            return false
        }()
        let collectionTitle = artist
            ? AlbumGrouping.displayPrimaryArtist(for: songs, fallback: "Unknown artist")
            : AlbumGrouping.displayTitle(for: songs, fallback: "Unknown album")
        let collectionArtist = artist ? "" : AlbumGrouping.displayArtist(for: songs, fallback: "Unknown artist")
        return VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(pageSpring) { detail = nil }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.footnote.weight(.bold))
                        Text(filter.rawValue).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .b2GlassCapsule()
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.top, 4)

            ScrollView {
                LazyVStack(spacing: 10) {
                    LibraryThumbnail(song: first, client: player.client, side: 216, cornerRadius: 22)
                        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                        .padding(.top, 8)
                        .padding(.bottom, 8)

                    Text(collectionTitle)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text((artist || collectionArtist.isEmpty ? "" : collectionArtist + " · ") + "\(songs.count) tracks")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(B2.muted)

                    HStack(spacing: 12) {
                        Button {
                            session.choose(first, player: player, context: context, shuffle: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(B2.ink)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(
                                    LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                    in: Capsule()
                                )
                                .shadow(color: B2.ivory.opacity(0.28), radius: 14, y: 4)
                        }
                        .buttonStyle(.plain)

                        Button {
                            let pick = songs.randomElement() ?? first
                            session.choose(pick, player: player, context: context, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .b2GlassCapsule()
                        }
                        .buttonStyle(.plain)

                        if !artist {
                            albumDownload(songs)
                            Button {
                                presentAddToPlaylist(title: collectionTitle, trackIds: songs.map(\.id))
                            } label: {
                                Image(systemName: "text.badge.plus")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .b2GlassCircle(size: 48)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add album to playlist")
                            .disabled(songs.isEmpty)
                        }
                    }
                    .disabled(blocked)
                    .padding(.vertical, 10)

                    status

                    LazyVStack(spacing: 2) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                            row(song, number: artist ? nil : index + 1)
                            if index < songs.count - 1 {
                                Divider().overlay(.white.opacity(0.08)).padding(.leading, artist ? 66 : 40)
                            }
                        }
                    }
                    .padding(8)
                    .b2GlassCard(cornerRadius: 22, tintOpacity: 0.34)
                }
                .padding(.bottom, 120)
            }
        }
        .padding(.horizontal, 18)
    }

    private func albumDownload(_ songs: [OwnedSong]) -> some View {
        let count = songs.filter { session.downloads[$0.id] != nil }.count
        let complete = !songs.isEmpty && count == songs.count
        let running = songs.contains { session.downloading.contains($0.id) }
        return Button {
            if running { session.cancelDownloads() } else { session.download(songs, player: player) }
        } label: {
            ZStack {
                if running {
                    Circle().trim(from: 0, to: max(0.05, CGFloat(count) / CGFloat(max(1, songs.count))))
                        .stroke(B2.champagne, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(5)
                    Image(systemName: "stop.fill").font(.caption).foregroundStyle(B2.champagne)
                } else {
                    Image(systemName: complete ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(complete ? B2.champagne : .white.opacity(0.92))
                }
            }
            .b2GlassCircle(size: 48, active: complete)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(complete ? "Downloaded" : running ? "Cancel download" : "Download Album")
        .disabled(complete || !running && (!session.downloading.isEmpty || player.client == nil))
    }

    private var blocked: Bool { player.busy || session.transitioning || player.pendingProfile != nil }

    @ViewBuilder private func actions(_ song: OwnedSong) -> some View {
        Button {
            presentAddToPlaylist(title: song.title, trackIds: [song.id])
        } label: {
            Label("Add to Playlist…", systemImage: "text.badge.plus")
        }
        if session.downloads[song.id] != nil {
            Button(role: .destructive) { session.removeDownload(song, player: player) } label: {
                Label("Remove download", systemImage: "minus.circle")
            }
        } else {
            Button { session.download([song], player: player) } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }.disabled(!session.downloading.isEmpty || player.client == nil)
        }
        Button { session.edit(player) { $0.enqueue(song.id, first: true) } } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button { session.edit(player) { $0.enqueue(song.id, first: false) } } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
    }

    private func catalog(for activeFilter: Filter) -> some View {
        let isPlaylists = activeFilter == .playlists
        let reflowHeader = size >= .xxLarge
        let matches = player.songs.filter {
            query.isEmpty || [$0.title, $0.artist, $0.album, $0.albumArtist ?? ""].joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
        let matchingPlaylists: [LibraryPlaylist] = isPlaylists
            ? session.playlists.filter { playlist in
                guard !query.isEmpty else { return true }
                if playlist.name.localizedCaseInsensitiveContains(query) { return true }
                return session.songs(in: playlist, player: player).contains { song in
                    [song.title, song.artist, song.album].joined(separator: " ").localizedCaseInsensitiveContains(query)
                }
            }
            : []

        let newPlaylistButton = Button {
            newPlaylistName = ""
            session.clearPlaylistMessage()
            showNewPlaylist = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                Text("New Playlist")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(session.canMutatePlaylists(player) ? B2.champagne : B2.subdued)
            .padding(.horizontal, 14)
            .frame(maxWidth: reflowHeader ? .infinity : nil, minHeight: 38)
            .b2GlassCapsule(active: session.canMutatePlaylists(player))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!session.canMutatePlaylists(player) || session.playlistBusy)
        .opacity(session.canMutatePlaylists(player) ? 1 : 0.52)
        .accessibilityLabel("New Playlist")
        .accessibilityHint(session.canMutatePlaylists(player) ? "Create a synced playlist" : "Reconnect to Library to create playlists")

        return VStack(spacing: 12) {
            // Top Library Chrome: clean title + optional frosted + New Playlist pill + circular Settings button
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text(isPlaylists ? "Playlists" : "Library")
                        .font(.title.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 6)
                    if isPlaylists && !reflowHeader {
                        newPlaylistButton
                    }
                    Button {
                        withAnimation(pageSpring) { showSettings = true }
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .b2GlassCircle(size: 38)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")
                }

                if isPlaylists && reflowHeader {
                    newPlaylistButton
                }
            }

            // Frosted Search Bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(B2.muted)
                TextField(
                    "Search",
                    text: $query,
                    prompt: Text(isPlaylists ? "Search playlists" : "Tracks, artists or albums").foregroundColor(B2.subdued)
                )
                .font(.subheadline)
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .accessibilityLabel(isPlaylists ? "Search playlists" : "Search library")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(B2.muted)
                    }.accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 15)
            .frame(minHeight: 42)
            .b2GlassCapsule(tintOpacity: 0.36, interactive: false)

            if isPlaylists && !session.canMutatePlaylists(player) {
                HStack(spacing: 7) {
                    Image(systemName: "icloud.slash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(B2.champagne)
                    Text("Offline · cached playlists playable, reconnect to edit")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(B2.muted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .b2GlassCard(cornerRadius: 14, tintOpacity: 0.34)
            }

            status

            if isPlaylists {
                if matchingPlaylists.isEmpty {
                    VStack(spacing: 14) {
                        Spacer(minLength: 32)
                        Image(systemName: "music.note.list")
                            .font(.system(size: 38, weight: .light))
                            .foregroundStyle(B2.champagne.opacity(0.85))
                        Text(query.isEmpty ? "No Playlists Yet" : "No Matching Playlists")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(
                            query.isEmpty
                                ? (session.canMutatePlaylists(player)
                                    ? "Create a playlist to group your lossless tracks and sync across Mac and iPhone."
                                    : "Connect to your Library server to sync playlists to this iPhone.")
                                : "Try another playlist name or track title."
                        )
                        .font(.subheadline)
                        .foregroundStyle(B2.muted)
                        .multilineTextAlignment(.center)
                        if query.isEmpty && session.canMutatePlaylists(player) {
                            Button {
                                newPlaylistName = ""
                                session.clearPlaylistMessage()
                                showNewPlaylist = true
                            } label: {
                                Label("New Playlist", systemImage: "plus")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(B2.ink)
                                    .padding(.horizontal, 22)
                                    .frame(minHeight: 46)
                                    .background(
                                        LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                        in: Capsule()
                                    )
                                    .shadow(color: B2.ivory.opacity(0.26), radius: 14, y: 4)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                } else {
                    ScrollView {
                        playlistsGrid(matchingPlaylists)
                    }
                    .refreshable { await session.refreshPlaylists(player) }
                    .scrollDismissesKeyboard(.immediately)
                    .contentMargins(.bottom, 120, for: .scrollContent)
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .black.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 54)
                        }
                    }
                }
            } else if matches.isEmpty {
                VStack(spacing: 12) {
                    Spacer(minLength: 32)
                    Image(systemName: "music.note.list")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(B2.champagne.opacity(0.8))
                    Text(query.isEmpty ? "No tracks yet" : "No results")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(query.isEmpty ? "Import tracks on your Library server, then reconnect." : "Try another title or artist.")
                        .font(.subheadline)
                        .foregroundStyle(B2.muted)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding(.horizontal, 20)
            } else {
                // Smooth scroll-edge bottom fade prevents sliver peeks behind Mini-Player & Tab Bar!
                ScrollView {
                    if activeFilter == .albums || activeFilter == .artists {
                        browse(matches, for: activeFilter)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(matches) { song in
                                row(song)
                            }
                        }
                        .padding(8)
                        .b2GlassCard(cornerRadius: 22, tintOpacity: 0.34, warmRim: enhanced)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .contentMargins(.bottom, 120, for: .scrollContent)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 54)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .confirmationDialog(
            player.dirty || session.hasDrafts ? "Disconnect and discard unsaved tuning?" : "Disconnect from Library?",
            isPresented: $confirmDisconnect,
            titleVisibility: .visible
        ) {
            Button(forget ? "Forget login & remove downloads" : "Disconnect", role: .destructive) {
                session.shutdownLocal()
                session.clearDrafts()
                if forget { session.forget(player) } else { player.close(disconnect: true) }
            }
        }
    }

    // MARK: - Playlists Grid, Detail View & Liquid Glass Sheets

    private func playlistCoverIds(for playlist: LibraryPlaylist) -> [String] {
        var result: [String] = []
        for id in playlist.artworkTrackIds where !result.contains(id) {
            result.append(id)
            if result.count == 4 { return result }
        }
        for id in playlist.trackIds where !result.contains(id) {
            result.append(id)
            if result.count == 4 { return result }
        }
        return result
    }

    private func playlistsGrid(_ items: [LibraryPlaylist]) -> some View {
        let songsById = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: size.isAccessibilitySize ? 1 : 2),
            spacing: size.isAccessibilitySize ? 18 : 24
        ) {
            ForEach(items) { playlist in
                let uniqueIds = Array(Set(playlist.trackIds))
                let downloadedCount = uniqueIds.filter { session.downloads[$0] != nil }.count
                let isDownloaded = !uniqueIds.isEmpty && downloadedCount == uniqueIds.count
                let isDownloading = uniqueIds.contains { session.downloading.contains($0) }
                let isActivePlaylist: Bool = {
                    if case .playlist(let activeId, _) = session.queue.context { return activeId == playlist.id }
                    return false
                }()
                let playlistSongs = session.songs(in: playlist, player: player)
                let durationText = formattedPlaylistDuration(playlist.totalDuration)
                let subtitle = "\(playlist.trackCount) " + (playlist.trackCount == 1 ? "track" : "tracks")
                    + (durationText.isEmpty ? "" : " · " + durationText)

                Button {
                    withAnimation(pageSpring) {
                        detail = .playlist(playlist.id, playlist.name)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                            GeometryReader { area in
                                B2PlaylistMosaic(
                                    trackIds: playlistCoverIds(for: playlist),
                                    songsById: songsById,
                                    client: player.client,
                                    side: area.size.width,
                                    cornerRadius: 18
                                )
                                .shadow(color: .black.opacity(0.42), radius: 14, y: 8)
                                .overlay(alignment: .topLeading) {
                                    if isActivePlaylist && player.playback.isPlaying {
                                        B2PlayingBars(meter: player.meter, active: true, height: 11)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 6)
                                            .b2GlassCapsule(active: true, interactive: false)
                                            .padding(8)
                                    }
                                }
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if isDownloaded {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(B2.ink, B2.champagne)
                                    .padding(6)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .padding(8)
                                    .accessibilityLabel("Playlist downloaded")
                            } else if isDownloading {
                                ZStack {
                                    Circle()
                                        .trim(from: 0, to: max(0.12, CGFloat(downloadedCount) / CGFloat(max(1, uniqueIds.count))))
                                        .stroke(B2.champagne, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                        .frame(width: 22, height: 22)
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(B2.champagne)
                                }
                                .padding(5)
                                .background(.ultraThinMaterial, in: Circle())
                                .padding(8)
                                .accessibilityLabel("Downloading playlist")
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isActivePlaylist ? B2.champagne : .white)
                            Text(subtitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(B2.muted)
                        }
                        .padding(.horizontal, 2)
                    }
                    .lineLimit(1)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottomTrailing) {
                    if !isDownloaded && !isDownloading && !playlistSongs.isEmpty && player.client != nil && session.downloading.isEmpty {
                        Button {
                            session.download(playlistSongs, player: player)
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.48))
                                .padding(6)
                                .background(.ultraThinMaterial, in: Circle())
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 2)
                        .padding(.bottom, 44)
                        .accessibilityLabel("Download \(playlist.name)")
                    }
                }
                .contextMenu {
                    if !playlistSongs.isEmpty {
                        Button {
                            session.playPlaylist(playlist, startingAt: 0, player: player, shuffle: false)
                        } label: { Label("Play", systemImage: "play.fill") }
                        Button {
                            session.playPlaylist(playlist, startingAt: 0, player: player, shuffle: true)
                        } label: { Label("Shuffle", systemImage: "shuffle") }
                        if !isDownloaded && player.client != nil {
                            Button {
                                session.download(playlistSongs, player: player)
                            } label: { Label("Download Playlist", systemImage: "arrow.down.circle") }
                            .disabled(!session.downloading.isEmpty)
                        }
                    }
                    if session.canMutatePlaylists(player) {
                        Button(role: .destructive) {
                            confirmDeletePlaylist = playlist
                        } label: { Label("Delete Playlist", systemImage: "trash") }
                    }
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private func playlistDetail(id: String) -> some View {
        let playlist = session.playlist(id: id)
        let entries = playlist.map { session.playlistEntries(in: $0, player: player) } ?? []
        let playableEntries = entries.filter(\.playable)
        let playlistSongs = entries.map(\.song)
        let songsById = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let canEdit = session.canMutatePlaylists(player)
        let isActivePlaylist: Bool = {
            if case .playlist(let activeId, _) = session.queue.context { return activeId == id }
            return false
        }()
        let durationText = playlist.map { formattedPlaylistDuration($0.totalDuration) } ?? ""
        let countText = "\(entries.count) " + (entries.count == 1 ? "track" : "tracks")
        let subtitleText = durationText.isEmpty ? countText : "\(countText) · \(durationText)"

        return VStack(spacing: 0) {
            // Top Navigation Chrome
            HStack(spacing: 10) {
                Button {
                    playlistEditing = false
                    withAnimation(pageSpring) { detail = nil }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.footnote.weight(.bold))
                        Text("Playlists").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .b2GlassCapsule()
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)

                Spacer()

                if let playlist {
                    if playlistEditing {
                        Button {
                            let trimmed = LibraryPlaylist.normalizedName(playlistRenameText)
                            playlistEditing = false
                            if !trimmed.isEmpty && trimmed != playlist.name && canEdit {
                                Task {
                                    if await session.renamePlaylist(id: playlist.id, name: trimmed, player: player) != nil {
                                        showToast("Renamed to \"\(trimmed)\"")
                                    }
                                }
                            }
                        } label: {
                            Text("Done")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(B2.ink)
                                .padding(.horizontal, 16)
                                .frame(height: 36)
                                .background(
                                    LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                    in: Capsule()
                                )
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Done editing playlist")
                    } else {
                        Menu {
                            if canEdit {
                                Button {
                                    playlistRenameText = playlist.name
                                    withAnimation(pageSpring) { playlistEditing = true }
                                } label: { Label("Edit Playlist", systemImage: "pencil") }
                            }
                            if !playableEntries.isEmpty {
                                Button {
                                    session.edit(player) { q in
                                        for entry in playableEntries { q.enqueue(entry.song.id, first: false) }
                                    }
                                    showToast("Added \(playableEntries.count) to Queue")
                                } label: { Label("Add to Queue", systemImage: "text.append") }
                            }
                            if canEdit {
                                Button(role: .destructive) {
                                    confirmDeletePlaylist = playlist
                                } label: { Label("Delete Playlist", systemImage: "trash") }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .b2GlassCircle(size: 38)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Playlist options")
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)

            if let playlist {
                List {
                    // Hero Section
                    VStack(spacing: 10) {
                        ZStack {
                            B2PlaylistMosaic(
                                trackIds: playlistCoverIds(for: playlist),
                                songsById: songsById,
                                client: player.client,
                                side: 216,
                                cornerRadius: 24
                            )
                            .scaleEffect(enhanced ? 1.20 : 1.06)
                            .blur(radius: enhanced ? 32 : 20)
                            .opacity(enhanced ? 0.68 : 0.24)
                            .allowsHitTesting(false)

                            B2PlaylistMosaic(
                                trackIds: playlistCoverIds(for: playlist),
                                songsById: songsById,
                                client: player.client,
                                side: 216,
                                cornerRadius: 22
                            )
                            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 6)

                        if playlistEditing && canEdit {
                            VStack(spacing: 10) {
                                HStack(spacing: 10) {
                                    TextField(
                                        "Playlist name",
                                        text: $playlistRenameText,
                                        prompt: Text("Playlist name").foregroundColor(B2.subdued)
                                    )
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                                    .submitLabel(.done)
                                    .onSubmit {
                                        let trimmed = LibraryPlaylist.normalizedName(playlistRenameText)
                                        if LibraryPlaylist.validName(trimmed) && trimmed != playlist.name {
                                            Task {
                                                if await session.renamePlaylist(id: playlist.id, name: trimmed, player: player) != nil {
                                                    showToast("Renamed to \"\(trimmed)\"")
                                                }
                                            }
                                        }
                                    }
                                    if !playlistRenameText.isEmpty {
                                        Button { playlistRenameText = "" } label: {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(B2.muted)
                                        }.buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .b2GlassCard(cornerRadius: 16, tintOpacity: 0.42, brightRim: true, warmRim: true)

                                HStack(spacing: 10) {
                                    Text("Drag tracks to reorder · tap − to remove")
                                        .font(.caption)
                                        .foregroundStyle(B2.muted)
                                    Spacer()
                                    Button(role: .destructive) {
                                        confirmDeletePlaylist = playlist
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color(red: 0.96, green: 0.48, blue: 0.46))
                                            .padding(.horizontal, 12)
                                            .frame(height: 32)
                                            .b2GlassCapsule()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 2)
                        } else {
                            Text(playlist.name)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)

                            Text(subtitleText)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(B2.muted)
                        }

                        if !canEdit {
                            HStack(spacing: 6) {
                                Image(systemName: "icloud.slash").font(.caption2).foregroundStyle(B2.champagne)
                                Text(
                                    playableEntries.count == entries.count
                                        ? "Offline · all tracks downloaded · reconnect to edit"
                                        : "Offline · \(playableEntries.count) of \(entries.count) downloaded · reconnect to edit"
                                )
                                .font(.caption.weight(.medium))
                                .foregroundStyle(B2.muted)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .b2GlassCapsule(interactive: false)
                        }

                        // Action Bar: Play, Shuffle, Download, Edit
                        HStack(spacing: 10) {
                            Button {
                                session.playPlaylist(playlist, startingAt: 0, player: player, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(B2.ink)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(
                                        LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                        in: Capsule()
                                    )
                                    .shadow(color: B2.ivory.opacity(0.28), radius: 14, y: 4)
                            }
                            .buttonStyle(.plain)
                            .disabled(blocked || playableEntries.isEmpty)
                            .opacity(playableEntries.isEmpty ? 0.45 : 1)

                            Button {
                                session.playPlaylist(playlist, startingAt: 0, player: player, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .b2GlassCapsule()
                            }
                            .buttonStyle(.plain)
                            .disabled(blocked || playableEntries.isEmpty)
                            .opacity(playableEntries.isEmpty ? 0.45 : 1)

                            albumDownload(playlistSongs)

                            Button {
                                if playlistEditing {
                                    let trimmed = LibraryPlaylist.normalizedName(playlistRenameText)
                                    withAnimation(pageSpring) { playlistEditing = false }
                                    if !trimmed.isEmpty && trimmed != playlist.name && canEdit {
                                        Task {
                                            if await session.renamePlaylist(id: playlist.id, name: trimmed, player: player) != nil {
                                                showToast("Renamed to \"\(trimmed)\"")
                                            }
                                        }
                                    }
                                } else {
                                    playlistRenameText = playlist.name
                                    withAnimation(pageSpring) { playlistEditing = true }
                                }
                            } label: {
                                Image(systemName: playlistEditing ? "checkmark" : "pencil")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(playlistEditing ? B2.champagne : (canEdit ? .white.opacity(0.92) : B2.subdued))
                                    .b2GlassCircle(size: 48, active: playlistEditing)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canEdit || session.playlistBusy)
                            .opacity(canEdit ? 1 : 0.45)
                            .accessibilityLabel(playlistEditing ? "Done editing playlist" : "Edit playlist")
                        }
                        .padding(.vertical, 8)

                        status
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 8, trailing: 18))

                    if entries.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "music.note")
                                .font(.title2.weight(.light))
                                .foregroundStyle(B2.champagne.opacity(0.8))
                            Text("This playlist is empty")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text("Tap … on any song or album to add tracks here.")
                                .font(.subheadline)
                                .foregroundStyle(B2.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 18)
                        .b2GlassCard(cornerRadius: 22, tintOpacity: 0.34)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 16, trailing: 18))
                    } else {
                        Section {
                            ForEach(entries) { entry in
                                playlistTrackRow(entry, playlist: playlist, isActivePlaylist: isActivePlaylist, canEdit: canEdit)
                                    .listRowBackground(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(
                                                (isActivePlaylist && player.selection == entry.song)
                                                    ? Color.white.opacity(0.11)
                                                    : Color(red: 0.10, green: 0.105, blue: 0.15).opacity(0.46)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                    .strokeBorder(
                                                        B2.specularRim(bright: false, warm: isActivePlaylist && player.selection == entry.song && enhanced),
                                                        lineWidth: 0.75
                                                    )
                                            )
                                            .padding(.horizontal, 18)
                                            .padding(.vertical, 2.5)
                                    )
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 4, leading: 24, bottom: 4, trailing: 24))
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        if canEdit && !playlistEditing {
                                            Button(role: .destructive) {
                                                Task {
                                                    _ = await session.removeTrack(at: entry.position, from: playlist.id, player: player)
                                                }
                                            } label: {
                                                Label("Remove", systemImage: "trash")
                                            }
                                        }
                                    }
                            }
                            .onMove { fromOffsets, toOffset in
                                guard canEdit else { return }
                                var reordered = playlist.trackIds
                                reordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
                                Task {
                                    _ = await session.reorderPlaylist(id: playlist.id, trackIds: reordered, player: player)
                                }
                            }
                            .onDelete { offsets in
                                guard canEdit, let first = offsets.first else { return }
                                Task {
                                    _ = await session.removeTrack(at: first, from: playlist.id, player: player)
                                }
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 112)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(playlistEditing && canEdit ? .active : .inactive))
                .task(id: id) {
                    _ = await session.loadPlaylistDetail(id: id, player: player)
                }
            } else {
                Spacer()
                Text("Playlist unavailable")
                    .font(.headline)
                    .foregroundStyle(B2.muted)
                Spacer()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if !playlistEditing && value.startLocation.x < 44 && value.translation.width > 72 && abs(value.translation.height) < 60 {
                        withAnimation(pageSpring) { detail = nil }
                    }
                }
        )
    }

    private func playlistTrackRow(
        _ entry: LibrarySession.PlaylistRowEntry,
        playlist: LibraryPlaylist,
        isActivePlaylist: Bool,
        canEdit: Bool
    ) -> some View {
        let song = entry.song
        let selected = isActivePlaylist && player.selection == song
        let duration = B2.durationLabel(for: song, fallback: selected ? player.playback.duration : entry.duration)
        let isDownloaded = session.downloads[song.id] != nil
        let isDownloading = session.downloading.contains(song.id)

        return HStack(spacing: 0) {
            Button {
                guard entry.playable else { return }
                if selected && player.playback.loaded {
                    setShowingPlayer(true)
                    if !player.playback.isPlaying { session.toggle(player) }
                } else if player.pendingProfile != nil {
                    setShowingPlayer(true)
                    player.message = "Save or discard your changes before switching tracks."
                } else {
                    session.playPlaylist(playlist, startingAt: entry.position, player: player, shuffle: false)
                }
            } label: {
                HStack(spacing: 12) {
                    LibraryThumbnail(song: song, client: player.client, side: 46, cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? B2.champagne : .white)
                        Text(song.artist)
                            .font(.caption)
                            .foregroundStyle(B2.muted)
                    }
                    .lineLimit(size.isAccessibilitySize ? 2 : 1)

                    Spacer(minLength: 6)

                    if isDownloading {
                        ProgressView().controlSize(.mini).tint(B2.champagne)
                    } else if !entry.playable {
                        Image(systemName: "icloud.slash")
                            .font(.caption)
                            .foregroundStyle(B2.subdued)
                            .accessibilityLabel("Unavailable offline")
                    } else if isDownloaded && !(selected && player.playback.isPlaying) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(B2.champagne.opacity(0.92))
                            .accessibilityLabel("Downloaded")
                    }
                    if selected && player.playback.isPlaying {
                        B2PlayingBars(meter: player.meter, active: true, height: 13)
                    }
                    if let duration {
                        Text(duration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(selected ? B2.champagne : B2.subdued)
                            .fixedSize()
                    }
                }
                .padding(.vertical, 6)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.busy || !entry.playable || playlistEditing)
            .opacity(entry.playable ? 1 : 0.48)

            if !playlistEditing {
                Menu {
                    if canEdit {
                        Button(role: .destructive) {
                            Task {
                                _ = await session.removeTrack(at: entry.position, from: playlist.id, player: player)
                            }
                        } label: {
                            Label("Remove from Playlist", systemImage: "minus.circle")
                        }
                    }
                    actions(song)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(B2.subdued)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Options for " + song.title)
                .disabled(session.transitioning)
            }
        }
    }

    private func addToPlaylistSheet(_ target: PlaylistAddTarget) -> some View {
        let songsById = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let canEdit = session.canMutatePlaylists(player)
        let targetSummary = target.trackIds.count == 1 ? target.title : "\(target.title) · \(target.trackIds.count) tracks"

        return ZStack {
            B2AmbientBackdrop(cover: player.cover, seed: target.title, intensity: 0.90, enhanced: enhanced)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pickerCreatingNew ? "New Playlist" : "Add to Playlist")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                        Text(targetSummary)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(B2.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        playlistPickerTarget = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .b2GlassCircle(size: 36)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Add to Playlist")
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 12)

                if !canEdit {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.slash").foregroundStyle(B2.champagne)
                        Text("Offline · connect to your Library server to update playlists.")
                            .font(.footnote)
                            .foregroundStyle(B2.muted)
                        Spacer()
                    }
                    .padding(14)
                    .b2GlassCard(cornerRadius: 16, tintOpacity: 0.36)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)
                }

                if pickerCreatingNew {
                    VStack(spacing: 16) {
                        TextField(
                            "Playlist name",
                            text: $pickerNewName,
                            prompt: Text("e.g. Late Night Listening").foregroundColor(B2.subdued)
                        )
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 50)
                        .b2GlassCard(cornerRadius: 16, tintOpacity: 0.42, brightRim: true, warmRim: true)
                        .submitLabel(.done)

                        HStack(spacing: 12) {
                            Button {
                                withAnimation(pageSpring) { pickerCreatingNew = false }
                            } label: {
                                Text("Back")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .b2GlassCapsule()
                            }
                            .buttonStyle(.plain)

                            Button {
                                let name = LibraryPlaylist.normalizedName(pickerNewName)
                                Task {
                                    if let created = await session.createPlaylist(name: name, trackIds: target.trackIds, player: player) {
                                        playlistPickerTarget = nil
                                        showToast("Added to \"\(created.name)\"")
                                    }
                                }
                            } label: {
                                Text("Create & Add")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(B2.ink)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(
                                        LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canEdit || !LibraryPlaylist.validName(pickerNewName) || session.playlistBusy)
                            .opacity(canEdit && LibraryPlaylist.validName(pickerNewName) ? 1 : 0.48)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            // Top Action: + New Playlist right at the top
                            Button {
                                pickerNewName = ""
                                withAnimation(pageSpring) { pickerCreatingNew = true }
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(B2.ink)
                                        .frame(width: 48, height: 48)
                                        .background(
                                            LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("New Playlist")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(B2.champagne)
                                        Text("Create and add right away")
                                            .font(.caption)
                                            .foregroundStyle(B2.muted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(B2.champagne.opacity(0.8))
                                }
                                .padding(12)
                                .b2GlassCard(cornerRadius: 18, tintOpacity: 0.38, brightRim: true, warmRim: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canEdit || session.playlistBusy)
                            .opacity(canEdit ? 1 : 0.48)

                            if !session.playlists.isEmpty {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(session.playlists.enumerated()), id: \.element.id) { idx, playlist in
                                        let alreadyContainsAll = target.trackIds.allSatisfy { playlist.trackIds.contains($0) }
                                        Button {
                                            Task {
                                                if let updated = await session.addTracks(target.trackIds, to: playlist.id, player: player) {
                                                    playlistPickerTarget = nil
                                                    showToast("Added to \"\(updated.name)\"")
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 12) {
                                                B2PlaylistMosaic(
                                                    trackIds: playlistCoverIds(for: playlist),
                                                    songsById: songsById,
                                                    client: player.client,
                                                    side: 48,
                                                    cornerRadius: 11
                                                )
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(playlist.name)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(.white)
                                                    Text("\(playlist.trackCount) " + (playlist.trackCount == 1 ? "track" : "tracks"))
                                                        .font(.caption)
                                                        .foregroundStyle(B2.muted)
                                                }
                                                .lineLimit(1)
                                                Spacer()
                                                if alreadyContainsAll {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .font(.subheadline)
                                                        .foregroundStyle(B2.champagne.opacity(0.85))
                                                        .accessibilityLabel("Already in playlist")
                                                } else {
                                                    Image(systemName: "plus.circle")
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(B2.champagne)
                                                }
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!canEdit || session.playlistBusy)
                                        .opacity(canEdit ? 1 : 0.48)

                                        if idx < session.playlists.count - 1 {
                                            Divider().overlay(.white.opacity(0.08))
                                                .padding(.leading, 74).padding(.trailing, 14)
                                        }
                                    }
                                }
                                .b2GlassCard(cornerRadius: 20, tintOpacity: 0.34)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            if session.playlists.isEmpty { await session.refreshPlaylists(player) }
        }
    }

    private var newPlaylistSheet: some View {
        let canEdit = session.canMutatePlaylists(player)
        return ZStack {
            B2AmbientBackdrop(cover: player.cover, seed: "Midnight Horizon", intensity: 0.90, enhanced: enhanced)
            VStack(spacing: 18) {
                HStack {
                    Text("New Playlist")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button { showNewPlaylist = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .b2GlassCircle(size: 36)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close New Playlist")
                }

                TextField(
                    "Playlist name",
                    text: $newPlaylistName,
                    prompt: Text("e.g. Late Night Listening").foregroundColor(B2.subdued)
                )
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .b2GlassCard(cornerRadius: 16, tintOpacity: 0.42, brightRim: true, warmRim: true)
                .submitLabel(.done)
                .onSubmit {
                    guard canEdit, LibraryPlaylist.validName(newPlaylistName) else { return }
                    let name = LibraryPlaylist.normalizedName(newPlaylistName)
                    Task {
                        if let created = await session.createPlaylist(name: name, player: player) {
                            showNewPlaylist = false
                            showToast("Created \"\(created.name)\"")
                        }
                    }
                }

                if !canEdit {
                    Text("Offline · connect to your Library server to create playlists.")
                        .font(.caption)
                        .foregroundStyle(B2.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 12) {
                    Button { showNewPlaylist = false } label: {
                        Text("Cancel")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .b2GlassCapsule()
                    }
                    .buttonStyle(.plain)

                    Button {
                        let name = LibraryPlaylist.normalizedName(newPlaylistName)
                        Task {
                            if let created = await session.createPlaylist(name: name, player: player) {
                                showNewPlaylist = false
                                showToast("Created \"\(created.name)\"")
                            }
                        }
                    } label: {
                        Text("Create")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(B2.ink)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(
                                LinearGradient(colors: [.white, B2.ivory, B2.champagne], startPoint: .top, endPoint: .bottom),
                                in: Capsule()
                            )
                            .shadow(color: B2.ivory.opacity(0.26), radius: 12, y: 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canEdit || !LibraryPlaylist.validName(newPlaylistName) || session.playlistBusy)
                    .opacity(canEdit && LibraryPlaylist.validName(newPlaylistName) ? 1 : 0.48)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.height(270), .medium])
        .presentationDragIndicator(.visible)
    }

    private func row(_ song: OwnedSong, number: Int? = nil) -> some View {
        let selected = player.selection == song
        let duration = B2.durationLabel(for: song, fallback: selected ? player.playback.duration : nil)
        return HStack(spacing: 0) {
            Button {
                let rowContext: ListeningQueue.Context = detail ?? .all
                if selected && player.playback.loaded && session.queue.context == rowContext {
                    setShowingPlayer(true)
                    if !player.playback.isPlaying { session.toggle(player) }
                } else if player.pendingProfile != nil {
                    setShowingPlayer(true)
                    player.message = "Save or discard your changes before switching tracks."
                } else {
                    session.choose(song, player: player, context: rowContext)
                }
            } label: {
                HStack(spacing: 12) {
                    if let number {
                        Group {
                            if selected && player.playback.isPlaying {
                                B2PlayingBars(meter: player.meter, active: true, height: 13)
                            } else {
                                Text(String(number))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(selected ? B2.champagne : B2.subdued)
                            }
                        }
                        .frame(width: 26)
                    } else {
                        LibraryThumbnail(song: song, client: player.client, side: 48, cornerRadius: 11)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(selected ? B2.champagne : .white)
                        if number == nil {
                            Text([song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(B2.muted)
                        }
                        if size.isAccessibilitySize {
                            HStack(spacing: 8) {
                                if session.downloads[song.id] != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(B2.champagne.opacity(0.92))
                                        .accessibilityLabel("Downloaded")
                                }
                                if session.hasDraft(for: song.id) || (selected && player.dirty) {
                                    Image(systemName: "pencil")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(unsavedTint)
                                        .accessibilityLabel("Unsaved draft")
                                }
                                if number == nil && selected && player.playback.isPlaying {
                                    B2PlayingBars(meter: player.meter, active: true, height: 13)
                                }
                                if let duration {
                                    Text(duration)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(selected ? B2.champagne : B2.subdued)
                                        .fixedSize()
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .lineLimit(size.isAccessibilitySize ? 2 : 1)

                    Spacer(minLength: 6)

                    if !size.isAccessibilitySize {
                        if session.downloading.contains(song.id) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(B2.champagne)
                                .accessibilityLabel("Downloading")
                        } else if session.downloads[song.id] != nil && !(selected && player.playback.isPlaying) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(B2.champagne.opacity(0.92))
                                .accessibilityLabel("Downloaded")
                        }
                        if session.hasDraft(for: song.id) || (selected && player.dirty) {
                            Circle()
                                .fill(unsavedTint)
                                .frame(width: 6, height: 6)
                                .accessibilityLabel("Unsaved draft")
                        }
                        if number == nil && selected && player.playback.isPlaying {
                            B2PlayingBars(meter: player.meter, active: true, height: 13)
                        }
                        if let duration {
                            Text(duration)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(selected ? B2.champagne : B2.subdued)
                                .fixedSize()
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(player.busy)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue([selected ? (player.playback.isPlaying ? "Now playing" : "Paused") : "",
                                 session.downloads[song.id] != nil ? "Downloaded" : "",
                                 song.lufs != nil ? "Analyzed" : ""].filter { !$0.isEmpty }.joined(separator: ", "))

            Menu { actions(song) } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(B2.subdued)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Options for " + song.title)
            .disabled(session.transitioning)
        }
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.11))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(B2.specularRim(bright: false, warm: enhanced), lineWidth: 0.85)
                    )
            }
        }
        .contextMenu { actions(song).disabled(session.transitioning) }
    }

    // MARK: - Dedicated B2 Dark Liquid Glass Settings Page

    private var settingsPage: some View {
        let allDownloaded = !player.songs.isEmpty && player.songs.allSatisfy { session.downloads[$0.id] != nil }
        let coralDestructive = Color(red: 0.96, green: 0.48, blue: 0.46)
        let storageText = session.storage.isEmpty ? "No offline tracks" : session.storage

        return VStack(spacing: 0) {
            // Top Nav Bar: frosted Back capsule + crisp Settings title
            HStack {
                Button {
                    withAnimation(pageSpring) { showSettings = false }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.footnote.weight(.bold))
                        Text("Library")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .b2GlassCapsule()
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to Library")

                Spacer()

                Text("Settings")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)

                Spacer()

                Color.clear.frame(width: 84, height: 1)
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 8)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    // 1. Source Card
                    if let openStream {
                        settingsSection("Source") {
                            settingsRow(
                                icon: "music.note.list",
                                iconTint: B2.champagne,
                                title: "Library",
                                subtitle: "\(player.songs.count) lossless tracks"
                            ) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(B2.champagne)
                            }

                            settingsDivider

                            Button {
                                withAnimation(pageSpring) { showSettings = false }
                                openStream()
                            } label: {
                                settingsRow(
                                    icon: "antenna.radiowaves.left.and.right",
                                    iconTint: streamActive ? B2.champagne : .white.opacity(0.84),
                                    title: "Mac Stream",
                                    subtitle: streamActive ? "Live audio from your Mac" : "Listen to live Mac audio"
                                ) {
                                    HStack(spacing: 6) {
                                        if streamActive {
                                            Text("Live")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(B2.ink)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(B2.champagne, in: Capsule())
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(B2.subdued)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 2. Offline Library Card
                    settingsSection("Offline Library") {
                        settingsRow(
                            icon: "internaldrive",
                            iconTint: B2.champagne,
                            title: "Downloaded Storage",
                            subtitle: storageText
                        ) {
                            if allDownloaded {
                                Text("Complete")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(B2.champagne)
                            }
                        }

                        settingsDivider

                        if session.downloading.isEmpty {
                            let downloadDisabled = player.client == nil || allDownloaded || player.songs.isEmpty
                            Button {
                                session.download(player.songs, player: player)
                            } label: {
                                settingsRow(
                                    icon: "arrow.down.circle",
                                    iconTint: downloadDisabled ? B2.subdued : B2.champagne,
                                    title: allDownloaded ? "All Tracks Downloaded" : "Download All",
                                    subtitle: allDownloaded ? "Ready for offline listening" : "Save full library for offline playback",
                                    titleColor: downloadDisabled ? B2.subdued : .white
                                ) {
                                    if !downloadDisabled {
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(B2.subdued)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(downloadDisabled)
                        } else {
                            Button {
                                session.cancelDownloads()
                            } label: {
                                settingsRow(
                                    icon: "xmark.circle",
                                    iconTint: B2.champagne,
                                    title: "Cancel Downloads",
                                    subtitle: "\(session.downloading.count) remaining"
                                ) {
                                    ProgressView().controlSize(.small).tint(B2.champagne)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        if !session.downloads.isEmpty {
                            settingsDivider

                            Button {
                                clearDownloads = true
                            } label: {
                                settingsRow(
                                    icon: "trash",
                                    iconTint: coralDestructive,
                                    title: "Clear Downloads",
                                    subtitle: "Free offline storage on this iPhone",
                                    titleColor: coralDestructive
                                ) { EmptyView() }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 3. Experience Card
                    settingsSection("Experience") {
                        settingsRow(
                            icon: "capsule",
                            iconTint: B2.champagne,
                            title: showLiveActivity && activity.unavailable ? "Live Activity Unavailable" : "Show Live Activity",
                            subtitle: showLiveActivity && activity.unavailable
                                ? "Enable Live Activities in iPhone Settings"
                                : "Dynamic Island & Lock Screen player"
                        ) {
                            B2OnSwitch(isOn: showLiveActivity, disabled: false) {
                                showLiveActivity.toggle()
                            }
                        }
                    }

                    // 4. Connection Card
                    settingsSection("Connection") {
                        settingsRow(
                            icon: player.client != nil ? "checkmark.icloud" : "icloud.slash",
                            iconTint: player.client != nil ? B2.champagne : B2.muted,
                            title: "Library Server",
                            subtitle: player.client != nil ? "Connected & in sync" : "Offline mode"
                        ) {
                            if player.client == nil {
                                Button {
                                    session.reconnect(player)
                                } label: {
                                    Text("Reconnect")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(B2.ink)
                                        .padding(.horizontal, 12)
                                        .frame(height: 30)
                                        .background(B2.champagne, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        settingsDivider

                        Button {
                            forget = false
                            confirmDisconnect = true
                        } label: {
                            settingsRow(
                                icon: "rectangle.portrait.and.arrow.right",
                                iconTint: coralDestructive,
                                title: "Disconnect",
                                subtitle: "Keep offline downloads on this iPhone",
                                titleColor: coralDestructive
                            ) { EmptyView() }
                        }
                        .buttonStyle(.plain)

                        settingsDivider

                        Button {
                            forget = true
                            confirmDisconnect = true
                        } label: {
                            settingsRow(
                                icon: "exclamationmark.triangle",
                                iconTint: coralDestructive,
                                title: "Forget Login & Downloads",
                                subtitle: "Sign out and remove all cached tracks",
                                titleColor: coralDestructive
                            ) { EmptyView() }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 44)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.startLocation.x < 44 && value.translation.width > 72 && abs(value.translation.height) < 60 {
                        withAnimation(pageSpring) { showSettings = false }
                    }
                }
        )
    }

    private func settingsSection<Content: View>(_ header: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(header.uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(B2.muted)
                .padding(.horizontal, 6)

            VStack(spacing: 0) {
                content()
            }
            .padding(.vertical, 4)
            .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
        }
    }

    private var settingsDivider: some View {
        Divider()
            .overlay(Color.white.opacity(0.08))
            .padding(.leading, 56)
            .padding(.trailing, 14)
    }

    private func settingsRow<Trailing: View>(
        icon: String,
        iconTint: Color,
        title: String,
        subtitle: String? = nil,
        titleColor: Color = .white,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 32, height: 32)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(B2.muted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }

    // MARK: - Now Playing (B2 Cinema Stage — Serene Chrome, Sound-to-Light Aura, Zero EQ Clutter)

    private func selectProfile(_ base: Reference) {
        guard !player.busy, route == PhoneRoute.current(), base != player.profile else { return }
        session.keepDraft(player)
        player.change(base)
        session.tune(player)
        if !route.pin(base, current: .current()) {
            player.message = "Profile applies to this session only."
        }
    }

    private var playerProfileEQPill: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(Reference.allCases, id: \.self) { base in
                    Button { selectProfile(base) } label: {
                        Label(base.fullName, systemImage: player.profile == base ? "checkmark" : "headphones")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "headphones")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(enhanced ? B2.champagne : B2.muted)
                    Text(player.profile.compactPillName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .disabled(player.busy || session.original || player.pendingProfile != nil)
            .opacity(session.original ? 0.58 : 1)
            .accessibilityLabel("Headphone profile")
            .accessibilityValue(player.profile.fullName)

            Rectangle()
                .fill(.white.opacity(0.24))
                .frame(width: 1, height: 16)

            Button { showEQ = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                    Text("EQ")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if player.dirty {
                        Circle().fill(unsavedTint).frame(width: 5, height: 5)
                    }
                }
                .foregroundStyle(player.dirty ? B2.champagne : .white)
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sound and EQ")
            .accessibilityValue(player.dirty || player.pendingProfile != nil ? "Unsaved edits" : "")
            .accessibilityHint("Open equalizer and tone controls")
        }
        .b2GlassCapsule(active: player.dirty || player.pendingProfile != nil)
        .frame(minHeight: 44)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func hero(_ song: OwnedSong) -> some View {
        let isDownloaded = session.downloads[song.id] != nil
        let isDownloading = session.downloading.contains(song.id)
        let reflow = size >= .xxLarge
        let subtitleText = [song.artist, B2.qualityLabel(for: song.ext)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return GeometryReader { geo in
            let usableWidth = min(580, geo.size.width)
            let side = min(size.isAccessibilitySize ? 186 : usableWidth - 52, max(186, geo.size.height - (reflow ? 430 : 386)), 332)
            ScrollView {
                VStack(spacing: 0) {
                    // Serene Top Chrome + Apple Music-style drag-to-dismiss handle & gesture
                    VStack(spacing: 6) {
                        Capsule()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: 36, height: 4.5)
                            .padding(.top, 2)
                            .accessibilityHidden(true)

                        HStack(spacing: 8) {
                            Button { setShowingPlayer(false) } label: {
                                Image(systemName: "chevron.down")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.90))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Back to Library")

                            Spacer(minLength: 4)

                            if !reflow {
                                playerProfileEQPill
                            }

                            B2OnSwitch(
                                isOn: enhanced,
                                disabled: player.busy || !player.playback.loaded
                            ) {
                                session.compare(player)
                            }
                        }

                        if reflow {
                            HStack {
                                playerProfileEQPill
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 10)
                            .onChanged { value in
                                guard value.translation.height > 0,
                                      abs(value.translation.height) > abs(value.translation.width) else { return }
                                playerDragOffset = value.translation.height
                            }
                            .onEnded { value in
                                if value.translation.height > 96 || value.predictedEndTranslation.height > 180 {
                                    setShowingPlayer(false)
                                } else {
                                    withAnimation(playerSpring) { playerDragOffset = 0 }
                                }
                            }
                    )

                    Spacer(minLength: 16)

                    // Centerpiece: Large Rounded-Square Album Artwork with Direct Luminous Aura Halo (swipe-down collapses smoothly)
                    ZStack {
                        LibraryArt(player: player, song: song, side: side, cornerRadius: 26)
                            .scaleEffect(enhanced ? 1.24 : 1.08)
                            .blur(radius: enhanced ? 36 : 24)
                            .opacity(enhanced ? 0.84 : 0.24)
                            .allowsHitTesting(false)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: enhanced)
                        LibraryArt(player: player, song: song, side: side, cornerRadius: 24)
                            .shadow(color: .black.opacity(0.32), radius: 18, y: 10)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 18)
                            .onChanged { value in
                                guard value.translation.height > 0,
                                      value.translation.height > abs(value.translation.width) * 1.4 else { return }
                                playerDragOffset = value.translation.height
                            }
                            .onEnded { value in
                                if value.translation.height > 110 || value.predictedEndTranslation.height > 200 {
                                    setShowingPlayer(false)
                                } else {
                                    withAnimation(playerSpring) { playerDragOffset = 0 }
                                }
                            }
                    )

                    Spacer(minLength: 22)

                    // Centered Cinema Stage Typography + Crisp Inline Offline Status Glyph
                    VStack(spacing: 6) {
                        Text(song.title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(size.isAccessibilitySize ? 3 : 2)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            let quality = B2.qualityLabel(for: song.ext)
                            if !AlbumGrouping.primaryArtist(for: song).isEmpty {
                                Button {
                                    openArtist(for: song)
                                } label: {
                                    HStack(spacing: 2.5) {
                                        Text(song.artist)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(B2.champagne.opacity(0.94))
                                            .lineLimit(size.isAccessibilitySize ? 2 : 1)
                                            .minimumScaleFactor(0.85)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(B2.champagne.opacity(0.58))
                                            .offset(y: 0.5)
                                    }
                                    .frame(minHeight: 34)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("View artist \(AlbumGrouping.primaryArtist(for: song))")
                                if !quality.isEmpty {
                                    Text("·")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(B2.subdued.opacity(0.75))
                                        .padding(.leading, 3)
                                    Text(quality)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(B2.muted)
                                        .lineLimit(1)
                                }
                            } else {
                                Text(subtitleText)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(B2.muted)
                                    .lineLimit(size.isAccessibilitySize ? 2 : 1)
                                    .minimumScaleFactor(0.85)
                            }
                            if isDownloading {
                                ProgressView().controlSize(.mini).tint(B2.champagne)
                            } else if isDownloaded {
                                Menu {
                                    Button(role: .destructive) { session.removeDownload(song, player: player) } label: {
                                        Label("Remove offline download", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(B2.champagne)
                                        .padding(.horizontal, 4)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle().inset(by: -10))
                                }
                                .accessibilityLabel("Downloaded · Remove options")
                            }
                        }
                    }
                    .padding(.horizontal, 8)

                    if let pending = player.pendingProfile {
                        HStack(spacing: 10) {
                            Text("Output changed")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(unsavedTint)
                            Spacer(minLength: 4)
                            Button("Discard") {
                                guard let setting = player.setting else { return }
                                session.removeDraft(player)
                                player.values = setting.values
                                player.message = ""
                                player.syncOutput(route.identity, active: pending, force: true)
                                session.tune(player)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(B2.muted)
                            .frame(minHeight: 44)
                            .disabled(player.busy || session.original)
                            Button("Save") {
                                session.removeDraft(player)
                                session.save(player)
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(B2.champagne)
                            .frame(minHeight: 44)
                            .disabled(player.busy || session.original || (!player.dirty && !session.needsUpload(player)))
                        }
                        .padding(.horizontal, 14)
                        .b2GlassCapsule(active: true, interactive: false)
                        .padding(.top, 10)
                    } else if session.canRestore(player) {
                        HStack(spacing: 12) {
                            Text("Unsaved draft")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(unsavedTint)
                            Button("Restore") { session.restoreDraft(player) }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(B2.champagne)
                                .disabled(player.busy || session.original || player.pendingProfile != nil)
                            Button("Discard") { session.removeDraft(player) }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(B2.muted)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .b2GlassCapsule(interactive: false)
                        .padding(.top, 10)
                    }

                    status.padding(.top, 6)

                    // Glowing Warm-Champagne Scrubber (timestamps aligned flush to 8pt bar inset)
                    TrackPosition(
                        duration: player.playback.duration,
                        position: player.playback.position,
                        seek: { session.seek($0, player: player) },
                        fullWidth: true,
                        enhanced: enhanced,
                        trackID: song.id
                    )
                    .id(song.id)
                    .padding(.top, 16)

                    // Centered Circular Frosted Transport Row
                    transportRow
                        .padding(.top, 14)

                    Spacer(minLength: 18)

                    // Serene Bottom Utility Row (reflows cleanly into 2 rows from .xxLarge up!)
                    let upNextButton = Button { showQueue = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "list.bullet").font(.footnote.weight(.semibold))
                            Text("Up Next").font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            if !session.queue.manual.isEmpty {
                                Text("\(session.queue.manual.count)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(B2.ink)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(B2.champagne, in: Capsule())
                            }
                        }
                        .foregroundStyle(.white.opacity(0.94))
                        .padding(.horizontal, 14)
                        .frame(maxWidth: reflow ? .infinity : nil, minHeight: 40)
                        .b2GlassCapsule()
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Up Next")

                    let secondaryButton = Group {
                        if !isDownloaded && !isDownloading && player.client != nil {
                            Button { session.download([song], player: player) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.down.circle").font(.footnote.weight(.semibold))
                                    Text("Save Offline").font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 40)
                                .b2GlassCapsule()
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!session.downloading.isEmpty)
                            .accessibilityLabel("Save track for offline playback")
                        } else if let openStream {
                            Button {
                                setShowingPlayer(false)
                                openStream()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "antenna.radiowaves.left.and.right").font(.footnote.weight(.semibold))
                                    Text("Stream").font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 40)
                                .b2GlassCapsule()
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open Stream")
                        }
                    }

                    let outputControl = OutputPicker()
                        .frame(width: 40, height: 40)
                        .b2GlassCircle(size: 40)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("Audio output")

                    let moreMenu = Menu {
                        actions(song)
                        if !AlbumGrouping.primaryArtist(for: song).isEmpty {
                            Button { openArtist(for: song) } label: {
                                Label("Go to Artist", systemImage: "music.mic")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .b2GlassCircle(size: 40)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More actions for " + song.title)

                    B2GlassGroup(spacing: 10) {
                        if reflow {
                            VStack(spacing: 10) {
                                upNextButton
                                HStack(spacing: 10) {
                                    secondaryButton
                                    Spacer(minLength: 4)
                                    moreMenu
                                    outputControl
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                upNextButton
                                Spacer(minLength: 4)
                                secondaryButton
                                moreMenu
                                outputControl
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .padding(.horizontal, 20)
                .frame(width: usableWidth)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
    }

    // MARK: - Transport Row (B2 Cinema Stage)

    private var play: some View {
        Button { session.toggle(player) } label: {
            Image(systemName: player.playback.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 26, weight: .bold))
                .offset(x: player.playback.isPlaying ? 0 : 2)
                .foregroundStyle(B2.ink)
                .frame(width: 68, height: 68)
                .background(
                    LinearGradient(
                        colors: enhanced
                            ? [.white, B2.ivory, B2.champagne.opacity(0.88)]
                            : [.white, Color(white: 0.90)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: Circle()
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1))
                .shadow(color: (enhanced ? B2.ivory : .white).opacity(enhanced ? 0.44 : 0.18), radius: 22, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!player.playback.isPlaying && (player.busy || !player.playback.loaded || player.pendingProfile != nil))
        .accessibilityLabel(player.playback.isPlaying ? "Pause" : "Play")
    }

    private func mode(_ icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if active {
                        Circle()
                            .fill(enhanced ? B2.champagne : .white)
                            .frame(width: 4.5, height: 4.5)
                            .shadow(color: enhanced ? B2.champagne.opacity(0.85) : .clear, radius: 4)
                            .offset(y: -3)
                    }
                }
                .foregroundStyle(active ? (enhanced ? B2.champagne : .white) : .white.opacity(0.66))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(active ? "On" : "Off")
        .accessibilityAddTraits(active ? .isSelected : [])
        .disabled(blocked)
    }

    private func skip(_ delta: Int) -> some View {
        Button { session.skip(player, back: delta < 0) } label: {
            Image(systemName: delta < 0 ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .b2GlassCircle(size: 48)
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked || (delta > 0 && session.queue.next() == nil))
        .accessibilityLabel(delta < 0 ? "Previous track" : "Next track")
    }

    private var transportRow: some View {
        B2GlassGroup(spacing: 14) {
            HStack(spacing: 0) {
                mode("shuffle", label: "Shuffle", active: session.queue.shuffled) {
                    session.edit(player) { $0.toggleShuffle() }
                }
                Spacer(minLength: 0)
                skip(-1)
                Spacer(minLength: 0)
                play
                Spacer(minLength: 0)
                skip(1)
                Spacer(minLength: 0)
                mode(
                    session.queue.loop == .one ? "repeat.1" : "repeat",
                    label: "Repeat " + session.queue.loop.rawValue,
                    active: session.queue.loop != .off
                ) {
                    session.edit(player) { $0.loop = $0.loop.next }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - On-Demand Liquid Glass Sound & EQ Sheet (ONLY when `EQ` pill is tapped)

    private func slider(_ label: String, _ key: WritableKeyPath<LibraryValues, Double>) -> some View {
        let update: (Double) -> Void = { next in
            player.values[keyPath: key] = next
            player.message = ""
            session.tune(player)
        }
        return ToneSlider(
            name: label,
            current: player.values[keyPath: key],
            fineBand: $fineBand,
            bypass: session.original,
            resetValue: label == "gain"
                ? (player.eqScope == .headphoneDefault ? 0.0 : (player.setting?.baseline.gain ?? player.values.gain))
                : nil,
            preview: { next in
                activeBand = label.capitalized
                update(next)
            },
            endPreview: { activeBand = nil },
            commit: update
        )
    }

    private var eqScopePill: some View {
        let headphoneName = player.profile.compactPillName
        let hasSongOverride = player.hasSongOverride
        return HStack(spacing: 3) {
            ForEach(EQScope.allCases, id: \.self) { scope in
                let selected = player.eqScope == scope
                let label = scope == .headphoneDefault
                    ? "\(headphoneName) · All Songs"
                    : "This Song"
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        player.switchEQScope(scope)
                        session.tune(player)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(label)
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : B2.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if scope == .songOverride && hasSongOverride {
                            Circle()
                                .fill(B2.champagne)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background {
                        if selected {
                            Capsule()
                                .fill(Color.white.opacity(0.16))
                                .overlay(
                                    Capsule().strokeBorder(B2.champagne.opacity(0.36), lineWidth: 0.75)
                                )
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.24), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
        .disabled(player.busy || session.transitioning || player.pendingProfile != nil)
    }

    private func eqSheet(_ song: OwnedSong) -> some View {
        let v = player.values
        let tone = RemoteState.Tuning(
            preset: player.profile.rawValue,
            bass: v.bass, presence: v.presence, air: v.air,
            width: v.width, crossfeed: v.crossfeed, space: v.space, boost: v.boost
        )
        let isEdited = player.dirty || session.needsUpload(player) || player.pendingProfile != nil
        let canCalibrate = !session.original && session.calibration(player) != nil
        let tierSubtitle = player.activeEQTier.label(for: player.profile)
        let saveLabel: String = {
            if session.needsUpload(player) && player.eqScope == .songOverride { return "Sync" }
            return player.eqScope == .headphoneDefault
                ? "Save for \(player.profile.compactPillName)"
                : "Save for Song"
        }()

        let reflow = size >= .xxLarge

        let profilePill = Menu {
            ForEach(Reference.allCases, id: \.self) { base in
                Button { selectProfile(base) } label: {
                    Label(base.fullName, systemImage: player.profile == base ? "checkmark" : "headphones")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "headphones").font(.caption.weight(.semibold)).foregroundStyle(B2.champagne)
                Text(player.profile.compactPillName).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 34)
            .b2GlassCapsule()
            .frame(minHeight: 44)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .disabled(player.busy || session.original || player.pendingProfile != nil)

        let actionBar = Group {
            let tuneBtn = Button {
                guard session.calibration(player) != nil else { return }
                pendingBlind = true
                showEQ = false
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "ear")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(B2.champagne)
                    Text("Tune by Ear")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
                .b2GlassCapsule(active: canCalibrate)
            }
            .buttonStyle(.plain)
            .disabled(!canCalibrate)
            .opacity(canCalibrate ? 1 : 0.5)
            .accessibilityHint("Start a blind A/B comparison to tune by ear")

            let editButtons = Group {
                if isEdited {
                    Menu {
                        Button("Discard edits") {
                            session.removeDraft(player)
                            player.values = player.cleanBaselineForScope
                            player.message = ""
                            if let pending = player.pendingProfile {
                                player.syncOutput(route.identity, active: pending, force: true)
                            }
                            session.tune(player)
                        }
                        if player.hasSongOverride {
                            Button("Use \(player.profile.name) Default") {
                                session.removeDraft(player)
                                session.clearSongOverride(player)
                            }
                            .disabled(player.pendingProfile != nil)
                        }
                        if player.eqScope == .headphoneDefault && player.hasHeadphoneDefault {
                            Button("Factory \(player.profile.name)") {
                                session.removeDraft(player)
                                session.resetHeadphoneDefault(player)
                            }
                            .disabled(player.pendingProfile != nil)
                        } else {
                            let factoryTarget = player.eqScope == .headphoneDefault
                                ? LibraryValues()
                                : (player.setting?.baseline ?? LibraryValues())
                            if player.values != factoryTarget {
                                Button("Reset to Factory Flat") {
                                    session.removeDraft(player)
                                    player.values = factoryTarget
                                    player.message = ""
                                    session.tune(player)
                                }
                                .disabled(player.pendingProfile != nil)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Restore")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(B2.muted)
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 14)
                        .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
                        .b2GlassCapsule()
                    }
                    .disabled(session.original)

                    Button {
                        session.removeDraft(player)
                        session.saveActiveScope(player)
                    } label: {
                        Text(saveLabel)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(B2.ink)
                            .padding(.horizontal, 18)
                            .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
                            .background(
                                LinearGradient(colors: [.white, B2.champagne], startPoint: .top, endPoint: .bottom),
                                in: Capsule()
                            )
                            .shadow(color: B2.champagne.opacity(0.32), radius: 10, y: 2)
                    }
                    .buttonStyle(.plain)
                    .disabled((!player.dirty && !session.needsUpload(player)) || session.original)
                } else if player.hasSongOverride || (player.eqScope == .headphoneDefault && player.hasHeadphoneDefault) {
                    Menu {
                        if player.hasSongOverride {
                            Button("Use \(player.profile.name) Default") {
                                session.removeDraft(player)
                                session.clearSongOverride(player)
                            }
                        }
                        if player.hasHeadphoneDefault {
                            Button("Reset \(player.profile.name) to Factory") {
                                session.removeDraft(player)
                                session.resetHeadphoneDefault(player)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Restore")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(B2.muted)
                        }
                        .foregroundStyle(B2.muted)
                        .padding(.horizontal, 15)
                        .frame(maxWidth: reflow ? .infinity : nil, minHeight: 44)
                        .b2GlassCapsule()
                    }
                    .disabled(session.original || player.pendingProfile != nil)
                }
            }

            if reflow {
                VStack(spacing: 10) {
                    tuneBtn
                    HStack(spacing: 10) { editButtons }
                }
            } else {
                HStack(spacing: 10) {
                    tuneBtn
                    Spacer(minLength: 4)
                    editButtons
                }
            }
        }
        .disabled(player.busy || session.transitioning)

        return ZStack {
            B2AmbientBackdrop(cover: player.cover, seed: song.title, intensity: 0.94, enhanced: enhanced)
            VStack(spacing: 0) {
                // Sheet Top Chrome (reflows cleanly into 2 rows at large/accessibility sizes)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sound & EQ")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(tierSubtitle + " · " + song.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(player.activeEQTier != .factoryBaseline ? B2.champagne : B2.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)

                        if !reflow {
                            profilePill
                            B2OnSwitch(
                                isOn: enhanced,
                                disabled: player.busy || !player.playback.loaded
                            ) {
                                session.compare(player)
                            }
                        }

                        Button { showEQ = false } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white.opacity(0.92))
                                .b2GlassCircle(size: 36)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Sound and EQ")
                    }

                    if reflow {
                        HStack(spacing: 8) {
                            profilePill
                            Spacer(minLength: 4)
                            B2OnSwitch(
                                isOn: enhanced,
                                disabled: player.busy || !player.playback.loaded
                            ) {
                                session.compare(player)
                            }
                        }
                    }

                    eqScopePill
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 8)

                ScrollView {
                    VStack(spacing: 14) {
                        // Tall Interactive 3-Node Luminous Warm-Champagne EQ Curve Card
                        let curveLocked = session.original || player.pendingProfile != nil || player.busy || session.transitioning
                        EQTrace(
                            current: tone,
                            bypass: session.original,
                            rate: player.playback.rate,
                            draft: nil,
                            chartHeight: 226,
                            activeBand: activeBand ?? fineBand,
                            caption: "Response",
                            locked: curveLocked,
                            onDragBand: { key, value, final in
                                guard !curveLocked else { return }
                                switch key {
                                case "bass": player.values.bass = value
                                case "presence": player.values.presence = value
                                case "air": player.values.air = value
                                default: return
                                }
                                activeBand = final ? nil : key.capitalized
                                player.message = ""
                                session.tune(player)
                            },
                            onCancelDrag: { activeBand = nil }
                        )
                        .padding(14)
                        .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36, brightRim: true, warmRim: enhanced)
                        .disabled(curveLocked)

                        // Sleek Tone & Stage Sliders Card (All 6 Primary Controls Visible)
                        VStack(spacing: 3) {
                            slider("bass", \.bass)
                            slider("presence", \.presence)
                            slider("air", \.air)
                            Divider().overlay(.white.opacity(0.08)).padding(.vertical, 5)
                            slider("width", \.width)
                            slider("space", \.space)
                            slider("boost", \.boost)

                            DisclosureGroup(isExpanded: $showMoreEQ) {
                                VStack(spacing: 3) {
                                    slider("crossfeed", \.crossfeed)
                                    slider("gain", \.gain)
                                    Text("Boost can increase playback loudness. Tap any value for fine steps, or double-tap to reset.")
                                        .font(.caption2)
                                        .foregroundStyle(B2.subdued)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 4)
                                }
                                .padding(.top, 4)
                            } label: {
                                HStack(spacing: 6) {
                                    Text("Crossfeed & Output Gain")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(B2.muted)
                                    Spacer()
                                }
                                .frame(minHeight: 34)
                            }
                            .tint(B2.champagne)
                            .padding(.top, 2)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .b2GlassCard(cornerRadius: 22, tintOpacity: 0.36)
                        .disabled(session.original || player.pendingProfile != nil)

                        if !player.message.isEmpty {
                            Text(player.message)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(B2.champagne)
                        }

                        if reflow {
                            actionBar.padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 20)
                }
                .disabled(player.busy || session.transitioning)
                .safeAreaInset(edge: .bottom) {
                    if !reflow {
                        actionBar
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    // MARK: - Up Next Queue & Offline Downloads Glass Sheet

    private var sourceName: String {
        switch session.queue.context {
        case .all: return "Library"
        case .offline: return "Offline"
        case .album(let album, _): return album.isEmpty ? "Unknown album" : album
        case .artist(let artist): return artist.isEmpty ? "Unknown artist" : artist
        case .playlist(_, let name): return name.isEmpty ? "Playlist" : name
        }
    }

    private func queueRow(_ song: OwnedSong, playing: Bool = false) -> some View {
        let isDownloaded = session.downloads[song.id] != nil
        let duration = B2.durationLabel(for: song, fallback: playing ? player.playback.duration : nil)
        return HStack(spacing: 12) {
            LibraryThumbnail(song: song, client: player.client, side: 46, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(playing ? B2.champagne : .white)
                Text(song.artist)
                    .font(.caption)
                    .foregroundStyle(B2.muted)
                if size.isAccessibilitySize {
                    HStack(spacing: 8) {
                        if isDownloaded {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(B2.champagne.opacity(0.92))
                                .accessibilityLabel("Downloaded")
                        }
                        if playing {
                            B2PlayingBars(meter: player.meter, active: player.playback.isPlaying, height: 13)
                        }
                        if let duration {
                            Text(duration)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(playing ? B2.champagne : B2.subdued)
                                .fixedSize()
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .lineLimit(size.isAccessibilitySize ? 2 : 1)
            Spacer(minLength: 6)
            if !size.isAccessibilitySize {
                if isDownloaded {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(B2.champagne.opacity(0.92))
                        .accessibilityLabel("Downloaded")
                }
                if playing {
                    B2PlayingBars(meter: player.meter, active: player.playback.isPlaying, height: 13)
                }
                if let duration {
                    Text(duration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(playing ? B2.champagne : B2.subdued)
                        .fixedSize()
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var queueSheet: some View {
        let songs = Dictionary(player.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentID = player.selection?.id
        // Preserve the exact playback sequence in Playing Next; surface loop wrap cleanly via footer
        let rawUpcoming = session.queue.upcoming
        let wrapsToCurrent = session.queue.loop == .all && rawUpcoming.last == currentID
        let upcomingFiltered = wrapsToCurrent ? Array(rawUpcoming.dropLast()) : rawUpcoming
        let reflow = size >= .xxLarge
        return ZStack {
            B2AmbientBackdrop(cover: player.cover, seed: player.selection?.title ?? "Midnight Horizon", intensity: 0.92, enhanced: enhanced)
            VStack(spacing: 0) {
                // Unified Custom Glass Header (icon buttons at accessibility sizes prevent Cl… / E… truncation)
                B2GlassGroup(spacing: 8) {
                    HStack {
                        Button { showQueue = false } label: {
                            if reflow {
                                Image(systemName: "xmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .b2GlassCircle(size: 40)
                                    .frame(width: 44, height: 44)
                            } else {
                                Text("Close")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .padding(.horizontal, 16)
                                    .frame(height: 36)
                                    .b2GlassCapsule()
                                    .frame(minHeight: 44)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Up Next")

                        Spacer()

                        Text("Up Next")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        Spacer()

                        if !session.queue.manual.isEmpty {
                            Button {
                                withAnimation(reduceMotion ? nil : .snappy) { queueEditing.toggle() }
                            } label: {
                                if reflow {
                                    Image(systemName: queueEditing ? "checkmark" : "arrow.up.arrow.down")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(queueEditing ? B2.champagne : .white.opacity(0.94))
                                        .b2GlassCircle(size: 40, active: queueEditing)
                                        .frame(width: 44, height: 44)
                                } else {
                                    Text(queueEditing ? "Done" : "Edit")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(queueEditing ? B2.champagne : .white.opacity(0.94))
                                        .padding(.horizontal, 16)
                                        .frame(height: 36)
                                        .b2GlassCapsule(active: queueEditing)
                                        .frame(minHeight: 44)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(queueEditing ? "Done editing queue" : "Edit queue")
                        } else {
                            Color.clear.frame(width: reflow ? 44 : 72, height: 44)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 6)

                // Quick Queue Controls & Offline Storage Pill Bar (scrolls horizontally at accessibility sizes)
                let queueControls = B2GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            session.edit(player) { $0.toggleShuffle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "shuffle").font(.caption.weight(.semibold))
                                Text("Shuffle").font(.caption.weight(.semibold)).lineLimit(1)
                            }
                            .foregroundStyle(session.queue.shuffled ? B2.champagne : .white.opacity(0.90))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .b2GlassCapsule(active: session.queue.shuffled)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Shuffle")
                        .accessibilityValue(session.queue.shuffled ? "On" : "Off")
                        .accessibilityAddTraits(session.queue.shuffled ? .isSelected : [])

                        Button {
                            session.edit(player) { $0.loop = $0.loop.next }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: session.queue.loop == .one ? "repeat.1" : "repeat")
                                    .font(.caption.weight(.semibold))
                                Text(session.queue.loop == .off ? "Repeat" : session.queue.loop == .all ? "Repeat All" : "Repeat One")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(session.queue.loop != .off ? B2.champagne : .white.opacity(0.90))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .b2GlassCapsule(active: session.queue.loop != .off)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Repeat")
                        .accessibilityValue(session.queue.loop.rawValue)
                        .accessibilityAddTraits(session.queue.loop != .off ? .isSelected : [])

                        if !reflow { Spacer(minLength: 4) }

                        if !session.downloads.isEmpty {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(B2.champagne)
                                Text("\(session.downloads.count) offline")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .lineLimit(1)
                                    .foregroundStyle(B2.muted)
                            }
                            .padding(.horizontal, 11)
                            .frame(minHeight: 32)
                            .b2GlassCapsule(interactive: false)
                        }
                    }
                }
                Group {
                    if reflow {
                        ScrollView(.horizontal, showsIndicators: false) {
                            queueControls.padding(.horizontal, 18)
                        }
                    } else {
                        queueControls.padding(.horizontal, 18)
                    }
                }
                .padding(.bottom, 8)

                // Uniformly Rimmed Glass Sections (matching 1px top-lit rims on ALL 3 cards & inset dividers!)
                if queueEditing && !session.queue.manual.isEmpty {
                    List {
                        Section {
                            ForEach(session.queue.manual) { entry in
                                if let song = songs[entry.song] {
                                    queueRow(song)
                                        .listRowBackground(Color.white.opacity(0.08))
                                        .listRowSeparatorTint(.white.opacity(0.10))
                                }
                            }
                            .onDelete { offsets in session.edit(player) { $0.manual.remove(atOffsets: offsets) } }
                            .onMove { offsets, index in session.edit(player) { $0.manual.move(fromOffsets: offsets, toOffset: index) } }
                        } header: {
                            Text("Drag to reorder or swipe to remove")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(B2.muted)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .environment(\.editMode, .constant(.active))
                    .scrollContentBackground(.hidden)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let song = player.selection {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Now Playing")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(B2.muted)
                                        .padding(.horizontal, 4)
                                    HStack(spacing: 0) {
                                        Button { showQueue = false } label: {
                                            queueRow(song, playing: true)
                                                .padding(.leading, 14)
                                                .padding(.vertical, 12)
                                        }
                                        .buttonStyle(.plain)
                                        Menu { actions(song) } label: {
                                            Image(systemName: "ellipsis")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(B2.subdued)
                                                .frame(width: 40, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .accessibilityLabel("Options for " + song.title)
                                    }
                                    .b2GlassCard(cornerRadius: 20, tintOpacity: 0.34, brightRim: true, warmRim: enhanced)
                                    .contextMenu { actions(song) }
                                }
                            }

                            if !session.queue.manual.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Next in Queue")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(B2.muted)
                                        Spacer()
                                        Button {
                                            cleared = session.queue.manual
                                            session.edit(player) { $0.manual.removeAll() }
                                        } label: {
                                            Text("Clear")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(B2.champagne)
                                                .frame(minWidth: 44, minHeight: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 4)

                                    LazyVStack(spacing: 0) {
                                        ForEach(Array(session.queue.manual.enumerated()), id: \.element.id) { idx, entry in
                                            if let song = songs[entry.song] {
                                                HStack(spacing: 0) {
                                                    Button {
                                                        var target = session.queue
                                                        target.jump(entry)
                                                        session.open(target, player: player)
                                                    } label: {
                                                        queueRow(song)
                                                            .padding(.leading, 14)
                                                            .padding(.vertical, 11)
                                                    }
                                                    .buttonStyle(.plain)
                                                    Menu { actions(song) } label: {
                                                        Image(systemName: "ellipsis")
                                                            .font(.system(size: 14, weight: .semibold))
                                                            .foregroundStyle(B2.subdued)
                                                            .frame(width: 40, height: 44)
                                                            .contentShape(Rectangle())
                                                    }
                                                    .accessibilityLabel("Options for " + song.title)
                                                }
                                                .contextMenu { actions(song) }
                                                if idx < session.queue.manual.count - 1 {
                                                    Divider().overlay(.white.opacity(0.08))
                                                        .padding(.leading, 72).padding(.trailing, 14)
                                                }
                                            }
                                        }
                                    }
                                    .b2GlassCard(cornerRadius: 20, tintOpacity: 0.36, brightRim: false, warmRim: enhanced)
                                }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Playing Next · " + sourceName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(B2.muted)
                                    .padding(.horizontal, 4)

                                LazyVStack(spacing: 0) {
                                    if upcomingFiltered.isEmpty && !wrapsToCurrent {
                                        Text("End of queue")
                                            .font(.subheadline)
                                            .foregroundStyle(B2.subdued)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(16)
                                    } else {
                                        ForEach(Array(upcomingFiltered.enumerated()), id: \.offset) { idx, id in
                                            if let song = songs[id] {
                                                HStack(spacing: 0) {
                                                    Button {
                                                        var target = session.queue
                                                        target.jump(upcomingOffset: idx)
                                                        session.open(target, player: player)
                                                    } label: {
                                                        queueRow(song)
                                                            .padding(.leading, 14)
                                                            .padding(.vertical, 11)
                                                    }
                                                    .buttonStyle(.plain)
                                                    Menu { actions(song) } label: {
                                                        Image(systemName: "ellipsis")
                                                            .font(.system(size: 14, weight: .semibold))
                                                            .foregroundStyle(B2.subdued)
                                                            .frame(width: 40, height: 44)
                                                            .contentShape(Rectangle())
                                                    }
                                                    .accessibilityLabel("Options for " + song.title)
                                                }
                                                .contextMenu { actions(song) }
                                                if idx < upcomingFiltered.count - 1 {
                                                    Divider().overlay(.white.opacity(0.08))
                                                        .padding(.leading, 72).padding(.trailing, 14)
                                                }
                                            }
                                        }
                                        if wrapsToCurrent {
                                            if !upcomingFiltered.isEmpty {
                                                Divider().overlay(.white.opacity(0.08))
                                                    .padding(.leading, 14).padding(.trailing, 14)
                                            }
                                            HStack(spacing: 6) {
                                                Image(systemName: "repeat").font(.caption2).foregroundStyle(B2.champagne)
                                                Text("Repeats " + sourceName)
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(B2.subdued)
                                                Spacer()
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                        }
                                    }
                                }
                                .b2GlassCard(cornerRadius: 20, tintOpacity: 0.34, brightRim: false, warmRim: false)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 4)
                        .padding(.bottom, 32)
                    }
                    .disabled(blocked)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !cleared.isEmpty {
                    HStack {
                        Text("Queue cleared").font(.subheadline)
                        Spacer()
                        Button {
                            session.edit(player) { $0.manual.insert(contentsOf: cleared, at: 0) }
                            cleared = []
                        } label: {
                            Text("Undo")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(B2.champagne)
                                .frame(minWidth: 56, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(blocked)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .b2GlassCapsule(active: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .task(id: cleared.first?.id) {
                        do { try await Task.sleep(for: .seconds(8)) } catch { return }
                        cleared = []
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Artwork Components

/// Crisp 2x2 album artwork mosaic for Playlists with graceful 0–3 cover fallbacks.
private struct B2PlaylistMosaic: View {
    let trackIds: [String]
    let songsById: [String: OwnedSong]
    let client: LibraryClient?
    var side: CGFloat = 160
    var cornerRadius: CGFloat = 18

    private var resolvedSongs: [OwnedSong] {
        Array(trackIds.compactMap { songsById[$0] }.prefix(4))
    }

    var body: some View {
        let covers = resolvedSongs
        let gap: CGFloat = side >= 120 ? 1.5 : 1.0
        let cell = max(1, (side - gap) / 2)

        Group {
            if covers.isEmpty {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: 0.13, green: 0.14, blue: 0.21),
                            Color(red: 0.08, green: 0.09, blue: 0.14),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [B2.champagne.opacity(0.24), .clear],
                        center: .topLeading,
                        startRadius: 4,
                        endRadius: side * 0.85
                    )
                    Image(systemName: "music.note.list")
                        .font(.system(size: max(18, side * 0.28), weight: .light))
                        .foregroundStyle(B2.champagne.opacity(0.84))
                }
            } else if covers.count == 1 {
                LibraryThumbnail(song: covers[0], client: client, side: side, cornerRadius: 0)
            } else {
                let topLeft = covers[0]
                let topRight = covers[1]
                let bottomLeft = covers.count >= 3 ? covers[2] : covers[1]
                let bottomRight: OwnedSong? = covers.count >= 4 ? covers[3] : (covers.count == 2 ? covers[0] : nil)

                VStack(spacing: gap) {
                    HStack(spacing: gap) {
                        LibraryThumbnail(song: topLeft, client: client, side: cell, cornerRadius: 0)
                        LibraryThumbnail(song: topRight, client: client, side: cell, cornerRadius: 0)
                    }
                    HStack(spacing: gap) {
                        LibraryThumbnail(song: bottomLeft, client: client, side: cell, cornerRadius: 0)
                        if let bottomRight {
                            LibraryThumbnail(song: bottomRight, client: client, side: cell, cornerRadius: 0)
                        } else {
                            ZStack {
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.14, green: 0.15, blue: 0.22),
                                        Color(red: 0.09, green: 0.10, blue: 0.16),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "music.note")
                                    .font(.system(size: max(12, cell * 0.30), weight: .medium))
                                    .foregroundStyle(B2.champagne.opacity(0.68))
                            }
                            .frame(width: cell, height: cell)
                        }
                    }
                }
                .background(Color.black.opacity(0.35))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(B2.specularRim(bright: side >= 140), lineWidth: side >= 140 ? 1 : 0.75)
        )
        .accessibilityHidden(true)
    }
}

private struct LibraryThumbnail: View {
    @EnvironmentObject private var session: LibrarySession
    let song: OwnedSong
    let client: LibraryClient?
    var side: CGFloat = 56
    var cornerRadius: CGFloat? = nil
    @State private var cover: CGImage?

    var body: some View {
        let radius = cornerRadius ?? min(20, side * 0.18)
        let border = cornerRadius != 0
        Group {
            if let image = cover ?? client?.covers.image(song.id) {
                CoverImage(image: image)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        if border {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(B2.specularRim(bright: side >= 140), lineWidth: side >= 140 ? 1 : 0.75)
                        }
                    }
            } else {
                B2ProceduralArt(seed: song.title.isEmpty ? song.id : song.title, side: side, cornerRadius: radius, showBorder: border)
            }
        }
        .frame(width: side, height: side)
        .task(id: song.id) {
            cover = nil
            if session.downloads[song.id] != nil, let image = await session.offline.cover(song.id), !Task.isCancelled {
                cover = image
            } else if let image = try? await client?.cover(song), !Task.isCancelled {
                cover = image
            }
        }
    }
}

struct LibraryArt: View {
    @ObservedObject var player: OwnedPlayer
    let song: OwnedSong
    let side: CGFloat
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? min(24, side * 0.16)
        Group {
            if let image = player.cover ?? player.client?.covers.image(song.id) {
                CoverImage(image: image)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(B2.specularRim(bright: side >= 140), lineWidth: side >= 140 ? 1 : 0.75)
                    )
            } else {
                B2ProceduralArt(seed: song.title.isEmpty ? song.id : song.title, side: side)
            }
        }
        .frame(width: side, height: side)
    }
}

@MainActor
private extension LibrarySession {
    func calibration(_ player: OwnedPlayer) -> BlindSource? {
        guard let worker = local else { return player.calibrationSource { self.removeDraft(player) } }
        guard !player.busy, !transitioning, player.pendingProfile == nil, player.playback.isPlaying,
              let song = player.selection, let setting = player.setting else { return nil }
        let output = PhoneRoute.current(), values = player.values, profile = player.profile
        return BlindSource(
            base: values.tone(profile), rate: player.playback.rate, library: true,
            valid: {
                self.local === worker && player.selection == song && player.values == values &&
                player.profile == profile && player.setting?.revision == setting.revision &&
                !self.transitioning && !player.busy && player.pendingProfile == nil && PhoneRoute.current() == output
            },
            playback: { player.playback.isPlaying ? player.playback.generation : nil },
            resume: { if !player.playback.isPlaying { self.toggle(player) } },
            progress: { player.playback.auditionProgress },
            preview: { worker.send(.audition($0)) },
            commit: { tone in
                self.removeDraft(player)
                player.values = LibraryValues(
                    bass: tone.bass, presence: tone.presence, air: tone.air,
                    width: tone.width, crossfeed: tone.crossfeed, space: tone.space,
                    boost: tone.boost, gain: values.gain
                )
                self.tune(player)
                guard let operation = self.save(player) else { return false }
                await operation.value
                return player.selection == song && player.setting?.values == player.values && player.values.tone(profile) == tone
            }
        )
    }
}
